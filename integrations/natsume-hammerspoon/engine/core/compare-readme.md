# natsume_core：夏目动作引擎的 Rust 计算核心

这个 crate 是夏目动作引擎本身（11-11 起从 JS 动作引擎移过来；JS 参考引擎 218aed9c 删了，现在没有 JS 版可以对照），分两层：
- **计算**：「每一刻该画什么」。装包、求姿态、五官、参数绑定、几何（刚体 / 网格 / 投影蒙皮 / 裁面）、内部段（源采样 / 反向 / 继承表情 / 起始姿态）。
- **播放调度**（`play` 模块）：播放器（段、循环、走路入口和收步、位置推进、自动眨眼）、动作集调度（路线、等待意图）、取消接续规划、宿主引擎（接口 1 的全部指令、回报、接口状态、倾听预算、帧循环和视图）。

它是纯 Rust 库：不依赖 objc、Metal 或窗口。原生渲染器按 Rust 库直接依赖它；给美术工具的 wasm32 包另有一层 `wasm` 绑定（`nmw_*`）。宿主抽象成 `play::host::Host` trait。网页宿主页去掉以后，原生程序直接实现它：

```text
let res = Resource::open(包路径)?;                    // 映射文件、流式解析、不读图（原生程序用这个）
let model = Rc::new(Model::new(res.pack)?);          // 或 Model::open(包路径)（不要动作集时）
let mut host = HostEngine::install(Box::new(我的宿主), EngineConfig { model, action_set: res.action_set, .. })?;   // 报 engine ready
宿主的脚底根 / 人物框尺寸变了（镜像是异步的，装时可能还没到）：host.layout_changed()
活动（走路 / 动作 / 空闲）：host.busy()                // 同接口状态里的「活动」
每个显示帧：if host.mount.frame_requested { host.tick(now) }
           let d = host.frame_desc();
           let frame = frame_engine.frame_for(&d.name, d.t, &d.face, d.clip.as_ref().map(|c| &*c.1))?;  // 交给渲染器
指令：host.command("walk", &参数)；状态机变了：host.state_change(&Snapshot { state, stage, target, eye, mouth, .. })
```

## 验收标准

**行为的规格是 `compare/golden/`，验收看 `compare/regress.sh` 全过。** 每次改 `src/` 都跑一遍（见下文「标准结果回归」）：
- 数值：全部 2042 个任务、13.6 万帧的姿态 + 绘制指纹逐位相同，抽样摘要在容差内；
- 播放调度：接口检查 + 随机序列，每步状态、每条事件 / 回报 / 帧描述 / 指令返回值逐条相同；
- 外壳：接口检查 + 随机序列，发给 Lua 的每条消息、帧描述、页面快照逐条相同。

有意改了行为（美术新包、修 bug、新功能）时：先看清回归报的不同是不是正是要改的，再按「有意改了行为时怎么更新标准结果」录新的标准，提交信息写理由。
标准结果里第一版是 JS 参考引擎录的（11-12），之后补的、改的是录时的 Rust 输出——它们固定的是「Rust 现状」，不是「JS 的答案」。

下面这些接口文档仍是规格的一部分：`../render-protocol.md`（渲染器 ↔ 核心）、`hammerspoon/plugins/natsume/action-engine-command-interface.md`（Lua ↔ 引擎，接口 1）、`hammerspoon/plugins/动作引擎/` 里的格式文档（骨骼包、投影蒙皮、取消接续契约……）。

### 历史：JS 参考引擎还在时的验收（11-11 用户定，11-12 最后一次结果；现在跑不了）

- 主标准是画面肉眼无差：同一个 WebGL 渲染器（render.js）分别画 JS 引擎和 Rust（wasm）算出的绘制项，逐像素比。只允许边缘抗锯齿那种差。
- 数值容差对照只是诊断工具：结构必须相同；数值 |差| ≤ 1e-4 × max(1, |JS|)。结构或数值对不上时，只要画面无差就不算问题。
- 不要求和 JS 逐位一致：三角函数用 Rust 标准库，允许编译器融合 FMA。

| 对照 | 范围 | 结果 |
|---|---|---|
| 画面对照（验收） | 941 例：140 段 × 5 个时刻，3 个循环段 × 24 表情 × 3 种眨眼 + 3 种口型，电子钟 4 个测试值；画布 472×564 | 941 例全部逐像素相同 |
| 数值诊断 | 136,171 帧：140 段 + 23 个循环段 × 80 组五官 + 参数覆盖 + 30 个内部段，17 毫秒步长 | 结构全部相同、全部在容差内；最大相对差 6e-8（f32 末位），见 `compare/results.txt` |
| 装包内存（原生，`bin/load_mem`） | 0.3.8 包，留着动作集（同渲染器进程）；量进程 footprint | 装包后常驻增量 199.5 MB → 34.5 MB，装包峰值 249 MB → 38 MB；malloc 在用 66.6 → 23.5 MB，块 33.7 万 → 1.5 万。见下文「装包内存」 |
| 播放调度对照（验收：行为时序不变） | 接口检查.js 的指令序列 1 条 + 随机指令序列 40 条，固定 1000/60 毫秒步长，共约 35 万条日志 | 41 条全部逐条一致：每步的段名、t、内部段、循环、倍速、世界位置、逻辑段 / 阶段 / 姿势 / 路线 / 等待 / 覆盖；每条引擎事件（cue / loop / complete / walk / cancel）、每条回报（pos / walk / edge / sit / lead / engine）、每个帧描述（段、t、内部段编号、五官、视图）、每条指令的返回值和末因；另外每条序列里挂载.js 写出的内部段（`$ref` 等原样）由 Rust 直接解析、在 JS 用到它的帧上比姿态（`play_check clips`），全部一致 |

| 外壳对照（验收：去网页第 1 步，行为一字不差） | 宿主页 桌面宿主.html 原文在 Node 假 DOM 里跑（状态机2、旧挂载、回话框、输入、bubble.js + host-adapter.js 同步装引擎），对 Rust `shell`；接口检查序列 1 条 + 随机 40 条（react / turn 全部事件与轮次 / say / mouth / face / 气泡留收 / 缩放 / 贴边 / 舞台 / 淡入淡出 / 角标 / 悬停 / 下雨 / 单击双击右键滚轮按下 / 减弱动态，夹着引擎指令） | 41 条全部 0 处不同：发给 Lua 的每条消息（bubble、line、settled、pos、walk、tap、doubleTap、rightClick、scale、down、engine、edge、sit、lead、ready）、引擎的每个帧描述和事件、每条指令返回值、每次变化的页面快照（含最近记录、当前姿势、路径、提示、眼相、口型）和页面状态 |

画面对照（`compare/画面对照.*`）、实时播放 / 外壳对照（`play_compare.sh`、`shell_compare.sh` 和两个 `*reference.js` 的 run）都要 JS 参考引擎或宿主页的 JS，已退役；画面对照的三个文件 11-20 删了（#104）。

## 架构（模块 → 职责 → 数据类型）

```
资源 JSON ──resource──▶ Pack ──model::new──▶ Model ──┬─▶ engine::FrameEngine（每帧，零分配）──▶ DrawFrame ──Rust 库调用──▶ 原生渲染器（renderer/）
 (夏目引擎资源/1)  (pack: 装包编译)  (geometry: 静态表+模板)   └─▶ Model::sample / drawables ──wasm（nmw_*）──▶ 美术工具（wasm/natsume-engine.js）

宿主（Host trait）◀──回报 / 帧描述── play::host::HostEngine ──▶ play::runtime::Runtime ──▶ play::player::Player
        └──指令 / 状态变化 / tick(now)──▶      （宿主引擎、倾听预算）    （动作集调度、取消规划）      （段、时间、走路、事件）
HostEngine.frame_desc()（段名、t、五官、内部段）──▶ FrameEngine.frame_for(..) ──▶ DrawFrame
```

