# natsume-render（夏目原生渲染器）

夏目的原生程序：用 wgpu 照 `hammerspoon/plugins/动作引擎/render.js` 画夏目，外壳（`natsume_core::shell`：宿主页的状态机、气泡、口型眨眼、输入判定）也在这个进程里跑；窗口是不激活面板，按人物像素判命中。协议见 `../render-protocol.md`。
11-12 删网页以后只剩这一种模式（`--socket … --shell`）；以前的 M4a（网页发帧描述、渲染器窗口盖在网页上）和 M4b（引擎在渲染器里、网页薄壳、`host.rs` 镜像）连同它们的工具都删了，看 git 历史。

验收标准：和网页 WebGL 并排比，肉眼无差、没有系统性偏差。在这个前提下尽量省 CPU、内存、GPU。

## 分层

上层只用下层的类型。平台无关的部分在库（`natsume_render`），平台和进程相关的在程序（`natsume-render`）。

| 层 | 文件 | 干什么 |
|---|---|---|
| 帧数据 | `src/frame.rs` | `Item`（一个绘制项，对应 JS drawables 的一项）、`View`（对应 mount.js viewOf）。`Cow` 约定：Borrowed = 数据源生命期内不变（常驻显存），Owned = 这一帧新算的 |
| 输入 | `src/input/core.rs` | 核心（natsume_core）：读包（核心 `Resource::open`，图位置另映射扫描）、`clip` 消息的内部段交核心解析、`frame` 消息 → FrameEngine（带重画阈值）→ `Item` |
| | `src/input/dump.rs` | JS 转储 → `Item`；读进来时做一次逐元素检查（`Item::validate`）。对照和播放用 |
| | `src/input/protocol.rs` | 协议消息类型（`In` / `Out`） |
| 资源 | `src/assets.rs` | 图从哪来（单入口包按文件偏移读 / 转储目录）、PNG 解码、预乘、可选降采样 |
| 渲染 | `src/render/mod.rs` | `Renderer::render(items, view, target)`、离屏 `render_offscreen`、`RenderOptions` |
| | `src/render/shaders.rs` | WGSL |
| | `src/render/textures.rs` | 纹理缓存（按需上传、超预算淘汰、绑定组缓存） |
| | `src/render/overlay.rs` | 叠加贴图（气泡）：翻转拷贝通道里画完人物后 1:1 叠上去，同一次 present |
| | `src/render/lines.rs` | 细线（下雨的雨丝）：每段一个实例、三角形横截面的软线，画在人物上面、气泡下面；人物没变时 `Renderer::recomposite` 只重新合成 |
| 命中 | `src/hit.rs` | 按人物像素判命中：命中图（画布 alpha，`Renderer::request_hit_map` / `take_hit_map` 异步拷回）查 alpha > 约 0.1、气泡整块挡、人物框里的高度比例 |
| 输入 | `src/input/pointer.rs` | 鼠标原始事件（按下 / 抬起 / 滚轮、光标进出、进窗口附近）；命中以后交给外壳的输入判定（app.rs `shell_input`） |
| | `src/render/upload.rs` | 每帧数据交给 GPU：直写环（默认）/ 暂存带 |
| 文字 | `src/text/mod.rs` | 去网页第 2 步：气泡规格（宿主页 CSS 原值）、纸墨深浅两套色、断行（CSS pre-wrap + word-break normal + overflow-wrap anywhere；断行机会用系统 UAX#14，ASCII 之间改用探出来的 WebKit 表）、`TextBackend` 平台接口 |
| | `src/text/mac.rs` | Mac 后端：Core Text（Archivo，中文落苹方）量宽、CFStringTokenizer 给断行机会、CGBitmapContext 画进预乘 RGBA（底色 42%、2 点外框、字的 2 点光、页头「**夏目** · 时间」、未读角标）。Windows 以后用 DirectWrite 实现同一个 trait |
| 变化判断 | `src/change.rs` | 和上次画的那帧比，肉眼无差就不画 |
| 程序 | `src/main.rs` | 命令行 |
| | `src/app.rs` | 窗口模式主循环：消息、摆窗、什么时候画；接外壳的产出和 view（人物框、气泡、下雨、fade）、命中图、输入 |
| | `src/shellrun.rs` | 去网页（`--shell`）：外壳（natsume_core::shell）要的宿主环境 `ShellEnv`（单调时钟、本机时间、两条随机数、Core Text 量气泡、倍率、减弱动态）和 60 帧 / next_due 的调度；app.rs 里接外壳的产出、view、输入 |
| | `src/transport.rs` | 套接字 / 标准输入 |
| | `src/platform/mac.rs` | Mac 专有：`NativeWindow` = 不激活面板（NSPanel，objc2 自己开，winit 只跑事件循环）；毛玻璃 NSVisualEffectView + 画面视图（收鼠标）；按命中形状切 ignoresMouseEvents，光标在附近才装鼠标移动监听；遮挡、换倍率通知；层级、空间行为、按 Hammerspoon 坐标摆窗；自己建、自己摆的画面 CAMetalLayer（倍率、sRGB、frame、gravity 都只在这里设，见 `src/backing.rs`） |
| | `src/platform/other.rs` | 只靠 winit 的兜底（没测过；不收输入、没有毛玻璃）；Windows 宿主时并列加 `windows.rs` |
| 工具 | `tools/dump.cjs` | 用 JS 引擎从包里挑帧转储（自动找形变件、投影件双面/亮度/遮挡索引、裁面、clip 裁切） |
| | `tools/web-compare.cjs` | 无头 Chrome 里用真的 render.js 画同一组绘制项（`GL=metal` 本机 GPU，默认 SwiftShader；`FRESH=1` 每帧新建渲染器） |
| | `tools/compare-pixels.cjs` | 逐像素比：差异像素数、最大差、边缘占比、平均偏差、质心偏移，可出差异图 |
| | `tools/compare.sh` | 画面对照一条命令：渲染器（JS 绘制项）、核心 + 渲染器（帧描述重算）两张表 |
| | `tools/lines.cjs` | 收真实台词（japanese-lines.json 的中文键、桌面宿主.html 状态机回话、Lua 里的中文句子 + 边界例），出断行对照用的句子表 |
| | `tools/BubbleWK.swift` | 断行参考（用户桌面上就是 WKWebView）：屏幕外 WKWebView 开真的 桌面宿主.html + natsume/bubble.js，逐句量气泡 w / h 和每行文字；`--ascii` 探 WebKit 的 ASCII 断行表 |
| | `tools/bubble-web.cjs` / `tools/bubble-measure.js` | 同上的 Chrome 版（Chrome 会收紧相邻的中文标点，和 WKWebView 不一样，只作旁证）；页面里的量法两边共用 |
| | `tools/compare-line-breaks.cjs` | 网页对原生：行数、每行断在哪、w / h 差 ≤ 1 点 |
| | `tools/FrostedGlassCompare.swift` | 短暂开测试窗口截一张：深 / 浅两种假桌面上，网页气泡、(a) NSVisualEffectView、(b) CABackdropLayer 三个并排（截完全关） |
| | `tools/panel_probe.sh` + `examples/panel_probe.rs` | NSPanel（nonactivatingPanel）接 wgpu surface：Hammerspoon 真点两下，看收没收到、前台应用变没变、透明处点击穿不穿 |
| | `tools/shell-bridge.cjs` | 去网页验收：Node 充当 Lua（照 native.lua 外壳模式的格式），实时跑核心对照的「接口检查」指令序列，和参考端（宿主页原文、虚拟时钟）发给 Lua 的消息按次序比（去掉 pos、气泡只比开 / 收）；窗口放在屏幕外 |
| | `tools/shell_accept.sh` | 去网页验收：真包 + shell.json；截图（人物、气泡、毛玻璃、角标）、同帧（录屏逐帧看窗口变大和气泡出现在同一帧）、下雨（和宿主页并排、雨丝峰值和宽度）、Hammerspoon 真点（只在用户空闲时，光标放回）、待机 CPU 和内存。开关：NO_TXN=1 关同帧对照、NO_PERSON=1 不画人物（只看雨丝）、NO_WAKE=1 用旧的外壳排法（待机 CPU 对照）、NO_SHRINKFIX=1 关旧画面保持原尺寸和当场重画（收起对照） |
| | `tools/collapse-bridge.cjs` | 「连续呼出启动器，她一下子变小」复现 / 验收：照 hookLauncher 次序（默认正式提裙礼：cancel + say + gesture，收起等礼做完再 cancel；参数 listen = 旧次序）连续呼出，照 Lua 改窗口，录屏逐帧数「变小的帧」；可加「呼出时整个盖住」「藏着的时候收起」两种 |
| | `tools/sit-edge-bridge.cjs` | 扶边坐验收：照 natsume.lua 的做法（收到 sit ready 往下伸窗口再 sitGo、收到 out 缩回再 sitDone）驱动 `--shell`，看屏幕上人物框顶有没有跳；Lua 立刻 / 晚 120 / 400 毫秒 / 1.5 秒回 window 各一遍（窗口在屏幕外） |
| | `tools/RainWeb.swift` | 下雨对照的网页那一半：短暂开透明 WKWebView 窗口，真宿主页 setWeather rain，截图 |
| | `tools/Backdrop.swift` | 验收时垫在夏目窗口下面的不激活面板：接穿透下来的点击（打印 CLICK）、上面画字和色块给毛玻璃糊 |
| | `tools/hit_probe.sh` + `examples/hit_probe.rs` | 按人物像素判命中的探路：软边圆 + 下层面板，真鼠标事件测准不准（透明处 / 中心 / 边上 alpha 0.43 / 0.04）、移过去立刻点的赛跑、读像素和命中图的用时和 CPU；对照 TRACK=poll / monitor、MAP=1（命中图）、HITTEST=1（重写 hitTest） |
| | `tools/measure_window.sh` | 播放模式（只画转储里的绘制项，不经外壳）的 CPU / GPU / 内存实测（不用 sudo）；含外壳的真实待机用 shell_accept.sh CPU |
| 测试 | `tests/assets.rs` | 预乘、降采样和正式包图片解码检查 |

