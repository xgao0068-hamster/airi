/* /1.4：真实三维局部关节 → 四元数插值/FK/LBS → 同模型XY正交投影。 */
(function(root){
'use strict';
const E=root.NatsumeMotion=root.NatsumeMotion||{},finite=Number.isFinite;
const record=v=>v!==null&&typeof v==='object'&&!Array.isArray(v),vec=(v,n)=>Array.isArray(v)&&v.length===n&&v.every(finite);
const I=()=>[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1];
const mul=(a,b)=>Array.from({length:16},(_,i)=>{const r=i%4,c=i>>2;let s=0;for(let k=0;k<4;k++)s+=a[k*4+r]*b[c*4+k];return s});
const point=(m,v)=>[0,1,2].map(r=>m[r]*v[0]+m[4+r]*v[1]+m[8+r]*v[2]+m[12+r]);
function quatSlerp(a,b,t){let dot=a.reduce((s,x,i)=>s+x*b[i],0),to=b;if(dot<0){dot=-dot;to=b.map(x=>-x)}dot=Math.min(1,Math.max(-1,dot));let out;if(dot>.9995)out=a.map((x,i)=>x+(to[i]-x)*t);else{const theta=Math.acos(dot),sin=Math.sin(theta),u=Math.sin((1-t)*theta)/sin,v=Math.sin(t*theta)/sin;out=a.map((x,i)=>x*u+to[i]*v)}const length=Math.hypot(...out);return out.map(x=>x/length)}
function matrix(t,q){const[x,y,z,w]=q;return[1-2*(y*y+z*z),2*(x*y+z*w),2*(x*z-y*w),0,2*(x*y-z*w),1-2*(x*x+z*z),2*(y*z+x*w),0,2*(x*z+y*w),2*(y*z-x*w),1-2*(x*x+y*y),0,...t,1]}
function inverse(m){const a=m[0],b=m[4],c=m[8],d=m[1],e=m[5],f=m[9],g=m[2],h=m[6],i=m[10],det=a*(e*i-f*h)-b*(d*i-f*g)+c*(d*h-e*g);if(Math.abs(det)<1e-15)throw Error('三维矩阵不可逆');const out=[(e*i-f*h)/det,(f*g-d*i)/det,(d*h-e*g)/det,0,(c*h-b*i)/det,(a*i-c*g)/det,(b*g-a*h)/det,0,(b*f-c*e)/det,(c*d-a*f)/det,(a*e-b*d)/det,0,0,0,0,1],t=point(out,m.slice(12,15));out[12]=-t[0];out[13]=-t[1];out[14]=-t[2];return out}
const quaternion=q=>vec(q,4)&&Math.abs(Math.hypot(...q)-1)<=1e-6,affine=m=>vec(m,16)&&Math.abs(m[3])+Math.abs(m[7])+Math.abs(m[11])+Math.abs(m[15]-1)<1e-8;
function topology(joints){const map=new Map(joints.map(j=>[j.名,j])),order=[],active=new Set(),done=new Set();function visit(name){if(done.has(name))return;if(active.has(name))throw Error('三维关节父链成环');const j=map.get(name);if(!j)throw Error('三维父关节不存在');active.add(name);if(j.父!=null)visit(j.父);active.delete(name);done.add(name);order.push(name)}for(const j of joints)visit(j.名);return{map,order}}
function globals(order,map,pose={}){const out=Object.create(null);for(const n of order){const j=map.get(n),p=pose[n]||{},m=matrix(p.移??j.移,p.转??j.转);out[n]=j.父==null?m:mul(out[j.父],m)}return out}
function projection(a){const p=a.投影||{},X=p.X||[1,0,0],Y=p.Y||[0,1,0],Z=p.深度||[0,0,1];return{origin:p.原点||[0,0],X,Y,Z,basis:[X[0],Y[0],Z[0],0,X[1],Y[1],Z[1],0,X[2],Y[2],Z[2],0,0,0,0,1]}}
const dot=(a,b)=>a.reduce((s,x,i)=>s+x*b[i],0);
// LBS位置的线性部分也用于法线；逆转置保留非均匀缩放、剪切和镜像。
function normalAt(m,n){const inv=inverse(m),out=[0,1,2].map(r=>inv[r*4]*n[0]+inv[r*4+1]*n[1]+inv[r*4+2]*n[2]),length=Math.hypot(...out);if(!finite(length)||length<1e-15)throw Error('投影着色法线退化');return out.map(x=>x/length)}
function area3(a,b,c){const u=b.map((x,i)=>x-a[i]),v=c.map((x,i)=>x-a[i]);return Math.hypot(u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0])}
function extent2(v){const lo=[Infinity,Infinity,Infinity],hi=[-Infinity,-Infinity,-Infinity];for(const p of v)for(let k=0;k<3;k++){lo[k]=Math.min(lo[k],p[k]);hi[k]=Math.max(hi[k],p[k])}return hi.reduce((s,x,i)=>s+(x-lo[i])**2,0)}
function validate(a,path,check,boneNames,safeImage){
const fields=['类型','图','背图','顶点','UV','背UV','三角','绘制三角','面材质','蒙皮','逆绑定','关节','姿态','投影','外部骨','法线','着色','裁面'];for(const k of Object.keys(a))check(fields.includes(k),path+'.'+k,'未知投影蒙皮字段');
if(a.裁面!==undefined&&check(Array.isArray(a.裁面)&&a.裁面.length>=1&&a.裁面.length<=8,path+'.裁面','需要1–8个随骨半平面'))for(let i=0;i<a.裁面.length;i++){
 const p=a.裁面[i],q=path+'.裁面['+i+']';if(!check(record(p),q,'裁面必须是对象'))continue;
 check(boneNames.has(p.骨),q+'.骨','裁面所属骨不存在');check(vec(p.法线,2)&&Math.hypot(...p.法线)>1e-9,q+'.法线','需要非零有限二维法线');check(finite(p.偏移),q+'.偏移','偏移必须是有限数值');for(const k of Object.keys(p))check(['骨','法线','偏移'].includes(k),q+'.'+k,'未知裁面字段');
}
if(a.背图!==undefined)check(safeImage(a.背图),path+'.背图','背图须为包内安全PNG路径');
const vertices=check(Array.isArray(a.顶点)&&a.顶点.length>=3&&a.顶点.length<=65535&&a.顶点.every(v=>vec(v,3)),path+'.顶点','需要3–65535个有限三维顶点'),n=vertices?a.顶点.length:0;
if(a.法线!==undefined)check(vertices&&Array.isArray(a.法线)&&a.法线.length===n&&a.法线.every(v=>vec(v,3)&&Math.abs(Math.hypot(...v)-1)<=1e-6),path+'.法线','法线必须与顶点等长且为单位三维向量');
if(a.着色!==undefined){const s=a.着色;if(check(record(s),path+'.着色','着色必须是对象')){for(const k of Object.keys(s))check(['环境','漫反射','光向'].includes(k),path+'.着色.'+k,'未知着色字段');for(const k of ['环境','漫反射'])check(finite(s[k])&&s[k]>=0&&s[k]<=1,path+'.着色.'+k,'强度必须在0–1内');check(vec(s.光向,3)&&Math.abs(Math.hypot(...s.光向)-1)<=1e-6,path+'.着色.光向','光向必须是指向光源的单位三维向量');}check(a.法线!==undefined,path+'.法线','投影着色必须提供显式法线');}
check(vertices&&Array.isArray(a.UV)&&a.UV.length===n&&a.UV.every(v=>vec(v,2)&&v.every(x=>x>=0&&x<=1)),path+'.UV','UV必须与三维顶点等长且在0–1内');
if(a.背UV!==undefined)check(vertices&&Array.isArray(a.背UV)&&a.背UV.length===n&&a.背UV.every(v=>vec(v,2)&&v.every(x=>x>=0&&x<=1)),path+'.背UV','背UV必须等长且在0–1内');
const triangles=check(vertices&&Array.isArray(a.三角)&&a.三角.length>0&&a.三角.length<=65535&&a.三角.length%3===0&&a.三角.every(i=>Number.isInteger(i)&&i>=0&&i<n),path+'.三角','三维三角索引无效');
if(a.绘制三角!==undefined)check(triangles&&Array.isArray(a.绘制三角)&&a.绘制三角.length>0&&new Set(a.绘制三角).size===a.绘制三角.length&&a.绘制三角.every(i=>Number.isInteger(i)&&i>=0&&i<a.三角.length/3),path+'.绘制三角','绘制三角需为非空、无重复的完整网格面编号；保留完整网格作自遮挡');
if(a.面材质!==undefined)check(triangles&&Array.isArray(a.面材质)&&a.面材质.length===a.三角.length/3&&a.面材质.every(x=>x===0||(x===1&&a.背图!==undefined)),path+'.面材质','每三角需要0或有背图的1；材质固定在物理表面');
const joints=Array.isArray(a.关节)?a.关节:[],names=new Set(),valid=[];check(joints.length>0&&joints.length<=256,path+'.关节','需要1–256个真实三维关节');
for(let k=0;k<joints.length;k++){const j=joints[k],p=path+'.关节['+k+']';if(!check(record(j),p,'关节必须是对象'))continue;let ok=check(typeof j.名==='string'&&j.名.length>0&&!names.has(j.名),p+'.名','关节名须非空且唯一');names.add(j.名);ok=check(j.父==null||(typeof j.父==='string'&&j.父.length>0),p+'.父','父必须是关节名或null')&&ok;ok=check(vec(j.移,3)&&quaternion(j.转),p,'局部移需三维有限值，转需归一化xyzw四元数')&&ok;for(const key of Object.keys(j))check(['名','父','移','转'].includes(key),p+'.'+key,'未知关节字段');if(ok)valid.push(j)}
check(joints.filter(j=>record(j)&&j.父==null).length===1,path+'.关节','三维关节必须只有一个根');let topo=null,bindWorld=null;
if(valid.length===joints.length)try{topo=topology(joints);bindWorld=globals(topo.order,topo.map)}catch(e){check(false,path+'.关节',e.message)}
const bind=record(a.逆绑定)?a.逆绑定:{};check(record(a.逆绑定)&&Object.keys(bind).length===names.size,path+'.逆绑定','每个三维关节需要一个16元列主序逆绑定矩阵');
for(const[name,m]of Object.entries(bind)){const good=check(names.has(name)&&affine(m),path+'.逆绑定.'+name,'关节不存在或不是16元仿射矩阵');if(good)try{inverse(m);if(bindWorld){const product=mul(bindWorld[name],m);check(product.every((v,i)=>Math.abs(v-I()[i])<1e-5),path+'.逆绑定.'+name,'逆绑定必须与局部关节FK绑定等价')}}catch(e){check(false,path+'.逆绑定.'+name,e.message)}}
if(check(vertices&&Array.isArray(a.蒙皮)&&a.蒙皮.length===n,path+'.蒙皮','每个顶点需要真实关节权重'))for(let k=0;k<n;k++){const row=a.蒙皮[k],p=path+'.蒙皮['+k+']';if(!check(Array.isArray(row)&&row.length>=1&&row.length<=4,p,'每顶点需要1–4个关节影响'))continue;let sum=0;const seen=new Set();for(const q of row){if(!check(Array.isArray(q)&&q.length===2&&names.has(q[0])&&affine(bind[q[0]])&&finite(q[1])&&q[1]>0,p,'权重需[关节名,正数]及有效逆绑定'))continue;check(!seen.has(q[0]),p,'同关节重复权重');seen.add(q[0]);sum+=q[1]}check(Math.abs(sum-1)<=1e-6,p,'权重和必须为1；不自动修补')}
const poses=Array.isArray(a.姿态)?a.姿态:[];check(poses.length>=2,path+'.姿态','需要至少源/目标两个显式局部关节姿态');let previous=-1;
for(let k=0;k<poses.length;k++){const s=poses[k],p=path+'.姿态['+k+']';if(!check(record(s),p,'姿态必须是对象'))continue;check(finite(s.权重)&&s.权重>=0&&s.权重<=1&&s.权重>previous,p+'.权重','姿态权重须严格递增并在0–1内');previous=s.权重;for(const key of Object.keys(s))check(['权重','关节'].includes(key),p+'.'+key,'未知姿态字段');if(!check(record(s.关节),p+'.关节','需要显式关节表，缺关节取绑定姿态'))continue;for(const[n,v]of Object.entries(s.关节)){const q=p+'.关节.'+n;if(!check(names.has(n)&&record(v),q,'未知关节或无效姿态'))continue;check(v.移!==undefined||v.转!==undefined,q,'姿态必须包含移或转');if(v.移!==undefined)check(vec(v.移,3),q+'.移','局部移须有限三维值');if(v.转!==undefined)check(quaternion(v.转),q+'.转','局部转须归一化xyzw四元数');for(const key of Object.keys(v))check(['移','转'].includes(key),q+'.'+key,'未知局部姿态字段')}}
check(poses[0]?.权重===0&&poses.at(-1)?.权重===1,path+'.姿态','源/目标姿态必须覆盖权重0和1');
if(a.投影!==undefined){const p=a.投影;if(check(record(p),path+'.投影','投影必须是对象')){for(const k of Object.keys(p))check(['原点','X','Y','深度'].includes(k),path+'.投影.'+k,'未知投影字段');for(const k of ['X','Y','深度'])if(p[k]!==undefined)check(vec(p[k],3),path+'.投影.'+k,'投影轴须三维有限向量');if(p.原点!==undefined)check(vec(p.原点,2),path+'.投影.原点','投影原点须二维有限值');try{if(['X','Y','深度'].every(k=>p[k]===undefined||vec(p[k],3)))inverse(projection(a).basis)}catch(e){check(false,path+'.投影','投影三轴必须线性独立')}}}
if(a.外部骨!==undefined){if(check(record(a.外部骨),path+'.外部骨','外部骨必须是显式映射表'))for(const[n,v]of Object.entries(a.外部骨)){const p=path+'.外部骨.'+n;if(!check(names.has(n)&&record(v),p,'未知三维关节或无效映射'))continue;check(boneNames.has(v.骨),p+'.骨','外部二维骨不存在');check(vec(v.绑定,6)&&Math.abs(E.math.det(v.绑定))>1e-12,p+'.绑定','需要外部骨相对槽骨的绑定6元仿射矩阵');for(const k of Object.keys(v))check(['骨','绑定'].includes(k),p+'.'+k,'未知外部骨字段')}}
if(vertices&&triangles){const scale2=extent2(a.顶点);for(let k=0;k<a.三角.length;k+=3)check(area3(a.顶点[a.三角[k]],a.顶点[a.三角[k+1]],a.顶点[a.三角[k+2]])>Math.max(1e-24,scale2*1e-14),path+'.三角['+k/3+']','真实三维绑定三角不能退化；投影面积允许为零或变号')}
}
function compile(a){const t=topology(a.关节),p=projection(a),count=a.三角.length;if(count>65535)throw Error('逐面材质展开超过WebGL1索引范围；请分割附件');const uv=new Float32Array(count*2),backUV=a.背图?new Float32Array(count*2):null,surface=new Float32Array(count),allIndices=new Uint16Array(count);for(let k=0;k<count;k++){const v=a.三角[k];uv.set(a.UV[v],k*2);if(backUV)backUV.set((a.背UV||a.UV)[v],k*2);surface[k]=a.面材质?.[Math.floor(k/3)]??0;allIndices[k]=k}const split=a.绘制三角!==undefined,indices=split?Uint16Array.from(a.绘制三角.flatMap(i=>[3*i,3*i+1,3*i+2])):allIndices;return{a,...t,projection:p,inverseProjection:inverse(p.basis),uv,backUV,surface,indices,...(split?{occlusionIndices:allIndices}:{}),epsilon:Math.max(1e-24,extent2(a.顶点)*1e-14)}}
function poseAt(template,weight){const a=template.a,keys=a.姿态;let k=0;while(k+1<keys.length&&weight>keys[k+1].权重)k++;const from=keys[k],to=keys[Math.min(k+1,keys.length-1)],t=from===to?0:(weight-from.权重)/(to.权重-from.权重),pose=Object.create(null);for(const n of template.order){const j=template.map.get(n),f=from.关节[n]||{},v=to.关节[n]||{},p=f.移??j.移,q=v.移??j.移;pose[n]={移:p.map((x,i)=>x+(q[i]-x)*t),转:quatSlerp(f.转??j.转,v.转??j.转,t)}}return pose}
// 控制11-11性能优化：下面的 sample 与原逐元素算法同式同序（几何逐字节相同，见控制的几何指纹对照），只去掉每帧的小数组分配和重复计算：
// 局部姿态按权重缓存；蒙皮、法线、退化检查、投影改用打平的类型数组；每个顶点只投影一次再铺到三角角点（原来每个角点重算一遍）。
// 渲染时要逐元素复查的数组：这里已经查过的登记一下（按对象身份），渲染端见到就不再重扫（控制11-11性能优化）
const checked=new WeakSet(),checkedRanges=new WeakMap();
function checkedIndices(a,limit){if(checkedRanges.get(a)===limit)return;if(a instanceof Uint16Array&&a.length&&a.length%3===0&&a.every(i=>i<limit))checkedRanges.set(a,limit)}
function prepared(template){
if(template.fast)return template.fast;
const a=template.a,order=template.order,index=new Map(order.map((n,i)=>[n,i])),n=a.顶点.length,start=new Uint32Array(n+1);let total=0;
for(let i=0;i<n;i++){start[i]=total;total+=a.蒙皮[i].length}start[n]=total;
const joint=new Uint16Array(total),weight=new Float64Array(total);let q=0;
for(let i=0;i<n;i++)for(const[name,w]of a.蒙皮[i]){joint[q]=index.get(name);weight[q]=w;q++}
const verts=new Float64Array(n*3),normals=a.法线?new Float64Array(n*3):null;
for(let i=0;i<n;i++){const v=a.顶点[i];verts[i*3]=v[0];verts[i*3+1]=v[1];verts[i*3+2]=v[2];if(normals){const m=a.法线[i];normals[i*3]=m[0];normals[i*3+1]=m[1];normals[i*3+2]=m[2]}}
return template.fast={index,start,joint,weight,verts,normals,tri:Uint32Array.from(a.三角),skin:new Float64Array(order.length*16),world:new Float64Array(n*3),flat:new Float64Array(n*3),blend:new Float64Array(16),shades:a.着色?new Float64Array(n):null,baseWeight:NaN,base:null};
}
function sample(template,weight,world,anchor){
if(!finite(weight)||weight<0||weight>1)throw Error('投影蒙皮权重必须在0至1');
const a=template.a,f=prepared(template);
if(!Object.is(f.baseWeight,weight)||!f.base){f.base=globals(template.order,template.map,poseAt(template,weight));f.baseWeight=weight}
const base=f.base,controls=Object.create(null),anchorInverse=E.math.inverse(anchor),p=template.projection,S=f.skin;
for(let ji=0;ji<template.order.length;ji++){const n=template.order[ji],j=template.map.get(n),mapping=a.外部骨?.[n];let control=j.父==null?I():controls[j.父];if(mapping){const external=world[mapping.骨];if(!external)throw Error('投影蒙皮缺外部骨：'+mapping.骨);const d=E.math.mul(E.math.mul(anchorInverse,external),E.math.inverse(mapping.绑定)),lift=[d[0],d[1],0,0,d[2],d[3],0,0,0,0,1,0,d[4]+d[0]*p.origin[0]+d[2]*p.origin[1]-p.origin[0],d[5]+d[1]*p.origin[0]+d[3]*p.origin[1]-p.origin[1],0,1];control=mul(mul(template.inverseProjection,lift),p.basis)}controls[n]=control;S.set(mul(mul(control,base[n]),a.逆绑定[n]),ji*16)}
const n=a.顶点.length,V=f.verts,W=f.world,st=f.start,J=f.joint,WT=f.weight;
for(let i=0;i<n;i++){const v0=V[i*3],v1=V[i*3+1],v2=V[i*3+2];let o0=0,o1=0,o2=0;
for(let q=st[i];q<st[i+1];q++){const m=J[q]*16,w=WT[q];o0+=(S[m]*v0+S[m+4]*v1+S[m+8]*v2+S[m+12])*w;o1+=(S[m+1]*v0+S[m+5]*v1+S[m+9]*v2+S[m+13])*w;o2+=(S[m+2]*v0+S[m+6]*v1+S[m+10]*v2+S[m+14])*w}
W[i*3]=o0;W[i*3+1]=o1;W[i*3+2]=o2}
let shades=null;
if(a.着色){const s=a.着色,L=s.光向,N=f.normals,B=f.blend;shades=f.shades;
for(let i=0;i<n;i++){B.fill(0);for(let q=st[i];q<st[i+1];q++){const m=J[q]*16,w=WT[q];B[0]+=S[m]*w;B[1]+=S[m+1]*w;B[2]+=S[m+2]*w;B[4]+=S[m+4]*w;B[5]+=S[m+5]*w;B[6]+=S[m+6]*w;B[8]+=S[m+8]*w;B[9]+=S[m+9]*w;B[10]+=S[m+10]*w}  // 法线只用混合矩阵的3×3部分
const A=B[0],Bb=B[4],C=B[8],D=B[1],Ee=B[5],F=B[9],G=B[2],H=B[6],II=B[10],det=A*(Ee*II-F*H)-Bb*(D*II-F*G)+C*(D*H-Ee*G);
if(Math.abs(det)<1e-15)throw Error('三维矩阵不可逆');
const n0=N[i*3],n1=N[i*3+1],n2=N[i*3+2],x=(Ee*II-F*H)/det*n0+(F*G-D*II)/det*n1+(D*H-Ee*G)/det*n2,y=(C*H-Bb*II)/det*n0+(A*II-C*G)/det*n1+(Bb*G-A*H)/det*n2,z=(Bb*F-C*Ee)/det*n0+(C*D-A*F)/det*n1+(A*Ee-Bb*D)/det*n2,length=Math.hypot(x,y,z);
if(!finite(length)||length<1e-15)throw Error('投影着色法线退化');
const lit=0+x/length*L[0]+y/length*L[1]+z/length*L[2];shades[i]=Math.max(0,Math.min(1,s.环境+s.漫反射*Math.max(0,lit)))}}
const T=f.tri,count=T.length;
for(let k=0;k<count;k+=3){const ia=T[k]*3,ib=T[k+1]*3,ic=T[k+2]*3,u0=W[ib]-W[ia],u1=W[ib+1]-W[ia+1],u2=W[ib+2]-W[ia+2],w0=W[ic]-W[ia],w1=W[ic+1]-W[ia+1],w2=W[ic+2]-W[ia+2];
if(Math.hypot(u1*w2-u2*w1,u2*w0-u0*w2,u0*w1-u1*w0)<=template.epsilon)throw Error('投影蒙皮真实三维三角退化：'+k/3)}
const X=p.X,Y=p.Y,Z=p.Z,ox=p.origin[0],oy=p.origin[1],P=f.flat;
for(let i=0;i<n;i++){const v0=W[i*3],v1=W[i*3+1],v2=W[i*3+2],x=0+v0*X[0]+v1*X[1]+v2*X[2]+ox,y=0+v0*Y[0]+v1*Y[1]+v2*Y[2]+oy;
P[i*3]=anchor[0]*x+anchor[2]*y+anchor[4];P[i*3+1]=anchor[1]*x+anchor[3]*y+anchor[5];P[i*3+2]=0+v0*Z[0]+v1*Z[1]+v2*Z[2]}
const positions=new Float32Array(count*2),depth=new Float32Array(count);let lo=Infinity,hi=-Infinity;
for(let k=0;k<count;k++){const i=T[k]*3,z=P[i+2];positions[k*2]=P[i];positions[k*2+1]=P[i+1];depth[k]=z;lo=Math.min(lo,z);hi=Math.max(hi,z)}
for(let k=0;k<positions.length;k++)if(!finite(positions[k]))throw Error('投影蒙皮顶点超出有限范围');
for(let k=0;k<count;k++)if(!finite(depth[k]))throw Error('投影蒙皮顶点超出有限范围');
let shade=null;if(shades){shade=new Float32Array(count);for(let k=0;k<count;k++)shade[k]=shades[T[k]];checked.add(shade)}checked.add(depth);if(template.occlusionIndices)checkedIndices(template.occlusionIndices,count);
return{positions,depth,depthRange:[lo,hi],uv:template.uv,indices:template.indices,...(template.occlusionIndices?{occlusionIndices:template.occlusionIndices}:{}),...(a.背图?{backImage:a.背图,backUV:template.backUV,surface:template.surface}:{}),...(shade?{shade}:{}),projected:true};
}
E.ProjectedSkin={checked,checkedRanges,validate,compile,sample,poseAt,quatSlerp,matrix,mul,inverse,point,topology,globals,normalAt};
if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
