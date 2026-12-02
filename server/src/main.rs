//! dich-web: bản web của Dịch Đàm Thoại.
//!
//! Trình duyệt ghi âm (PCM 16 kHz) → WebSocket `/ws` → server chạy lõi `dichcore`
//! (Soniox two_way / Qwen, xác định ngôn ngữ, dịch, furigana, lưu lịch sử)
//! → gửi từng lượt nói (JSON) ngược về trình duyệt.
//!
//! Biến môi trường:
//!   PORT          cổng HTTP (mặc định 8090)
//!   APP_PASSWORD  mật khẩu vào trang (bỏ trống = không cần mật khẩu)
//!   DATA_DIR      thư mục lưu lịch sử (mặc định /data)

use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Form, Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Redirect, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use dichcore::conversation::TurnView;
use dichcore::{EngineKind, QwenRegion, SessionStatus, Translator, TranslatorConfig, TranslatorListener};
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::json;
use tokio::sync::mpsc;

const INDEX_HTML: &str = include_str!("../static/index.html");
const LOGIN_HTML: &str = include_str!("../static/login.html");
const COOKIE: &str = "dich_auth";

struct AppState {
    password: String,
    /// Token ngẫu nhiên tạo lúc khởi động; cookie đăng nhập = token này.
    token: String,
    history_dir: String,
}

type St = State<Arc<AppState>>;