播放层的事件是同步回调（和 JS 一样，回调里会接下一段、开始走路……）：会发事件的方法带一个回调对象（`PlayerSink` / `RuntimeSink`），回调拿到播放器、Runtime 的可变引用。宿主层所有逻辑写在 `Eng`（各部分可变借用的视图）上，回调里重新拼一个 `Eng` 继续跑。JS 的 `Promise.then` / `await` 用微任务队列模拟，每个对外入口结束前跑空。

| 模块 | 职责 | 输入 → 输出 |
|---|---|---|
| `resource` | 单入口解包：骨骼包、动作集、图片；inferActionSet | JSON 字节 → `Resource` |
| `pack` | 装包 / 编译：骨按拓扑序打平；槽、附件键换成整数下标；关键帧按列存（f64）；每段预算出要逐帧求值的骨；可分段装（`PackBuilder`） | JSON → `Pack` |
| `math` | 二维仿射、贝塞尔、关键帧存储（`TrackStore` + `Track` 句柄）、骨拓扑 | |
| `stream` | 流式解析：不建 JSON 树，直接读进紧凑结构（动画段、骨骼表、投影件大数组）；文本和 `&Value` 共用一套取值规则 | JSON → 紧凑结构 |
| `mapped` | 只读映射包文件（unix mmap；其他平台退回整读） | 路径 → 字节 |
| `jsmath` | JS Math.max / min 语义（NaN、±0）、clamp01；sin / cos / acos 用标准库 | |
| `sampler` | 求姿态：父局部绝对轨、槽轨、次序、位 | `Animation` + t → `PoseBuf`（复用） |
| `face` | 五官：表情配方、表情事件、眨眼、口型、visible、slotOverrides | `FaceConfig` → 编译成 `FaceState`；每帧改 `PoseBuf.slots` |
| `params` | 参数绑定：电子钟、电量 → slotOverrides | 动作集 + 段名 → 覆盖表 |
| `geometry` | 几何：刚体、网格 LBS + 形变、裁面；静态表 `StaticGeometry` | 姿态 → `DrawFrame` |
| `projected` | 投影蒙皮：三维关节 → 混合 → 投影 → 着色 | 写进 `DrawFrame` |
| `model` | 组合；内部段解析（`Model::resolve`）；JS 形状参考接口 | |
| `engine` | 帧引擎：每帧快速路径；和上一帧比，给变化位和要不要重画 | 段 + t → `&DrawFrame` |
| `play::player` | 播放器：当前段、推进、循环、事件、走路序列（转入 → 起步 → 循环 → 安全入口收步 → 转出）、世界位置、自动眨眼 | `advance_state(ms)` → 事件 |
| `play::runtime` | 动作集调度：动作 / 姿势路线、等待意图（`PendingFn`）、取消、参数覆盖、运行约束、锚点。阶段是 `Phase`、逻辑段是 `Logical`（对外仍写原来的中文字符串）；状态只能经 Runtime 方法改 | 意图 → 播放器 |
| `play::cancel` | 取消接续规划：原轨反向 / 播完原段 / 退出片段 / 同实体连续退回，端点判等 | 当前状态 → 内部段 |
| `play::catalog` | 动作目录：查表、参数绑定选段、宿主能不能播 | |
| `play::host` | 宿主引擎：接口 1 的指令、回报、接口状态、姿势类交互、反馈表、帧循环（降帧）、视图；`Host` trait（快照是 `Snapshot`，眼相 / 口型是 `Eye` / `Mouth`，状态机姿势表按状态取 `StatePoses`；JSON 只在 WASM 宿主和回归脚本的边界换） | 指令 / 快照 / tick → 回报 / 帧描述 |
| `play::listen` | 倾听预算：listen_start 后按 1 秒逻辑预算算倍速 | |
| `shell` | 宿主外壳（去网页第 1 步）：页面状态机（状态机2.js，只搬正面）、口型 / 眨眼 / 表情覆盖、回话框和念完再收、输入判定、身体布局最小集；装着 HostEngine，自己实现 `Host` | Lua 指令 / 输入 / 帧 → 给 Lua 的消息、帧描述、`View` |
| `wasm` | 给美术工具的 WASM 绑定（`nmw_*`，JS 外观层 `wasm/appearance.js` 调）：只做参数转换、数据打包；只在 `wasm/build.sh` 编 cdylib 时导出。原生渲染器不经它 | JS 入参 → 模型 / 播放 / 宿主引擎 |
| `canon` | 规范化字节流和指纹（对照用） | |
| `bin/check` | 数值诊断对照 | |
| `bin/bench` | 性能基准 | |
| `bin/play_check` | 播放调度回归：按序列脚本跑 HostEngine（假宿主），和标准日志逐条比；`clips` 子命令比挂载写法的内部段 | |
| `bin/shell_check` | 外壳回归：按序列脚本跑 `Shell`，和标准日志逐条比 | |
| `bin/load_mem` | 装包内存：装包前后进程 footprint、malloc 在用 / 块数（macOS） | |

依赖（都写在 Cargo.toml）：
- `serde_json`：解析 JSON。
  - `float_roundtrip`：数字和 JS 一样精确。
  - `preserve_order`：键序。
  - `raw_value`：按段解析。
- `serde`：只用它的反序列化接口：按段取原始 JSON 片段、流式访问器（`stream.rs`）。

`Model` / `FrameEngine` / 内部段里用的是 `Rc`（单线程）。要跨线程（比如渲染器把核心放到别的线程）时整体换 `Arc`，目前先不改（11-12 记一笔）。

### 优化，以及每条怎么关掉对照

