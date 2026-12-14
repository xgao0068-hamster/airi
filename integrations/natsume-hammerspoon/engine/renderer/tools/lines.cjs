'use strict';
// 收一批真实台词做气泡断行对照（去网页方案 4.4）：
//   japanese-lines.json 的中文整句、句式（%1 换成常见应用名）；状态机回话（桌面宿主.html 的 DATA.SM）；
//   各插件 Lua 里出现过的中文台词（带句末标点的字符串字面量）；再补几类边界：中英混排、长网址、带换行、全是标点、超长一句。
// 用法：node lines.cjs <输出.json> [上限=200]
const fs = require('fs'), path = require('path');
const W = path.resolve(__dirname, '../../..');
const 插件 = W + '/hammerspoon/plugins';
const [, , 出, 上限参] = process.argv;
if (!出) { console.error('用法：node lines.cjs <输出.json> [上限]'); process.exit(2) }
const 上限 = +(上限参 || 200);
const 集 = new Map();   // 句 → 来源
const 加 = (s, 源) => { if (typeof s !== 'string') return; s = s.replace(/\r/g, ''); if (s.trim().length < 1 || s.length > 160) return; if (!集.has(s)) 集.set(s, 源) };

// 边界（先放，保证在前 200 句里）
for (const s of [
  'Claude Code 跑完了，结果在 ~/LocalWorkSpace/notes.md 里。', '打开 Visual Studio Code 了。', 'Wi-Fi 断了，换成有线网络吧。',
  'https://example.com/projects/renderer/issues/42 这个链接打开了。', 'https://example.com/a/very/long/path/that/does/not/fit/in/one/line/at/all/index.html',
  '第一行。\n第二行。', '  记下了。\n', '……', '？！', '……！？……', 'OK', 'supercalifragilisticexpialidocious 这个词太长了放不下。',
  '今天 3 个会、2 封邮件没回，还有 1 个文件在下载（87%）。', '电量 15%，记得充电。', '「Safari」和『微信』都开着。',
  '这是一句故意写得很长很长的话，用来看看气泡在正文宽度二百六十四点里面会怎样换行，中文是不是逐字断开、标点有没有被挤到行首。',
]) 加(s, '边界');

// japanese-lines.json
const 台词 = JSON.parse(fs.readFileSync(插件 + '/natsume/japanese-lines.json', 'utf8'));
for (const k of Object.keys(台词.整句 || {})) 加(k, '整句');
for (const 式 of 台词.句式 || []) {
  const re = String(式.中文 || '').replace(/^\^|\$$/g, '');
  for (const 名 of ['Safari', '微信', 'Visual Studio Code', '系统设置']) 加(re.replace(/\(\.\+\)|\.\+/g, 名).replace(/\\/g, ''), '句式');
}
// 状态机回话
const 页 = fs.readFileSync(W + '/语音助手/桌面宿主.html', 'utf8');
for (const m of 页.matchAll(/"回话":\s*"((?:[^"\\]|\\.)*)"/g)) 加(JSON.parse('"' + m[1] + '"'), '状态机回话');
// Lua 里的中文台词
const lua = [];
(function 走(d) { for (const f of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, f.name); if (f.isDirectory()) 走(p); else if (f.name.endsWith('.lua')) lua.push(p) } })(插件);
for (const f of lua) {
  const t = fs.readFileSync(f, 'utf8').split('\n').filter(l => !/^\s*--/.test(l)).map(l => l.replace(/\s--.*$/, '')).join('\n');
  for (const m of t.matchAll(/"((?:[^"\\\n]|\\.){2,120})"/g)) {
    let s; try { s = JSON.parse('"' + m[1].replace(/\\(?!["\\\/bfnrtu])/g, '\\\\') + '"') } catch (e) { continue }
    // 只要中文（日语台词是念的，不进气泡）
    if (/[一-鿿]/.test(s) && !/[぀-ヿ]/.test(s) && /[。？！…~]$|……/.test(s.trim()) && !/%[sd]/.test(s)) 加(s, path.relative(插件, f));
  }
}
const 全 = [...集].map(([句, 源]) => ({ sentence: 句, 源 }));
const 选 = 全.slice(0, 上限);
fs.writeFileSync(出, JSON.stringify(选, null, 1));
const 计 = {}; for (const x of 选) { const k = x.源.split('/')[0]; 计[k] = (计[k] || 0) + 1 }
console.log(JSON.stringify({ 总共: 全.length, 取: 选.length, 来源: 计 }));
