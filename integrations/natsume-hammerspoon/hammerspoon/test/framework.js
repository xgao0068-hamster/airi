// 网页那边的测试用（R4）：node 跑，不用网页应用。
// load(文件, [名字…])：在一个假的 window / document 里跑那个页面脚本，把闭包里这些名字的函数拿出来。
// 页面脚本不用为测试改：读进来后在最后的「})();」前面插一行把名字交出来，原文件不动。
// 时区按 run.sh 设的 TZ=Asia/Shanghai（本地当北京）。
'use strict';
const fs = require('fs');
const vm = require('vm');
const path = require('path');

const root = path.resolve(__dirname, '..');

// 什么都能读、什么都能调的假 DOM 节点：页面脚本启动时摸的 $q、$body 这些都给它
function stub() {
  const fn = function () { return p; };
  const p = new Proxy(fn, {
    get(t, k) {
      if (k === Symbol.toPrimitive) return () => '';
      if (k === 'value' || k === 'textContent' || k === 'innerHTML') return '';
      if (k === 'length') return 0;
      if (k === 'dataset' || k === 'style') return {};
      if (k === 'then') return undefined;
      return p;
    },
    set() { return true; },
    apply() { return p; },
  });
  return p;
}

// before：先在同一个假 window 里跑的脚本（插件的 part.js 要先有 plugins/launcher/launcher.js 给的 window.launcherCore）
function load(file, names, before) {
  const src = fs.readFileSync(path.join(root, file), 'utf8');
  const end = src.lastIndexOf('})();');
  if (end < 0) throw new Error(file + ' 末尾没有 })();');
  const out = '\n;globalThis.__exports = { ' + names.map((n) => n + ': typeof ' + n + ' === "undefined" ? undefined : ' + n).join(', ') + ' };\n';
  const code = src.slice(0, end) + out + src.slice(end);
  const sandbox = {
    window: {}, document: stub(), console: { log() {}, warn() {}, error() {} },   // 页面没接 Lua 时 post() 会往控制台打，测试里不要
    setInterval() { return 0; }, clearInterval() {}, setTimeout() { return 0; }, clearTimeout() {},
    requestAnimationFrame() {}, Image: function () { return stub(); }, getComputedStyle: () => stub(),
  };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  for (const b of before || []) vm.runInContext(fs.readFileSync(path.join(root, b), 'utf8'), sandbox, { filename: b });
  vm.runInContext(code, sandbox, { filename: file });
  for (const n of names) if (sandbox.__exports[n] === undefined) throw new Error(file + ' 里没有 ' + n);
  return sandbox.__exports;
}

let passed = 0;
const failed = [];
function section(name) { console.log('\n' + name); }
function it(name, fn) {
  try { fn(); passed++; console.log('  ✓ ' + name); }
  catch (e) { failed.push(name); console.log('  ✗ ' + name + '\n      ' + String(e && e.stack || e).split('\n').slice(0, 4).join('\n      ')); }
}
const show = (v) => (typeof v === 'string' ? '「' + v + '」' : JSON.stringify(v));
function eq(a, b, what) { if (a !== b) throw new Error((what || '不相等') + '：要 ' + show(b) + '，实际 ' + show(a)); }
function same(a, b, what) { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error((what || '不一样') + '：要 ' + show(b) + '，实际 ' + show(a)); }
function has(s, part, what) { if (typeof s !== 'string' || !s.includes(part)) throw new Error((what || '没找到') + '：' + show(s) + ' 里没有 ' + show(part)); }
function ok(v, what) { if (!v) throw new Error(what || '应该为真'); }
function done() {
  console.log('\n' + passed + ' 过，' + failed.length + ' 失败');
  process.exit(failed.length ? 1 : 0);
}

module.exports = { load, section, it, eq, same, has, ok, done, root };
