# 去网页方案：夏目宿主页（WKWebView）全部改原生

11-12 用户定「切到rust彻底去掉网页」。桌面已默认 M4b（1f5cacf2：engine=模块、native=true、nativeHost=true）：动作调度和画面在渲染器进程（natsume-render）里，网页只剩薄壳。本文盘点薄壳里剩下的每一项，给出原生的做法、分工、步骤和验收。**这一轮只调研、写方案，不写实现。**

## 摘要

- 范围：只去掉夏目自己的宿主页 `语音助手/桌面宿主.html`（以及注入它的 `宿主适配-原生.js`、`bubble.js`、旧的 `host-adapter.js` 和现役 3.2.37 引擎）。启动器、聊天卡、答案卡、设置面板、右键菜单这些也是 WKWebView，但不属于这次范围（见第 11 节第 9 条，要用户确认）。
- 网页现在还做着五件事：
  1. 页面状态机（`状态机2.js`）：状态、会话轮次、回话、停留、表情、settled；
  2. 气泡：文字、毛玻璃、角标、念完再收；
  3. 口型和眨眼的时序（由它产生快照里的 `口型`、`眼相`，再推给原生引擎）；
  4. 输入：单击、双击、右键、⌥ 滚轮、按下；
  5. 布局：舞台、`左` / `位`、`side`、`setScale`、坐边时钉住画面。

  另外还有下雨、`fade` 两个小效果。
- 建议的分法（详见第 6、10 节）：
  - **「她自己的」逻辑**（状态机、气泡逻辑、口型 / 眨眼、输入判定、窗口内布局）进核心的新模块 `natsume_core::shell`。它是纯 Rust，能对照、能上 Windows，也直接实现 `Host`，不再要镜像消息。
  - **「怎么上屏」**（窗口、点击穿透、文字、毛玻璃、雨）归渲染器。
  - **「桌面集成」**（摆在哪、物理、脚下、卡片、声音、启动器）留在 Lua。
- **Lua 改动尽量小**：
  - `js(fn, arg)` 换成发给渲染器的 `{"type":"natsume","fn","arg"}`，名字、参数都不变；
  - 渲染器的回报 type 和网页现在报的一样，`onMessage` 不改；
  - `wv` 换成 Lua 里的「窗代理」对象。它有 `frame / level / show / hide / isVisible`，帧缓存在 Lua，设的时候发给渲染器，所以其他插件经 `N.webview()` 的用法照旧能用。
- **文字建议走平台原生排版**：Mac 用 Core Text 排好画进纹理，Windows 以后用 DirectWrite。不用 glyphon / cosmic-text，因为这台机器的苹方在 `/System/Library/AssetsV2/…`，fontdb 扫不到（实测路径见第 4 节），中文会退成冬青黑或华文黑体。
- 顺带查出 M4b 的一个现存问题，和本方案无关，建议现在就修：roam 快走时调 `api.速度(快)`。M4b 下页面不再自己走路，`镜头` 不会把速度还原成 1，所以页面时钟会一直快下去，状态机停留、口型、眨眼都跟着变快，直到重载。修法见第 11 节第 1 条。

---

## 1. 功能清单

图例：
- **废** = M4b 下已经没用、直接删；
- **原生·核** = 搬进核心 `shell`；
- **原生·渲** = 搬进渲染器；
- **Lua** = 留在或搬到 Lua。

### 1.1 页面本体（`生成桌面宿主.py` 的模板 + 五个控制脚本）

