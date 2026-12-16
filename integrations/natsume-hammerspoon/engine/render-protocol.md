# 原生渲染协议

夏目的画面、宿主页逻辑（状态机、气泡、口型眨眼、输入判定）都在原生程序 `natsume-render` 里（crate `engine/renderer/`，wgpu：Mac 走 Metal，以后 Windows 走 DX12 / Vulkan；说明见 `renderer/readme.md`）。Lua 只发指令、摆窗。

> Lua 这一侧怎么用这份协议：夏目其余部分不直接拼下面的消息，只经「角色后端接口」（[`hammerspoon/plugins/natsume/character-backend-interface.md`](../hammerspoon/plugins/natsume/character-backend-interface.md)，PRO-718）；`native.lua` 是它现在唯一的实现。改这里的消息，要看接口那份是不是也要改。

> 11-12 删网页（82f77fb5）：M4a（网页引擎外部渲染、`frame` / `clip` 消息、渲染器窗口盖在网页窗口上）和 M4b（引擎在渲染器里、网页薄壳、`install` 带快照 / `cmd` / `snap` / `layout` / `motion` / `page` 回报、`host.rs` 镜像）连同网页一起删了，渲染器里也删了。旧协议看 git 历史（这一节以前的版本）。

## 进程和传输

- **启动**：`natsume.lua`（native.lua 外壳模式）用 `hs.task` 启动 `natsume-render --socket <路径> --shell`（路径纯 ASCII、放 /tmp 下）。渲染器起来先删掉旧文件再在这个 Unix 域套接字上监听，**只接一个连接**；收发都是一行一个 JSON（`\n` 分隔）。**连接断开 = Lua 那边停了 → 渲染器退出**，退出时删掉套接字文件。标准输出、标准错误只当日志。
  - 不用标准输入传消息：实测 `hs.task` 的 `setInput` 连续调用会互相覆盖、丢行。
  - 不带 `--socket` 时读标准输入、回报写标准输出，只为手测。
- **回报**（下面「去网页」一节之外渲染器自己的）：`{"type":"ready","images":N}` 装好包；`{"type":"error","why"}` 致命（Lua 发通知、提示跑 renderer.sh）；`{"type":"warn","why"}` 不致命（看不懂的行、未知 type……，只记日志）；`{"type":"metrics",…}` 每 10 秒左右一次：真画了几帧、每帧 render() 的 CPU 毫秒、核心算了几帧和每帧毫秒、判为不用画 / 跳过的帧数、已上传纹理字节和张数、Metal 显存（gpu_allocated）、调了外壳几次（shell_frames）。

## 去网页（`--shell`，11-12）：宿主页整个不要，外壳在渲染器里

渲染器带 `--shell` 起（`natsume-render --socket <路径> --shell`）：核心的外壳（`natsume_core::shell`：页面状态机、口型眨眼、气泡逻辑和念完再收、输入判定、身体布局，里面装着动作引擎）在渲染器进程里跑，取代网页宿主页、薄壳和 M4b 的镜像。Lua 侧是 `natsume/native.lua` 的外壳模式 + `natsume/shellwin.lua` 窗代理（开关 `config.nativeShell`）。`--shell` 现在只为和 Lua 的启动参数对上，不带也一样（11-12 删网页后只剩这一种模式）。

### Lua → 渲染器

Lua 连上先发 `status`。收到顶层 `interface: 2` 后，依次发 `load`（带 `shell`）、`install`、排队的 `natsume` 和最新一条 `window`。版本缺失或不等于 2 时，Lua 记「渲染器要重编」并停止连接。

| type | 字段 | 说明 |
|---|---|---|
| `load` | `pack`、`shell` | 装包（回 `{"type":"ready","images"}`），再按 `shell`（shell.json 路径）装外壳（外壳自己报 `pos` 和 `{"type":"ready","box","gap"}`——两条 ready 分开，Lua 按有没有 box 区分）。没带 shell 回 error |
| `install` | `enabled`（名单 `{actions, poses, interactions}`）、`feedbackTable`（原文对象） | 装动作引擎。外壳回 `engine ready`，带 `interface: 2` 和 `capabilities`。装不上回 `{"type":"engine","state":"failed","why"}` 和 error |
| `natsume` | `fn`、`arg` | 交给 `Shell::command`。动作与姿势调试用 `tryAction`、`tryPose`，段表和预览用 `segmentTable`、`trySegment`、`stopSegment`。`arg` 为 `[]` 等非对象时按空对象处理。 |
| `window` | `x y w h level`，可带 `above`、`followPointer`、`bubbleBelow`、`stayDesktop` | 人物框和气泡占据的面板，采用 Hammerspoon 坐标。above 指定要排在其上方的窗口。拖动中 followPointer 保留抓点。bubbleBelow 是在人物下侧给气泡和间隙预留的点数。stayDesktop = true：留在原桌面（#152 第二步），窗口不加入所有桌面、全屏应用里不出现；没带或 false 照旧加入所有桌面（旧 Lua 不带，行为不变）。只在变了时改窗口的空间行为，摆窗、显示之前改。 |
| `watchPointer` | `on` | 躲边探头或碰光标可触发时，复用已有近窗监听。光标在附近移动或进出附近时回传 `pointerMoved {x, y}`，坐标为主屏左上原点的屏幕点。 |
| `dragWindows` | `request` | 后台读取当前可见的普通窗口，回传同一请求号和按层序排列的几何信息。 |
| `show` / `hide` / `quit` / `status` | | status 回报引擎状态、最近一帧的段名和坐姿反馈、可见性、面板尺寸、气泡矩形，以及 `backing`：窗口点尺寸与倍率、surface 配置所依据的取样、已上屏纹理的点尺寸和倍率、画面图层的 frame / contentsScale / drawable / gravity。 |
| `test` | `input`（click / rightClick / down / wheel）、`y`（人物框高度比例）、`alt`、`dy`，或 `reduced` | 验收时模拟输入和减弱动态 |

