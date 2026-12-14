'use strict';
// 比气泡断行：网页（bubble-web.cjs 的结果）对原生（natsume-render 气泡 的 原生.json）。
// 每句比：行数、每行断在哪（行文字去掉行尾空白后逐行相同）、气泡 w / h（差 ≤ 1 点算过）。
// 用法：node compare-line-breaks.cjs <网页.json（WKWebView 或 Chrome）> <原生.json>
const fs = require('fs');
const [, , 网参, 原参] = process.argv;
const 网 = JSON.parse(fs.readFileSync(网参, 'utf8')).结果, 原 = JSON.parse(fs.readFileSync(原参, 'utf8')).结果;
// 行文字规整：网页那边空行（只有换行符）量不到字形，会和相邻行连在一起（「#写\n\n」、开头的「\n」）——
// 所以按换行拆开、去行尾空白、去掉空行再比每行文字；空行算没算对由气泡高度（= 行数）管
const 规 = l => l.flatMap(x => x.split('\n')).map(x => x.replace(/[ \t]+$/, '')).filter(x => x !== '');
let 同 = 0, 尺寸过 = 0; const 不同 = [];
for (let i = 0; i < 网.length; i++) {
  const a = 网[i], b = 原[i];
  const 行同 = JSON.stringify(规(a.行)) === JSON.stringify(规(b.lines));
  const 尺 = Math.abs(a.w - b.w) <= 1 && Math.abs(a.h - b.h) <= 1;
  if (行同) 同++; if (尺) 尺寸过++;
  if (!行同 || !尺) 不同.push({ i, 句: a.句, 网页: { w: a.w, h: a.h, 行: a.行 }, 原生: { w: b.w, h: b.h, 行: b.lines } });
}
console.log(JSON.stringify({ 句: 网.length, 断行一致: 同, '尺寸差≤1': 尺寸过 }));
for (const d of 不同.slice(0, 20)) console.log(JSON.stringify(d));
