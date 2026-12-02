//! Sinh furigana (hiragana trên kanji) bằng từ điển IPADIC nhúng sẵn (lindera),
//! chạy offline hoàn toàn trên máy.

use std::borrow::Cow;
use std::sync::OnceLock;

use lindera::dictionary::load_dictionary;
use lindera::mode::Mode;
use lindera::segmenter::Segmenter;

/// Một đoạn chữ; `reading` chỉ có khi `surface` chứa kanji.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
pub struct RubySegment {
    pub surface: String,
    pub reading: Option<String>,
}

fn segmenter() -> Option<&'static Segmenter> {
    static SEG: OnceLock<Option<Segmenter>> = OnceLock::new();
    SEG.get_or_init(|| {
        load_dictionary("embedded://ipadic")
            .ok()
            .map(|d| Segmenter::new(Mode::Normal, d, None))
    })
    .as_ref()
}

pub fn is_kanji(c: char) -> bool {
    matches!(c, '\u{4E00}'..='\u{9FFF}' | '\u{3400}'..='\u{4DBF}' | '\u{F900}'..='\u{FAFF}' | '々' | '〆' | 'ヶ')
}

fn is_kana(c: char) -> bool {
    matches!(c, '\u{3041}'..='\u{3096}' | '\u{30A1}'..='\u{30FA}' | 'ー')
}

/// Katakana → hiragana (giữ nguyên ký tự khác).
pub fn to_hiragana(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '\u{30A1}'..='\u{30F6}' => char::from_u32(c as u32 - 0x60).unwrap_or(c),
            _ => c,
        })
        .collect()
}

/// Ghép furigana cho một từ: tách kana (okurigana) ra khỏi phần kanji.
/// vd 食べる/たべる → [食(た), べる]; ご飯/ごはん → [ご, 飯(はん)].
fn align_word(surface: &str, reading_hira: &str) -> Vec<RubySegment> {
    // Chia surface thành các khúc kanji / không-kanji.
    let mut runs: Vec<(bool, String)> = Vec::new();
    for c in surface.chars() {
        let k = is_kanji(c);
        match runs.last_mut() {
            Some((kk, s)) if *kk == k => s.push(c),
            _ => runs.push((k, c.to_string())),
        }
    }
    let reading: Vec<char> = reading_hira.chars().collect();

    // Khớp quay lui: khúc kana phải khớp đúng (so sánh dạng hiragana),
    // khúc kanji ăn ≥1 ký tự của reading.
    fn solve(runs: &[(bool, String)], reading: &[char], out: &mut Vec<String>) -> bool {
        let Some(((is_k, text), rest)) = runs.split_first() else {
            return reading.is_empty();
        };
        if !*is_k {
            let want: Vec<char> = to_hiragana(text).chars().collect();
            if reading.len() >= want.len() && reading[..want.len()] == want[..] {
                out.push(String::new());
                if solve(rest, &reading[want.len()..], out) {
                    return true;
                }
                out.pop();
            }
            return false;
        }
        for n in 1..=reading.len() {
            out.push(reading[..n].iter().collect());
            if solve(rest, &reading[n..], out) {
                return true;
            }
            out.pop();
        }
        false
    }

    let mut readings = Vec::new();
    if solve(&runs, &reading, &mut readings) {
        runs.into_iter()
            .zip(readings)
            .map(|((k, s), r)| RubySegment { surface: s, reading: if k { Some(r) } else { None } })
            .collect()
    } else {
        // Không khớp được (vd đọc đặc biệt): gắn cả từ.
        vec![RubySegment { surface: surface.to_string(), reading: Some(reading_hira.to_string()) }]
    }
}

/// Cách đọc thông dụng trong hội thoại khác với IPADIC.
fn reading_override(surface: &str) -> Option<&'static str> {
    match surface {
        "日本" => Some("ニホン"),
        "日本人" => Some("ニホンジン"),
        "今日" => Some("キョウ"),
        "明日" => Some("アシタ"),
        "昨日" => Some("キノウ"),
        "一人" => Some("ヒトリ"),
        "二人" => Some("フタリ"),
        "大人" => Some("オトナ"),
        "私" => Some("ワタシ"),
        _ => None,
    }
}