| 优化 | 在哪 | 为什么 | 关掉 / 对照 |
|---|---|---|---|
| 按段解析 JSON，不建整棵树 | `pack::entries` | wasm 线性内存只增不减，峰值就是常驻；装包峰值从约 720 MB 降到约 150 MB | 无（行为相同） |
| 流式解析（动画段、骨骼表、投影件的顶点 / uv / 三角 / 蒙皮 / 法线） | `stream`、`PackBuilder::add_*_json` | 建 JSON 树会产生几百万个小块；macOS 的 malloc 释放后也不把小块区还给系统，footprint 停在解析时的高水位（`malloc_zone_pressure_relief` 还不回去，11-12 实测） | 无（同一套取值规则，数值 / 画面对照全同） |
| 映射文件装包 | `mapped::Mapped`、`Resource::open` | 整个读进堆的 119 MB 释放后 malloc 留着复用，footprint 一直多一百多 MB；映射的是干净文件页，不算 footprint | 用 `Resource::without_images(&字节)` |
| 动作集里 Rust 不读的键不解析 | `resource::UNUSED_SET_KEYS`（编排等） | 0.8 MB JSON、几万个小块 | 用 `without_images` |
| 附件解析完立刻编译、原始数据随即释放 | `geometry::GeometryBuilder`（`PackBuilder` 里） | 原始数据不会全部同时活着 | `Geometry::new(&pack)` 是一次编完的老路 |
| 共享数组按内容去重 | `projected::Interner` | 几十个手件姿态共用同一网格的 uv、索引、蒙皮表 | `Interner::off = true` |
| 关键帧按列存（时刻、数值 f64，曲线 u16，贝塞尔轨内去重） | `math::TrackStore` | 约 100 万个关键帧从约 62 MB 降到约 20 MB。曾试过数值存 f32，播放对照里发现取消规划按 1e-7 判端点相等会因此失败，已改回 f64 | 无 |
| 整包关键帧放几个大数组、各列按内容去重（11-12） | `math::TrackStore`（`Track` 只是位置） | 原来每条轨 4 个小块（约 22 万块）；7.2 万条轨里只有 2.6 万条不同，时刻列重得更多。20 MB → 11 MB，几个大块；全线性的轨不占曲线列 | 无（逐位相同） |
| 分段装包（头 / 每个槽的附件表 / 每段动画分开喂） | `pack::PackBuilder`、`wasm::nmw_builder*` | wasm 线性内存 160 MB → 74 MB | 用 `Pack::from_json` 整块装 |
| 投影蒙皮的蒙皮表存关节下标、打平 | `pack::ProjectedDef::{skin_start, skin}` | 每个影响省一个字符串、每个顶点省一个小块 | 无 |
| 投影件姿态表打平 | `ProjectedTemplate::{pose_weight, pose_mr}` | 原来每个姿态一张「关节名 → 移转」表 | 无 |
| 去重表只存哈希 | `projected::Interner`、影响组 | 原来装包期间每个共享数组、每个顶点的影响序列都多一份键拷贝 | `Interner::off = true` |
| 只逐帧求值有轨的骨及其后代 | `Animation::animated`、`sampler::sample_into` | 2305 根骨，待机只动 59 根 | 把 animated 设为全部骨 |
| 五官编译成槽动作表 | `face::FaceState` | 每帧不查字符串 | 无（`Model::sample` 走同一份代码） |
| 投影件按影响组混合矩阵 | `projected::solve_3d` | LBS 是线性的：Σw·(M v) = (Σw·M) v | 无 |
| 着色用伴随矩阵代替逆矩阵 | 同上 | 归一化后只差行列式符号，省 9 次除法 | 无 |
| 投影件三维部分复用 | `ProjectedTemplate::sample` | 外部骨相对锚骨不变时（待机整只手跟着身体动），只做最后一步 2D 变换。相对变换按 1e-9 相对容差判等 | `Geometry::set_projected_reuse(false)` |
| 退化三角 / 奇异矩阵检查只在 strict 时做 | `FrameEngine::strict` | 资产校验用；`Model::drawables` 默认开 | `engine.strict = true` |
| 每项变化位、整帧 redraw | `engine::diff` | 渲染器只上传变了的；画面不变时不重画 | 忽略 `changed`，每帧全传 |
| 「肉眼无差」不重画（默认关） | `FrameEngine::threshold`（`RedrawThreshold`） | 和上次真画的那帧比，位移 < 阈值、颜色类 < 半级就不画；比较在紧凑数据上 | `threshold = None` |

没有做 JS 那种「段 + 30 帧网格」的帧缓存：待机已到约 0.009 毫秒 / 帧，缓存只会多占内存。要加的话应该是 `engine` 外面独立的一层。

## 绘制数据（给渲染器）

### 静态表（装包后不变，上传一次）

`StaticGeometry`（`model.geometry.statics`；原生渲染器直接读）：
- `images[i]`：包内 PNG 路径（`部件/xxx.png`）。图编号就是下标。
- `attachments[k]`：全局附件编号 k。字段有：
  - 槽、类型（0 刚体 / 1 网格 / 2 投影蒙皮）、图、第二张图（形变）、背面图（投影件）、有没有亮度；
  - 有没有裁面（clipped）、未裁切时的顶点数；
  - uv（刚体 / 网格按顶点，投影件按角点）、uv2、背面 uv、面材质（按角点）；
  - 索引（u16）、遮挡索引（投影件的完整网格，深度预通道用）；
  - 投影件的「角点 → 顶点」表。

### 每帧（`DrawFrame`，`FrameEngine::frame` / `frame_for` 返回）

**绘制顺序：** `items` 按次序就是绘制顺序（从后到前），必须按次序画。渲染器可以把相邻同图的刚体合批。

**每项：**
- 全局附件编号、槽、透明度、形变 blend。
- `first_vertex` / `vertex_count`：在各缓冲里的范围。
- 投影件的深度范围（f64；深度测试对它很敏感）。
- 动态几何段（裁面后才有）。
- 变化位（`geometry::changed`）：POSITIONS / DEPTH_SHADE / MATERIAL / TOPOLOGY / NEW。

**缓冲：**
- `positions`：每顶点 x, y，f32 连续。模型坐标：原图像素，y 向下，世界原点在脚底根。
  - 换到屏幕：p × (zoom × dpr / 每点像素) + 根位置，同渲染.js 的 uScale / uRoot。
- `depth` / `shade`：每顶点 1 个，和 positions 同下标，只有投影件的范围有效。
- `dyn_uv` / `dyn_uv2` / `dyn_back_uv` / `dyn_surface`（和顶点同下标）、`dyn_indices` / `dyn_occlusion`（按段）：只有动态项（裁面后）用。

**投影件：**
- 没裁切时，位置 / 深度 / 亮度是每个三维顶点一份（不是每个角点）。
- 用静态表的「角点 → 顶点」展开：可以在顶点着色器里按顶点号取，或者在 CPU 上展开。
- 渲染要走投影件管线：先清深度 / stencil，再深度预通道（有遮挡索引就画遮挡索引），最后颜色通道（stencil EQUAL 0 / INCR，深度 LEQUAL 不写）。着色在线性光空间乘亮度。同渲染.js。
- 画面对照里漏了 `projected: true`，投影件按普通件画，手就亮了一截。这是渲染器接的时候最容易错的一处。

**redraw = false：** 和上次真画的那帧（上次给 `redraw = true` 的那帧）完全一样（停住、循环里的静止段），可以不重画。

**「肉眼无差」阈值（可选，默认关）：** `engine.threshold = Some(RedrawThreshold::pixels(0.05, 视图每模型单位多少像素))`。
- 和上次真画的那帧比：所有顶点（含投影件深度、深度范围）每个分量的差 < 位移阈值，不透明度 / 形变混合 / 亮度的差 < `level`（半级 = 0.5/255），项列表和裁面拓扑（动态 uv、索引）逐值相同 → `redraw = false`。
- 一点点攒的小位移会攒到超阈值时画（比的是真画的那帧，不是上一帧）。
- 要画时 `changed` 仍是逐值比的结果，按它更新的就是这帧的全部真实数据，不会越攒越偏。
- `engine.invalidate()`：下一帧一定画，所有项标成全变（换窗口、丢画面时用）。

**生命周期：** 缓冲在下一次 `frame` 前有效，预热后每帧零堆分配。

## 装包内存（11-12）

`bin/load_mem`（系统分配器，和渲染器进程一样）量进程 footprint（活动监视器同一个数）。0.3.8 包，装包后留着 Model 和动作集，等 3 秒、调 `malloc_zone_pressure_relief` 后再量：

| | 装包前的接法（11-12 提交 0b693e93 的核心） | 现在：`Resource::open` → `Model::new` |
|---|---|---|
| 装包后常驻增量（footprint） | 199.5 MB | 34.5 MB |
| 装包峰值（`/usr/bin/time -l` peak footprint） | 249 MB | 38 MB |
| malloc 在用 | 66.6 MB | 23.5 MB（关键帧 11 MB、各段骨槽表 4.4 MB、几何约 7 MB、动作集等） |
| 活着的堆块 | 33.7 万 | 1.5 万 |
| 装包耗时 | 约 450 毫秒 | 约 370 毫秒 |

