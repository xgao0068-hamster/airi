/* 资源装载、动作目录与兼容边界；无DOM、无播放时钟。 */
(function(root){
  'use strict';
  const E=root.NatsumeMotion=root.NatsumeMotion||{};
  function validateActionSet(set,pack){
    const errors=[],has=n=>typeof n==='string'&&Object.hasOwn(pack.动画,n);
    if(!set||set.格式!=='夏目动作集/1')return{ok:false,errors:['动作集格式须为夏目动作集/1']};
    for(const[n,v]of Object.entries(set.动作||{})){if(!has(v.段))errors.push('动作段不存在：'+n);for(const [pose,clip]of Object.entries(v.从姿势||{}))if(!set.姿势?.[pose]||!has(clip))errors.push('动作姿势直达无效：'+n+'/'+pose)}
    for(const[n,v]of Object.entries(set.姿势||{})){if(!has(v.停住))errors.push('姿势缺停住：'+n);for(const k of ['进入','退出'])if(v[k]!=null&&!has(v[k]))errors.push('姿势段不存在：'+n+'/'+k)}
    for(const n of Object.keys(set.运行约束||{}))if(!has(n))errors.push('约束段不存在：'+n);
    for(const[n,a]of Object.entries(set.锚点||{}))if(!pack.骨骼.some(b=>b.名===a.骨)||![a.x,a.y].every(Number.isFinite))errors.push('锚点无效：'+n);
    errors.push(...E.capabilityErrors(set.必需能力));
    if(set.取消接续!==undefined){if(E.CancelTransition)errors.push(...E.CancelTransition.validatePolicies(set,pack));else errors.push('缺少取消接续模块，不能消费显式策略')}
    const clock=set.参数绑定?.电子钟;
    if(clock){for(const s of clock.数字槽||[])for(const k of Object.values(clock.数字附件||{}))if(!pack.附件[s]?.[k])errors.push('数字钟附件不存在：'+s+'/'+k);if(clock.数字槽?.length!==4)errors.push('数字钟须有四个数字槽')}
    return{ok:errors.length===0,errors};
  }
  function inferActionSet(pack) {
    const set = {格式:'夏目动作集/1', 版本:pack.版本, 动作:{}, 姿势:{}, 走:{}};
    for (const name of Object.keys(pack.动画)) {
      if (name.startsWith('动作.')) set.动作[name.slice(3)] = {段:name};
      const match = /^姿势\.(.+)\.(进入|停住|退出)$/.exec(name);
      if (match) (set.姿势[match[1]] ??= {})[match[2]] = name;
    }
    for (const [name, pose] of Object.entries(set.姿势)) if (!pose.停住) delete set.姿势[name];
    for (const direction of ['右','左']) if (pack.动画['走.'+direction+'.循环']) set.走[direction] = {};
    return set;
  }
  function unpackHostConfig(config) {
    if (config?.清单?.格式 !== '夏目引擎资源/1') return config;
    const resource = config.清单;
    if (!resource.骨骼包 || !resource.动作集) throw Error('引擎资源缺骨骼包或动作集');
    const images = resource.图片 || {};
    return {...config, 清单:resource.骨骼包, 动作集:resource.动作集, resolveImage(path) {
      const value = images[path];
      if (typeof value !== 'string' || !/^data:image\/png;base64,[A-Za-z0-9+/]+=*$/.test(value)) throw Error('资源缺合法PNG字节：'+path);
      return value;
    }};
  }
  class ActionCatalog {
    constructor(pack, set) {
      const check = validateActionSet(set, pack);
      if (!check.ok) throw Error(check.errors.join('；'));
      this.pack = pack; this.set = set;
    }
    action(name) { const value=this.set.动作?.[name]; if (!value) throw Error('动作集没有动作：'+name); return value; }
    pose(name) { const value=this.set.姿势?.[name]; if (!value) throw Error('动作集没有姿势：'+name); return value; }
    resolveAction(name, parameters, fromPose) {
      const action = this.action(name), direct = fromPose && action.从姿势?.[fromPose];
      let clip = direct || action.段;
      for (const [kind, binding] of Object.entries(this.set.参数绑定 || {})) {
        // 旧动作集的电池字段没有触发动作声明；兼容只在资源层处理。
        const triggers = binding.触发动作 || (kind === '电池' ? ['接上电源'] : []);
        if (!triggers.includes(name)) continue;
        const parameter = binding.参数 || (kind === '电池' ? '电量' : kind);
        const value = parameters[parameter];
        clip = binding.值?.[value] || (kind === '电池' ? binding.值?.[value === '红' ? 'red' : 'green'] : null) || clip;
      }
      return {clip, direct:!!direct};
    }
    hostSupports(entry) {
      return !(entry.依赖 || []).some(name => !this.pack.动画[name]) &&
        !entry.宿主接管要求;   // 11-12：宿主扩框要求（坐下）宿主已接（gesture ready / gestureGo / out / gestureDone），能播
    }
  }
  E.inferActionSet=inferActionSet; E.unpackHostConfig=unpackHostConfig;
  E.validateActionSet=validateActionSet; E.ActionCatalog=ActionCatalog;
  if(typeof module==='object'&&module.exports)module.exports=E;
})(globalThis);
