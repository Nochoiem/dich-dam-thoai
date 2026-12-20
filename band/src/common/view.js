// Biến gói tin từ iPhone thành dữ liệu hiển thị. Không dùng API của vòng nên test được bằng Node.
// Gói tin mô tả trong docs/GIAO-THUC.md.
var SEGMENTS = 48
var ICONS = ['up', 'r', 'sr', 'xr', 'ur', 'mr', 'l', 'sl', 'xl', 'ul', 'ml', 'rb', 'fin']
var ALERTS = ['warn', 'cam', 'rail', 'stop', 'bump', 'toll', 'light', 'no']
// 0 đường nhỏ, 1 đường lớn, 2 tuyến đang đi
var COLORS = ['#3a4048', '#69727e', '#2f9bff']
var WIDTHS = [4, 7, 12]
var HIDDEN = { x: -400, y: 0, w: 1, h: 1, a: 0, c: '#000000', r: 0 }

function str(v) { return v === undefined || v === null ? '' : String(v) }

function parse(raw) {
  if (!raw) return null
  var value = raw
  // Tuỳ firmware, dữ liệu tới là chuỗi, {data: chuỗi} hoặc đối tượng đã giải mã.
  for (var i = 0; i < 3; i++) {
    if (typeof value === 'string') {
      try { value = JSON.parse(value) } catch (e) { return null }
    }
    if (value && typeof value === 'object' && value.t) return value
    if (value && typeof value === 'object') value = value.data || value.message
    if (!value) return null
  }
  return null
}

function nav(m) {
  var over = m.o === 1
  var alert = m.a && m.a.length === 3 ? m.a : null
  var limit = m.l > 0 ? String(m.l) : ''
  return {
    icon: '/common/i/' + (ICONS.indexOf(m.i) >= 0 ? m.i : 'up') + '.png',
    dist: str(m.d),
    road: str(m.r),
    eta: str(m.e),
    left: str(m.k),
    speed: m.s >= 0 ? String(m.s) : '--',
    limit: limit,
    over: over,
    alert: alert ? str(alert[1]) : '',
    alertDist: alert ? str(alert[2]) : '',
    alertIcon: '/common/i/a_' + (alert && ALERTS.indexOf(alert[0]) >= 0 ? alert[0] : 'warn') + '.png'
  }
}

// p = [x, y, dài, góc, loại, ...]: x, y là tâm đoạn, gốc ở góc trên trái của khung bản đồ.
function segment(p, i) {
  var kind = p[i + 4]
  if (!(kind >= 0 && kind <= 2)) kind = 0
  var h = WIDTHS[kind]
  var w = p[i + 2] + h
  return { x: Math.round(p[i] - w / 2), y: Math.round(p[i + 1] - h / 2), w: w, h: h, a: p[i + 3], c: COLORS[kind], r: h >> 1 }
}

function same(a, b) {
  return a.x === b.x && a.y === b.y && a.w === b.w && a.a === b.a && a.c === b.c
}

// Trả về danh sách [vị trí, đoạn] cần thay, để vòng chỉ vẽ lại phần đổi.
function mapChanges(old, p) {
  var changes = []
  for (var i = 0; i < SEGMENTS; i++) {
    var next = p && p.length >= (i + 1) * 5 ? segment(p, i * 5) : HIDDEN
    if (!same(old[i], next)) changes.push([i, next])
  }
  return changes
}

function blank() {
  var out = []
  for (var i = 0; i < SEGMENTS; i++) out.push(HIDDEN)
  return out
}

export { SEGMENTS, ICONS, ALERTS, parse, nav, mapChanges, blank }
