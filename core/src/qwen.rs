//! Engine Qwen (DashScope):
//!  1. qwen3-asr-flash-realtime: nhận dạng giọng nói thời gian thực, server VAD
//!     tự cắt câu và trả về ngôn ngữ đã nhận diện (`language`).
//!  2. Mỗi câu hoàn chỉnh → gọi model chat (mặc định qwen3.7-plus) dịch sang
//!     ngôn ngữ còn lại trong cặp.

use std::collections::HashMap;
use std::time::Duration;

use base64::Engine as _;
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use tokio::sync::mpsc;
use tokio::task::JoinSet;
use tokio::time::{interval, timeout, Instant};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::Message;

use crate::lang;
use crate::{Cmd, Ctx, DichError, QwenRegion, SessionStatus, TranslatorConfig};

const ASR_MODEL: &str = "qwen3-asr-flash-realtime";

fn hosts(region: QwenRegion) -> (&'static str, &'static str) {
    match region {
        QwenRegion::International => (
            "wss://dashscope-intl.aliyuncs.com/api-ws/v1/realtime",
            "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions",
        ),
        QwenRegion::ChinaMainland => (
            "wss://dashscope.aliyuncs.com/api-ws/v1/realtime",
            "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
        ),
    }
}

fn eid() -> String {
    use std::sync::atomic::{AtomicU64, Ordering};
    static N: AtomicU64 = AtomicU64::new(1);
    format!("event_{}", N.fetch_add(1, Ordering::Relaxed))
}

