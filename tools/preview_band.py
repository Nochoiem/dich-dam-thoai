"""Dựng thử màn hình vòng bằng HTML từ chính template/CSS của quick app (không phải máy ảo Vela)."""
import re, json, sys, os, subprocess
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."); src = os.path.join(root, "band/src")
ux = open(f"{src}/pages/index/index.ux").read(); css = re.search(r"<style>(.*?)</style>", ux, re.S).group(1)
msgs = json.load(open(sys.argv[1])); outp = sys.argv[2]
js = open(f"{src}/common/view.js").read().replace("export {", "window.V = {")
html = f"""<meta charset=utf8><style>*{{box-sizing:border-box;margin:0}}body{{background:#444;display:flex;gap:24px;padding:24px;font-family:Arial}}
div{{display:flex;flex-shrink:0}}.page{{position:relative;overflow:hidden;border-radius:48px}}span{{display:block;overflow:hidden;white-space:nowrap}}{css}
.bigRoad{{white-space:normal}}.nav{{position:relative;flex-shrink:0}}.map{{overflow:hidden}}</style><body><script>{js}
for(const s of {json.dumps(msgs)}){{const v=V.nav(s.n);const segs=V.blank();for(const[i,x]of V.mapChanges(segs,s.m))segs[i]=x;
const I=p=>'file://{src}'+p;document.body.insertAdjacentHTML('beforeend',`<div class=page><div class=nav><div class=top><img class=arrow src="${{I(v.icon)}}"><div class=topText><span class=dist>${{v.dist}}</span><span class=eta>${{v.eta}}</span></div></div>`+
(v.alert?`<div class="alertRow ${{v.over?'alertRed':''}}"><img class=alertIcon src="${{I(v.alertIcon)}}"><span class=alertText>${{v.alert}}</span><span class=alertDist>${{v.alertDist}}</span></div>`:`<div class=roadRow><span class=road>${{v.road}}</span></div>`)+
(s.big?`<div class=big><span class=bigRoad>${{v.road}}</span></div>`:`<div class=map>${{segs.map(q=>`<div class=seg style="left:${{q.x}}px;top:${{q.y}}px;width:${{q.w}}px;height:${{q.h}}px;background-color:${{q.c}};border-radius:${{q.r}}px;transform:rotate(${{q.a}}deg)"></div>`).join('')}}<img class=me src="${{I('/common/i/me.png')}}"></div>`)+
`<div class=bottom><span class="speed ${{v.over?'speedOver':''}}">${{v.speed}}</span><span class=unit>km/h</span>${{v.limit?`<div class=limit><span class=limitText>${{v.limit}}</span></div>`:''}}<span class=left>${{v.left}}</span></div></div></div>`)}}</script>"""
open("/tmp/band.html", "w").write(html)
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b = p.chromium.launch(); g = b.new_page(viewport=dict(width=360*len(msgs)+24, height=528)); g.goto("file:///tmp/band.html"); g.screenshot(path=outp); b.close()
