import type { LauncherAction, SystemCommand } from './types'

import { playerCommands } from './player'

export interface CatalogCommand {
  id: string
  titleKey: string
  /** Search words that do not show. */
  aliases: string
  /** The command changes something that cannot come back, so it needs a second Return. */
  confirm?: boolean
  system?: SystemCommand
  /** An action that is not a system command. */
  action?: LauncherAction
  /** Text that the command puts in the input, to open a list. */
  fill?: string
}

/** Local commands of the main search. The order breaks a tie between two commands. */
export const catalogCommands: CatalogCommand[] = [
  { id: 'lock', titleKey: 'tamagotchi.natsumeLauncher.commands.lock', aliases: 'sp lock screen 锁屏 锁定 suoping', system: 'lock' },
  { id: 'sleep', titleKey: 'tamagotchi.natsumeLauncher.commands.sleep', aliases: 'sm sleep 睡眠 休眠 shuimian', system: 'sleep' },
  { id: 'displaySleep', titleKey: 'tamagotchi.natsumeLauncher.commands.displaySleep', aliases: 'gxsq display off 关显示器 关屏 熄屏 黑屏 xiping', system: 'displaySleep' },
  { id: 'emptyTrash', titleKey: 'tamagotchi.natsumeLauncher.commands.emptyTrash', aliases: 'qkfzl empty trash 清空废纸篓 垃圾桶 qingkong feizhilou', system: 'emptyTrash', confirm: true },
  { id: 'openTrash', titleKey: 'tamagotchi.natsumeLauncher.commands.openTrash', aliases: 'dkfzl open trash 打开废纸篓 垃圾桶 dakai feizhilou', system: 'openTrash' },
  { id: 'eject', titleKey: 'tamagotchi.natsumeLauncher.commands.eject', aliases: 'tcsycp eject 推出所有磁盘 弹出 u盘 移动硬盘 tuichu cipan', system: 'eject' },
  { id: 'hideOthers', titleKey: 'tamagotchi.natsumeLauncher.commands.hideOthers', aliases: 'ycqtyy hide others 隐藏其他应用 yincang qita', system: 'hideOthers' },
  { id: 'quitAll', titleKey: 'tamagotchi.natsumeLauncher.commands.quitAll', aliases: 'tcqbyy quit all 退出全部应用 tuichu quanbu', system: 'quitAll', confirm: true },
  { id: 'quitOthers', titleKey: 'tamagotchi.natsumeLauncher.commands.quitOthers', aliases: 'quit others 退出其他应用 留下前台 tuichu qita', system: 'quitOthers', confirm: true },
  { id: 'keepAwake', titleKey: 'tamagotchi.natsumeLauncher.commands.keepAwake', aliases: 'bchx caffeinate awake keep 保持唤醒 不睡 防休眠 baochihuanxing', system: 'keepAwake' },
  { id: 'stopAwake', titleKey: 'tamagotchi.natsumeLauncher.commands.stopAwake', aliases: 'stop awake 关掉保持唤醒 guandiao baochihuanxing', system: 'stopAwake' },
  { id: 'downloads', titleKey: 'tamagotchi.natsumeLauncher.commands.downloads', aliases: 'zxxz downloads 最新下载 xiazai latest', fill: 'dl ' },
  { id: 'files', titleKey: 'tamagotchi.natsumeLauncher.commands.files', aliases: 'f file 搜文件 找文件 wenjian', fill: 'f ' },
  { id: 'procs', titleKey: 'tamagotchi.natsumeLauncher.commands.procs', aliases: 'k kill 结束进程 jieshu jincheng', fill: 'k ' },
  { id: 'clipboard', titleKey: 'tamagotchi.natsumeLauncher.commands.clipboard', aliases: 'c clipboard 剪贴板 jiantieban', fill: 'c ' },
  { id: 'ocr', titleKey: 'tamagotchi.natsumeLauncher.commands.ocr', aliases: 'jprz ocr 截屏认字 认字 识别文字 jieping renzi', action: { type: 'ocr' } },
  { id: 'terminalHere', titleKey: 'tamagotchi.natsumeLauncher.commands.terminalHere', aliases: 'terminal shell cd mingling zhongduan 在这里开命令行 命令行 zaizhelikai', action: { type: 'terminalHere' } },
  { id: 'screenshots', titleKey: 'tamagotchi.natsumeLauncher.commands.screenshots', aliases: 'zjjt screenshots 最近截图 截屏 jietu', fill: 'ss ' },
  { id: 'calendar', titleKey: 'tamagotchi.natsumeLauncher.commands.calendar', aliases: 'rc richeng calendar schedule 日程 课表 会议 日历 huiyi rili', fill: 'cal ' },
  { id: 'osu', titleKey: 'tamagotchi.natsumeLauncher.commands.osu', aliases: 'osu jilu 记录 osujl 音游 yinyou', fill: 'osu! ' },
  { id: 'voice', titleKey: 'tamagotchi.natsumeLauncher.commands.voice', aliases: 'vc voice 语音命令 夏目 yuyin mingling', fill: 'vc ' },
  { id: 'help', titleKey: 'tamagotchi.natsumeLauncher.commands.help', aliases: 'sucha help 速查 帮助 bangzhu 快捷键 kuaijiejian', fill: '?' },
  ...playerCommands.map(({ command, titleKey, aliases }) => ({ id: command, titleKey, aliases, action: { type: 'player' as const, command } })),
  { id: 'color', titleKey: 'tamagotchi.natsumeLauncher.commands.color', aliases: 'pick color 颜色 吸管 取色 quse', fill: 'color ' },
  { id: 'tabs', titleKey: 'tamagotchi.natsumeLauncher.commands.tabs', aliases: 't tabs bookmarks history 标签页 书签 历史 biaoqian shuqian lishi', fill: 't ' },
  { id: 'player', titleKey: 'tamagotchi.natsumeLauncher.commands.player', aliases: 'm player music 播放器 音乐 网易云音乐 控制 yl 音量 volume bofangqi', fill: 'm ' },
]

