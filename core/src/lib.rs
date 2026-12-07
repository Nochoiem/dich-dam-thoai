//! dichcore — lõi Rust của app "Dịch Đàm Thoại".
//!
//! Swift (iOS) chỉ lo: ghi âm micro → PCM 16 kHz mono s16le → `push_audio`,
//! và vẽ giao diện. Mọi thứ còn lại (WebSocket Soniox/Qwen, ghép câu, xác định
//! ngôn ngữ, dịch, furigana, lưu lịch sử) nằm ở đây.

uniffi::setup_scaffolding!();

pub mod conversation;
pub mod furigana;
pub mod history;
pub mod lang;
mod qwen;
mod soniox;

use std::sync::{Arc, Mutex};

use tokio::runtime::Runtime;
use tokio::sync::mpsc;

use conversation::{Conversation, TurnView};
use history::SessionRecord;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum DichError {
    #[error("Cấu hình không hợp lệ: {msg}")]
    Config { msg: String },
    #[error("Lỗi kết nối: {msg}")]
    Network { msg: String },
    #[error("Lỗi từ máy chủ: {msg}")]
    Api { msg: String },
    #[error("Lỗi lưu trữ: {msg}")]
    Storage { msg: String },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum EngineKind {
    /// Soniox stt-rt-v5, dịch 2 chiều có sẵn (two_way).
    Soniox,
    /// Qwen: qwen3-asr-flash-realtime (nhận dạng + nhận diện ngôn ngữ) + Qwen Plus dịch.
    Qwen,
    /// Offline: nhận dạng + dịch chạy trên máy (phía Swift/Kotlin) và đẩy kết quả
    /// vào bằng các hàm `local_*`; lõi Rust lo lượt nói, furigana, lịch sử.
    Local,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum QwenRegion {
    /// Singapore — dashscope-intl.aliyuncs.com (key tạo ở bản quốc tế)
    International,
    /// Bắc Kinh — dashscope.aliyuncs.com (key tạo ở bản Trung Quốc)
    ChinaMainland,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TranslatorConfig {
    pub engine: EngineKind,
    pub soniox_api_key: String,
    pub qwen_api_key: String,
    pub qwen_region: QwenRegion,
    /// Model dịch văn bản của Qwen, vd "qwen3.7-plus" hoặc "qwen-plus".
    pub qwen_translate_model: String,
    pub lang_a: String,
    pub lang_b: String,
    /// Thư mục lưu lịch sử (Swift truyền Documents/history).
    pub history_dir: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SessionStatus {
    Idle,
    Connecting,
    Listening,
    Reconnecting,
    Stopping,
}

/// Swift cài đặt protocol này để nhận sự kiện (được gọi từ luồng nền).
#[uniffi::export(with_foreign)]
pub trait TranslatorListener: Send + Sync {
    fn on_status(&self, status: SessionStatus);
    fn on_turn(&self, turn: TurnView);
    fn on_error(&self, message: String);
}

pub(crate) enum Cmd {
    Audio(Vec<u8>),
    Stop,
}

/// Ngữ cảnh dùng chung giữa các engine.
#[derive(Clone)]
pub(crate) struct Ctx {
    pub conv: Arc<Mutex<Conversation>>,
    pub listener: Arc<dyn TranslatorListener>,
}

impl Ctx {
    pub fn emit(&self, ids: &[u64]) {
        if ids.is_empty() {
            return;
        }
        let views: Vec<TurnView> = {
            let c = self.conv.lock().unwrap();
            ids.iter().filter_map(|id| c.view(*id)).collect()
        };
        for v in views {
            self.listener.on_turn(v);
        }
    }
    pub fn status(&self, s: SessionStatus) {
        self.listener.on_status(s);
    }
    pub fn error(&self, msg: impl Into<String>) {
        self.listener.on_error(msg.into());
    }
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Trạng thái dùng chung giữa Translator và task nền (không chứa Runtime,
/// để task nền không bao giờ là nơi drop Runtime).
struct Shared {
    cfg: TranslatorConfig,
    ctx: Ctx,
    tx: Mutex<Option<mpsc::Sender<Cmd>>>,
    session_id: String,
    started_ms: u64,
}

/// Một cuộc hội thoại. Có thể start/stop nhiều lần; các lượt nói được nối tiếp
/// và tự lưu vào lịch sử sau mỗi lần dừng.
#[derive(uniffi::Object)]
pub struct Translator {
    rt: Runtime,
    shared: Arc<Shared>,
}

#[uniffi::export]
impl Translator {
    #[uniffi::constructor]
    pub fn new(config: TranslatorConfig, listener: Arc<dyn TranslatorListener>) -> Result<Arc<Self>, DichError> {
        let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();
        let a = lang::normalize(&config.lang_a);
        let b = lang::normalize(&config.lang_b);
        if a.is_empty() || b.is_empty() || a == b {
            return Err(DichError::Config { msg: "Hãy chọn 2 ngôn ngữ khác nhau".into() });
        }
        match config.engine {
            EngineKind::Soniox if config.soniox_api_key.trim().is_empty() => {
                return Err(DichError::Config { msg: "Chưa nhập API key Soniox".into() })
            }
            EngineKind::Qwen if config.qwen_api_key.trim().is_empty() => {
                return Err(DichError::Config { msg: "Chưa nhập API key Qwen (DashScope)".into() })
            }
            _ => {}
        }
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .thread_name("dichcore")
            .build()
            .map_err(|e| DichError::Config { msg: e.to_string() })?;
        let mut cfg = config;
        cfg.lang_a = a.clone();
        cfg.lang_b = b.clone();
        let started = now_ms();
        Ok(Arc::new(Self {
            rt,
            shared: Arc::new(Shared {
                cfg,
                ctx: Ctx { conv: Arc::new(Mutex::new(Conversation::new(&a, &b))), listener },
                tx: Mutex::new(None),
                session_id: started.to_string(),
                started_ms: started,
            }),
        }))
    }

    /// Bắt đầu nghe. Gọi lại sau `stop` để nói tiếp trong cùng cuộc hội thoại.
    pub fn start(&self) -> Result<(), DichError> {
        let mut guard = self.shared.tx.lock().unwrap();
        if guard.is_some() {
            return Ok(());
        }
        let (tx, rx) = mpsc::channel::<Cmd>(1024);
        *guard = Some(tx);
        drop(guard);

        let sh = self.shared.clone();
        self.rt.spawn(async move {
            sh.ctx.status(SessionStatus::Connecting);
            let res = match sh.cfg.engine {
                EngineKind::Soniox => soniox::run(&sh.cfg, sh.ctx.clone(), rx).await,
                EngineKind::Qwen => qwen::run(&sh.cfg, sh.ctx.clone(), rx).await,
                EngineKind::Local => run_local(sh.ctx.clone(), rx).await,
            };
            if let Err(e) = res {
                sh.ctx.error(e.to_string());
            }
            let changed = sh.ctx.conv.lock().unwrap().flush_partials();
            sh.ctx.emit(&changed);
            if let Err(e) = sh.save() {
                sh.ctx.error(e.to_string());
            }
            *sh.tx.lock().unwrap() = None;
            sh.ctx.status(SessionStatus::Idle);
        });
        Ok(())
    }

    /// PCM 16-bit little-endian, 16 kHz, mono. Không chặn luồng gọi.
    pub fn push_audio(&self, pcm: Vec<u8>) {
        if let Some(tx) = self.shared.tx.lock().unwrap().as_ref() {
            let _ = tx.try_send(Cmd::Audio(pcm));
        }
    }

    /// Dừng nghe: engine chốt câu cuối, lưu lịch sử rồi báo `Idle`.
    pub fn stop(&self) {
        let tx = self.shared.tx.lock().unwrap().clone();
        if let Some(tx) = tx {
            self.shared.ctx.status(SessionStatus::Stopping);
            self.rt.spawn(async move {
                let _ = tx.send(Cmd::Stop).await;
            });
        }
    }

    pub fn is_running(&self) -> bool {
        self.shared.tx.lock().unwrap().is_some()
    }

    pub fn turns(&self) -> Vec<TurnView> {
        self.shared.ctx.conv.lock().unwrap().views()
    }

    pub fn session_id(&self) -> String {
        self.shared.session_id.clone()
    }

    // ---------- Engine offline: Swift/Kotlin đẩy kết quả nhận dạng & dịch vào ----------

    /// Chữ đang nhận dạng dở. Trả về id lượt.
    pub fn local_partial(&self, lang: String, text: String) -> u64 {
        let id = self.shared.ctx.conv.lock().unwrap().local_partial(&lang, &text);
        self.shared.ctx.emit(&[id]);
        id
    }

    /// Chốt câu với ngôn ngữ đã nhận biết. Trả về id lượt (0 nếu câu rỗng).
    pub fn local_commit(&self, lang: String, text: String) -> u64 {
        let (id, live) = {
            let mut c = self.shared.ctx.conv.lock().unwrap();
            let live = c.turns.last().map(|t| t.id).unwrap_or(0);
            (c.local_commit(&lang, &text), live)
        };
        self.shared.ctx.emit(&[if id == 0 { live } else { id }]);
        id
    }

    /// Gắn bản dịch cho lượt `turn_id`.
    pub fn local_translation(&self, turn_id: u64, text: String) {
        if self.shared.ctx.conv.lock().unwrap().local_translation(turn_id, &text) {
            self.shared.ctx.emit(&[turn_id]);
        }
    }

    /// Bản dịch tạm cho lượt `turn_id` (bị bỏ qua nếu đã có bản dịch chính thức).
    pub fn local_translation_partial(&self, turn_id: u64, text: String) {
        if self.shared.ctx.conv.lock().unwrap().local_translation_partial(turn_id, &text) {
            self.shared.ctx.emit(&[turn_id]);
        }
    }

    /// Thay ngôn ngữ + chữ gốc của một lượt (sửa khi nhận biết nhầm), chờ dịch lại.
    pub fn local_replace(&self, turn_id: u64, lang: String, text: String) {
        if self.shared.ctx.conv.lock().unwrap().local_replace(turn_id, &lang, &text) {
            self.shared.ctx.emit(&[turn_id]);
        }
    }

    /// Ngôn ngữ đích của một ngôn ngữ nguồn trong cặp ("" nếu ngoài cặp).
    pub fn target_of(&self, lang: String) -> String {
        self.shared.ctx.conv.lock().unwrap().target_of(&lang::normalize(&lang))
    }

    /// Vài lượt gần nhất (gốc, dịch) để làm ngữ cảnh khi dịch.
    pub fn recent_pairs(&self, limit: u32) -> Vec<TurnView> {
        let c = self.shared.ctx.conv.lock().unwrap();
        let n = c.turns.len();
        let start = n.saturating_sub(limit as usize);
        c.turns[start..].iter().filter_map(|t| c.view(t.id)).collect()
    }
}

/// Engine offline: không có mạng, chỉ báo trạng thái và chờ lệnh dừng.
async fn run_local(ctx: Ctx, mut rx: mpsc::Receiver<Cmd>) -> Result<(), DichError> {
    ctx.status(SessionStatus::Listening);
    while let Some(cmd) = rx.recv().await {
        if let Cmd::Stop = cmd {
            break;
        }
    }
    Ok(())
}

impl Drop for Translator {
    fn drop(&mut self) {
        if let Some(tx) = self.shared.tx.lock().unwrap().take() {
            let _ = tx.try_send(Cmd::Stop);
        }
    }
}

impl Shared {
    fn save(&self) -> Result<(), DichError> {
        if self.cfg.history_dir.is_empty() {
            return Ok(());
        }
        let turns = self.ctx.conv.lock().unwrap().turns.clone();
        let rec = SessionRecord {
            id: self.session_id.clone(),
            started_ms: self.started_ms,
            updated_ms: now_ms(),
            engine: match self.cfg.engine {
                EngineKind::Soniox => "soniox".into(),
                EngineKind::Qwen => "qwen".into(),
                EngineKind::Local => "offline".into(),
            },
            lang_a: self.cfg.lang_a.clone(),
            lang_b: self.cfg.lang_b.clone(),
            turns,
        };
        history::save(&self.cfg.history_dir, &rec)
    }
}

#[cfg(test)]
mod e2e_tests {
    //! Server Soniox giả lập: kiểm tra toàn bộ đường đi start → audio → stop → lưu.
    use super::*;
    use futures_util::{SinkExt, StreamExt};
    use std::sync::Mutex as StdMutex;
    use tokio_tungstenite::tungstenite::Message;

    #[derive(Default)]
    struct Rec {
        statuses: StdMutex<Vec<SessionStatus>>,
        turns: StdMutex<Vec<TurnView>>,
        errors: StdMutex<Vec<String>>,
    }
    impl TranslatorListener for Rec {
        fn on_status(&self, s: SessionStatus) {
            self.statuses.lock().unwrap().push(s)
        }
        fn on_turn(&self, t: TurnView) {
            self.turns.lock().unwrap().push(t)
        }
        fn on_error(&self, m: String) {
            self.errors.lock().unwrap().push(m)
        }
    }

    #[test]
    fn soniox_end_to_end() {
        let server_rt = tokio::runtime::Runtime::new().unwrap();
        let listener = server_rt.block_on(tokio::net::TcpListener::bind("127.0.0.1:0")).unwrap();
        let addr = listener.local_addr().unwrap();
        std::env::set_var("DICHCORE_TEST_SONIOX_URL", format!("ws://{addr}"));
        let seen = Arc::new(StdMutex::new((String::new(), String::new(), 0usize)));
        let seen2 = seen.clone();
        let seen3 = seen.clone();
        server_rt.spawn(async move {
            let seen = seen3;
            let (tcp, _) = listener.accept().await.unwrap();
            let cb = move |req: &tokio_tungstenite::tungstenite::handshake::server::Request,
                      resp: tokio_tungstenite::tungstenite::handshake::server::Response| {
                let auth = req.headers().get("authorization").map(|v| v.to_str().unwrap().to_string()).unwrap_or_default();
                seen2.lock().unwrap().0 = auth;
                Ok(resp)
            };
            let mut ws = tokio_tungstenite::accept_hdr_async(tcp, cb).await.unwrap();
            let cfg = ws.next().await.unwrap().unwrap().into_text().unwrap().to_string();
            seen.lock().unwrap().1 = cfg;
            let tokens = r#"{"tokens":[
                {"text":"Xin chào","is_final":true,"language":"vi","translation_status":"original"},
                {"text":"こんにちは","is_final":true,"language":"ja","source_language":"vi","translation_status":"translation"},
                {"text":"<end>","is_final":true},
                {"text":"日本語","is_final":true,"language":"ja","translation_status":"original"},
                {"text":"Tiếng Nhật","is_final":true,"language":"vi","source_language":"ja","translation_status":"translation"}
            ]}"#;
            while let Some(Ok(msg)) = ws.next().await {
                match msg {
                    Message::Binary(b) if b.is_empty() => {
                        ws.send(Message::Text(tokens.into())).await.unwrap();
                        ws.send(Message::Text(r#"{"tokens":[],"finished":true}"#.into())).await.unwrap();
                        let _ = ws.close(None).await;
                        break;
                    }
                    Message::Binary(b) => seen.lock().unwrap().2 += b.len(),
                    _ => {}
                }
            }
        });

        let dir = std::env::temp_dir().join(format!("dich-e2e-{}", std::process::id()));
        let rec = Arc::new(Rec::default());
        let t = Translator::new(
            TranslatorConfig {
                engine: EngineKind::Soniox,
                soniox_api_key: "test-key".into(),
                qwen_api_key: String::new(),
                qwen_region: QwenRegion::International,
                qwen_translate_model: String::new(),
                lang_a: "vi".into(),
                lang_b: "ja".into(),
                history_dir: dir.to_str().unwrap().into(),
            },
            rec.clone(),
        )
        .unwrap();
        t.start().unwrap();
        std::thread::sleep(std::time::Duration::from_millis(300));
        t.push_audio(vec![0u8; 3200]);
        t.push_audio(vec![0u8; 3200]);
        std::thread::sleep(std::time::Duration::from_millis(200));
        t.stop();
        for _ in 0..50 {
            if rec.statuses.lock().unwrap().last() == Some(&SessionStatus::Idle) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        let st = rec.statuses.lock().unwrap().clone();
        assert_eq!(st.first(), Some(&SessionStatus::Connecting));
        assert!(st.contains(&SessionStatus::Listening));
        assert_eq!(st.last(), Some(&SessionStatus::Idle), "{st:?} {:?}", rec.errors.lock().unwrap());
        assert!(rec.errors.lock().unwrap().is_empty(), "{:?}", rec.errors.lock().unwrap());

        let (auth, cfg, bytes) = seen.lock().unwrap().clone();
        assert_eq!(auth, "Bearer test-key");
        let cfg: serde_json::Value = serde_json::from_str(&cfg).unwrap();
        assert_eq!(cfg["model"], "stt-rt-v5");
        assert_eq!(cfg["translation"]["type"], "two_way");
        assert_eq!(cfg["translation"]["language_a"], "vi");
        assert_eq!(cfg["translation"]["language_b"], "ja");
        assert!(cfg.get("api_key").is_none());
        assert_eq!(bytes, 6400);

        let turns = t.turns();
        assert_eq!(turns.len(), 2);
        assert_eq!(turns[0].side, conversation::Side::A);
        assert_eq!(turns[0].translation, "こんにちは");
        assert_eq!(turns[1].side, conversation::Side::B);
        assert_eq!(turns[1].translation, "Tiếng Nhật");
        assert_eq!(turns[1].original_ruby[0].reading.as_deref(), Some("にほんご"));

        let saved = history::list_sessions(dir.to_str().unwrap().into());
        assert_eq!(saved.len(), 1);
        assert_eq!(saved[0].turn_count, 2);
        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[cfg(test)]
mod e2e_qwen_tests {
    use super::*;
    use futures_util::{SinkExt, StreamExt};
    use std::sync::Mutex as StdMutex;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio_tungstenite::tungstenite::Message;

    #[derive(Default)]
    struct Rec {
        statuses: StdMutex<Vec<SessionStatus>>,
        errors: StdMutex<Vec<String>>,
    }
    impl TranslatorListener for Rec {
        fn on_status(&self, s: SessionStatus) {
            self.statuses.lock().unwrap().push(s)
        }
        fn on_turn(&self, _t: TurnView) {}
        fn on_error(&self, m: String) {
            self.errors.lock().unwrap().push(m)
        }
    }

    #[test]
    fn qwen_end_to_end() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let ws_l = rt.block_on(tokio::net::TcpListener::bind("127.0.0.1:0")).unwrap();
        let http_l = rt.block_on(tokio::net::TcpListener::bind("127.0.0.1:0")).unwrap();
        std::env::set_var("DICHCORE_TEST_QWEN_WS", format!("ws://{}/api-ws/v1/realtime", ws_l.local_addr().unwrap()));
        std::env::set_var("DICHCORE_TEST_QWEN_HTTP", format!("http://{}/chat", http_l.local_addr().unwrap()));
        std::env::set_var("NO_PROXY", "127.0.0.1");
        std::env::set_var("no_proxy", "127.0.0.1");
        let bodies = Arc::new(StdMutex::new(Vec::<String>::new()));
        let bodies2 = bodies.clone();

        // HTTP chat completions giả lập: dịch theo hướng ghi trong system prompt.
        rt.spawn(async move {
            loop {
                let (mut s, _) = http_l.accept().await.unwrap();
                let mut buf = vec![0u8; 65536];
                let mut n = 0;
                loop {
                    let k = s.read(&mut buf[n..]).await.unwrap();
                    n += k;
                    let txt = String::from_utf8_lossy(&buf[..n]).to_string();
                    if let Some(h) = txt.find("\r\n\r\n") {
                        let len: usize = txt.lines().find(|l| l.to_lowercase().starts_with("content-length"))
                            .and_then(|l| l.split(':').nth(1)).map(|v| v.trim().parse().unwrap()).unwrap_or(0);
                        if n >= h + 4 + len || k == 0 { break; }
                    }
                }
                let txt = String::from_utf8_lossy(&buf[..n]).to_string();
                let body = txt.split("\r\n\r\n").nth(1).unwrap_or("").to_string();
                let out = if body.contains("from Vietnamese to Japanese") { "こんにちは" } else { "Cảm ơn" };
                bodies2.lock().unwrap().push(body);
                let resp_body = serde_json::json!({"choices":[{"message":{"content": out}}]}).to_string();
                let resp = format!("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", resp_body.len(), resp_body);
                s.write_all(resp.as_bytes()).await.unwrap();
            }
        });

        // ASR WebSocket giả lập.
        rt.spawn(async move {
            let (tcp, _) = ws_l.accept().await.unwrap();
            let mut ws = tokio_tungstenite::accept_async(tcp).await.unwrap();
            let first = ws.next().await.unwrap().unwrap().into_text().unwrap().to_string();
            let v: serde_json::Value = serde_json::from_str(&first).unwrap();
            assert_eq!(v["type"], "session.update");
            assert!(v["session"]["input_audio_transcription"].is_null());
            let evs = [
                r#"{"type":"conversation.item.input_audio_transcription.text","item_id":"i1","language":"vi","text":"Xin","stash":" chào"}"#,
                r#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"i1","language":"vi","transcript":"Xin chào"}"#,
                r#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"i2","language":"zh","transcript":"ありがとう"}"#,
            ];
            while let Some(Ok(msg)) = ws.next().await {
                if let Message::Text(t) = msg {
                    let v: serde_json::Value = serde_json::from_str(&t).unwrap();
                    if v["type"] == "input_audio_buffer.append" {
                        for e in evs { ws.send(Message::Text(e.into())).await.unwrap(); }
                    }
                    if v["type"] == "session.finish" {
                        ws.send(Message::Text(r#"{"type":"session.finished"}"#.into())).await.unwrap();
                        break;
                    }
                }
            }
        });

        let rec = Arc::new(Rec::default());
        let t = Translator::new(
            TranslatorConfig {
                engine: EngineKind::Qwen,
                soniox_api_key: String::new(),
                qwen_api_key: "k".into(),
                qwen_region: QwenRegion::International,
                qwen_translate_model: "qwen3.7-plus".into(),
                lang_a: "vi".into(),
                lang_b: "ja".into(),
                history_dir: String::new(),
            },
            rec.clone(),
        )
        .unwrap();
        t.start().unwrap();
        std::thread::sleep(std::time::Duration::from_millis(300));
        t.push_audio(vec![1u8; 3200]);
        std::thread::sleep(std::time::Duration::from_millis(800));
        t.stop();
        for _ in 0..80 {
            if rec.statuses.lock().unwrap().last() == Some(&SessionStatus::Idle) { break; }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        assert!(rec.errors.lock().unwrap().is_empty(), "{:?}", rec.errors.lock().unwrap());
        assert_eq!(rec.statuses.lock().unwrap().last(), Some(&SessionStatus::Idle));
        let turns = t.turns();
        assert_eq!(turns.len(), 2, "{turns:?}");
        assert_eq!((turns[0].lang.as_str(), turns[0].translation.as_str()), ("vi", "こんにちは"));
        // "zh" ngoài cặp nhưng có kana ⇒ nhận là tiếng Nhật
        assert_eq!((turns[1].lang.as_str(), turns[1].translation.as_str()), ("ja", "Cảm ơn"));
        assert_eq!(turns[1].side, conversation::Side::B);
        let b = bodies.lock().unwrap().clone();
        assert!(b.iter().all(|x| x.contains("\"enable_thinking\":false") && x.contains("qwen3.7-plus")));
    }
}

#[cfg(test)]
mod local_engine_tests {
    use super::*;
    use std::sync::Mutex as StdMutex;

    #[derive(Default)]
    struct Rec {
        statuses: StdMutex<Vec<SessionStatus>>,
        turns: StdMutex<Vec<TurnView>>,
    }
    impl TranslatorListener for Rec {
        fn on_status(&self, s: SessionStatus) {
            self.statuses.lock().unwrap().push(s)
        }
        fn on_turn(&self, t: TurnView) {
            self.turns.lock().unwrap().push(t)
        }
        fn on_error(&self, _m: String) {}
    }

    #[test]
    fn local_engine_flow() {
        let dir = std::env::temp_dir().join(format!("dich-local-{}", std::process::id()));
        let rec = Arc::new(Rec::default());
        let t = Translator::new(
            TranslatorConfig {
                engine: EngineKind::Local,
                soniox_api_key: String::new(),
                qwen_api_key: String::new(),
                qwen_region: QwenRegion::International,
                qwen_translate_model: String::new(),
                lang_a: "vi".into(),
                lang_b: "ja".into(),
                history_dir: dir.to_str().unwrap().into(),
            },
            rec.clone(),
        )
        .expect("Local không cần API key");
        t.start().unwrap();
        std::thread::sleep(std::time::Duration::from_millis(100));
        assert!(rec.statuses.lock().unwrap().contains(&SessionStatus::Listening));
        let id = t.local_partial("ja".into(), "日本".into());
        assert_eq!(t.local_commit("ja".into(), "日本語".into()), id);
        assert_eq!(t.target_of("ja".into()), "vi");
        t.local_translation_partial(id, "Tiếng".into());
        assert_eq!(rec.turns.lock().unwrap().last().unwrap().translation_partial, "Tiếng");
        t.local_translation(id, "Tiếng Nhật".into());
        t.local_translation_partial(id, "muộn".into()); // bản tạm đến sau bản chính ⇒ bỏ qua
        let last = rec.turns.lock().unwrap().last().cloned().unwrap();
        assert_eq!(last.translation, "Tiếng Nhật");
        assert_eq!(last.translation_partial, "");
        assert_eq!(last.original_ruby[0].reading.as_deref(), Some("にほんご"));
        t.stop();
        for _ in 0..30 {
            if rec.statuses.lock().unwrap().last() == Some(&SessionStatus::Idle) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        assert_eq!(rec.statuses.lock().unwrap().last(), Some(&SessionStatus::Idle));
        let saved = history::list_sessions(dir.to_str().unwrap().into());
        assert_eq!(saved[0].engine, "offline");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