在渲染器目录运行 `cargo test --test 资源 -- --ignored` 检查随桌面分发的素材。先在仓库运行 `git lfs pull`，也可以用 `NATSUME_PACK` 指定要核对的包。普通单测会明确标为忽略，单独运行时缺包会报错。

## 命令

```sh
cd engine/renderer
~/.cargo/bin/cargo build --release
~/.cargo/bin/cargo test --release                 # 资源层检查（包不在本机时自动跳过那一条）

# 画面对照（一条命令）：转储 → 网页画 → 原生画（JS 绘制项 / 核心重算）→ 逐像素比，打印两张每帧差异表
zsh tools/compare.sh                                   # 工作目录默认 $TMPDIR/natsume-对照；可加 NATSUME_MSAA=4 等开关

# 性能：画面（播放模式，只画转储里的绘制项）；含外壳的真实待机见下面 shell_accept.sh CPU
node tools/dump.cjs $TMPDIR/natsume-播放 播放
zsh tools/measure_window.sh $TMPDIR/natsume-播放 2           # 渲染器和 WindowServer 的 CPU、GPU，渲染器内存
target/release/natsume-render 测速 $TMPDIR/natsume-播放   # 离屏 render() 每帧 CPU + 变化判断跳帧数和画面误差

# 手测窗口
target/release/natsume-render 播放 <转储> [帧率] [秒] [x y]     # 同时读标准输入的协议行（可发 window 试摆位）
target/release/natsume-render --socket /tmp/x.sock --shell     # 正式方式（Lua 发 load 带外壳.json、install、natsume、window）

# 气泡文字（去网页第 2 步）：排版 + 出图；对照 WKWebView 的断行和尺寸
node tools/lines.cjs $TMPDIR/气泡/台词.json                              # 默认 200 句；第二个参数给上限（给大数 = 全部，11-12 共 454 句）
xcrun swiftc -O $PWD/tools/BubbleWK.swift -o $TMPDIR/气泡WK                 # 要用绝对路径编（找同目录的 bubble-measure.js）
$TMPDIR/气泡WK .. $TMPDIR/气泡/台词.json $TMPDIR/气泡/WK.json             # 第一个参数是 Hammerspoon-界面设计 目录
target/release/natsume-render 气泡 $TMPDIR/气泡/台词.json $TMPDIR/气泡/原生 20   # 原生.json + 前 20 句和多行句的深 / 浅 2 倍图
node tools/compare-line-breaks.cjs $TMPDIR/气泡/WK.json $TMPDIR/气泡/原生/原生.json

# 毛玻璃对照（屏幕左上短暂开窗 ~3 秒）、不激活面板探针（会动一下鼠标，测完放回）
xcrun swiftc -O $PWD/tools/FrostedGlassCompare.swift -o $TMPDIR/毛玻璃对照
$TMPDIR/毛玻璃对照 <Hammerspoon-界面设计 目录> <原生气泡 深.png> "<句>" <截图.png> [材质]
zsh tools/panel_probe.sh
zsh tools/hit_probe.sh                                            # 会动鼠标（测完放回），约 3 分钟

# 去网页（--shell）：外壳在渲染器里
node tools/sit-edge-bridge.cjs <包>                                       # 扶边坐不跳（约 40 秒，窗口在屏幕外）
node tools/shell-bridge.cjs $TMPDIR/外壳桥 <包>                         # 接口检查序列，对参考端逐条比，约 4 分钟（窗口在屏幕外）
zsh tools/shell_accept.sh 截图 同帧 下雨                              # 不动鼠标（下雨可加 NO_PERSON=1 只比雨丝）
zsh tools/shell_accept.sh 收起                                        # 不动鼠标：连续呼出启动器，窗口缩小时她不变小（含修前对照）
zsh tools/shell_accept.sh 点击 CPU                                    # 动鼠标：只在用户空闲 > 60 秒时跑；CPU 可加 NO_WAKE=1 对照旧排法
```