| 功能 | 现在怎么做 | 去处 | 原生怎么做 |
|---|---|---|---|
| 旧甲图层（`mount.js` 重建 / 预载解码 / 呼吸 CSS / 防闪 / 辅助线） | DOM `<img>` 叠图，M4b 下藏着（薄壳停了动画、rAF 限到约 15 次） | 废 | — |
| 连续手臂（`连续手臂.js` 画 SVG 手臂） | M4b 下藏着 | 废（**但手臂路径的时长要留**，见第 2 节） | 只保留 `plan / sample / nearest` 的数学，用来算状态机的过渡时长 |
| 旧走路（`驱动.js` 走、转向，`身体.js` 起步 / 收步 / 越界预演） | M4b 下页面不走（`walk / stopWalk` 被薄壳截给引擎），`idle_walk` 也没人发 | 废 | 走路全由核心 `HostEngine` 做 |
| 身体（`身体.js` 的 `B.左`、锚点、接地点、着地点、`屏幕x`） | M4b 下只剩 `左` 和 `屏幕x(548)` 有用 | 原生·核（只留几个数） | 见第 3 节：`左`、`位`、舞台宽，加两个常数 |
| 时钟（`NatsumeClock`：定时器、速度、暂停） | rAF 推进；状态机、口型、眨眼共用 | 原生·核 | `shell` 自己一个虚拟时钟，由渲染器按帧推进；去掉「速度」 |
| 状态机（`状态机2.js` + `状态机2.json`） | 页面里跑，快照经 `window.镜头` 推给原生 | 原生·核 | 第 2 节 |
| 回话框（模板 `回话框(t)`：覆盖、静、新句、报 `bubble` / `line`） | DOM | 原生·核（逻辑）+ 原生·渲（外观） | 第 4 节 |
| `say / react / turn / mouth / face` | 模板里的 `window.natsume.*` | 原生·核 | 名字不变，见第 9 节 |
| 口型（`mount.js speak`：逐字 145 毫秒、标点 260 毫秒、张 / 半 / 闭） | 快照的 `口型` 推给引擎 | 原生·核 | 第 7 节 |
| 自动眨眼（3–6 秒随机，14% 连眨两下） | 快照的 `眼相` 推给引擎 | 原生·核 | 第 7 节 |
| 表情覆盖（`api.表情`，只在设它时的目标状态里有效） | 快照的 `表情覆盖` | 原生·核 | 第 8 节 |
| 镜头（`镜头(s)`：`左` 变了就挪舞台、报 `pos`；报 `walk`） | M4b 下引擎忙时不跑 | 原生·核 | `pos` 由 `shell` 的放到 / world 和引擎的放窗统一报；`walk` 由引擎报（M4b 已经是） |
| settled（`报告`：wait / idle 且稳态且没气泡，从否变是时报一次） | 页面 | 原生·核 | 同条件 |
| 单击 / 双击（自己的计时器，间隔由 `setDouble` 给，缺省 400 毫秒）、`tap.y` | `#cam` click | 原生·核（判定）+ 原生·渲（收事件） | 第 5 节 |
| 右键（`contextmenu`，`y` 比例，不夹到 0–1） | `#cam` | 同上 | 同上 |
| ⌥ 滚轮（累积 deltaY，满 40 报一次 `scale`） | `#cam` wheel | 同上 | 同上 |
| 按下（`mousedown` 左键报 `down`） | Lua 就绪时 `evaluateJavaScript` 补的监听 | 同上 | 同上；拖动照旧由 Lua 的 eventtap 跟 |
| 悬停（`setHover` 只切 CSS 类，让角标显示） | Lua 每 0.2 秒看鼠标位置 | Lua（判定）+ 原生·渲（显示） | 先照旧；以后可以改由渲染器报 `hover`，Lua 的计时器就能撤掉（可选） |
| 角标（`setBadge`：>99 写 99+、<0 写 •、0 不显示；只在悬停且气泡开着时显示） | `::after` | 原生·渲 | 第 8 节 |
| 下雨（`setWeather`：画布 2D 斜雨丝，30 帧封顶，透明度 .22，颜色 `--zm-muted`） | 页面 rAF | 原生·渲 | 第 8 节 |
| `fade`（body 透明度过渡，缺省 120 毫秒） | CSS transition | 原生·渲 | 窗口整体 alpha 动画 |
| `side`（人物、气泡贴窗口左 / 右下） | CSS 类 | 原生·核（布局）+ 原生·渲 | 第 3、6 节 |
| `setScale`（人物框 CSS zoom；气泡不缩放，只抬高底边） | CSS | 原生·核 / 渲 | 第 3 节 |
| `world / place`（舞台宽、放到 x） | 改 `B.左`、舞台宽 | 原生·核 | 第 3 节 |
| `setTheme`、`setFacing` | 空壳 | 保留空壳 | 名字留着，什么都不做（第 8 节） |
| `snapshot()` | 同步返回 | 原生·核 | 改成渲染器主动推 `state`，Lua 缓存（第 9 节） |
| 减弱动态（`matchMedia('(prefers-reduced-motion)')`） | 页面监听 | 原生·渲（读系统）→ 核 | Mac 读 `NSWorkspace.accessibilityDisplayShouldReduceMotion` 并听变化通知；Windows 读 `SPI_GETCLIENTAREAANIMATION` |
| ready（`box`、`gap`，预载解码完才报） | 页面 | 原生·核 | 装好包、装好 `shell` 后报，字段相同 |

### 1.2 Lua 注入网页的东西

| 注入 | 去处 |
|---|---|
| `宿主适配-原生.js`（M4b 薄壳：cmd / snap / layout / 放窗 / 放人 / 钉画面 / 忙） | 废。`shell` 直接实现 `Host`，镜像、`page` 操作都不要了 |
| `host-adapter.js` + 现役 3.2.37 引擎（`natsume/动作引擎/` 里的页面 JS：姿势.js、画面.js、活动.js……） | 废（只能在网页里跑；要用户确认不再留退路，见第 11 节第 3 条） |
| `bubble.js`（毛玻璃样式、念完再收 `holdBubble / releaseBubble`） | 外观 → 原生·渲；念完再收 → 原生·核 |
| `回话框('')`（`M.clearBubble`） | 原生·核：`clearBubble` 指令 |
| `api.快照().会话轮次`（`M.turn` 读轮次） | 改读 Lua 缓存的 `state.会话轮次` |
| `#cam` 的 mousedown 监听 | 原生·渲 报 `down` |
| `window.动作引擎.试动作 / 试姿势 / 设反馈`（调试） | 改发 `cmd`（M4b 已经是） |
| `wv:reload()`（`debug.engine` 换引擎） | 改成重开渲染器 |

### 1.3 其他插件直接碰网页的地方（`grep`：`webview()`、`evaluateJavaScript`）

| 插件 | 用法 | 原生以后 |
|---|---|---|
| natsume-roam | `N.webview():level()`（速度线画布同层）、`frame()`、`slideWin` 连续设 `frame`；`evaluateJavaScript("api.速度(..);window.natsume.walk(..)")`；`PROBE` 读 `api.快照()` 的状态 / 阶段、`#bubble.hidden`、`prefers-reduced-motion` | 窗代理照样给 `level / frame`；walk 改走 `N.walk`（新加一个「走着时直接续」的入口，**去掉 `api.速度`**）；PROBE 改读 `N.state()`（Lua 缓存，同步可读） |
| natsume-ask、natsume-chat、natsume-desktop/menu | `N.webview():frame()` 判断点击是不是在她身上 | 窗代理照旧 |
| natsume-reminders | `N.webview():isVisible()` | 窗代理照旧 |
| 其他（wechat、rain、facing、touch、meeting、music……） | 都经 `N.setBadge / setWeather / setFacing / claimClick / hide / show / say / react` | 不用改 |

我核对过协调者盘点的接触面，补充下面几项：
- Lua → 网页还有：`place` 已不再由 Lua 调（只在引擎里用）、`snapshot()`、调试的 `动作引擎.*`、`wv:reload`，以及上面 roam 那两处 `evaluateJavaScript`。
- 网页 → Lua 还有 `toNative` 和 `native`（M4a / M4b 的通道，去网页后一起废）。

---

## 2. 状态机移到 Rust

### 2.1 现状

`状态机2.js` 有 82 行，配置 `状态机2.json` 里是 18 个状态、16 个事件、姿势边、手部切换和连续手臂。它管这些：
- 事件按来源、优先级、回执轮次（`会话轮次`）过滤；
- 新目标抢占；
- `阶段` 依次是 反应半拍 → 姿势过渡 / 转向 / 行走 / 减速收步 → 稳态；
- `表情` 在反应半拍过后才换；
- 进状态时出 `回话`；说话类状态念完回 wait；`停留毫秒` 或「自动」4 秒后回 wait；
- 减弱动态时瞬到。