旧接法（`fs::read` → `Resource::without_images`）用现在的核心是 160 MB：差的主要是整读进堆的 119 MB 被 malloc 留着。剩下约 11 MB 是解析时的高水位（各附件的小 JSON 树、编译临时数组），已经很小。
wasm 分段装包线性内存 74 MB → 52 MB；wasm 体积 407 KB → 527 KB（多了流式访问器）。

## 历史：JS → Rust 对照表

JS 动作引擎已经删了（218aed9c；`wasm/toolkit/` 里留着美术工具用的几个 JS 文件，不是引擎）。这张表只用来考古：老的提交、交接文档、美术记录里提到某个 JS 函数时，查它在 Rust 哪里。改行为以 Rust 代码和标准结果为准，不再「先改 JS、Rust 跟进」。

| JS 文件 / 函数 | Rust 模块 / 函数 | 备注 |
|---|---|---|
| math.js `identity/mul/point/det/inverse/matrix` | `math::{identity, mul, point, det, inverse, matrix}` | |
| math.js `bezier` | `math::bezier` | 36 次二分 |
| math.js `evaluate` | `math::Track::{eval1, eval2}`（关键帧在 `TrackStore`）、`TrackStore::att_at`、`math::evaluate_discrete` | 曲线：线性 / 阶跃 / 时间贝塞尔 |
| math.js `topology` | `math::topology` | |
| assets.js `unpackHostConfig` | `resource::Resource::{open, from_slice, without_images}` | 原生用 `open` |
| assets.js `inferActionSet` | `resource::infer_action_set` | |
| assets.js `validateActionSet` / `ActionCatalog` | 未移植 | |
| format.js `validate` | 未移植完整校验；`pack::Pack::from_json` 只查解析需要的 | 新增附件字段先加在 `pack::parse_attachment`；投影件的大数组字段在 `pack::HEAVY` / `parse_projected`（流式读） |
| format.js `imageReferences` | `geometry::StaticGeometry::images` | |
| 求值.js `PoseSampler.sample` | `sampler::sample_into` | 新增骨 / 槽轨类型：`stream::animation`（动画段访问器）+ `sampler` |
| 五官.js `FaceResolver.resolve` | `face::FaceState::{new, apply}`，选图在 `face::compile` | 新五官角色：`face::ROLES` |
| params.js `ParameterState` | `params::ParameterState::{update, overrides}` | |
| 运行.js `frame()` 拼覆盖 | `params::apply_overrides` | |
| 几何.js `AttachmentGeometry` 构造 | `geometry::Geometry::new` | |
| 几何.js `drawables` | `geometry::Geometry::build` | |
| 几何.js `clipGeometry` | `geometry::Clipper::flat` | |
| 几何.js `clipProjected` | `geometry::Clipper::projected` | |
| projection-skinning.js `compile` | `projected::ProjectedTemplate::compile` | |
| projection-skinning.js `sample` | `ProjectedTemplate::{sample, solve_3d}` | 着色 / 投影公式在 `solve_3d` |
| projection-skinning.js `poseAt/quatSlerp/globals` | `ProjectedTemplate::pose_at`、`projected::quat_slerp` | |
| projection-skinning.js `validate` | 未移植 | |
| 模型.js `Model.sample` | `model::Model::{resolve, sample}` | 起始姿态 / 源采样 / 反向采样 / 继承表情都在 `resolve` |
| 模型.js `Model.drawables` | `model::Model::drawables`（JS 形状）；每帧用 `engine::FrameEngine::frame` | |
| cancel-continuation.js `equal` | `model::js_equal` | 起始姿态判等 |
| 帧缓存.js | 不需要（见上文「优化」） | |
| render.js / gpu-cache.js | 不在本 crate；数据格式见「绘制数据」 | natsume-render 接 |
| 播放.js `Player`（play / playInternal / seek / pause / resume / setFace / setRate / switchSegment） | `play::player::Player` 同名方法 | |
| 播放.js `startWalk / stopWalk / shouldStop / enterStop` | `Player::{start_walk, stop_walk, should_stop, enter_stop}` | 走路规则改这里 |
| 播放.js `advance / advanceState / emitCues` | `Player::{advance_state, emit_cues}` | 推进循环；事件后用 `PlayState::serial` 判「状态换没换」 |
| 播放.js `motionAt / worldPosition / faceAt` | `Player::{motion_at, world_position, face_at_clip}` | 自动眨眼时序在 `face_at_clip` |
| 运行.js `Runtime`（event / next / start / defer / queue / leave / idleRoute） | `play::runtime::Runtime` 同名方法 | pending 闭包是 `PendingFn` 枚举 |
| 运行.js `action / pose / walk / resetPose / playClip / seek / reverseToIdle` | `Runtime::{action, pose, walk, reset_pose, play_clip, seek, reverse_to_idle}` | resetPose 的 {paused, keepWorld, rate} 是 `ResetOptions`；路线、等待意图、阶段 / 逻辑段 / 姿势只能经 Runtime 方法改，外部读用同名只读方法 |
| 运行.js `cancel / performCancel / finishWalkCancel / supersedeCancel` | `Runtime::{cancel, perform_cancel, finish_walk_cancel, supersede_cancel}` | |
| 运行.js `frame / overrides / constraints / anchors / status` | `Runtime::{frame, overrides, constraints, anchors}`；status 在宿主层 | |
| cancel-continuation.js `plan / segment / validatePolicies` | `play::cancel::{plan, segment, validate_policy}` | |
| cancel-continuation.js `sourceOf / constraints / inputFace / physical / difference / visibleDifference / equal` | `play::cancel::*`、`model::js_equal` | |
| assets.js `ActionCatalog`（action / pose / resolveAction / hostSupports） | `play::catalog::Catalog` | |
| params.js `ParameterState` | `params::ParameterState` | 本机时间由宿主给（`EngineConfig::local_time`） |
| 宿主.js `HostEngine` 构造（能力） / install | `play::host::{capabilities, HostEngine::install}` | |
| 宿主.js 各指令（walk / stopWalk / gesture / feedback / react / turn / place / world / edge / edgeGo / sit / sitGo / sitDone / lead / land / air / setEnabled / setInteraction / 试动作 / 试姿势） | `Eng::command_raw` 分发到同名方法 | 新指令加在这里 |
| 宿主.js `event / frame / 状态变化 / targetPose / showPose / exit / sitExtension / 接口状态` | `Eng::{event_raw, on_frame, state_change, target_pose, show_pose, exit, sit_extension, interface_status}` | |
| 宿主.js `installListenBudget` | `play::listen`（`Eng::listen_wrap` 等） | 包装的指令清单是 `WRAPPED` |
| mount.js `tick / holding / start / pause / setView / setFace / viewOf / drawExternal` | `Eng::{tick, holding, mount_start, mount_pause, mount_set_view, mount_set_face, view_of, frame_desc / draw}` | 帧描述判等直接比字段（`FrameDesc::same`），不序列化；宿主布局变了用 `HostEngine::layout_changed` |
| mount.js `serializeClip`（`$ref` / `$typed` / `$num`） | `Model::internal_clip_from_json` 直接认 | 非有限数取值在 `pack::num_value` / `stream::Num` |
| 宿主.js 挂载失败（等待意图里抛错） | **有意不同**：不让挂载失败，记 `rt.last_error`，经 `Host::send` 发 `{"type":"engine","state":"warn","why"}`，同一条只发一次 | 11-12 控制定 |
| 宿主.js `updateSitPin` 只在 `sitPin` 存在时动 | `HostState::sit_pinned`：只在 sit_pin_begin 到 sit_pin_end 之间每帧调 `Host::sit_pin_update` | |
| host-adapter.js 的宿主对象 | `play::host::Host` trait；外壳里的实现是 `shell::host::ShellHost` | |
| 宿主页模板（生成桌面宿主.py）`回话框 / 报告 / 镜头 / 放到 / window.natsume.*` / 输入监听 | `shell::Cx::{say_box, report, camera, place_at, page_command, input}` | |
| 状态机2.js `NatsumeStateMachine2` | `shell::fsm`（dispatch / request / #运行 / #到达 / #瞬到 / cancel） | `async #运行` 用「等哪个驱动」+ 微任务模拟 |
| 身体.js `规划 / 手部段 / 姿势路径 / 手臂到位`（只正面） | `shell::arm::{hand_segments, pose_path, arm_at}` | 走路、转向不搬 |
| 连续手臂.js `plan / sample / nearest` | `shell::arm::{plan, sample, nearest}` | |
| 驱动.js `NatsumeClock`、`反应 / 手臂 / 关键帧` | `shell::clock::Clock`、`shell::fsm` 的 driver_* | |
| mount.js `show / 快照 / 眨眼 / 说话 / 表情 / 减少动态` | `shell::Cx::{show, schedule_blink, speak, set_override, set_page_reduced}`、`Page::snapshot` | |
| bubble.js（念完再收） | `shell::Cx::{set_hidden, real_hide, hold_bubble, release_bubble}` | |
| constraints.js（制作侧语义约束、IK 检查） / affine-continuation.js（接续分支对齐） | 未移植 | 运行时不调用（JS 里只有制作工具用） |
| diagnostics.js / visibility.js / 帧缓存.js | 未移植 | 诊断回放、可见性探针是调试工具；帧缓存见「优化」 |

