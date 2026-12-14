'use strict';
// 「连续呼出启动器，夏目一下子变小又恢复」复现 / 验收（--shell）：
// Node 照 natsume.lua 驱动渲染器——hookLauncher 的次序（launcher.show → react listen；launcher.hide → 0.3 秒后 react cancel，
// 中途又 show 就作废），show / hide 间隔随机 80–700 毫秒，连续 N 次；收到 bubble 回报照 natsume.lua 的 frame() 改窗口
// （人物框 118×141·k 贴右下不动，气泡开着时宽取 340、高加 泡距 + 气泡高，往左、往上长；收起时缩回）。
// 同时录屏（screencapture -v，屏幕变一次出一帧），逐帧量人物框下半截里她占多少像素：
// 窗口缩小那一帧要是还挂着上一张大画面（CAMetalLayer 按 Resize 压进小窗口），她会窄到约 35%、矮到约 65%。
// 遮挡=1：呼出时再开一块不透明的面板整个盖住她（启动器正好盖在她上面时，她的窗口被完全挡住、渲染器不画），收起时关掉。
// 遮挡=3：每次收起前先 hide（藏起来），在藏着的时候 cancel、窗口缩小，0.4 秒后再 show——露出来那一刻看是不是挂着旧的大画面。
// 遮挡=2：盖到 cancel 以后再多 0.4 秒才关——窗口在被盖住、画不了的时候缩小，露出来那一刻看是不是挂着旧的大画面。
// 路径=bow（默认）：11-12 起启动器呼出走正式提裙礼（natsume.lua launcherBow）——呼出：4 秒内没行过礼就先 react cancel 回候命，
//   say「……嗯，你说。」（留 2.5 秒），再 gesture 示意（R08 提裙屈膝礼）（speed 1.5、prepSpeed 3）；4 秒内行过礼的只出这句。
//   收起：等 max(0.3 秒, 礼做完 + 0.5 秒) 再 react cancel，中途又呼出就作废。路径=listen：旧的 react listen / cancel。
// 用法：node collapse-bridge.cjs <动作包> <垫板程序> <输出目录> [次数=12] [k=1] [遮挡=0] [路径=bow]
const fs = require('fs'), path = require('path'), net = require('net'), { spawn, execFileSync } = require('child_process');
const [包, 垫板, 出, 次数参 = '12', k参 = '1', 遮挡参 = '0', 路径 = 'bow'] = process.argv.slice(2);
const 藏 = 遮挡参 === '3', 遮挡 = 遮挡参 === '1' || 遮挡参 === '2', 盖久 = 遮挡参 === '2';
if (!包 || !垫板 || !出) { console.error('用法：node collapse-bridge.cjs <动作包> <垫板程序> <输出目录> [次数] [k]'); process.exit(2) }
const N = +次数参, k = +k参;
fs.mkdirSync(出, { recursive: true });
const 核心 = path.resolve(__dirname, '../../core'), 插件 = path.resolve(__dirname, '../../../hammerspoon/plugins/natsume');
const 渲染器 = path.resolve(__dirname, '../target/release/natsume-render');
const 启用原 = JSON.parse(fs.readFileSync(path.join(插件, 'enabled.json'), 'utf8'));
const 名单 = { actions: 启用原.actions || [], poses: 启用原.poses || [], interactions: 启用原.interactions || [] };
const 反馈表 = JSON.stringify(JSON.parse(fs.readFileSync(path.join(插件, 'feedback-table.json'), 'utf8')));
const 等 = ms => new Promise(r => setTimeout(r, ms));
const 随机 = (a, b) => a + Math.random() * (b - a);

// 屏幕上的摆法（Hammerspoon 坐标）：人物框右下角钉在 (R, B)
const R = 560, B = 520, 框 = { w: 118 * k, h: 141 * k }, 泡距 = 8;
const 区 = { x: R - 380, y: B - 280, w: 400, h: 300 };      // 截图 / 录屏范围（含气泡开着时的整窗）

