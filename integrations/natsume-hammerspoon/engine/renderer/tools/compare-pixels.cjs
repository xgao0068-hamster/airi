'use strict';
// 逐像素比两组 .rgba（预乘 RGBA8、行从上到下），报每帧差异，并判断差异是否只在边缘。
// 用法：node compare-pixels.cjs <参考目录（网页）> <对比目录（原生）> [差异图输出目录]
// 指标：
//   差>0 / 差>2 / 差>8：任一通道差超过该值的像素数
//   最大：最大通道差；平均偏差 R/G/B/A：所有不全透明像素上（原生−网页）的平均值（看颜色、预乘有没有系统性偏）
//   边缘占比：差>2 的像素里，参考图 3×3 邻域内最大通道跳变 >48（轮廓、抗锯齿处）的比例
//   质心偏移：两图按 alpha 加权的质心之差（像素，看是不是整体偏了半个像素）
//   差异图（可选）：左参考、中原生、右差×8（灰底），PNG
const fs = require('fs'), path = require('path'), zlib = require('zlib');
const [, , 甲, 乙, 图出] = process.argv;
if (!甲 || !乙) { console.error('用法：node compare-pixels.cjs <参考目录> <对比目录> [差异图目录]'); process.exit(2) }
const 甲单 = JSON.parse(fs.readFileSync(path.join(甲, '清单.json'), 'utf8')), 帧 = 甲单.帧 || 甲单;
const 乙单0 = JSON.parse(fs.readFileSync(path.join(乙, "清单.json"), "utf8")), 乙单 = 乙单0.帧 || 乙单0;
if (图出) fs.mkdirSync(图出, { recursive: true });
function png(file, w, h, rgba) {
  const crcT = new Int32Array(256).map((_, n) => { let c = n; for (let k = 0; k < 8; k++)c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c });
  const crc = b => { let c = -1; for (const x of b) c = crcT[(c ^ x) & 255] ^ (c >>> 8); return (c ^ -1) >>> 0 };
  const chunk = (t, d) => { const l = Buffer.alloc(4); l.writeUInt32BE(d.length); const td = Buffer.concat([Buffer.from(t), d]), c = Buffer.alloc(4); c.writeUInt32BE(crc(td)); return Buffer.concat([l, td, c]) };
  const raw = Buffer.alloc((w * 4 + 1) * h); for (let y = 0; y < h; y++) { raw[y * (w * 4 + 1)] = 0; rgba.copy ? rgba.copy(raw, y * (w * 4 + 1) + 1, y * w * 4, (y + 1) * w * 4) : raw.set(rgba.subarray(y * w * 4, (y + 1) * w * 4), y * (w * 4 + 1) + 1) }
  const ih = Buffer.alloc(13); ih.writeUInt32BE(w, 0); ih.writeUInt32BE(h, 4); ih[8] = 8; ih[9] = 6;
  fs.writeFileSync(file, Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ih), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]));
}
const 行 = [];
for (const f of 帧) {
  const a = fs.readFileSync(path.join(甲, f.序号 + '.rgba')), b = fs.readFileSync(path.join(乙, f.序号 + '.rgba')), w = f.宽, h = f.高;
  const 乙帧 = 乙单.find(x => x.序号 === f.序号);
  if (a.length !== b.length || 乙帧.宽 !== w) { 行.push({ 序号: f.序号, 名: f.名, 错: '尺寸不同' }); continue }
  let d0 = 0, d2 = 0, d8 = 0, max = 0, edge = 0, n = 0; const sum = [0, 0, 0, 0], cA = [0, 0, 0], cB = [0, 0, 0];
  const 跳 = (x, y) => { let m = 0; const i = (y * w + x) * 4; for (let dy = -1; dy <= 1; dy++)for (let dx = -1; dx <= 1; dx++) { const xx = x + dx, yy = y + dy; if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue; const j = (yy * w + xx) * 4; for (let c = 0; c < 4; c++)m = Math.max(m, Math.abs(a[i + c] - a[j + c])) } return m };
  const diff = 图出 ? Buffer.alloc(w * 3 * h * 4) : null;
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const i = (y * w + x) * 4; let m = 0;
    for (let c = 0; c < 4; c++) m = Math.max(m, Math.abs(a[i + c] - b[i + c]));
    if (a[i + 3] || b[i + 3]) { n++; for (let c = 0; c < 4; c++) sum[c] += b[i + c] - a[i + c] }
    cA[0] += a[i + 3] * x; cA[1] += a[i + 3] * y; cA[2] += a[i + 3]; cB[0] += b[i + 3] * x; cB[1] += b[i + 3] * y; cB[2] += b[i + 3];
    if (m > 0) d0++; if (m > 2) { d2++; if (跳(x, y) > 48) edge++ } if (m > 8) d8++; max = Math.max(max, m);
    if (diff) {
      const o = (y * w * 3 + x) * 4;
      for (let c = 0; c < 4; c++) { diff[o + c] = a[i + c]; diff[o + w * 4 + c] = b[i + c] }
      const v = Math.min(255, m * 8), o2 = o + w * 8; diff[o2] = 128 + (v >> 1); diff[o2 + 1] = 128 - (v >> 1); diff[o2 + 2] = 128 - (v >> 1); diff[o2 + 3] = 255;
    }
  }
  if (diff) png(path.join(图出, f.序号 + '.png'), w * 3, h, diff);
  const r = v => Math.round(v * 1000) / 1000;
  行.push({ 序号: f.序号, 名: f.名, 尺寸: w + '×' + h, 有色像素: n, '差>0': d0, '差>2': d2, '差>8': d8, 最大: max, 边缘占比: d2 ? r(edge / d2) : 1, 平均偏差: sum.map(s => r(s / Math.max(n, 1))), 质心偏移: [r(cB[0] / cB[2] - cA[0] / cA[2]), r(cB[1] / cB[2] - cA[1] / cA[2])] });
}
console.log(JSON.stringify(行));
const 表头 = ['序号', '名', '尺寸', '有色像素', '差>0', '差>2', '差>8', '最大', '边缘占比', '平均偏差', '质心偏移'];
console.error('| ' + 表头.join(' | ') + ' |\n|' + 表头.map(() => '---').join('|') + '|\n' + 行.map(x => '| ' + 表头.map(k => Array.isArray(x[k]) ? x[k].join(', ') : (x[k] ?? x.错 ?? '')).join(' | ') + ' |').join('\n'));