## 命令（每次改动跑一遍）

先取素材、定义资源路径（仓库里的 0.3.10 正式包，走 Git LFS）：

```sh
git lfs pull
cd engine/core
R=../../语音助手/美术工作区/outputs/桌面骨骼包/0.3.10/宿主入口.local.json
```

**标准结果回归**（验收，约 1 分钟；见下文「标准结果回归」）：

```sh
compare/regress.sh
```

**单元测试：**

```sh
cargo test --release --lib
```

**美术包**（`wasm/natsume-engine.js`；改了 `src/` 或 `wasm/appearance.js` 都要重编；`compare/regress.sh` 不经 `nmw_*`，美术那边的检查脚本要另跑）：

```sh
wasm/build.sh     # 带 --cfg nmw_js_events，导出只有 nmw_* 和 memory
node ../../语音助手/美术工作区/outputs/骨骼试点制作/截图快速退出-0.3.10/入口边界检查.cjs "$R"
node ../../语音助手/美术工作区/outputs/骨骼试点制作/截图快速退出-0.3.10/倾听密集检查.cjs "$R"   # 约 5 分钟
```

**性能基准**（每帧中位 / p99、每帧堆分配、装包峰值和常驻内存）：

```sh
cargo build --release && ./target/release/bench "$R" 20
```

**wasm32**（体积、Node 里的装包内存和每帧耗时；走美术包同一套 `nmw_*`：分段装包，每帧 `nmw_sample` + `nmw_drawables`）：

```sh
cargo rustc --lib --release --target wasm32-unknown-unknown --crate-type cdylib
node compare/wasm-benchmark.js "$R" target/wasm32-unknown-unknown/release/natsume_core.wasm 900
```

**装包内存**（macOS；装包前后 footprint、malloc 在用 / 块数）：

```sh
./target/release/load_mem "$R" new    # old = 整读进内存 → without_images 的老接法
```

**外壳配置**（宿主页的 状态机2.json、主清单的手臂姿势改了以后重新抽；要宿主页 桌面宿主.html 还在）：

```sh
node compare/shell-reference.js config shell.json
```

已退役（要 JS 参考引擎，跑不了）：`compare/play_compare.sh`、`compare/shell_compare.sh`（JS / 宿主页和 Rust 各跑一遍实时比）、`check verify` / `check diff` 和 `node compare/reference.js`（数值对 JS）。规格还在下文各节，回归工具沿用。

## 标准结果回归

`compare/golden/` 是引擎行为的规格：只跑 Rust，和存着的答案比。第一版是 11-12 JS 参考引擎退役前用它的输出录的；之后的更新（#65 换 0.3.10 包、#76 躲边、#90 抬头、#105 补随机序列）都是录时的 Rust 输出，固定的是 Rust 现状。哪条是谁录的看 `description.json` 和 `changelog.md`。

### 文件

| 文件 | 是什么 |
|---|---|
| `compare/regress.sh` | 入口：比、更新（zsh） |
| `compare/sequence.js` | 生成序列脚本：播放 / 外壳的接口检查、随机种子 N（不依赖引擎；从退役的两个参考端搬出来，输出逐字节同原来） |
| `compare/regress-tools.js` | brotli 压缩 / 解压（Node 自带，不用另装 xz）、资源 sha256、读写 description.json；不碰 JS 引擎 |
| `compare/regress-core/` | 单独一个小 Rust 包（`regress_num`，依赖 `natsume_core`，不改核心 src）：数值部分的录和比 |
| `compare/golden/description.json` | 录于、git、来源、资源路径和 sha256、shell.json 的 sha256、随机序列数、node 版本、理由 |
| `compare/golden/changelog.md` | 每次更新追加一行（时间、git、来源、理由） |
| `compare/golden/input/` | 录时的 `enabled.json`、`feedback-table.json`（播放 / 外壳读的名单）；比的时候固定用这两份，只测引擎，不随名单变 |
| `compare/golden/numeric/` | `tasks.json.br`（2042 个任务和段长、帧数）、`fingerprint.bin.br`（每帧 4 字节）、`sampling.json.br`（抽样帧的摘要） |
| `compare/golden/play/` | 接口检查 + 随机 1..20：`<名>.脚本.json.br`、`<名>.日志.json.br`（逐条日志）、接口检查和随机 1 的 `<名>.内部段.json.br`（JS 挂载写出的内部段和 JS 姿态，只能由 JS 录） |
| `compare/golden/shell/` | 同上（没有内部段） |

图片不存（画面对照要 JS 的 WebGL 渲染器，退役后没有；画面的输入就是绘制项，绘制项已经整帧进了数值指纹）。

### 各类存什么、怎么比

- **播放调度、外壳**：存完整日志（brotli 压缩，一条随机序列约 40–80 KB），比的时候 `play_check` / `shell_check` 拿它当参考日志（输出里还叫「JS 日志」），规则和原来的实时对照一样（条数、次序、字符串逐字，数值容差 1e-3×max(1,|x|)、窗位根位一档取整）。序列脚本也存着（随机序列种子 1..20，由 `compare/sequence.js` 生成），比的时候不用再生成。
  - 来源：接口检查、播放随机 1、外壳随机 2 / 3 是 JS 录的；播放随机 2 / 3、外壳随机 1 是 #76 重录的 Rust；随机 4..20 是 #105 补的 Rust（ec14f7ee 的输出，Linux 上录，和 Mac 上 Rust 录的日志逐字节一样）；外壳随机-4 是 #257 重录的 Rust（PR #245 起，坐着〔sitReady〕没收到 sit off 就来 lead on 时报 sit out 再拎起，原来回 lead no；生产 Lua 拖坐着的她总是先发 sit off / relocate，走不到这条，生产顺序由 `src/play/tests.rs` 两条「生产顺序_…」守着）。