fn random_token() -> String {
    let mut b = [0u8; 32];
    getrandom::fill(&mut b).expect("random");
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn authed(st: &AppState, headers: &HeaderMap) -> bool {
    if st.password.is_empty() {
        return true;
    }
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .filter_map(|kv| kv.trim().split_once('='))
        .any(|(k, v)| k == COOKIE && v == st.token)
}

#[tokio::main]
async fn main() {
    let port: u16 = std::env::var("PORT").ok().and_then(|p| p.parse().ok()).unwrap_or(8090);
    let data = std::env::var("DATA_DIR").unwrap_or_else(|_| "/data".into());
    let history_dir = format!("{}/history", data.trim_end_matches('/'));
    let _ = std::fs::create_dir_all(&history_dir);
    let password = std::env::var("APP_PASSWORD").unwrap_or_default();
    if password.is_empty() {
        eprintln!("CẢNH BÁO: chưa đặt APP_PASSWORD — ai có địa chỉ web cũng vào được.");
    }
    let st = Arc::new(AppState { password, token: random_token(), history_dir });

    let app = Router::new()
        .route("/", get(index))
        .route("/login", post(login))
        .route("/logout", get(logout))
        .route("/healthz", get(|| async { "ok" }))
        .route("/ws", get(ws_upgrade))
        .route("/api/languages", get(api_languages))
        .route("/api/sessions", get(api_sessions))
        .route("/api/sessions/{id}", get(api_session).delete(api_delete))
        .route("/api/sessions/{id}/text", get(api_text))
        .with_state(st);

    let addr = SocketAddr::from(([0, 0, 0, 0], port));
    eprintln!("Dịch Đàm Thoại web đang chạy ở http://{addr}");
    let listener = tokio::net::TcpListener::bind(addr).await.expect("bind");
    axum::serve(listener, app)
        .with_graceful_shutdown(async {
            let _ = tokio::signal::ctrl_c().await;
        })
        .await
        .expect("server");
}

fn no_cache(body: &'static str) -> Response {
    ([(header::CACHE_CONTROL, "no-store")], Html(body)).into_response()
}

async fn index(State(st): St, headers: HeaderMap) -> Response {
    if authed(&st, &headers) {
        no_cache(INDEX_HTML)
    } else {
        no_cache(LOGIN_HTML)
    }
}

#[derive(Deserialize)]
struct LoginForm {
    password: String,
}

async fn login(State(st): St, Form(f): Form<LoginForm>) -> Response {
    if !st.password.is_empty() && f.password == st.password {
        let cookie = format!("{COOKIE}={}; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax; Secure", st.token);
        ([(header::SET_COOKIE, cookie)], Redirect::to("/")).into_response()
    } else {
        Redirect::to("/?sai=1").into_response()
    }
}

async fn logout() -> Response {
    let cookie = format!("{COOKIE}=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax; Secure");
    ([(header::SET_COOKIE, cookie)], Redirect::to("/")).into_response()
}

macro_rules! guard {
    ($st:expr, $h:expr) => {
        if !authed(&$st, &$h) {
            return StatusCode::UNAUTHORIZED.into_response();
        }
    };
}

async fn api_languages(State(st): St, h: HeaderMap) -> Response {
    guard!(st, h);
    Json(dichcore::lang::supported_languages()).into_response()
}

async fn api_sessions(State(st): St, h: HeaderMap) -> Response {
    guard!(st, h);
    Json(dichcore::history::list_sessions(st.history_dir.clone())).into_response()
}

async fn api_session(State(st): St, h: HeaderMap, Path(id): Path<String>) -> Response {
    guard!(st, h);
    match dichcore::history::load_session(st.history_dir.clone(), id) {
        Ok(d) => Json(d).into_response(),
        Err(e) => (StatusCode::NOT_FOUND, e.to_string()).into_response(),
    }
}

async fn api_delete(State(st): St, h: HeaderMap, Path(id): Path<String>) -> Response {
    guard!(st, h);
    match dichcore::history::delete_session(st.history_dir.clone(), id) {
        Ok(()) => StatusCode::NO_CONTENT.into_response(),
        Err(e) => (StatusCode::NOT_FOUND, e.to_string()).into_response(),
    }
}

async fn api_text(State(st): St, h: HeaderMap, Path(id): Path<String>) -> Response {
    guard!(st, h);
    match dichcore::history::export_session_text(st.history_dir.clone(), id) {
        Ok(t) => ([(header::CONTENT_TYPE, "text/plain; charset=utf-8")], t).into_response(),
        Err(e) => (StatusCode::NOT_FOUND, e.to_string()).into_response(),
    }
}

async fn ws_upgrade(State(st): St, h: HeaderMap, ws: WebSocketUpgrade) -> Response {
    guard!(st, h);
    ws.max_message_size(1 << 20).on_upgrade(move |socket| session(socket, st))
}

/// Nhận sự kiện từ lõi Rust và chuyển thành JSON gửi trình duyệt.
struct Bridge {
    tx: mpsc::UnboundedSender<String>,
}

impl TranslatorListener for Bridge {
    fn on_status(&self, status: SessionStatus) {
        let s = match status {
            SessionStatus::Idle => "idle",
            SessionStatus::Connecting => "connecting",
            SessionStatus::Listening => "listening",
            SessionStatus::Reconnecting => "reconnecting",
            SessionStatus::Stopping => "stopping",
        };
        let _ = self.tx.send(json!({ "type": "status", "status": s }).to_string());
    }
    fn on_turn(&self, turn: TurnView) {
        let _ = self.tx.send(json!({ "type": "turn", "turn": turn }).to_string());
    }
    fn on_error(&self, message: String) {
        let _ = self.tx.send(json!({ "type": "error", "message": message }).to_string());
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ClientConfig {
    engine: String,
    #[serde(default)]
    soniox_key: String,
    #[serde(default)]
    qwen_key: String,
    #[serde(default)]
    qwen_region: String,
    #[serde(default)]
    qwen_model: String,
    lang_a: String,
    lang_b: String,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
enum ClientMsg {
    Start { config: ClientConfig },
    Stop,
    New,
}

/// Translator chứa runtime tokio riêng ⇒ không được drop trong ngữ cảnh async.
async fn drop_translator(t: Arc<Translator>) {
    // Chờ lõi chốt câu cuối và lưu lịch sử (tối đa 10 giây).
    t.stop();
    for _ in 0..50 {
        if !t.is_running() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
    let _ = tokio::task::spawn_blocking(move || drop(t)).await;
}

async fn session(socket: WebSocket, st: Arc<AppState>) {
    let (mut ws_tx, mut ws_rx) = socket.split();
    let (ev_tx, mut ev_rx) = mpsc::unbounded_channel::<String>();
    let writer = tokio::spawn(async move {
        while let Some(m) = ev_rx.recv().await {
            if ws_tx.send(Message::Text(m.into())).await.is_err() {
                break;
            }
        }
    });

    let mut translator: Option<Arc<Translator>> = None;
    let mut signature = String::new();

    while let Some(Ok(msg)) = ws_rx.next().await {
        match msg {
            Message::Binary(b) => {
                if let Some(t) = &translator {
                    t.push_audio(b.to_vec());
                }
            }
            Message::Text(text) => {
                let Ok(cmd) = serde_json::from_str::<ClientMsg>(&text) else { continue };
                match cmd {
                    ClientMsg::Start { config: c } => {
                        let sig = format!(
                            "{}|{}|{}|{}|{}|{}|{}",
                            c.engine, c.lang_a, c.lang_b, c.qwen_region, c.qwen_model, c.soniox_key, c.qwen_key
                        );
                        if translator.is_none() || sig != signature {
                            if let Some(old) = translator.take() {
                                drop_translator(old).await;
                                let _ = ev_tx.send(json!({ "type": "cleared" }).to_string());
                            }
                            let cfg = TranslatorConfig {
                                engine: if c.engine == "qwen" { EngineKind::Qwen } else { EngineKind::Soniox },
                                soniox_api_key: c.soniox_key,
                                qwen_api_key: c.qwen_key,
                                qwen_region: if c.qwen_region == "cn" { QwenRegion::ChinaMainland } else { QwenRegion::International },
                                qwen_translate_model: if c.qwen_model.trim().is_empty() { "qwen3.7-plus".into() } else { c.qwen_model },
                                lang_a: c.lang_a,
                                lang_b: c.lang_b,
                                history_dir: st.history_dir.clone(),
                            };
                            match Translator::new(cfg, Arc::new(Bridge { tx: ev_tx.clone() })) {
                                Ok(t) => {
                                    translator = Some(t);
                                    signature = sig;
                                }
                                Err(e) => {
                                    let _ = ev_tx.send(json!({ "type": "error", "message": e.to_string() }).to_string());
                                    let _ = ev_tx.send(json!({ "type": "status", "status": "idle" }).to_string());
                                    continue;
                                }
                            }
                        }
                        if let Some(t) = &translator {
                            if let Err(e) = t.start() {
                                let _ = ev_tx.send(json!({ "type": "error", "message": e.to_string() }).to_string());
                            }
                        }
                    }
                    ClientMsg::Stop => {
                        if let Some(t) = &translator {
                            t.stop();
                        }
                    }
                    ClientMsg::New => {
                        if let Some(old) = translator.take() {
                            drop_translator(old).await;
                        }
                        signature.clear();
                        let _ = ev_tx.send(json!({ "type": "cleared" }).to_string());
                        let _ = ev_tx.send(json!({ "type": "status", "status": "idle" }).to_string());
                    }
                }
            }
            Message::Close(_) => break,
            _ => {}
        }
    }
    if let Some(t) = translator.take() {
        drop_translator(t).await;
    }
    writer.abort();
}
