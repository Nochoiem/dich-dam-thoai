# Dịch Đàm Thoại — app iPhone dịch hội thoại 2 chiều (lõi Rust)

Bấm mic một lần, hai người cứ nói tự nhiên. App tự nhận ra câu đó là tiếng Việt hay tiếng Nhật
(hoặc cặp bất kỳ) và dịch sang tiếng còn lại — **không phải bấm đổi chiều**.
Tiếng Nhật hiện **Kanji + furigana (hiragana nhỏ phía trên)**, có thể bật thêm dòng hiragana đầy đủ.

## Khác gì app cũ (my-translator-mobile)

| | App cũ | App này |
|---|---|---|
| Soniox | `translation: one_way` → chỉ dịch 1 hướng | `translation: two_way` (language_a / language_b) → dịch 2 chiều liên tục |
| Qwen | `livetranslate` phải chọn sẵn ngôn ngữ nguồn | `qwen3-asr-flash-realtime` tự nhận diện ngôn ngữ từng câu → Qwen Plus dịch sang tiếng còn lại |
| Tiếng Nhật | chữ thường | Kanji + furigana (từ điển IPADIC chạy offline trên máy) |
| Ngôn ngữ lập trình | React Native (TypeScript) | Lõi **Rust** + giao diện **SwiftUI** native |

## Cấu trúc

```
core/        Lõi Rust (crate dichcore): WebSocket Soniox/Qwen, ghép câu, xác định ngôn ngữ,
             gọi API dịch, furigana (lindera + IPADIC), lưu lịch sử JSON. Xuất sang Swift bằng UniFFI.
ios/         App SwiftUI: ghi âm micro (AVAudioEngine → PCM 16 kHz), giao diện chat 2 bên,
             Cài đặt (key lưu Keychain), Lịch sử. project.yml dùng cho XcodeGen.
scripts/     build-rust-ios.sh: build Rust cho iPhone → DichCore.xcframework + Swift bindings.
.github/     Workflow build file .ipa trên máy Mac của GitHub (cho ai không có Mac).
```

Phần Swift khoảng 850 dòng (micro + vẽ màn hình); toàn bộ logic nằm trong Rust.
Không dùng được 100% Rust cho giao diện iPhone một cách ổn định, nên đây là cách làm chuẩn: Rust làm lõi, SwiftUI làm vỏ.

## Cách 1 — Có máy Mac

1. Cài **Xcode** (App Store), **Rust**: `curl https://sh.rustup.rs -sSf | sh`, **XcodeGen**: `brew install xcodegen`
   (nếu build báo thiếu cmake: `brew install cmake`).
2. Build lõi Rust:
   ```bash
   ./scripts/build-rust-ios.sh
   ```
3. Tạo project Xcode và mở:
   ```bash
   cd ios && xcodegen generate && open DichDamThoai.xcodeproj
   ```
4. Trong Xcode: chọn target **DichDamThoai → Signing & Capabilities → Team** = Apple ID của bạn
   (đổi Bundle Identifier thành tên riêng, vd `com.quan.dichdamthoai`).
5. Cắm iPhone, bật **Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển**, bấm ▶︎ Run.

## Cách 2 — Không có Mac (Windows cũng được)

1. Đẩy thư mục này lên một repo GitHub (repo public thì máy Mac của GitHub Actions miễn phí).
2. Tab **Actions → Build iOS IPA → Run workflow**. Chờ ~15–25 phút, tải artifact `DichDamThoai-ipa`.
3. Cài file `.ipa` lên iPhone bằng **Sideloadly** (Windows/Mac) hoặc AltStore, đăng nhập Apple ID.
   Apple ID miễn phí: app chạy được 7 ngày, sau đó cài lại (tài khoản Developer 99 USD/năm thì 1 năm).

## Dùng app

1. Lần đầu mở → **Cài đặt**: chọn cặp ngôn ngữ (mặc định Việt ⇄ Nhật), chọn Soniox hoặc Qwen, dán API key.
   - Soniox: key tại <https://console.soniox.com> (rẻ, ~0,12 USD/giờ, khuyên dùng).
   - Qwen: key DashScope tại Model Studio; chọn đúng khu vực của key (Quốc tế / Trung Quốc).
     Model dịch mặc định `qwen3.7-plus`; nếu báo không có model thì đổi thành `qwen-plus`.
2. Bấm **mic** → nói. Người A (tiếng Việt) hiện bên trái màu xanh dương, người B (tiếng Nhật) bên phải màu xanh lá,
   mỗi câu có nhãn ngôn ngữ đã nhận diện, câu gốc nhỏ phía trên, bản dịch to phía dưới.
3. Bấm **■** để dừng; bấm mic lại để nói tiếp trong cùng cuộc hội thoại. Nút ✎ = cuộc hội thoại mới.
4. **Lịch sử** (🕘): xem lại, chia sẻ dạng văn bản, vuốt để xoá. Mọi thứ chỉ lưu trên máy.

## Kiểm thử lõi Rust (Linux/Mac)

```bash
cd core && cargo test
```
11 test: ghép câu 2 chiều Soniox, đổi người nói, furigana, đoán ngôn ngữ, lịch sử,
và 2 test end-to-end với server Soniox/Qwen giả lập (kiểm tra header key, cấu hình `two_way`, dừng phiên, lưu file).

## Ghi chú kỹ thuật

- Soniox: `wss://stt-rt.soniox.com/transcribe-websocket`, key gửi qua header `Authorization: Bearer` (trường `api_key` trong
  config sắp bị Soniox bỏ), model `stt-rt-v5`, `enable_endpoint_detection` để chốt câu nhanh, tự kết nối lại tối đa 3 lần.
- Bản dịch Soniox đến theo từng khúc sau câu gốc, có thể đến trễ khi người kia đã nói → được gắn vào lượt gần nhất có
  ngôn ngữ = `source_language`.
- Qwen: không gửi `language` để ASR tự nhận diện; nếu ASR trả ngôn ngữ ngoài cặp (vd nhầm `zh` cho câu tiếng Nhật)
  thì app đoán lại theo chữ viết (có kana → Nhật, có dấu tiếng Việt → Việt…). Dịch bằng API chat
  (`enable_thinking: false` cho nhanh), kèm 4 câu trước làm ngữ cảnh.
- Furigana: tách từ bằng lindera + IPADIC nhúng trong app (offline), căn okurigana (食(た)べる, 美味(おい)しい),
  có bảng sửa cách đọc hội thoại (日本 → にほん, 今日 → きょう…). Từ điển làm app nặng thêm khoảng vài chục MB.
- Chỉ hiện chữ, không phát TTS (tránh loa dội vào mic).

## Bản web (chạy trên homelab, mở bằng trình duyệt)

- `server/`: server Rust (axum) dùng chung lõi `core/`. Trình duyệt gửi âm thanh 16 kHz qua WebSocket `/ws`,
  server chạy Soniox/Qwen + furigana rồi trả từng lượt nói về. Lịch sử lưu trong volume `/data`.
- Image Docker: `ghcr.io/nochoiem/dich-dam-thoai-web:latest` (GitHub tự build khi sửa `core/` hoặc `server/`).
- Cài: dán `deploy/portainer-stack.yml` vào Portainer (đổi `APP_PASSWORD`), rồi thêm route Cloudflare Tunnel
  `dich.nochoiem.io.vn` → `http://192.168.31.14:8090`. Bắt buộc HTTPS thì trình duyệt mới cho dùng micro.
