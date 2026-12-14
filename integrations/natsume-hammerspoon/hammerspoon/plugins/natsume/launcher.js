// 夏目在启动器里的命令（插件 natsume 向启动器 register 进来；插件化重构 R8 从 launcher/launcher.js 的命令表原样搬出来）。
// 回车发 { type: 'natsume', cmd } 给 Lua，plugins/natsume/init.lua 收起启动器、在总线上发 natsume.command，夏目那边去做。
(() => {
  'use strict';
  const L = window.launcherCore;
  // group / natsume：语音命令模式那一屏把它们排进「夏目」组；和口令表重复的（变大、静音……）只留口令那份（launcher.js buildCmds）
  const cmd = (order, name, alias, id) => ({ order, name, alias, id, group: '夏目', natsume: id, run: () => L.post({ type: 'natsume', cmd: id }) });

  L.register({
    name: 'natsume',
    commands: [
      cmd(22, '夏目置顶', 'natsume top 置顶 前面 xiamu zhiding', 'top'),
      cmd(23, '夏目回桌面', 'natsume desktop 桌面 后面 xiamu huizhuomian', 'desktop'),
      cmd(24, '藏起夏目', 'natsume hide 隐藏 xiamu cangqi', 'hide'),
      cmd(25, '叫出夏目', 'natsume show 显示 出来 xiamu jiaochu', 'show'),
      cmd(26, '夏目变大', 'natsume bigger 放大 大一点 xiamu bianda', 'bigger'),
      cmd(27, '夏目变小', 'natsume smaller 缩小 小一点 xiamu bianxiao', 'smaller'),
      cmd(28, '夏目默认大小', 'natsume reset size 默认 大小 xiamu moren', 'reset'),
      cmd(29, '夏目静音', 'natsume mute 静音 不出声 安静 xiamu jingyin', 'mute'),
      cmd(30, '夏目出声', 'natsume unmute 出声 说话 声音 xiamu chusheng', 'unmute'),
      cmd(31, '夏目设置', 'natsume settings 设置 偏好 配置 shezhi pianhao peizhi', 'settings'),
      cmd(32, '和夏目聊天', 'natsume chat 聊天 说话 夏目 liaotian shuohua', 'chat'),
      cmd(33, '编辑语音词表', 'natsume vocab 语音 词表 别名 快捷指令 bianji yuyin cibiao', 'editVocab'),
      // 动作包里的正面动作（11-08 用户验收 T02 / T06 / T10）：包里没有就什么都不做（natsume.lua M.gesture）
      cmd(34, '夏目捂嘴笑', 'natsume giggle 捂嘴笑 笑 xiamu wuzuixiao', 'gesture:捂嘴笑'),
      cmd(35, '夏目叉腰', 'natsume akimbo 叉腰 xiamu chayao', 'gesture:叉腰'),
      cmd(36, '夏目提裙边', 'natsume skirt 提裙边 提裙 xiamu tiqunbian', 'gesture:提裙边'),
    ],
  });
})();