转储、截图、对照输出都只放本机临时目录，图片不进仓库（`.gitignore` 也挡了 png / rgba / bin）。

## 开关（环境变量，用来关掉某个优化做对照）

| 变量 | 默认 | 说明 |
|---|---|---|
| `NATSUME_SKIP_PX` | `0.05` | 变化判断的位移阈值（像素）。`0` = 每帧都画（核心那条路也是：只在逐值相同时跳） |
| `NATSUME_MSAA` | `2` | MSAA 倍数 1 / 2 / 4。网页是 4；设备不支持 2 时自动用 4 |
| `NATSUME_TEXTURE_MB` | `64` | 纹理缓存预算 |
| `NATSUME_UPLOAD` | 直写环 | `belt` = 每帧数据改走暂存带（多一次拷贝，Metal 驱动多占约 30 MB），对照用 |
| `NATSUME_LOG_LAYOUT` | 不设 | 设了就在标准错误打每次摆窗（窗口、人物框、屏幕上人物框顶；播放模式是画布矩形）和每 30 帧一次画了什么，排查窗口位置用 |
| `NATSUME_LOG_BACKING` | 不设 | 设了就在标准错误按时间线打画面几何：摆窗、配 surface、换倍率、提交新取样的纹理、取纹理失败、当场重画被跳过、几何不一致时各一行（单调毫秒和墙钟毫秒、屏幕、窗口点尺寸与倍率、surface 取样、图层 frame / contentsScale / drawable） |
| `NATSUME_DOWNSAMPLE` | `1` | 图降采样倍数。`2` 省约 3/4 纹理显存，但画面比网页略柔（头发线、眼线变细），默认不开 |