**关键：阶段的时长来自旧甲身体。**
- 反应半拍 320 毫秒；
- 正面姿势之间按「姿势边」图规划。手臂段的时长是 `max(460, 边毫秒和 × 1.25)`，按连续手臂曲线插值，中途被打断时取最近的姿势（`nearest`）重规划；关键帧段按每条边的毫秒。

原生引擎只看快照里的 `状态 / 阶段 / 目标 / 表情 / 眼相 / 口型 / 表情覆盖 / 静`（`HostEngine::state_change` 和 `target_pose`），但「什么时候稳态、什么时候报 settled、气泡留多久」都跟着这套时长走。

### 2.2 建议：在核心新加 `natsume_core::shell`

模块和 `play` 平级：

```text
shell/
  clock.rs     虚拟时钟：定时器按应到时刻排序，链式定时器从上一个的应到时刻起算（同 NatsumeClock.之后）；没有「速度」
  fsm.rs       状态机2.js 逐条移植：dispatch / request / 运行循环 / 到达 / 瞬到 / 取消；配置读 状态机2.json
  plan.rs      身体.js 规划 + 手部段，只留「正面」那一半（walk_* 状态和转向现在没人触发，见下），连续手臂 plan / sample / nearest 的数学
  bubble.rs    回话框逻辑：覆盖、静、新句、收起计时、念完再收（hold / release）、时间头文字；只出「内容 + 显示 / 收起」，不量尺寸
  face.rs      口型（逐字节奏）、自动眨眼（随机数可注入）、表情覆盖
  input.rs     单击 / 双击判定、tap.y、右键 y、⌥ 滚轮累积
  layout.rs    舞台、左、位、side、k、坐边下伸 → 窗口里的人物框、画布、气泡锚点、命中区（第 3、6 节）
  mod.rs       Shell：持有 HostEngine，自己实现 Host（不再要镜像）；对外 command(fn, arg) / input(事件) / tick(now) → 回报队列 + 画面状态
```

- **为什么放核心**：纯逻辑、可对照、能编 wasm；Windows 宿主直接复用。渲染器只管上屏和收事件。
- **只移正面那一半**：
  - `walk_right / walk_left` 只由 `idle_walk` 和 `api.走` 进入，现在 Lua 和插件都不发；
  - 走路由引擎做（M4b 已是）。

  所以转向、走路段不移。真收到 `idle_walk` 时照原逻辑「拒绝：没有可用路径」，记下来即可。这一点要在对照里确认。
- **数据**：
  - 需要 `状态机2.json` 全文，加上主清单里的 `连续手臂.姿势`（10 个姿势的五元数值）、`姿势`（哪些是正面姿势）、`手部切换.反应毫秒`；
  - 由 `生成桌面宿主.py` 另写一份小的 `语音助手/夏目外壳.json`（约 20 KB），渲染器 `load` 时一起读；
  - 不再内联 122 KB 的 `DATA`。
- **随机数**：眨眼用 `Math.random`，`shell` 用可注入的随机源（对照时固定种子、按调用次序对齐）。

### 2.3 验收：照 play 对照的做法

- **参考端用 Node，不用无头 Chrome。**
  - 五个控制脚本本来就支持 Node（`module.exports`）。
  - 模板里那段 `<script>` 从 `桌面宿主.html` 原文抽出来，配假 DOM 跑，同 `play-reference.js`：
    - 时钟用 `NatsumeClock` 手动 `推进`，每步 1000/60 毫秒；
    - `Date` 固定在 12:34；`Math.random` 用 LCG；
    - 气泡尺寸给一个确定的桩（比如按字数算），尺寸本身另做排版对照（见第 4.4 节）。
- **序列**：
  - 接口检查的 34 项，加上随机序列，比如 40 条；
  - 每条混合：`react` 各种 kind（带不带 text、quiet）、`turn` 全部事件（带对 / 错 / 缺轮次）、`say`、`mouth`、`face`、`holdBubble / releaseBubble`、`clearBubble`、`setScale / world / place / side`、`setDouble`，以及输入事件（单击、两次点间隔在阈值两侧、右键、⌥ 滚轮）。
- **逐条比**：
  - 每步的快照：状态、目标、阶段、表情、表情覆盖、会话轮次、眼相、口型、当前姿势；
  - 每条报给 Lua 的消息：`bubble`（这里比显示 / 收起和文字，不比宽高）、`line`、`settled`、`pos`、`tap / doubleTap / rightClick / scale`；
  - 引擎收到的每条 `state_change`。
- **要求全部一致**，同 play 对照（行为时序不变）。

---

## 3. 身体布局和镜头：最少要留什么

没有旧甲以后，只剩下面这些量（单位都是 1 倍点，舞台坐标从她那块屏幕的左边算起）。

| 量 | 含义 | 来源 |
|---|---|---|
| `舞台宽` | 屏宽 ÷ k | `world({w})` |
| `左` | 人物框左边缘在舞台里的 x | `world({x})` / `place({x})`（夹在 `[0, 舞台宽 − 框宽]`）、引擎的「放人」（`左 = at − 根偏`） |
| `位` | 窗口（镜头）里人物框对应的舞台 x，平时等于 `左` | 引擎「放窗」、`world / place` 后 `位 = 左`；变了报 `pos {x: 位}` |
| `k` | 缩放 | `setScale({k})` |
| `side` | 人物和气泡贴窗口左 / 右 | `side({left})` |
| `坐边下伸` | 扶边坐时窗口往下伸的量 | 引擎 `sit_extension`（不再要「钉画面」消息：渲染器直接让人物框底边 = 窗口底边 − 下伸·k） |
| 常数 | `框宽 118`、`框高 141`（含下安全边 2、上安全边 1）、`泡距 8`、`根偏 = 屏幕x(548) ≈ 59.990`、`脚底根 y = 框高 − 下安全边` | 写进 `夏目外壳.json`，ready 照旧报 `box / gap` |

