/* 纯数学：网页应用与 Node 共用，不访问宿主页。 */
(function (root) {
  'use strict';
  const E = root.NatsumeMotion = root.NatsumeMotion || {};
  const identity = () => [1, 0, 0, 1, 0, 0];
  const mul = (a, b) => [a[0]*b[0]+a[2]*b[1], a[1]*b[0]+a[3]*b[1], a[0]*b[2]+a[2]*b[3], a[1]*b[2]+a[3]*b[3], a[0]*b[4]+a[2]*b[5]+a[4], a[1]*b[4]+a[3]*b[5]+a[5]];
  const point = (m, x, y) => [m[0]*x+m[2]*y+m[4], m[1]*x+m[3]*y+m[5]];
  const det = m => m[0]*m[3]-m[1]*m[2];
  function inverse(m) {
    const d = det(m);
    if (!Number.isFinite(d) || Math.abs(d)<1e-12) throw Error('绑定矩阵不可逆');
    return [m[3]/d,-m[1]/d,-m[2]/d,m[0]/d,(m[2]*m[5]-m[3]*m[4])/d,(m[1]*m[4]-m[0]*m[5])/d];
  }
  function matrix(x=0,y=0,angle=0,scale=[1,1]) {
    const r=angle*Math.PI/180,c=Math.cos(r),s=Math.sin(r);
    return [c*scale[0],s*scale[0],-s*scale[1],c*scale[1],x,y];
  }
  function bezier(x,c) {
    if(x<=0)return 0;if(x>=1)return 1;
    const cubic=(u,a,b)=>3*(1-u)**2*u*a+3*(1-u)*u*u*b+u*u*u;
    let lo=0,hi=1;
    for(let i=0;i<36;i++){const u=(lo+hi)/2;if(cubic(u,c[0],c[2])<x)lo=u;else hi=u}
    return cubic((lo+hi)/2,c[1],c[3]);
  }
  function evaluate(keys,t,setup,dimensions=1,discrete=false) {
    if(!keys?.length||t<keys[0][0])return setup;
    let lo=0,hi=keys.length;
    while(lo<hi){const m=(lo+hi)>>>1;if(keys[m][0]<=t)lo=m+1;else hi=m}
    const a=keys[lo-1],b=keys[lo];
    if(discrete)return a[1];
    if(!b)return dimensions===1?a[1]:a.slice(1,dimensions+1);
    const curve=a[dimensions+1]??'线性';
    let u=(t-a[0])/(b[0]-a[0]);u=curve==='阶跃'?0:Array.isArray(curve)?bezier(u,curve):u;
    // 控制11-11性能优化：一维、二维直接算（同式），不每次建临时数组
    if(dimensions===1)return a[1]+(b[1]-a[1])*u;
    if(dimensions===2)return [a[1]+(b[1]-a[1])*u,a[2]+(b[2]-a[2])*u];
    return Array.from({length:dimensions},(_,i)=>a[i+1]+(b[i+1]-a[i+1])*u);
  }
  function topology(bones) {
    const byName=new Map(),order=[],active=new Set(),done=new Set();
    for(const b of bones){if(byName.has(b.名))throw Error('骨骼重名：'+b.名);byName.set(b.名,b)}
    function visit(name){if(done.has(name))return;if(active.has(name))throw Error('骨父链成环：'+name);const b=byName.get(name);if(!b)throw Error('缺少父骨：'+name);active.add(name);if(b.父!=null)visit(b.父);active.delete(name);done.add(name);order.push(name)}
    for(const n of byName.keys())visit(n);
    return {byName,order};
  }
  E.math={identity,mul,point,det,inverse,matrix,evaluate,topology};
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
