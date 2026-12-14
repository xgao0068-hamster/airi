# 给美术：换用 Rust 引擎（WASM 包）的说明

> **11-12 JS 引擎已删**：`hammerspoon/plugins/动作引擎/` 里只剩转接——`require(…/动作引擎)` 和按那里的 `order.json` 注入照常能用（都会拿到这里的 `natsume-engine.js`）；网页应用页面里逐个写 `math.js` … 的 `<script>` 要换成下面那一行。下文的「JS 引擎」对比都是删之前做的。

11-12 用户定：动作引擎只留 Rust 一份，编成 WebAssembly 给美术工具用；JS 参考引擎（`hammerspoon/plugins/动作引擎/`）在大家换完以后删掉。
WASM 包对外还是原来那套名字（`NatsumeMotion.Model / Runtime / Player / createDebug / installHost / validate …`），用法不变，只是计算在 Rust 里。

## 1. 换哪个文件

只有一个文件：`engine/core/wasm/natsume-engine.js`（里面嵌着 WASM，不用另外拷 `.wasm`；网页应用和 Node 都能用）。

| 原来 | 换成 |
|---|---|
| Node：`require('…/hammerspoon/plugins/动作引擎')` | `require('…/engine/core/wasm')` |
| 网页应用：一串 `<script src="…/动作引擎/第三方/twgl.min.js">`、`math.js` … `宿主.js` | 一行 `<script src="…/engine/core/wasm/natsume-engine.js"></script>` |
| 按 `动作引擎/order.json` 往页面里注入（`page.evaluate`） | 引擎目录换成 `engine/core/wasm`（那里也有 `order.json`，只列 `natsume-engine.js`） |

从应用目录算的相对路径：`engine/core/wasm/natsume-engine.js`。
从美术工作区算的相对路径：`path.resolve(美术工作区, '../../engine/core/wasm')`。

**不想改脚本先试一下**：加一个预载，原来 `require(…/动作引擎)` 的地方自动拿到 WASM 包：

```bash
node -r ./engine/core/wasm/swap-engine.cjs 你的检查.cjs
NATSUME_ENGINE=js node -r …/swap-engine.cjs 你的检查.cjs     # 同一个脚本照旧用 JS 引擎跑，方便两边比
```

确认用的是哪个引擎：`NatsumeMotion.引擎 === 'rust-wasm'`（JS 引擎上没有这个字段）。

## 2. 一样的地方（已经对过）

- `Model.sample / drawables`：姿态和绘制项字段、次序、类型数组种类都同 JS；几何（positions / uv / indices / depth …）逐位相同；姿态里的 f64 数最多差 2.3e-13（最后几位）。
- `Runtime / Player`：action / pose / walk / stop / cancel / resetPose / playClip / seek / blendPose / reverseToIdle / setFace / setParameters / advance / frame / status / constraints / anchors，返回值和事件次序同 JS。`onEvent` 在推进中途同步回调，回调里可以再下指令（同 JS）。
- `createDebug`（调试挂载、WebGL 画面）：无头 Chrome 里 140 段 × 4 时刻 × 2 种缩放，0.3.8 和 0.3.9（真 PNG）各 1120 帧，像素 SHA 和 JS 引擎全部相同。
- `installHost / HostEngine`（宿主接口 1）：逻辑是 Rust 的宿主引擎，和桌面上跑的同一份；同一串指令和状态变化，日志和 JS 引擎相同（只有视图对象的键序不同）。挂在页面里时照样在 `宿主.人物框` 里放画布、用 WebGL 画；`外部渲染: true` 时照旧发 `native` 帧描述。
- 取消接续工具函数里要 Runtime 的那几个（`CancelTransition.plan / blend / blendCheck / physical / inputFace / constraints`）走 Rust，和 `Runtime.cancel` 同一份；纯比较的（`equal / difference / visibleDifference / sourceOf / validatePolicies`）还是 JS。
- 校验、数学、投影蒙皮工具函数、`imageReferences`、`unpackHostConfig`、`WebGLRenderer`、`createDebug`、约束 / 诊断 / 可见性：还是原来的 JS，一起打在 `natsume-engine.js` 里。

## 3. 不一样的地方

1. **没有了这些 JS 计算件**：`PoseSampler`、`FaceResolver`、`AttachmentGeometry`、`clipGeometry`、`clipProjected`、`FrameCache`。`model` 上也没有 `sampler / faces / geometry / compiled / meshes`（`roles`、`bones`、`order`、`slots`、`pack` 还在）。要裁面后的几何，用 `model.drawables(pose)`。
2. **`runtime.xxx` / `player.xxx` 这类内部字段是只读快照**：`state`、`sequence`、`route`、`pending`、`intent`、`phase`、`logical`、`poseName`、`activeCancel`、`lastCancel` 读得到，赋值无效；要改就调方法。能写的只有 `player.running`、`player.faceElapsed`、`player.base`。`runtime.defer / next / queue / event / performCancel` 这些内部方法没有。
3. **引擎自己生成的内部段**（取消退回、短过渡、快路接入）在 `player.state.internalClip` 上只有简表：`{毫秒, 事件, 运行约束, 最大播放速率, 继承表情}`，查看完整段可调用 `player.exportInternalClip()`，非内部段返回 `null`。导出的 JSON 含轨道、源采样和起始姿态，可直接交给原生核心重放。你自己传进去的内部段（`playInternal`、`sample(…, clip)`）拿回来还是原来那个对象。
4. **诊断回放**：`DiagnosticRecorder / replayDiagnostic` 是按 JS 引擎「什么时候读时钟 / dateProvider」录的，WASM 包读的次数和时机不同：JS 引擎录的日志不能拿 WASM 包回放，引擎自带的诊断回放检查在 WASM 包下有 2 条不过（读时钟次数、日志外继续推进不报错）。要用这个功能请提出来，再给 Rust 补。
5. **整份姿态做 SHA 的旧基线会对不上**：数值最后几位不同（见上），按数值容差比就一致；画面像素一致。
6. **装包慢一点**：`new Model(包)` 0.3.9 约 0.75 秒（JS 约 0.27 秒），之后每帧更快（见下）。同样内容的包再 `new Model` 不重复占内存。
7. **建好 Model / Runtime 之后改包或动作集**：
   - 换掉 / 加进 `包.动画[名]`（整个对象换）：`sample` 会用新的；新建的 `Runtime / Player` 也会用新的。已经建好的 `Runtime` 看不到之后加的段。
   - 在一个已有的段对象里**原地改**关键帧：看不到（JS 引擎第一次采样后也缓存了，同一个道理）。要改就换一个新对象，或者重新 `new Model`。
   - 改动作集对象（比如加取消接续声明）：下一次调用前会自动同步过去（同 JS 按引用读）。
