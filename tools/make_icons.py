"""Vẽ icon mũi tên/cảnh báo cho vòng (font của vòng không có ký hiệu mũi tên) và icon app."""
import math, os, cairocffi as cairo
OUT = os.path.join(os.path.dirname(__file__), "..", "band", "src", "common")
S = 104
def surf(n=S):
    s = cairo.ImageSurface(cairo.FORMAT_ARGB32, n, n); c = cairo.Context(s)
    c.scale(n/100, n/100); c.set_line_cap(cairo.LINE_CAP_ROUND); c.set_line_join(cairo.LINE_JOIN_ROUND)
    return s, c
def head(c, x, y, ang, size=21):
    c.save(); c.translate(x, y); c.rotate(math.radians(ang))
    c.move_to(0, -size); c.line_to(size, size*.55); c.line_to(-size, size*.55); c.close_path(); c.fill(); c.restore()
W = (1, 1, 1)
def path(pts, ang, col=W):
    s, c = surf(); c.set_source_rgb(*col); c.set_line_width(14)
    c.move_to(*pts[0])
    for p in pts[1:]:
        c.curve_to(*p) if len(p) == 6 else c.line_to(*p)
    c.stroke(); e = pts[-1][-2:]; head(c, *e, ang); return s
R = {
 "up": path([(50, 90), (50, 34)], 0),
 "r": path([(30, 90), (30, 56), (30, 42, 36, 36, 50, 36), (66, 36)], 90),
 "sr": path([(38, 90), (38, 62), (38, 52, 42, 48, 48, 42), (62, 28)], 45),
 "xr": path([(30, 90), (30, 26), (66, 62)], 135),
 "ur": path([(28, 90), (28, 40), (28, 10, 72, 10, 72, 40), (72, 62)], 180),
 "mr": path([(30, 90), (30, 74), (30, 58, 52, 56, 52, 40), (52, 32)], 0),
}
def save(s, name): s.write_to_png(os.path.join(OUT, "i", name + ".png"))
def flip(s):
    o = cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S); c = cairo.Context(o)
    c.translate(S, 0); c.scale(-1, 1); c.set_source_surface(s, 0, 0); c.paint(); return o
for k, v in R.items(): save(v, k)
for k, l in (("r", "l"), ("sr", "sl"), ("xr", "xl"), ("ur", "ul"), ("mr", "ml")): save(flip(R[k]), l)
# vòng xuyến
s, c = surf(); c.set_source_rgb(*W); c.set_line_width(13); c.arc(46, 46, 22, math.radians(60), math.radians(-35)); c.stroke()
c.move_to(46, 94); c.line_to(46, 70); c.stroke(); c.move_to(64, 33); c.line_to(74, 26); c.stroke(); head(c, 78, 23, 55, 17); save(s, "rb")
# đích
s, c = surf(); c.set_source_rgb(.2, .85, .45); c.arc(50, 40, 27, math.radians(150), math.radians(30)); c.line_to(50, 92); c.close_path(); c.fill()
c.set_source_rgb(0, 0, 0); c.arc(50, 40, 11, 0, 7); c.fill(); save(s, "fin")
# cảnh báo 44px
def alert(name, f, n=48):
    s, c = surf(n); f(c); s.write_to_png(os.path.join(OUT, "i", "a_" + name + ".png"))
K = (0, 0, 0)
def tri(c):
    c.set_source_rgb(*K); c.move_to(50, 12); c.line_to(92, 86); c.line_to(8, 86); c.close_path(); c.set_line_width(9); c.stroke()
def warn(c): tri(c); c.set_line_width(10); c.move_to(50, 40); c.line_to(50, 58); c.stroke(); c.arc(50, 73, 5.5, 0, 7); c.fill()
def cam(c):
    c.set_source_rgb(*K); c.rectangle(10, 30, 56, 42); c.fill(); c.move_to(70, 46); c.line_to(92, 32); c.line_to(92, 70); c.line_to(70, 56); c.close_path(); c.fill()
def rail(c):
    c.set_source_rgb(*K); c.set_line_width(13); c.move_to(16, 22); c.line_to(84, 78); c.move_to(84, 22); c.line_to(16, 78); c.stroke()
def stop(c):
    c.set_source_rgb(*K)
    for i in range(8): a = math.radians(22.5+45*i); c.line_to(50+42*math.cos(a), 50+42*math.sin(a))
    c.close_path(); c.fill(); c.set_source_rgb(1, 1, 1); c.rectangle(26, 43, 48, 14); c.fill()
def bump(c):
    c.set_source_rgb(*K); c.set_line_width(11); c.move_to(8, 70); c.line_to(26, 70); c.curve_to(36, 34, 64, 34, 74, 70); c.line_to(92, 70); c.stroke()
def toll(c):
    c.set_source_rgb(*K); c.set_line_width(11); c.rectangle(16, 34, 24, 50); c.fill(); c.move_to(40, 46); c.line_to(92, 30); c.stroke()
def light(c):
    c.set_source_rgb(*K); c.rectangle(32, 8, 36, 84); c.fill()
    for y, k in ((24, (1, .25, .2)), (50, (1, .8, .1)), (76, (.2, .85, .4))): c.set_source_rgb(*k); c.arc(50, y, 10, 0, 7); c.fill()
def no(c):
    c.set_source_rgb(*K); c.set_line_width(12); c.arc(50, 50, 36, 0, 7); c.stroke(); c.move_to(26, 26); c.line_to(74, 74); c.stroke()
for n, f in dict(warn=warn, cam=cam, rail=rail, stop=stop, bump=bump, toll=toll, light=light, no=no).items(): alert(n, f)
# mũi tên vị trí trên bản đồ
s, c = surf(36); c.set_source_rgb(0, 0, 0); c.arc(50, 50, 48, 0, 7); c.fill(); c.set_source_rgb(1, 1, 1)
c.move_to(50, 12); c.line_to(78, 80); c.line_to(50, 66); c.line_to(22, 80); c.close_path(); c.fill(); s.write_to_png(os.path.join(OUT, "i", "me.png"))
# icon app: launcher đặt icon đúng số điểm ảnh, 96x96 là vừa; nội dung thu nhỏ vì launcher của vòng cắt viền; không đổi được sau lần cài đầu
def logo(n, path_, bg=True):
    s, c = surf(n)
    if bg: c.set_source_rgb(.04, .36, .95); c.rectangle(0, 0, 100, 100); c.fill()
    c.set_source_rgb(1, 1, 1); c.set_line_width(11); c.move_to(38, 74); c.line_to(38, 52); c.curve_to(38, 42, 43, 38, 52, 38); c.line_to(58, 38); c.stroke(); head(c, 61, 38, 90, 13)
    s.write_to_png(path_)
logo(96, os.path.join(OUT, "logo.png"))
ic = os.path.join(os.path.dirname(__file__), "..", "ios", "App", "Assets.xcassets", "AppIcon.appiconset"); os.makedirs(ic, exist_ok=True)
s, c = surf(1024); p = os.path.join(ic, "icon.png"); logo(1024, p)
