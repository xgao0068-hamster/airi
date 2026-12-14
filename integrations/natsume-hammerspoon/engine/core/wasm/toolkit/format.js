/* /1刚体、/1.1蒙皮、/1.2裁面、/1.3单实体形变材质。只做结构检查。 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{};
  const finite=Number.isFinite;
  const record=v=>v!==null&&typeof v==='object'&&!Array.isArray(v);
  const vec=(v,n)=>Array.isArray(v)&&v.length===n&&v.every(finite);
  const name=v=>typeof v==='string'&&v.length>0;
  const safeImage=p=>typeof p==='string'&&p.length>0&&!p.startsWith('/')&&!/[\\:%?#\x00-\x1f]/.test(p)&&p.split('/').every(s=>s!==''&&s!=='.'&&s!=='..')&&/\.png$/i.test(p);
  const supportedFeatures=Object.freeze(['骨骼/1','蒙皮/1','裁面/1','单实体形变/1','取消接续/1','投影蒙皮/1','投影着色/1','投影分层/1']);
  function capabilityErrors(required){if(required===undefined)return[];if(!Array.isArray(required)||new Set(required).size!==required.length||required.some(x=>typeof x!=='string'))return['必需能力必须是不重复的字符串数组'];return required.filter(x=>!supportedFeatures.includes(x)).map(x=>'不支持的必需能力：'+x)}
  function validate(pack){
    const errors=[],warnings=[];
    const check=(ok,path,message)=>{if(!ok)errors.push({path,message});return !!ok};
    const entries=(v,path)=>{if(v===undefined)return[];return check(record(v),path,'必须是对象')?Object.entries(v):[]};
    if(!check(record(pack),'$','清单必须是对象'))return{ok:false,errors,warnings};
    check(['夏目骨骼包/1','夏目骨骼包/1.1','夏目骨骼包/1.2','夏目骨骼包/1.3','夏目骨骼包/1.4'].includes(pack.格式),'格式','不支持的格式');
    check(name(pack.版本),'版本','缺少版本号');for(const message of capabilityErrors(pack.必需能力))errors.push({path:'必需能力',message});
    check(finite(pack.每点像素)&&pack.每点像素>0,'每点像素','必须为有限正数');
    const morphFormat=['夏目骨骼包/1.3','夏目骨骼包/1.4'].includes(pack.格式),clipFormat=['夏目骨骼包/1.2','夏目骨骼包/1.3','夏目骨骼包/1.4'].includes(pack.格式);
    const bones=Array.isArray(pack.骨骼)?pack.骨骼:[],slots=Array.isArray(pack.插槽)?pack.插槽:[];
    check(bones.length>0,'骨骼','必须提供非空骨骼数组');check(slots.length>0,'插槽','必须提供非空插槽数组');
    const names=new Set(),slotNames=new Set(),goodBones=[];
    for(let i=0;i<bones.length;i++){
      const b=bones[i],p='骨骼['+i+']';if(!check(record(b),p,'骨骼必须是对象'))continue;
      if(check(name(b.名),p+'.名','骨名不能为空')){check(!names.has(b.名),p+'.名','骨骼重名');names.add(b.名)}
      check(b.父==null||name(b.父),p+'.父','父骨必须是骨名或null');
      check([b.x??0,b.y??0,b.转??0].every(finite)&&vec(b.缩??[1,1],2),p,'绑定数值无效');goodBones.push(b);
    }
    check(goodBones.filter(b=>b.父==null).length===1,'骨骼','必须只有一根根骨');
    for(const b of goodBones)check(b.父==null||names.has(b.父),'骨骼.'+b.名+'.父','父骨不存在');
    if(goodBones.length===bones.length&&goodBones.every(b=>name(b.名))){try{E.math.topology(goodBones)}catch(e){errors.push({path:'骨骼',message:e.message})}}
    const attachmentEntries=entries(pack.附件,'附件'),attachments=record(pack.附件)?pack.附件:{};
    check(record(pack.附件),'附件','必须提供附件对象');
    for(let i=0;i<slots.length;i++){
      const s=slots[i],p='插槽['+i+']';if(!check(record(s),p,'插槽必须是对象'))continue;
      if(check(name(s.名),p+'.名','槽名不能为空')){check(!slotNames.has(s.名),p+'.名','插槽重名');slotNames.add(s.名)}
      check(names.has(s.骨),p+'.骨','所属骨不存在');
      if(s.混合!==undefined)check(morphFormat&&finite(s.混合)&&s.混合>=0&&s.混合<=1,p+'.混合','混合默认值要求/1.3并在0–1内');
      check(s.附件==null||(name(s.附件)&&record(attachments[s.名])&&Object.hasOwn(attachments[s.名],s.附件)),p+'.附件','默认附件不存在');
    }
    let meshes=0;const images=new Set(),allAttachmentKeys=new Set();
    for(const[slot,items]of attachmentEntries){
      const p0='附件.'+slot;check(slotNames.has(slot),p0,'插槽不存在');
      if(!check(record(items),p0,'附件表必须是对象'))continue;
      for(const[key,a]of Object.entries(items)){
        const p=p0+'.'+key;allAttachmentKeys.add(key);if(!check(record(a),p,'附件必须是对象'))continue;
        if(check(safeImage(a.图),p+'.图','必须是未转义的包内PNG相对路径'))images.add(a.图);
        if(a.类型==='投影蒙皮'){meshes++;check(pack.格式==='夏目骨骼包/1.4',p,'投影蒙皮要求格式/1.4');if(a.裁面!==undefined)check(pack.必需能力?.includes('裁面/1'),p+'.裁面','投影裁面须显式声明必需能力 裁面/1');if(a.绘制三角!==undefined)check(pack.必需能力?.includes('投影分层/1'),p+'.绘制三角','投影分层须显式声明必需能力 投影分层/1');if(a.着色!==undefined)check(pack.必需能力?.includes('投影着色/1'),p+'.着色','投影着色须显式声明必需能力 投影着色/1');if(E.ProjectedSkin)E.ProjectedSkin.validate(a,p,check,names,safeImage);else check(false,p,'缺少投影蒙皮模块');if(safeImage(a.背图))images.add(a.背图);continue;}
        const allowed=a.类型==='网格'?['类型','图','顶点','UV','三角','蒙皮','逆绑定']:['类型','图','x','y','转','宽','高'];
        if(clipFormat)allowed.push('裁面');
        if(morphFormat&&a.类型==='网格')allowed.push('形变');
        for(const field of Object.keys(a))check(allowed.includes(field),p+'.'+field,'该附件类型不允许此字段；不能隐藏网格扩展');
        if(a.裁面!==undefined){
          check(clipFormat,p+'.裁面','裁面要求格式/1.2或/1.3');
          if(check(Array.isArray(a.裁面)&&a.裁面.length>=1&&a.裁面.length<=8,p+'.裁面','需要1–8个随骨半平面')){
            for(let i=0;i<a.裁面.length;i++){
              const plane=a.裁面[i],q=p+'.裁面['+i+']';if(!check(record(plane),q,'裁面必须是对象'))continue;
              check(names.has(plane.骨),q+'.骨','裁面所属骨不存在');
              check(vec(plane.法线,2)&&Math.hypot(...plane.法线)>1e-9,q+'.法线','需要非零有限二维法线');
              check(finite(plane.偏移),q+'.偏移','偏移必须是有限数值');
              for(const key of Object.keys(plane))check(['骨','法线','偏移'].includes(key),q+'.'+key,'未知裁面字段');
            }
          }
        }
        if(a.类型!=='网格'){
          check(a.类型==null||a.类型==='刚体',p+'.类型','未知附件类型');
          check([a.x??0,a.y??0,a.转??0].every(finite)&&finite(a.宽)&&a.宽>0&&finite(a.高)&&a.高>0,p,'刚体位置、角度或尺寸无效');continue;
        }
        meshes++;check(['夏目骨骼包/1.1','夏目骨骼包/1.2','夏目骨骼包/1.3','夏目骨骼包/1.4'].includes(pack.格式),p,'/1禁止网格附件');
        check(!['x','y','转','宽','高'].some(k=>Object.hasOwn(a,k)),p,'网格顶点已在绑定世界空间，不得重复叠刚体变换');
        const v=a.顶点,u=a.UV,t=a.三角,w=a.蒙皮,bind=record(a.逆绑定)?a.逆绑定:{};
        const valid=check(Array.isArray(v)&&v.length>=3&&v.length<=65535&&v.every(x=>vec(x,2)),p+'.顶点','需要3–65535个有限二维顶点');
        check(valid&&Array.isArray(u)&&u.length===v.length&&u.every(x=>vec(x,2)&&x.every(n=>n>=0&&n<=1)),p+'.UV','UV必须与顶点等长并在0–1内');
        const triangles=check(valid&&Array.isArray(t)&&t.length>0&&t.length%3===0&&t.every(i=>Number.isInteger(i)&&i>=0&&i<v.length),p+'.三角','三角索引无效');
        check(record(a.逆绑定)&&Object.keys(bind).length>0,p+'.逆绑定','必须提供逆绑定矩阵');
        for(const[b,m]of Object.entries(bind)){check(names.has(b),p+'.逆绑定.'+b,'骨不存在');check(vec(m,6)&&Math.abs(E.math.det(m))>1e-12,p+'.逆绑定.'+b,'需要有限、可逆的6元仿射矩阵')}
        if(check(valid&&Array.isArray(w)&&w.length===v.length,p+'.蒙皮','每个顶点都需要权重'))for(let i=0;i<w.length;i++){
          const row=w[i],q=p+'.蒙皮['+i+']';if(!check(Array.isArray(row)&&row.length>=1&&row.length<=4,q,'每顶点需要1–4个影响'))continue;
          const seen=new Set();let sum=0;
          for(const pair of row){
            if(!check(Array.isArray(pair)&&pair.length===2&&name(pair[0])&&finite(pair[1])&&pair[1]>0,q,'权重必须是[骨名,正数]'))continue;
            check(names.has(pair[0])&&Object.hasOwn(bind,pair[0]),q,'骨或逆绑定缺失');check(!seen.has(pair[0]),q,'同骨重复影响');seen.add(pair[0]);sum+=pair[1];
          }
          check(Math.abs(sum-1)<=1e-6,q,'权重和必须为1；不会自动归一掩盖坏数据');
        }
        if(a.形变!==undefined){
          const z=a.形变,q=p+'.形变';
          check(morphFormat,q,'形变要求格式/1.3');
          if(check(record(z),q,'形变必须为目标图/顶点/UV对象')){
            for(const k of Object.keys(z))check(['图','顶点','UV'].includes(k),q+'.'+k,'未知形变字段');
            if(check(safeImage(z.图),q+'.图','目标图须为包内安全PNG路径'))images.add(z.图);
            const targetValid=check(valid&&Array.isArray(z.顶点)&&z.顶点.length===v.length&&z.顶点.every(x=>vec(x,2)),q+'.顶点','目标绑定顶点必须与源顶点等长');
            check(valid&&Array.isArray(z.UV)&&z.UV.length===v.length&&z.UV.every(x=>vec(x,2)&&x.every(n=>n>=0&&n<=1)),q+'.UV','目标UV必须等长且位于0–1内');
            if(triangles&&targetValid)for(let j=0;j<t.length;j+=3){
              const ids=t.slice(j,j+3),a0=v[ids[0]],b0=v[ids[1]],c0=v[ids[2]],d0=z.顶点[ids[0]],e0=z.顶点[ids[1]],f0=z.顶点[ids[2]],sub=(a,b)=>a.map((x,k)=>x-b[k]),cross=(a,b)=>a[0]*b[1]-a[1]*b[0],u=sub(b0,a0),w0=sub(c0,a0),du=sub(sub(e0,d0),u),dw=sub(sub(f0,d0),w0),c=cross(u,w0),b=cross(du,w0)+cross(u,dw),a=cross(du,dw),area=x=>(a*x+b)*x+c;
              let minimum=Math.min(area(0),area(1));if(a>0){const critical=-b/(2*a);if(critical>0&&critical<1)minimum=Math.min(minimum,area(critical))}
              check(minimum>1e-8,q+'.顶点/三角['+j/3+']','源到目标的线性形变途中不能退化或翻面');
            }
          }
        }
        if(triangles)for(let i=0;i<t.length;i+=3){const[a,b,c]=t.slice(i,i+3).map(x=>v[x]),area=(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]);check(area>1e-8,p+'.三角['+i/3+']','绑定三角必须按y向下正面积排列，不能退化或翻面')}
      }
    }
    function track(keys,path,dims,T,discrete=false,allowed=null){
      if(!check(Array.isArray(keys)&&keys.length>0,path,'轨道必须是非空数组'))return false;
      let previous=-Infinity,ok=true;
      for(const k of keys){
        if(!check(Array.isArray(k)&&k.length>=2&&finite(k[0])&&k[0]>=0&&k[0]<=T&&k[0]>previous,path,'时间须严格递增且位于段内')){ok=false;continue}
        previous=k[0];if(discrete){if(allowed&&!check(allowed(k[1]),path,'离散值无效'))ok=false;continue}
        if(!check(k.length>=dims+1&&k.length<=dims+2&&k.slice(1,dims+1).every(finite),path,'轨道数值或维数无效'))ok=false;
        const c=k[dims+1];if(!check(c==null||c==='线性'||c==='阶跃'||(vec(c,4)&&c[0]>=0&&c[0]<=1&&c[2]>=0&&c[2]<=1),path,'未知时间曲线'))ok=false;
      }
      return ok;
    }
    const animationEntries=entries(pack.动画,'动画'),animations=record(pack.动画)?pack.动画:{};
    check(animationEntries.length>0,'动画','必须提供非空动画对象');
    for(const[animation,a]of animationEntries){
      const p='动画.'+animation;if(!check(record(a),p,'动画段必须是对象'))continue;
      const T=a.毫秒;if(!check(finite(T)&&T>0,p+'.毫秒','时长必须为有限正数'))continue;
      check(a.循环==null||typeof a.循环==='boolean',p+'.循环','循环必须是布尔值');
      for(const[b,tracks]of entries(a.骨,p+'.骨')){
        const q=p+'.骨.'+b;check(names.has(b),q,'骨不存在');if(!check(record(tracks),q,'骨轨表必须是对象'))continue;
        for(const[key,keys]of Object.entries(tracks))if(check(['移','转','缩'].includes(key),q,'未知骨轨'))track(keys,q+'.'+key,key==='转'?1:2,T);
      }
      for(const[slot,tracks]of entries(a.插槽,p+'.插槽')){
        const q=p+'.插槽.'+slot;check(slotNames.has(slot),q,'槽不存在');if(!check(record(tracks),q,'插槽轨表必须是对象'))continue;
        for(const[key,keys]of Object.entries(tracks)){
          if(!check(['附件','透明',...(morphFormat?['混合']:[])].includes(key),q,'未知插槽轨'))continue;
          if(key==='附件'){
            const table=record(attachments[slot])?attachments[slot]:{};
            check(!Object.keys(table).some(k=>/(^|-)(眉|眼|嘴|脸红)/.test(k)),q,'五官附件不能烘进动作轨');
            track(keys,q+'.附件',1,T,true,k=>k===null||Object.hasOwn(table,k));
          }else if(track(keys,q+'.'+key,1,T))check(keys.every(k=>k[1]>=0&&k[1]<=1),q+'.'+key,key+'必须在0–1内');
        }
      }
      if(a.位!==undefined)track(a.位,p+'.位',1,T);
      if(a.次序!==undefined)track(a.次序,p+'.次序',1,T,true,v=>Array.isArray(v)&&v.length===slots.length&&new Set(v).size===v.length&&v.every(n=>slotNames.has(n)));
      if(a.事件!==undefined&&!check(Array.isArray(a.事件),p+'.事件','事件必须是数组'))continue;
      let last=-Infinity;const stopEntries=new Set();
      for(const row of a.事件||[]){
        if(!check(Array.isArray(row)&&row.length===2&&finite(row[0])&&row[0]>=last&&row[0]>=0&&row[0]<=T&&name(row[1]),p+'.事件','事件时间或名字无效'))continue;
        last=row[0];
        if(row[1]==='入口'&&/^走\.(右|左)\.循环$/.test(animation)){
          check(row[0]<T&&!stopEntries.has(row[0]),p+'.事件','安全入口不能重复或等于周期末');stopEntries.add(row[0]);
          check(Object.hasOwn(animations,animation.replace(/循环$/,'收步.'+row[0])),p+'.事件','入口缺少对应收步段');
        }
      }
    }
    if(pack.五官!==undefined&&check(record(pack.五官),'五官','五官必须是对象')){
      const f=pack.五官;
      const keysValid=(v,path)=>{const keys=typeof v==='string'?[v]:Array.isArray(v)?v:v===null?[]:null;if(!check(keys!==null&&keys.every(name),path,'五官引用必须是附件键、键数组或null'))return;for(const k of keys)check(allAttachmentKeys.has(k),path,'引用的五官附件键不存在')};
      for(const[expr,recipe]of entries(f.表情,'五官.表情')){const p='五官.表情.'+expr;if(!check(record(recipe),p,'表情必须是对象'))continue;for(const[role,v]of Object.entries(recipe)){check(['眉','眼','嘴','脸红'].includes(role),p,'未知五官角色');keysValid(v,p+'.'+role)}}
      if(Array.isArray(f.眨眼))for(const v of f.眨眼)keysValid(v,'五官.眨眼');else if(f.眨眼!==undefined)for(const[k,v]of entries(f.眨眼,'五官.眨眼'))keysValid(v,'五官.眨眼.'+k);
      for(const[k,v]of entries(f.口型,'五官.口型'))keysValid(v,'五官.口型.'+k);
    }
    return{ok:errors.length===0,errors,warnings,summary:{format:pack.格式,bones:bones.length,slots:slots.length,images:images.size,meshes,animations:animationEntries.length}};
  }
  E.validate=validate;E.safeImage=safeImage;E.supportedFeatures=supportedFeatures;E.capabilityErrors=capabilityErrors;
  E.imageReferences=pack=>[...new Set(Object.values(pack.附件||{}).flatMap(table=>Object.values(table).flatMap(a=>a.类型==='投影蒙皮'&&a.背图?[a.图,a.背图]:a.形变?[a.图,a.形变.图]:[a.图])))];
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
