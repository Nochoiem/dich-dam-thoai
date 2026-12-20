# Gói tin iPhone ↔ app trên vòng

JSON UTF-8 qua `system.interconnect` (lệnh 20/8 xuống vòng, 20/9 lên iPhone). Chữ gửi xuống vòng chỉ dùng ASCII vì font vòng thiếu chữ có dấu.

| `t` | Chiều | Trường |
|---|---|---|
| `n` | xuống | `i` mũi tên, `d` khoảng cách, `r` tên đường, `e` giờ đến, `k` còn lại, `s` tốc độ (-1 là chưa có), `l` giới hạn, `o`=1 quá tốc độ, `a`=[icon, chữ, khoảng cách], `b` rung 1 ngắn / 2 dài |
| `m` | xuống | `p` = [x, y, dài, góc, loại, ...] tối đa 48 đoạn; x, y là tâm đoạn trong khung 336×236; loại 0 đường nhỏ, 1 đường lớn, 2 tuyến |
| `x` | xuống | `r` lý do dừng, `b`=1 rung dài |
| `w` | xuống | iPhone đã nối nhưng chưa dẫn đường |
| `hi` | lên | app vừa mở hoặc xin gửi lại hình |

iPhone chỉ gửi hình mới khi gói trước đã được vòng xác nhận, và chỉ giữ hình mới nhất.
