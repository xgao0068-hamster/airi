'use strict';
// 扶边坐验收（--shell）：Node 照 natsume.lua 的扶边坐做法驱动渲染器——
//   setInteraction 扶边坐 → sit {on:true} → 收到 sit ready {reachDown} 就把窗口往下伸 ⌈下伸·k⌉ 再 sitGo → 坐 2.5 秒 →
//   sit {on:false} → 收到 sit out 就缩回窗口再 sitDone。
// 渲染器开 NATSUME_LOG_LAYOUT，每次摆窗打印「屏幕上人物框顶」；整个过程里它应该一直不变（她不跳）。
// 跑三遍：Lua 立刻回 window（正常）、晚 120 毫秒回、晚 400 毫秒回、晚 1.5 秒回（超过渲染器等的 1 秒，看兜底：会跳一下，之后对上）。窗口在屏幕外。
// 用法：node sit-edge-bridge.cjs <动作包（单入口）> [--flush]
// --flush 在主屏顶部模拟窗下座板，检查被系统挪过的原生面板仍把指尖画在座板上沿。
const fs = require('fs'), path = require('path'), net = require('net'), { spawn } = require('child_process');
const assert = require('node:assert/strict');
const os = require('node:os');
const { execFileSync } = require('node:child_process');
const readSitReady = require('./sit-ready.cjs');
const 包 = process.argv[2];
if (!包) { console.error('用法：node sit-edge-bridge.cjs <动作包> [--flush]'); process.exit(2) }
const 核心 = path.resolve(__dirname, '../../core'), 插件 = path.resolve(__dirname, '../../../hammerspoon/plugins/natsume');
const 渲染器 = path.resolve(__dirname, '../target/release/natsume-render');
const 启用原 = JSON.parse(fs.readFileSync(path.join(插件, 'enabled.json'), 'utf8'));
const 名单 = { actions: 启用原.actions || [], poses: 启用原.poses || [], interactions: 启用原.interactions || [] };
const 反馈表 = JSON.stringify(JSON.parse(fs.readFileSync(path.join(插件, 'feedback-table.json'), 'utf8')));
const 等 = ms => new Promise(r => setTimeout(r, ms));

