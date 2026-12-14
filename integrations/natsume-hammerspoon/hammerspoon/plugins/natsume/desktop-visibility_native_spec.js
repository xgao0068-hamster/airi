// 11-22 桌面待机裁切（#143）。用真实坏帧校准像素断言，再检查 WindowServer 合成后的独立夏目窗口，
// 同时核对渲染器回报的图层几何：图层 frame 恒为整窗，倍率、drawable 出自同一次取样；改尺寸前贴人物那一角，
// 已上屏纹理的倍率和图层倍率一致时才贴角（错位时贴角会把 2× 画面按 1× 摊开）。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const readline = require('node:readline');
const {isDeepStrictEqual} = require('node:util');
const {execFileSync, spawn, spawnSync} = require('node:child_process');
const {setTimeout: wait} = require('node:timers/promises');

// 原截图是 24 位 BGR，系统将透明 PNG 转为 32 位 BGRA。按人物框比例采样，兼容不同屏幕倍率。
function silhouette(file) {
  const bitmap = fs.readFileSync(file);
  assert.equal(bitmap.toString('ascii', 0, 2), 'BM');
  const start = bitmap.readUInt32LE(10), width = bitmap.readInt32LE(18), height = bitmap.readInt32LE(22);
  const channels = bitmap.readUInt16LE(28) / 8;
  assert.ok(channels === 3 || channels === 4);
  const stride = Math.ceil(width * channels / 4) * 4;
  assert.ok(width > 0 && height !== 0 && bitmap.length >= start + stride * Math.abs(height));
  assert.ok(Math.abs(width / Math.abs(height) - 148 / 177) < .015, '窗口必须是待机人物框');

  const shoes = Array(148).fill(0);
  let top = 0, right = 0, headband = 0, foreground = 0;
  for (let y = 0; y < 177; y++) {
    const row = Math.floor((y + .5) * Math.abs(height) / 177);
    const offset = start + (height < 0 ? row : height - row - 1) * stride;
    for (let x = 0; x < 148; x++) {
      const p = offset + Math.floor((x + .5) * width / 148) * channels;
      if (channels === 4 && bitmap[p + 3] < 128) continue;
      const b = bitmap[p], g = bitmap[p + 1], r = bitmap[p + 2];
      if (Math.max(r, g, b) <= 45) continue;
      foreground++;
      if (y === 0) top++;
      if (x === 147) right++;
      if (y >= 5 && y < 30 && x >= 44 && x <= 104 && Math.min(r, g, b) > 165) headband++;
      if (y >= 163 && y < 174) shoes[x]++;
    }
  }
  // 鞋底在底部留下两段连续的像素。排除桌面星点和仅有一列的抗锯齿边缘。
  const centers = [];
  let first = 0;
  for (let x = 0; x <= shoes.length; x++) {
    if (x < shoes.length && shoes[x] >= 3) continue;
    if (x - first >= 3) centers.push((first + x - 1) / 2);
    first = x + 1;
  }
  const failures = [];
  if (top > 3) failures.push('头顶被切');
  if (right > 3) failures.push('右侧被切');
  if (headband < 80) failures.push('头饰缺失');
  if (centers.length !== 2 || centers[0] < 45 || centers[0] >= 74 || centers[1] <= 74 || centers[1] > 103)
    failures.push('双鞋缺失或偏离中央');
  return {failures, top, right, headband, centers, foreground};
}

