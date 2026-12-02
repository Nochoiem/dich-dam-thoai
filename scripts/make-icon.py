#!/usr/bin/env python3
"""Tạo icon app iOS (1024x1024, không trong suốt) từ ios/icon.png.
Ảnh không vuông sẽ được đặt giữa nền trắng. Không có ios/icon.png thì tạo icon mặc định."""
import os
import sys
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# Ưu tiên ios/icon.png; nếu không có thì lấy ảnh png/jpg bất kỳ đặt trong thư mục ios/.
SRC = os.path.join(ROOT, "ios", "icon.png")
if not os.path.exists(SRC):
    imgs = sorted(f for f in os.listdir(os.path.join(ROOT, "ios"))
                  if f.lower().endswith((".png", ".jpg", ".jpeg", ".webp")))
    if imgs:
        SRC = os.path.join(ROOT, "ios", imgs[0])
DST = os.path.join(ROOT, "ios", "DichDamThoai", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")
SIZE = 1024

if os.path.exists(SRC):
    img = Image.open(SRC).convert("RGBA")
    # Phóng/thu ảnh cho vừa 92% khung (chừa lề vì iOS bo tròn góc icon).
    scale = SIZE * 0.92 / max(img.width, img.height)
    img = img.resize((max(1, round(img.width * scale)), max(1, round(img.height * scale))), Image.LANCZOS)
    canvas = Image.new("RGBA", (SIZE, SIZE), (255, 255, 255, 255))
    canvas.alpha_composite(img, ((SIZE - img.width) // 2, (SIZE - img.height) // 2))
    out = canvas.convert("RGB")
    print(f"Icon từ {SRC} ({img.width}x{img.height})")
else:
    out = Image.new("RGB", (SIZE, SIZE), (37, 99, 235))
    d = ImageDraw.Draw(out)
    font = ImageFont.load_default(size=300)
    for text, y in (("VI", 330), ("JA", 690)):
        w = d.textlength(text, font=font)
        d.text(((SIZE - w) / 2, y), text, font=font, fill="white", anchor="lm")
    print("Không có ios/icon.png → dùng icon mặc định")

out.save(DST, "PNG")
print("Đã lưu", DST)

# Icon Android (mipmap) — chỉ tạo nếu có project Android.
ARES = os.path.join(ROOT, "android", "app", "src", "main", "res")
if os.path.isdir(os.path.dirname(ARES)):
    for folder, px in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
        d = os.path.join(ARES, f"mipmap-{folder}")
        os.makedirs(d, exist_ok=True)
        small = out.resize((px, px), Image.LANCZOS)
        small.save(os.path.join(d, "ic_launcher.png"), "PNG")
        # Icon tròn: cắt hình tròn, ngoài vòng trong suốt.
        mask = Image.new("L", (px, px), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, px - 1, px - 1), fill=255)
        rnd = small.convert("RGBA")
        rnd.putalpha(mask)
        rnd.save(os.path.join(d, "ic_launcher_round.png"), "PNG")
    print("Đã tạo icon Android")
sys.exit(0)
