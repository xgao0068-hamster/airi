/* 显式调试挂载：只在调用工厂后创建画布播放器，不接管现役宿主入口。 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{};
  class DebugMount{
    constructor(options={}){
      if(!options.canvas)throw Error('挂载需要明确传入画布');
      if(!options.pack)throw Error('挂载需要传入已读取的骨骼清单');
      this.options=options;this.view={...(options.view||{})};this.destroyed=false;this.loaded=false;this.active=false;this.wantPlaying=false;this.failed=null;this.lastTime=null;this.frameHandle=null;this.metrics=null;
      this.requestFrame=options.requestFrame||(typeof root.requestAnimationFrame==='function'?root.requestAnimationFrame.bind(root):null);
      this.cancelFrame=options.cancelFrame||(typeof root.cancelAnimationFrame==='function'?root.cancelAnimationFrame.bind(root):null);
      const resolve=options.resolveImage||this.makeResolver(options.baseURL);
      if(typeof resolve!=='function')throw Error('resolveImage必须是函数');
      this.model=new E.Model(options.pack);
      const playback={clock:options.clock,onEvent:event=>options.onEvent?.(event)};
      this.runtime=options.actionSet?new E.Runtime(this.model,options.actionSet,playback):null;
      this.player=this.runtime?.player||new E.Player(this.model,playback);
      this.player.running=false;
      // 帧缓存（控制11-11）：只有正式宿主传 frameCache 才开；调试挂载、美术检查照旧逐帧求 Pose
      this.cache=options.frameCache&&this.runtime&&E.FrameCache?new E.FrameCache(this.model,options.actionSet,options.frameCache):null;
      // 外部渲染（迁移计划 M4a，控制11-11）：画面交给原生渲染器，这里不建 WebGL、不加载图，每帧只组帧描述交给 options.externalRender
      this.external=typeof options.externalRender==='function'?options.externalRender:null;
      if(this.external){
        this.renderer=null;this.cache=null;this.clipIds=new WeakMap();this.clipSeq=0;this.packClips=new Map(Object.entries(options.pack.动画).map(([n,c])=>[c,n]));this.lastRect='';
        this.ready=Promise.resolve().then(()=>{if(this.destroyed)throw Error('装载期间挂载已销毁');this.loaded=true;this.draw();options.onReady?.({images:0,format:options.pack.格式,version:options.pack.版本,external:true});return this}).catch(error=>{this.fail(error);throw error});
        if(options.autoplay===true)this.start().catch(()=>{});
        return;
      }
      this.renderer=new E.WebGLRenderer(options.canvas,{onContext:state=>{this.lastTime=null;options.onContext?.(state)},onError:error=>this.fail(error)});
      this.ready=this.renderer.load(options.pack,path=>{if(!E.safeImage(path))throw Error('图片路径不属于包内PNG：'+path);return resolve(path)}).then(count=>{
        if(this.destroyed)throw Error('图片加载完成前挂载已销毁');
        this.loaded=true;this.draw();options.onReady?.({images:count,format:options.pack.格式,version:options.pack.版本});return this;
      }).catch(error=>{this.fail(error);throw error});
      if(options.autoplay===true)this.start().catch(()=>{});
    }
    makeResolver(baseURL){
      if(typeof baseURL!=='string'||!baseURL.length)throw Error('需要图片根目录baseURL或resolveImage函数');
      const base=new URL(baseURL.endsWith('/')?baseURL:baseURL+'/',root.document?.baseURI);
      return path=>new URL(path,base).href;
    }
    ensure(){if(this.destroyed)throw Error('挂载已销毁');if(this.failed)throw this.failed}
    fail(error){if(this.failed)return;this.failed=error instanceof Error?error:Error(String(error));this.wantPlaying=false;this.stopFrame();this.player?.pause();this.options.onError?.(this.failed)}
    stopFrame(){this.active=false;this.lastTime=null;if(this.frameHandle!==null&&this.cancelFrame)this.cancelFrame(this.frameHandle);this.frameHandle=null}
    async start(){
      this.ensure();this.wantPlaying=true;await this.ready;this.ensure();if(!this.wantPlaying||this.active)return this;
      if(!this.requestFrame||!this.cancelFrame)throw Error('自动播放需要requestAnimationFrame和cancelAnimationFrame');
      this.player.resume();this.active=true;this.lastTime=null;this.frameHandle=this.requestFrame(time=>this.tick(time));return this;
    }
    // 控制11-11性能优化：只在「停住循环」（呼吸这类）时降帧——没有排队段、没有待办、没有取消过渡、不在走、当前段循环——
    // 两次绘制至少间隔 options.holdFrameMs 毫秒（调试挂载默认0=不降帧、每个RAF都推进；正式宿主 installHost 传25，60赫兹屏约30帧/秒）。
    // 跳过的那一帧不推进时间，下一帧按实际经过的时间推进，任一时刻的画面不变；动作、走路、换姿势、换脸（setFace 直接重绘）都照常每帧画。
    holding(){
      const r=this.runtime,p=this.player;
      if(p.sequence||!p.state?.loop)return false;
      if(r)return r.phase==='停住'&&!r.route?.length&&!r.pending&&!r.activeCancel;
      return /\.停住$/.test(p.state.name||'');
    }
    tick(now){
      this.frameHandle=null;if(!this.active||this.destroyed)return;
      const gap=this.options.holdFrameMs??0;
      if(gap>0&&this.lastTime!==null&&Number.isFinite(now)&&now-this.lastTime<gap&&!this.renderer?.lost&&this.holding()){this.frameHandle=this.requestFrame(time=>this.tick(time));return}
      try{
        if(!Number.isFinite(now))throw Error('动画时钟必须是有限毫秒');
        if(this.renderer?.lost){this.lastTime=null}
        else{const delta=this.lastTime===null?0:Math.max(0,now-this.lastTime);this.lastTime=now;if(this.cache||this.external){this.player.advanceState(delta);this.draw()}else this.draw((this.runtime||this.player).advance(delta))}
        if(this.active&&this.player.running)this.frameHandle=this.requestFrame(time=>this.tick(time));else this.stopFrame();
      }catch(error){this.fail(error)}
    }
    pause(){this.ensure();this.wantPlaying=false;this.stopFrame();this.player.pause();if(this.loaded)this.draw();return this.status()}
    async play(name,options={}){
      this.ensure();await this.ready;this.ensure();if(this.runtime)this.runtime.playClip(name,options);else this.player.play(name,options);this.lastTime=null;
      if(options.paused===true){this.wantPlaying=false;this.stopFrame();this.draw()}else await this.start();
      return this.status();
    }
    seek(milliseconds){this.ensure();if(this.runtime)this.runtime.seek(milliseconds);else this.player.seek(milliseconds);this.wantPlaying=false;this.stopFrame();if(this.loaded)this.draw();return this.status()}
    setFace(face){this.ensure();this.player.setFace(face);if(this.loaded)this.draw();return this.status()}
    setView(view){this.ensure();this.view={...this.view,...view};if(this.loaded)this.draw();return this.status()}
    async walk(options={}){this.ensure();await this.ready;this.ensure();const result=this.runtime?this.runtime.walk(options):this.player.startWalk(options);if(result.ok){this.lastTime=null;await this.start()}return{...result,status:this.status()}}
    async action(name,options={}){this.ensure();await this.ready;this.ensure();if(!this.runtime)throw Error('此挂载没有动作集');this.runtime.action(name,options);await this.start();return this.status()}
    async pose(name){this.ensure();await this.ready;this.ensure();if(!this.runtime)throw Error('此挂载没有动作集');this.runtime.pose(name);await this.start();return this.status()}
    async resetPose(name='候命',options={}){this.ensure();await this.ready;this.ensure();if(!this.runtime)throw Error('此挂载没有动作集');this.runtime.resetPose(name,options);this.lastTime=null;if(options.paused===true){this.wantPlaying=false;this.stopFrame();this.draw()}else await this.start();return this.status()}
    setParameters(parameters){this.ensure();if(!this.runtime)throw Error('此挂载没有动作集');this.runtime.setParameters(parameters);if(this.loaded)this.draw();return this.status()}
    stopWalk(){this.ensure();this.player.stopWalk();return this.status()}
    step(milliseconds){this.ensure();this.stopFrame();this.wantPlaying=false;this.player.running=true;const pose=(this.runtime||this.player).advance(milliseconds);this.player.pause();if(this.loaded)this.draw(pose);return this.status()}
    draw(pose){
      if(!this.loaded||this.destroyed)return null;
      if(this.external)return this.drawExternal();
      let cached=null;
      if(pose===undefined){cached=this.cache&&!this.view.onlySlot?this.cache.frame(this.runtime):null;pose=cached?{worldPosition:cached.worldPosition,cached:true}:(this.runtime||this.player).frame()}
      const v=this.view,view=this.viewOf(pose);
      const items=cached?cached.items:this.model.drawables(pose,v.onlySlot||null),start=typeof performance==='object'?performance.now():0;
      const rendered=this.renderer.render(items,view);
      this.metrics={...rendered,items:items.length,...(this.cache?{frameCache:this.cache.stats()}:{}),renderMs:typeof performance==='object'?performance.now()-start:null};
      // status 按需算（第一次读时算一次；宿主的 onFrame 不读它，原来每帧白求一次Pose）
      if(this.options.onFrame){const player=this.player;let status;this.options.onFrame({pose,get status(){return status??=player.status()},metrics:this.metrics})}return this.metrics;
    }
    viewOf(pose){
      const v=this.view,z=v.zoom??1,width=v.width??110*z,height=v.height??138*z,density=this.model.pack.每点像素;
      const move=v.applyWorld?pose.worldPosition/density*z:0;
      // 可选宿主显示密度在每次绘制前求值，不缓存到view，也不改变CSS或几何zoom。
      let physicalDpr;
      if(this.options.resolveDpr!==undefined){
        try{if(typeof this.options.resolveDpr!=='function')throw Error('resolveDpr必须是函数');physicalDpr=this.options.resolveDpr();if(!Number.isFinite(physicalDpr)||physicalDpr<=0)throw Error('resolveDpr必须返回有限正DPR')}
        catch(error){this.fail(error);throw this.failed}
      }
      const view={...v,...this.runtime?.constraints(),width,height,zoom:z,density,rootX:(v.rootX??width/2)+move,rootY:v.rootY??height,...(this.options.resolveDpr!==undefined?{dpr:physicalDpr}:{})};
      if(view.裁切){view.clip=view.裁切;delete view.裁切}
      return view;
    }
    // 外部渲染：组这一帧的描述（段、时间、五官配置、内部段 id、视图），不求 Pose。五官配置和 Runtime.frame / Player.frame 求 Pose 时用的完全一样
    drawExternal(){
      const p=this.player,s=p.state,a=p.animation(),rt=this.runtime;
      let face=p.faceAt(a,s.t,p.faceElapsed,!!s.internalClip);
      const dynamic=rt?rt.overrides():{};
      if(Object.keys(dynamic).length)face={...face,slotOverrides:{...(face.slotOverrides||{}),...dynamic}};
      const pose={worldPosition:p.worldPosition(),external:true},view=this.viewOf(pose);
      const c=this.options.canvas,w=Math.round(view.width*100)/100+'px',h=Math.round(view.height*100)/100+'px';
      if(c?.style){if(c.style.width!==w)c.style.width=w;if(c.style.height!==h)c.style.height=h}
      let rect=null;if(c?.getBoundingClientRect){const r=c.getBoundingClientRect(),k=[r.left,r.top,r.width,r.height].map(x=>Math.round(x*100)/100).join(',');if(k!==this.lastRect){this.lastRect=k;rect=[r.left,r.top,r.width,r.height]}}
      const frame={type:'frame',name:s.name,t:Math.min(s.t,a.毫秒),clip:s.internalClip?this.externalClip(s.internalClip):null,face,view,...(rect?{rect}:{})},key=JSON.stringify(frame);
      if(key!==this.lastFrameKey){this.lastFrameKey=key;this.external(frame)} // 和上一帧一模一样（停在段尾的姿势）就不发：渲染器照旧显示上一帧（11-11 迁移中尽量优化）
      this.metrics={external:true,items:0,renderMs:0};
      if(this.options.onFrame){const player=this.player;let status;this.options.onFrame({pose,get status(){return status??=player.status()},metrics:this.metrics})}return this.metrics;
    }
    externalClip(clip){
      let id=this.clipIds.get(clip);if(id)return id;
      id='c'+(++this.clipSeq);this.clipIds.set(clip,id);this.external({type:'clip',id,clip:this.serializeClip(clip,new Set())});return id;
    }
    // 包里的段写成 {$ref:段名}；类型数组写成 {$typed,data}；非有限数写成 {$num}；其余原样展开（运行时生成的内部段可以嵌套）
    serializeClip(v,seen){
      if(v===null||typeof v!=='object'){if(typeof v==='number'&&!Number.isFinite(v))return{'$num':String(v)};return v}
      const name=this.packClips.get(v);if(name!==undefined)return{'$ref':name};
      if(ArrayBuffer.isView(v))return{'$typed':v.constructor.name,data:Array.from(v)};
      if(seen.has(v))throw Error('内部段有环，不能交给外部渲染');seen.add(v);
      const out=Array.isArray(v)?v.map(x=>this.serializeClip(x,seen)):Object.fromEntries(Object.keys(v).map(k=>[k,this.serializeClip(v[k],seen)]));
      seen.delete(v);return out;
    }
    status(){return{loaded:this.loaded,active:this.active,destroyed:this.destroyed,error:this.failed?.message||null,productionInterfaceInstalled:false,...(this.runtime||this.player).status(),metrics:this.metrics}}
    destroy(){if(this.destroyed)return;this.wantPlaying=false;this.stopFrame();this.player.pause();this.renderer?.dispose();this.destroyed=true}
  }
  E.DebugMount=DebugMount;E.createDebug=options=>new DebugMount(options);
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