async function native(hs, binary, pack) {
  const lua = code => execFileSync(hs, ['-c', code], {encoding:'utf8', timeout:6000}).trim();
  const screen = JSON.parse(lua('return hs.json.encode(hs.screen.mainScreen():frame().table)'));
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-desktop-'));
  let passed = false;
  const child = spawn(binary, ['--shell'], {stdio:['pipe','pipe','inherit']});
  const closed = new Promise(resolve => child.once('close', resolve));
  const lines = readline.createInterface({input:child.stdout});
  const messages = [];
  lines.on('line', line => messages.push(JSON.parse(line)));
  const send = obj => child.stdin.write(JSON.stringify(obj) + '\n');
  const command = (fn, arg) => send({type:'natsume', fn, arg});
  const frame = (k, extra = 0) => {
    const w = Math.ceil(118 * k) + extra, h = Math.ceil(141 * k) + (extra ? 70 : 0);
    send({type:'window', w, h, x:screen.x + 30, y:screen.y + screen.h - h - 8, level:3});
    return [w, h];
  };
  async function receive(matches, start = 0) {
    for (let i = 0; i < 120; i++) {
      const error = messages.find(m => m.type === 'error');
      if (error) throw Error(error.why);
      const found = messages.slice(start).find(matches);
      if (found) return found;
      assert.equal(child.exitCode, null, '渲染器提前退出');
      await wait(50);
    }
    throw Error('等待原生渲染器超时');
  }
  async function status() {
    const index = messages.length;
    send({type:'status'});
    return receive(m => m.type === 'status', index);
  }
  const corner = left => left ? 'bottomLeft' : 'bottomRight';
  // 新纹理上屏后：图层铺满窗口，contentsScale、drawable、已上屏纹理和窗口倍率一致；给了 left 时核对贴角方向
  function assertSettled(backing, [w, h], label, left) {
    const k = backing.backingScale;
    assert.ok(k > 0, label);
    assert.deepEqual(backing.window, [w, h], label + ' 窗口');
    assert.deepEqual(backing.configured, {points:[w, h], scale:k}, label + ' surface 配置');
    assert.equal(backing.contentsScale, k, label + ' 图层倍率');
    assert.deepEqual(backing.drawable, [Math.round(w * k), Math.round(h * k)], label + ' drawable');
    assert.deepEqual(backing.shown, [w, h], label + ' 已上屏纹理');
    assert.equal(backing.shownScale, k, label + ' 已上屏纹理倍率');
    assert.deepEqual(backing.layer, [0, 0, w, h], label + ' 图层 frame');
    if (left !== undefined) assert.equal(backing.gravity, corner(left), label + ' gravity');
  }
  // 直接向 WindowServer 取子进程可见窗口的实际尺寸（给了 png 时同一次顺带截图，画面和尺寸出自同一时刻）
  function windowBounds(png) {
    const capture = png ? `local im = hs.window.snapshotForID(w.kCGWindowNumber, true)
        assert(im and im:saveToFile(${JSON.stringify(png)}), "测试窗口截图失败")` : '';
    return JSON.parse(lua(`for _, w in ipairs(hs.window.list()) do
      if w.kCGWindowOwnerPID == ${child.pid} then
        ${capture}
        return hs.json.encode({w.kCGWindowBounds.Width, w.kCGWindowBounds.Height})
      end
    end; return "null"`));
  }
  // 超时时的现场：渲染器自己的几何、这个进程在 WindowServer 里的全部窗口（含没上屏的）、最后一条 presentation
  async function dumpScene(label, elapsed, size, expected) {
    let backing, panel, windows;
    try { const s = await status(); backing = s.backing; panel = s.panel; } catch (e) { backing = '取不到：' + e.message; }
    try {
      windows = lua(`local out = {}
        for _, w in ipairs(hs.window.list(true)) do
          if w.kCGWindowOwnerPID == ${child.pid} then
            out[#out + 1] = {number = w.kCGWindowNumber, layer = w.kCGWindowLayer, onscreen = w.kCGWindowIsOnscreen,
              bounds = {w.kCGWindowBounds.X, w.kCGWindowBounds.Y, w.kCGWindowBounds.Width, w.kCGWindowBounds.Height}}
          end
        end; return hs.json.encode(out)`);
    } catch (e) { windows = '取不到：' + e.message; }
    const presentation = messages.filter(m => m.type === 'presentation').at(-1);
    console.error(`  [#278 现场] ${label}：等了 ${elapsed} ms，WindowServer 尺寸 ${JSON.stringify(size)}，预期 ${JSON.stringify(expected)}`);
    console.error('    渲染器 panel ' + JSON.stringify(panel) + ' backing ' + JSON.stringify(backing));
    console.error('    本进程全部窗口 ' + windows);
    console.error('    最后一条 presentation ' + JSON.stringify(presentation));
  }
  // #278：原来 status 回来后固定等 200 ms 只取一次。全套连跑时偶发取到上一个尺寸（靠右藏着收起再露出来：
  // 渲染器自己的窗口已是 148×177，WindowServer 还报展开时的 308×247），单独复跑又过。
  // 现在只对「WindowServer 尺寸」轮询到预期或 SETTLE_MS 超时；超过原来 200 ms 才跟上的打一行耗时，超时打现场。
  // 画面像素（silhouette）不重试：画出来的残缺轮廓照旧当场判定，那是 #143 的防线。
  // 不用另外复位状态：每次运行起一个新的渲染器进程、用完 quit；Hammerspoon 这边只读（hs.screen / hs.window.list / 截图）。
  const SETTLE_MS = 5000;
  async function panelSize(expected, label, png) {
    await status();
    const start = Date.now();
    let size, tries = 0;
    for (;;) {
      // 第一次照旧等 200 ms（当前事务上屏），之后每 100 ms 再取
      await wait(tries++ ? 100 : 200);
      size = windowBounds(png);
      if (isDeepStrictEqual(size, expected) || Date.now() - start >= SETTLE_MS) break;
    }
    const elapsed = Date.now() - start;
    if (!isDeepStrictEqual(size, expected)) await dumpScene(label, elapsed, size, expected);
    else if (tries > 1) console.log(`  [#278 耗时] ${label}：WindowServer 尺寸 ${elapsed} ms 才跟上（取了 ${tries} 次）`);
    assert.deepEqual(size, expected, label);
  }
  // 渲染器回报的几何（新纹理上屏、图层倍率）同样轮询到 assertSettled 通过或超时；超时抛最后一次的断言
  async function settled(expected, label, left) {
    const start = Date.now();
    for (let tries = 0; ; tries++) {
      try {
        assertSettled((await status()).backing, expected, label, left);
        if (tries) console.log(`  [#278 耗时] ${label}：渲染器几何 ${Date.now() - start} ms 才对上（取了 ${tries + 1} 次）`);
        return;
      } catch (e) {
        if (!(e instanceof assert.AssertionError) || Date.now() - start >= SETTLE_MS) {
          console.error(`  [#278 现场] ${label}：渲染器几何等了 ${Date.now() - start} ms 仍不对`);
          throw e;
        }
      }
      await wait(100);
    }
  }
  async function snapshot(label, k, waitForFirstFrame = false, left) {
    const png = path.join(dir, 'window.png');
    const output = path.join(dir, 'window.bmp');
    const deadline = Date.now() + (waitForFirstFrame ? 5000 : 0);
    let result;
    do {
      await panelSize([Math.ceil(118 * k), Math.ceil(141 * k)], label, png);
      execFileSync('/usr/bin/sips', ['-s', 'format', 'bmp', png, '--out', output], {stdio:'pipe'});
      result = silhouette(output);
      // 引擎就绪后，首张纹理可能还未上屏。只在初次全透明时等，任何已画出的残缺轮廓立即判定。
    } while (result.foreground === 0 && Date.now() < deadline);
    assert.deepEqual(result.failures, [], label + ' ' + JSON.stringify(result));
    await settled([Math.ceil(118 * k), Math.ceil(141 * k)], label, left);
  }
  async function expandBubble(left) {
    const open = messages.length;
    command('side', {left});
    command('say', {text:'……嗯，你说。', hold:10000});
    const expanded = frame(1.25, 160);
    await receive(m => m.type === 'bubble' && m.w > 0 && m.h > 0, open);
    await panelSize(expanded, '气泡展开后的原生窗口尺寸');
    await settled(expanded, '气泡展开', left);
    return expanded;
  }
  try {
    const engine = path.resolve(__dirname, '../../../engine');
    send({type:'load', pack, shell:path.join(engine, 'core/shell.json')});
    const json = name => JSON.parse(fs.readFileSync(path.join(__dirname, name), 'utf8'));
    send({type:'install', enabled:json('enabled.json'), feedbackTable:json('feedback-table.json')});
    command('setScale', {k:1.75});
    command('world', {w:screen.w / 1.75, x:100});
    frame(1.75);
    send({type:'show'});
    await receive(m => m.type === 'engine' && m.state === 'ready');
    await snapshot('初次显示 1.75 倍', 1.75, true);
    command('setScale', {k:1.25});
    frame(1.25);
    await snapshot('缩至截图中的 1.25 倍', 1.25);
    for (const left of [false, true]) {
      await expandBubble(left);
      command('clearBubble', {});
      frame(1.25);
      await snapshot((left ? '靠左' : '靠右') + '收起气泡后的完整人物', 1.25, false, left);
    }
    // 藏着的时候收起气泡（新纹理画不出来），露出来那一刻：旧纹理按原尺寸贴人物那一角，不缩放
    // 藏着时渲染器的 drawable() 为假，摆窗后的当场重画不会 present，图层上仍是展开时的纹理
    for (const left of [false, true]) {
      const [ew, eh] = await expandBubble(left);
      send({type:'hide'});
      command('clearBubble', {});
      const [w, h] = frame(1.25);
      const held = (await status()).backing;
      const label = (left ? '靠左' : '靠右') + '藏着收起';
      assert.deepEqual(held.window, [w, h], label + ' 窗口已缩小');
      assert.deepEqual(held.shown, [ew, eh], label + ' 仍显示展开时的纹理');
      assert.equal(held.shownScale, held.contentsScale, label + ' 旧纹理倍率与图层一致');
      assert.deepEqual(held.layer, [0, 0, w, h], label + ' 图层 frame 跟窗口');
      assert.equal(held.gravity, corner(left), label + ' 旧纹理贴人物底角');
      send({type:'show'});
      await snapshot(label + '再露出来', 1.25, false, left);
    }
    passed = true;
  } finally {
    child.stdin.end('{"type":"quit"}\n');
    const stop = setTimeout(() => child.kill(), 2000);
    await closed;
    clearTimeout(stop);
    if (passed) fs.rmSync(dir, {recursive:true, force:true});
    else console.error('  失败现场保存在 ' + dir);
  }
}