`Host` 的读写不再经镜像：
- 窗位 = `位`；根位 = `左 + 根偏`；脚底根 = (`根偏`, `框高 − 下安全边`)；
- 框宽高 = 常数；zoom = `k`；dpr 由渲染器给。

`接地 / 着地点 / 锚点x / 镜像 / 帧` 这些只有旧甲用，全部不留。

窗口里的位置（渲染器按这个画、按这个判命中；W 是窗口大小，点）：
- 人物框 cam = `(side 左 ? 0 : W.w − 框宽·k, W.h − 框高·k − 下伸·k, 框宽·k, 框高·k)`；
- 人物画布 = cam 平移 `(左 − 位)·k`（只在躲边时不为 0）；
- 气泡 = `(side 左 ? 0 : W.w − 340, cam.y − 泡距 − 气泡高, 340, 气泡高)`。

这几条和现在 DOM 的 `right/left:0; bottom:…` 加 `#bubble bottom = 框高·k + 泡距` 等价。

---

## 4. 气泡

### 4.1 外观规格（`设计规范/生成/zhimo.css` + 模板 CSS + `bubble.js`）

| 项 | 值 |
|---|---|
| 宽 | 固定 340 点（`box-sizing: border-box`，不随 k 缩放） |
| 外框 | 2 点实线 `--zm-rule`，直角，无投影 |
| 底 | 毛玻璃：`--zm-bg` 42% 不透明 + 背后模糊 24 点 + 饱和度 1.3（`bubble.js`，11-07 用户调过两次） |
| 页头 | 「**夏目** · 02:11」：12/16，`--zm-muted`，「夏目」粗体 700，其余常规；时间取新句出现时的本机时间；内边距 上 12、左右 16、下 0 |
| 正文 | 14/20，常规 400，`--zm-fg`；内边距 上 4、右 16、下 12、左 56（正文起在 x = 56）；`white-space: pre-wrap`（保留换行和空格）、`word-break: normal`（英文单词不拆、汉字逐字断）、`overflow-wrap: anywhere`（长网址放不下才断）；可排字宽 = 340 − 4 − 56 − 16 = 264 点 |
| 字 | `Archivo, "PingFang SC", sans-serif`（Archivo 是装在 `~/Library/Fonts` 的可变字体；中文落到苹方） |
| 字的描边光 | `text-shadow: 0 0 2px` `--zm-bg` 80% |
| 高 | 2 + 12 + 16 + 4 + 20 × 行数 + 12 + 2 = 48 + 20·行数（一行 68 点） |
| 颜色 · 深（固定用这套） | bg `#151917`、fg `#efe6d2`、muted `#8fa294`、rule `#efe6d2`、accent-block `#38604f`、on-accent `#d9dfd3` |
| 颜色 · 浅（规范里有，现在不用） | bg `#f4ecdc`、fg `#1f2e28`、muted `#5a675d`、rule `#1f2e28`、accent-block `#2f5245`、on-accent `#f7f1e3` |
| 尾巴 | **没有**（直角方框） |
| 出现 / 收起动画 | **没有**：出现时先 `visibility: hidden` 量一帧、报尺寸，下一帧显示；收起直接隐藏。只有整体 `fade` 会带上气泡 |
| 位置 | 底边在人物框顶上方 8 点；`side` 左时左对齐，否则右对齐；不随 k 缩放 |

### 4.2 行为（原生·核 `bubble.rs`，逐条照搬）

- **`回话框(t)`**：
  - 静（启动器呼出、`react listen quiet`）时把 t 当空；
  - t 非空且有覆盖时换成覆盖；
  - 清掉 say 的收起计时。
  - t 为空：清覆盖和当前句，隐藏，报 `bubble {w:0,h:0}`。
  - 否则：新句（之前是隐藏的或文字不同）时重写时间头，显示，报 `bubble {w,h}`；新句再报 `line {text}`。
- **谁调 `回话框`**：
  - 状态机进状态时：有 `回话` 且不是「说话」类就出这句，否则收；
  - 说话类到达后出 `回话` 并按口型念，念完回 wait；
  - `say({text, hold})`：覆盖 = text，出这句，hold 毫秒（缺省 3000；Lua 传的是 min(hold, 2.5 秒)）后覆盖清空并收；
  - `react` 带 text：设覆盖；`turn listen_start`：清覆盖；
  - `clearBubble`：先 release 再收。
- **念完再收**（`bubble.js`）：
  - `holdBubble({ms})`：until = max(until, 现在 + ms)。这期间要收的先记着，到点且没有新句才真收、报 0。
  - `releaseBubble()`：until = 0，有记着要收的马上收。
  - Lua 自己也有一道「holdUntil 前 0.15 秒内的 0 不缩窗口」，原生以后可以删掉（核心保证 0 只在真收时报）。
- **尺寸**：w、h 由渲染器排版后得出（见 4.3），核心只管什么时候要报。
  - 报的时机改成「排好版再报」：核心把新内容交渲染器，渲染器量好后报 `bubble {w,h}` 给 Lua；
  - Lua 照旧据此算窗口；
  - 渲染器**在收到包含气泡的新窗口帧时，同一次 present 里同时换窗口大小和显示气泡**。这能根治 11-03 那次「气泡一出一收窗口晚一帧、她画偏」（见第 11 节第 7 条）。

### 4.3 原生文字选型：建议 Core Text（Mac）/ DirectWrite（Windows），不用 glyphon / cosmic-text

