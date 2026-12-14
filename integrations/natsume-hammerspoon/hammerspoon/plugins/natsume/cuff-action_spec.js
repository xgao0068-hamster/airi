'use strict';
const assert = require('node:assert/strict');
const source = require('./installed-pack.cjs').forAssetSpec();
const { engine, readPackage } = require(require('node:path').join(process.env.NATSUME_ASSETS_ROOT, '美术工作区/工具/引擎.cjs'));

const { pack, set } = readPackage(source);
if (process.env.NATSUME_PACK && !set.锚点.可见座面) { console.log('  跳过：指定了旧手形包'); return; }
assert(set.锚点.可见座面, '桌面动作包应标出可见的着力点');
const model = new engine.Model(pack);
const sides = ['右','左'];
const sample = (name,t) => model.sample(name,t);
const drawn = (name,t) => model.drawables(sample(name,t)).filter(d=>d.opacity>.001);
const lift = '姿势.被拎起.', sit = '姿势.坐窗口边沿.';
const layered = Boolean(pack.附件['正面.右袖后层.前袖']);
assert(pack.动画[lift+'进入'].事件.some(([,name])=>name==='收手'));
assert(pack.动画[sit+'进入'].事件.some(([,name])=>name==='扶稳'));

for (const [name,t,kind,expected] of [
  ['动作.叉腰',920,'轻弯',sides], ['动作.挥手',790,'轻弯',['左']],
  [lift+'停住',0,'轻弯',sides], [sit+'停住',0,'扶沿',sides],
]) {
  const items=drawn(name,t);
  for (const side of expected) {
    const hands=['常规三维.'+side+'手','袖口.'+side+'手'];
    const ordinary=layered && kind==='轻弯';
    const key=ordinary ? ({'动作.叉腰':'自然','动作.挥手':'张手',[lift+'停住']:'抓光标'})[name] : kind;
    const index=items.findIndex(d=>d.slot===hands[ordinary?0:1] && d.key===key && d.opacity===1);
    assert(index>=0, name+' 应显示所选手形');
    assert(items.filter(d=>hands.includes(d.slot)).length===1, name+' 不应叠出第二只手');
    if (layered) {
      const back=(name.startsWith('动作.')?'正面批量.':'互动批量.')+side+'下袖';
      assert(items.findIndex(d=>d.slot===back)>=0 && items.findIndex(d=>d.slot===back)<index,name+' 后袖应在手后');
      assert(items.findIndex(d=>d.slot===back+'.前袖')>index,name+' 前袖应盖在腕上');
    } else {
      assert(items.findIndex(d=>d.slot.includes(side+'袖口'))>index, name+' 袖口应盖在腕上');
    }
  }
}
for (const [name,t,key] of [['动作.碰光标左',650,'食指'],['动作.碰光标右',650,'食指'],['姿势.唇前静音.停住',0,'食指整手']]) {
  const items=drawn(name,t);
  assert(items.some(d=>d.key===key) && !items.some(d=>d.slot.startsWith('袖口.')),name);
}
const lookingUp=drawn('动作.抬头',980);
for (const side of sides) {
  assert(lookingUp.some(d=>d.slot==='正面.'+side+'鞋'), '升级素材后，抬头仍用贴地的候命鞋');
}

// 进入、循环和退出相接的瞬间，比较真正绘出的网格顶点，覆盖手、袖、袜与鞋。
for (const pose of [lift,sit]) {
  for (const [a,b] of [['进入','停住'],['停住','退出']]) {
    const tail=drawn(pose+a,pack.动画[pose+a].毫秒), head=drawn(pose+b,0);
    assert.deepEqual(tail.map(i=>i.slot),head.map(i=>i.slot));
    for(let i=0;i<tail.length;i++) {
      assert.equal(tail[i].positions.length,head[i].positions.length);
      assert(tail[i].positions.every((v,j)=>Math.abs(v-head[i].positions[j])<.02),pose+a+' 接到 '+b+' '+tail[i].slot);
    }
  }
}

// 按实际演出顺序数右脚明确高于左脚的区段。停住循环也一起采样。
let kicks=0, raised=false;
for (const phase of ['进入','停住','停住']) {
  const name=lift+phase;
  for(let t=0;t<pack.动画[name].毫秒;t+=40) {
    const f=sample(name,t);
    const sole=side=>f.world['互动批量.'+side+'固定脚鞋.纹理'][5];
    const up=sole('左')-sole('右')>2*pack.每点像素;
    if (up && !raised) kicks++;
    raised=up;
    if (phase==='停住') assert(!up,'拖住时不再蹬脚');
  }
}
assert.equal(kicks,1);
const held=sample(lift+'停住',0);
const right=held.world['常规三维.右腕'], left=held.world['常规三维.左腕'];
assert(right[4]<0 && left[4]>0 && right[5]<left[5]-pack.每点像素, '两手分别落在围裙两侧并略微错开');
for (const side of sides) {
  const elbow=held.world['互动批量.'+side+'肘球.纹理'], wrist=held.world['常规三维.'+side+'腕'];
  assert(Math.abs(wrist[4])<Math.abs(elbow[4]), '两只手应收在肘的内侧');
}
const waveX=t=>sample('动作.挥手',t).world['常规三维.左腕'][4];
for (const [out,back] of [[790,955],[1145,1320]]) {
  assert(waveX(out)-waveX(back)>2*pack.每点像素, '挥手两次都有可见的小幅往返');
}
console.log('  叉腰、挥手、拖起、扶沿手形和姿势接续通过，轻蹬一次，指尖专用动作通过');