// 同一帧画两遍，只在第二遍收掉掌形。两幅最终合成图的差包含真实衣袖、裙摆和头发的遮挡。
function 查掌缘(人物框顶, 板上沿, k) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-palm-'));
  try {
    const { layout } = JSON.parse(fs.readFileSync(path.join(核心, 'shell.json'), 'utf8'));
    const { engine, readPackage } = require('../../core/wasm/art-test-engine.cjs');
    const { pack, set } = readPackage(包);
    const density = pack.每点像素;
    const pose = new engine.Model(pack).sample('姿势.坐窗口边沿.停住', 0);
    const knee = side => pose.world[set.锚点[side+'膝'].骨].slice(4);
    const dpr = 2;
    const view = { width: layout.frameWidth*k, height: (layout.frameHeight+54)*k, dpr, zoom:k, density,
      rootX: layout.frameWidth*k/2, rootY: (layout.frameHeight-layout.bottomSafeMargin)*k };
    const cases = [['进入', 540], ['进入', 680], ['进入', 740], ['进入', 850], ['停住', 0], ['停住', 0, .48], ['停住', 640]];
    const frames = [];
    for (const [phase,t,sway] of cases) {
      const name = '姿势.坐窗口边沿.'+phase;
      for (const hidden of [false,true]) {
        const face = {expression:'normal', blink:'open', visible:true};
        if (hidden) face.slotOverrides = {'袖口.右手':{opacity:0}, '袖口.左手':{opacity:0}};
        const motion = sway ? {seatToeSway:{progress:sway,left:knee('左'),right:knee('右')}} : {};
        frames.push({name:name, view, bin:'empty.bin', items:[], description:{name,t,face,view:motion}});
      }
    }
    const keys = ['copied', 'pasted', 'saved'];
    const anchor = pose.world[set.锚点['窗口座面'].骨].slice(4);
    for (const kind of keys) {
      const slot = '系统批量.道具.'+(kind==='saved'?'纸张':'卡片');
      const name = '姿势.坐窗口边沿.停住';
      const face = {expression:'normal',blink:'open',visible:true,slotOverrides:{[slot]:{attachment:'默认',opacity:1}}};
      frames.push({name:kind,view,bin:'empty.bin',items:[],description:{name,t:0,face,view:{seatFeedback:{kind,slot,anchor,density,progress:.58}}}});
    }
    fs.writeFileSync(path.join(dir,'empty.bin'),'');
    fs.writeFileSync(path.join(dir,'帧.json'),JSON.stringify({image:{},frame:frames}));
    execFileSync(渲染器,['核心对照',dir,path.resolve(包),dir],{stdio:'pipe'});
    const w = Math.round(view.width*dpr);
    const pixels = i => fs.readFileSync(path.join(dir,String(i).padStart(3,'0')+'.rgba'));
    function changed(a,b,p) {
      for (let c=0;c<4;c++) if (Math.abs(a[p+c]-b[p+c])>=8) return true;
      return false;
    }
    for (const [i,[phase,t,sway]] of cases.entries()) {
      const painted=pixels(2*i), hidden=pixels(2*i+1);
      const bottom=[-1,-1];
      const still=sway && pixels(2*(i-1));
      let moved=0;
      for (let p=0; p<painted.length; p+=4) {
        const index=p/4, side=index%w < w/2 ? 0 : 1;
        const row=Math.floor(index/w);
        if (changed(painted,hidden,p)) bottom[side]=row;
        if (still && changed(painted,still,p)) {
          assert(人物框顶+(row+1)/dpr>板上沿,'晃脚时上身和掌缘须留在原位');
          moved++;
        }
      }
      if (still) assert(moved>40,'脚尖要有实际画出来的位移');
      for (const row of bottom) {
        assert(row>=0, phase+' '+t+' 毫秒须看见两侧的掌缘');
        const y=人物框顶+(row+1)/dpr;
        if (i===0) assert(y<板上沿-2, '伸手途中手掌应在板上方');
        else assert(Math.abs(y-板上沿)<=.5+.001, phase+' '+t+' 毫秒，渲染掌缘 '+y+'，座板 '+板上沿);
      }
    }
    const plain = pixels(2*cases.findIndex(c=>c[0]==='停住'));
    const props = keys.map((_,i)=>pixels(2*cases.length+i));
    for (const [i,painted] of props.entries()) {
      let changedPixels=0, distinct=0;
      for (let p=0; p<painted.length; p+=4) {
        if (changed(painted,props[(i+1)%props.length],p)) distinct++;
        if (!changed(painted,plain,p)) continue;
        const x=(p/4%w+.5)/dpr, y=人物框顶+(Math.floor(p/4/w)+.5)/dpr;
        assert(Math.abs(x-view.width/2)<24*k && y<板上沿 && y>板上沿-30*k, keys[i]+' 道具应出现在两手之间的围裙前');
        changedPixels++;
      }
      assert(changedPixels>40 && distinct>30, keys[i]+' 要有可见且不同的道具反馈');
    }
    console.log('逐像素核对通过：两只手先碰到板沿，身体下沉到坐稳期间掌缘都留在同一高度');
  } finally { fs.rmSync(dir,{recursive:true,force:true}); }
}

