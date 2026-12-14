/* 一个 WebGL 画布按同一插槽次序绘制刚体及网格；不播放整帧PNG。 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{};
  class WebGLRenderer{
    constructor(canvas,options={}){
      this.canvas=canvas;this.options=options;this.twgl=root.twgl;if(!this.twgl)throw Error('请先加载本地TWGL依赖');this.textures=new Map();this.textureMeta=new Map();this.textureBytes=0;this.peakTextureBytes=0;this.textureClock=0;this.textureBudget=options.textureBudgetBytes??64*1024*1024;if(!Number.isFinite(this.textureBudget)||this.textureBudget<=0)throw Error('纹理缓存预算须为有限正字节数');this.images=new Map();this.lost=false;this.disposed=false;
      this.gl=canvas.getContext('webgl',{alpha:true,premultipliedAlpha:true,antialias:true,depth:true,stencil:true,preserveDrawingBuffer:false});
      if(!this.gl)throw Error('此页面无法建立WebGL上下文；不会退回逐帧整图');
      this.onLost=e=>{e.preventDefault();this.lost=true;options.onContext?.('lost')};
      this.onRestored=()=>{if(this.disposed)return;try{const resident=[...this.textures.keys()];this.init();this.textures.clear();this.textureMeta.clear();this.textureBytes=0;for(const path of resident)if(this.images.has(path))this.upload(path,this.images.get(path));this.lost=false;options.onContext?.('restored')}catch(e){options.onError?.(e)}};
      canvas.addEventListener('webglcontextlost',this.onLost);canvas.addEventListener('webglcontextrestored',this.onRestored);try{this.init()}catch(e){canvas.removeEventListener('webglcontextlost',this.onLost);canvas.removeEventListener('webglcontextrestored',this.onRestored);throw e}
    }
    init(){const gl=this.gl,t=this.twgl;this.projectedSaved=null;this.stencilReady=null; // 投影蒙皮要恢复的深度/stencil状态：上下文（重）建后读一次（控制11-11性能优化）
      const vs='attribute vec2 aPosition;attribute vec2 aUV;uniform vec2 uViewport;uniform vec2 uRoot;uniform float uScale;varying vec2 vUV;varying vec2 vWorld;void main(){vec2 p=aPosition*uScale+uRoot;gl_Position=vec4(p.x/uViewport.x*2.0-1.0,1.0-p.y/uViewport.y*2.0,0.0,1.0);vUV=aUV;vWorld=aPosition;}';
      const fs='precision highp float;uniform sampler2D uImage;uniform float uAlpha;uniform vec4 uClip;varying vec2 vUV;varying vec2 vWorld;void main(){if(vWorld.x<uClip.x||vWorld.y<uClip.y||vWorld.x>uClip.z||vWorld.y>uClip.w)discard;gl_FragColor=texture2D(uImage,vUV)*uAlpha;}';
      let failure='';this.info=t.createProgramInfo(gl,[vs,fs],msg=>{failure+=msg});
      if(!this.info)throw Error('WebGL着色器建立失败：'+failure);this.program=this.info.program;this.mixInfo=null;this.projectedInfos=new Map();this.buffers=new E.GeometryBuffers(gl,t);this.occlusionBuffers=new E.GeometryBuffers(gl,t);this.geometry=this.buffers.items;
      gl.disable(gl.DEPTH_TEST);gl.disable(gl.CULL_FACE);gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL,true);gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL,false);
    }
    blendProgram(){
      if(this.mixInfo)return this.mixInfo;
      const vs='attribute vec2 aPosition;attribute vec2 aUV;attribute vec2 aUV2;uniform vec2 uViewport;uniform vec2 uRoot;uniform float uScale;varying vec2 vUV;varying vec2 vUV2;varying vec2 vWorld;void main(){vec2 p=aPosition*uScale+uRoot;gl_Position=vec4(p.x/uViewport.x*2.0-1.0,1.0-p.y/uViewport.y*2.0,0.0,1.0);vUV=aUV;vUV2=aUV2;vWorld=aPosition;}';
      const fs='precision highp float;uniform sampler2D uImage;uniform sampler2D uImage2;uniform float uBlend;uniform float uAlpha;uniform vec4 uClip;varying vec2 vUV;varying vec2 vUV2;varying vec2 vWorld;void main(){if(vWorld.x<uClip.x||vWorld.y<uClip.y||vWorld.x>uClip.z||vWorld.y>uClip.w)discard;gl_FragColor=mix(texture2D(uImage,vUV),texture2D(uImage2,vUV2),uBlend)*uAlpha;}';
      let failure='';const info=this.twgl.createProgramInfo(this.gl,[vs,fs],m=>failure+=m);if(!info)throw Error('形变材质着色器建立失败：'+failure);this.mixInfo=info;return info;
    }
    projectedProgram(dual,shaded=false){
      const key=(dual?'dual':'single')+(shaded?'-shaded':'');if(this.projectedInfos.has(key))return this.projectedInfos.get(key);
      const vary=(dual?'attribute vec2 aBackUV;attribute float aSurface;varying vec2 vBackUV;varying float vSurface;':'')+(shaded?'attribute float aShade;varying float vShade;':'');
      const vs='attribute vec2 aPosition;attribute vec2 aUV;attribute float aDepth;uniform vec2 uViewport;uniform vec2 uRoot;uniform float uScale;uniform vec2 uDepthRange;varying vec2 vUV;varying vec2 vWorld;'+vary+'void main(){vec2 p=aPosition*uScale+uRoot;float z=-(aDepth-uDepthRange.x)/max(uDepthRange.y-uDepthRange.x,0.00000001)*1.8+0.9;gl_Position=vec4(p.x/uViewport.x*2.0-1.0,1.0-p.y/uViewport.y*2.0,z,1.0);vUV=aUV;vWorld=aPosition;'+(dual?'vBackUV=aBackUV;vSurface=aSurface;':'')+(shaded?'vShade=aShade;':'')+'}';
      // PNG按sRGB、预乘上传。仅着色路径在线性光空间乘亮度，alpha不参与照明。
      const lighting=shaded?'varying float vShade;float linearChannel(float c){return c<=0.04045?c/12.92:pow((c+0.055)/1.055,2.4);}float srgbChannel(float c){return c<=0.0031308?12.92*c:1.055*pow(c,1.0/2.4)-0.055;}vec3 light(vec3 c,float a){vec3 s=clamp(c/a,0.0,1.0);vec3 l=vec3(linearChannel(s.r),linearChannel(s.g),linearChannel(s.b))*clamp(vShade,0.0,1.0);return vec3(srgbChannel(l.r),srgbChannel(l.g),srgbChannel(l.b))*a;}':'';
      const fs='precision highp float;uniform sampler2D uImage;uniform float uAlpha;uniform vec4 uClip;varying vec2 vUV;varying vec2 vWorld;'+(dual?'uniform sampler2D uBackImage;varying vec2 vBackUV;varying float vSurface;':'')+lighting+'void main(){if(vWorld.x<uClip.x||vWorld.y<uClip.y||vWorld.x>uClip.z||vWorld.y>uClip.w)discard;vec4 color=texture2D(uImage,vUV);'+(dual?'if(vSurface>0.5)color=texture2D(uBackImage,vBackUV);':'')+'if(color.a<0.0039215687)discard;'+(shaded?'color.rgb=light(color.rgb,color.a);':'')+'gl_FragColor=color*uAlpha;}';
      let failure='';const info=this.twgl.createProgramInfo(this.gl,[vs,fs],m=>failure+=m);if(!info)throw Error('投影蒙皮着色器建立失败：'+failure);this.projectedInfos.set(key,info);return info;
    }
    drawProjected(program,info,occlusionInfo=null){
      const gl=this.gl;
      if(this.stencilReady===null)this.stencilReady=!!gl.getParameter&&gl.getParameter(gl.STENCIL_BITS)>0;
      if(!this.stencilReady)throw Error('投影蒙皮需要可用的stencil缓冲；不会回退为重复混色');
      const stencilFace=back=>({
        mask:gl.getParameter(back?gl.STENCIL_BACK_WRITEMASK:gl.STENCIL_WRITEMASK),
        func:gl.getParameter(back?gl.STENCIL_BACK_FUNC:gl.STENCIL_FUNC),ref:gl.getParameter(back?gl.STENCIL_BACK_REF:gl.STENCIL_REF),valueMask:gl.getParameter(back?gl.STENCIL_BACK_VALUE_MASK:gl.STENCIL_VALUE_MASK),
        fail:gl.getParameter(back?gl.STENCIL_BACK_FAIL:gl.STENCIL_FAIL),depthFail:gl.getParameter(back?gl.STENCIL_BACK_PASS_DEPTH_FAIL:gl.STENCIL_PASS_DEPTH_FAIL),pass:gl.getParameter(back?gl.STENCIL_BACK_PASS_DEPTH_PASS:gl.STENCIL_PASS_DEPTH_PASS)
      });
      // 这个上下文只有本渲染器用，深度/stencil/颜色掩码只在下面改、finally里原样恢复，所以每次要存的都一样：读一次缓存（原来每次绘制约20次getParameter，WebKit里每次都等GPU）
      const saved=this.projectedSaved||(this.projectedSaved={test:gl.isEnabled(gl.DEPTH_TEST),mask:gl.getParameter(gl.DEPTH_WRITEMASK),func:gl.getParameter(gl.DEPTH_FUNC),clear:gl.getParameter(gl.DEPTH_CLEAR_VALUE),color:gl.getParameter(gl.COLOR_WRITEMASK),stencil:gl.isEnabled(gl.STENCIL_TEST),stencilClear:gl.getParameter(gl.STENCIL_CLEAR_VALUE),front:stencilFace(false),back:stencilFace(true)});
      const restoreFace=(face,s)=>{gl.stencilMaskSeparate(face,s.mask);gl.stencilFuncSeparate(face,s.func,s.ref,s.valueMask);gl.stencilOpSeparate(face,s.fail,s.depthFail,s.pass)};
      try{
        gl.enable(gl.DEPTH_TEST);gl.depthMask(true);gl.depthFunc(gl.LEQUAL);gl.clearDepth(1);gl.stencilMask(0xff);gl.clearStencil(0);gl.clear(gl.DEPTH_BUFFER_BIT|gl.STENCIL_BUFFER_BIT);
        // 预通道只确定最近深度；颜色通道以stencil保证同深度重叠也只混合一次。
        gl.disable(gl.STENCIL_TEST);gl.stencilMask(0);gl.colorMask(false,false,false,false);
        if(occlusionInfo)this.twgl.setBuffersAndAttributes(gl,program,occlusionInfo);
        this.twgl.drawBufferInfo(gl,occlusionInfo||info,gl.TRIANGLES);
        if(occlusionInfo)this.twgl.setBuffersAndAttributes(gl,program,info);
        gl.enable(gl.STENCIL_TEST);gl.stencilMask(0xff);gl.stencilFunc(gl.EQUAL,0,0xff);gl.stencilOp(gl.KEEP,gl.KEEP,gl.INCR);
        gl.colorMask(...saved.color);gl.depthMask(false);this.twgl.drawBufferInfo(gl,info,gl.TRIANGLES);
      }finally{
        gl.colorMask(...saved.color);gl.depthMask(saved.mask);gl.depthFunc(saved.func);gl.clearDepth(saved.clear);if(saved.test)gl.enable(gl.DEPTH_TEST);else gl.disable(gl.DEPTH_TEST);
        restoreFace(gl.FRONT,saved.front);restoreFace(gl.BACK,saved.back);gl.clearStencil(saved.stencilClear);if(saved.stencil)gl.enable(gl.STENCIL_TEST);else gl.disable(gl.STENCIL_TEST);
      }
    }
    upload(path,image){
      if(this.disposed)throw Error('渲染器已销毁');const gl=this.gl,t=gl.createTexture(),old=this.textures.get(path);if(!t)throw Error('无法分配PNG纹理：'+path);
      try{gl.bindTexture(gl.TEXTURE_2D,t);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,image);const error=gl.getError?.();if(error)throw Error('WebGL纹理上传错误 '+error+'：'+path)}catch(e){gl.deleteTexture(t);throw e}
      if(old){gl.deleteTexture(old);this.textureBytes-=this.textureMeta.get(path)?.bytes||0}
      const bytes=(image.naturalWidth||image.width||0)*(image.naturalHeight||image.height||0)*4;this.textures.set(path,t);this.textureMeta.set(path,{bytes,used:++this.textureClock});this.textureBytes+=bytes;this.peakTextureBytes=Math.max(this.peakTextureBytes,this.textureBytes);
    }
    residentTexture(path){
      if(!this.textures.has(path)){const image=this.images.get(path);if(!image)throw Error('PNG尚未预载：'+path);this.upload(path,image)}
      this.textureMeta.get(path).used=++this.textureClock;return this.textures.get(path);
    }
    trimTextures(active){
      const unused=[...this.textureMeta].filter(([p])=>!active.has(p)).sort((a,b)=>a[1].used-b[1].used);
      for(const[p,m]of unused){if(this.textureBytes<=this.textureBudget)break;this.gl.deleteTexture(this.textures.get(p));this.textures.delete(p);this.textureMeta.delete(p);this.textureBytes-=m.bytes}
    }
    async load(pack,resolve){const paths=E.imageReferences(pack);
      const loaded=await Promise.all(paths.map(path=>new Promise((yes,no)=>{const image=new Image();image.onload=async()=>{try{if(typeof image.decode==='function')await image.decode();if(!image.naturalWidth||!image.naturalHeight)throw Error('PNG尺寸为零');yes([path,image])}catch(e){no(Error('PNG解码失败：'+path+' '+e.message))}};image.onerror=()=>no(Error('PNG加载失败：'+path));image.src=resolve(path)})));
      if(this.disposed)throw Error('加载期间渲染器已销毁');for(const[path,image]of loaded)this.images.set(path,image);return loaded.length;
    }
    render(items,view={}){
      if(this.disposed)throw Error('渲染器已销毁');if(this.lost)return{contextLost:true,drawCalls:0};
      const gl=this.gl,width=view.width??110,height=view.height??138,dpr=view.dpr??root.devicePixelRatio??1;
      if(![width,height,dpr,view.density].every(x=>Number.isFinite(x)&&x>0))throw Error('渲染尺寸、密度必须是正数');
      const started=performance.now();
      const w=Math.max(1,Math.round(width*dpr)),h=Math.max(1,Math.round(height*dpr));if(this.canvas.width!==w)this.canvas.width=w;if(this.canvas.height!==h)this.canvas.height=h;if(this.canvas.style){const cw=width+'px',ch=height+'px';if(this.canvas.style.width!==cw)this.canvas.style.width=cw;if(this.canvas.style.height!==ch)this.canvas.style.height=ch}gl.viewport(0,0,w,h);
      const bg=view.background??[0,0,0,0];gl.clearColor(...bg);gl.clear(gl.COLOR_BUFFER_BIT);gl.useProgram(this.program);
      const c=view.clip||{},common={uViewport:[w,h],uRoot:[(view.rootX??width/2)*dpr,(view.rootY??height)*dpr],uScale:(view.zoom??1)*dpr/view.density,uClip:[c.left??-10000,c.top??-10000,c.right??10000,c.bottom??10000]};this.twgl.setUniforms(this.info,common);
      let triangles=0,drawCalls=0,mixedDrawCalls=0,projectedDrawCalls=0,current=this.info;
      const active=new Set(items.flatMap(x=>x.backImage?[x.image,x.backImage]:x.image2?[x.image,x.image2]:[x.image]));
      for(const item of items){
        if(item.projected){
          const seen=E.ProjectedSkin?.checked,ranges=E.ProjectedSkin?.checkedRanges;
          if(!(item.depth instanceof Float32Array)||item.depth.length!==item.positions.length/2||!(seen?.has(item.depth)||item.depth.every(Number.isFinite))||!Array.isArray(item.depthRange)||item.depthRange.length!==2||!item.depthRange.every(Number.isFinite)||item.depthRange[0]>item.depthRange[1]||item.image2)throw Error('投影蒙皮缺合法深度：'+item.slot);
          const dual=!!item.backImage;if(dual&&(!item.backUV||item.backUV.length!==item.uv.length||!item.surface||item.surface.length!==item.depth.length))throw Error('投影蒙皮缺双面材质属性：'+item.slot);
          const shaded=item.shade!==undefined;if(shaded&&(!(item.shade instanceof Float32Array)||item.shade.length!==item.depth.length||!(seen?.has(item.shade)||item.shade.every(x=>Number.isFinite(x)&&x>=0&&x<=1))))throw Error('投影着色缺合法逐顶点亮度：'+item.slot);
          if(item.occlusionIndices!==undefined&&(!(item.occlusionIndices instanceof Uint16Array)||!item.occlusionIndices.length||item.occlusionIndices.length%3||!(ranges?.get(item.occlusionIndices)===item.depth.length||item.occlusionIndices.every(i=>i<item.depth.length))))throw Error('投影分层缺合法完整遮挡索引：'+item.slot);
          const program=this.projectedProgram(dual,shaded);if(program!==current){gl.useProgram(program.program);this.twgl.setUniforms(program,common);current=program;}
          const texture=this.residentTexture(item.image),back=dual?this.residentTexture(item.backImage):null,info=this.buffers.get(item);
          const occlusionInfo=item.occlusionIndices?this.occlusionBuffers.get({...item,indices:item.occlusionIndices}):null;
          this.twgl.setBuffersAndAttributes(gl,program,info);this.twgl.setUniforms(program,{uImage:texture,uAlpha:item.opacity*(view.opacity??1),uDepthRange:item.depthRange,...(dual?{uBackImage:back}:{})});this.drawProjected(program,info,occlusionInfo);
          triangles+=(item.indices.length+(item.occlusionIndices||item.indices).length)/3;drawCalls+=2;projectedDrawCalls+=2;continue;
        }
        const mixed=!!item.image2;if(mixed&&(!item.uv2||item.uv2.length!==item.uv.length||!Number.isFinite(item.blend)||item.blend<0||item.blend>1))throw Error('形变绘制缺目标UV或合法权重：'+item.slot);
        const program=mixed?this.blendProgram():this.info;if(program!==current){gl.useProgram(program.program);this.twgl.setUniforms(program,common);current=program;}
        const texture=this.residentTexture(item.image),texture2=mixed?this.residentTexture(item.image2):null;
        const info=this.buffers.get(item);
        this.twgl.setBuffersAndAttributes(gl,program,info);this.twgl.setUniforms(program,{uImage:texture,uAlpha:item.opacity*(view.opacity??1),...(mixed?{uImage2:texture2,uBlend:item.blend}:{})});this.twgl.drawBufferInfo(gl,info,gl.TRIANGLES);triangles+=item.indices.length/3;drawCalls++;if(mixed)mixedDrawCalls++;
      }
      this.trimTextures(active);return{drawCalls,triangles,canvasPixels:[w,h],dpr,cpuMs:performance.now()-started,textureBytes:this.textureBytes,peakTextureBytes:this.peakTextureBytes,residentTextures:this.textures.size,textureBudget:this.textureBudget,...(mixedDrawCalls?{mixedDrawCalls}:{}),...(projectedDrawCalls?{projectedDrawCalls}:{})};
    }
    dispose(){if(this.disposed)return;this.disposed=true;const gl=this.gl;for(const t of this.textures.values())gl.deleteTexture(t);this.buffers.dispose();this.occlusionBuffers.dispose();gl.deleteProgram(this.program);if(this.mixInfo)gl.deleteProgram(this.mixInfo.program);this.mixInfo=null;for(const p of this.projectedInfos.values())gl.deleteProgram(p.program);this.projectedInfos.clear();this.textures.clear();this.textureMeta.clear();this.textureBytes=0;this.images.clear();this.canvas.removeEventListener('webglcontextlost',this.onLost);this.canvas.removeEventListener('webglcontextrestored',this.onRestored)}
  }
  E.WebGLRenderer=WebGLRenderer;
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