export interface SettingsPane {
  id: string
  titleKey: string
  aliases: string
}

/** Pages of macOS System Settings. The identifiers come from the Hammerspoon launcher. */
export const settingsPanes: SettingsPane[] = [
  { id: 'com.apple.BluetoothSettings', titleKey: 'tamagotchi.natsumeLauncher.panes.bluetooth', aliases: 'Bluetooth 蓝牙' },
  { id: 'com.apple.wifi-settings-extension', titleKey: 'tamagotchi.natsumeLauncher.panes.wifi', aliases: 'wifi wlan 无线网 wuxian' },
  { id: 'com.apple.Network-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.network', aliases: 'Network 网络 代理 proxy vpn' },
  { id: 'com.apple.Displays-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.displays', aliases: 'Displays monitor 显示器 屏幕 分辨率 亮度' },
  { id: 'com.apple.Sound-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.sound', aliases: 'Sound volume 声音 音量 麦克风' },
  { id: 'com.apple.Keyboard-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.keyboard', aliases: 'Keyboard shortcuts 键盘 快捷键 输入法' },
  { id: 'com.apple.Trackpad-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.trackpad', aliases: 'Trackpad 触控板' },
  { id: 'com.apple.Mouse-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.mouse', aliases: 'Mouse 鼠标' },
  { id: 'com.apple.Accessibility-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.accessibility', aliases: 'Accessibility 辅助功能' },
  { id: 'com.apple.settings.PrivacySecurity.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.privacy', aliases: 'Privacy Security permissions 隐私与安全性 权限' },
  { id: 'com.apple.Notifications-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.notifications', aliases: 'Notifications 通知' },
  { id: 'com.apple.Focus-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.focus', aliases: 'Focus dnd do not disturb 专注模式 勿扰' },
  { id: 'com.apple.Battery-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.battery', aliases: 'Battery power 电池 电源 节能' },
  { id: 'com.apple.Desktop-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.desktop', aliases: 'Desktop Dock 桌面与程序坞 台前调度' },
  { id: 'com.apple.Wallpaper-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.wallpaper', aliases: 'Wallpaper 墙纸 壁纸 bizhi' },
  { id: 'com.apple.ControlCenter-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.menuBar', aliases: 'Menu Bar Control Center 菜单栏 控制中心' },
  { id: 'com.apple.Software-Update-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.softwareUpdate', aliases: 'Software Update 软件更新 系统更新 升级' },
  { id: 'com.apple.settings.Storage', titleKey: 'tamagotchi.natsumeLauncher.panes.storage', aliases: 'Storage disk 储存空间 磁盘 硬盘' },
  { id: 'com.apple.LoginItems-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.loginItems', aliases: 'Login Items 登录项 开机启动 自启动' },
  { id: 'com.apple.Users-Groups-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.users', aliases: 'Users Groups account 用户与群组 账户' },
  { id: 'com.apple.Date-Time-Settings.extension', titleKey: 'tamagotchi.natsumeLauncher.panes.dateTime', aliases: 'Date Time timezone 日期与时间 时区' },
]

export const settingsPaneScheme = 'x-apple.systempreferences:'
