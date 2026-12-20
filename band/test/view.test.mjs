import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync, mkdtempSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
const dir = mkdtempSync(join(tmpdir(), 'v')); const f = join(dir, 'view.mjs')
writeFileSync(f, readFileSync(new URL('../src/common/view.js', import.meta.url)))
const V = await import(f)

test('mọi icon đều có file', () => {
  for (const i of V.ICONS) assert.ok(existsSync(new URL(`../src/common/i/${i}.png`, import.meta.url)), i)
  for (const i of V.ALERTS) assert.ok(existsSync(new URL(`../src/common/i/a_${i}.png`, import.meta.url)), i)
})
test('parse nhận chuỗi, {data: chuỗi}, đối tượng; bỏ rác', () => {
  const m = { t: 'n', d: '50 m' }
  for (const x of [JSON.stringify(m), { data: JSON.stringify(m) }, { data: m }, m]) assert.equal(V.parse(x).d, '50 m')
  for (const x of [null, '', 'abc', '{', {}, { data: '' }, '[]', '5']) assert.equal(V.parse(x), null)
})
test('nav có giá trị an toàn khi thiếu trường', () => {
  const v = V.nav({}); assert.equal(v.speed, '--'); assert.equal(v.limit, ''); assert.equal(v.alert, ''); assert.match(v.icon, /up\.png$/)
  const w = V.nav({ i: 'l', s: 0, l: 50, o: 1, a: ['cam', 'Camera', '200 m'] })
  assert.equal(w.speed, '0'); assert.equal(w.limit, '50'); assert.equal(w.over, true); assert.match(w.alertIcon, /a_cam/)
  assert.match(V.nav({ i: '../x' }).icon, /up\.png$/)
})
test('bản đồ chỉ đổi đoạn khác và ẩn đoạn thừa', () => {
  let s = V.blank(); const p = [100, 100, 40, 0, 2, 50, 60, 20, 45, 0]
  let c = V.mapChanges(s, p); assert.equal(c.length, 2); for (const [i, x] of c) s[i] = x
  assert.deepEqual([s[0].x, s[0].y, s[0].w, s[0].h], [74, 94, 52, 12])
  assert.equal(V.mapChanges(s, p).length, 0); assert.equal(V.mapChanges(s, p.slice(0, 5)).length, 1)
  assert.equal(V.mapChanges(V.blank(), Array(5 * 80).fill(1)).length, V.SEGMENTS)
})
test('chữ cố định trên vòng không có dấu (font vòng thiếu chữ có dấu)', () => {
  const ux = readFileSync(new URL('../src/pages/index/index.ux', import.meta.url), 'utf8')
  const tpl = ux.split('<script>')[0]; assert.ok(/^[\x00-\x7f]*$/.test(tpl))
  for (const s of ux.matchAll(/'([^']*)'/g)) assert.ok(/^[\x00-\x7f]*$/.test(s[1]), s[1])
})
