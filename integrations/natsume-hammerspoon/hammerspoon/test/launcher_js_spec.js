// 启动器网页里的计算器（plugins/launcher/launcher.js 的 calc）、拼音和设置面板的打分、次数变淡、30 秒留字（需求 05）。node 跑。
// 时区换算 R5 跟着搬进了 plugins/launcher-daily/part.js，测试在 plugins/launcher-daily/tz_spec.js。
'use strict';
const T = require('./framework.js');
const { it, eq, same, has, ok } = T;
const L = T.load('plugins/launcher/launcher.js', ['calc', 'matchPy', 'useN', 'keepText', 'searchApps', 'window', 'urlOf', 'pastedURL']);

T.section('计算器 calc');

it('四则运算、先乘除后加减、括号', () => {
  eq(L.calc('1+2'), '3');
  eq(L.calc('2+3*4'), '14');
  eq(L.calc('(2+3)*4'), '20');
  eq(L.calc('10-4-3'), '3', '减法从左往右');
  eq(L.calc('100/4/5'), '5', '除法从左往右');
});

it('中文写法：× ÷ 全角括号、千分位逗号、空格', () => {
  eq(L.calc('3×4'), '12');
  eq(L.calc('3x4'), '12');
  eq(L.calc('12÷4'), '3');
  eq(L.calc('（1+2）×3'), '9');
  eq(L.calc('1,000 * 2'), '2000');
  eq(L.calc('1，000+1'), '1001');
});

it('乘方从右往左结合', () => {
  eq(L.calc('2^10'), '1024');
  eq(L.calc('2^3^2'), '512');
});

it('末尾 % 当百分之', () => {
  eq(L.calc('50%'), '0.5');
  eq(L.calc('200*15%'), '30');
  eq(L.calc('10%%'), '0.001');
});

it('负数、小数、浮点误差收到 12 位有效数字', () => {
  eq(L.calc('-3+5'), '2');
  eq(L.calc('2*-3'), '-6');
  eq(L.calc('0.1+0.2'), '0.3');
  eq(L.calc('.5+.5'), '1');
  eq(L.calc('1/3'), '0.333333333333');
});

it('不是算式的返回 null（光一个数、字母、除以零、括号不配对）', () => {
  for (const s of ['3', '-5', '1.5', 'abc', '1+', '(1+2', '1+2)', '1/0', '2(3)', '', 'v2.0', '192.168.1.1', '1e5']) {
    eq(L.calc(s), null, JSON.stringify(s));
  }
});

T.section('拼音 matchPy（需求 05 第 3 条）');

it('全拼、首字母开头对上算 2.5 档，在名字词首（3 档）之下', () => {
  same(L.matchPy('bilibili blbl', 'blbl'), { tier: 2.5, bonus: 0 });
  same(L.matchPy('bilibili blbl', 'bili'), { tier: 2.5, bonus: 0 });
  same(L.matchPy('jisuanqi jsq', 'jsq'), { tier: 2.5, bonus: 0 });
  same(L.matchPy('wangyiyunyinyue wyyyy', 'wyy'), { tier: 2.5, bonus: 0 });
  same(L.matchPy('wangyiyunyinyue wyyyy', 'wangyi yun'), { tier: 2.5, bonus: 0 }, '输入里的空格去掉再比');
});

it('首字母散开对上算 0.5 档；对不上、不是字母、只打一个字母的不算', () => {
  same(L.matchPy('wangyiyunyinyue wyyyy', 'wyy'), { tier: 2.5, bonus: 0 });
  same(L.matchPy('yinsiyuanquanxing ysyaqx', 'yaq'), { tier: 0.5, bonus: 0 });
  eq(L.matchPy('bilibili blbl', 'safari'), null);
  eq(L.matchPy('bilibili blbl', '哔哩'), null);
  eq(L.matchPy('bilibili blbl', 'b2'), null);
  eq(L.matchPy('', 'bb'), null);
  eq(L.matchPy('xitongshezhi xtsz', 'x'), null, '一个字母不比拼音');
  eq(L.matchPy(undefined, 'bb'), null);
});

T.section('应用和设置面板的打分 searchApps');

const APPS = [
  { path: '/Applications/哔哩哔哩.app', name: '哔哩哔哩', py: 'bilibili blbl' },
  { path: '/System/Applications/Calculator.app', name: 'Calculator 计算器', py: 'jisuanqi jsq' },
  { path: '/Applications/NeteaseMusic.app', name: '网易云音乐', py: 'wangyiyunyinyue wyyyy' },
  { path: '/Applications/Safari.app', name: 'Safari' },
  { path: '/System/Applications/Utilities/Terminal.app', name: 'Terminal 命令行', py: 'zhongduan zd' },
  { path: 'x-apple.systempreferences:com.apple.BluetoothSettings', name: '蓝牙', alias: 'Bluetooth', pane: true, py: 'lanya ly' },
  { path: 'x-apple.systempreferences:com.apple.Sound-Settings.extension', name: '声音', alias: 'Sound 音量 volume', pane: true, py: 'shengyin sy' },
  { path: 'x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension', name: '隐私与安全性', alias: 'Privacy Security 权限 permissions', pane: true, py: 'yinsiyuanquanxing ysyaqx' },
  { path: 'x-apple.systempreferences:com.apple.Users-Groups-Settings.extension', name: '用户与群组', alias: 'Users Groups', pane: true, py: 'yonghuyuqunzu yhyqz' },
];
it('网页启动器不再接收列表图标', () => {
  eq(L.window.launcher.setIcons, undefined);
});

