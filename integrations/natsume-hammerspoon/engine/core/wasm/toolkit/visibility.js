/* 按需CPU alpha探针。调用方提供已解码像素；不解码PNG、不接宿主、不增加默认帧开销。 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{},finite=Number.isFinite;
  const fail=message=>{throw Error('可见性探针：'+message)};
  const clamp=(x,a,b)=>Math.max(a,Math.min(b,x));
  function sourceAt(player){
    if(!player?.state||typeof player.animation!=='function')fail('sourceAt需要Player');
    let name=player.state.name,time=player.state.t,clip=player.animation(),internal=!!player.state.internalClip,rate=player.state.rate;
    const chain=[];
    for(let depth=0;;depth++){
      if(depth>64)fail('源采样嵌套超过64层');chain.push({name,time});
      if(!internal)break;const q=clip.源采样||clip.反向采样;if(!q)break;
      if(clip.源采样){time=clamp(q.起点+time*q.倍率,0,q.源段.毫秒);rate*=q.倍率}
      else{time=clamp(q.截至-time,0,q.源段.毫秒);rate=-rate}
      name=q.源名;clip=q.源段;internal=clip!==player.model.pack.动画[name];
    }
    return{segment:name,time,rate,chain};
  }
  function textureReader(textures){
    const cache=new Map();return name=>{
      if(cache.has(name))return cache.get(name);
      const t=typeof textures==='function'?textures(name):textures instanceof Map?textures.get(name):textures?.[name];
      if(!t||!Number.isSafeInteger(t.width)||!Number.isSafeInteger(t.height)||t.width<=0||t.height<=0)fail('缺已解码纹理：'+name);
      const channel=t.alpha?1:4,data=t.alpha||t.data;
      if(!(data instanceof Uint8Array||data instanceof Uint8ClampedArray)||data.length!==t.width*t.height*channel)fail('纹理需要Uint8 alpha或RGBA：'+name);
      const read=(u,v)=>{const x=clamp(u*t.width-.5,0,t.width-1),y=clamp(v*t.height-.5,0,t.height-1),x0=Math.floor(x),y0=Math.floor(y),x1=Math.min(x0+1,t.width-1),y1=Math.min(y0+1,t.height-1),fx=x-x0,fy=y-y0;
        const a=(xx,yy)=>data[(yy*t.width+xx)*channel+channel-1]/255;
        return(a(x0,y0)*(1-fx)+a(x1,y0)*fx)*(1-fy)+(a(x0,y1)*(1-fx)+a(x1,y1)*fx)*fy};
      cache.set(name,read);return read;
    };
  }
  function stats(alpha,grid,keep=false){
    let sum=0,count=0,max=0,xsum=0,ysum=0,left=Infinity,top=Infinity,right=-Infinity,bottom=-Infinity;
    for(let i=0;i<alpha.length;i++){const a=alpha[i],x=grid.left+(i%grid.width+.5)*grid.step,y=grid.top+(Math.floor(i/grid.width)+.5)*grid.step;sum+=a;xsum+=a*x;ysum+=a*y;max=Math.max(max,a);if(a>1/255){count++;left=Math.min(left,x-grid.step/2);top=Math.min(top,y-grid.step/2);right=Math.max(right,x+grid.step/2);bottom=Math.max(bottom,y+grid.step/2)}}
    return{alphaArea:sum*grid.step**2,nonzeroSamples:count,maxAlpha:max,bounds:count?[left,top,right,bottom]:null,centroid:sum?[xsum/sum,ysum/sum]:null,...(keep?{alpha}:{})};
  }
  function raster(item,grid,texture,clip,depthOnly=false){
    const size=grid.width*grid.height,out=new Float32Array(size),depth=item.projected?new Float64Array(size).fill(-Infinity):null;
    const primary=texture(item.image),secondary=item.image2?texture(item.image2):null,back=item.backImage?texture(item.backImage):null;
    const reference=item.occlusionIndices?raster({...item,indices:item.occlusionIndices,occlusionIndices:undefined},grid,texture,clip,true):null;
    for(let k=0;k<item.indices.length;k+=3){
      const ids=Array.from(item.indices.slice(k,k+3)),xy=ids.map(i=>[item.positions[i*2],item.positions[i*2+1]]),[a,b,c]=xy;
      const area=(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]);if(Math.abs(area)<1e-12)continue;
      const x0=clamp(Math.ceil((Math.min(...xy.map(p=>p[0]))-grid.left)/grid.step-.5),0,grid.width),x1=clamp(Math.floor((Math.max(...xy.map(p=>p[0]))-grid.left)/grid.step-.5),-1,grid.width-1);
      const y0=clamp(Math.ceil((Math.min(...xy.map(p=>p[1]))-grid.top)/grid.step-.5),0,grid.height),y1=clamp(Math.floor((Math.max(...xy.map(p=>p[1]))-grid.top)/grid.step-.5),-1,grid.height-1);
      for(let yy=y0;yy<=y1;yy++)for(let xx=x0;xx<=x1;xx++){
        const x=grid.left+(xx+.5)*grid.step,y=grid.top+(yy+.5)*grid.step;
        if(x<(clip.left??-Infinity)||x>(clip.right??Infinity)||y<(clip.top??-Infinity)||y>(clip.bottom??Infinity))continue;
        const v=((x-a[0])*(c[1]-a[1])-(y-a[1])*(c[0]-a[0]))/area,w=((b[0]-a[0])*(y-a[1])-(b[1]-a[1])*(x-a[0]))/area,u=1-v-w;
        if(u<0||v<0||w<0)continue;
        // 网格内边使用半开边归属，避免一个四边形的公共对角线重复混色。
        const sign=area>0?1:-1,topLeft=(p,q)=>{const dx=(q[0]-p[0])*sign,dy=(q[1]-p[1])*sign;return dy<0||(dy===0&&dx>0)};
        if((u===0&&!topLeft(b,c))||(v===0&&!topLeft(c,a))||(w===0&&!topLeft(a,b)))continue;
        const weights=[u,v,w],at=(values,n=1,offset=0)=>ids.reduce((sum,id,j)=>sum+values[id*n+offset]*weights[j],0),sample=(read,uv)=>read(at(uv,2),at(uv,2,1));
        let alpha=sample(primary,item.uv);if(secondary)alpha=alpha*(1-item.blend)+sample(secondary,item.uv2)*item.blend;
        if(back&&at(item.surface)>.5)alpha=sample(back,item.backUV);
        const i=yy*grid.width+xx;
        if(depth){if(alpha<.0039215687)continue;const z=at(item.depth);if(z<=depth[i]||reference&&z<reference[i])continue;depth[i]=z;out[i]=alpha*item.opacity;}
        else{alpha*=item.opacity;out[i]=alpha+out[i]*(1-alpha)}
      }
    }
    return depthOnly?depth:out;
  }
  function capture(model,pose,options={}){
    const bounds=options.bounds,step=options.step??1,maxSamples=options.maxSamples??1000000,opacity=options.opacity??1;
    if(!finite(opacity)||opacity<0||opacity>1)fail('整体opacity须在0–1内');
    if(!Array.isArray(bounds)||bounds.length!==4||!bounds.every(finite)||bounds[2]<=bounds[0]||bounds[3]<=bounds[1]||!finite(step)||step<=0)fail('bounds需固定[left,top,right,bottom]，step需正数');
    const width=Math.ceil((bounds[2]-bounds[0])/step),height=Math.ceil((bounds[3]-bounds[1])/step),size=width*height;
    if(!Number.isSafeInteger(maxSamples)||maxSamples<1||!Number.isSafeInteger(size)||size>maxSamples)fail('采样网格超过上限');
    const grid={left:bounds[0],top:bounds[1],width,height,step},textures=textureReader(options.textures),items=model.drawables(pose),transmittance=new Float32Array(size).fill(1),layers=[];
    const groups=Object.entries(options.groups||{}),groupAlpha=new Map(groups.map(([name,slots])=>{if(!Array.isArray(slots)||slots.some(x=>!model.slots.has(x)))fail('分组包含未知槽：'+name);return[name,new Float32Array(size)]}));
    for(let k=items.length-1;k>=0;k--){const item=items[k],alpha=raster(opacity===1?item:{...item,opacity:item.opacity*opacity},grid,textures,options.clip||{}),visible=new Float32Array(size);
      for(let i=0;i<size;i++){visible[i]=alpha[i]*transmittance[i];transmittance[i]*=1-alpha[i]}
      for(const[name,slots]of groups)if(slots.includes(item.slot)){const out=groupAlpha.get(name);for(let i=0;i<size;i++)out[i]+=visible[i]}
      layers.push({slot:item.slot,key:item.key,opacity:item.opacity,raster:stats(alpha,grid),visible:stats(visible,grid,options.keepLayers===true)});
    }
    const alpha=Float32Array.from(transmittance,x=>1-x);
    return{scope:'CPU固定网格/双线性alpha/最终层序与逐附件深度，不是GPU或美术验收',segment:pose.name,time:pose.t,source:options.player?sourceAt(options.player):null,bounds:bounds.slice(),step,samples:size,total:stats(alpha,grid,options.keepAlpha===true),slots:layers.reverse(),groups:Object.fromEntries([...groupAlpha].map(([name,a])=>[name,stats(a,grid,options.keepAlpha===true)]))};
  }
  E.VisibilityProbe=Object.freeze({capture,sourceAt});
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