Lua 发送 `feedbackTable` 前去掉 JSON 原文的换行符，再拼成一行 `install` 消息。直接拼原文能保留空对象 `{}`。

### 渲染器 → Lua

外壳原样转发 `ready {box, gap}`、`bubble {w, h}`、`line`、`settled`、`pos`、`walk`、`tap {y}`、`doubleTap`、`rightClick {y, screen, button}`、`scale {step}`、`down`、`engine`、`edge`、`sit` 和 `lead`。左键在人物身上按下后，松开时（不管松在哪）渲染器自己回 `up {screen: [x, y]}`；`status` 回报带 `pointerUp: true` 表示有这条（PRO-851）。没有自己监听鼠标的宿主靠它结束拖动。状态改变时发送 `state {state, target, stage, sessionTurn, bubble, reduceMotion}`。轮盘使用按下时的全局屏幕点 `screen: [x, y]`，`button` 是 `right` 或 Control+左键的 `left`。渲染器自身回报 `ready {images}`、`metrics`、`warn`、`error` 和 `status {interface, window, …}`。人物像素的命中变化会发 `hover {on}`，实际可见性变化会发 `presentation {visible, window}`。`window` 是面板的系统窗口号（NSWindow.windowNumber，Mac 以外是 null），Lua 拿它查 `hs.spaces.windowSpaces`，知道她在哪个桌面（#152）。Lua 用命中和可见性控制悬停反馈。

### 渲染器怎么画、怎么判（实现约定）

- 帧：外壳按 60 帧调（`Shell::frame`，同网页 requestAnimationFrame）；`needs_frame` 为假（引擎不在播、手臂不动）时按 `next_due` 睡。产出的 `Frame` 交 FrameEngine，照旧「肉眼无差不画」。
- 人物框：宽高 = 118×141·k（k = setScale），贴窗口底边，side 左贴左、否则贴右；画布 = 人物框横移 `canvas_dx·k`（躲边）；扶边坐期间人物框底 = 窗口底 − ⌈下伸·k⌉ − bubbleBelow，人物和气泡不动（同网页 钉画面）。下伸取「窗口里现在含着的」：外壳报 `sit ready {下伸}` / `out` / `no` 以后，Lua 马上改窗口大小，渲染器等这之后的第一条 window 才换下伸（最多等 1 秒），所以外壳的 view 和 Lua 的 window 谁先到都不跳。
- 气泡：外壳 view 里的正文和时间头，用第 2 步的 Core Text 画（宽 340，通常在人物上方 8 点，贴顶时可排在垂下的脚下侧 8 点，按 side 贴左右）；角标只在悬停且气泡开着时画在页头右边；毛玻璃是窗口里的 NSVisualEffectView。气泡出来时窗口还没长到放得下（Lua 收到 bubble 回报才改大小），先不显示，等窗口放得下（最多 250 毫秒）再显示。
- fade：整窗不透明度按外壳给的 (to, ms) 走 CSS ease。
- 下雨（setWeather rain → view.rain）：照宿主页 下雨帧 / 雨布——人物框那一块（⌈118·k⌉ × ⌈141·k⌉ 点，贴人物框底边、按 side 靠边），斜雨丝（--zm-muted、整块不透明度 0.22），雨丝数 = round(宽 × 高 / 9000)，每帧 dt = min(0.1 秒, 距上一帧)，最多 30 帧/秒。GPU 画（render/lines.rs，人物上面、气泡下面）；宿主页是 1 倍 canvas 上画 1 像素线再放大，所以雨丝是软的，这里用半宽 1.5 点的三角形横截面、总量同 1 点宽的线（11-12 和宿主页截图比：雨丝峰值、半高宽一致）。人物没变时只重新合成（不重画人物）。停雨清空、擦干净；没下雨时什么都不建、不醒。
- 按下与抬起均用人物不透明像素命中，气泡整块截住鼠标。双击还核对系统点击次数、位置、头或身体及画框。原生精确滚动按手势累积，松开 ⌥ 或收到结束事件即清空；设备没有阶段时用 200 毫秒空闲判断。按档滚轮每次只走一档。
- 减弱动态：装外壳时读系统设置，变了（NSWorkspace 通知）调 `set_reduced_motion`。

### 窗口（Mac）

