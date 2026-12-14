/* 显式取消规划：先核离散状态与完整端点；不猜测不同手件的语义。 */
(function(root){
 'use strict';const E=root.NatsumeMotion=root.NatsumeMotion||{};
 function copy(v,seen=new WeakMap()){
  if(v===null||typeof v!=='object')return v;if(seen.has(v))return seen.get(v);
  if(ArrayBuffer.isView(v))return new v.constructor(v);if(v instanceof Date)return new Date(v.getTime());
  const out=Array.isArray(v)?[]:Object.create(Object.getPrototypeOf(v));seen.set(v,out);for(const k of Object.keys(v))out[k]=copy(v[k],seen);return out;
 }
 function equal(a,b,epsilon=1e-7){
  if(typeof a==='number'&&typeof b==='number')return Number.isFinite(a)&&Number.isFinite(b)&&Math.abs(a-b)<=epsilon;
  if(a===b)return true;if(!a||!b||typeof a!=='object'||typeof b!=='object'||Array.isArray(a)!==Array.isArray(b))return false;
  const aa=Object.keys(a).sort(),bb=Object.keys(b).sort();return aa.length===bb.length&&aa.every((k,i)=>k===bb[i]&&equal(a[k],b[k],epsilon));
 }
 function sourceOf(model,name,clip){let internal=!!clip;while(internal&&clip&&clip!==model.pack.动画[name]){const q=clip.源采样||clip.反向采样;if(!q)break;name=q.源名;clip=q.源段;internal=clip!==model.pack.动画[name]}return{name,clip,internal}}
 function constraints(rt,name,clip){if(clip&&clip!==rt.model.pack.动画[name]&&Object.hasOwn(clip,'运行约束'))return copy(clip.运行约束);return rt.set.运行约束?.[sourceOf(rt.model,name,clip).name]||{}}
 function inputFace(rt,name,clip,t,elapsed=rt.player.faceElapsed){
  const internal=clip!==rt.model.pack.动画[name],face=rt.player.faceAt(clip,t,elapsed,internal),over=rt.parameterState.overrides(sourceOf(rt.model,name,internal?clip:null).name);
  if(Object.keys(over).length)face.slotOverrides={...(face.slotOverrides||{}),...over};return face;
 }
 function physical(rt,name,clip,t,elapsed=rt.player.faceElapsed){return rt.model.sample(name,t,inputFace(rt,name,clip,t,elapsed),clip!==rt.model.pack.动画[name]?clip:null)}
 function difference(a,b,ca,cb){
  for(const key of ['world','local','slots','order'])if(!equal(a[key],b[key]))return key+'不一致';
  for(const key of ['expression','blink','mouth','visible'])if(!equal(a.face?.[key],b.face?.[key]))return'face.'+key+'不一致';
  if(!equal(ca,cb))return'运行约束不一致';return null;
 }
 function visibleDifference(model,a,b,ca,cb){
  // 只供作者显式声明的片段接缝使用；不是取消首帧或通用混合的豁免。
  // 忽略休眠骨/槽标识，仍比较按真实层序输出的全部绘制数据及裁切、五官。
  if(!equal(ca,cb))return'运行约束不一致';
  for(const key of ['expression','blink','mouth','visible'])if(!equal(a.face?.[key],b.face?.[key]))return'face.'+key+'不一致';
  const effective=pose=>model.drawables(pose).map(({slot,key,type,...drawable})=>drawable);
  try{return equal(effective(a),effective(b))?null:'可见绘制几何、材质或次序不一致'}catch(error){return'可见端点求值失败：'+error.message}
 }
 const endpointDifference=(rt,policy,a,b,ca,cb)=>policy.端点==='可见等价'?visibleDifference(rt.model,a,b,ca,cb):difference(a,b,ca,cb);
 function validatePolicies(set,pack){
  const errors=[],r=set.取消接续;if(r===undefined)return errors;
  if(!r||typeof r!=='object'||Array.isArray(r))return['取消接续必须是源段到策略对象的表'];
  for(const[name,v]of Object.entries(r)){
   const at='取消接续.'+name;if(!pack.动画[name])errors.push(at+'源段不存在');
   if(!v||typeof v!=='object'||Array.isArray(v)){errors.push(at+'必须是策略对象');continue}
   if(!['原轨反向','播完原段','退出片段'].includes(v.方式))errors.push(at+'不支持的方式');
   for(const k of Object.keys(v))if(!['方式','段','退回毫秒','速率上限','端点'].includes(k))errors.push(at+'未知显式策略字段：'+k);
   if(v.端点!==undefined&&!['完整状态','可见等价'].includes(v.端点))errors.push(at+'.端点只支持完整状态或可见等价');
   if(v.方式==='退出片段'&&typeof v.段!=='string')errors.push(at+'退出片段需要段名');
   if(v.段!==undefined&&(!pack.动画[v.段]||v.方式==='原轨反向'))errors.push(at+'退出段不存在或反向方式不接受段');
   for(const k of ['退回毫秒','速率上限'])if(v[k]!==undefined&&(!Number.isFinite(v[k])||v[k]<=0))errors.push(at+'.'+k+'必须为有限正数');
  }return errors;
 }
 function segment(rt,name,clip,start,end,policy,from){
  const span=Math.abs(end-start),rate=rt.player.state.rate,want=policy.退回毫秒??(span/rate||1),requested=span===0?0:span/want,speed=Math.min(requested,policy.速率上限??Infinity),wall=span===0?want:span/speed,duration=wall*rate,multiplier=span===0?0:speed/rate,sign=name.startsWith('走.左.')?-1:1;
  if(!Number.isFinite(duration)||duration<=0||!Number.isFinite(multiplier))throw Error('取消时间映射超出有限数值范围');
  const out={毫秒:duration,源采样:{源名:name,源段:clip,起点:start,倍率:(end<start?-1:1)*multiplier,方向:sign,内部源:clip!==rt.model.pack.动画[name]},运行约束:copy(constraints(rt,name,clip)),事件:[]};
  if(policy.速率上限!==undefined&&multiplier>0)out.最大播放速率=policy.速率上限/multiplier;
  if(from)out.起始姿态=copy(from);return{clip:out,duration,sourceSpeed:speed,limited:speed<requested,wall};
 }
 function plan(rt,duration){
  const p=rt.player,from=rt.frame(),name=p.state.name,a=p.animation(),idleName=rt.set.姿势?.候命?.停住,idle=rt.model.pack.动画[idleName],now=p.faceElapsed,sourceConstraints=rt.constraints();
  const reject=reason=>({ok:false,reason:'取消需要正式退回资源：'+reason,source:name});
  if(!idle)return reject('未登记候命停住');const policy=rt.set.取消接续?.[name];
  if(policy){
   const errors=validatePolicies({取消接续:{[name]:policy}},rt.model.pack);if(errors.length)return reject(errors.join('；'));
   let main,mainName,after=[],endName,endClip,endTime;
   if(policy.方式==='原轨反向'){main=segment(rt,name,a,p.elapsed(),0,policy,from);mainName='内部.反向取消';endName=name;endClip=a;endTime=0}
   else if(policy.方式==='播完原段'){main=segment(rt,name,a,p.elapsed(),a.毫秒,policy,from);mainName='内部.取消余段';endName=name;endClip=a;endTime=a.毫秒}
   else{
    const target=rt.model.pack.动画[policy.段],start=physical(rt,policy.段,target,0,now),error=endpointDifference(rt,policy,from,start,sourceConstraints,constraints(rt,policy.段,target));if(error)return reject('退出片段首帧'+error);
    main=segment(rt,policy.段,target,0,target.毫秒,policy,from);mainName='内部.取消退出';endName=policy.段;endClip=target;endTime=target.毫秒;
   }
   let wall=main.wall,completionSegment=mainName;
   if(policy.方式==='播完原段'&&policy.段){
    const exit=rt.model.pack.动画[policy.段],at=now+wall,left=physical(rt,endName,endClip,endTime,at),right=physical(rt,policy.段,exit,0,at),error=endpointDifference(rt,policy,left,right,constraints(rt,endName,endClip),constraints(rt,policy.段,exit));if(error)return reject('原段末尾与退出片段'+error);
    const second=segment(rt,policy.段,exit,0,exit.毫秒,{速率上限:policy.速率上限},null);after.push({clip:'内部.取消附退出',internal:second.clip,phase:'退出',logical:'退回',rate:p.state.rate});completionSegment='内部.取消附退出';wall+=second.wall;endName=policy.段;endClip=exit;endTime=exit.毫秒;
   }
   const at=now+wall,left=physical(rt,endName,endClip,endTime,at),right=physical(rt,idleName,idle,0,at),error=endpointDifference(rt,policy,left,right,constraints(rt,endName,endClip),constraints(rt,idleName,idle));if(error)return reject('退回终点与候命'+error);
   return{ok:true,name:mainName,clip:main.clip,after,source:name,mode:policy.方式,completionSegment,sourceSpeed:main.sourceSpeed,limited:main.limited,logicalDuration:main.duration,wallDuration:wall};
  }
  const T=duration*p.state.rate,b=blend(rt,from,sourceConstraints,idleName,0,now+duration,T,'候命',true);if(b.reject)return reject(b.reject);const clip=b.clip;
  return{ok:true,name:'内部.退回',clip,after:[],source:name,mode:'同实体连续退回',completionSegment:'内部.退回',logicalDuration:T,wallDuration:duration};
 }
 // 同实体连续插值段：骨轨从 from 缓到 targetName 首帧（at 时刻的五官），段长 T。取消的同实体连续退回（目标候命）和 Runtime.blendPose（11-12 掉落开头进悬空的短过渡）共用；对不上返回 {reject}（同 Rust cancel.rs blend）
 // 能不能从 from 直接插值到 targetName 在 targetT 那一帧（at 时刻的五官）；order = 层序也要一样。能返回 {target}（同 Rust blend_check）
 function blendCheck(rt,from,fromConstraints,targetName,targetT,at,who,order){
  const tc=rt.model.pack.动画[targetName],target=physical(rt,targetName,tc,targetT,at);
  if(order&&!equal(from.order,target.order))return{reject:'当前层序与'+who+'不同，未登记退出路线'};
  if(!equal(fromConstraints,constraints(rt,targetName,tc)))return{reject:'当前裁切或运行约束不同'};
  for(const[n,v]of Object.entries(from.slots)){const q=target.slots[n];if(v.attachment!==q.attachment)return{reject:'附件不对应：'+n};if(order&&v.attachment!==null&&v.opacity!==q.opacity)return{reject:'实体透明度不同：'+n}}   // 不严格（接入）时透明度由插值段缓过去（同 Rust）
  for(const key of ['expression','blink','mouth','visible'])if(!equal(from.face?.[key],target.face?.[key]))return{reject:'独立五官状态不同：'+key};
  for(const[n,v]of Object.entries(from.local)){
   const q=target.local[n];if(v.scale.some((x,k)=>Math.sign(x)!==Math.sign(q.scale[k])))return{reject:'骨可见性或镜像符号不同：'+n};
   if(Math.abs(q.rotation-v.rotation)>180)return{reject:'旋转含多圈或分解分支，未登记原轨退出：'+n};
  }
  return{target};
 }
 // 插值段：从 from 缓到 targetName 在 targetT 那一帧，段长 T（取消的同实体连续退回、blendPose、拖动接入 quickLeadIn 共用；同 Rust blend）
 function blend(rt,from,fromConstraints,targetName,targetT,at,T,who,order){
  const c=blendCheck(rt,from,fromConstraints,targetName,targetT,at,who,order);if(c.reject)return c;const target=c.target;
  const ease=[.25,.1,.25,1],clip={毫秒:T,骨:{},插槽:{},次序:[[0,from.order.slice()]],起始姿态:copy(from),运行约束:copy(fromConstraints),继承表情:from.face.expression,事件:[]};
  for(const[n,v]of Object.entries(from.local)){const q=target.local[n];clip.骨[n]={移:[[0,v.x,v.y,ease],[T,q.x,q.y]],转:[[0,v.rotation,ease],[T,q.rotation]],缩:[[0,...v.scale,ease],[T,...q.scale]]}}
  for(const[n,v]of Object.entries(from.slots)){const q=target.slots[n];clip.插槽[n]={附件:[[0,v.attachment]],透明:[[0,v.opacity],[T,q.opacity]]};if(['夏目骨骼包/1.3','夏目骨骼包/1.4'].includes(rt.model.pack.格式))clip.插槽[n].混合=[[0,v.blend??0,ease],[T,q.blend??0]]}
  return{clip};
 }
 E.copyTransitionValue=copy;E.CancelTransition=Object.freeze({plan,blend,blendCheck,validatePolicies,sourceOf,constraints,physical,inputFace,difference,visibleDifference,equal});
 if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