/// Tách câu tiếng Nhật thành các đoạn có furigana. Giữ nguyên toàn bộ ký tự
/// gốc (kể cả khoảng trắng). Các đoạn không có kanji được gộp lại cho gọn.
pub fn furigana(text: &str) -> Vec<RubySegment> {
    let mut out: Vec<RubySegment> = Vec::new();
    let push_plain = |out: &mut Vec<RubySegment>, s: &str| {
        if s.is_empty() {
            return;
        }
        match out.last_mut() {
            Some(last) if last.reading.is_none() => last.surface.push_str(s),
            _ => out.push(RubySegment { surface: s.to_string(), reading: None }),
        }
    };

    if !text.chars().any(is_kanji) {
        push_plain(&mut out, text);
        return out;
    }
    let Some(seg) = segmenter() else {
        push_plain(&mut out, text);
        return out;
    };
    let Ok(mut tokens) = seg.segment(Cow::Borrowed(text)) else {
        push_plain(&mut out, text);
        return out;
    };

    let mut cursor = 0usize; // byte offset trong text
    for tok in tokens.iter_mut() {
        let surface = tok.surface.to_string();
        // Tìm vị trí token trong text gốc (lindera bỏ qua khoảng trắng).
        let Some(rel) = text[cursor..].find(&surface) else { continue };
        push_plain(&mut out, &text[cursor..cursor + rel]);
        cursor += rel + surface.len();

        if !surface.chars().any(is_kanji) {
            push_plain(&mut out, &surface);
            continue;
        }
        let reading = match reading_override(&surface) {
            Some(r) => r.to_string(),
            None => tok.get_detail(7).map(|s| s.to_string()).unwrap_or_default(),
        };
        let reading_ok = !reading.is_empty() && reading != "*" && reading.chars().all(|c| is_kana(c));
        if !reading_ok {
            push_plain(&mut out, &surface);
            continue;
        }
        for s in align_word(&surface, &to_hiragana(&reading)) {
            if s.reading.is_some() {
                out.push(s);
            } else {
                push_plain(&mut out, &s.surface);
            }
        }
    }
    push_plain(&mut out, &text[cursor..]);
    out
}

/// Toàn bộ câu đổi sang hiragana (dòng phiên âm đầy đủ).
pub fn hiragana_line(text: &str) -> String {
    furigana(text)
        .into_iter()
        .map(|s| s.reading.unwrap_or_else(|| to_hiragana(&s.surface)))
        .collect()
}

#[uniffi::export]
pub fn japanese_ruby(text: String) -> Vec<RubySegment> {
    furigana(&text)
}

#[uniffi::export]
pub fn japanese_hiragana(text: String) -> String {
    hiragana_line(&text)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn render(v: &[RubySegment]) -> String {
        v.iter()
            .map(|s| match &s.reading {
                Some(r) => format!("{}({})", s.surface, r),
                None => s.surface.clone(),
            })
            .collect()
    }

    #[test]
    fn sentences() {
        assert_eq!(
            render(&furigana("今日は東京で美味しいご飯を食べました。")),
            "今日(きょう)は東京(とうきょう)で美味(おい)しいご飯(はん)を食(た)べました。"
        );
        assert_eq!(render(&furigana("ベトナムから来ました")), "ベトナムから来(き)ました");
        assert_eq!(render(&furigana("ありがとう")), "ありがとう");
        // giữ khoảng trắng và chữ Latin
        assert_eq!(render(&furigana("iPhone 15を買う")), "iPhone 15を買(か)う");
    }

    #[test]
    fn align() {
        assert_eq!(render(&align_word("取り扱い", "とりあつかい")), "取(と)り扱(あつか)い");
        assert_eq!(render(&align_word("お茶", "おちゃ")), "お茶(ちゃ)");
    }

    #[test]
    fn hira() {
        assert_eq!(hiragana_line("日本語を勉強します"), "にほんごをべんきょうします");
    }
}
