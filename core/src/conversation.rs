//! Mô hình hội thoại: danh sách lượt nói (turn), mỗi lượt có câu gốc + bản dịch.
//! Phần này thuần logic (không mạng) để test được.

use serde::{Deserialize, Serialize};

use crate::furigana::{furigana, hiragana_line, RubySegment};
use crate::lang;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum Side {
    /// Người nói ngôn ngữ A (vd tiếng Việt)
    A,
    /// Người nói ngôn ngữ B (vd tiếng Nhật)
    B,
    /// Ngôn ngữ ngoài cặp đã chọn
    Other,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Turn {
    pub id: u64,
    pub lang: String,
    pub original: String,
    #[serde(skip)]
    pub original_partial: String,
    pub translation: String,
    #[serde(skip)]
    pub translation_partial: String,
    /// Câu gốc đã kết thúc (gặp <end> hoặc engine báo hoàn tất).
    pub closed: bool,
    pub created_ms: u64,
}

impl Turn {
    pub fn is_empty(&self) -> bool {
        self.original.trim().is_empty()
            && self.original_partial.trim().is_empty()
            && self.translation.trim().is_empty()
            && self.translation_partial.trim().is_empty()
    }
}

/// Dữ liệu một lượt gửi sang giao diện (Swift / Kotlin / web).
#[derive(Debug, Clone, uniffi::Record, Serialize)]
pub struct TurnView {
    pub id: u64,
    pub side: Side,
    /// Mã ngôn ngữ câu gốc đã nhận diện.
    pub lang: String,
    /// Mã ngôn ngữ bản dịch.
    pub target_lang: String,
    pub original: String,
    pub original_partial: String,
    pub translation: String,
    pub translation_partial: String,
    /// Furigana (chỉ khi ngôn ngữ là tiếng Nhật), cho phần đã chốt + phần tạm.
    pub original_ruby: Vec<RubySegment>,
    pub original_partial_ruby: Vec<RubySegment>,
    pub translation_ruby: Vec<RubySegment>,
    pub translation_partial_ruby: Vec<RubySegment>,
    /// Dòng hiragana đầy đủ cho phần tiếng Nhật (gốc hoặc dịch).
    pub original_hiragana: String,
    pub translation_hiragana: String,
    pub closed: bool,
    pub empty: bool,
}

pub struct Conversation {
    pub lang_a: String,
    pub lang_b: String,
    pub turns: Vec<Turn>,
    next_id: u64,
    /// Engine offline: lượt đang nói dở (chưa chốt).
    live: Option<u64>,
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Token Soniox (chỉ các trường cần dùng).
#[derive(Debug, Clone, Deserialize, Default)]
pub struct SonioxToken {
    pub text: String,
    #[serde(default)]
    pub is_final: bool,
    #[serde(default)]
    pub language: Option<String>,
    #[serde(default)]
    pub source_language: Option<String>,
    #[serde(default)]
    pub translation_status: Option<String>,
}

impl Conversation {
    pub fn new(lang_a: &str, lang_b: &str) -> Self {
        Self { lang_a: lang_a.into(), lang_b: lang_b.into(), turns: Vec::new(), next_id: 1, live: None }
    }

    pub fn from_turns(lang_a: &str, lang_b: &str, turns: Vec<Turn>) -> Self {
        let next_id = turns.iter().map(|t| t.id).max().unwrap_or(0) + 1;
        Self { lang_a: lang_a.into(), lang_b: lang_b.into(), turns, next_id, live: None }
    }

    pub fn side_of(&self, lang: &str) -> Side {
        if lang == self.lang_a {
            Side::A
        } else if lang == self.lang_b {
            Side::B
        } else {
            Side::Other
        }
    }

    pub fn target_of(&self, lang: &str) -> String {
        if lang == self.lang_a {
            self.lang_b.clone()
        } else if lang == self.lang_b {
            self.lang_a.clone()
        } else {
            String::new()
        }
    }

    pub fn new_turn(&mut self, lang: &str) -> usize {
        let t = Turn { id: self.next_id, lang: lang.into(), created_ms: now_ms(), ..Default::default() };
        self.next_id += 1;
        self.turns.push(t);
        self.turns.len() - 1
    }

    pub fn index_of(&self, id: u64) -> Option<usize> {
        self.turns.iter().position(|t| t.id == id)
    }

    /// Đóng mọi phần tạm (khi dừng phiên): phần tạm chuyển thành phần chốt.
    pub fn flush_partials(&mut self) -> Vec<u64> {
        let mut changed = Vec::new();
        for t in self.turns.iter_mut() {
            let mut c = false;
            if !t.original_partial.is_empty() {
                let p = std::mem::take(&mut t.original_partial);
                t.original.push_str(&p);
                c = true;
            }
            if !t.translation_partial.is_empty() {
                let p = std::mem::take(&mut t.translation_partial);
                t.translation.push_str(&p);
                c = true;
            }
            if !t.closed {
                t.closed = true;
                c = true;
            }
            if c {
                changed.push(t.id);
            }
        }
        changed
    }

    /// Xử lý một gói token Soniox (chế độ two_way). Trả về id các lượt bị thay đổi.
    ///
    /// Quy tắc:
    /// - Token non-final bị thay thế ở mỗi gói ⇒ xoá mọi phần tạm trước khi áp dụng.
    /// - Token gốc (original/none): thuộc lượt hiện tại; mở lượt mới khi lượt
    ///   hiện tại đã đóng (<end>) hoặc đổi ngôn ngữ.
    /// - Token dịch (translation): gắn vào lượt gần nhất có ngôn ngữ ==
    ///   source_language (bản dịch có thể đến trễ sau khi người kia đã nói).
    pub fn apply_soniox(&mut self, tokens: &[SonioxToken]) -> Vec<u64> {
        let mut changed: Vec<u64> = Vec::new();
        let mark = |changed: &mut Vec<u64>, id: u64| {
            if !changed.contains(&id) {
                changed.push(id)
            }
        };

        for t in self.turns.iter_mut() {
            if !t.original_partial.is_empty() || !t.translation_partial.is_empty() {
                t.original_partial.clear();
                t.translation_partial.clear();
                mark(&mut changed, t.id);
            }
        }

        for tok in tokens {
            if tok.text == "<end>" {
                if let Some(t) = self.turns.last_mut() {
                    if !t.closed && !t.original.trim().is_empty() {
                        t.closed = true;
                        mark(&mut changed, t.id);
                    }
                }
                continue;
            }
            if tok.text == "<fin>" || tok.text.is_empty() {
                continue;
            }
            let status = tok.translation_status.as_deref().unwrap_or("none");

            if status == "translation" {
                let src = tok.source_language.as_deref().map(lang::normalize).unwrap_or_default();
                let idx = self
                    .turns
                    .iter()
                    .rposition(|t| !src.is_empty() && t.lang == src)
                    .or_else(|| if self.turns.is_empty() { None } else { Some(self.turns.len() - 1) });
                let Some(idx) = idx else { continue };
                let t = &mut self.turns[idx];
                if tok.is_final {
                    t.translation.push_str(&tok.text);
                } else {
                    t.translation_partial.push_str(&tok.text);
                }
                mark(&mut changed, t.id);
                continue;
            }

            // Token gốc.
            let tok_lang = tok.language.as_deref().map(lang::normalize).unwrap_or_default();
            let cur_lang = self.turns.last().map(|t| t.lang.clone()).unwrap_or_default();
            let lang_code = if tok_lang.is_empty() { cur_lang.clone() } else { tok_lang.clone() };

            let idx = match self.turns.last() {
                None => self.new_turn(&lang_code),
                Some(t) => {
                    let has_final = !t.original.trim().is_empty();
                    let whitespace = tok.text.trim().is_empty();
                    if t.is_empty() {
                        // Lượt rỗng (chỉ có phần tạm bị xoá) ⇒ dùng lại.
                        self.turns.len() - 1
                    } else if t.closed && !whitespace {
                        self.new_turn(&lang_code)
                    } else if has_final && !tok_lang.is_empty() && tok_lang != t.lang && tok.is_final && !whitespace {
                        // Đổi ngôn ngữ giữa chừng ⇒ người kia đang nói.
                        let i = self.turns.len() - 1;
                        self.turns[i].closed = true;
                        let id = self.turns[i].id;
                        mark(&mut changed, id);
                        self.new_turn(&lang_code)
                    } else {
                        self.turns.len() - 1
                    }
                }
            };
            let t = &mut self.turns[idx];
            if t.original.trim().is_empty() && !lang_code.is_empty() {
                // Ngôn ngữ của lượt lấy theo token gốc đầu tiên đã có ngôn ngữ.
                t.lang = lang_code.clone();
            }
            if tok.is_final {
                t.original.push_str(&tok.text);
            } else {
                t.original_partial.push_str(&tok.text);
            }
            mark(&mut changed, t.id);
        }

        // Ngôn ngữ ngoài cặp ⇒ đoán lại theo chữ viết.
        let (a, b) = (self.lang_a.clone(), self.lang_b.clone());
        for id in &changed {
            if let Some(i) = self.index_of(*id) {
                let t = &mut self.turns[i];
                if t.lang != a && t.lang != b {
                    let text = format!("{}{}", t.original, t.original_partial);
                    if let Some(g) = lang::resolve_in_pair(&t.lang, &text, &a, &b) {
                        t.lang = g;
                    }
                }
            }
        }
        changed
    }

    // ---------- Engine offline (nhận dạng/dịch chạy trên máy, phía Swift) ----------

    fn live_index(&mut self, lang: &str) -> usize {
        if let Some(id) = self.live {
            if let Some(i) = self.index_of(id) {
                return i;
            }
        }
        let i = self.new_turn(lang);
        self.live = Some(self.turns[i].id);
        i
    }

    /// Cập nhật chữ đang nhận dạng (chưa chốt) của lượt hiện tại.
    pub fn local_partial(&mut self, lang: &str, text: &str) -> u64 {
        let lang = lang::normalize(lang);
        let i = self.live_index(&lang);
        let t = &mut self.turns[i];
        if !lang.is_empty() {
            t.lang = lang;
        }
        t.original_partial = text.to_string();
        t.id
    }

    /// Chốt câu: gán ngôn ngữ đã nhận biết + chữ cuối cùng. Trả về id lượt
    /// (0 nếu câu rỗng — lượt tạm bị bỏ).
    pub fn local_commit(&mut self, lang: &str, text: &str) -> u64 {
        let lang = lang::normalize(lang);
        let text = text.trim();
        let i = self.live_index(&lang);
        self.live = None;
        let target_known = !self.target_of(&lang).is_empty();
        let t = &mut self.turns[i];
        t.original_partial.clear();
        if text.is_empty() {
            t.closed = true;
            return 0;
        }
        t.lang = lang;
        t.original = text.to_string();
        t.closed = true;
        if target_known {
            t.translation_partial = "…".into();
        }
        t.id
    }

    /// Gắn bản dịch cho một lượt đã chốt.
    pub fn local_translation(&mut self, id: u64, text: &str) -> bool {
        let Some(i) = self.index_of(id) else { return false };
        let t = &mut self.turns[i];
        t.translation = text.trim().to_string();
        t.translation_partial.clear();
        true
    }

    /// Bản dịch tạm (hiện mờ) — vd Apple dịch nhanh trước, hoặc TranslateGemma đang sinh chữ.
    /// Bỏ qua nếu lượt đã có bản dịch chính thức.
    pub fn local_translation_partial(&mut self, id: u64, text: &str) -> bool {
        let Some(i) = self.index_of(id) else { return false };
        let t = &mut self.turns[i];
        if !t.translation.is_empty() || t.original.is_empty() {
            return false;
        }
        let text = text.trim();
        t.translation_partial = if text.is_empty() { "…".into() } else { text.to_string() };
        true
    }

    /// Sửa lại câu (vd đổi ngôn ngữ khi nhận biết nhầm): thay ngôn ngữ + chữ gốc,
    /// xoá bản dịch cũ để chờ dịch lại.
    pub fn local_replace(&mut self, id: u64, lang: &str, text: &str) -> bool {
        let lang = lang::normalize(lang);
        let Some(i) = self.index_of(id) else { return false };
        let target_known = !self.target_of(&lang).is_empty();
        let t = &mut self.turns[i];
        t.lang = lang;
        t.original = text.trim().to_string();
        t.translation.clear();
        // Chữ rỗng (chỉ có tiếng ồn) ⇒ lượt trở thành rỗng và bị ẩn.
        t.translation_partial = if target_known && !t.original.is_empty() { "…".into() } else { String::new() };
        true
    }

    pub fn view(&self, id: u64) -> Option<TurnView> {
        let t = self.turns.iter().find(|t| t.id == id)?;
        Some(self.make_view(t))
    }

    pub fn views(&self) -> Vec<TurnView> {
        self.turns.iter().map(|t| self.make_view(t)).collect()
    }

    fn make_view(&self, t: &Turn) -> TurnView {
        let target = self.target_of(&t.lang);
        let ruby = |code: &str, s: &str| if code == "ja" && !s.is_empty() { furigana(s) } else { Vec::new() };
        let hira = |code: &str, a: &str, b: &str| {
            if code == "ja" {
                hiragana_line(&format!("{a}{b}"))
            } else {
                String::new()
            }
        };
        TurnView {
            id: t.id,
            side: self.side_of(&t.lang),
            lang: t.lang.clone(),
            target_lang: target.clone(),
            original: t.original.trim_start().to_string(),
            original_partial: t.original_partial.clone(),
            translation: t.translation.trim_start().to_string(),
            translation_partial: t.translation_partial.clone(),
            original_ruby: ruby(&t.lang, t.original.trim_start()),
            original_partial_ruby: ruby(&t.lang, &t.original_partial),
            translation_ruby: ruby(&target, t.translation.trim_start()),
            translation_partial_ruby: ruby(&target, &t.translation_partial),
            original_hiragana: hira(&t.lang, t.original.trim_start(), &t.original_partial),
            translation_hiragana: hira(&target, t.translation.trim_start(), &t.translation_partial),
            closed: t.closed,
            empty: t.is_empty(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn o(text: &str, lang: &str, fin: bool) -> SonioxToken {
        SonioxToken {
            text: text.into(),
            is_final: fin,
            language: Some(lang.into()),
            source_language: None,
            translation_status: Some("original".into()),
        }
    }
    fn tr(text: &str, src: &str, tgt: &str, fin: bool) -> SonioxToken {
        SonioxToken {
            text: text.into(),
            is_final: fin,
            language: Some(tgt.into()),
            source_language: Some(src.into()),
            translation_status: Some("translation".into()),
        }
    }
    fn end() -> SonioxToken {
        SonioxToken { text: "<end>".into(), is_final: true, ..Default::default() }
    }

    #[test]
    fn two_way_flow() {
        let mut c = Conversation::new("vi", "ja");
        // Người Việt nói, có phần tạm.
        c.apply_soniox(&[o("Xin", "vi", true), o(" chào", "vi", false)]);
        assert_eq!(c.turns.len(), 1);
        assert_eq!(c.turns[0].original_partial, " chào");
        c.apply_soniox(&[o(" chào", "vi", true), tr("こんにちは", "vi", "ja", true), end()]);
        assert_eq!(c.turns[0].original, "Xin chào");
        assert_eq!(c.turns[0].original_partial, "");
        assert!(c.turns[0].closed);

        // Người Nhật trả lời; bản dịch của câu trước đến trễ.
        c.apply_soniox(&[o("はい", "ja", true), tr("。", "vi", "ja", true)]);
        assert_eq!(c.turns.len(), 2);
        assert_eq!(c.turns[0].translation, "こんにちは。");
        assert_eq!(c.turns[1].lang, "ja");
        c.apply_soniox(&[tr("Vâng", "ja", "vi", true), end()]);
        assert_eq!(c.turns[1].translation, "Vâng");

        let v = c.view(2).unwrap();
        assert_eq!(v.side, Side::B);
        assert_eq!(v.target_lang, "vi");
        let v1 = c.view(1).unwrap();
        assert_eq!(v1.side, Side::A);
        assert_eq!(v1.translation_hiragana, "こんにちは。");
    }

    #[test]
    fn language_switch_without_end() {
        let mut c = Conversation::new("vi", "ja");
        c.apply_soniox(&[o("Cảm ơn", "vi", true)]);
        c.apply_soniox(&[o("どういたしまして", "ja", true)]);
        assert_eq!(c.turns.len(), 2);
        assert!(c.turns[0].closed);
    }

    #[test]
    fn partial_only_turn_is_reused() {
        let mut c = Conversation::new("vi", "ja");
        c.apply_soniox(&[o("A", "vi", true), end()]);
        c.apply_soniox(&[o("え", "ja", false)]);
        assert_eq!(c.turns.len(), 2);
        c.apply_soniox(&[o("ええと", "ja", false)]);
        assert_eq!(c.turns.len(), 2);
        assert_eq!(c.turns[1].original_partial, "ええと");
    }

    #[test]
    fn furigana_in_view() {
        let mut c = Conversation::new("vi", "ja");
        c.apply_soniox(&[o("日本語", "ja", true), end()]);
        let v = c.view(1).unwrap();
        assert_eq!(v.original_ruby[0].reading.as_deref(), Some("にほんご"));
        assert_eq!(v.original_hiragana, "にほんご");
    }
}

#[cfg(test)]
mod local_tests {
    use super::*;

    #[test]
    fn offline_flow() {
        let mut c = Conversation::new("vi", "ja");
        let id = c.local_partial("vi", "xin");
        assert_eq!(c.local_partial("vi", "xin chào"), id);
        assert_eq!(c.turns[0].original_partial, "xin chào");
        let id2 = c.local_commit("ja", " こんにちは ");
        assert_eq!(id2, id);
        let v = c.view(id).unwrap();
        assert_eq!(v.side, Side::B);
        assert_eq!(v.target_lang, "vi");
        assert_eq!(v.original, "こんにちは");
        assert_eq!(v.translation_partial, "…");
        assert!(c.local_translation(id, "Xin chào"));
        assert_eq!(c.view(id).unwrap().translation, "Xin chào");
        // lượt mới sau khi chốt
        let id3 = c.local_partial("vi", "a");
        assert_ne!(id3, id);
        assert_eq!(c.local_commit("vi", "  "), 0);
        assert!(c.view(id3).unwrap().empty);
        // sửa ngôn ngữ
        assert!(c.local_replace(id, "vi", "Cảm ơn"));
        let v = c.view(id).unwrap();
        assert_eq!((v.side, v.target_lang.as_str(), v.translation.as_str()), (Side::A, "ja", ""));
        assert!(c.local_replace(id, "vi", ""));
        assert!(c.view(id).unwrap().empty);
    }
}

#[cfg(test)]
mod json_tests {
    use super::*;
    #[test]
    fn turn_json_fields() {
        let mut c = Conversation::new("vi", "ja");
        c.apply_soniox(&[SonioxToken { text: "日本".into(), is_final: true, language: Some("ja".into()), translation_status: Some("original".into()), ..Default::default() }]);
        let v = serde_json::to_value(c.view(1).unwrap()).unwrap();
        for k in ["id", "side", "lang", "target_lang", "original", "original_partial", "translation", "translation_partial",
                  "original_ruby", "original_partial_ruby", "translation_ruby", "translation_partial_ruby",
                  "original_hiragana", "translation_hiragana", "closed", "empty"] {
            assert!(v.get(k).is_some(), "missing {k}");
        }
        assert_eq!(v["side"], "B");
        assert_eq!(v["original_ruby"][0]["reading"], "にほん");
    }
}
