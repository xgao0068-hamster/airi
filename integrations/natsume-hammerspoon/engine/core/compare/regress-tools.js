// 标准结果回归的小工具（compare/regress.sh 调）：压缩 / 解压（brotli，Node 自带，三台 Mac 都不用另装）、算资源指纹、读写 description.json。
// 不碰 JS 参考引擎：JS 退役以后照样能用。
//   node regress-tools.js pack <源> <目标.br>        brotli 最高档
//   node regress-tools.js unpack <源.br> <目标>
//   node regress-tools.js unpack-contract <源.br> <目标>  回归脚本、日志的接口 1 字段对齐到接口 2
//   node regress-tools.js sha <文件>                 打印 sha256
//   node regress-tools.js get <description.json> <键>       打印一个值（字符串原样，别的 JSON）
//   node regress-tools.js meta <description.json> 键=值 …    合并写入（值能按 JSON 解析就按 JSON）
'use strict';
const fs = require('fs'), zlib = require('zlib'), crypto = require('crypto');
// 标准结果仍是录制时的字节。仅在读取和比较时翻译协议字段，保留日志值、数值、动作名与错误文字。
const statuses = { 活动: 'activity', 动作: 'actions', 姿势: 'poses', 播放中: 'playing', 末因: 'lastReason', 覆盖: 'override' };
const snapshots = {
  状态: 'state', 目标: 'target', 阶段: 'stage', 段: 'segment', 当前姿势: 'currentPose', 帧: 'frame', 朝向: 'facing',
  镜像: 'mirrored', 承重脚: 'supportFoot', 接地世界: 'groundWorld', 根x: 'rootX', 锚点x: 'anchorX', 步相: 'stepPhase',
  会话轮次: 'sessionTurn', 动作代号: 'actionEpoch', 路径: 'route', 提示: 'note', 时间: 'time', 最近记录: 'history',
  表情: 'expression', 表情覆盖: 'expressionOverride', 眼相: 'eye', 口型: 'mouth', 静: 'still',
};
const pages = {
  气泡: 'bubble', 句: 'sentence', 覆盖: 'override', 静: 'still', 位: 'bit', 已稳: 'settled', 双击间隔: 'doubleClickMs',
  等双击: 'waitingDoubleClick', 滚积: 'wheelAccum', 角标: 'badge', 悬停: 'hover', 下雨: 'rain', 左边: 'leftSide',
  舞台: 'stage', 淡: 'fade', 淡时: 'fadeTime',
};
const enabled = { 动作: 'actions', 姿势: 'poses', 交互: 'interactions' };
const commands = { 试动作: 'tryAction', 试姿势: 'tryPose', 段表: 'segmentTable', 试段: 'trySegment', 停段: 'stopSegment' };
const messageFields = {
  engine: { 接口: 'interface', 能力: 'capabilities' }, edge: { 线距: 'lineGap' },
  gesture: { 下伸: 'reachDown' }, sit: { 下伸: 'reachDown', 过渡: 'transition', 座面: 'seat', 接触毫秒: 'contactMs' },
  lead: { 根: 'root', 牵: 'pull', 按下点: 'pressPoint' },
  state: { 状态: 'state', 目标: 'target', 阶段: 'stage', 会话轮次: 'sessionTurn', 气泡: 'bubble', 减弱动态: 'reduceMotion' },
};

function keys(obj, names) {
  return Object.fromEntries(Object.entries(obj).map(([key, value]) => [Object.hasOwn(names, key) ? names[key] : key, value]));
}

function snapshot(obj) {
  const out = keys(obj, snapshots);
  if (Array.isArray(out.history)) out.history = out.history.map(row => keys(row, { 时间: 'time', 事件: 'events', 说明: 'description' }));
  return out;
}

function contractV2(data) {
  for (const op of data.ops || []) {
    if (op.snap) op.snap = snapshot(op.snap);
    if (Object.hasOwn(commands, op.cmd)) op.cmd = commands[op.cmd];
    if (op.arg && typeof op.arg === 'object') {
      if (op.cmd === 'setEnabled') op.arg = keys(op.arg, enabled);
      if (op.cmd === 'air') op.arg = keys(op.arg, { 直接: 'direct' });
    }
  }
  if (!data.log) return data;
  data.log = data.log.map(row => {
    if (row.kind === 'cmd' && Object.hasOwn(commands, row.cmd)) row.cmd = commands[row.cmd];
    if (row.kind === 'cmd' && row.cmd === 'snapshot' && row.ret) row.ret = snapshot(row.ret);
    if (row.kind === 'snap' && row.s) row.s = snapshot(row.s);
    if (row.kind === 'page') row.p = keys(row.p, pages);
    if (row.kind === 'state') return row.st ? { ...row, st: keys(row.st, statuses) } : keys(row, statuses);
    if (row.kind === 'msg' && Object.hasOwn(messageFields, row.msg.type)) {
      row.msg = keys(row.msg, messageFields[row.msg.type]);
      if (row.msg.type === 'engine' && row.msg.interface === 1) {
        row.msg.interface = 2;
        const caps = keys(row.msg.capabilities, { ...enabled, 走: 'walk' });
        caps.walk = caps.walk.map(direction => ({ 左: 'left', 右: 'right' })[direction] || direction);
        row.msg.capabilities = caps;
      }
    }
    return row;
  });
  return data;
}

const [cmd, ...a] = process.argv.slice(2);
if (cmd === 'pack') {
  const b = fs.readFileSync(a[0]);
  fs.writeFileSync(a[1], zlib.brotliCompressSync(b, {params: {
    [zlib.constants.BROTLI_PARAM_QUALITY]: 11, [zlib.constants.BROTLI_PARAM_LGWIN]: 24, [zlib.constants.BROTLI_PARAM_SIZE_HINT]: b.length}}));
} else if (cmd === 'unpack') {
  fs.writeFileSync(a[1], zlib.brotliDecompressSync(fs.readFileSync(a[0])));
} else if (cmd === 'unpack-contract') {
  const data = JSON.parse(zlib.brotliDecompressSync(fs.readFileSync(a[0])));
  fs.writeFileSync(a[1], JSON.stringify(contractV2(data)));
} else if (cmd === 'sha') {
  const h = crypto.createHash('sha256'), fd = fs.openSync(a[0], 'r'), buf = Buffer.alloc(1 << 22);
  let n;
  while ((n = fs.readSync(fd, buf, 0, buf.length, null)) > 0) h.update(buf.subarray(0, n));
  console.log(h.digest('hex'));
} else if (cmd === 'get') {
  const v = JSON.parse(fs.readFileSync(a[0], 'utf8'))[a[1]];
  console.log(v === undefined ? '' : typeof v === 'string' ? v : JSON.stringify(v));
} else if (cmd === 'meta') {
  const [file, ...kv] = a;
  const m = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : {};
  for (const x of kv) {
    const i = x.indexOf('='), k = x.slice(0, i), v = x.slice(i + 1);
    try { m[k] = JSON.parse(v); } catch { m[k] = v; }
  }
  fs.writeFileSync(file, JSON.stringify(m, null, 2) + '\n');
} else {
  console.error('用法见文件头'); process.exit(2);
}