- 渲染器的窗口换成**不激活面板**（NSPanel + nonactivatingPanel，自己用 objc2 开，winit 只跑事件循环）：点它前台应用不变，不进 ⌘Tab、没有 Dock 图标；透明、层级照旧。空间行为：Stationary | IgnoresCycle，window 没带 stayDesktop 时再加 CanJoinAllSpaces | FullScreenAuxiliary（每个桌面、全屏应用里都出现）；带 stayDesktop 时不加，窗口留在第一次上屏时的桌面（#152 第二步）。
- 窗口里自下而上：气泡毛玻璃 `NSVisualEffectView`（hudWindow、behindWindow、深色外观；用户 11-12 看图选的 (a)）→ 画面视图（收鼠标）。画面视图的根图层下挂渲染器自己建的 CAMetalLayer，wgpu 直接画进它；图层的几何和倍率只由渲染器设，不靠 KVO 跟根图层。
- 同帧：`--shell` 下 CAMetalLayer 开 presentsWithTransaction（wgpu 等命令缓冲排上后在当前 Core Animation 事务里 present）。收到 window 的那一轮里 setFrame、挪毛玻璃、按新尺寸画都在同一个事务，屏幕上一起变：窗口变大和气泡出现在同一帧，不会窗口先变、内容晚一帧。
- 画面几何（`renderer/src/backing.rs`）：窗口点尺寸和屏幕倍率一次取样，drawable 像素尺寸、图层 contentsScale、画布原点、命中图、气泡贴图都用这份取样。contentsScale 只在重配 surface 时按这份取样设，没有第二个来源。图层 frame 恒等于窗口，只随 setFrame 改；提交画面时不改任何图层属性，不依赖属性和新 drawable 同一刻上屏。窗口改尺寸前把 contentsGravity 设成人物所在的左下角或右下角，新纹理还没上屏时（含藏着、被挡住时改了大小）旧纹理按原尺寸显示，不缩放；只有已上屏纹理的倍率等于图层倍率时才贴角，否则用 Resize。换倍率时 contentsScale 和 gravity=Resize 在同一次重配里一起改。每次提交都核对窗口取样、drawable 和图层倍率，不一致时发 `warn` 并退回 Resize（宁可拉伸也不裁切）。已知残留：同一次 setFrame 既改尺寸又换倍率时，那次过渡会拉伸一下。`NATSUME_LOG_BACKING=1` 按时间线（单调毫秒和墙钟毫秒）打出摆窗、配置、换倍率、提交、取纹理失败、当场重画被跳过时的几何。桌面裁切回归（`desktop-visibility_native_spec.js`）同时断言 WindowServer 截图和 status 里的图层几何。

### 命中怎么判（实现约定）

- 她身上 = 画布 alpha > 约 0.1（8 位 > 25）；气泡矩形整块算命中。窗口平时 `ignoresMouseEvents = true`，光标在命中处切成 false，结果变了才切；按住鼠标期间不切。
- alpha 从「命中图」查：每画一帧、且光标在窗口附近（四周 120 点内）时，把画布异步拷回内存，下一拍取出（比画面最多晚一拍）；光标一动直接查内存。
- 光标位置：在窗口附近时装全局 + 本进程的鼠标移动监听（移过去马上点也来得及切）；在远处时卸掉监听，主循环最慢 100 毫秒看一眼光标位置，进了附近再装。

### 命令行（测试用）

- `natsume-render 对照 <转储> <输出>`：离屏画 `renderer/tools/dump.cjs` 的转储，每帧存 `.rgba`（预乘）和 `.png`。
- `natsume-render 播放 <转储> [帧率=30] [秒] [x y]`：窗口里循环播转储里 JS 算好的绘制项（只验渲染，不经外壳）；同时照样读标准输入的协议行（window 可带 canvas 试摆位）。
- `natsume-render 核心对照 <转储> <包> <输出>`：按转储里每帧的帧描述经核心重算再离屏画。
- `natsume-render 测速 <转储> [轮]`：离屏连画，报 render() 每帧 CPU。

## 画面一致性

- 几何由 `natsume_core` 算，和 JS 引擎在容差内一致（用户 11-12 定：不要求逐位）。
- 着色器照 `render.js`（WGSL）：预乘 alpha、普通件、形变件（uv2 + blend）、投影件（深度 + stencil 两遍、背图、逐顶点亮度）、`uClip` 世界裁切。照 GL 的帧缓冲朝向（第一行在下）画、resolve 后翻回，边缘采样点和 WebGL 一样。验收标准：肉眼无差、没有系统性偏差。
- 验收：`renderer/tools/compare.sh` 一条命令，16 帧同一组绘制项对 Chrome WebGL（ANGLE-Metal，同一块 GPU）。
  - MSAA 4 倍：每帧最大通道差 ≤ 2，差 > 2 的像素 0。
  - 默认 MSAA 2 倍：只在投影件（手）几何轮廓上每帧差 100–175 个像素（最大差 38–88），放大 5 倍看也分不出；其余帧差 > 2 的像素不超过 4 个。
  - 对 SwiftShader（软件光栅）：差异 95% 在边缘，和两个网页后端之间的差一样大。
