/* WASM 外观层：Model / Player / Runtime 和 JS 参考引擎同名同语义，计算全在 Rust 编的 WASM 里（core/src/wasm.rs）。
 * 打包时（bundle.cjs）__WASM_BASE64__ 换成 natsume_core.wasm 的 base64；工具层（校验、数学、渲染器、调试挂载……）照旧是 JS。
 *
 * 和 JS 引擎不一样的地方（for-art-switch-guide.md 里也写了）：
 * - onEvent 在这次调用返回前依次回调，不是推进到一半同步回调（回调里再下指令，接在这次推进之后）
 * - player / runtime 的内部字段（state、sequence、route、pending、phase …）是只读快照；要改用方法（running 可以写）
 * - Model 没有 sampler / faces / geometry / roles / compiled / meshes（JS 计算件已退役）
 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{};
  const WASM_BASE64='__WASM_BASE64__';
  const enc=new TextEncoder(),dec=new TextDecoder(),EMPTY=new Uint8Array(0),SRC=Symbol('姿态来源');
  let X=null;
  const decode64=s=>{if(typeof Buffer==='function')return Buffer.from(s,'base64');const b=atob(s),u=new Uint8Array(b.length);for(let i=0;i<b.length;i++)u[i]=b.charCodeAt(i);return u};
  function attach(instance){X=instance.exports;E.wasm={exports:X,bytes:WASM_BYTES.length};return X}
  const WASM_BYTES=decode64(WASM_BASE64);
  // 同步装：Node 和大部分网页应用都行；网页应用主线程不让同步编大模块时退成异步（等 NatsumeMotion.ready）
  // 事件同步回调：Rust 推进到一半发事件 → 这里马上交给那个会话的 onEvent（回调里可以再下指令，同 JS 引擎）。
  // 回调里抛的错先记下，等这次调用回到 JS 再抛（不从 WASM 中间穿过去，免得 Rust 状态停在半路）
  const sessions=new Map();let deferredError=null;
  const imports={'夏目':{nmw_on_event(h,ptr,len){
    const e=JSON.parse(dec.decode(new Uint8Array(X.memory.buffer,ptr,len))),S=sessions.get(h)?.deref();
    if(!S)return;S.ver++;
    try{S.onEvent?.(e)}catch(error){if(!deferredError)deferredError=error}
  },
  // 宿主回调（Rust HostEngine → JS 宿主对象 / 环境 / 画面），见 宿主适配 一节
  nmw_host_cb(h,op,ptr,len){
    const arg=len?JSON.parse(dec.decode(new Uint8Array(X.memory.buffer,ptr,len))):null,e=hosts.get(h)?.deref()||installing;
    if(!e)return 0;
    try{return e.callback(op,arg)}catch(error){if(!deferredError)deferredError=error;return 0}
  }}};
  const hosts=new Map();let installing=null;
  try{attach(new WebAssembly.Instance(new WebAssembly.Module(WASM_BYTES),imports));E.ready=Promise.resolve(E)}
  catch(error){E.ready=WebAssembly.instantiate(WASM_BYTES,imports).then(r=>{attach(r.instance);return E})}
  const rethrow=()=>{if(deferredError){const e=deferredError;deferredError=null;throw e}};
  const need=()=>{if(!X)throw Error('WASM 引擎还没装好：先 await NatsumeMotion.ready');return X};

  // ---- 输入 / 输出 ----
  const mem=()=>new Uint8Array(X.memory.buffer);
  // 各段写进输入区，返回 [指针, 长度, 指针, 长度, …]
  function args(...parts){
    const bs=parts.map(p=>p==null?EMPTY:typeof p==='string'?enc.encode(p):p);
    let total=0;for(const b of bs)total+=b.length;
    const base=X.nmw_in(total),m=mem(),out=[];let at=base;
    for(const b of bs){m.set(b,at);out.push(at,b.length);at+=b.length}
    return out;
  }
  const outBytes=()=>{const p=X.nmw_out_ptr(),n=X.nmw_out_len();return mem().subarray(p,p+n)};
  const outText=()=>dec.decode(outBytes());
  const outJSON=()=>{const t=outText();return t.length?JSON.parse(t):undefined};
  const check=rc=>{if(rc!==0)throw Error(outText())};
  // 非有限数写成字符串（JSON 里没有 NaN / Infinity；Rust 那边按 JS 的检查拒掉）
  const toJSON=v=>JSON.stringify(v,(k,x)=>typeof x==='number'&&!Number.isFinite(x)?String(x):x);
  // 动作集去掉播放不读的大块再转 JSON（同 Rust resource::UNUSED_SET_KEYS）
  const lightSet=set=>{if(!set||typeof set!=='object')return JSON.stringify(set);const{编排,分支来源,修订依据,...rest}=set;return JSON.stringify(rest)};
  // 从输出区拷类型数组（对不齐时先拷字节）
  function typed(T,bytes,off,n){
    const at=bytes.byteOffset+off;
    if(at%T.BYTES_PER_ELEMENT===0)return new T(bytes.buffer,at,n).slice();
    return new T(bytes.slice(off,off+n*T.BYTES_PER_ELEMENT).buffer);
  }

  // ---- 姿态 ----
  let lastPose=0;   // Rust 那边留着的最近一个姿态编号（没被 JS 改过就直接求绘制项）
  function lazy(o,key,src,make,touch){
    Object.defineProperty(o,key,{enumerable:true,configurable:true,
      get(){const v=make();if(touch)src.touched=true;Object.defineProperty(o,key,{value:v,writable:true,enumerable:true,configurable:true});return v},
      set(v){if(touch)src.touched=true;Object.defineProperty(o,key,{value:v,writable:true,enumerable:true,configurable:true})}});
  }
  // 输出区的姿态二进制 → JS 姿态（字段次序同 模型.js；world / local / slots / order 用到才解）
  function readPose(model){
    const meta=model[META],buf=outBytes().slice().buffer,dv=new DataView(buf);
    const nb=dv.getUint32(0,true),ns=dv.getUint32(4,true),no=dv.getUint32(8,true),tl=dv.getUint32(12,true);
    const t=dv.getFloat64(16,true),position=dv.getFloat64(24,true),id=dv.getFloat64(32,true);
    const W=40,L=W+nb*48,OP=L+nb*40,BL=OP+ns*8,AK=BL+ns*8,HB=AK+ns*4;let OR=HB+ns;OR+=OR%2;let TA=OR+no*2;TA+=(8-TA%8)%8;
    const tail=JSON.parse(dec.decode(new Uint8Array(buf,TA,tl)));
    const src={buf,id,model,touched:false};lastPose=id;
    const pose={name:tail.name,t};
    lazy(pose,'world',src,()=>{const f=new Float64Array(buf,W,nb*6),o={};for(let i=0;i<nb;i++){const k=i*6;o[meta.bones[i]]=[f[k],f[k+1],f[k+2],f[k+3],f[k+4],f[k+5]]}return o},true);
    lazy(pose,'local',src,()=>{const f=new Float64Array(buf,L,nb*5),o={};for(let i=0;i<nb;i++){const k=i*5;o[meta.bones[i]]={x:f[k],y:f[k+1],rotation:f[k+2],scale:[f[k+3],f[k+4]]}}return o},false);
    lazy(pose,'slots',src,()=>{
      const op=new Float64Array(buf,OP,ns),bl=new Float64Array(buf,BL,ns),ak=new Int32Array(buf,AK,ns),hb=new Uint8Array(buf,HB,ns),o={};
      for(let i=0;i<ns;i++){const s=meta.slots[i],st={attachment:ak[i]<0?null:s.keys[ak[i]],opacity:op[i]};if(hb[i])st.blend=bl[i];o[s.name]=st}
      return o},true);
    lazy(pose,'order',src,()=>{const u=new Uint16Array(buf,OR,no),a=new Array(no);for(let i=0;i<no;i++)a[i]=meta.slots[u[i]].name;return a},true);
    if(!('mouth' in tail.face))tail.face.mouth=undefined;   // 五官.js 的 face 总有 mouth 键（没有时是 undefined）
    pose.position=position;pose.face=tail.face;pose.missing=tail.missing;pose.fallbacks=tail.fallbacks;
    Object.defineProperty(pose,SRC,{value:src});
    return pose;
  }
  // JS 姿态 → 二进制（同 readPose 的布局；只填求绘制项要的 world / 槽 / 次序）
  function encodePose(model,pose){
    const meta=model[META],nb=meta.bones.length,ns=meta.slots.length,order=pose.order||[],no=order.length;
    const W=40,L=W+nb*48,OP=L+nb*40,BL=OP+ns*8,AK=BL+ns*8,HB=AK+ns*4;let OR=HB+ns;OR+=OR%2;let TA=OR+no*2;TA+=(8-TA%8)%8;
    const tail=enc.encode(JSON.stringify({name:pose.name??'',face:pose.face??{}}));
    const buf=new ArrayBuffer(TA+tail.length),dv=new DataView(buf);new Uint8Array(buf,TA).set(tail);
    dv.setUint32(0,nb,true);dv.setUint32(4,ns,true);dv.setUint32(8,no,true);dv.setUint32(12,tail.length,true);dv.setFloat64(16,+pose.t||0,true);dv.setFloat64(24,+pose.position||0,true);
    const f=new Float64Array(buf,W,nb*6),world=pose.world||{};
    for(let i=0;i<nb;i++){const m=world[meta.bones[i]];for(let k=0;k<6;k++)f[i*6+k]=m?m[k]:NaN}
    const lf=new Float64Array(buf,L,nb*5),local=pose.local||{};
    for(let i=0;i<nb;i++){const l=local[meta.bones[i]],k=i*5;lf[k]=l?.x??0;lf[k+1]=l?.y??0;lf[k+2]=l?.rotation??0;lf[k+3]=l?.scale?.[0]??1;lf[k+4]=l?.scale?.[1]??1}
    const op=new Float64Array(buf,OP,ns),bl=new Float64Array(buf,BL,ns),ak=new Int32Array(buf,AK,ns),hb=new Uint8Array(buf,HB,ns),slots=pose.slots||{};
    for(let i=0;i<ns;i++){
      const s=meta.slots[i],st=slots[s.name];
      if(!st||st.attachment==null){ak[i]=-1;op[i]=st?st.opacity:0}
      else{const k=s.index.get(String(st.attachment));if(k===undefined)throw Error('附件不存在：'+s.name+'/'+st.attachment);ak[i]=k;op[i]=st.opacity}
      if(st&&st.blend!==undefined){hb[i]=1;bl[i]=st.blend}
    }
    const u=new Uint16Array(buf,OR,no);
    for(let i=0;i<no;i++){const k=meta.slotIndex.get(order[i]);if(k===undefined)throw Error('次序里的槽不存在：'+order[i]);u[i]=k}
    return new Uint8Array(buf);
  }

  // ---- 模型 ----
  const META=Symbol('模型说明'),HANDLE=Symbol('句柄');
  // 同样内容的骨骼包共用一个 Rust 模型（美术脚本常对同一份包反复 new Model：省掉重复装包的时间和 WASM 内存）
  const shared=new Map();   // 内容哈希 → {h, meta, refs}
  const dropModel=typeof FinalizationRegistry==='function'?new FinalizationRegistry(key=>{
    const e=shared.get(key);if(!e||--e.refs>0)return;shared.delete(key);try{X.nmw_model_drop(e.h)}catch{}
  }):null;
  const KINDS=['rigid','mesh','projectedSkin'];
  function loadModel(pack){
    const{附件:attachments,动画:animations,...head}=pack;
    const chunks=[[JSON.stringify(head)]];
    for(const slot of pack.插槽){const table=attachments?.[slot.名];if(table!==undefined)chunks.push([slot.名,JSON.stringify(table)])}
    const nSlots=chunks.length-1;
    for(const[name,a]of Object.entries(animations||{}))chunks.push([name,JSON.stringify(a)]);
    X.nmw_hash_reset();
    chunks.forEach((c,i)=>{const[p,l]=args(i===0?c[0]:(i<=nSlots?'槽':'段')+'\u0000'+c[0]+'\u0000'+c[1]);X.nmw_hash_feed(p,l)});
    X.nmw_hash_out();const key=outText();
    let e=shared.get(key);
    if(!e){
      const b=X.nmw_builder(...args(chunks[0][0]));
      if(!b)throw Error('骨骼包装载失败：'+outText());
      try{
        for(let i=1;i<chunks.length;i++){const[n,j]=chunks[i];check(i<=nSlots?X.nmw_builder_slot(b,...args(n,j)):X.nmw_builder_animation(b,...args(n,j)))}
      }catch(error){X.nmw_builder_drop(b);throw Error('骨骼包装载失败：'+error.message)}
      const h=X.nmw_builder_finish(b);
      if(!h)throw Error('骨骼包装载失败：'+outText());
      X.nmw_meta(h);const raw=outJSON();
      const slots=raw.slots.map(([name,keys])=>({name,keys,index:new Map(keys.map((k,i)=>[k,i]))}));
      e={h,refs:0,meta:{bones:raw.bones,roles:raw.roles,slots,slotIndex:new Map(slots.map((s,i)=>[s.name,i])),density:raw.density,
        attachments:raw.attachments.map(([slot,key,kind,image,image2,backImage,uv2,backUV,occlusion,shade,clipped])=>({slot,key,kind,image,image2,backImage,uv2,backUV,occlusion,shade,clipped,statics:null}))}};
      shared.set(key,e);
    }
    e.refs++;return[key,e];
  }
  class Model{
    constructor(pack){
      need();
      const check0=E.validate(pack);
      if(!check0.ok)throw Error('骨骼包校验失败：'+check0.errors.slice(0,5).map(x=>x.path+' '+x.message).join('；'));
      this.pack=pack;
      const topology=E.math.topology(pack.骨骼);
      this.bones=topology.byName;this.order=topology.order;
      this.slots=new Map(pack.插槽.map(slot=>[slot.名,slot]));
      const[key,e]=loadModel(pack);
      // 五官角色（槽 → 眉 / 眼 / 嘴 / 脸红 / null），同 五官.js 的 roles；JS 引擎的 sampler / faces / geometry / compiled / meshes 不再有
      this.roles=new Map(e.meta.slots.map((s,i)=>[s.name,e.meta.roles[i]]));
      // 内部段登记按这个 JS 模型自己的包对象认包内段（{$ref}）
      const meta={...e.meta,clipIds:new WeakMap(),clips:new Map(),packClips:new Map(Object.entries(pack.动画||{}).map(([n,c])=>[c,n])),loadAnims:new Map(Object.entries(pack.动画||{}))};
      Object.defineProperty(this,HANDLE,{value:e.h});Object.defineProperty(this,META,{value:meta});
      dropModel?.register(this,key);
    }
    // 建模型之后 pack.动画 有没有被换掉 / 加减过（播放器要整包认段名，变了就另装一个）
    stale(){const a=this.pack.动画||{},known=this[META].loadAnims;let n=0;for(const k in a){if(known.get(k)!==a[k])return true;n++}return n!==known.size}
    // 内部段（JS 对象）→ Rust 编号：包内段写成 {$ref}，类型数组 {$typed}，非有限数 {$num}（同 mount.js serializeClip）
    clipId(clip){
      const meta=this[META];let id=meta.clipIds.get(clip);if(id)return id;
      const seen=new Set(),ser=v=>{
        if(v===null||typeof v!=='object'){if(typeof v==='number'&&!Number.isFinite(v))return{'$num':String(v)};return v}
        const name=meta.packClips.get(v);if(name!==undefined)return{'$ref':name};
        if(ArrayBuffer.isView(v))return{'$typed':v.constructor.name,data:Array.from(v)};
        if(seen.has(v))throw Error('内部段有环');seen.add(v);
        const out=Array.isArray(v)?v.map(ser):Object.fromEntries(Object.keys(v).filter(k=>v[k]!==undefined).map(k=>[k,ser(v[k])]));seen.delete(v);return out;
      };
      id=X.nmw_clip(this[HANDLE],...args(JSON.stringify(ser(clip))));
      if(!id)throw Error(outText());
      meta.clipIds.set(clip,id);meta.clips.set(id,clip);return id;
    }
    sample(name,time,face={},internalClip=null){
      const animation=internalClip||this.pack.动画[name];
      if(!animation)throw Error('动作段不存在：'+name);
      if(!Number.isFinite(time))throw Error('时间必须为有限毫秒');
      if(!face||typeof face!=='object'||Array.isArray(face))throw Error('五官配置必须是对象');
      // JS 引擎每次按 this.pack.动画[name] 现取：脚本在建模型之后换掉 / 加进来的段，按内部段送进去（同样的采样）
      const clip=internalClip?this.clipId(internalClip):this[META].loadAnims.get(name)===animation?0:this.clipId(animation);
      const[np,nl,fp,fl]=args(String(name),toJSON(face));
      check(X.nmw_sample(this[HANDLE],np,nl,time,fp,fl,clip));
      return readPose(this);
    }
    statics(k){
      const a=this[META].attachments[k];if(a.statics)return a.statics;
      check(X.nmw_static(this[HANDLE],k));
      const b=outBytes(),dv=new DataView(b.buffer,b.byteOffset,b.byteLength);let off=0;
      const arr=T=>{const n=dv.getUint32(off,true);off+=4;let v;if(n!==0xFFFFFFFF){v=typed(T,b,off,n);off+=n*T.BYTES_PER_ELEMENT}off+=(8-off%8)%8;return v};
      a.statics={uv:arr(Float32Array),uv2:arr(Float32Array),backUV:arr(Float32Array),surface:arr(Float32Array),indices:arr(Uint16Array),occlusion:arr(Uint16Array)};
      return a.statics;
    }
    drawables(pose,only=null){
      const s=pose&&pose[SRC],h=this[HANDLE];let rc;
      if(s&&!s.touched&&s.model===this){
        if(s.id===lastPose){const[op,ol]=args(only==null?null:String(only));rc=X.nmw_drawables(h,s.id,0,0,op,ol)}
        else{const[pp,pl,op,ol]=args(new Uint8Array(s.buf),only==null?null:String(only));rc=X.nmw_drawables(h,0,pp,pl,op,ol)}
      }else{const[pp,pl,op,ol]=args(encodePose(this,pose),only==null?null:String(only));rc=X.nmw_drawables(h,0,pp,pl,op,ol)}
      check(rc);
      return this.readDrawables();
    }
    readDrawables(){
      const meta=this[META],b=outBytes(),dv=new DataView(b.buffer,b.byteOffset,b.byteLength),n=dv.getUint32(0,true);
      // 先把本次要用的静态表都备好（nmw_static 会覆盖输出区）
      const ids=new Array(n);{let o=8;for(let i=0;i<n;i++){ids[i]=dv.getUint32(o,true);o=skip(dv,o,meta.attachments[ids[i]])}}
      const fresh=ids.filter(k=>!meta.attachments[k].statics);
      if(fresh.length){const copy=b.slice();for(const k of new Set(fresh))this.statics(k);return this.readFrom(copy,n)}
      return this.readFrom(b,n);
    }
    readFrom(b,n){
      const meta=this[META],dv=new DataView(b.buffer,b.byteOffset,b.byteLength),out=new Array(n);let off=8;
      const arr=T=>{const k=dv.getUint32(off,true);off+=4;let v;if(k!==0xFFFFFFFF){v=typed(T,b,off,k);off+=k*T.BYTES_PER_ELEMENT}off+=(8-off%8)%8;return v};
      for(let i=0;i<n;i++){
        const k=dv.getUint32(off,true),flags=dv.getUint32(off+4,true),opacity=dv.getFloat64(off+8,true),blend=dv.getFloat64(off+16,true),d0=dv.getFloat64(off+24,true),d1=dv.getFloat64(off+32,true);off+=40;
        const a=meta.attachments[k],st=a.statics,slot=meta.slots[a.slot],dynamicArrays=(flags&2)!==0;
        const d={slot:slot.name,key:slot.keys[a.key],type:KINDS[a.kind],image:a.image,opacity};
        if(a.kind===2){
          d.positions=arr(Float32Array);d.depth=arr(Float32Array);const shade=a.shade?arr(Float32Array):undefined;d.depthRange=[d0,d1];
          let uv=st.uv,uv2,backUV=st.backUV,surface=st.surface,indices=st.indices,occlusion=st.occlusion;
          if(dynamicArrays){uv=arr(Float32Array);if(a.uv2)uv2=arr(Float32Array);if(a.backUV){backUV=arr(Float32Array);surface=arr(Float32Array)}indices=arr(Uint16Array);if(a.occlusion)occlusion=arr(Uint16Array)}
          d.uv=uv;d.indices=indices;if(occlusion)d.occlusionIndices=occlusion;
          if(a.backImage){d.backImage=a.backImage;d.backUV=backUV;d.surface=surface}
          if(shade)d.shade=shade;d.projected=true;
        }else{
          d.positions=arr(Float32Array);
          let uv=st.uv,uv2=st.uv2,indices=st.indices;
          if(dynamicArrays){uv=arr(Float32Array);if(a.uv2)uv2=arr(Float32Array);if(a.backUV){arr(Float32Array);arr(Float32Array)}indices=arr(Uint16Array);if(a.occlusion)arr(Uint16Array)}
          d.uv=uv;d.indices=indices;if(uv2)d.uv2=uv2;
          if(a.image2){d.image2=a.image2;d.blend=blend}
        }
        if(flags&1)d.dynamic=true;
        out[i]=d;
      }
      return out;
    }
  }
  // 跳过一项（只为先收集附件编号）
  function skip(dv,off,a){
    const flags=dv.getUint32(off+4,true);off+=40;
    const one=size=>{const k=dv.getUint32(off,true);off+=4;if(k!==0xFFFFFFFF)off+=k*size;off+=(8-off%8)%8};
    one(4);if(a.kind===2){one(4);if(a.shade)one(4)}
    if(flags&2){one(4);if(a.uv2)one(4);if(a.backUV){one(4);one(4)}one(2);if(a.occlusion)one(2)}
    return off;
  }

  // ---- 播放：一个 Rust 会话（Runtime + Player，或只有 Player） ----
  const dropSession=typeof FinalizationRegistry==='function'?new FinalizationRegistry(h=>{sessions.delete(h);try{X.nmw_session_drop(h)}catch{}}):null;
  class Session{
    constructor(owner,model,set,opts,onEvent,dateProvider,handle=0){
      need();if(!handle&&model.stale())model=new Model(model.pack);this.model=model;this.onEvent=onEvent;this.ver=1;this.seen=0;this.snap=null;this.cache={};
      this.clock=set?.参数绑定?.电子钟?(dateProvider||(()=>new Date())):null;
      this.set=set;this.setJSON=set==null?null:lightSet(set);
      const h=handle||X.nmw_session(model[HANDLE],...args(this.setJSON,toJSON(opts)));
      if(!h)throw Error(outText());
      this.h=h;sessions.set(h,new WeakRef(this));dropSession?.register(owner,h);
    }
    time(){if(this.clock){const d=this.clock()||new Date();X.nmw_set_hm(this.h,d.getHours()*60+d.getMinutes())}}
    // 调用返回后：作废快照；没带同步回调的构建在这里补发排着的事件；回调里抛的错这时再抛
    flush(){
      this.ver++;
      if(X.nmw_event_count(this.h)>0){X.nmw_events(this.h);const list=outJSON();for(const e of list)this.onEvent?.(e)}
      rethrow();
    }
    // JS 引擎按引用读动作集：脚本建好 Runtime 后改了动作集（比如加取消接续声明），下一次调用前同步过去
    syncSet(){if(this.set==null)return;const j=lightSet(this.set);if(j!==this.setJSON){this.setJSON=j;check(X.nmw_call(this.h,...args('setSet','['+j+']')))}}
    call(method,a=[]){
      this.syncSet();this.time();const rc=X.nmw_call(this.h,...args(method,toJSON(a)));
      const v=rc===0?outJSON():null,err=rc===0?null:outText();
      if(err!==null){deferredError=null;this.ver++;throw Error(err)}
      this.flush();return v;
    }
    // 只读调用：不作废内部字段快照
    read(method,a=[]){this.syncSet();this.time();check(X.nmw_call(this.h,...args(method,toJSON(a))));return outJSON()}
    frame(which){this.time();check(X.nmw_frame(this.h,which));const p=readPose(this.model);p.worldPosition=X.nmw_world(this.h);rethrow();return p}
    advance(ms,which){
      if(typeof ms!=='number')ms=Number(ms);
      this.time();const rc=X.nmw_advance(this.h,ms,which);
      if(rc!==0){const err=outText();deferredError=null;this.ver++;throw Error(err)}
      const p=readPose(this.model);p.worldPosition=X.nmw_world(this.h);this.flush();return p;
    }
    // 内部字段快照（每次调用后作废，读的时候再取）；对象身份照 JS：同一次播放 state 是同一个对象，intent / pending 换了才是新对象
    state(){
      if(this.seen===this.ver)return this.snap;
      X.nmw_state(this.h);const s=outJSON(),c=this.cache,meta=this.model[META];
      const st=s.p.state;let o=c.state;
      if(!o||c.serial!==st.serial){o={name:st.name,t:st.t,loop:st.loop,rate:st.rate,emitted:st.emitted,completed:st.completed};c.serial=st.serial;c.state=o}
      else Object.assign(o,{name:st.name,t:st.t,loop:st.loop,rate:st.rate,emitted:st.emitted,completed:st.completed});
      if(st.internal){
        let clip=st.internal.id?meta.clips.get(st.internal.id):null;
        if(!clip){const k=st.serial+":"+st.internal.ptr;if(c.briefKey!==k){c.briefKey=k;c.brief=st.internal.brief}clip=c.brief}   // 同一次播放同一个对象（地址会被复用，所以带上播放序号）
        o.internalClip=clip;
      }else delete o.internalClip;
      s.p.state=o;
      if(s.rt){
        const r=s.rt;
        if(r.intent){if(c.intentSerial!==r.intent.serial){c.intentSerial=r.intent.serial;c.intent={type:r.intent.type,...(r.intent.name!=null?{name:r.intent.name}:{})}}r.intent=c.intent}
        else{c.intentSerial=null;c.intent=null}
        if(r.pending!=null){if(c.pendingId!==r.pending){c.pendingId=r.pending;c.pending=function pending(){}}r.pending=c.pending}else{c.pendingId=null;r.pending=null}
        r.route=r.route.map(x=>{const q={clip:x.clip};if(x.internal)q.internal=x.internal;if(x.loop!=null)q.loop=x.loop;if(x.phase!=null)q.phase=x.phase;if(x.logical!=null)q.logical=x.logical;if(x.rate!=null)q.rate=x.rate;return q});
      }
      this.snap=s;this.seen=this.ver;return s;
    }
  }

  const SESSION=Symbol('会话');
  class Player{
    constructor(model,options={},session=null){
      this.model=model;this.options=options;this.clock=options.clock||(()=>root.performance?.now?.()??Date.now());
      const S=session||new Session(this,model,null,{initial:options.initial,expressionBehavior:options.expressionBehavior},e=>options.onEvent?.(e));
      Object.defineProperty(this,SESSION,{value:S});
      this.lastClock=this.clock();
    }
    get state(){return this[SESSION].state().p.state}
    get face(){return this[SESSION].state().p.face}
    get base(){return this[SESSION].state().p.base}
    set base(v){this[SESSION].call('p.setBase',[v])}
    get running(){return this[SESSION].state().p.running}
    set running(v){this[SESSION].call('p.setRunning',[!!v])}
    get sequence(){return this[SESSION].state().p.sequence}
    get stopRequested(){return this[SESSION].state().p.stopRequested}
    get faceElapsed(){return this[SESSION].state().p.faceElapsed}
    set faceElapsed(v){this[SESSION].call('p.setFaceElapsed',[v])}
    animation(){const s=this.state;return s.internalClip||this.model.pack.动画[s.name]}
    exportInternalClip(){return this[SESSION].read('p.exportInternalClip')}
    playInternal(name,clip){
      if(!String(name).startsWith('内部.')||!Number.isFinite(clip?.毫秒)||clip.毫秒<=0)throw Error('非法内部接续');
      this[SESSION].call('p.playInternal',[name,this.model.clipId(clip)]);this.lastClock=this.clock();return this.frame();
    }
    elapsed(){return this.state.t}
    directionSign(name=this.state.name){return name.startsWith('走.左.')?-1:1}
    worldPosition(){return this[SESSION].read('p.worldPosition')}
    play(name,options={}){
      if(options.time!==undefined&&!Number.isFinite(options.time))throw Error('初始时间必须为有限毫秒');
      this[SESSION].call('p.play',[name,options]);this.lastClock=this.clock();return this.frame();
    }
    pause(){this[SESSION].call('p.pause');this.lastClock=this.clock();return this.frame()}
    resume(){this[SESSION].call('p.resume');this.lastClock=this.clock();return this.frame()}
    seek(t){if(!Number.isFinite(t))throw Error('时间必须为有限毫秒');this[SESSION].call('p.seek',[t]);this.lastClock=this.clock();return this.frame()}
    setFace(config){
      if(!config||typeof config!=='object'||Array.isArray(config))throw Error('五官配置必须是对象');
      // 值是 undefined 的键：JS 引擎里等于去掉（JSON 传不过去，换成记号）
      const c={};for(const k of Object.keys(config))c[k]=config[k]===undefined?{'$删':true}:config[k];
      this[SESSION].call('p.setFace',[c]);return this.frame();
    }
    setRate(rate){this[SESSION].call('p.setRate',[rate]);return this.frame()}
    switchSegment(name,time=0){this[SESSION].call('p.switchSegment',[name,time]);return this.frame()}
    startWalk(options={}){return this[SESSION].call('p.startWalk',[options])}
    stopWalk(options={}){this[SESSION].call('p.stopWalk',[options]);return this.frame()}
    advance(delta){return this[SESSION].advance(delta,1)}
    advanceState(delta){this[SESSION].call('p.advanceState',[delta])}
    tick(now=this.clock()){
      if(!Number.isFinite(now))throw Error('时钟必须是有限毫秒');
      const delta=Math.max(0,now-this.lastClock);this.lastClock=now;const pose=this.advance(delta);this.lastClock=now;return pose;
    }
    faceAt(animation,time,elapsed=this.faceElapsed,internal=false){
      const name=this.model[META].packClips.get(animation);
      const id=name===undefined&&animation?this.model.clipId(animation):0;
      return this[SESSION].read('p.faceAt',[name??null,id,time,elapsed]);
    }
    frame(){return this[SESSION].frame(1)}
    status(){return this[SESSION].read('p.status')}
  }

  class Runtime{
    constructor(model,set,options={},session=null){
      this.model=model;this.set=set;this.options=options;
      const S=session||new Session(this,model,set,{walkCancel:options.walkCancel},e=>this.options.onEvent?.(e),options.dateProvider);
      Object.defineProperty(this,SESSION,{value:S});
      this.player=new Player(model,{...options,expressionBehavior:set.表情行为},S);
      const self=this;
      this.parameterState={set,dateProvider:options.dateProvider||(()=>new Date()),get values(){return self.parameters},update(p){self.setParameters(p)},overrides(clip){return S.read('overridesFor',[clip])}};
    }
    get catalog(){const v=new E.ActionCatalog(this.model.pack,this.set);Object.defineProperty(this,'catalog',{value:v});return v}
    get cancelSerial(){return this[SESSION].state().rt.cancelSerial}
    get activeCancel(){return this[SESSION].state().rt.activeCancel}
    get lastCancel(){return this[SESSION].state().rt.lastCancel}
    get route(){return this[SESSION].state().rt.route}
    get pending(){return this[SESSION].state().rt.pending}
    get pendingOwner(){return this[SESSION].state().rt.pendingOwner}
    get poseName(){return this[SESSION].state().rt.poseName}
    get phase(){return this[SESSION].state().rt.phase}
    get logical(){return this[SESSION].state().rt.logical}
    get intent(){return this[SESSION].state().rt.intent}
    get parameters(){return this[SESSION].state().rt.parameters}
    action(name,options={}){this[SESSION].call('action',[name,options]);return this.status()}
    pose(name,options={}){this[SESSION].call('pose',[name,options]);return this.status()}
    walk(options={}){return this[SESSION].call('walk',[options])}
    stop(){this[SESSION].call('stop');return this.status()}
    resetPose(name='候命',options={}){this[SESSION].call('resetPose',[name,options]);return this.status()}
    playClip(name,options={}){
      if(!Object.hasOwn(this.model.pack.动画,name))throw Error('动作段不存在：'+name);
      if(options.time!==undefined&&!Number.isFinite(options.time))throw Error('初始时间必须为有限毫秒');
      this[SESSION].call('playClip',[name,options]);return this.status();
    }
    seek(time){if(!Number.isFinite(time))throw Error('时间必须为有限毫秒');this[SESSION].call('seek',[time]);return this.status()}
    blendPose(name,duration){return this[SESSION].call('blendPose',[name,duration])}
    // 接入路线在 Rust 那边，这里拿到的是编号（只能交回 poseAfter / leadInIdle）
    quickLeadIn(blendMs,restRate,phase,logical){const id=this[SESSION].call('quickLeadIn',[blendMs,restRate,phase,logical]);return id==null?null:{接入路线:id}}
    leadInIdle(leadIn){this[SESSION].call('leadInIdle',[leadIn.接入路线]);return this.status()}
    poseAfter(name,leadIn,options={}){this[SESSION].call('poseAfter',[name,leadIn.接入路线,options]);return this.status()}
    reverseToIdle(){this[SESSION].call('reverseToIdle');return this.status()}
    supersedeCancel(){this[SESSION].call('supersedeCancel')}
    // 自己拼路线（宿主.js 探头用）：内部段是 JS 对象，先登记
    start(route){this[SESSION].call('start',[route.map(q=>({...q,internal:q.internal?this[SESSION].model.clipId(q.internal):undefined}))]);return this.status()}
    cancel(duration=160){
      if(!Number.isFinite(duration)||duration<=0)throw Error('退回时间须为有限正数');
      const r=this[SESSION].call('cancel',[duration]);return Object.assign(this.status(),r);
    }
    setFace(face){return this.player.setFace(face)}
    setParameters(parameters){
      if(!parameters||typeof parameters!=='object'||Array.isArray(parameters))throw Error('参数须为对象');
      this[SESSION].call('setParameters',[parameters]);return this.frame();
    }
    overrides(){return this[SESSION].read('overrides')}
    frame(){return this[SESSION].frame(0)}
    advance(ms){return this[SESSION].advance(ms,0)}
    pause(){this[SESSION].call('p.pause');return this.frame()}
    resume(){this[SESSION].call('p.resume');return this.frame()}
    constraints(){const S=this[SESSION];if(S.cache.consVer!==S.ver){S.cache.cons=S.read('constraints');S.cache.consVer=S.ver}return S.cache.cons}
    anchors(){return this[SESSION].read('anchors')}
    status(){return this[SESSION].read('status')}
  }

  // 帧缓存是 JS 引擎的优化层，Rust 引擎自己有（FrameEngine）；调试挂载传 frameCache 时照常逐帧求

  // ---- 宿主适配（installHost / HostEngine，宿主接口 1）：逻辑全在 Rust HostEngine（play/host.rs，和桌面同一份），
  // 这里只把 JS 宿主对象、环境（时钟 / 随机数）、画面接上。回调期间引擎正忙，回调里只能读状态，不能再下指令。
  const COMMANDS=['walk','stopWalk','feedback','react','turn','place','world','reset','edge','edgePeek','edgeGo','pasteCard','sit','sitGo','gestureGo','gestureDone','sitDone','lead','land','air','setEnabled','setInteraction'];
  const writeHostBuf=v=>{const b=enc.encode(JSON.stringify(v??null)),p=X.nmw_host_buf(b.length);new Uint8Array(X.memory.buffer).set(b,p);return b.length};
  class HostEngine{
    constructor(host,config,options={}){
      config=E.unpackHostConfig(config);
      this.environment=E.createDiagnosticEnvironmentAdapter?E.createDiagnosticEnvironmentAdapter(options.environment||{}):{now:()=>Date.now(),random:()=>Math.random(),...(options.environment||{})};
      this.host=host;this.config=config;this.options=options;this.set=config.动作集||E.inferActionSet(config.清单);
      this.messages=[];this.mount=null;this.canvas=null;this.renderer=null;this.raf=null;this.flushPending=false;this.localReason=null;
    }
    // ---- Rust 回过来 ----
    callback(op,a){
      const h=this.host,env=this.environment;
      switch(op){
        case 0:this.messages.push(a);h.发?.(a);return 0;
        case 1:h.放窗?.(a);return 0;
        case 2:return +h.窗位?.();
        case 3:h.放人?.(a);return 0;
        case 4:return +h.根位?.();
        case 5:return writeHostBuf(h.脚底根?.()??{x:0,y:0});
        case 6:return writeHostBuf([h.框宽??null,h.框高??null]);
        case 7:return writeHostBuf(h.快照?.()||{});
        case 8:return writeHostBuf(h.状态机配置??null);
        case 9:return h.减弱动态?.()?1:0;
        case 10:h.关呼吸?.();return 0;
        case 11:return this.displayDpr()/(root.devicePixelRatio??1);
        case 12:return this.displayDpr();
        case 13:return env.now?env.now():Date.now();
        case 14:return env.random?env.random():Math.random();
        case 15:return env.clock?env.clock():(root.performance?.now?.()??Date.now());
        case 16:case 17:case 18:return 0;   // 扶边坐钉画面：宿主页里挪画布，这里没有
        case 19:this.onFrame(a,a.pose?readPose(this.model):null);return 0;
        case 20:this.event(a);return 0;
      }
      return 0;
    }
    // 画面：外部渲染先发完整内部段，再发 native 帧描述；页面挂载直接用 WebGLRenderer 画
    onFrame(d,pose){
      if(this.config.外部渲染){
        if(d.clipData)this.host.发?.({type:'native',line:JSON.stringify({type:'clip',id:d.clip,clip:d.clipData})})
        this.host.发?.({type:'native',line:JSON.stringify({type:'frame',name:d.name,t:d.t,clip:d.clip,face:d.face,view:d.view})});return;
      }
      if(this.renderer&&pose){const start=root.performance?.now?.()??0,items=this.model.drawables(pose,d.view.onlySlot||null),r=this.renderer.render(items,d.view);this.metrics={...r,items:items.length,renderMs:(root.performance?.now?.()??0)-start}}
    }
    // 引擎内部事件（cue / loop / complete / walk / cancel）：给日志和对照包一层用，逻辑在 Rust
    event(e){}
    frame(pose){}
    displayDpr(){
      const mirror=this.host.镜,dpr=root.devicePixelRatio??1;let zoom;
      try{if(mirror?.getBoundingClientRect&&mirror.offsetWidth>0){const ratio=mirror.getBoundingClientRect().width/mirror.offsetWidth;if(Number.isFinite(ratio)&&ratio>0)zoom=ratio}}catch{}
      if(zoom===undefined){let css;try{css=mirror&&(root.getComputedStyle?root.getComputedStyle(mirror).zoom:mirror.style?.zoom)}catch{css=mirror?.style?.zoom}const value=parseFloat(css);zoom=Number.isFinite(value)&&value>0?value:1}
      return dpr*zoom;
    }
    // ---- 调 Rust ----
    get S(){if(!this[SESSION])throw Error('引擎还没装好');return this[SESSION]}
    after(){this.S.ver++;rethrow();this.schedule()}
    cmd(name,o){
      const S=this.S;S.syncSet();S.time();const rc=X.nmw_host_cmd(S.h,...args(name,toJSON(o??{})));
      const v=rc===0?outJSON():undefined,err=rc===0?null:outText();this.after();if(err!==null)throw Error(err);
      if(name!=="flush"&&name!=="interfaceState"&&name!=="listenBudgetState"&&!this.flushPending){
        this.flushPending=true;
        queueMicrotask(()=>{
          this.flushPending=false;
          if(!this.destroyed)this.cmd("flush");
        });
      }
      return v;
    }
    mountOp(op,a){const S=this.S;S.time();const rc=X.nmw_host_mount(S.h,...args(op,a===undefined?null:toJSON(a)));const err=rc===0?null:outText();this.after();if(err!==null)throw Error(err)}
    info(){const S=this.S;if(S.cache.hostVer!==S.ver){X.nmw_host_info(S.h);S.cache.host=outJSON();S.cache.hostVer=S.ver}return S.cache.host}
    schedule(){
      if(this.raf!==null||!this[SESSION]||!X.nmw_host_wants(this.S.h))return;
      const rq=root.requestAnimationFrame;if(typeof rq!=='function')return;
      this.raf=rq.call(root,now=>{this.raf=null;if(!this[SESSION]||this.info().destroyed)return;const S=this.S;S.time();X.nmw_host_tick(S.h,now);this.after()});
    }
    async install(){
      const h=this.host,doc=root.document;let canvas=null;
      if(doc?.createElement){canvas=doc.createElement('canvas');canvas.setAttribute?.('aria-hidden','true');if(canvas.style)Object.assign(canvas.style,{position:'absolute',left:'0',top:'0',pointerEvents:'none',zIndex:'1'});h.人物框?.appendChild?.(canvas)}
      this.canvas=canvas;
      try{
        const model=new Model(this.config.清单);this.model=model;
        if(!this.config.外部渲染&&canvas&&typeof canvas.getContext==='function'&&E.WebGLRenderer){
          const base=this.config.根,resolve=this.config.resolveImage||(base?(p=>new URL(p,new URL(base.endsWith('/')?base:base+'/',root.document?.baseURI)).href):null);
          if(resolve){this.renderer=new E.WebGLRenderer(canvas,{onError:e=>this.send({type:'engine',state:'failed',why:e.message})});
            await this.renderer.load(this.config.清单,p=>{if(!E.safeImage(p))throw Error('图片路径不属于包内PNG：'+p);return resolve(p)})}
        }
        const cfg='{"set":'+lightSet(this.set)+',"enabled":'+JSON.stringify(this.config.启用??null)+',"feedback":'+JSON.stringify(this.config.反馈表??null)+',"external":'+Boolean(this.config.外部渲染)+',"holdFrameMs":25}';
        installing=this;let handle;
        try{handle=X.nmw_host_new(model[HANDLE],...args(cfg))}finally{installing=null}
        if(!handle){const why=outText();rethrow();throw Error(why)}
        hosts.set(handle,new WeakRef(this));
        const S=new Session(this,model,this.set,null,null,null,handle);
        Object.defineProperty(this,SESSION,{value:S});
        const runtime=new Runtime(model,this.set,{},S),engine=this;
        this.mount={model,runtime,player:runtime.player,canvas,renderer:this.renderer,ready:null,get metrics(){return engine.metrics??null},
          get view(){return engine.info().mount.view},get loaded(){return engine.info().mount.loaded},get active(){return engine.info().mount.active},
          setView(v){const o={};for(const k of Object.keys(v||{}))o[k]=v[k]===undefined?null:v[k];engine.mountOp('setView',o);return this.status()},
          setFace(f){const o={};for(const k of Object.keys(f||{}))o[k]=f[k]===undefined?{'$删':true}:f[k];engine.mountOp('setFace',o);return this.status()},
          draw(){engine.mountOp('draw');return engine.metrics??null},async start(){engine.mountOp('start');return this},
          pause(){engine.mountOp('pause');return this.status()},step(ms){engine.mountOp('step',ms);return this.status()},advance(ms){engine.mountOp('advance',ms);return this.status()},
          status(){const m=engine.info().mount;return{loaded:m.loaded,active:m.active,destroyed:m.destroyed,error:m.failed,productionInterfaceInstalled:true,...runtime.status(),metrics:engine.metrics??null}},
          destroy(){engine.destroy()}};
        this.mount.ready=Promise.resolve(this.mount);
        this.onDisplayChange=()=>{try{if(!this.info().destroyed)this.mountOp('redraw')}catch{}};root.addEventListener?.('resize',this.onDisplayChange);
        rethrow();this.schedule();return this;
      }catch(e){canvas?.remove?.();this.renderer?.dispose?.();if(!this[SESSION])this.send({type:'engine',state:'failed',why:e.message});throw e}
    }
    send(message){this.messages.push(message);this.host.发?.(message)}
    // 美术 / 对照脚本会包这两个（照 宿主.js）：结果只在 JS 这边
    no(reason){this.localReason=reason;return false}
    safe(fn){if(this.destroyed)return this.no('引擎已销毁');try{return fn()}catch(e){return this.no(e.message||String(e))}}
    get reason(){return this[SESSION]?this.info().reason??null:this.localReason}
    set reason(v){this.localReason=v}
    get overlay(){return this.info().overlay}
    get ready(){return !!this[SESSION]&&this.info().ready}
    get destroyed(){return !!this[SESSION]&&this.info().destroyed}
    get capabilities(){return this.info().capabilities}
    get enabled(){return this.info().enabled}
    get snapshot(){return this.info().snapshot}
    get walking(){return this.info().walking}
    get edgeSide(){return this.info().edgeSide}
    get exitOverlay(){return this.info().exitOverlay}
    get rootPoint(){return this.info().rootPoint}
    gesture(o={},force=false){return this.cmd('gesture',{...o,__force:force===true})}
    interrupt(){return this.cmd('interrupt')}
    试动作(name){return this.cmd('tryAction',{name})}
    试姿势(name){return this.cmd('tryPose',{name:name??null})}
    状态变化(s={}){this.cmd('stateChanged',s)}
    接口状态(){return this.cmd('interfaceState')}
    倾听预算状态(){return this.cmd('listenBudgetState')}
    destroy(){
      if(!this[SESSION])return;
      try{this.cmd('destroy')}finally{root.removeEventListener?.('resize',this.onDisplayChange);this.canvas?.remove?.();this.renderer?.dispose?.()}
    }
  }
  for(const n of COMMANDS)HostEngine.prototype[n]=function(o={}){return this.cmd(n,o)};
  E.HostEngine=HostEngine;
  E.installHost=async(host,config,options)=>new HostEngine(host,config,options).install();

  // ---- 取消接续工具函数：要 Runtime 的那几个（plan / blend / blendCheck / physical / inputFace / constraints）走 Rust（play/cancel.rs，
  // 和 Runtime.cancel、桌面同一份）；纯比较的（equal / difference / visibleDifference / sourceOf / validatePolicies）还是 JS。
  // 引擎生成的内部段给简表对象，交回引擎（playInternal / start / sample）时认得出来
  if(E.CancelTransition){
    const JSCT=E.CancelTransition;
    const sessOf=rt=>{const S=rt?.[SESSION];if(!S)throw Error('取消接续工具要用本引擎的 Runtime');return S};
    const clipObj=(S,c)=>{if(!c)return c;const meta=S.model[META];let o=meta.clips.get(c.id);if(!o){o={...c.brief};meta.clips.set(c.id,o);meta.clipIds.set(o,c.id)}return o};
    const clipArg=(S,name,clip)=>!clip||S.model[META].loadAnims.get(name)===clip?0:S.model.clipId(clip);
    const ct=(rt,op,a,pose)=>{
      const S=sessOf(rt);S.syncSet();S.time();
      const p=pose?(pose[SRC]&&!pose[SRC].touched&&pose[SRC].model===S.model?new Uint8Array(pose[SRC].buf):encodePose(S.model,pose)):null;
      const rc=X.nmw_ct(S.h,...args(op,toJSON(a),p));
      if(rc<0)throw Error(outText());if(rc===2)return{pose:readPose(S.model)};return{json:outJSON(),S};
    };
    E.CancelTransition=Object.freeze({...JSCT,
      plan(rt,duration){const{json:v,S}=ct(rt,'plan',[duration]);if(!v.ok)return v;return{...v,clip:clipObj(S,v.clip),after:v.after.map(q=>{const o={clip:q.clip};if(q.internal)o.internal=clipObj(S,q.internal);if(q.loop!=null)o.loop=q.loop;if(q.phase!=null)o.phase=q.phase;if(q.logical!=null)o.logical=q.logical;if(q.rate!=null)o.rate=q.rate;return o})}},
      constraints(rt,name,clip){const S=sessOf(rt);return ct(rt,'constraints',[name,clipArg(S,name,clip)]).json},
      inputFace(rt,name,clip,t,elapsed){const S=sessOf(rt);return ct(rt,'inputFace',[name,clipArg(S,name,clip),t,elapsed??null]).json},
      physical(rt,name,clip,t,elapsed){const S=sessOf(rt);return ct(rt,'physical',[name,clipArg(S,name,clip),t,elapsed??null]).pose},
      blendCheck(rt,from,fromConstraints,targetName,targetT,at,who,order){const r=ct(rt,'blendCheck',[fromConstraints??{},targetName,targetT,at,0,who,!!order],from);return r.pose?{target:r.pose}:r.json},
      blend(rt,from,fromConstraints,targetName,targetT,at,T,who,order){const r=ct(rt,'blend',[fromConstraints??{},targetName,targetT,at,T,who,!!order],from);return r.json.clip?{clip:clipObj(r.S,r.json.clip)}:r.json},
    });
  }
  E.Model=Model;E.Player=Player;E.Runtime=Runtime;E.引擎='rust-wasm';
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
