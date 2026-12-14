// 启动器日常命令里的时区换算（plugins/launcher-daily/part.js 的 clockOf、cityOf、tzOf）。
// node 跑；run.sh 设 TZ=Asia/Shanghai，本地当北京。R4 写在 test/launcher_js_spec.js，R5 跟着时区搬到这里。
'use strict';
const T = require('../../test/framework.js');
const { it, eq, same, has, ok } = T;
const L = T.load('plugins/launcher-daily/part.js', ['clockOf', 'cityOf', 'tzOf', 'LOCAL_ZONE'], ['plugins/launcher/launcher.js']);

T.section('几点 clockOf');

it('24 小时制、am/pm、中文的上午下午、几点半、几点几分', () => {
  same(L.clockOf('15:00'), { h: 15, mi: 0 });
  same(L.clockOf('9：30'), { h: 9, mi: 30 }, '全角冒号');
  same(L.clockOf('3pm'), { h: 15, mi: 0 });
  same(L.clockOf('3:30pm'), { h: 15, mi: 30 });
  same(L.clockOf('下午3点'), { h: 15, mi: 0 });
  same(L.clockOf('晚上8点'), { h: 20, mi: 0 });
  same(L.clockOf('3点半'), { h: 3, mi: 30 });
  same(L.clockOf('15点30分'), { h: 15, mi: 30 });
});

it('12 点：12am 是 0 点、12pm 是中午、中午 1 点是 13 点', () => {
  same(L.clockOf('12am'), { h: 0, mi: 0 });
  same(L.clockOf('12pm'), { h: 12, mi: 0 });
  same(L.clockOf('凌晨12点'), { h: 0, mi: 0 });
  same(L.clockOf('中午12点'), { h: 12, mi: 0 });
  same(L.clockOf('中午1点'), { h: 13, mi: 0 });
});

it('光一个数字、超出范围、写法冲突的不算', () => {
  for (const s of ['3', '25:00', '13pm', '9:61', '3:30 15分', 'abc']) eq(L.clockOf(s), null, JSON.stringify(s));
});

T.section('城市 cityOf');

it('中文名、英文名、拼音、简称都认；不分大小写、不管空格', () => {
  same(L.cityOf('东京'), { name: '东京', zone: 'Asia/Tokyo' });
  same(L.cityOf('Tokyo'), { name: '东京', zone: 'Asia/Tokyo' });
  same(L.cityOf('dongjing'), { name: '东京', zone: 'Asia/Tokyo' });
  same(L.cityOf('New York'), { name: '纽约', zone: 'America/New_York' });
  same(L.cityOf('NY'), { name: '纽约', zone: 'America/New_York' });
  same(L.cityOf('美西'), { name: '洛杉矶', zone: 'America/Los_Angeles' });
});

it('不认识的、空的返回 null', () => {
  eq(L.cityOf('火星'), null);
  eq(L.cityOf(''), null);
  eq(L.cityOf('tok'), null, '前缀不算');
});

T.section('时区 tzOf（本地是北京）');

it('测试环境的本地时区是上海（run.sh 设的）', () => {
  eq(L.LOCAL_ZONE, 'Asia/Shanghai');
});

it('「东京时间」「东京现在」：排最上面一行，那边现在几点、比这里快 1 小时', () => {
  for (const s of ['东京时间', '东京现在', '东京现在几点', 'tokyo time', 'Tokyo now']) {
    const r = L.tzOf(s);
    ok(r, s + ' 该有结果');
    eq(r.top, true, s);
    eq(r.rows.length, 1, s);
    ok(/^东京 \d\d:\d\d · 周./.test(r.rows[0].html), s + '：' + r.rows[0].html);
    has(r.rows[0].sub, '北京现在 ');
    has(r.rows[0].sub, '东京比这里快 1 小时');
  }
});

it('慢几小时的写「慢」；同一个时区写「和这里一样」', () => {
  has(L.tzOf('迪拜时间').rows[0].sub, '迪拜比这里慢 4 小时');
  has(L.tzOf('上海时间').rows[0].sub, '和这里一样');
});

it('只打城市名：中文或 4 个字母以上才出，排在应用后面', () => {
  eq(L.tzOf('东京').top, false);
  eq(L.tzOf('tokyo').top, false);
  eq(L.tzOf('ny'), null, '两个字母太容易撞上应用名');
  eq(L.tzOf('hk'), null);
});

it('「东京 3pm」：第一行换成这里（14:00），第二行这里的 3pm 换成东京（16:00）', () => {
  const r = L.tzOf('东京 3pm');
  eq(r.top, true);
  eq(r.rows.length, 2);
  eq(r.rows[0].value, '14:00'); has(r.rows[0].html, '= 14:00 北京'); eq(r.rows[0].sub, '东京 15:00 换成这里');
  eq(r.rows[1].value, '16:00'); has(r.rows[1].html, '= 16:00 东京'); eq(r.rows[1].sub, '北京 15:00 换成东京');
});

it('钟点在前、城市在后也行；中文钟点', () => {
  eq(L.tzOf('下午3点东京').rows[0].value, '14:00');
  eq(L.tzOf('3:30pm tokyo').rows[0].value, '14:30');
});

it('跨天：伦敦凌晨 1 点是北京当天 8 或 9 点（看夏令时），反过来北京 1 点是伦敦前一天傍晚', () => {
  const r = L.tzOf('伦敦 1am');
  ok(['08:00', '09:00'].includes(r.rows[0].value), r.rows[0].value);
  ok(['17:00', '18:00'].includes(r.rows[1].value), r.rows[1].value);
});

it('同一个时区只列一行（北京 3pm 不用换）', () => {
  const r = L.tzOf('上海 3pm');
  eq(r.rows.length, 1);
  eq(r.rows[0].value, '15:00');
});

it('不是时区的返回 null：普通词、太长、光一个钟点', () => {
  for (const s of ['', 'safari', '3pm', '东京东京东京东京东京东京东京东京东京东京东京东京东京', '火星 3pm']) {
    eq(L.tzOf(s), null, JSON.stringify(s));
  }
});

T.done();