## render.js → 这里

JS 渲染改了，按这张表去对应的地方跟进。

| render.js 的行为 | 这里 |
|---|---|
| `getContext('webgl',{alpha,premultipliedAlpha,antialias,depth,stencil})` | `render/mod.rs` `ensure_canvas`：Rgba8/Bgra8 非 sRGB、MSAA（`RenderOptions::samples`）、`DEPTH_FORMAT` 深度 + stencil |
| `blendFunc(ONE, ONE_MINUS_SRC_ALPHA)`、关深度测试、关剔除 | `build_pipelines`：`over` 混合、`off` 深度状态、`cull_mode: None` |
| `UNPACK_PREMULTIPLY_ALPHA_WEBGL`、`texImage2D`、LINEAR、CLAMP_TO_EDGE、无 mipmap | `assets.rs` `decode_png` + `premul`（Skia 取整）；`render/textures.rs` `ensure`；采样器在 `Renderer::new` |
| `textureBudgetBytes`、`residentTexture`、`trimTextures` | `render/textures.rs` `budget` / `ensure` / `trim` |
| 顶点着色器 `p=aPosition*uScale+uRoot`，`uViewport` | `shaders.rs` `COMMON` 的 `place()`（y 取反 = GL 帧缓冲朝向，见下） |
| `uScale=zoom*dpr/density`、`uRoot=(rootX,rootY)*dpr`、画布 `round(width*dpr)` | `frame.rs` `View::resolve` |
| `uClip` 世界坐标裁切 discard | `shaders.rs` `clipped()` |
| `uAlpha = item.opacity * view.opacity`、`view.background` 清屏色 | `render()` 里 `Uniforms.alpha`、画布通道 `LoadOp::Clear` |
| 普通件 program | `shaders::plain` |
| 形变件 `blendProgram`（`mix(...,uBlend)`、`uv2`） | `shaders::mixed` |
| 投影件 `projectedProgram(dual, shaded)`：z 映射、背图、`a<1/255` discard、线性光乘亮度 | `shaders::projected`（z 按 `(z+1)*0.5` 换到 wgpu 的 [0,1]） |
| `drawProjected`：清深度/stencil、预通道（可用 occlusionIndices）、stencil EQUAL 0 + INCR 颜色通道 | `render()` 的 `Kind::Projected` 分支；清深度用 `shaders::RESET` 满屏三角形；管线在 `build_pipelines` 的 `pre` / `color` |
| render() 开头对每项的检查 | `frame.rs` `Item::validate`（输入层调一次）+ `check_shape`（每帧） |
| `GeometryBuffers`（按 slot+key 缓存、数组对象身份判断重传） | `render()` 的 `push_f` / `push_i` + `statics`（借来的数组按地址常驻） |
| 返回统计 `{drawCalls,triangles,...}` | `render::Stats` |