pub async fn run(cfg: &TranslatorConfig, ctx: Ctx, mut rx: mpsc::Receiver<Cmd>) -> Result<(), DichError> {
    #[allow(unused_mut)]
    let (mut ws_base, mut chat_url) = (hosts(cfg.qwen_region).0.to_string(), hosts(cfg.qwen_region).1.to_string());
    #[cfg(test)]
    if let (Ok(w), Ok(h)) = (std::env::var("DICHCORE_TEST_QWEN_WS"), std::env::var("DICHCORE_TEST_QWEN_HTTP")) {
        ws_base = w;
        chat_url = h;
    }
    let mut req = format!("{ws_base}?model={ASR_MODEL}")
        .into_client_request()
        .map_err(|e| DichError::Network { msg: e.to_string() })?;
    let auth = format!("Bearer {}", cfg.qwen_api_key.trim())
        .parse()
        .map_err(|_| DichError::Config { msg: "API key Qwen có ký tự không hợp lệ".into() })?;
    req.headers_mut().insert("Authorization", auth);

    let ws = match timeout(Duration::from_secs(10), tokio_tungstenite::connect_async(req)).await {
        Ok(Ok((ws, _))) => ws,
        Ok(Err(e)) => {
            let m = e.to_string();
            if m.contains("401") || m.contains("403") {
                return Err(DichError::Api { msg: "API key Qwen không hợp lệ hoặc sai khu vực (Quốc tế / Trung Quốc)".into() });
            }
            return Err(DichError::Network { msg: format!("Không kết nối được Qwen: {m}") });
        }
        Err(_) => return Err(DichError::Network { msg: "Kết nối Qwen quá thời gian".into() }),
    };
    let (mut sink, mut stream) = ws.split();

    // Không truyền `language` ⇒ ASR tự nhận diện ngôn ngữ cho từng câu.
    let update = json!({
        "event_id": eid(),
        "type": "session.update",
        "session": {
            "input_audio_format": "pcm",
            "sample_rate": 16000,
            "turn_detection": { "type": "server_vad", "threshold": 0.2, "silence_duration_ms": 700 }
        }
    });
    sink.send(Message::Text(update.to_string().into()))
        .await
        .map_err(|e| DichError::Network { msg: e.to_string() })?;
    ctx.status(SessionStatus::Listening);

    // Dùng bộ chứng chỉ gốc Mozilla (webpki-roots) thay vì verifier của hệ điều hành:
    // chạy giống nhau trên iOS và Android (Android cần khởi tạo JNI nếu dùng verifier hệ thống).
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    let tls = rustls::ClientConfig::builder().with_root_certificates(roots).with_no_client_auth();
    let http = reqwest::Client::builder()
        .tls_backend_preconfigured(tls)
        .timeout(Duration::from_secs(30))
        .build()
        .map_err(|e| DichError::Network { msg: e.to_string() })?;
    let mut tasks: JoinSet<()> = JoinSet::new();
    let mut item_turn: HashMap<String, u64> = HashMap::new();
    let b64 = base64::engine::general_purpose::STANDARD;

    let mut keepalive = interval(Duration::from_secs(15));
    keepalive.tick().await;
    let mut stopping = false;
    let mut stop_deadline = Instant::now() + Duration::from_secs(3600 * 24);
    let mut result: Result<(), DichError> = Ok(());

    'outer: loop {
        tokio::select! {
            cmd = rx.recv(), if !stopping => match cmd {
                Some(Cmd::Audio(pcm)) => {
                    if pcm.is_empty() { continue; }
                    let ev = json!({ "event_id": eid(), "type": "input_audio_buffer.append", "audio": b64.encode(&pcm) });
                    if let Err(e) = sink.send(Message::Text(ev.to_string().into())).await {
                        result = Err(DichError::Network { msg: e.to_string() });
                        break 'outer;
                    }
                }
                Some(Cmd::Stop) | None => {
                    // Phải gửi session.finish để server chốt câu cuối.
                    let ev = json!({ "event_id": eid(), "type": "session.finish" });
                    let _ = sink.send(Message::Text(ev.to_string().into())).await;
                    stopping = true;
                    stop_deadline = Instant::now() + Duration::from_secs(6);
                }
            },
            _ = keepalive.tick(), if !stopping => {
                let _ = sink.send(Message::Ping(Vec::<u8>::new().into())).await;
            }
            _ = tokio::time::sleep_until(stop_deadline), if stopping => break 'outer,
            msg = stream.next() => {
                let text = match msg {
                    Some(Ok(Message::Text(t))) => t.to_string(),
                    Some(Ok(Message::Close(_))) | None => {
                        if !stopping {
                            result = Err(DichError::Network { msg: "Qwen ngắt kết nối".into() });
                        }
                        break 'outer;
                    }
                    Some(Ok(_)) => continue,
                    Some(Err(e)) => {
                        if !stopping { result = Err(DichError::Network { msg: e.to_string() }); }
                        break 'outer;
                    }
                };
                let Ok(ev) = serde_json::from_str::<Value>(&text) else { continue };
                let ty = ev["type"].as_str().unwrap_or("");
                match ty {
                    "conversation.item.input_audio_transcription.text" => {
                        let item = ev["item_id"].as_str().unwrap_or("").to_string();
                        let partial = format!("{}{}", ev["text"].as_str().unwrap_or(""), ev["stash"].as_str().unwrap_or(""));
                        let detected = ev["language"].as_str().unwrap_or("");
                        let id = {
                            let mut c = ctx.conv.lock().unwrap();
                            let id = match item_turn.get(&item).copied().filter(|id| c.index_of(*id).is_some()) {
                                Some(id) => id,
                                None => {
                                    let i = c.new_turn("");
                                    let id = c.turns[i].id;
                                    item_turn.insert(item.clone(), id);
                                    id
                                }
                            };
                            let (a, b) = (c.lang_a.clone(), c.lang_b.clone());
                            let i = c.index_of(id).unwrap();
                            c.turns[i].original_partial = partial.clone();
                            if let Some(l) = lang::resolve_in_pair(detected, &partial, &a, &b) {
                                c.turns[i].lang = l;
                            }
                            id
                        };
                        ctx.emit(&[id]);
                    }
                    "conversation.item.input_audio_transcription.completed" => {
                        let item = ev["item_id"].as_str().unwrap_or("").to_string();
                        let transcript = ev["transcript"].as_str().unwrap_or("").trim().to_string();
                        let detected = ev["language"].as_str().unwrap_or("");
                        let job = {
                            let mut c = ctx.conv.lock().unwrap();
                            let id = match item_turn.remove(&item).filter(|id| c.index_of(*id).is_some()) {
                                Some(id) => id,
                                None => {
                                    if transcript.is_empty() { continue; }
                                    let i = c.new_turn("");
                                    c.turns[i].id
                                }
                            };
                            let (a, b) = (c.lang_a.clone(), c.lang_b.clone());
                            let resolved = lang::resolve_in_pair(detected, &transcript, &a, &b);
                            let i = c.index_of(id).unwrap();
                            {
                                let t = &mut c.turns[i];
                                t.original = transcript.clone();
                                t.original_partial.clear();
                                t.closed = true;
                                if let Some(l) = &resolved { t.lang = l.clone(); }
                                else if t.lang.is_empty() { t.lang = lang::normalize(detected); }
                            }
                            let src = c.turns[i].lang.clone();
                            let tgt = c.target_of(&src);
                            let job = if !transcript.is_empty() && !tgt.is_empty() {
                                c.turns[i].translation_partial = "…".into();
                                // Ngữ cảnh: tối đa 4 lượt trước đó.
                                let mut history: Vec<(String, String)> = c.turns[..i]
                                    .iter()
                                    .rev()
                                    .filter(|t| !t.original.is_empty())
                                    .take(4)
                                    .map(|t| (t.original.clone(), t.translation.clone()))
                                    .collect();
                                history.reverse();
                                Some((id, src, tgt, history))
                            } else {
                                None
                            };
                            (id, job)
                        };
                        let (id, job) = job;
                        ctx.emit(&[id]);
                        if let Some((tid, src, tgt, history)) = job {
                            let ctx2 = ctx.clone();
                            let http2 = http.clone();
                            let url = chat_url.clone();
                            let key = cfg.qwen_api_key.trim().to_string();
                            let model = if cfg.qwen_translate_model.trim().is_empty() { "qwen-plus".to_string() } else { cfg.qwen_translate_model.trim().to_string() };
                            let text = transcript.clone();
                            tasks.spawn(async move {
                                let out = translate(&http2, &url, &key, &model, &src, &tgt, &text, &history).await;
                                let mut err = None;
                                {
                                    let mut c = ctx2.conv.lock().unwrap();
                                    if let Some(i) = c.index_of(tid) {
                                        let t = &mut c.turns[i];
                                        t.translation_partial.clear();
                                        match out {
                                            Ok(s) => t.translation = s,
                                            Err(e) => { t.translation = "⚠︎ (không dịch được)".into(); err = Some(e.to_string()); }
                                        }
                                    }
                                }
                                ctx2.emit(&[tid]);
                                if let Some(e) = err { ctx2.error(e); }
                            });
                        }
                    }
                    "error" => {
                        let m = ev["error"]["message"].as_str().unwrap_or("lỗi không rõ").to_string();
                        ctx.error(format!("Qwen: {m}"));
                    }
                    "session.finished" => break 'outer,
                    _ => {}
                }
            }
        }
    }
    let _ = sink.close().await;
    // Chờ các bản dịch còn dở (tối đa 15 giây).
    let _ = timeout(Duration::from_secs(15), async { while tasks.join_next().await.is_some() {} }).await;
    result
}