async function 一遍(延迟, 贴顶 = false) {
  const SOCK = '/tmp/natsume-render-坐边桥-' + process.pid + '-' + 延迟 + '.sock';
  const child = spawn(渲染器, ['--socket', SOCK, '--shell'], { stdio: ['ignore', 'ignore', 'pipe'], env: { ...process.env, NATSUME_LOG_LAYOUT: '1' } });
  const 日志 = []; let errbuf = '';
  child.stderr.on('data', d => { errbuf += d; let i; while ((i = errbuf.indexOf('\n')) >= 0) { 日志.push({ t: Date.now(), l: errbuf.slice(0, i) }); errbuf = errbuf.slice(i + 1) } });
  for (let i = 0; i < 100 && !fs.existsSync(SOCK); i++) await 等(100);
  const sock = net.createConnection(SOCK);
  await new Promise(r => sock.once('connect', r));
  const 写 = o => sock.write((typeof o === 'string' ? o : JSON.stringify(o)) + '\n');
  const k = 贴顶 ? 1.5 : 2;
  const W = { x: 贴顶 ? 24 : -4000, y: 300, w: Math.ceil(118 * k), h: Math.ceil(141 * k), level: 3 };
  const 窗 = () => 写({ type: 'window', ...W });
  function 摆位记录(y, start = 0) {
    return 日志.slice(start).map(x => x.l.match(/^摆窗：窗口 \[([^\]]+)\] 实际左上 \[([^\]]+)\] 人物框 \[[^\]]+\] → 屏幕上人物框顶 (-?[\d.]+)/))
      .filter(Boolean).findLast(x => Math.abs(Number(x[1].split(',')[1]) - y) < .01);
  }
  const 收 = [];
  async function 取状态() {
    const start = 收.length;
    写({type:'status'});
    for (let i=0; i<100; i++) {
      await 等(15);
      const status=收.slice(start).find(m=>m.type==='status');
      if (status) return status;
    }
    throw new Error('原生窗口没有回报当前画面');
  }
  const h0 = W.h;
  let buf = '', 座面高度, 预期窗顶, 有掌缘, 下伸 = 0;
  const 板上沿 = 30 + 113 * k;
  sock.on('data', d => {
    buf += d; let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const m = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1); 收.push(m);
      if (m.type === 'sit' && m.state === 'ready') {
        const { extension, seat: surface } = readSitReady(m, k, 贴顶);
        有掌缘 = surface?.visible;
        if (surface) 座面高度 = surface.bottom - (surface.visible ? 0 : 8);
        setTimeout(() => {
          下伸 = extension;
          W.h = h0 + 下伸;
          窗();
          写({ type: 'natsume', fn: 'sitGo', arg: {} });
        }, 延迟);
      }
      if (贴顶 && m.type === 'sit' && m.state === 'lower') {
        预期窗顶 = 板上沿 + 座面高度 * k - h0;
        W.y = 预期窗顶;
        窗();
      }
      if (贴顶 && m.type === 'bubble' && 预期窗顶 !== undefined) {
        W.bubbleBelow = m.h > 0 ? m.h + 8 : 0;
        W.h = h0 + 下伸 + W.bubbleBelow;
        W.w = Math.max(Math.ceil(118 * k), m.w);
        窗();
      }
      if (m.type === 'sit' && (m.state === 'out' || m.state === 'no')) setTimeout(() => { W.h = h0; 窗(); 写({ type: 'natsume', fn: 'sitDone', arg: {} }) }, 延迟);
    }
  });
  写({ type: 'load', pack: path.resolve(包), shell: path.join(核心, 'shell.json') });
  写('{"type":"install","enabled":' + JSON.stringify(名单) + ',"feedbackTable":' + 反馈表 + '}');
  for (const [fn, arg] of [['setScale', { k }], ['setDouble', { ms: 400 }], ['world', { w: 700, x: 300 }], ['side', { left: false }]]) 写({ type: 'natsume', fn, arg });
  窗();
  for (let i = 0; i < 200 && !收.some(m => m.type === 'engine'); i++) await 等(50);
  if (贴顶) {
    写({ type: 'natsume', fn: 'fade', arg: { to: 0, ms: 1 } });
    写({ type: 'show' });
  }
  await 等(800);
  if (贴顶) {
    const 原位 = 摆位记录(W.y);
    assert(原位, '需有首次摆窗记录');
    const 画布偏移 = Number(原位[3]) - W.y;
    for (const y of [100, -38]) {
      const start = 日志.length;
      写({ type:'window', ...W, y, followPointer:true });
      for (let i=0; i<100 && !摆位记录(y, start); i++) await 等(10);
      const row = 摆位记录(y, start);
      assert(row, '需记录拖动中的面板');
      if (y < 0) assert(Number(row[2].split(',')[1]) > y+5, '需覆盖系统下推了面板的位置');
      assert(Math.abs(Number(row[3])-y-画布偏移) <= .5, '靠近屏幕顶部时画面须跟随原抓点');
    }
    窗();
  }
  const t0 = Date.now();
  写({ type: 'natsume', fn: 'setInteraction', arg: { name: '扶边坐', on: true } });
  写({ type: 'natsume', fn: 'sit', arg: { on: true, fromDrag: 贴顶 } });
  await 等(3000);
  if (贴顶) {
    写({type:'natsume', fn:'say', arg:{text:'坐稳了。', hold:900}});
    for (let i=0; i<100 && !W.bubbleBelow; i++) await 等(15);
    assert(W.bubbleBelow > 0, '贴顶气泡须回报面板需要的空间');
    const 状态 = await 取状态();
    assert.deepEqual(状态.panel, [W.w, W.h], '原生面板须使用探针请求的尺寸');
    assert(状态.bubble, '贴顶气泡须交给原生窗口绘制');
    const [bx,by,bw,bh] = 状态.bubble, [pw,ph] = 状态.panel;
    assert(bw>0 && bh>0 && bx>=-.5 && by>=0 && bx+bw<=pw+.5 && by+bh<=ph+.5, `整句气泡应位于原生面板的可绘范围内。气泡 ${状态.bubble}，面板 ${状态.panel}`);
    写({type:'natsume',fn:'clearBubble',arg:{}});
    for (const key of ['copied','pasted','saved']) {
      写({type:'natsume',fn:'feedback',arg:{name:key}});
      await 等(300);
      const drawing=await 取状态();
      assert.equal(drawing.frame?.name,'姿势.坐窗口边沿.停住');
      assert.equal(drawing.frame?.seatFeedback,key);
      assert.equal(drawing.bubble,null);
    }
    写({ type: 'quit' });
    await 等(300);
    sock.destroy();
    assert(Number.isFinite(预期窗顶), '原生引擎应进入坐姿并回报座面高度');
    const 摆位 = 摆位记录(预期窗顶);
    assert(摆位, '应记录贴顶的原生面板与画布坐标');
    const 实际窗顶 = Number(摆位[2].split(',')[1]);
    const 人物框顶 = Number(摆位[3]);
    assert(实际窗顶+by>=板上沿 && 实际窗顶+by+bh>板上沿, '气泡应在窗下坐席的下侧');
    const 指尖 = 人物框顶 + (141 - 座面高度) * k;
    assert(实际窗顶 - 预期窗顶 > 5, '贴顶案例需要经过原生面板的窗口位置约束');
    assert(Math.abs(指尖 - 板上沿) <= 0.5, `指尖 ${指尖} 应对齐座板 ${板上沿}`);
    if (有掌缘) 查掌缘(人物框顶, 板上沿, k);
    console.log(`贴顶坐席通过，系统将窗口从 ${预期窗顶} 挪到 ${实际窗顶} 点，指尖与座板高度均为 ${板上沿} 点`);
    return;
  }
  写({ type: 'natsume', fn: 'sit', arg: { on: false } });
  await 等(3500);
  写({ type: 'quit' }); await 等(300); sock.destroy();
  const 顶 = 日志.filter(x => x.t >= t0 && x.l.startsWith('摆窗')).map(x => +x.l.match(/人物框顶 (-?[\d.]+)/)[1]);
  const sit = 收.filter(m => m.type === 'sit').map(m => m.state + (m['下伸'] !== undefined ? `(下伸 ${m['下伸']})` : '')).join(' → ');
  const 跳 = 顶.length ? Math.max(...顶) - Math.min(...顶) : NaN;
  console.log(`Lua 晚 ${延迟} 毫秒回 window：sit ${sit}；摆窗 ${顶.length} 次，屏幕上人物框顶 ${[...new Set(顶)].join(' / ')}；跳动 ${跳.toFixed(1)} 点 ${跳 < 0.5 ? '✓' : 延迟 > 1000 ? '（超过 1 秒的兜底：预期跳一下，等窗口到了再对上）' : '✗'}`);
}

(async () => {
  if (process.argv[3] === '--flush') await 一遍(0, true);
  else for (const d of [0, 120, 400, 1500]) await 一遍(d);
  process.exit(0);
})().catch(e => { console.error(e); process.exit(1) });