(async () => {
  const 停 = path.join(出, '停'); try { fs.unlinkSync(停) } catch (_) {}
  const pad = spawn(垫板, [区.x, 区.y, 区.w, 区.h, 1000, 300, 停].map(String), { stdio: 'ignore' });
  await 等(800);
  execFileSync('screencapture', ['-x', '-R', `${区.x},${区.y},${区.w},${区.h}`, path.join(出, '背景.png')]);
  const SOCK = '/tmp/natsume-render-收起桥-' + process.pid + '.sock';
  const env = { ...process.env };
  const child = spawn(渲染器, ['--socket', SOCK, '--shell'], { stdio: ['ignore', 'ignore', 'pipe'], env });   // NATSUME_NO_SHRINKFIX=1 跑修前
  const 日志 = []; child.stderr.on('data', d => 日志.push(String(d)));
  for (let i = 0; i < 100 && !fs.existsSync(SOCK); i++) await 等(100);
  const sock = net.createConnection(SOCK);
  await new Promise(r => sock.once('connect', r));
  const 写 = o => sock.write((typeof o === 'string' ? o : JSON.stringify(o)) + '\n');
  let 泡 = { w: 0, h: 0 };
  const 窗 = () => { const on = 泡.h > 0, w = Math.max(框.w, on ? 泡.w : 0), h = 框.h + (on ? 泡距 + 泡.h : 0); 写({ type: 'window', x: R - w, y: B - h, w, h, level: 1001 }) };
  const 收 = []; let buf = '';
  sock.on('data', d => { buf += d; let i; while ((i = buf.indexOf('\n')) >= 0) { const m = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1); 收.push(m); if (m.type === 'bubble') { 泡 = { w: m.w, h: m.h }; 窗() } } });
  写({ type: 'load', pack: path.resolve(包), shell: path.join(核心, 'shell.json') });
  写('{"type":"install","enabled":' + JSON.stringify(名单) + ',"feedbackTable":' + 反馈表 + '}');
  for (const [fn, arg] of [['setScale', { k }], ['setDouble', { ms: 400 }], ['world', { w: 1500, x: 600 }], ['side', { left: false }]]) 写({ type: 'natsume', fn, arg });
  窗();
  for (let i = 0; i < 200 && !收.some(m => m.type === 'engine'); i++) await 等(50);
  await 等(1500);
  // 录屏
  const 秒 = Math.ceil(N * 1.2 + 3);
  const 录 = path.join(出, '录屏.mov'); try { fs.unlinkSync(录) } catch (_) {}
  const cap = spawn('screencapture', ['-x', '-v', '-V', String(秒), '-R', `${区.x},${区.y},${区.w},${区.h}`, 录], { stdio: 'ignore' });
  await 等(800);
  let cancel = null, 礼时 = -1e9;
  // launcher.show / launcher.hide 照 natsume.lua（见文件头「路径」）
  const 呼出 = () => {
    if (路径 === 'listen') return 写({ type: 'natsume', fn: 'react', arg: { kind: 'listen' } });
    const again = Date.now() - 礼时 < 4000;
    if (!again) 写({ type: 'natsume', fn: 'react', arg: { kind: 'cancel' } });
    写({ type: 'natsume', fn: 'say', arg: { text: '……嗯，你说。', hold: 2500 } });
    if (!again) { 礼时 = Date.now(); 写({ type: 'natsume', fn: 'gesture', arg: { kind: '示意', speed: 1.5, prepSpeed: 3 } }) }
  };
  const 收起等 = () => 路径 === 'listen' ? 300 : Math.max(300, 礼时 + 2550 / 1.5 + 500 - Date.now());
  for (let i = 0; i < N; i++) {
    if (藏) {
      呼出();
      await 等(随机(300, 700));
      写({ type: 'hide' });
      await 等(50);
      写({ type: 'natsume', fn: 'react', arg: { kind: 'cancel' } });
      await 等(400);
      写({ type: 'show' });
      await 等(随机(300, 700));
      continue;
    }
    if (cancel) { clearTimeout(cancel); cancel = null }                         // launcher.show
    const 盖 = 遮挡 ? spawn(垫板, [区.x - 10, 区.y - 10, 区.w + 20, 区.h + 20, 1002, 30, 停 + '盖'].map(String), { stdio: 'ignore' }) : null;
    呼出();
    await 等(随机(80, 700));
    if (盖 && !盖久) 盖.kill();
    cancel = setTimeout(() => { cancel = null; 写({ type: 'natsume', fn: 'react', arg: { kind: 'cancel' } }) }, 收起等());   // launcher.hide
    if (盖 && 盖久) setTimeout(() => 盖.kill(), 700);
    await 等(随机(80, 700));
  }
  await new Promise(r => cap.once('exit', r));
  写({ type: 'quit' }); await 等(300); sock.destroy();
  fs.writeFileSync(停, '');
  pad.kill();
  // 逐帧
  const 帧 = path.join(出, '帧'); fs.rmSync(帧, { recursive: true, force: true }); fs.mkdirSync(帧);
  execFileSync('ffmpeg', ['-loglevel', 'error', '-i', 录, '-fps_mode', 'passthrough', path.join(帧, '%04d.png')]);
  const py = `
import os, sys, json
from PIL import Image, ImageChops
d, bgp, k = sys.argv[1], sys.argv[2], float(sys.argv[3])
bg = Image.open(bgp).convert('RGB')
fs = sorted(f for f in os.listdir(d) if f.endswith('.png'))
s = Image.open(os.path.join(d, fs[0])).size[0] / ${区.w}
# 人物框（点）：右下角在截图里的 (380, 280)
cx0, cy0 = (380 - 118 * k), (280 - 141 * k)
box = (int(cx0 * s), int((cy0 + 141 * k * 0.45) * s), int(380 * s), int(280 * s))   # 人物框下半截（避开气泡）
bgc = bg.resize(Image.open(os.path.join(d, fs[0])).size).crop(box)
out = []
for f in fs:
    im = Image.open(os.path.join(d, f)).convert('RGB').crop(box)
    df = ImageChops.difference(im, bgc).convert('L')
    m = [v for v in df.get_flattened_data() if v > 40]
    out.append((f, len(m), sum(m) / len(m) if m else 0))
# 变小的帧：她是实的（和背景差的平均亮度 > 110；藏起来时的淡出残影只有 50–80），但人物框下半截里她占的像素不到平常的 6 成
# （上一张大画面被压进小窗口：她窄到约 35%、矮到约 65%，像素约剩 4 成）
ns = sorted(n for _, n, b in out if b > 110)
med = ns[len(ns) // 2] if ns else 0
bad = [(f, n, round(b)) for f, n, b in out if b > 110 and n < med * 0.6]
print(json.dumps({'帧': len(out), '她下半截像素中位': med, '变小的帧': bad}, ensure_ascii=False))
`;
  const r = execFileSync('python3', ['-I', '-c', py, 帧, path.join(出, '背景.png'), String(k)]).toString().trim();
  const 统计 = JSON.parse(r);
  console.log(`连续呼出 ${N} 次（${路径}${process.env.NATSUME_NO_SHRINKFIX ? '，修前' : ''}，k=${k}${藏 ? '，藏着的时候收起' : 遮挡 ? (盖久 ? '，盖住到收起之后' : '，呼出时整个盖住') : ''}）：录到 ${统计.帧} 帧，她下半截像素中位 ${统计.她下半截像素中位}，变小的帧 ${统计.变小的帧.length} 帧 ${统计.变小的帧.length ? '✗ ' + JSON.stringify(统计.变小的帧.slice(0, 6)) : '✓'}`);
  console.log(`  回报：bubble ${收.filter(m => m.type === 'bubble').length} 条；帧在 ${帧}`);
  process.exit(0);
})().catch(e => { console.error(e); process.exit(1) });
