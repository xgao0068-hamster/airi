// 陪你专注（桌面互动第四批）在启动器里的命令：插件 natsume-desktop 向启动器 register 进来。
// 回车发 { type: 'study', min } / { type: 'study', stop: true } 给 Lua（watch/study.lua）。
(() => {
  'use strict';
  const L = window.launcherCore;
  const cmd = (order, name, alias, msg) => ({ order, name, alias, id: 'study-' + (msg.min || 'stop'), run: () => L.post(Object.assign({ type: 'study' }, msg)) });
  L.register({
    name: 'natsume-desktop',
    commands: [
      cmd(34, '专注 25', '专注 25 分钟 番茄 focus pomodoro zhuanzhu zz', { min: 25 }),
      cmd(35, '专注 50', '专注 50 分钟 focus zhuanzhu zz', { min: 50 }),
      cmd(36, '结束专注', '不专注了 停止专注 结束 focus stop jieshu zhuanzhu', { stop: true }),
    ],
  });
})();