| | 平台原生排版（推荐） | glyphon + cosmic-text |
|---|---|---|
| 中文字形 | 系统的苹方 / 微软雅黑，和现在的 WebKit（底层也是 Core Text）一样 | 靠 fontdb 扫字体目录。**本机苹方在 `/System/Library/AssetsV2/com_apple_MobileAsset_Font8/…/PingFang.ttc`（macOS 27.2 实测），`/System/Library/Fonts` 里只有冬青黑、华文黑体**，扫不到就会换字；要手动指路径，系统更新后路径会变 |
| 渲染质量 | 系统抗锯齿和 gamma（深底浅字时的笔画粗细和网页一致） | swash 灰度抗锯齿、无 stem darkening，深底浅字会显得细、发灰，要人工调 |
| 断行 | 用 `CTTypesetter` / `IDWriteTextLayout` 加我们自己的规则：按 CSS `word-break: normal` + `overflow-wrap: anywhere` 找断点（英文按词、汉字逐字、放不下才拆词），交给系统量宽度 | 自带 UAX#14，和 WebKit 的中日文禁则也不完全一样，一样要对照 |
| Windows | DirectWrite（雅黑 / 等线），一套接口两份实现 | 一份代码 |
| 代价 | 每个平台一份「把一段文字画进 RGBA 位图」的薄实现（Mac：`CTFramesetter` → `CGBitmapContext`），约两三百行；文字只在新句时重画，开销忽略 | 依赖多，字形和观感要反复调 |

做法：
- 渲染器里定一个 `TextRaster` trait：输入是文字、字号行高、可排宽、颜色、粗细、描边光；输出是预乘 RGBA 位图加行数。气泡整块（页头 + 正文）画成一张纹理，wgpu 当一张图贴上；
- 角标同样做；
- 字体按 CSS 的级联：拉丁先 Archivo，中文苹方；Windows 上中文换成雅黑。

**毛玻璃另说**，见第 11 节第 2 条。Mac 上「背后的桌面模糊」只能靠窗口服务器：
- 公开 API：`NSVisualEffectView`（behindWindow），只能选材质，模糊半径、饱和度不能精确设；
- WebKit 自己用的是私有的 `CABackdropLayer`（带 gaussianBlur 24、colorSaturate 1.3 滤镜）。

上面那层再叠 42% 的底色和边框、文字纹理。Windows 用 DWM 的 acrylic（Win11 `DWMWA_SYSTEMBACKDROP_TYPE`），需要气泡单独一个窗口（见第 6 节）。

### 4.4 气泡验收

- **断行**：取一批句子，包括：
  - `japanese-lines.json` 的中文整句、`warmLines`、摸头句、状态回话；
  - 中英混排、长网址、带换行、全是标点的；
  - 约 200 句。

  用现在的 `桌面宿主.html` 在 WKWebView 里量（沿用原 `core/compare/画面对照.swift` 的做法：屏幕外 WKWebView 打开页面、自定义协议供资源、messageHandlers 回传结果；该文件 #104 删了，要看去 git 历史 ec14f7ee），得到每句的行数、每行起止字和 w×h；原生同样输出，**行数和每行内容要一致**。
- **外观**：同一批句子各截一张，和 WKWebView 并排，用户肉眼确认（毛玻璃那项用户必须看）。

---

## 5. 输入

### 5.1 现在怎么判

- **点击区是 `#cam` 这个矩形**（人物框 118×141·k），不看像素 alpha。透明处点也算点到她。
- 更要紧的是：WKWebView 的透明窗口**整窗都挡点击**，透明空白处点不穿（11-03 实测，所以气泡出现时多出来的那块也挡）。

| 事件 | 规则 |
|---|---|
| `down` | 左键在 cam 上按下（Lua 收到后开 eventtap 跟拖动，挪 ≥4 点算拖） |
| `tap {y}` | 单击后等「双击间隔」（`setDouble`，100–3000 毫秒，缺省 400；Lua 就绪时按系统双击速度送），没等到第二下才报；y = 点在 cam 里的高度比例，夹在 0–1，三位小数（Lua 用 0.42 分摸头 / 聊天） |
| `doubleTap` | 间隔内第二下（第一下不再报 tap） |
| `rightClick {y}` | 右键（也包括 ctrl+单击，WebKit 的 contextmenu 规则）；y 不夹 |
| `scale {step}` | 按住 ⌥ 滚轮：累积 deltaY，绝对值 ≥ 40 报一次，往上 step = +1，往下 = −1，然后清零；不按 ⌥ 不理 |
| 悬停 | 页面不判（这种窗口收不到 mouseleave），Lua 每 0.2 秒看鼠标 |
| 拖完松手 | 页面照样报一次 tap，Lua 0.8 秒内丢掉 |

### 5.2 原生怎么做

- **命中区**（`shell::layout` 算，渲染器用）：cam 矩形加上气泡矩形（显示时）。默认和现在一样只认矩形，不看 alpha。气泡上点不做事，但挡住，不穿透（和现在一样）。
  - 和现在的差别：窗口里 cam、气泡以外的透明处**改成穿透**（现在是挡的）。这是改进，但属于行为变化，列为第 11 节第 5 条。
  - 以后要按人物像素 alpha 判命中（点到她身边空白处穿透）也能做：渲染器有上一帧的画布，读一个像素即可。默认不开。
- **点击穿透**：
  - Mac 窗口平时 `ignoresMouseEvents = true`。渲染器每帧（或用鼠标移动的全局监听）看光标在不在命中区里，在就切成 false。这同 Hammerspoon 社区和 Electron `setIgnoreMouseEvents(forward)` 的做法。
  - Windows 用 `WS_EX_TRANSPARENT` 的切换，或分层窗口的 `WM_NCHITTEST`。
  - 不依赖「透明像素自动穿透」：Metal 层上不可靠，WKWebView 就是反例。
- **不抢焦点**：
  - 现在网页窗口是 `borderless + nonactivating`，点她不会让前台应用失去焦点；原生必须一样。
  - winit 开的是普通 NSWindow，点了会激活。需要换成**非激活的 NSPanel**（`NSWindowStyleMask.nonactivatingPanel`，`becomesKeyOnlyIfNeeded`），或者重写 `canBecomeKeyWindow = false`，再配 `acceptsFirstMouse = true`。
  - 这一项 winit 不直接支持，渲染器可能要自己用 objc2 建窗口，把 `CAMetalLayer` 交给 wgpu（raw-window-handle）。见第 11 节第 6 条。