和 GL 不一样、特意处理的地方：

- **帧缓冲朝向**：GL 第一行在下。MSAA 采样点按帧缓冲坐标定，直接画会让几何轮廓（投影件的手）边缘差一个采样点。所以照 GL 朝向倒着画，resolve 后由 `shaders::BLIT` 翻回来并放到窗口里的画布位置。
- **CAMetalLayer 颜色空间**：wgpu 不标，P3 屏上偏艳；`platform/mac.rs` 每次配 surface 后（`surface_configured`）标成 sRGB。
- **WGSL 采样**一律 `textureSampleLevel(…, 0)`：没有 mipmap，结果相同，也不受统一控制流限制。

## 优化（为什么、怎么关）

| 优化 | 为什么 | 关掉 |
|---|---|---|
| 变化判断（转储播放在 `change.rs`；核心那条路用核心的 `FrameEngine::threshold = RedrawThreshold`） | 待机呼吸每帧最多挪 0.02 像素。和上次画的比，位移 < 0.05 像素、不透明度/权重/亮度差 < 半级就不画、不 present：120 帧里只画 29 帧。核心在自己的紧凑数据（按三维顶点）上比，判为没变时连绘制项都不转 | `NATSUME_SKIP_PX=0` |
| 帧描述合并 | 一轮事件里来了好几条 frame 只算最新的（读包那一秒积压的直接丢）；窗口不可画时不算 | — |
| 读包后 `malloc_zone_pressure_relief` | 想把解析剩下的空闲页还给系统；本机实测还回 0（新版 malloc 已经自己处理），留着无害 | — |
| MSAA 2 倍 | 只在投影件手指轮廓差一百来个像素，放大 5 倍看也分不出 | `NATSUME_MSAA=4` |
| MSAA 颜色和深度标 `TRANSIENT_ATTACHMENT` | 画完就丢；Apple GPU 上放片上内存，不占显存 | — |
| 图只记文件偏移 | 读包后常驻内存约 16 MB（原来整包读进来约 182 MB） | — |
| 纹理按需上传、CPU 端不留像素 | 只有画到的图占显存 | — |
| 每帧数据直写进 GPU 读的缓冲（`render/upload.rs`，3 块轮流用） | 11-12 查清「来源不明的约 36 MB 图形内存」：只要每帧命令里有拷贝（暂存带或 `queue.write_buffer`），Metal 驱动就多占约 30 MB，和拷多少无关（原生 Metal 小程序同样复现）。直写后图形内存 96 → 63 MB | `NATSUME_UPLOAD=belt` |
| 借来的数组常驻 | 核心模板里的 uv / 索引只传一次 | 交 `Cow::Owned` |
| 隐藏、被完全遮挡（窗口遮挡通知）时不画 | — | — |
| 外壳按 `Shell::wake_at` 睡（对齐 60 帧格子） | 停住待机时调外壳 600 → 300 次 / 10 秒，CPU 约 2.44% → 2.25%（11-12 交替各 3 轮） | `NATSUME_NO_WAKE=1` |
| 改尺寸前 gravity 贴人物框那个角（已上屏纹理倍率 = 图层倍率时）+ 摆窗改大小当场画 | 修「连续呼出启动器，她一下子变小」 | `NATSUME_NO_SHRINKFIX=1` |
| 低功耗 GPU（`PowerPreference::LowPower`） | 有独显的 Mac 用集成显卡 | — |