async function run() {
  // 用户原始屏幕截图中的窗口矩形 (86,44)–(382,398)，保留全部 296×354 像素。
  const bad = silhouette(path.join(__dirname, 'fixtures/desktop-idle-cropped.bmp'));
  assert.deepEqual(bad.failures, ['头顶被切', '右侧被切', '头饰缺失', '双鞋缺失或偏离中央']);
  // 正例是修复后同一台 Mac 的桌面夏目窗口，按 148×177 点采样，透明区合成在黑底上。
  const good = silhouette(path.join(__dirname, 'fixtures/desktop-idle-full.bmp'));
  assert.deepEqual(good.failures, [], JSON.stringify(good));
  console.log('  原始坏帧触发四项裁切断言，修复后的实机参考帧全部通过');
  // 白盒模式（.github/ci/白盒.sh，PRO-446）：执行器是日用的 Mac，下面会调它的 Hammerspoon、起渲染器，一律不进
  if (process.env.ZHIMO_WHITEBOX) {
    console.log('  跳过实机：白盒模式');
    process.exit(77);
  }
  if (process.platform !== 'darwin' ||
      spawnSync('/bin/launchctl', ['print', 'gui/' + process.getuid()], {stdio:'ignore'}).status !== 0) {
    console.log('  跳过实机截图：需要 macOS 图形会话');
    return;
  }
  const binary = path.resolve(__dirname, '../../../engine/renderer/target/release/natsume-render');
  if (!fs.existsSync(binary)) {
    console.log('  跳过实机截图：需要已构建的原生渲染器');
    return;
  }
  const pack = require('./installed-pack.cjs')();
  const hs = ['hs', '/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs'].find(file =>
    file.includes('/') ? fs.existsSync(file) : spawnSync('which', [file], {stdio:'ignore'}).status === 0);
  assert.ok(hs, '实机截图需要 Hammerspoon 的 hs 命令行工具');
  await native(hs, binary, pack);
  console.log('  实机通过：待机、缩放、左右两侧收起气泡、藏着收起再露出，图层几何与倍率一致');
}
run().catch(error => { console.error(error); process.exitCode = 1; });