L.window.launcher.setApps(APPS);
const first = (q) => { const h = L.searchApps(q); return h.length ? h[0].app.name : null; };

it('blbl、jsq、wyy 第一行是对应的应用', () => {
  eq(first('blbl'), '哔哩哔哩');
  eq(first('jsq'), 'Calculator 计算器');
  eq(first('wyy'), '网易云音乐');
});

it('蓝牙、ly、bluetooth 第一行是「蓝牙」设置面板', () => {
  eq(first('蓝牙'), '蓝牙');
  eq(first('ly'), '蓝牙');
  eq(first('bluetooth'), '蓝牙');
  eq(first('音量'), '声音');
});

it('英文名照旧靠名字本身排第一（拼音不挤）', () => {
  eq(first('safari'), 'Safari');
  eq(first('term'), 'Terminal 命令行');
  const names = (q) => L.searchApps(q).map((x) => x.app.name);
  ok(!names('term').includes('隐私与安全性'), 'term 不该散开对上 permissions');
  ok(!names('ps').includes('用户与群组'), 'ps 不该从 groups 中间对上');
  eq(names('perm')[0], '隐私与安全性', '别名词首对上照样算');
  const h = L.searchApps('saf');
  eq(h[0].m.tier, 4, 'Safari 开头对上');
});

T.section('打开次数变淡 useN（需求 05 第 14 条）');

it('半衰期 14 天，封顶 20，没有记录是 0', () => {
  const now = 1800000000;
  eq(L.useN({ n: 8, t: now }, now), 8);
  eq(L.useN({ n: 8, t: now - 14 * 86400 }, now), 4);
  eq(L.useN({ n: 8, t: now - 28 * 86400 }, now), 2);
  eq(L.useN({ n: 100, t: now }, now), 20);
  eq(L.useN(undefined, now), 0);
  eq(L.useN({ n: 5, t: now + 60 }, now), 5, '时钟往回拨不放大');
});

T.section('30 秒内再呼出留着上次的字 keepText（需求 05 第 13 条）');

it('30 秒内、普通呼出放回；超过 30 秒、带 query、插件指定了屏、上次是空的都不放', () => {
  const k = { q: 'saf', mode: null, t: 100000 };
  eq(L.keepText(k, {}, null, 110000), true);
  eq(L.keepText(k, {}, null, 130000), true, '正好 30 秒');
  eq(L.keepText(k, {}, null, 131000), false, '31 秒');
  eq(L.keepText(k, { query: '北京现在' }, null, 110000), false, '语音预填');
  eq(L.keepText(k, {}, { mode: 'color' }, 110000), false, '取色回来');
  eq(L.keepText(null, {}, null, 110000), false, '上次打开了东西（没留）');
  eq(L.keepText({ q: '', mode: null, t: 100000 }, {}, null, 110000), false);
  eq(L.keepText({ q: '', mode: 'clip', t: 100000 }, {}, null, 110000), true, '前缀那一屏也算');
});

T.section('粘贴网址直接打开（11-07 晚）');

it('框里空着、主搜索、粘进来的就是网址：直接打开（没写 https 的补上）', () => {
  eq(L.pastedURL('', 'https://github.com/anthropics', null), 'https://github.com/anthropics');
  eq(L.pastedURL('', 'docs.example.dev/x?y=1', null), 'https://docs.example.dev/x?y=1');
  eq(L.pastedURL('  ', 'localhost:8765', null), 'http://localhost:8765');
  eq(L.pastedURL('', '192.168.1.10:8080/a', null), 'http://192.168.1.10:8080/a');
  eq(L.pastedURL('', '  https://zh.wikipedia.org/wiki/夏目  ', null), 'https://zh.wikipedia.org/wiki/夏目', '前后空白、中文路径');
});

it('不是网址、框里已经有字、在别的屏里：照常粘', () => {
  eq(L.pastedURL('', 'v2.0', null), null, '版本号不算');
  eq(L.pastedURL('', '3.14', null), null);
  eq(L.pastedURL('', 'hello world.com', null), null, '带空格不算');
  eq(L.pastedURL('', '夏目', null), null);
  eq(L.pastedURL('搜索 ', 'github.com', null), null, '往搜索词后面粘');
  eq(L.pastedURL('', 'github.com', 'clip'), null, '剪贴板那屏');
});

T.done();
