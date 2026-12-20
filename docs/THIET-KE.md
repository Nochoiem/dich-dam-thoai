# Thiết kế (20/12/2026)

**Mục đích:** chỉ đường, bản đồ, cảnh báo tốc độ và biển báo ngay trên Mi Band 8 Pro, dùng với iPhone 17 và iPhone 14.

**Không làm:** báo cáo cộng đồng kiểu G Navigation, tài khoản, máy chủ riêng, đọc chỉ đường của Google Maps (iOS không cho).

**Hỏng nếu:** chỉ sai chỗ rẽ, im lặng khi mất kết nối, làm vòng treo, hoặc tự đoán giới hạn tốc độ.

## Cách nối vòng
1. Nối thẳng BLE bằng khoá của vòng (đã chọn): có bản đồ, có rung riêng. Phải đóng Mi Fitness.
2. Thông báo iOS qua Mi Fitness (dự phòng, có sẵn trong app): chỉ có chữ.
3. SDK Xiaomi: chỉ có cho Android, loại.

## Quyết định
- Vòng không có canvas: iPhone chiếu bản đồ thành tối đa 48 đoạn thẳng, vòng xếp bằng `div` xoay.
- Không có tốc độ trong OpenStreetMap thì để trống; người dùng có thể tự đặt mức mặc định.
- Tìm đường dùng máy chủ công cộng FOSSGIS (tối đa 1 yêu cầu/giây, dùng cá nhân). Địa chỉ ở `Valhalla.base`, đổi được sang máy nhà.

## Chưa kiểm chứng trên vòng thật
Cài rpk qua BLE V1, `system.interconnect` khi đối tác là iPhone, `transform: rotate`, tốc độ làm mới.