没做、权衡过的：

- **身体缓存成贴图、只画五官**：变化判断已经把待机时的提交降到约 1/4（真画约 7 帧/秒，每帧 render() 约 0.6–1 毫秒，合计约 0.5% CPU）。剩下的开销主要是每次提交 + present 的固定成本，身体缓存省不掉它；身体每帧也在动（虽然很小），缓存要跟着重画；还要多一套合成路径和一张画布大小的贴图。不做。
- **present 方式**：11-12 A/B（关掉变化判断、每帧都 present，各 3 轮 20 秒）：Fifo 5.4–6.2%、Immediate 5.8–6.2%、帧延迟 1 是 6.1–6.7%，都在噪声里，保持 Fifo + 帧延迟 2。CADisplayLink / 专用渲染线程没做：现在每秒只真 present 约 7 次，主线程上的这点工作不值得多一个线程同步。
- **内存（去网页待机约 135 MB，目标 120 MB）**：图形约 70 MB = Metal 驱动的固定开销约 40 MB（只要还在往 GPU 提交就占着，原生 Metal 每帧只清屏也是 39 MB；停止提交几秒后会放掉）+ 明确分配的约 28 MB（纹理约等于像素字节，待机这组 18.5 MB，加画布、缓冲；metrics 里的 `gpu_allocated`）；其余是核心模型和解析碎片（等核心代理的装包内存改进）。
- **压缩纹理（ASTC）**：要带编码器依赖。
- **降采样默认开**：肉眼能看出略柔。

## 依赖和用途

| 依赖 | 用途 |
|---|---|
| natsume_core（path，`../核心`） | 装包、求姿态、五官、几何（另一个代理维护，这里只读依赖） |
| memmap2 | 读包时把 125 MB 文件映射进来扫图的位置（干净的文件页，不算进程内存，扫完就放） |
| wgpu | 渲染（Mac Metal，以后 Windows DX12 / Vulkan），`util::StagingBelt` 上传 |
| winit | 事件循环（跨平台）；非 Mac 兜底时也开窗 |
| pollster | 同步等 wgpu 的设备请求 |
| bytemuck | uniform / 顶点数组按字节上传 |
| png | PNG 解码（图）、编码（对照输出） |
| base64 | 包里 data URL 解码 |
| serde / serde_json | 协议、转储、包的读取 |
| objc2 / objc2-app-kit / objc2-foundation / objc2-quartz-core / objc2-core-graphics（只 Mac） | NSWindow 设置、按 AppKit 坐标摆窗、CAMetalLayer 颜色空间；气泡画进 CGBitmapContext |
| block2（只 Mac） | NSEvent 鼠标移动监听、窗口通知要传 block |
| objc2-core-text / objc2-core-foundation（只 Mac） | 气泡文字：Core Text 排版量宽、CFStringTokenizer 断行机会 |

## 核心怎么接的

- `load`：`input::core::open_pack`：核心 `Resource::open`（只读映射、流式）+ `Model::new` + `FrameEngine::new`；图位置扫描（`Images::from_mapped`）另映射一次，用完就放。
- 外壳（load 带外壳.json 后 `Shell::new`）里的引擎交出帧描述（`ShellOut::Frame`，内部段对象直接带在里面）→ `FrameEngine::frame_for(段名, t, 五官, 内部段)`（五官变了核心才重新编译）→ `DrawFrame`。离线的 `核心对照` 命令另按转储里的段名和内部段 id 算（`CoreSource::frame` / `define_clip`）。
  - `FrameEngine::threshold` 设成 0.05 像素换算的模型坐标（`RedrawThreshold`），核心说 `redraw = false`（逐值相同或肉眼无差）就不转、不画、不 present；要强制重画调 `invalidate()`。
  - 否则按 `Model::to_js` 的规则转成 `Item`：静态表借用（常驻显存），每帧缓冲拷成 Owned；投影件没裁切时按「角点 → 顶点」表展开；**投影件一定标成投影件**。
- 换包时 `Renderer::forget_static()`（按地址常驻的模板数组作废）。