#[allow(clippy::too_many_arguments)]
async fn translate(
    http: &reqwest::Client,
    url: &str,
    key: &str,
    model: &str,
    src: &str,
    tgt: &str,
    text: &str,
    history: &[(String, String)],
) -> Result<String, DichError> {
    let (sn, tn) = (lang::english_name(src), lang::english_name(tgt));
    let mut system = format!(
        "You are a professional live interpreter in a face-to-face conversation. \
         Translate the user's message from {sn} to {tn}. Output ONLY the translation, \
         no explanations, no quotes, no romanization. Keep it natural and spoken."
    );
    if tgt == "ja" {
        system.push_str(" Use natural polite Japanese (です/ます form) with standard kanji.");
    }
    if tgt == "vi" {
        system.push_str(" Use natural, polite Vietnamese with full diacritics.");
    }
    if !history.is_empty() {
        system.push_str("\nRecent conversation for context (do not translate it):\n");
        for (o, t) in history {
            system.push_str(&format!("- {o} => {t}\n"));
        }
    }
    let body = json!({
        "model": model,
        "messages": [
            { "role": "system", "content": system },
            { "role": "user", "content": text }
        ],
        "temperature": 0.2,
        "enable_thinking": false
    });
    let resp = http
        .post(url)
        .bearer_auth(key)
        .json(&body)
        .send()
        .await
        .map_err(|e| DichError::Network { msg: format!("Gọi Qwen dịch lỗi: {e}") })?;
    let status = resp.status();
    let v: Value = resp.json().await.map_err(|e| DichError::Network { msg: e.to_string() })?;
    if !status.is_success() {
        let m = v["error"]["message"].as_str().or(v["message"].as_str()).unwrap_or("lỗi không rõ");
        return Err(DichError::Api { msg: format!("Qwen dịch ({status}): {m}") });
    }
    let out = v["choices"][0]["message"]["content"].as_str().unwrap_or("").trim().to_string();
    if out.is_empty() {
        return Err(DichError::Api { msg: "Qwen trả về bản dịch rỗng".into() });
    }
    Ok(out)
}
