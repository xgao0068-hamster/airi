// 【不再参与运行，只作对照】11-12 去网页最后一步：夏目不再开网页宿主页，这个文件从 hammerspoon/plugins/natsume/ 挪到这里，只给
// 核心的外壳对照（compare/shell-reference.js）当参考实现用——它和 语音助手/桌面宿主.html 一起定义「以前网页是怎么做的」，Rust 外壳照它逐条对。别再改它。
// 宿主适配（控制维护；接口见同目录 action-engine-command-interface.md）：把宿主页（语音助手/桌面宿主.html，生成的、不改它）的东西整理成「宿主」对象，
// 交给美术的动作引擎模块（plugins/动作引擎/，先按它的 顺序.json 执行完，globalThis.NatsumeMotion 就有了），
// 再把 Lua 的 window.natsume.* 指令转给引擎、把状态机的变化告诉引擎、把引擎实例挂成 window.动作引擎。
// 用法（natsume.lua、接口检查.js 一样）：执行本文件，再 await window.__装引擎({ 清单, 根, 启用, 反馈表 })。
// 这里只用宿主页的公开名字：发、台、镜、框宽、框高、位、静、覆盖（react 补 coffee 用）、api（body / 快照 / 请求）、DATA（SM / W）、window.natsume、window.镜头。
(() => {
  const 姿名 = { wait: '候命', chin: '托腮', down: '轻提裙边', process: '核对账单', tray: '咖啡托盘' };   // 状态机姿势 → 清单姿势名
  const 甲根原 = 548;                    // 宿主页旧甲画布（1075×1463）里的脚底根 x；夏目所有画面的世界根对到这里
  const 指令 = ['walk', 'stopWalk', 'gesture', 'gestureGo', 'gestureDone', 'feedback', 'edge', 'edgeGo', 'edgePeek', 'lead', 'land', 'air', 'sit', 'sitGo', 'sitDone', 'setEnabled', 'setInteraction'];
  const 先引擎再宿主 = ['react', 'turn', 'place', 'world'];
  // 宿主页的 react 只认 listen / cancel / idle / success / failure / touch / praise / unclear；状态机里的「coffee」（咖啡待机，
  // 姿势 tray = 咖啡托盘，用户已确认的 P05）没有入口，咖啡托盘从没在桌面上出现过（11-12 美术资源盘点）。这里补上：照页面进 success 的写法，
  // 有话先盖住状态自带的那句，再请求这个状态。Lua 的 M.react("coffee", 话) 用（喝茶、催吃饭，natsume-desktop）
  const 补反应 = ['coffee'];
  const 宿主反应 = (原react, o) => {
    if (!(o && 补反应.includes(o.kind) && DATA.SM && DATA.SM.状态 && DATA.SM.状态[o.kind])) return 原react(o);
    静 = false; 覆盖 = o.text || null; api.请求(o.kind);
  };

  window.__装引擎 = async 配置 => {
    if (window.动作引擎) return window.动作引擎;
    const 不行 = why => { 发({ type: 'engine', state: 'failed', why }); throw new Error(why) };
    const NM = globalThis.NatsumeMotion;
    if (!NM || typeof NM.installHost !== 'function') 不行('NatsumeMotion.installHost 不存在（引擎模块没执行，或还没实现宿主接口）');
    const 演员 = 台.querySelector('.nwm-actor'), 甲 = 演员 && 演员.querySelector('.nwm-stack');
    if (!演员) 不行('宿主页没有人物框 .nwm-actor');
    const 原 = { ...window.natsume }, 镜头原 = window.镜头;
    const 配 = { 状态: {} };
    for (const [名, v] of Object.entries((DATA.SM && DATA.SM.状态) || {})) 配.状态[名] = { 姿势: 姿名[v.姿势] || null, 备用姿势: 姿名[v.备用姿势] || null };
    const 慢 = window.matchMedia('(prefers-reduced-motion: reduce)');
    const B = () => api.body.B;
    let 试表情 = null;                  // 调试：natsume.debug.face 临时换的表情（包里有、宿主页表情表里没有的也行），null = 不换
    const 宿主 = {
      发,
      人物框: 演员, 舞台: 台, 镜,
      框宽, 框高,
      放窗(x) { x = Math.round(x * 100) / 100; if (位 !== x) { 位 = x; 台.style.left = (-x) + 'px'; 发({ type: 'pos', x }) } },
      窗位: () => 位 == null ? B().左 : 位,
      放人(at) {          // 人物框、锚点、着地点一起挪（和页面「放到」一样），气泡、点击区跟着人物框
        const b = B(), d = at - api.body.屏幕x(甲根原, false, 0) - b.左;
        if (!d) return;
        b.左 += d; b.锚点x += d;
        for (const q in b.接地) b.接地[q] += d;
        for (const q in b.着地点) b.着地点[q] += d;
      },
      根位: () => api.body.屏幕x(甲根原, false, B().左),
      舞台宽: () => 台.offsetWidth,
      脚底根: () => ({ x: api.body.屏幕x(甲根原, false, 0), y: 甲 ? 甲.offsetTop + 甲.offsetHeight : 框高 }),
      下安全边: (DATA.W && DATA.W.下安全边) || 0,
      快照: () => ({ ...(api.快照() || {}), 静: typeof 静 !== 'undefined' && !!静, ...(试表情 ? { 表情: 试表情, 表情覆盖: true } : {}) }),
      状态机配置: 配,
      减弱动态: () => 慢.matches,
      关呼吸: () => 演员.classList.remove('breath'),
      原: { react: 原.react, turn: 原.turn, place: 原.place, world: 原.world },
    };
    // 外部渲染（原生渲染器画）：网页不画也不载图，包里封着的图（0.3.8 约 47 MB 字符串，JS 里约 95 MB）清掉，只留名字（11-12 迁移中尽量优化）
    if (配置 && 配置.外部渲染 && 配置.清单 && 配置.清单.图片) for (const k in 配置.清单.图片) 配置.清单.图片[k] = '';
    let 引擎;
    try {
      引擎 = await NM.installHost(宿主, 配置);
    } catch (e) {
      不行('installHost 失败：' + (e && e.message || e));
    }
    if (!引擎) 不行('installHost 没有返回引擎实例');
    // 指令：Lua 调 window.natsume.<名>，转给引擎同名方法；引擎没有的方法就当「不做」，记下来（接口检查会判不过）
    const 缺 = [];
    for (const 名 of 指令) {
      if (typeof 引擎[名] === 'function') window.natsume[名] = o => 引擎[名](o);
      else { 缺.push(名); window.natsume[名] = () => {} }
    }
    // react / turn / place / world：引擎先处理（要不要起动作、要不要打断），再照常交给宿主页
    for (const 名 of 先引擎再宿主) {
      window.natsume[名] = o => { try { if (typeof 引擎[名] === 'function') 引擎[名](o) } catch (e) { console.error(e) } return 名 === 'react' ? 宿主反应(原.react, o) : 原[名](o) };
    }
    // 状态机每次变：告诉引擎；引擎空着（没在走、没在做动作）时页面原来的镜头照常报 pos / walk
    window.镜头 = s => {
      let 忙 = false;
      try { 引擎.状态变化 && 引擎.状态变化(宿主.快照()); const z = 引擎.接口状态 && 引擎.接口状态(); 忙 = !!(z && z.活动) } catch (e) { console.error(e) }
      if (!忙) 镜头原(s);
    };
    window.动作引擎 = 引擎;
    window.动作引擎.__缺指令 = 缺;
    // 调试：试表情(名 | null)——包里的表情都能试（新表情 surprised / flustered / sad……宿主页的表情表里没有，natsume.face 换不上）；
    // 只在引擎这边盖住，不动状态机；null 还原。natsume.debug.face 调
    window.动作引擎.试表情 = 名 => { 试表情 = 名 || null; 引擎.状态变化 && 引擎.状态变化(宿主.快照()); return true };
    if (配置 && 配置.启用) window.natsume.setEnabled(配置.启用);
    return 引擎;
  };
})();