- **事件判定**放在核心 `shell::input`：渲染器只交原始事件（按下 / 抬起 / 右键 / 滚轮带 ⌥、位置），判定照 5.1 逐条移植。
  - 滚轮方向：NSEvent 的 `scrollingDeltaY` 和 DOM `deltaY` 符号相反（开不开「自然滚动」也有关）。要实测对齐，以「往上滚 = 变大」为准。
- **拖动**：不变。渲染器报 `down`，Lua 开 eventtap。窗口在鼠标下面被挪动不影响全局 eventtap。

---

## 6. 窗口模型

**建议：Lua 看到的是「一个窗」，渲染器内部 Mac 上用一个系统窗口装人物和气泡，Windows 以后气泡另开一个系统窗口。**

- **为什么对 Lua 是一个窗**：
  - `natsume.lua` 的 `frame()` 已经算好「人物框 ∪ 气泡」的整窗（往屏幕中间那边长、气泡开着时锁住那边、躲边时不夹、坐边往下伸）；
  - 拎、甩、物理、滑上卡片、`glide`、roam 的 `slideWin`、各插件的「点在不在她身上」都按这个窗算。

  保持一个窗，这些都不用改。
- **Mac 一个系统窗口**：
  - 画面是 `CAMetalLayer`；
  - 气泡的毛玻璃是同一窗口里放在它下面的 `NSVisualEffectView`（或私有 backdrop 层）子视图，按气泡矩形摆；
  - 文字、边框、角标由 wgpu 画在气泡纹理里；
  - 命中区、穿透按第 5 节。
- **Windows**：DWM 的 acrylic 只能整窗开，所以气泡单独一个无边框窗，跟随主窗；Lua 侧（以后的 Windows 宿主）仍按一个逻辑窗。
- **Lua 侧「窗代理」**（`natsume/window.lua`，新）：

```text
local W = { f = {x,y,w,h}, lv = LEVEL.desktop, shown = false }
W:frame()        → 返回缓存的 f
W:frame(f)       → 存下，发 {"type":"window", x,y,w,h, level}（同一轮里合并成一条，60 Hz 的物理 / glide 也不会堆积）
W:level() / W:level(n)、W:show() / W:hide() / W:isVisible()   → 同上；show / hide 发 show / hide
```

  - `M.webview()` 返回它（名字先不改，各插件不用动）；
  - natsume.lua 里所有 `wv:frame / level / show / hide / isVisible` 不用改；
  - `NV.moved()` 不再需要；
  - 只有 `wv:evaluateJavaScript`（9 处）和 roam 的两处要换（见第 9 节）。
- **原子性**：渲染器收到 `window` 时，和同一轮里收到的气泡内容、`side`、下伸一起生效，同一次 present 画出来。这能消掉「窗口先变、内容晚一帧」的闪。

---

## 7. 口型和眨眼

**现状**：M4b 下口型其实已经到了原生，不是只驱动旧甲。
1. Lua 的 `mouth / speakLine` 调页面 `api.说话(text)`；
2. 旧挂载按逐字节奏改 `mouth`（同一时钟）；
3. `show()` → `报告` → 快照的 `口型`（closed / half / open）；
4. 薄壳把它推给渲染器，`HostEngine::state_change` 把它翻成 FaceConfig 的 `mouth: 闭合 / 半开 / 张开`。

眨眼同理：页面每 3–6 秒随机眨一次，14% 连眨，`眼相` 依次 blink_half → closed → half → open，相对起点 0、65、150、210 毫秒。这个值推给引擎；引擎自己的「auto 眨眼」因为快照总给 blink，所以不起作用。

**原生**（`shell::face`）：
- `说话(text)` 逐字照搬：
  - 标点 `，。！？、；：…` 闭嘴、占 260 毫秒；
  - 其他字按序号 n%3==0 张开、否则半开，95 毫秒后闭上，占 145 毫秒；
  - 最后 +120 毫秒结束（说话类状态在这时回 wait）。
- 新的一句打断旧的。
- 眨眼照搬，随机源可注入。
- 两者都直接写进 `shell` 给 `HostEngine` 的 FaceConfig（`mouth`、`blink`），不再绕快照字符串。
- 可选：以后改用引擎的 `blink: auto`（固定 4.2 秒周期，按表情行为能关），更省事。但节奏会变成规则的，要用户看过再定，先照搬。

---

## 8. 天气、角标、fade、setFacing、face、主题

| 项 | 现在 | 原生 |
|---|---|---|
| 下雨 `setWeather({kind})` | 人物框那块画布（框宽·k × 框高·k，贴 side 那边）：雨滴数 = 面积 / 9000，速度 180–300 点/秒，长 6–14，斜率 0.18，1 点线宽，颜色 `--zm-muted`，整体透明度 0.22，30 帧封顶；画在人物**上面**（DOM 次序在 cam 之后），气泡之下；不接鼠标 | 渲染器在人物画布之后、气泡之前画一层线段（实例化的短线），随机源本地；只在下雨时按 30 帧推进，没雨时不占帧 |
| 角标 `setBadge({n})` | 钉在气泡页头右边（上 12、右 16），内边距左右 4，底 accent-block、字 on-accent、12/16 粗体；只在悬停且气泡开着时显示 | 核心记 n 和 hover，渲染器画进气泡纹理（同 TextRaster） |
| `fade({to, ms})` | body 透明度 CSS 过渡（缺省 120 毫秒，ease），气泡也一起淡 | 渲染器整窗 alpha 动画（Mac `alphaValue` 或着色器全局 alpha），ease 曲线照 CSS `ease` |
| `setFacing` | 空壳（美术说正面不能整体镜像，等转头图） | 保留空壳 |
| `face({expr})` | `api.表情`：只在设它时的目标状态里有效，状态机换状态自动失效；只影响正面；快照带 `表情覆盖`，引擎的 followEvents 据此关掉 | `shell::face` 照搬（覆盖 + 覆盖于目标），直接写 FaceConfig |
| 主题 `setTheme` | 空壳，气泡固定深色（规范定） | 保留空壳；颜色常数取深色那套，浅色那套写进配置备用 |
| 减弱动态 | 页面 matchMedia | 渲染器读系统设置，变化时告诉 `shell` / `HostEngine` |