- **数值（几何、姿态）**：一帧的规范化字节流平均约 1 MB，13.6 万帧整存要上百 GB；而且 JS 和 Rust 本来就只在容差内相同（逐位相同的帧是 0），存 JS 的哈希比不了 Rust。所以分两层：
  - **指纹**：每帧 Rust 的姿态流 + 绘制流做 FNV-1a 32（`指纹.bin`）。录的时候先 `check verify` 全量和 JS 比过、全部在容差内，才把这时的 Rust 输出当标准。比：逐位。抓「Rust 的输出变了」，哪怕一个顶点的末位。
  - **抽样摘要**（JS 端算的标准答案）：每个任务取第一帧、中间那帧、最后一帧（约 6000 帧），每条流按字段类（去掉方括号里的名字和数字，如 `第项[].positions`、`骨[].world`、`槽[].opacity`）记 个数、和、加权和（每个分量一个伪随机权 0.5–1.5，防正负抵消）、尺度 Σmax(1,|v|)，再加一个结构哈希（字段名、标签、字符串、布尔、下标、JSON 原文、浮点数组长度）。比：结构哈希逐位、个数相同、|和差| ≤ 1e-6×尺度（加权和 1.5 倍）。录的时候也拿 Rust 的摘要和 JS 的比过。
  - 读法：指纹不同、摘要都在容差内 → Rust 的数变了但离 JS 还近（多半是末位，比如换了编译器、改了运算次序），确认没问题就 `--更新`；摘要不同 → 结构或数值真的变了。
- **数值指纹和平台有关**：指纹是在 macOS arm64 上录的。三角函数走系统 libm、编译器可能融合 FMA，换到 Linux x86_64 跑（11-20 实测）13.6 万帧里只有 5 帧指纹相同，抽样摘要全部在容差内。所以数值回归要在 Mac 上跑才是逐位的；别的平台上「指纹不同、摘要都在容差内」是平台差，不是回归。播放 / 外壳日志不受影响（两个平台逐字节一样）。
- **大小**：数值约 0.8 MB；播放、外壳每条随机序列约 40–80 KB，接口检查约 0.4 MB。

### 现在这版标准结果

- 11-12 第一版：`compare/regress.sh --更新 --从HEAD --快 --允许不同 --随机 3 …/0.3.9/宿主入口.local.json`（JS 参考引擎录，时间紧只录了随机 3 条、`--快`）。录时的「已知不同」随后由 16bd03a1 修掉。
- 之后：#65 换 0.3.10 包（只重录 #76 改了行为的 3 条日志）、#90 抬头（只更新 111 帧指纹和对应摘要）、#105 补随机 4..20（`--来源 rust --只加序列`，见 description.json「序列补录」）、#257 外壳随机-4（PR #245 坐着直接被拎起，只换这一条日志，见 description.json「坐姿拎起修订」）。
- 验过能报出不同：标准里改一个帧指纹 → 「任务52 姿势.坐窗口边沿.停住：t=357 起帧指纹不同」；播放日志里改一个 t → 「第 11 条（T=100 frame）不同：.t」。
- 摘要的灵敏度有限：容差是 1e-6×Σmax(1,|v|)，位置这类一帧加起来尺度上百万，单个顶点差不到 1 个点摘要看不出来。细的改动靠指纹抓（逐位）。

### 怎么跑、怎么读

```sh
compare/regress.sh [资源.json]
```

依次：数值（全部帧指纹 + 抽样摘要）、播放 21 条序列 + 两条内部段、外壳 21 条序列。每条一行照实时对照的格式（「标准 N 条 / Rust N 条；比了 N 条，不同 N 条」）；有不同的列出前几处（播放 / 外壳是「第 k 条（T= kind）不同：…」，数值是「任务i 段名 face：t= 起帧指纹不同；抽样摘要 …」）。最后一行「回归：通过 X，不同 Y」，和「第一处不同」。有不同退出码 1。

先在仓库运行 `git lfs pull` 取得 0.3.10 回归包。默认从 `description.json` 的仓库内路径读取并验证 SHA-256，缺包、LFS 指针或摘要不符时退出。重新录制前先对比旧基线，确认行为差异后再记录变更依据。

### 有意改了行为时怎么更新标准结果

1. 先跑 `compare/regress.sh`，看清哪些变了、变得对（指纹不同而摘要在容差内的，确认只是末位）。
2. 更新：
   - `compare/regress.sh --更新 --来源 rust --理由 "…"`（在 Mac 上跑：数值指纹和平台有关）。任务清单、序列脚本、内部段沿用现有的标准结果，只换成现在 Rust 的输出；内部段（挂载写法）只能由 JS 录，和新 Rust 对不上的那条去掉并记进理由。只在确认新行为是对的时候用：之后它就是新的标准答案。要录已提交的版本、不要工作区里别人没提交的改动时加 `--从HEAD`（git archive 导出 HEAD 到临时目录，用这次工作区里的回归工具在那里录，写回工作区的 标准结果/）。
   - 只改了一部分（像 #65、#90 那样只有几条日志 / 几个任务变了）时，更稳的是只换变了的那几个文件，其余留着，在 `description.json` 记一笔修订、`changelog.md` 写一行。
   - 加随机序列：`--随机 N` 把缺的种子补上（脚本由 `compare/sequence.js` 生成）。只想加序列、别的都不动时加 `--只加序列`（不重录数值和已有日志，哪个平台都能跑）。资源换了（美术新包）给新的资源路径。
   - 历史：`--来源 js`（默认值，JS 参考引擎还在时用）以及配套的 `--快`、`--允许不同` 已经跑不了。
3. 提交：标准结果和引擎改动一起提交，**提交信息里写更新理由**（和 `--理由` 一样，changelog.md 里也有一行）。
4. 再跑一次 `compare/regress.sh` 确认全过。

## 外壳（`shell`，去网页第 1 步，11-12）

把宿主页（`语音助手/桌面宿主.html`）里除了画面以外的东西搬进核心，方案见 `../web-removal-plan.md` 第 2、3、7 节。旧甲、旧走路、转向不搬（走路由引擎做；`walk_*` 状态现在没人触发，真来了规划不出路，记「拒绝 没有可用路径」）。状态机的过渡时长照旧甲（反应 320 毫秒 + 手臂路径 max(460, 边毫秒和 × 1.25)），所以和网页一字不差。

### 配置

`shell.json`（`node compare/shell-reference.js config` 从宿主页内联的 DATA 抽出来，约 18 KB）：状态机2.json 全文、正面姿势、连续手臂的 10 个姿势值、表情名、站立帧、布局常数（框宽 118、框高 141、安全边、旧甲画布的 offX / s、根原 548、泡距 8、泡宽 340）。宿主页删掉以后这份就是来源。

