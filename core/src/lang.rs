//! Danh sách ngôn ngữ + đoán ngôn ngữ theo chữ viết (dùng khi engine trả về
//! ngôn ngữ ngoài cặp đã chọn hoặc không trả về).

#[derive(Debug, Clone, uniffi::Record, serde::Serialize)]
pub struct Language {
    /// Mã ISO-639-1 (Soniox/Qwen dùng chung).
    pub code: String,
    /// Tên hiển thị tiếng Việt.
    pub name: String,
}

const LANGS: &[(&str, &str)] = &[
    ("vi", "Tiếng Việt"),
    ("ja", "Tiếng Nhật"),
    ("en", "Tiếng Anh"),
    ("zh", "Tiếng Trung"),
    ("ko", "Tiếng Hàn"),
    ("th", "Tiếng Thái"),
    ("id", "Tiếng Indonesia"),
    ("ms", "Tiếng Mã Lai"),
    ("tl", "Tiếng Philippines"),
    ("fr", "Tiếng Pháp"),
    ("de", "Tiếng Đức"),
    ("es", "Tiếng Tây Ban Nha"),
    ("pt", "Tiếng Bồ Đào Nha"),
    ("it", "Tiếng Ý"),
    ("ru", "Tiếng Nga"),
    ("hi", "Tiếng Hindi"),
];

#[uniffi::export]
pub fn supported_languages() -> Vec<Language> {
    LANGS
        .iter()
        .map(|(c, n)| Language { code: c.to_string(), name: n.to_string() })
        .collect()
}

pub fn english_name(code: &str) -> &'static str {
    match code {
        "vi" => "Vietnamese",
        "ja" => "Japanese",
        "en" => "English",
        "zh" => "Chinese",
        "ko" => "Korean",
        "th" => "Thai",
        "id" => "Indonesian",
        "ms" => "Malay",
        "tl" => "Filipino",
        "fr" => "French",
        "de" => "German",
        "es" => "Spanish",
        "pt" => "Portuguese",
        "it" => "Italian",
        "ru" => "Russian",
        "hi" => "Hindi",
        _ => "the other language",
    }
}

/// Chuẩn hoá mã ngôn ngữ trả về từ engine ("ja-JP", "JA", "cmn"...) về 2 ký tự.
pub fn normalize(code: &str) -> String {
    let c = code.trim().to_ascii_lowercase();
    let base = c.split(['-', '_']).next().unwrap_or("").to_string();
    match base.as_str() {
        "cmn" | "yue" => "zh".into(),
        "fil" => "tl".into(),
        "jp" => "ja".into(),
        _ => base,
    }
}

fn is_kana(c: char) -> bool {
    matches!(c, '\u{3040}'..='\u{309F}' | '\u{30A0}'..='\u{30FF}' | '\u{31F0}'..='\u{31FF}')
}
fn is_han(c: char) -> bool {
    matches!(c, '\u{4E00}'..='\u{9FFF}' | '\u{3400}'..='\u{4DBF}')
}
fn is_hangul(c: char) -> bool {
    matches!(c, '\u{AC00}'..='\u{D7AF}' | '\u{1100}'..='\u{11FF}')
}
fn is_thai(c: char) -> bool {
    matches!(c, '\u{0E00}'..='\u{0E7F}')
}
fn is_cyrillic(c: char) -> bool {
    matches!(c, '\u{0400}'..='\u{04FF}')
}
fn is_devanagari(c: char) -> bool {
    matches!(c, '\u{0900}'..='\u{097F}')
}
/// Ký tự đặc trưng tiếng Việt (ă â đ ê ô ơ ư và các dấu thanh tổ hợp sẵn).
fn is_viet(c: char) -> bool {
    matches!(c.to_lowercase().next().unwrap_or(c),
        'ă' | 'â' | 'đ' | 'ê' | 'ô' | 'ơ' | 'ư' |
        '\u{1EA0}'..='\u{1EF9}' | 'à' | 'á' | 'ã' | 'è' | 'é' | 'ì' | 'í' | 'ò' | 'ó' | 'ù' | 'ú' | 'ý')
}

/// Đoán ngôn ngữ theo chữ viết, chỉ trả về mã nằm trong cặp (a, b).
pub fn guess_in_pair(text: &str, a: &str, b: &str) -> Option<String> {
    let mut kana = 0;
    let mut han = 0;
    let mut hangul = 0;
    let mut thai = 0;
    let mut cyr = 0;
    let mut deva = 0;
    let mut viet = 0;
    let mut latin = 0;
    for c in text.chars() {
        if is_kana(c) {
            kana += 1
        } else if is_han(c) {
            han += 1
        } else if is_hangul(c) {
            hangul += 1
        } else if is_thai(c) {
            thai += 1
        } else if is_cyrillic(c) {
            cyr += 1
        } else if is_devanagari(c) {
            deva += 1
        } else if is_viet(c) {
            viet += 1;
            latin += 1
        } else if c.is_ascii_alphabetic() {
            latin += 1
        }
    }
    let pair = [a, b];
    let has = |code: &str| pair.contains(&code);
    let pick = |code: &str| if has(code) { Some(code.to_string()) } else { None };

    if kana > 0 {
        return pick("ja");
    }
    if hangul > 0 {
        return pick("ko");
    }
    if thai > 0 {
        return pick("th");
    }
    if cyr > 0 {
        return pick("ru");
    }
    if deva > 0 {
        return pick("hi");
    }
    if han > 0 {
        // Chỉ có chữ Hán: ưu tiên ngôn ngữ CJK có trong cặp.
        return pick("zh").or_else(|| pick("ja"));
    }
    if viet > 0 {
        return pick("vi");
    }
    if latin > 0 {
        // Chữ Latin không dấu: chọn ngôn ngữ Latin duy nhất trong cặp (nếu có).
        let latin_langs: Vec<&&str> =
            pair.iter().filter(|c| !matches!(**c, "ja" | "zh" | "ko" | "th" | "ru" | "hi")).collect();
        if latin_langs.len() == 1 {
            return Some(latin_langs[0].to_string());
        }
        // Cả hai đều Latin (vd vi-en): không dấu → nghiêng về tiếng không phải vi.
        if has("vi") {
            return pair.iter().find(|c| **c != "vi").map(|c| c.to_string());
        }
    }
    None
}

/// Quyết định ngôn ngữ cuối cùng của một câu trong cặp (a, b).
/// `detected` là mã engine trả về (có thể rỗng / ngoài cặp).
pub fn resolve_in_pair(detected: &str, text: &str, a: &str, b: &str) -> Option<String> {
    let d = normalize(detected);
    if d == a || d == b {
        return Some(d);
    }
    guess_in_pair(text, a, b)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn guesses() {
        assert_eq!(guess_in_pair("こんにちは", "vi", "ja").as_deref(), Some("ja"));
        assert_eq!(guess_in_pair("東京", "vi", "ja").as_deref(), Some("ja"));
        assert_eq!(guess_in_pair("Xin chào bạn", "vi", "ja").as_deref(), Some("vi"));
        assert_eq!(guess_in_pair("ok", "vi", "ja").as_deref(), Some("vi"));
        assert_eq!(guess_in_pair("hello", "vi", "en").as_deref(), Some("en"));
        assert_eq!(resolve_in_pair("ja-JP", "x", "vi", "ja").as_deref(), Some("ja"));
        assert_eq!(resolve_in_pair("zh", "今日は", "vi", "ja").as_deref(), Some("ja"));
    }
}
