// Exercise the real key handler and plug-ins without launching a webview.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const handlers = {};
const sent = [];
let imagePreview = false;
const noop = () => {};
function element() {
  const children = new Map();
  return {
    value: '', style: {}, dataset: {}, classList: { add: noop, remove: noop, toggle: noop },
    focus: noop, select: noop, addEventListener(name, fn) { this[name] = fn; },
    querySelector(name) {
      assert.notEqual(name, '.hl', '布局不应查询旧高亮层');
      if ((name === '.pv' && !imagePreview) || name === 'pre') return null;
      if (!children.has(name)) children.set(name, element());
      return children.get(name);
    },
    querySelectorAll: () => [],
  };
}
const doc = element();
const context = vm.createContext({
  performance,
  document: {
    readyState: 'loading', documentElement: doc, getElementById: id => doc.querySelector('#' + id),
    querySelector: name => doc.querySelector(name), addEventListener: (name, fn) => { handlers[name] = fn; },
  },
  window: { webkit: { messageHandlers: { launcher: { postMessage: msg => sent.push(msg) } } } },
  setInterval: noop, setTimeout: noop, clearTimeout: noop, requestAnimationFrame: noop,
});
for (const src of ['launcher.js', '../launcher-color/part.js', '../launcher-clipboard/part.js']) {
  vm.runInContext(fs.readFileSync(path.join(__dirname, src), 'utf8'), context, { filename: src });
}

const { launcher, launcherCore } = context.window;
const key = (key, metaKey = false) => handlers.keydown({ key, metaKey, preventDefault: noop });
launcher.open({ color: '', colors: [{ hex: '#123abc', t: Date.now() / 1000 }] });
assert.equal(launcherCore.where().sel, -1);
assert.equal(launcherCore.rows(), 1);
key('Backspace', true);
assert.equal(launcherCore.mode(), 'color');
assert.equal(launcherCore.rows(), 1);
key('Enter');
assert.equal(sent.at(-1).type, 'pick');

launcher.setClips([{ id: 'fixture', kind: 'text', text: 'clipboard', t: Date.now() / 1000 }]);
launcher.open({});
const input = doc.querySelector('#q');
input.value = 'c ';
// The real input handler switches to clipboard mode when it sees the prefix.
input.input();
assert.equal(launcherCore.where().sel, 0);
key('Backspace', true);
assert.equal(sent.at(-1).type, 'clipDelete');
assert.equal(sent.at(-1).id, 'fixture');

// #207 验收预核对：重载后马上打「c 空格」，剪贴板记录晚一拍才送到（ready 分片）。setClips 要在剪贴板模式里重画列表，
// 不然一直是「还没有记录」，要再按一个键才出来
launcher.setClips([]);
launcher.open({});
input.value = 'c ';
input.input();
assert.equal(launcherCore.mode(), 'clip');
const emptyRows = launcherCore.rows();
launcher.setClips([
  { id: 'late1', kind: 'text', text: '晚到的一', t: Date.now() / 1000 },
  { id: 'late2', kind: 'text', text: '晚到的二', t: Date.now() / 1000 },
]);
assert.equal(launcherCore.rows(), 2, `记录送到后列表当场重画（送到前 ${emptyRows} 行）`);
key('Backspace', true);
assert.equal(sent.at(-1).id, 'late1', '高亮在新送到的第一条上');

// #208 Mac 实测两次「有 enter 没 launch、面板还开着」：回车只发了 enter 日志、别的什么都没发时，补一行 enter.none 带停在哪一步
sent.length = 0;
launcher.setApps([{ path: '/Applications/Calculator.app', name: 'Calculator', bundleID: 'com.apple.calculator' }]);
launcher.open({ gen: 7 });
input.value = 'calculator';
input.input();
key('Enter');
assert.ok(sent.some(m => m.type === 'open' && m.path === '/Applications/Calculator.app'), '应用行回车发了 open');
assert.ok(!sent.some(m => m.ev === 'enter.none'), '发了 open 就不记 enter.none');
sent.length = 0;
launcher.open({ gen: 8 });
launcherCore.act(99, null);              // 选中下标落在列表外（行刚被换掉）：记了 enter，却没有可做的行
const none = sent.find(m => m.ev === 'enter.none');
assert.ok(sent.some(m => m.ev === 'enter'), '记了 enter');
assert.ok(none, '什么都没发：记 enter.none');
assert.equal(none.why, 'no-row', '停在「没有这一行」');
assert.equal(none.gen, 8, '带这次呼出的代号');

// 通过真实的剪贴板插件请求、接收并显示当前图片的缩略图。
launcher.setClips([{ id: 'photo', kind: 'image', w: 32, h: 24, t: Date.now() / 1000 }]);
launcher.open({});
imagePreview = true;
input.value = 'c ';
input.input();
const body = doc.querySelector('#body');
assert.match(body.innerHTML, /class="list"/);
assert.doesNotMatch(body.innerHTML, /class="hl"/);
assert.ok(sent.some(m => m.type === 'thumb' && m.id === 'photo'));
const url = 'data:image/png;base64,AAAA';
launcher.setThumb({ id: 'photo', url });
assert.equal(body.querySelector('.pv').querySelector('.pvc').innerHTML, '<img class="pic" src="' + url + '" alt="">');