`shell-patch.json`（11-12）：宿主页之外外壳要多认的——美术 0.3.8 的 9 个新表情（surprised、flustered、sad、wry、agreeing、dismissive、confused、teasing、laughing）和几个状态的表情（unclear → confused、failure → wry、praise → flustered）。`shell-reference.js` 抽配置和跑参考端时都先把它补进页面 DATA（新表情在旧挂载里照 normal 的五官画，甲藏着），所以 `shell.json` = 页面 + 补丁，新行为照样逐条对照（接口检查序列加了这三个反应和 face teasing / laughing，随机序列的 face 也会挑新表情）。改补丁后重跑 `node compare/shell-reference.js config shell.json`。

`shell.json` 里直接加、宿主页没有的（宿主页已删，参考端不认，`shell-reference.js config` 重抽会丢，重抽后要补回）：状态机 `study`（专注陪伴，#250；回话姿势 12-01 起由捧沙漏换成 0.3.17 的 `专注陪伴`，#236）；顶层 `姿势内动作`（#236，11-30）：`{姿势: [动作…]}`，引擎在这个姿势里播名单上的动作、播完回它的停住，被叫 / 拎起时先走动作集「取消接续」给当前段登记的路（`ShellConfig::pose_actions` → `Host::pose_actions` → play/host.rs `gesture`、`called_lead_in`、`lead`）；`姿势内动作说明` 只是说明。顶层 `返场段`（#280，12-02）：`{姿势: 段名}`，这个姿势进过一次以后再进走这一段、不走进入段（`ShellConfig::pose_returns` → `Host::pose_return` → play/host.rs `sync_return` → play/runtime.rs `set_return_target` / `next_enter_clip`；`react study` 带 `again` 时第一次就走它）；`返场段说明` 只是说明。顶层 `语音姿势`（PRO-564，12-09）：`{事件: 姿势}`，`turn listen_start` 的 payload 带 `ear` 的这一轮，listen_start 摆侧耳听、同一轮的 listen_end 摆等字（`ShellConfig::voice_pose` → shell/fsm.rs `dispatch` 算 `reply_pose`，`Fsm.ear_turn` 记这一轮）；顶层 `姿势直转`：`{从姿势: {到姿势: 段名}}`，停在从姿势要换到到姿势时播这一段、不经候命（`ShellConfig::pose_link` → `Host::pose_link` → play/host.rs `sync_return` → play/runtime.rs `set_link_target` / `run_pose`）；两项的 `…说明` 只是说明。改了 shell.json，`regress.sh` 会提示「core/shell.json 和录标准时不同」，外壳那几条序列不碰 study，照常比。

### 给渲染器的接口（`natsume_core::shell`）

```text
let mut sh = Shell::new(ShellConfig::from_json(&shell.json)?, Box::new(环境));   // 报 pos、ready
sh.install_engine(EngineConfig { model, action_set, enabled, feedback, local_time })?;   // 报 engine ready，按启用名单 setEnabled
每个显示帧：sh.frame()（= run_timeouts() + animation_frame()），然后 sh.drain()：
   ShellOut::Msg(m)   → 原样发给 Lua（type 和网页一样）
   ShellOut::Frame(f) → FrameEngine::frame_for(&f.name, f.t, &f.face, f.clip…) 画
   ShellOut::State(s) → 发给 Lua 缓存（{"type":"state",状态,目标,阶段,会话轮次,气泡,减弱动态}）
   ShellOut::Event(e) → 日志
Lua 的 {"type":"natsume","fn","arg"} → sh.command(fn, &arg)（返回值同网页，只记日志）
点到她（像素命中由渲染器判）→ sh.input(Input::Click { y }) / RightClick { y } / Down / Wheel { alt, delta_y }
   y = 点在人物框里离框顶多少点（人物框高 = 141·k）；delta_y 按 DOM 习惯，往下滚为正
系统「减弱动态效果」变了 → sh.set_reduced_motion(v)
画外壳：sh.view() → 气泡（时间、正文、宽高）、角标、悬停、下雨、fade、贴边、缩放、舞台宽、画布平移、扶边坐钉住
睡多久：sh.needs_frame()（引擎在播、手臂在动）为假时，按 sh.next_due() 最早的到期时刻再来
   或者 sh.wake_at()（11-12 待机按需唤醒）：下一次调 frame 最早什么时候有事做——None 什么都没排着，NEG_INFINITY 下一个显示帧就要，
   其余是 ShellEnv::now 的毫秒（页面时钟每帧监听、引擎要帧〔停住降帧时取 HostEngine::next_advance()〕、页面时钟定时器、setTimeout 里最早的）
```

引擎和网页参考的有意差别（11-12）：`world` 不清「窗口悬空」（air）和「牵光标」（lead）覆盖——这两个由 Lua 管进出（接口 4.3），落到 Dock 上沿时 Lua 先 placeAt（发 world）再 air off / land，原来 world 把覆盖清成候命、落地动作播不出来（用户报「没有落地动作」；3.2.37 的 world 也不动覆盖）。JS 参考引擎没改，`shell-reference.js`、`play-reference.js` 装引擎后按同样规则补了 `HostEngine.prototype.world` 再对照。

落地对齐（11-12，两边一起改：host.rs land / prep_left / land_rush，宿主.js land / prepLeft / rushLand）：牵光标松手后还没播到「等落地」就 land（掉得近、直接站上窗口）时，把剩下的空中准备加速追上（最多 3 倍，约 100 毫秒），到「等落地」还原倍速接理裙；land 可带 `毫秒` 预报离着地多久（来得及播完就不接，来不及按那个时长加速）。Lua 侧（natsume.lua simulate）：悬空那条提前 landLead=0.1 秒发 air off，让着地蹲稳里脚踩实那帧（约 102 毫秒）对上物理着地；牵光标那条松手时预报。验收：plugins/natsume/shell_bridge_spec.lua「落地对齐」5 条（小桥每帧给人物外框 bbox，量画面脚和物理脚）。

跳窗口和悬空开头（11-12 第二轮，两边一起改）：cancel.rs / cancel-continuation.js 把「同实体连续退回」的插值段抽成 `blend`（取消照旧用它，结果不变）；Runtime `blend_pose` / `blendPose`：从姿势进入段首帧缓到停住首帧再循环停住（对不上照旧 resetPose），段名 `内部.过渡`（runtime.rs BLEND_CLIP）；HostEngine air 的「直接」改用它，150 毫秒；exit 把过渡中也算已进入。air 不带直接时起跳段一开始播就发 `{type:'air',state:'jump'}`（air_jump / airJumpCheck，原姿势退出播完后在 Complete 里补发）。Lua jumpTo 等这条再原地蹲 hopCrouch=0.255 秒才起飞，飞完前 hopLead=0.1 秒发 air off。验收：shell_bridge_spec「跳到旁边的窗口」、「从窗口上掉」里的开头逐帧变化。

外壳小桥（`src/bin/shell_bridge.rs`，Lua 联调 / 离线复现用）：`__probe` 回 page、snap、iface（接口状态）、view；环境变量 `NATSUME_BRIDGE_FRAMES=1` 时每帧再写一行 `{"type":"__frame",name,t,view,bbox}`（bbox = 模型坐标的人物外框，查「变小」这类画面问题）。

`ShellEnv`（渲染器实现）：`now()` 单调毫秒、`wall()` Date.now、`local_hm()` 气泡时间头、`page_random()` / `engine_random()`、`measure_bubble(text)` 气泡排版后的尺寸（同步回填，外壳向上取整后报 bubble）、`device_pixel_ratio()`、`reduced_motion()`。

