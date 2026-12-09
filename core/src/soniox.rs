//! Soniox real-time (stt-rt-v6) với dịch 2 chiều `two_way`.
//! Soniox tự nhận dạng câu thuộc ngôn ngữ nào và dịch sang ngôn ngữ còn lại,
//! nên không cần bấm đổi chiều.

use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::json;
use tokio::sync::mpsc;
use tokio::time::{interval, timeout, Instant};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::Message;

use crate::conversation::SonioxToken;
use crate::{Cmd, Ctx, DichError, SessionStatus, TranslatorConfig};

const URL: &str = "wss://stt-rt.soniox.com/transcribe-websocket";
const MODEL: &str = "stt-rt-v6";
const MAX_RECONNECT: u32 = 3;

#[derive(Deserialize)]
struct Response {
    #[serde(default)]
    tokens: Vec<SonioxToken>,
    #[serde(default)]
    finished: bool,
    #[serde(default)]
    error_code: Option<i64>,
    #[serde(default)]
    error_message: Option<String>,
}

fn endpoint() -> String {
    #[cfg(test)]
    if let Ok(u) = std::env::var("DICHCORE_TEST_SONIOX_URL") {
        return u;
    }
    URL.to_string()
}

enum Outcome {
    /// Người dùng bấm dừng và đã nhận xong kết quả cuối.
    Finished,
    /// Mất kết nối bất thường ⇒ thử kết nối lại.
    Dropped(String),
}

pub async fn run(cfg: &TranslatorConfig, ctx: Ctx, mut rx: mpsc::Receiver<Cmd>) -> Result<(), DichError> {
    let mut attempts = 0;
    loop {
        match session(cfg, &ctx, &mut rx).await? {
            Outcome::Finished => return Ok(()),
            Outcome::Dropped(reason) => {
                attempts += 1;
                if attempts > MAX_RECONNECT {
                    return Err(DichError::Network { msg: format!("{reason} (đã thử lại {MAX_RECONNECT} lần)") });
                }
                ctx.status(SessionStatus::Reconnecting);
                tokio::time::sleep(Duration::from_millis(800 * attempts as u64)).await;
                // Bỏ âm thanh tồn đọng khi mất mạng; nếu người dùng đã bấm dừng thì thôi.
                while let Ok(cmd) = rx.try_recv() {
                    if let Cmd::Stop = cmd {
                        return Ok(());
                    }
                }
            }
        }
    }
}

fn api_error(code: i64, msg: &str) -> DichError {
    let m = match code {
        401 => "API key Soniox không hợp lệ".to_string(),
        402 => "Tài khoản Soniox hết tiền / hết hạn mức".to_string(),
        429 => "Vượt giới hạn tốc độ Soniox, thử lại sau".to_string(),
        _ => format!("Soniox {code}: {msg}"),
    };
    DichError::Api { msg: m }
}

async fn session(cfg: &TranslatorConfig, ctx: &Ctx, rx: &mut mpsc::Receiver<Cmd>) -> Result<Outcome, DichError> {
    let mut req = endpoint().into_client_request().map_err(|e| DichError::Network { msg: e.to_string() })?;
    let auth = format!("Bearer {}", cfg.soniox_api_key.trim())
        .parse()
        .map_err(|_| DichError::Config { msg: "API key Soniox có ký tự không hợp lệ".into() })?;
    req.headers_mut().insert("Authorization", auth);

    let ws = match timeout(Duration::from_secs(10), tokio_tungstenite::connect_async(req)).await {
        Ok(Ok((ws, _))) => ws,
        Ok(Err(e)) => return Ok(Outcome::Dropped(format!("Không kết nối được Soniox: {e}"))),
        Err(_) => return Ok(Outcome::Dropped("Kết nối Soniox quá thời gian".into())),
    };
    let (mut sink, mut stream) = ws.split();

    let config = json!({
        "model": MODEL,
        "audio_format": "pcm_s16le",
        "sample_rate": 16000,
        "num_channels": 1,
        "language_hints": [cfg.lang_a, cfg.lang_b],
        "enable_language_identification": true,
        "enable_endpoint_detection": true,
        "translation": {
            "type": "two_way",
            "language_a": cfg.lang_a,
            "language_b": cfg.lang_b,
        },
    });
    sink.send(Message::Text(config.to_string().into()))
        .await
        .map_err(|e| DichError::Network { msg: e.to_string() })?;
    ctx.status(SessionStatus::Listening);

    let mut keepalive = interval(Duration::from_secs(10));
    keepalive.tick().await;
    let mut stopping = false;
    let mut stop_deadline = Instant::now() + Duration::from_secs(3600 * 24);

    loop {
        tokio::select! {
            cmd = rx.recv(), if !stopping => {
                match cmd {
                    Some(Cmd::Audio(pcm)) => {
                        if pcm.is_empty() { continue; }
                        if let Err(e) = sink.send(Message::Binary(pcm.into())).await {
                            return Ok(Outcome::Dropped(e.to_string()));
                        }
                    }
                    Some(Cmd::Stop) | None => {
                        // Frame rỗng = hết âm thanh; Soniox chốt nốt rồi gửi finished.
                        let _ = sink.send(Message::Binary(Vec::<u8>::new().into())).await;
                        stopping = true;
                        stop_deadline = Instant::now() + Duration::from_secs(6);
                    }
                }
            }
            _ = keepalive.tick(), if !stopping => {
                let _ = sink.send(Message::Text(r#"{"type":"keepalive"}"#.into())).await;
            }
            _ = tokio::time::sleep_until(stop_deadline), if stopping => {
                let _ = sink.close().await;
                return Ok(Outcome::Finished);
            }
            msg = stream.next() => {
                let text = match msg {
                    Some(Ok(Message::Text(t))) => t.to_string(),
                    Some(Ok(Message::Close(frame))) => {
                        if stopping { return Ok(Outcome::Finished); }
                        let (code, reason) = frame.map(|f| (u16::from(f.code), f.reason.to_string())).unwrap_or((0, String::new()));
                        return match code {
                            1000 => Ok(Outcome::Finished),
                            4001 | 4003 => Err(api_error(401, &reason)),
                            4002 => Err(api_error(402, &reason)),
                            4029 => Err(api_error(429, &reason)),
                            _ => Ok(Outcome::Dropped(format!("Soniox đóng kết nối ({code}) {reason}"))),
                        };
                    }
                    Some(Ok(_)) => continue,
                    Some(Err(e)) => {
                        if stopping { return Ok(Outcome::Finished); }
                        return Ok(Outcome::Dropped(e.to_string()));
                    }
                    None => {
                        if stopping { return Ok(Outcome::Finished); }
                        return Ok(Outcome::Dropped("Soniox ngắt kết nối".into()));
                    }
                };
                let Ok(resp) = serde_json::from_str::<Response>(&text) else { continue };
                if let Some(code) = resp.error_code {
                    let msg = resp.error_message.unwrap_or_default();
                    if code == 408 || code >= 500 {
                        return Ok(Outcome::Dropped(format!("Soniox {code}: {msg}")));
                    }
                    return Err(api_error(code, &msg));
                }
                if !resp.tokens.is_empty() {
                    let changed = ctx.conv.lock().unwrap().apply_soniox(&resp.tokens);
                    ctx.emit(&changed);
                }
                if resp.finished {
                    return Ok(Outcome::Finished);
                }
            }
        }
    }
}