hs.canvas 的评估：
- 能画角标、文字、矩形，字也是系统排版；
- 但不能做背后模糊，是另一个窗口，和渲染器之间又有跨进程对齐的问题；
- 下雨要 Lua 计时器 30 帧推，会占 Hammerspoon 主线程（之前查过主线程卡顿）；
- 而且 Lua 层只能在 Mac 上用。

所以只建议继续用 hs.canvas 画调试和辅助的东西（落点影子、地面线段、roam 的速度线），**不承载她本身的任何画面**。

---

## 9. 协议（在 `render-protocol.md` 上扩展）

### 9.1 Lua → 渲染器

| type | 字段 | 说明 |
|---|---|---|
| `load` | `pack`；**新** `shell`：`夏目外壳.json` 的路径 | 装包 + 外壳配置（状态机、手臂时长、布局常数） |
| `install` | `启用`、`反馈表` | 不再带状态机配置、快照（都在渲染器里了）；装好后报 `ready {box, gap}` 和 `engine ready` |
| `natsume` | `fn`、`arg` | **网页 `window.natsume.<fn>(arg)` 的原样替身**。fn 包括：`react turn say mouth face setTheme setDouble setBadge setHover setWeather setFacing setScale world place side fade holdBubble releaseBubble clearBubble`，以及接口 1 指令 `walk stopWalk gesture feedback edge edgeGo lead land air sit sitGo sitDone setEnabled setInteraction`，以及调试用的 `试动作 / 试姿势`。Lua 的 `js(fn, arg)` 只换发送端 |
| `window` | `x y w h level` | 夏目窗口的屏幕框（Hammerspoon 坐标），这就是渲染器窗口本身；不再有 canvas |
| `show` / `hide` / `quit` | — | 同现在 |
| `status` | — | 回 `{"type":"status", 接口状态, state}`（检查、调试用） |

### 9.2 渲染器 → Lua

| type | 字段 | 和现在 |
|---|---|---|
| `ready` | `box {w,h}`、`gap` | 同网页 |
| `bubble` | `w`、`h`（0 = 收起） | 同网页；尺寸由渲染器排版得出 |
| `line` | `text` | 同 |
| `down` / `tap {y}` / `doubleTap` / `rightClick {y}` / `scale {step}` | | 同 |
| `settled`、`pos {x}`、`walk {state,x}`、`edge`、`sit`、`lead`、`engine` | | 同（M4b 已有一半） |
| `state` **新** | `状态`、`目标`、`阶段`、`会话轮次`、`气泡`（开着没）、`减弱动态` | 变了就推，Lua 缓存。取代 `api.快照().会话轮次`、roam 的 PROBE；`N.state()` 同步可读 |
| `hover` **新、可选** | `on` | 渲染器判到光标进出她身上时报，取代 Lua 的 0.2 秒轮询 |
| `metrics` / `warn` / `error` | | 同 |

废掉：`toNative`、`native`（M4a 帧描述）、`page`（放窗 / 放人 / 钉画面 / 忙）、`snap`、`layout`、`motion`、`clip / frame`（M4a）。M4a 的命令行对照工具（转储、核心对照）留着当测试用。

### 9.3 natsume.lua 的改动面（估）

1. `js()` 改成 `NV.call(fn, arg)`；
2. `wv` 改成窗代理；
3. 删掉注入：`injectModule / injectEngine / injectBubble` 和 ready 里的 `evaluateJavaScript`；
4. 9 处 `evaluateJavaScript` 改成 `NV.call`；
5. `turnNo` 改读 `state`；
6. `debug.engine / native` 改成重开渲染器；
7. 退回网页的分支先留一个开关（第 10 节第 3 步），用户认可后删；
8. roam：walk 改走 `N.walk` 的续走入口、PROBE 改成 `N.state()`、去掉 `api.速度`。

估计 natsume.lua 净减几百行，roam 改十来行。

---

## 10. 分工和顺序

### 10.1 分工

- **核心代理（我）**：
  - `natsume_core::shell`（状态机、规划、气泡逻辑、口型、眨眼、表情覆盖、输入判定、布局、Host 实现）；
  - Node 参考端和对照工具；
  - `夏目外壳.json` 的生成（改 `生成桌面宿主.py` 或另写一个脚本，要协调者同意改那个目录）。
- **渲染器代理（natsume-render）**：
  - 原生窗口：非激活面板、点击穿透切换、层级、全空间；
  - 收原始输入；
  - `TextRaster`（Mac Core Text）、气泡、毛玻璃、角标、雨、fade；
  - 窗口和内容同一次 present；
  - 新协议；
  - 读系统的减弱动态。
- **协调者**：
  - Lua（窗代理、`NV.call`、删注入、roam、`state` 缓存、退回开关）；
  - 集成、真桌面回归；
  - 删宿主页和生成脚本里的网页部分；
  - 文档。

### 10.2 步骤（每步能单独验收；网页一直留到最后一步才删）

