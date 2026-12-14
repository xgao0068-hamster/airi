/* 显式两旋转/有符号缩放分解的跨段接续；不参与普通骨轨求值，不自动unwrap。 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{},M=E.math;
  if(!M)throw Error('仿射接续需要先加载数学模块');
  const finite=(v,label)=>{if(!Number.isFinite(v))throw Error(label+'须为有限数值');return v};
  function factor(value){
    if(!value||typeof value!=='object'||Array.isArray(value))throw Error('仿射因子须为对象');
    if(!Array.isArray(value.scale)||value.scale.length!==2)throw Error('scale须为两个有符号缩放');
    return{...value,x:finite(value.x??0,'x'),y:finite(value.y??0,'y'),outerRotation:finite(value.outerRotation,'outerRotation'),innerRotation:finite(value.innerRotation,'innerRotation'),scale:value.scale.map(v=>finite(v,'scale'))};
  }
  function options(value){
    if(!value||typeof value!=='object'||Array.isArray(value)||value.decomposed!==true)throw Error('必须显式声明decomposed:true，仅用于两旋转分解因子');
    const tolerance=value.tolerance??1e-8;
    if(!Number.isFinite(tolerance)||tolerance<=0||tolerance>1e-3)throw Error('tolerance须为(0,0.001]的有限数值');
    if(value.allowAxisSwap!==undefined&&typeof value.allowAxisSwap!=='boolean')throw Error('allowAxisSwap须为布尔值');
    return{tolerance,allowAxisSwap:value.allowAxisSwap!==false};
  }
  function compose(value){const q=factor(value);return M.mul(M.matrix(q.x,q.y,q.outerRotation,q.scale),M.matrix(0,0,q.innerRotation));}
  function nearAngle(degrees,reference){return degrees+360*Math.round((reference-degrees)/360);}
  function branch(value){
    if(!value||typeof value!=='object'||Array.isArray(value))throw Error('接续分支须为对象');
    const k=value.quarterTurns;
    if(!Number.isInteger(k)||k<0||k>3)throw Error('quarterTurns须为0至3整数');
    const outerOffset=finite(value.outerOffset,'outerOffset'),innerOffset=finite(value.innerOffset,'innerOffset'),swapScale=!!(k%2);
    if(value.swapScale!==swapScale)throw Error('swapScale与quarterTurns不一致');
    const turnsA=(outerOffset-k*90)/360,turnsB=(innerOffset+k*90)/360;
    if(Math.abs(turnsA-Math.round(turnsA))>1e-9||Math.abs(turnsB-Math.round(turnsB))>1e-9)throw Error('两角偏移不是联动等价分支');
    return{quarterTurns:k,outerOffset,innerOffset,swapScale};
  }
  function apply(value,change){const q=factor(value);return{...q,outerRotation:q.outerRotation+change.outerOffset,innerRotation:q.innerRotation+change.innerOffset,scale:change.swapScale?[q.scale[1],q.scale[0]]:[...q.scale]};}
  function equalMatrices(original,aligned,tolerance){const a=compose(original),b=compose(aligned),error=Math.max(...a.map((v,i)=>Math.abs(v-b[i]))),bound=tolerance*Math.max(1,...a.map(Math.abs),...b.map(Math.abs));if(error>bound)throw Error('联动分支重组矩阵不等价，禁止接续');return error;}
  function choose(previous,current,opts){
    const candidates=[];
    for(const k of opts.allowAxisSwap?[0,1,2,3]:[0,2]){
      const outer=nearAngle(current.outerRotation+k*90,previous.outerRotation),inner=nearAngle(current.innerRotation-k*90,previous.innerRotation),change={quarterTurns:k,outerOffset:outer-current.outerRotation,innerOffset:inner-current.innerRotation,swapScale:!!(k%2)},q=apply(current,change);
      const angular=(outer-previous.outerRotation)**2+(inner-previous.innerRotation)**2,scale=100*((q.scale[0]-previous.scale[0])**2+(q.scale[1]-previous.scale[1])**2);
      candidates.push({change,score:angular+scale,error:equalMatrices(current,q,opts.tolerance)});
    }
    candidates.sort((a,b)=>a.score-b.score||a.change.quarterTurns-b.change.quarterTurns);
    return candidates[0];
  }
  function applyBranch(value,change,config){const opts=options(config),valid=branch(change),q=factor(value),aligned=apply(q,valid);equalMatrices(q,aligned,opts.tolerance);return aligned;}
  function alignSegment(previous,records,config){
    const opts=options(config),reference=factor(previous);
    if(!Array.isArray(records)||!records.length)throw Error('接续段须为非空因子记录数组');
    // 全部先验证；只在段首挑一次分支，整段使用恒定偏移，保留段内有意大旋转。
    const source=records.map(factor),selected=choose(reference,source[0],opts),change=branch(selected.change);
    let maxMatrixError=0;
    const aligned=source.map(q=>{const next=apply(q,change);maxMatrixError=Math.max(maxMatrixError,equalMatrices(q,next,opts.tolerance));return next});
    return{records:aligned,branch:change,score:selected.score,maxMatrixError};
  }
  E.AffineContinuation=Object.freeze({compose,alignSegment,applyBranch});
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