8. **`onEvent` 回调里抛错**：这次推进先走完，回到你的代码时再抛出来（JS 引擎是推进到一半就中断）。
9. **宿主（installHost）**：
   - 宿主对象的回调（`发`、`放窗`、`快照` …）和 `engine.event` 里只能读状态（`e.mount.runtime.status()`、`player.state` 这类），不能再下指令（会报「宿主回调里不能再改引擎」）。要下指令，等这个回调返回以后再下。
   - `e.mount` 是同名的薄壳：`runtime`、`player`、`model`、`view`、`setView`、`setFace`、`draw`、`start`、`pause`、`step(ms)`、`advance(ms)`、`status()`；没有 `createDebug` 那套其他字段。`installHost` 不再调用 `E.createDebug`，脚本里把它换成桩的做法不起作用（用 `e.mount.step(ms)` / `e.mount.advance(ms)` 推进）。
   - 扶边坐时挪画布的钉画面（宿主页里的效果）没有做；`外部渲染` 会先发完整的 `clip` 定义，再发引用该段的帧。
   - `CancelTransition.plan / blend …` 的 `rt` 要用本包的 `Runtime`（`e.mount.runtime` 或 `new E.Runtime(...)`）。
   - `e.snapshot`（11-20 起）：给的是引擎读到的那几项——`状态 / 阶段 / 目标 / 静 / 表情 / 表情覆盖 / 眼相 / 口型`，没给的是 `null` / `false`，其他键不留；不再是你传给 `状态变化` 的原对象。
10. **阶段名要用引擎认得的**（11-20 起）：`runtime.start(路线)` 里每段的 `phase`、`runtime.quickLeadIn(…, 阶段, 逻辑段)` 的阶段只认 `停住 / 进入 / 退出 / 动作 / 行走 / 片段 / 探头`，别的会报「未知阶段：…」（原来照收，`status().phase` 原样显示）。不写 `phase` 照旧按「动作」。

## 4. 快慢和大小（0.3.9，本机 Node）

| | JS 引擎 | WASM 包 |
|---|---|---|
| 文件 | 22 个 JS | 1 个，1.3 MB（WASM 0.8 MB） |
| 加载 | 约 6 毫秒 | Node 约 8 毫秒，Chrome 约 8 毫秒 |
| `new Model`（0.3.9） | 约 0.27 秒 | 约 0.75 秒 |
| 每帧 `advance + drawables` 中位 / p99 | 0.57 / 1.8 毫秒 | 0.22 / 0.9 毫秒 |
| 单次 `sample` 中位 | 0.16 毫秒 | 0.03 毫秒 |
| 内存 | JS 堆 | WASM 约 75 MB（一个包），多建 Runtime 基本不涨 |

## 5. 遇到问题怎么办

1. 先用 `NATSUME_ENGINE=js node -r …/swap-engine.cjs 脚本` 跑一遍 JS 引擎、再不带它跑一遍 WASM，结果不同就是 WASM 包的问题。
2. 报错信息照旧是中文；`WASM 外观层不认识的调用：xxx` / `xxx is not a function` 多半是用到了第 3 节里没有的东西，看能不能换成公开方法。
3. 解决不了：在 GitHub 议题里写清楚「哪个脚本、怎么跑、两边结果分别是什么」，控制那边看。
4. 引擎有改动时控制会重新打包 `natsume-engine.js`；拿到新版不用做别的。

## 附：给维护者

- 打包：`engine/core/wasm/build.sh`（编 WASM，带 `--cfg nmw_js_events` 事件同步回调，单独的 `target/art`；再用 `bundle.cjs` 嵌进 `natsume-engine.js`）。
- JS 工具层在 `wasm/toolkit/`，JS 引擎删掉以前从 `plugins/动作引擎/` 同步：`wasm/sync_toolkit.sh`（`宿主.js` 不再同步，宿主接 Rust）。外观层（Model / Player / Runtime / HostEngine / 取消接续工具 → Rust）是 `wasm/appearance.js`，Rust 一侧是 `core/src/wasm.rs`（只用 play/ 的公开接口，不改宿主逻辑）。
- 对照：JS 引擎删了以后只用 `core/compare/regress.sh` 和 `core/compare/golden/` 比。
