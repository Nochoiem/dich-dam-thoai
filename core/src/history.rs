//! Lưu lịch sử hội thoại: mỗi cuộc hội thoại là 1 file JSON trong thư mục app.

use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::conversation::{Conversation, Turn, TurnView};
use crate::DichError;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionRecord {
    pub id: String,
    pub started_ms: u64,
    pub updated_ms: u64,
    pub engine: String,
    pub lang_a: String,
    pub lang_b: String,
    pub turns: Vec<Turn>,
}

#[derive(Debug, Clone, uniffi::Record, Serialize)]
pub struct SessionSummary {
    pub id: String,
    pub started_ms: u64,
    pub updated_ms: u64,
    pub engine: String,
    pub lang_a: String,
    pub lang_b: String,
    pub turn_count: u32,
    /// Câu đầu tiên để làm tiêu đề.
    pub preview: String,
}

#[derive(Debug, Clone, uniffi::Record, Serialize)]
pub struct SessionDetail {
    pub summary: SessionSummary,
    pub turns: Vec<TurnView>,
}

fn file_of(dir: &str, id: &str) -> PathBuf {
    // id chỉ gồm chữ số (timestamp) ⇒ không có rủi ro path traversal; lọc thêm cho chắc.
    let safe: String = id.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').collect();
    Path::new(dir).join(format!("{safe}.json"))
}

pub fn save(dir: &str, rec: &SessionRecord) -> Result<(), DichError> {
    fs::create_dir_all(dir).map_err(|e| DichError::Storage { msg: e.to_string() })?;
    let mut rec = rec.clone();
    rec.turns.retain(|t| !t.original.trim().is_empty() || !t.translation.trim().is_empty());
    if rec.turns.is_empty() {
        return Ok(());
    }
    let json = serde_json::to_vec_pretty(&rec).map_err(|e| DichError::Storage { msg: e.to_string() })?;
    let path = file_of(dir, &rec.id);
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, json).map_err(|e| DichError::Storage { msg: e.to_string() })?;
    fs::rename(&tmp, &path).map_err(|e| DichError::Storage { msg: e.to_string() })?;
    Ok(())
}

fn load(dir: &str, id: &str) -> Result<SessionRecord, DichError> {
    let data = fs::read(file_of(dir, id)).map_err(|e| DichError::Storage { msg: e.to_string() })?;
    serde_json::from_slice(&data).map_err(|e| DichError::Storage { msg: e.to_string() })
}

fn summary(r: &SessionRecord) -> SessionSummary {
    let preview = r
        .turns
        .iter()
        .find(|t| !t.original.trim().is_empty())
        .map(|t| t.original.trim().chars().take(80).collect())
        .unwrap_or_default();
    SessionSummary {
        id: r.id.clone(),
        started_ms: r.started_ms,
        updated_ms: r.updated_ms,
        engine: r.engine.clone(),
        lang_a: r.lang_a.clone(),
        lang_b: r.lang_b.clone(),
        turn_count: r.turns.len() as u32,
        preview,
    }
}

/// Danh sách hội thoại đã lưu, mới nhất trước.
#[uniffi::export]
pub fn list_sessions(dir: String) -> Vec<SessionSummary> {
    let Ok(rd) = fs::read_dir(&dir) else { return Vec::new() };
    let mut out: Vec<SessionSummary> = rd
        .filter_map(|e| e.ok())
        .filter(|e| e.path().extension().and_then(|x| x.to_str()) == Some("json"))
        .filter_map(|e| fs::read(e.path()).ok())
        .filter_map(|d| serde_json::from_slice::<SessionRecord>(&d).ok())
        .map(|r| summary(&r))
        .collect();
    out.sort_by(|a, b| b.started_ms.cmp(&a.started_ms));
    out
}

#[uniffi::export]
pub fn load_session(dir: String, id: String) -> Result<SessionDetail, DichError> {
    let r = load(&dir, &id)?;
    let conv = Conversation::from_turns(&r.lang_a, &r.lang_b, r.turns.clone());
    Ok(SessionDetail { summary: summary(&r), turns: conv.views() })
}

#[uniffi::export]
pub fn delete_session(dir: String, id: String) -> Result<(), DichError> {
    fs::remove_file(file_of(&dir, &id)).map_err(|e| DichError::Storage { msg: e.to_string() })
}

/// Xuất hội thoại thành văn bản (để Copy / Chia sẻ).
#[uniffi::export]
pub fn export_session_text(dir: String, id: String) -> Result<String, DichError> {
    let r = load(&dir, &id)?;
    let mut s = String::new();
    for t in &r.turns {
        let label = t.lang.to_uppercase();
        s.push_str(&format!("[{label}] {}\n", t.original.trim()));
        if !t.translation.trim().is_empty() {
            s.push_str(&format!("  → {}\n", t.translation.trim()));
        }
        s.push('\n');
    }
    Ok(s)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip() {
        let dir = std::env::temp_dir().join(format!("dich-test-{}", std::process::id()));
        let dir = dir.to_str().unwrap().to_string();
        let rec = SessionRecord {
            id: "123".into(),
            started_ms: 1,
            updated_ms: 2,
            engine: "soniox".into(),
            lang_a: "vi".into(),
            lang_b: "ja".into(),
            turns: vec![Turn {
                id: 1,
                lang: "ja".into(),
                original: "日本".into(),
                translation: "Nhật Bản".into(),
                closed: true,
                ..Default::default()
            }],
        };
        save(&dir, &rec).unwrap();
        let list = list_sessions(dir.clone());
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].preview, "日本");
        let d = load_session(dir.clone(), "123".into()).unwrap();
        assert_eq!(d.turns[0].original_hiragana, "にほん");
        assert!(export_session_text(dir.clone(), "123".into()).unwrap().contains("→ Nhật Bản"));
        delete_session(dir.clone(), "123".into()).unwrap();
        assert!(list_sessions(dir).is_empty());
    }
}