时间模型：页面时钟由 `animation_frame` 推进（每次最多 100 毫秒，按 1/60 秒一小步）。`frame` 可以调得稀（空闲时按 `next_due` 睡），睡醒时先按 100 毫秒一段补上时钟；只是驱动做完到下一段开始的那一下会晚到这一帧。和网页逐条一致的前提是 60 帧调用（对照用的是 `run_timeouts` + `animation_frame`，就是这么跑的）。

### 给 Lua 的接口（经渲染器转）

- 发：原来的 `window.natsume.<fn>(arg)` 全部改成 `{"type":"natsume","fn":<fn>,"arg":<arg>}`，名字、参数不变：react、turn、say、mouth、face、setTheme、setDouble、setBadge、setHover、setWeather、setFacing、setScale、world、place、side、fade、holdBubble、releaseBubble、snapshot，接口 1 指令（walk、stopWalk、gesture、feedback、edge、edgeGo、lead、land、air、sit、sitGo、sitDone、setEnabled、setInteraction），调试的 `试动作` / `试姿势`（arg `{name}`）。新加 `clearBubble`（原来的 `回话框('')`；Lua 的 `M.clearBubble` 照旧先 releaseBubble 再发它）。
- 收：消息 type 和网页一样（ready、bubble、line、settled、pos、walk、tap、doubleTap、rightClick、scale、down、engine、edge、sit、lead），另加 `state`（取代 `api.快照().会话轮次` 和 roam 的 PROBE）。
- 不再需要：注入 宿主适配*.js / bubble.js、`toNative` / `page` / `snap` / `layout` / `motion` 消息。

### 外壳回归的规格（`src/bin/shell_check.rs`；参考端 `compare/shell-reference.js` 已退役，序列脚本由 `compare/sequence.js` 生成）

- 参考端：宿主页的 7 段 `<script>` 原文在 Node 里跑（`vm.runInThisContext`，共用全局词法作用域），假 DOM 只给页面用到的那些（元素、样式、类、事件、getBoundingClientRect、MutationObserver……），气泡尺寸用确定的替身（每行 19 字，48 + 20 × 行数；真尺寸由渲染器回填）；然后照 natsume.lua 的就绪处理：setScale 2、host-adapter.js 装引擎（外部渲染）、bubble.js（这两个 11-12 去网页后从 hammerspoon/plugins/natsume/ 挪到 compare/reference-page/，只作对照）、setDouble 400、world、side。
- 时间：每步 T += 1000/60；一步里依次到期的 setTimeout（按到期时刻、先后）→ 这一刻的指令 / 输入 → requestAnimationFrame 回调（按登记先后，撤销的不跑）→ 记录；每个回调 / 指令之后跑完微任务。Date.now() = 基准 + T，performance.now() = T，本机时间从 12:34 起。
- 随机数：页面 Math.random 一条 LCG(777)（眨眼），下雨帧另一条，引擎 environment.random 一条 LCG(12345)。
- 记录：发给 Lua 的消息、引擎帧描述 / 内部段 / 事件、指令返回值；每步快照（除「时间」外有变化才记）、页面状态、接口状态。数比较容差同播放对照。

## 数值回归的规格（`canon.rs`、`compare/regress-core/`；任务清单原由退役的 `compare/reference.js` 生成，存在标准结果里）

### 任务清单

11-12 由 `reference.js tasks` 生成，存在 `golden/numeric/tasks.json.br`，回归直接读它。

| 类别 | 内容 |
|---|---|
| 140 段默认五官 | 每段默认五官 `{}` |
| 循环段 × 五官配置 | 23 个循环段，每段配 80 组：<br>· 24 个表情 × open / half / closed<br>· 3 个口型<br>· `{visible:false}`<br>· 不存在的表情 / 眨眼 / 口型<br>· 组合一例 |
| 参数覆盖 | 电子钟 4 段 × 4 个测试值 × 电量绿 / 红 |
| 内部段 | 7 段，每段生成：源采样、反向采样、嵌套、继承表情、起始姿态（命中 / 不命中各一） |

**时刻：** 0, 17, 34 … ≤ 段长，再补上段长本身。

### 每帧两段字节流

**值的标签**（1 字节）：

| 标签 | 含义 | 负载 |
|---|---|---|
| 0 | 缺 | 无 |
| 1 | null | 无 |
| 2 | 字符串 | u32 字节数 + UTF-8 |
| 3 | 数字 | f64 |
| 4 | Float32Array | u32 个数 + 数据 |
| 5 | Uint16Array | u32 个数 + 数据 |
| 6 | 布尔 | 1 字节 |
| 7 | 数字数组 | u32 个数 + f64×n |
| 8 | 其他 | JSON 文本 |
| 9 | 错误 | `ERR:` + 错误信息 |

**绘制流：**
- 先写 u32 项数。
- 每项按固定次序写 19 个字段：slot、key、type、image、opacity、positions、uv、indices、uv2、depth、depthRange、shade、backImage、backUV、surface、occlusionIndices、dynamic、image2、blend。
- 出错时写 u32 0xFFFFFFFF + 错误值。不能只看首字节：项数为 9 时首字节和错误标签 9 撞上。

**姿态流：**
- name、t。
- 骨（拓扑序）：world、local.x、local.y、local.rotation、local.scale。
- 槽（包内次序）：attachment、opacity、blend。
- order、position。
- face 的 expression / blink / mouth。
- missing、fallbacks。

**指纹：** 两路 FNV-1a 32（基数 0x811c9dc5 / 0x050c5d1f），后面接字节长度。

## 已知的数值差异来源（都不影响画面）

- **三角函数：** Node arm64 的 Math.sin / cos / acos 是 V8 内置的 fdlibm，被 clang 以 `-ffp-contract=on` 编译，`a*b+c` 融合成了 FMA。
  - Rust 标准库（系统 libm）约 3% 的输入在末位差 1ulp。
  - 11-11 实测：照 clang 融合规则写的 fdlibm 能做到 200 万组逐位相同，按新标准不再采用。
- **Math.hypot：** V8 先除以最大值、再做补偿求和；这里直接平方和开方。
- **投影件运算次序不同：** 按影响组先混合矩阵再变换，着色用伴随矩阵。末位不同。
- **WKWebView：** 里面的 JavaScriptCore 用系统 libm，本来就和 Node 不逐位一致。

## 播放调度回归的规格（`src/bin/play_check.rs`；参考端 `compare/play-reference.js` 已退役，序列脚本由 `compare/sequence.js` 生成）

- **脚本**：`{step, end, ops:[{at, cmd, arg} | {at, snap} | {at, reduced}]}`。
  - `接口检查` 按 接口检查.js 的次序排指令；原来「等到……」的地方换成足够长的固定等待。
  - `随机` 由种子生成：指令、参数、间隔、状态机快照（状态 / 阶段 / 目标 / 表情 / 眼相 / 口型 / 静）、减弱动态开关。
- **假宿主**（两边一样）：
  - 人物框 118×141；脚底根 (118×548/1075, 141)。
  - 放窗按 0.01 取整，变了才报 pos。
  - 状态机配置：idle / listen / process / speak / coffee / chin 六个状态。
  - 时钟 = 模拟时刻；随机数 = LCG（种子 12345）；本机时间固定 12:34；dpr 2。
- **每一步的次序**：先做到点的指令（指令返回后记日志，再跑微任务），再跑排着的 requestAnimationFrame（`tick(T)`），最后记一条状态。
- **比较**：
  - 日志条数、次序、字符串、布尔必须一样。
  - 数值容差 1e-3×max(1,|x|)；窗位、根位允许差一档取整（0.0101）。
