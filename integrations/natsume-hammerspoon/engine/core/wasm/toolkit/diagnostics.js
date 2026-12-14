/* 按需命令诊断：从新实例起点重放，不序列化pending闭包，不装载图片或连接宿主。 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{},FORMAT='夏目命令回放/1',SHA=/^[a-f0-9]{64}$/;
  const allowed={runtime:new Set(['action','pose','walk','stop','resetPose','playClip','seek','reverseToIdle','cancel','setFace','setParameters','advance','pause','resume','frame','status','anchors','constraints']),player:new Set(['play','pause','resume','seek','setFace','setRate','startWalk','stopWalk','advance','tick','frame','status','worldPosition','elapsed'])};
  const noArgs=new Set(['stop','reverseToIdle','pause','resume','frame','status','anchors','constraints','stopWalk','worldPosition','elapsed']);
  const options={action:['rate'],walk:['direction','duration','distance','rate','base','turn'],startWalk:['direction','duration','distance','rate','base','turn'],play:['time','rate','base','keepWorld','loop','paused'],playClip:['time','rate','base','keepWorld','loop','paused'],resetPose:['paused','keepWorld','rate'],setFace:['expression','blink','mouth','followEvents','visible','slotOverrides'],setParameters:['电子钟','电量']};
  const fail=message=>{throw Error('命令回放：'+message)};
  const plain=x=>x!==null&&typeof x==='object'&&(Object.getPrototypeOf(x)===Object.prototype||Object.getPrototypeOf(x)===null);
  function copy(x,output=false,seen=new Set()){
    if(x===null||typeof x==='string'||typeof x==='boolean')return x;
    if(typeof x==='number'){if(!Number.isFinite(x))fail('只支持有限JSON数字');return x}
    if(output&&ArrayBuffer.isView(x)&&!(x instanceof DataView))return Array.from(x,v=>copy(v,output,seen));
    if(!Array.isArray(x)&&!plain(x))fail('只支持JSON值，不能记录函数、图片缓冲、Date或实例');
    if(seen.has(x))fail('不支持循环引用');seen.add(x);
    let result;
    if(Array.isArray(x))result=x.map(v=>copy(v,output,seen));
    else{result={};for(const key of Object.keys(x)){if(['__proto__','constructor','prototype'].includes(key))fail('不支持的对象键：'+key);if(output&&x[key]===undefined)continue;result[key]=copy(x[key],output,seen)}}
    seen.delete(x);return result;
  }
  function canonical(x){if(Array.isArray(x))return'['+x.map(canonical).join(',')+']';if(plain(x))return'{'+Object.keys(x).sort().map(k=>JSON.stringify(k)+':'+canonical(x[k])).join(',')+'}';return JSON.stringify(x)}
  const equal=(a,b)=>canonical(a)===canonical(b);
  const bytes=x=>typeof x==='string'?new TextEncoder().encode(x):x instanceof Uint8Array?x:fail('SHA输入须为字符串或Uint8Array');
  async function sha256(value){const data=bytes(value);if(root.crypto?.subtle){const digest=await root.crypto.subtle.digest('SHA-256',data);return Array.from(new Uint8Array(digest),x=>x.toString(16).padStart(2,'0')).join('')}if(typeof require==='function')return require('node:crypto').createHash('sha256').update(data).digest('hex');fail('环境没有SHA-256实现')}
  function jsonBytes(data,label){let value;try{value=JSON.parse(new TextDecoder().decode(bytes(data)))}catch(e){fail(label+'不是UTF-8 JSON')}return copy(value)}
  async function createIdentity({manifestBytes,actionSetBytes=null,modules}){
    if(!Array.isArray(modules)||!modules.length)fail('必须提供实际引擎模块源码字节');
    const names=new Set(),engine=[];
    for(const source of modules){if(typeof source?.name!=='string'||!source.name||names.has(source.name))fail('模块名为空或重复');names.add(source.name);const data=bytes(source.bytes);engine.push({name:source.name,bytes:data.byteLength,sha256:await sha256(data)})}
    const manifest=bytes(manifestBytes),pack=jsonBytes(manifest,'清单'),set=actionSetBytes===null?null:jsonBytes(actionSetBytes,'动作集');
    return{format:'夏目回放身份/1',manifest:{sha256:await sha256(manifest),canonicalSha256:await sha256(canonical(pack)),bytes:manifest.byteLength},actionSet:set===null?null:{sha256:await sha256(bytes(actionSetBytes)),canonicalSha256:await sha256(canonical(set)),bytes:bytes(actionSetBytes).byteLength},engine};
  }
  function validateIdentity(identity){
    if(identity?.format!=='夏目回放身份/1'||!plain(identity.manifest)||!Array.isArray(identity.engine)||!identity.engine.length)fail('身份缺少清单或实际引擎模块SHA');
    for(const row of [identity.manifest,...(identity.actionSet?[identity.actionSet]:[]),...identity.engine])if(!SHA.test(row.sha256)||!Number.isSafeInteger(row.bytes)||row.bytes<0)fail('身份SHA或字节数非法');
    for(const row of [identity.manifest,...(identity.actionSet?[identity.actionSet]:[])])if(!SHA.test(row.canonicalSha256))fail('身份缺少内容SHA');
    const names=identity.engine.map(x=>x.name);if(names.some(x=>typeof x!=='string'||!x)||new Set(names).size!==names.length)fail('引擎模块身份不唯一');
  }
  function environmentAdapter(providers={}){
    for(const key of Object.keys(providers))if(!['clock','dateProvider','now','random'].includes(key)||typeof providers[key]!=='function')fail('未知或非法环境源：'+key);
    return Object.freeze({clock:providers.clock||(()=>root.performance?.now?.()??Date.now()),dateProvider:providers.dateProvider||(()=>new Date()),now:providers.now||(()=>Date.now()),random:providers.random||(()=>Math.random())});
  }
  function dateRecord(value){
    const fallback=!value,date=fallback?new Date():value;
    if(!(date instanceof Date)||!Number.isFinite(date.getTime()))fail('dateProvider必须返回有效Date或空值');
    return{epochMs:date.getTime(),local:[date.getFullYear(),date.getMonth(),date.getDate(),date.getDay(),date.getHours(),date.getMinutes(),date.getSeconds(),date.getMilliseconds()],timezoneOffset:date.getTimezoneOffset(),timeZone:root.Intl?.DateTimeFormat?.().resolvedOptions().timeZone||null,fallback};
  }
  function dateFromRecord(row){
    if(!plain(row)||!Number.isFinite(row.epochMs)||!Array.isArray(row.local)||row.local.length!==8||!row.local.every(Number.isFinite)||!Number.isFinite(row.timezoneOffset))fail('日期记录损坏');
    const date=new Date(row.epochMs),names=['getFullYear','getMonth','getDate','getDay','getHours','getMinutes','getSeconds','getMilliseconds'];
    // 固定实际本地字段，避免另一时区用相同epoch重新解释成不同HH:MM。
    names.forEach((name,i)=>Object.defineProperty(date,name,{value:()=>row.local[i]}));Object.defineProperty(date,'getTimezoneOffset',{value:()=>row.timezoneOffset});return date;
  }
  function commandValid(target,method,args){
    if(!allowed[target]?.has(method))fail('未知受控指令：'+target+'.'+method);
    if(!Array.isArray(args))fail('args须为数组');copy(args);
    const maximum=noArgs.has(method)?0:['action','play','playClip','resetPose'].includes(method)?2:1;
    if(args.length>maximum)fail('指令参数过多：'+method);
    const optionIndex=['action','play','playClip','resetPose'].includes(method)?1:0,fields=options[method],value=args[optionIndex];
    if(fields&&value!==undefined){if(!plain(value))fail(method+'选项须为对象');for(const key of Object.keys(value))if(!fields.includes(key))fail('未知指令选项：'+method+'.'+key)}
    if(method==='setFace'&&value?.slotOverrides){if(!plain(value.slotOverrides))fail('slotOverrides须为对象');for(const row of Object.values(value.slotOverrides)){if(!plain(row)||Object.keys(row).some(x=>!['attachment','opacity','blend'].includes(x)))fail('未知插槽覆盖字段')}}
  }
  const errorValue=error=>({name:typeof error?.name==='string'?error.name:'Error',message:typeof error?.message==='string'?error.message:String(error)});
  function summary(value){
    if(value&&typeof value==='object'&&value.world&&value.local&&value.slots&&value.order)return{kind:'pose',name:value.name,t:value.t,worldPosition:value.worldPosition??null};
    if(value===undefined)return{kind:'undefined'};
    return{kind:'value',value:copy(value,true)};
  }
  const state=new WeakMap();
  function kindOf(instance){if(E.Runtime&&instance instanceof E.Runtime)return'runtime';if(E.Player&&instance instanceof E.Player)return'player';fail('factory须返回本引擎Runtime或Player，不得挂载真实宿主')}
  async function verifyInstance(instance,identity,kind,env){
    const player=kind==='runtime'?instance.player:instance;
    if(player.clock!==env.clock||(kind==='runtime'?instance.options.onEvent!==env.onEvent||instance.parameterState.dateProvider!==env.dateProvider:instance.options.onEvent!==env.onEvent))fail('factory必须原样接入env的clock/dateProvider/onEvent，不能连接真实宿主回调');
    if(await sha256(canonical(copy(instance.model.pack)))!==identity.manifest.canonicalSha256)fail('factory清单与身份不匹配');
    if(kind==='runtime'&&(!identity.actionSet||await sha256(canonical(copy(instance.set)))!==identity.actionSet.canonicalSha256))fail('factory动作集与身份不匹配');
    if(kind==='player'&&identity.actionSet!==null)fail('Player身份的actionSet须为null');
  }
  function snapshot(s,label){const pose=s.instance.frame(),geometry=s.instance.model.drawables(pose),status=s.instance.status();return{label,pose:copy(pose,true),geometry:copy(geometry,true),status:copy(status,true)}}
  function stopRecording(s,reason){s.trace.recording=false;s.trace.replayable=false;s.trace.stoppedReason=reason+'；保留原前缀，禁止重放'}
  function capture(s,list,row){
    if(!s.trace.recording)return;
    s.activeBytes+=new TextEncoder().encode(canonical(row)).byteLength;
    if(s.bytes+s.activeBytes>s.limits.maxBytes){stopRecording(s,'环境/事件记录达到字节上限');return}
    list.push(row);
  }
  function append(s,entry){
    if(!s.trace.recording)return;
    const size=new TextEncoder().encode(canonical(entry)).byteLength;
    if(s.trace.entries.length>=s.limits.maxEntries||s.bytes+size>s.limits.maxBytes){stopRecording(s,'记录上限已达，尾部不完整');return}
    s.trace.entries.push(entry);s.bytes+=size;
  }
  function recordedEnvironment(s){
    const env={};
    for(const name of ['clock','dateProvider','now','random'])env[name]=()=>{
      if(!s.active)fail('环境源须在受控factory或指令中调用');
      let value,outcome;try{value=s.providers[name]();if(name==='dateProvider'){const record=dateRecord(value);value=dateFromRecord(record);outcome={ok:true,value:record}}else{if(!Number.isFinite(value)||(name==='random'&&(value<0||value>=1)))fail('环境源返回非法数字：'+name);outcome={ok:true,value}}}catch(error){outcome={ok:false,error:errorValue(error)};capture(s,s.active.environment,{name,outcome});throw error}
      capture(s,s.active.environment,{name,outcome});return value;
    };
    env.onEvent=event=>{if(!s.active)fail('不支持异步/未受控事件');if(s.trace.recording)capture(s,s.active.events,{ordinal:++s.ordinal,value:copy(event,true)})};return Object.freeze(env);
  }
  class DiagnosticRecorder{
    constructor(){fail('使用await DiagnosticRecorder.create(options)')}
    static async create({factory,identity,environment={},limits={}}){
      validateIdentity(identity);if(typeof factory!=='function')fail('缺少factory(env)');
      for(const name of Object.keys(limits))if(!['maxEntries','maxBytes'].includes(name))fail('未知记录上限：'+name);
      const bounded={maxEntries:limits.maxEntries??10000,maxBytes:limits.maxBytes??4194304};for(const value of Object.values(bounded))if(!Number.isSafeInteger(value)||value<=0)fail('记录上限须为正整数');
      const s={providers:environmentAdapter(environment),limits:bounded,ordinal:0,bytes:0,activeBytes:0,busy:true,trace:{format:FORMAT,identity:copy(identity),kind:null,replayable:true,recording:true,stoppedReason:null,limits:bounded,initial:{environment:[],events:[]},entries:[]}};
      s.active=s.trace.initial;const env=recordedEnvironment(s);s.instance=factory(env);s.kind=kindOf(s.instance);s.trace.kind=s.kind;
      await verifyInstance(s.instance,identity,s.kind,env);s.busy=false;s.active=null;s.bytes=new TextEncoder().encode(canonical(s.trace)).byteLength;
      if(s.bytes>bounded.maxBytes){s.trace.recording=false;s.trace.replayable=false;s.trace.stoppedReason='初始化超过记录上限，禁止重放'}
      const recorder=Object.create(this.prototype);state.set(recorder,s);return recorder;
    }
    command(target,method,args=[]){
      const s=state.get(this);if(!s)fail('非法记录器');commandValid(target,method,args);
      if(target==='runtime'&&s.kind!=='runtime')fail('Player记录器不支持runtime命令');if(s.busy)fail('受控命令不可重入');
      const instance=target==='player'&&s.kind==='runtime'?s.instance.player:s.instance;
      const entry={seq:s.trace.entries.length,target,method,args:copy(args),environment:[],events:[],outcome:null};s.active=entry;s.activeBytes=0;s.busy=true;
      try{const result=instance[method](...args);entry.outcome={ok:true,...summary(result)};append(s,entry);return result}catch(error){entry.outcome={ok:false,error:errorValue(error)};append(s,entry);throw error}finally{s.active=null;s.busy=false}
    }
    call(method,...args){return this.command(state.get(this).kind,method,args)}
    playerCommand(method,...args){return this.command('player',method,args)}
    checkpoint(label=''){
      const s=state.get(this);if(typeof label!=='string')fail('checkpoint标签须为字符串');if(s.busy)fail('checkpoint不可重入');
      const entry={seq:s.trace.entries.length,target:'diagnostic',method:'checkpoint',args:[label],environment:[],events:[],outcome:null};s.active=entry;s.activeBytes=0;s.busy=true;
      try{entry.snapshot=snapshot(s,label);entry.outcome={ok:true,kind:'checkpoint'};append(s,entry);return copy(entry.snapshot,true)}catch(error){entry.outcome={ok:false,error:errorValue(error)};append(s,entry);throw error}finally{s.active=null;s.busy=false}
    }
    info(){const s=state.get(this);return{recording:s.trace.recording,replayable:s.trace.replayable,entries:s.trace.entries.length,estimatedBytes:s.bytes,stoppedReason:s.trace.stoppedReason}}
    async export(){const s=state.get(this);if(s.busy)fail('命令中不能导出');const trace=copy(s.trace);trace.integrity={algorithm:'SHA-256',sha256:await sha256(canonical(trace))};return trace}
  }
  function validateTrace(trace){
    if(trace?.format!==FORMAT||!['runtime','player'].includes(trace.kind)||!Array.isArray(trace.entries)||trace.entries.length>100000)fail('日志格式非法');validateIdentity(trace.identity);
    if(trace.replayable!==true)fail('日志已标记不可重放：'+trace.stoppedReason);
    if(!plain(trace.initial))fail('日志缺初始化');
    let ordinal=0;
    for(const [index,row]of [trace.initial,...trace.entries].entries()){
      if(!Array.isArray(row.environment)||!Array.isArray(row.events))fail('日志环境或事件损坏');
      for(const env of row.environment){if(!['clock','dateProvider','now','random'].includes(env.name)||typeof env.outcome?.ok!=='boolean')fail('未知环境记录');if(env.outcome.ok){if(env.name==='dateProvider')dateFromRecord(env.outcome.value);else if(!Number.isFinite(env.outcome.value)||(env.name==='random'&&(env.outcome.value<0||env.outcome.value>=1)))fail('环境记录损坏')}else if(typeof env.outcome.error?.message!=='string')fail('环境错误记录损坏')}
      for(const event of row.events){if(event.ordinal!==++ordinal||!plain(event.value))fail('事件顺序记录损坏')}
      if(index===0)continue;
      if(row.seq!==index-1||typeof row.outcome?.ok!=='boolean')fail('日志序号或结果损坏');
      if(row.target==='diagnostic'){if(row.method!=='checkpoint'||row.args?.length!==1||typeof row.args[0]!=='string')fail('未知诊断指令');if(row.outcome.ok&&!plain(row.snapshot))fail('checkpoint缺CPU快照')}
      else{commandValid(row.target,row.method,row.args);if(trace.kind==='player'&&row.target==='runtime')fail('Player日志含runtime指令')}
    }
  }
  async function replayDiagnostic({trace,identity,factory}){
    trace=copy(trace);if(trace.integrity?.algorithm!=='SHA-256'||!SHA.test(trace.integrity.sha256))fail('日志缺SHA-256完整性校验');
    const seal=trace.integrity;delete trace.integrity;if(await sha256(canonical(trace))!==seal.sha256)fail('日志完整性损坏');validateTrace(trace);validateIdentity(identity);
    if(!equal(trace.identity,identity))fail('引擎/清单/动作集身份不匹配');if(typeof factory!=='function')fail('缺少factory(env)');
    const s={active:trace.initial,cursor:0,events:[],ordinal:0,kind:trace.kind,instance:null},allEvents=[],checkpoints=[];
    const env={};
    for(const name of ['clock','dateProvider','now','random'])env[name]=()=>{const row=s.active.environment[s.cursor++];if(!row||row.name!==name)fail('环境调用顺序不匹配：'+name);if(!row.outcome.ok){const error=new Error(row.outcome.error.message);error.name=row.outcome.error.name;throw error}return name==='dateProvider'?dateFromRecord(row.outcome.value):row.outcome.value};
    env.onEvent=value=>{const event={ordinal:++s.ordinal,value:copy(value,true)};s.events.push(event);allEvents.push(event)};
    const finish=label=>{if(s.cursor!==s.active.environment.length)fail(label+'环境消费次数不匹配');if(!equal(s.events,s.active.events))fail(label+'事件顺序或内容不匹配')};
    s.instance=factory(Object.freeze(env));if(kindOf(s.instance)!==s.kind)fail('factory返回类型不匹配');finish('初始化');await verifyInstance(s.instance,identity,s.kind,env);
    for(const entry of trace.entries){
      s.active=entry;s.cursor=0;s.events=[];let outcome,snap;
      try{
        if(entry.target==='diagnostic'){snap=snapshot(s,entry.args[0]);outcome={ok:true,kind:'checkpoint'}}
        else{const target=entry.target==='player'&&s.kind==='runtime'?s.instance.player:s.instance;outcome={ok:true,...summary(target[entry.method](...copy(entry.args)))}}
      }catch(error){outcome={ok:false,error:errorValue(error)}}
      finish('指令'+entry.seq);if(!equal(outcome,entry.outcome))fail('指令'+entry.seq+'返回值/取消结果不匹配');
      if(snap){if(!equal(snap,entry.snapshot))fail('指令'+entry.seq+'CPU Pose/几何/status检查点不匹配');checkpoints.push(snap)}
    }
    return{ok:true,commands:trace.entries.length,events:allEvents,checkpoints,instance:s.instance,scope:'新实例起点命令重放；事件仅收集，checkpoint不是可恢复快照'};
  }
  E.DiagnosticRecorder=DiagnosticRecorder;E.replayDiagnostic=replayDiagnostic;E.createDiagnosticIdentity=createIdentity;E.diagnosticSHA256=sha256;E.createDiagnosticEnvironmentAdapter=environmentAdapter;
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
