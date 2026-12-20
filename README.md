# Dẫn Đường cho Mi Band 8 Pro

App iPhone (iOS 17+) dẫn đường bằng tiếng Việt, gửi mũi tên, cảnh báo và bản đồ lên Xiaomi Smart Band 8 Pro.

- `ios/`: app iPhone (SwiftUI). Tìm đường bằng Valhalla, đường phố và biển báo từ OpenStreetMap, bản đồ nền Apple Maps.
- `band/`: app trên vòng (Xiaomi Vela quick app). Bản đã đóng gói nằm ở `ios/App/Resources/bandapp.rpk` và app iPhone tự cài lên vòng.
- `docs/THIET-KE.md`: thiết kế. `docs/GIAO-THUC.md`: gói tin giữa iPhone và vòng.

Sửa app vòng: tăng `versionCode` trong `band/src/manifest.json`, chạy `tools/build_band.sh`.

Phần giao thức Bluetooth trong `ios/App/Vendor/Freeband` lấy từ [Freeband](https://github.com/rfivesix/freeband) (MIT, giữ nguyên giấy phép), có sửa nhỏ ghi trong mã.
