// 在同一台原生绘制器上分别画后袖、手、前袖和三者的合成，再检查实际交叠的像素。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawnSync } = require('node:child_process');
const binary = path.resolve(__dirname, '../../../engine/renderer/target/release/natsume-render');
if (process.env.ZHIMO_WHITEBOX) {   // 白盒模式（.github/ci/白盒.sh，PRO-446）：不起原生渲染器
  console.log('  跳过实机：白盒模式');
  process.exit(77);
}
const packFile = require('./installed-pack.cjs')();
if (!packFile || process.platform !== 'darwin' || !fs.existsSync(binary) ||
    spawnSync('/bin/launchctl', ['print', 'gui/'+process.getuid()], {stdio:'ignore'}).status !== 0) {
  console.log('  跳过：手袖像素验收需要动作包和可运行的 macOS 原生绘制器');
  return;
}

const { readPackage, engine } = require(require('node:path').join(process.env.NATSUME_ASSETS_ROOT, '美术工作区/工具/引擎.cjs'));
const { pack } = readPackage(packFile);
const model = new engine.Model(pack);
const slots = new Map(pack.插槽.map(s => [s.名, s]));
const examples = [
  ['姿势.候命.停住', 0, '左右', '正面', '常规三维'],
  ['动作.挥手', 870, '左', '正面批量', '常规三维'],
  ['动作.叉腰', 640, '右', '正面批量', '常规三维'],
  ['姿势.被拎起.进入', 690, '左右', '互动批量', '常规三维'],
  ['姿势.坐窗口边沿.进入', 775, '左右', '互动批量', '袖口'],
];
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-cuff-'));
try {
  const frames = [], labels = [];
  for (const [name, t, sides, family, handFamily] of examples) {
    const pose = model.sample(name,t);
    for (const side of sides) {
      const back = family+'.'+side+(family === '正面' ? '袖后层' : '下袖');
      const hand = handFamily+'.'+side+'手', front = back+'.前袖';
      const [a,b,,,x,y] = pose.world[slots.get(hand).骨];
      // 直接取当前手腕的世界坐标，左右手及挥手时倒过来的袖口都在同一取景范围内。
      const px = 2.4;
      const view = {width:280,height:240,dpr:1,density:pack.每点像素,zoom:px*pack.每点像素,
        rootX:140-px*(x+15*a),rootY:120-px*(y+15*b)};
      for (const keep of [[back], [hand], [front], [back,hand,front]]) {
        const slotOverrides = Object.fromEntries([...slots.keys()].filter(s => !keep.includes(s)).map(s => [s, {opacity:0}]));
        const face = {expression:'normal',blink:'open',visible:true,slotOverrides};
        frames.push({name:name,view,bin:'empty.bin',items:[],description:{name,t,face,view:{}}});
      }
      labels.push(name+' '+side+'手');
    }
  }
  fs.writeFileSync(path.join(dir,'empty.bin'),'');
  fs.writeFileSync(path.join(dir,'帧.json'),JSON.stringify({image:{},frame:frames}));
  execFileSync(binary,['核心对照',dir,path.resolve(packFile),dir],{stdio:'pipe'});
  const pixels = i => fs.readFileSync(path.join(dir,String(i).padStart(3,'0')+'.rgba'));
  const differs = (a,b,i,tolerance) => [0,1,2].some(k => Math.abs(a[i+k]-b[i+k])>tolerance);
  for (const [j,label] of labels.entries()) {
    const [back,hand,front,full] = [0,1,2,3].map(k => pixels(4*j+k));
    let atBack = 0, atFront = 0, misses = 0;
    for (let i=0;i<full.length;i+=4) {
      if (hand[i+3]<254) continue;
      if (front[i+3]>=254 && differs(front,hand,i,14)) {
        atFront++;
        if (full[i+3]<253 || differs(full,front,i,4)) misses++;
      } else if (back[i+3]>=254 && front[i+3]<=1 && differs(back,hand,i,14)) {
        atBack++;
        if (full[i+3]<253 || differs(full,hand,i,4)) misses++;
      }
    }
    assert(atBack>32 && atFront>32, label+' 应同时看见手盖住内衬、前袖盖住腕根：'+atBack+' / '+atFront);
    assert.equal(misses,0,label+' 交叠处画反了');
  }
  console.log('  候命、挥手、叉腰、拖起和扶沿的 '+labels.length+' 个腕部特写通过逐像素遮挡验收');
} finally {
  fs.rmSync(dir,{recursive:true,force:true});
}