| 步 | 谁 | 做什么 | 验收 | 能不能单独上线 | 量（估） |
|---|---|---|---|---|---|
| 0 | 协调者 | 修 M4b 的 `api.速度` 问题（第 11 节第 1 条） | 快走后看停留、口型时长正常 | 能，马上 | 小 |
| 1 | 核心 | `shell` 全部逻辑 + Node 参考端 + 对照（第 2.3 节），加单元测试 | 接口检查 34 项 + 随机 40 条逐条一致 | 不上桌面（纯库） | 1 轮（和 play 模块那轮相当） |
| 2 | 渲染器 | 气泡 / 角标 / 雨 / fade 的原生画法，`TextRaster`，毛玻璃两种做法各出一版；离线工具：给句子出图、出断行 | 断行对照 200 句一致；并排截图给用户看，定毛玻璃做法 | 不上桌面 | 1 轮 |
| 3 | 渲染器 + 核心 | 渲染器接 `shell`：新协议、非激活面板窗口、命中区和穿透、输入、同帧 present；`接口检查-原生.cjs` 改成不用网页 | 原生接口检查浅 / 深全过；合成点击、双击、右键、⌥ 滚轮、拖动、穿透（AX 命中测试）、不抢焦点（点她时前台应用不变） | 配合第 4 步上 | 1–1.5 轮 |
| 4 | 协调者 | Lua 改成窗代理和 `NV.call`，roam 等改动；配置 `native = "full"`，旧 M4b 和网页留作开关退路 | 真桌面回归：气泡出 / 收 / 念完再收、摸头 / 聊天分界、双击开启动器、右键菜单、拎甩落、坐卡片、站窗口、躲边、扶边坐、牵光标、走路、快走、换屏、改大小、开会藏起、全屏、深夜提醒、天气、角标、语音一轮 | 能（开关切换） | 1 轮 |
| 5 | 协调者 + 各代理 | 用户认可后删网页：宿主页、薄壳、`bubble.js`、`host-adapter.js`、现役 3.2.37 引擎、M4a 通道、退回分支；文档、`render-protocol.md` 改成新协议 | 内存、CPU 实测（目标：网页 282 MB 和 1.2% 消失，渲染器增加几 MB 以内） | 是最终形态 | 0.5 轮 |

不建议做「气泡先原生、网页还在」那种过渡态：要在网页和渲染器之间再搭一套气泡转发和尺寸回报，最后又要拆掉。改成第 1、2 步离线验收、第 4 步一次切换，第 4 步期间网页仍可一键切回。

---

## 11. 风险和要用户拍板的地方

> **用户 11-12 已定**：
> - 第 1 条已修（b0a47120）。
> - 第 3 条接受：网页和现役 3.2.37 一起删，三台 Mac 装机要编好渲染器。
> - 第 4 条按建议照搬旧甲时长（控制定）。
> - 第 5 条**按人物像素判命中**：点到她身上不透明处才算，身边空白处也穿透；气泡整块挡。
> - 第 7 条**恢复**启动器呼出时的「……嗯，你说。」气泡。
> - 第 9 条只去夏目宿主页，启动器、卡片、设置面板、右键菜单以后另议。
> - 第 2 条毛玻璃：11-12 用户看对比图（网页 / (a) / (b) 深浅底并排）后选 **(a) 公开的 NSVisualEffectView**（比网页暗、偏灰也接受）；不用私有 CABackdropLayer。

1. **（现存问题，建议现在修）M4b 快走后页面时钟不还原。**
   - 原因：roam 走着改目标时直接调 `api.速度(快)`。M4b 下页面不走路，`镜头` 不会在「停下」时还原速度。
   - 后果：状态机停留（比如「好了。」1.5 秒）、口型、眨眼会一直按快走倍数加速，直到重载。
   - 修法：薄壳里把 `api.速度` 换成空操作（或 roam 在 nativeHost 下不调）。改 plugins，所以由协调者做。去网页后这个问题自然消失，`shell` 的时钟没有速度。
2. **毛玻璃怎么做（要用户看图定）**：
   - (a) 公开的 `NSVisualEffectView`：稳定，但模糊和饱和度不能精确设，颜色和现在不完全一样；
   - (b) 私有 `CABackdropLayer`：和 WebKit 现在完全一样，但系统升级可能失效，要留 (a) 兜底；
   - (c) 不要毛玻璃，用不透明深底。

   第 2 步出 (a)、(b) 两版并排给用户看。
3. **没有网页退路**：删网页后，渲染器起不来（新机器没编、GPU 出错）她就不显示，只能发通知提示。现役 3.2.37 引擎（只能在网页跑）也一起删。三台 Mac 的装机脚本要保证编好渲染器。要用户确认可以接受。
4. **状态机时长照旧还是换**：方案是照搬旧甲的过渡时长（反应 320 毫秒 + 手臂路径），行为和现在一字不差、能逐条对照。另一种是改成「原生引擎的姿势过渡播完才算稳态」，更贴合现在看到的画面，但 settled、气泡收起的时机会变。建议先照搬，以后单独议。
5. **点击区**：现在整窗（包括透明处）都挡点击；原生默认只挡人物框和气泡，其余穿透。是改进，但是行为变化，要用户知道。另外问用户：要不要按人物像素判命中（点她身边的空白处也穿透）？
6. **不抢焦点**：winit 不支持非激活面板，渲染器可能要自己建 NSPanel 接 wgpu，工作量和风险在第 3 步。
7. **启动器呼出时的「……嗯，你说。」**：11-03 用户因为「气泡一出一收、窗口晚一帧、她闪一下」选了不出气泡（quiet）。原生能保证窗口和气泡同一帧，这个问题没了。要不要恢复出这句，问用户。
8. **字体**：
   - 拉丁字母用 Archivo，装在用户字体目录。另外两台 Mac 没装的话会退回苹方 / 系统字体，和现在网页的退法一样，但最好在装机脚本里装上；
   - Windows 中文用雅黑，观感会和 Mac 不同，到第 5 步（Windows）再请用户看。
9. **范围**：启动器、聊天卡、答案卡、设置面板、右键菜单也都是 WKWebView。「彻底去掉网页」是否包括它们？本方案只做夏目宿主页。它们是表单、长文本、可滚动的卡片，原生化的工作量比这次大得多，建议另议。
10. **Windows**：
    - 核心 `shell` 和渲染器能带过去；
    - 但 natsume.lua 这层（摆位、物理、脚下、卡片、声音、启动器）是 Hammerspoon 专有的。Windows 宿主要另写一个「Lua 层」。

    本方案把她自己的逻辑都放进 Rust，就是为了减少这部分的量。
11. **滚轮方向、双击间隔这类细节**：以真机实测为准。滚轮以「往上滚变大」对齐现在的手感。
12. **检查工具迁移**：`接口检查.js`（页面版）、`控制/` 下的各种页面检查会失效。接口检查只留原生版，`控制/` 的是旧甲时代的，按「旧版本只靠 git」直接删。
