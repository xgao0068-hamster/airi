//! 宿主引擎：接口 2 的指令、回报、接口状态（见 hammerspoon/plugins/natsume/action-engine-command-interface.md），加上挂载的帧循环和视图。
//!
//! - 宿主相关的一切（发消息、窗位、根位、快照、减弱动态、时钟、随机数……）抽象成 [`Host`] trait，原生宿主和测试宿主各实现一个。
//! - JS 里事件是同步回调、回调里又会调 Runtime / 播放器。这里所有宿主逻辑写在 [`Eng`] 上：它是对
//!   （宿主、挂载、宿主状态、Runtime、播放器）各自的可变借用；Runtime / 播放器回调事件时把它们自己交回来，
//!   再拼成一个 Eng 继续跑，所以回调里能做的事和 JS 一样。
//! - JS 的 `Promise.resolve().then(...)` / `await` 用微任务队列模拟：每个对外入口结束前跑空，先进先出。
use crate::pack_keys as pk;
use super::listen::ListenBudget;
use super::player::{Player, PlayerEvent, WalkOptions};
use super::runtime::{Logical, Phase, ResetOptions, RouteItem, RtEvent, Runtime, RuntimeSink};
use crate::face::FaceConfig;
use crate::model::{ClipRef, InternalClip, Model, ReverseSample, SourceSample};
use crate::Result;
use serde_json::{json, Map, Value};
use std::collections::VecDeque;
use std::rc::Rc;

pub const INTERFACE_VERSION: u32 = 2;

/// 宿主（接口第 3 节的 `宿主` 对象，加上环境：时钟、随机数）
pub trait Host {
    /// 宿主.发(消息)
    fn send(&mut self, msg: Value);
    /// 宿主.放窗(x)：窗口挪到窗位 x（宿主自己报 pos）
    fn place_window(&mut self, x: f64);
    /// 宿主.窗位()
    fn window_x(&self) -> f64;
    /// 宿主.放人(at)
    fn place_person(&mut self, at: f64);
    /// 宿主.根位()
    fn root_x(&self) -> f64;
    /// 宿主.脚底根() → (x, y)
    fn foot_root(&self) -> (f64, f64);
    /// 宿主.框宽 / 框高（没有给 None，按 118 / 141）
    fn frame_size(&self) -> (Option<f64>, Option<f64>);
    /// 宿主.快照()：状态机现在的状态和五官（引擎读的那几项）
    fn snapshot(&self) -> Snapshot;
    /// `宿主.状态机配置.状态[state]`：这个状态要摆的姿势（动作集姿势名）；没登记就给默认（都空，按候命）
    fn state_poses(&self, state: &str) -> StatePoses;
    /// 宿主.减弱动态()
    fn reduced_motion(&self) -> bool;
    /// 能在姿势 `pose` 里播、播完回到它停住的动作名单（#236，shell.json「姿势内动作」）。默认空：没声明的宿主行为同以前
    fn pose_actions(&self, _pose: &str) -> Vec<String> {
        vec![]
    }
    /// 姿势 `pose` 是不是保持姿势（PRO-635，shell.json「保持姿势」：状态机一直要、没有姿势内动作的姿势，如递茶；world 摆位置不 reset）。默认否
    fn pose_kept(&self, _pose: &str) -> bool {
        false
    }
    /// 姿势 `pose` 的返场段（#280，shell.json「返场段」：从候命直接接回这个姿势、不重做进入段里的事，如专注陪伴不重翻沙漏）。
    /// 默认没有：一律走进入段，同以前
    fn pose_return(&self, _pose: &str) -> Option<String> {
        None
    }
    /// 从姿势 `from` 直转到姿势 `to` 的段（PRO-564，shell.json「姿势直转」：不经候命）。默认没有：一律先退出再进入，同以前
    fn pose_link(&self, _from: &str, _to: &str) -> Option<String> {
        None
    }
    /// 状态 `state` 现在这一轮是返场请求的（#280：Lua react study 带 again，被叫 / 点她 / 重载后接着专注）：第一次进就走返场段。默认否
    fn state_again(&self, _state: &str) -> bool {
        false
    }
    /// 宿主.关呼吸()
    fn breath_off(&mut self) {}
    /// 镜头 zoom（牵光标回报按它换算成窗口点）
    fn zoom(&self) -> f64 {
        1.0
    }
    /// 显示密度（devicePixelRatio × zoom）
    fn display_dpr(&self) -> f64 {
        1.0
    }
    /// 环境：Date.now()（反馈冷却）
    fn now(&mut self) -> f64;
    /// 环境：Math.random()（反馈挑候选）
    fn random(&mut self) -> f64;
    /// 环境：单调时钟（倾听预算）
    fn clock(&mut self) -> f64;
    /// 扶边坐时把画面钉住 / 跟着更新 / 放开（宿主页里是挪画布和气泡；没有就不实现）
    fn sit_pin_begin(&mut self) {}
    fn sit_pin_update(&mut self) {}
    fn sit_pin_end(&mut self) {}
    /// 画面变了：这一帧要画什么（同上一帧一样时不调）
    fn on_frame(&mut self, _frame: &FrameDesc) {}
    /// 引擎内部事件（cue / loop / complete / walk / cancel），给日志和对照用
    fn on_event(&mut self, _e: &Value) {}
}

/// 宿主状态机快照里引擎要读的部分（#102：原来是宿主页 `api.快照()` 的整张 JSON 表，引擎按中文键取值）。
/// 宿主直接给这个结构；只有 WASM 宿主（JS）和回归脚本的输入是 JSON，经 [`Snapshot::from_json`] 换过来
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Snapshot {
    /// 状态（稳态时按它查姿势表）
    pub state: Option<String>,
    /// 阶段：没有或「稳态」时按 `state` 查姿势表，否则（过渡中）按 `target`
    pub stage: Option<String>,
    /// 目标状态
    pub target: Option<String>,
    /// 静：倾听时没在说话（有「等你输入」交互时摆等你输入）
    pub quiet: bool,
    /// 表情（没有按 normal）
    pub expression: Option<String>,
    /// 表情被页面覆盖着：五官不跟动作事件换表情
    pub expression_override: bool,
    /// 眼相（没有按睁眼）
    pub eye: Option<Eye>,
    /// 口型（没有就不管嘴，交给动作）
    pub mouth: Option<Mouth>,
}
impl Snapshot {
    /// 宿主页 / JS 宿主的快照 JSON（键：状态、阶段、目标、静、表情、表情覆盖、眼相、口型）→ 结构。取值规则沿用网页宿主：
    /// 阶段、表情、眼相、静、表情覆盖按 JS 真假；状态、目标有就按 JS 转字符串；口型 null 当没有
    pub fn from_json(s: &Map<String, Value>) -> Snapshot {
        let truthy = |k: &str| crate::face::truthy(s.get(k));
        let text = |k: &str| s.get(k).filter(|v| crate::face::truthy(Some(v))).map(crate::pack::js_to_string);
        Snapshot {
            state: s.get("state").map(crate::pack::js_to_string),
            stage: text("stage"),
            target: s.get("target").map(crate::pack::js_to_string),
            quiet: truthy("still"),
            expression: text("expression"),
            expression_override: truthy("expressionOverride"),
            eye: text("eye").map(|x| Eye::parse(&x)),
            mouth: s.get("mouth").filter(|v| !v.is_null()).map(|v| Mouth::parse(&crate::pack::js_to_string(v))),
        }
    }
    /// 引擎看到的快照（只有引擎读的那几项，按宿主的叫法写回；WASM 外观的 HostEngine.snapshot 用），键同 from_json
    pub fn to_json(&self) -> Value {
        json!({"state": self.state, "stage": self.stage, "target": self.target, "still": self.quiet, "expression": self.expression,
               "expressionOverride": self.expression_override, "eye": self.eye.as_ref().map(Eye::face_key), "mouth": self.mouth.as_ref().map(Mouth::host_name)})
    }
    /// 查姿势表用哪个状态：过渡中（阶段不是稳态）看目标，否则看现在的状态
    pub fn pose_key(&self) -> Option<&str> {
        if self.stage.as_deref().is_some_and(|x| x != "稳态") { self.target.as_deref() } else { self.state.as_deref() }
    }
}

/// 快照里的眼相 → 五官 blink
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Eye {
    Open,
    /// 半闭（五官按 blink_half- 开头的眨眼图）
    Half,
    Closed,
    /// 骨骼包眨眼表里的键，原样交给五官（认不出的五官记缺失）
    Key(String),
}
impl Eye {
    pub fn parse(s: &str) -> Eye {
        match s {
            "open" => Eye::Open,
            "half" => Eye::Half,
            "closed" => Eye::Closed,
            x => Eye::Key(x.into()),
        }
    }
    /// 五官的 blink 值
    pub fn face_key(&self) -> &str {
        match self {
            Eye::Open => "open",
            Eye::Half => "half",
            Eye::Closed => "closed",
            Eye::Key(k) => k,
        }
    }
}

/// 快照里的口型 → 五官 mouth（骨骼包口型表的键是中文：闭合 / 半开 / 张开）
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Mouth {
    Closed,
    Half,
    Open,
    /// 骨骼包口型表里的键，原样交给五官
    Key(String),
}
impl Mouth {
    /// 宿主的口型名（closed / half / open）；其余当口型表的键
    pub fn parse(s: &str) -> Mouth {
        match s {
            "closed" => Mouth::Closed,
            "half" => Mouth::Half,
            "open" => Mouth::Open,
            x => Mouth::Key(x.into()),
        }
    }
    /// 宿主的叫法（from_json 的反向）
    pub fn host_name(&self) -> &str {
        match self {
            Mouth::Closed => "closed",
            Mouth::Half => "half",
            Mouth::Open => "open",
            Mouth::Key(k) => k,
        }
    }
    /// 五官的 mouth 值（口型表的键）
    pub fn face_key(&self) -> &str {
        match self {
            Mouth::Closed => "闭合",
            Mouth::Half => "半开",
            Mouth::Open => "张开",
            Mouth::Key(k) => k,
        }
    }
}

/// 状态机里一个状态要摆的姿势（动作集姿势名）：先「姿势」，没有 / 不能用就「备用姿势」，再不行候命
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct StatePoses {
    pub pose: Option<String>,
    pub fallback: Option<String>,
}
impl StatePoses {
    /// 宿主.状态机配置 JSON（{状态: {名: {姿势, 备用姿势}}}）里取一个状态；姿势不是字符串的当没有
    pub fn from_json(sm: &Value, state: &str) -> StatePoses {
        let c = sm.get("state").and_then(|x| x.get(state));
        let g = |k: &str| c.and_then(|c| c.get(k)).and_then(|v| v.as_str()).map(String::from);
        StatePoses { pose: g("poses"), fallback: g("fallbackPose") }
    }
}

/// 一帧交给渲染的描述（外部渲染：段名、时刻、内部段、五官、视图；渲染器怎么用见 render-protocol.md）
#[derive(Clone, Debug)]
pub struct FrameDesc {
    pub name: String,
    pub t: f64,
    /// 内部段：(编号, 段)；同一个段对象编号不变
    pub clip: Option<(String, Rc<InternalClip>)>,
    pub face: FaceConfig,
    pub view: Map<String, Value>,
}
impl FrameDesc {
    /// 和另一帧描述画面上是否相同（段名、时刻、内部段编号、五官、视图都相同）。
    /// 直接比字段，不序列化（待机时每秒 30 次）
    pub fn same(&self, o: &FrameDesc) -> bool {
        self.name == o.name
            && (self.t == o.t || (self.t.is_nan() && o.t.is_nan()))
            && self.clip.as_ref().map(|c| &c.0) == o.clip.as_ref().map(|c| &c.0)
            && self.face == o.face
            && self.view == o.view
    }
    pub fn to_json(&self) -> Value {
        json!({"name": self.name, "t": self.t, "clip": self.clip.as_ref().map(|c| c.0.clone()), "face": self.face, "view": self.view})
    }
}

/// 装载配置
pub struct EngineConfig {
    pub model: Rc<Model>,
    pub action_set: Value,
    /// enabled.json
    pub enabled: Value,
    /// feedback-table.json
    pub feedback: Value,
    /// 本机时间（电子钟）
    pub local_time: Rc<dyn Fn() -> (u32, u32)>,
}

#[derive(Clone, Debug)]
pub(crate) enum Microtask {
    MountStart,
    WalkStopCheck { stopped: u64 },
    ListenPrepare { id: u64 },
}

/// 探头点：躲边退出段的这一刻（毫秒），见 edge_peek
const EDGE_PEEK: f64 = 250.0;
/// 扶边坐的姿势名（#171 第 7 组：坐姿里的小动作按动作的「从姿势」里这个键找段）
const SEAT: &str = "坐窗口边沿";
const HANDS: [(&str, &str); 2] = [("坐沿伸手左", "左碰手掌心"), ("坐沿伸手右", "右碰手掌心")];

/// 普通动作扩框（11-12，#44「宿主扩框要求」，现在只有坐下）：gesture 报 ready → 宿主伸窗口、gestureGo → 播 → 报 out → 宿主缩窗口、gestureDone
#[derive(Clone, Debug)]
pub struct ExtGesture {
    pub kind: String,
    /// ready / playing / out
    pub stage: String,
    pub ext: f64,
    pub rate: Option<f64>,
    pub prep_rate: Option<f64>,
    /// gestureGo 时的 Runtime 意图编号（JS 是 runtime.intent 对象）
    pub intent: u64,
    /// 逻辑段到过这个动作
    pub started: bool,
}

#[derive(Clone, Debug)]
pub struct ExitOverlay {
    pub kind: String,
    pub clip: Option<String>,
}

/// 挂载的帧循环状态（外部渲染模式）
pub struct Mount {
    pub view: Map<String, Value>,
    pub loaded: bool,
    pub active: bool,
    pub want_playing: bool,
    pub last_time: Option<f64>,
    /// 要下一帧（requestAnimationFrame）
    pub frame_requested: bool,
    /// 停住循环时两次推进最少间隔（毫秒）：控制 11-11 的降帧。0 = 每帧都推进（对照时可设 0）
    pub hold_frame_ms: f64,
    pub failed: Option<String>,
    pub destroyed: bool,
    clip_ids: Vec<(Rc<InternalClip>, String)>,
    clip_seq: u64,
    /// 上一次交给宿主的帧描述（一样就不再交）
    last_frame: Option<FrameDesc>,
}

/// 宿主引擎除播放器 / Runtime / 挂载外的状态
/// 反馈动作的等待位（11-12 用户：「1 优先把已经在做的动作做完 2 动作做完后挑选最新的动作消息消费，同时丢弃其他动作 3 不是完全的队列逻辑」）：
///   反馈动作消息（react 带 feedback、feedback 指令、react / turn 按反馈表配到的动作）不打断正在做的动作（能取消的也不取消），
///   也不打断躲边、坐着这类姿势叠加和扶边坐下这类宿主扩框动作——先记进唯一的等待位，新来的顶掉旧的（末因「反馈被新的顶掉：名」）；
///   手上的做完、叠加退出回到候命以后，只播等待位里那一条；它要是这么多毫秒以前来的就丢（末因「反馈过期丢弃：名」）。
///   没在做动作（候命、姿势停住）时来的照旧立刻播。用户直接互动（被叫、拖动、语音一轮开始）照旧立刻打断，并清空等待位；
///   等待位有东西时日常小动作（gesture 带 idle）让路
/// #171 第 2 组（复制、粘贴、保存按顺序接，PR-7）：反馈表里写了同一个「接续组」的几条，等待位按到达顺序排、最多 FEEDBACK_CHAIN_MAX 条，
///   排满再来同组的就把最早的顶掉（末因同上「反馈被新的顶掉：名」）；每条从到达起 FEEDBACK_CHAIN_EXPIRE_MS 过期。
///   没写接续组的、和等待位里不是同一组的，照上面 11-12 的规矩：清掉等待位、只留最新一条（11-12 用户「不是完全的队列逻辑」只对它们）。
///   同组的还在等、手上又闲着时，新来的同组也排到后面（不插到前面先播）。「持续姿势」字段 PRO-565 起引擎读（美术 0.3.22 拿纸）：见 HoldPose、Eng::hold_entry
const FEEDBACK_EXPIRE_MS: f64 = 5000.0;
/// 同一接续组在等待位里最多排几条（#171 PR-7）：复制 → 粘贴 → 保存是三步，第一步来时多半闲着、马上播，后两步排着正好 2 条；
/// 一串超出动作节奏的快捷键（连按 6 次）只留最近的 2 条，不越积越多
const FEEDBACK_CHAIN_MAX: usize = 2;
/// 同一接续组每条从到达起多久过期（毫秒，#171 PR-7）。复制成功 3050、粘贴成功 3400、保存完成 3750 毫秒（美术检验报告.md）：
/// 第一条在播、后面排满 2 条时，最后一条最多要等前两段播完，约 3.75 × 2 = 7.5 秒；FEEDBACK_EXPIRE_MS 的 5 秒会把「保存」丢掉。
/// 取 8 秒：正常接续都赶得上；超过 8 秒还没轮到，说明前面被别的长动作、姿势叠加卡住了，再播已经对不上用户那次按键，丢掉
const FEEDBACK_CHAIN_EXPIRE_MS: f64 = 8000.0;
/// 持续姿势（PRO-565，反馈表「持续姿势」，美术 0.3.22 拿纸）停住没有后续时，停多久退出（毫秒）。
/// 美术未规定，体验验收（PRO-636 头上）再定；先取拿纸停住一圈的时长 2600。
/// 必须短于同组接续的过期时间 FEEDBACK_CHAIN_EXPIRE_MS（见下面的断言）：同组下一条到达时人还在拿纸上，不用重新进入
const HOLD_STAY_MS: f64 = 2600.0;
const _: () = assert!(HOLD_STAY_MS < FEEDBACK_CHAIN_EXPIRE_MS);
/// 能进持续姿势的站姿：状态机现在要的姿势是这几个之一（站着闲着：候命、托腮）。倾听、说话、专注、咖啡等别的姿势里不进，
/// 躲边、坐着（叠加）、走路、被拎起也不进（hold_entry）
const HOLD_FROM_POSES: [&str; 2] = ["候命", "托腮"];
/// 掉落开头进悬空的短过渡（毫秒，见 air 的「直接」和 Runtime::blend_pose）
const AIR_BLEND_MS: f64 = 150.0;
/// 已经着地时把剩下的空中准备追完用多久（毫秒，见 land_rush）
const LAND_RUSH_MS: f64 = 100.0;

/// 反馈动作交给 gesture 的参数：动作名，反馈表这条写了「持续姿势」就一起带上（PRO-565）
fn gesture_arg(kind: &str, hold: Option<&str>) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("kind".into(), json!(kind));
    if let Some(h) = hold {
        m.insert("sustainedPose".into(), json!(h));
    }
    m
}

/// 等待位里的一条反馈动作
#[derive(Clone, Debug, PartialEq)]
pub struct FeedbackWait {
    /// 挑好的动作名
    pub name: String,
    /// 来的时刻（host.now()）
    pub at: f64,
    /// 反馈表这一条的「接续组」（没写是 None）
    pub group: Option<String>,
    /// 反馈表这一条的「持续姿势」（没写是 None）：播的时候带给 gesture，见 Eng::hold_entry
    pub hold: Option<String>,
}
/// 持续姿势进行中（PRO-565）：站着收到带「持续姿势」的反馈，先进这个姿势再播动作的「从姿势」段、播完停住。
/// 姿势停住后同组的复制 / 粘贴走姿势内动作、保存走「从姿势」回候命、被叫被拎起走取消接续；没有后续等 HOLD_STAY_MS 退出
#[derive(Clone, Debug, PartialEq)]
pub struct HoldPose {
    pub pose: String,
    /// 姿势停稳（停住循环、没有排着的）以来的起点（host.clock()），没停稳是 None
    pub stay_at: Option<f64>,
}
impl FeedbackWait {
    /// 从到达起多久过期：同组接续的放宽到 FEEDBACK_CHAIN_EXPIRE_MS，其余照旧 FEEDBACK_EXPIRE_MS
    fn expire_ms(&self) -> f64 {
        if self.group.is_some() { FEEDBACK_CHAIN_EXPIRE_MS } else { FEEDBACK_EXPIRE_MS }
    }
}

pub struct HostState {
    pub set: Value,
    pub enabled: Map<String, Value>,
    pub feedback: Value,
    pub capabilities: Value,
    pub reason: Option<String>,
    pub overlay: Option<String>,
    pub exit_overlay: Option<ExitOverlay>,
    pub ready: bool,
    pub destroyed: bool,
    pub pending_walk: Option<Map<String, Value>>,
    pub wait_land: bool,
    pub landed: bool,
    /// 牵光标：松手后还没播到「等落地」就已经着地（掉得很近、直接站上窗口）时，把空中准备加速追上去；这里记加速前的倍速，到「等落地」还原
    pub land_rush: Option<f64>,
    /// 被叫（react / turn 带 called.poseSpeed）：接下来状态机要的姿势进入段（和先收的）按这个倍速，用一次就清（show_pose）
    pub called_rate: Option<f64>,
    /// 反馈动作的等待位：按到达顺序。没写接续组的最多一条；同一接续组的最多 FEEDBACK_CHAIN_MAX 条。见 FEEDBACK_EXPIRE_MS
    pub fb_queue: VecDeque<FeedbackWait>,
    /// 持续姿势进行中（见 HoldPose）。target_pose 在它有效时把它当状态机要的姿势，不让状态变化（眨眼、气泡）把她退出来
    pub hold: Option<HoldPose>,
    /// 跳（air on 不带直接）：起跳段（窗口悬空.进入）一开始播就报 {type:'air',state:'jump'}，Lua 按它掐起跳蓄力、再让窗口飞（11-12 跳窗口对齐）
    pub air_jump: bool,
    pub edge_side: Option<String>,
    pub feedback_history: Vec<(String, f64)>,
    pub feedback_last: Option<String>,
    pub snapshot: Snapshot,
    pub walking: bool,
    pub walk_base: f64,
    pub root_point: (f64, f64),
    sit_extension: Option<f64>,
    drag_sit: bool,
    // (角色侧、首次停留时间、邀请时的掌心)。手移向光标时，初始位置仍在邀请范围里。
    hand_hover: Option<(usize, f64, [f64; 2])>,
    hand_side: Option<usize>,
    drag_sit_lowering: bool,
    drag_sit_settled_at: Option<f64>,
    // 在扶稳后开始计时。双手仍使用坐姿里的接触帧。
    seat_feedback: Option<(&'static str, Option<f64>)>,
    /// 坐边钉画面中（sit_pin_begin 到 sit_pin_end 之间）：只在这期间每帧调 sit_pin_update
    pub sit_pinned: bool,
    /// 坐着被拎起、过渡段还没播完（PRO-563）：(过渡段名, 已经开始播)。这期间钉住的画面和窗口的下伸都留着（腿还画在脚底根下面），
    /// 过渡段播完、进了被拎起，报一次 lead bridged，由 Lua 缩窗口并发 sitDone 才放开
    seat_bridge: Option<(String, bool)>,
    pub(crate) microtasks: VecDeque<Microtask>,
    pub listen: ListenBudget,
    pub(crate) paste_card: Option<super::paste::PasteCard>,
    /// 已经用 engine warn 报过的错误（同一条只报一次）
    pub warned: Vec<String>,
    /// 普通动作扩框进行中（见 ExtGesture）
    pub ext_gesture: Option<ExtGesture>,
    /// 躲边探头（11-12）：None / "out"（探出去或探着）/ "back"（在缩回）
    pub peek: Option<String>,
    /// 动作预览（PRO-671）：正在预览的段，见 preview.rs
    pub(crate) preview: Option<super::preview::Preview>,
}

/// 宿主引擎（拥有全部状态）
pub struct HostEngine {
    pub host: Box<dyn Host>,
    pub model: Rc<Model>,
    pub rt: Runtime,
    pub player: Player,
    pub mount: Mount,
    pub state: HostState,
}

/// 宿主逻辑的工作视图：各部分的可变借用
pub struct Eng<'a> {
    pub host: &'a mut dyn Host,
    pub mount: &'a mut Mount,
    pub st: &'a mut HostState,
    pub model: &'a Rc<Model>,
    pub rt: &'a mut Runtime,
    pub p: &'a mut Player,
}

/// Runtime 往上交事件时的回调：缺 Runtime / 播放器（它们由回调参数交回来）
pub(crate) struct Up<'a> {
    pub host: &'a mut dyn Host,
    pub mount: &'a mut Mount,
    pub st: &'a mut HostState,
    pub model: &'a Rc<Model>,
}
impl RuntimeSink for Up<'_> {
    fn on_event(&mut self, rt: &mut Runtime, p: &mut Player, e: RtEvent) {
        let mut eng = Eng { host: &mut *self.host, mount: &mut *self.mount, st: &mut *self.st, model: self.model, rt, p };
        eng.event(&e);
    }
}

/// 在 Eng 上调 Runtime 方法：把自己拆成（Runtime, 播放器, 回调）
macro_rules! with_rt {
    ($e:expr, |$rt:ident, $p:ident, $up:ident| $body:expr) => {{
        let Eng { host, mount, st, model, rt: $rt, p: $p } = $e;
        let $up = &mut Up { host: &mut **host, mount: &mut **mount, st: &mut **st, model: *model };
        $body
    }};
}
pub(crate) use with_rt;

impl HostEngine {
    /// new HostEngine(host, config) + install()（外部渲染模式），装好后报 engine ready
    pub fn install(host: Box<dyn Host>, cfg: EngineConfig) -> Result<HostEngine> {
        let set = cfg.action_set.clone();
        let mut enabled = Map::new();
        for k in ["actions", "poses", "interactions"] {
            enabled.insert(k.into(), json!([]));
        }
        if let Value::Object(m) = &cfg.enabled {
            for (k, v) in m {
                enabled.insert(k.clone(), v.clone());
            }
        }
        let model = cfg.model.clone();
        let capabilities = capabilities(&model, &set);
        let snapshot = host.snapshot();
        let (fw, fh) = host.frame_size();
        let r = host.foot_root();
        let (rt, mut player) = Runtime::new(model.clone(), set.clone(), cfg.local_time.clone())?;
        player.running = false;
        let mut view = Map::new();
        view.insert("width".into(), json!(fw.filter(|x| *x != 0.0).unwrap_or(118.0)));
        view.insert("height".into(), json!(fh.filter(|x| *x != 0.0).unwrap_or(141.0)));
        view.insert("rootX".into(), json!(r.0));
        view.insert("rootY".into(), json!(r.1));
        let mount = Mount {
            view,
            loaded: false,
            active: false,
            want_playing: false,
            last_time: None,
            frame_requested: false,
            hold_frame_ms: 25.0,
            failed: None,
            destroyed: false,
            clip_ids: vec![],
            clip_seq: 0,
            last_frame: None,
        };
        let mut e = HostEngine {
            host,
            model,
            rt,
            player,
            mount,
            state: HostState {
                set,
                enabled,
                feedback: cfg.feedback,
                capabilities,
                reason: None,
                overlay: None,
                exit_overlay: None,
                ready: false,
                destroyed: false,
                pending_walk: None,
                wait_land: false,
                landed: false,
                land_rush: None,
                called_rate: None,
                fb_queue: VecDeque::new(),
                hold: None,
                air_jump: false,
                edge_side: None,
                feedback_history: vec![],
                feedback_last: None,
                snapshot,
                walking: false,
                walk_base: 0.0,
                root_point: r,
                sit_extension: None,
                drag_sit: false,
                hand_hover: None,
                hand_side: None,
                drag_sit_lowering: false,
                drag_sit_settled_at: None,
                seat_feedback: None,
                sit_pinned: false,
                seat_bridge: None,
                microtasks: VecDeque::new(),
                listen: ListenBudget::default(),
                paste_card: None,
                warned: vec![],
                ext_gesture: None,
                peek: None,
                preview: None,
            },
        };
        {
            let mut g = e.eng();
            // mount.ready：loaded=true，先画一帧
            g.mount.loaded = true;
            g.draw();
            g.host.breath_off();
            g.st.ready = true;
            let snap = g.st.snapshot.clone();
            g.state_change(&snap);
            if !g.host.reduced_motion() {
                g.mount_start();
            }
            g.run_microtasks();
            let caps = g.st.capabilities.clone();
            g.host.send(json!({"type": "engine", "state": "ready", "interface": INTERFACE_VERSION, "capabilities": caps}));
        }
        Ok(e)
    }
    pub fn eng(&mut self) -> Eng<'_> {
        Eng { host: &mut *self.host, mount: &mut self.mount, st: &mut self.state, model: &self.model, rt: &mut self.rt, p: &mut self.player }
    }
    /// 下一次 `tick` 最早什么时候会真推进（和 tick 的 now 同一个时钟，毫秒）。
    /// 没要帧 → None；停住降帧期间（holding，上次推进不到 holdFrameMs）→ 上次推进 + holdFrameMs；否则下一个显示帧就推进 → NEG_INFINITY。
    /// 宿主可以据此不在降帧期间每个显示帧都调 tick（那几次 tick 只会原样再要一帧）。判定和 tick 用同一个 holding_of
    pub fn next_advance(&self) -> Option<f64> {
        let m = &self.mount;
        if !m.frame_requested {
            return None;
        }
        match m.last_time {
            Some(l) if m.hold_frame_ms > 0.0 && holding_of(&self.player, &self.rt) => Some(l + m.hold_frame_ms),
            _ => Some(f64::NEG_INFINITY),
        }
    }
    /// 宿主每帧（requestAnimationFrame）调用；`mount.frame_requested` 为真时才需要
    pub fn tick(&mut self, now: f64) {
        let mut g = self.eng();
        g.tick(now);
        g.run_microtasks();
    }
    /// 指令（接口第 4 节），参数是 JSON 对象；返回值同 JS
    pub fn command(&mut self, name: &str, arg: &Map<String, Value>) -> Value {
        let mut g = self.eng();
        let r = g.listen_wrap(name, arg);
        g.run_microtasks();
        r
    }
    /// 状态变化(快照)
    pub fn state_change(&mut self, s: &Snapshot) {
        let mut g = self.eng();
        g.state_change(s);
        g.run_microtasks();
    }
    /// 同 command，但不跑微任务（对照工具要在 JS 的同一时机记日志；之后自己调 flush）
    pub fn command_deferred(&mut self, name: &str, arg: &Map<String, Value>) -> Value {
        self.eng().listen_wrap(name, arg)
    }
    /// 同 state_change，但不跑微任务
    pub fn state_change_deferred(&mut self, s: &Snapshot) {
        self.eng().state_change(s);
    }
    /// 扶边坐的下伸量（1 倍点；算过才有）
    pub fn sit_extension(&self) -> Option<f64> {
        self.state.ext_gesture.as_ref().map(|g| g.ext).or(self.state.sit_extension)
    }
    /// 宿主显示变了（缩放、贴边……，JS 里是 MutationObserver 回调 onDisplayChange）：按现状重画一次。不跑微任务（同 *_deferred）
    pub fn redraw(&mut self) {
        let mut g = self.eng();
        if g.st.destroyed || !g.mount.loaded {
            return;
        }
        g.draw();
    }
    /// 跑完排着的微任务
    pub fn flush(&mut self) {
        self.eng().run_microtasks();
    }
    pub fn interface_status(&mut self) -> Value {
        self.eng().interface_status()
    }
    /// 接口状态里的「活动」：走路 / 动作 / 都不是（不建 JSON）
    pub fn busy(&self) -> Activity {
        activity(&self.player, &self.rt)
    }
    /// 宿主的脚底根或人物框尺寸变了（宿主镜像是异步的，装引擎时读到的可能还不是真值）：
    /// 重新读 `Host::foot_root` / `frame_size`，更新视图的 width / height / rootX / rootY 和坐边用的根点，
    /// 画面变了就交新的一帧。同 JS 装载时的 view 和各处 setView 的取法（坐边期间高度含下伸）
    pub fn layout_changed(&mut self) {
        let mut g = self.eng();
        g.layout_changed();
        g.run_microtasks();
    }
    /// 这一帧要画什么（原生程序每帧读它交给帧引擎）
    pub fn frame_desc(&mut self) -> FrameDesc {
        self.eng().frame_desc()
    }
}

/// 接口状态里的「活动」
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Activity {
    /// 没在走、也没在做动作（"activity": null）
    Idle,
    /// 走路中（"walk"）
    Walk,
    /// 动作中（"gesture"）
    Gesture,
}
impl Activity {
    /// 接口状态里的写法
    pub fn as_str(self) -> Option<&'static str> {
        match self {
            Activity::Idle => None,
            Activity::Walk => Some("walk"),
            Activity::Gesture => Some("gesture"),
        }
    }
}
/// 停住循环、没有排队段 / 待办 / 取消回执、不在走：tick 按 holdFrameMs 降帧（next_advance 用同一个判定）
fn holding_of(p: &Player, rt: &Runtime) -> bool {
    if p.sequence.is_some() || !p.state.looped {
        return false;
    }
    rt.phase() == Phase::Stay && rt.route().is_empty() && !rt.has_pending() && rt.active_cancel.is_none()
}
fn activity(p: &Player, rt: &Runtime) -> Activity {
    if p.sequence.is_some() {
        Activity::Walk
    } else if rt.logical().is_action() {
        Activity::Gesture
    } else {
        Activity::Idle
    }
}

/// 能力（engine ready 里报的）
fn capabilities(model: &Rc<Model>, set: &Value) -> Value {
    let pack = &model.pack;
    let has_pose = |n: &str| set.get(pk::POSE).and_then(|p| p.get(n)).and_then(|p| p.get(pk::POSE_STAY)).is_some_and(|v| crate::face::truthy(Some(v)));
    let walk: Vec<&str> = [(pk::RIGHT, "right"), (pk::LEFT, "left")].into_iter()
        .filter(|(direction, _)| ["转入", "起步", pk::LOOP, "转出"].iter()
            .all(|part| pack.anim_index.contains_key(&format!("走.{direction}.{part}"))))
        .map(|(_, direction)| direction)
        .collect();
    let anchor = |n: &str| set.get(pk::ANCHORS).and_then(|a| a.get(n)).is_some_and(|v| crate::face::truthy(Some(v)));
    let action = |n: &str| set.get(pk::ACTION).and_then(|a| a.get(n)).is_some_and(|v| crate::face::truthy(Some(v)));
    let mut inter = vec![];
    if has_pose("被拎起") && anchor("光标握点") {
        inter.push("牵光标");
    }
    if has_pose("窗口悬空") {
        inter.push("窗口悬空");
    }
    if has_pose("坐窗口边沿") && anchor("窗口座面") {
        inter.push("扶边坐");
    }
    if has_pose("等你输入") {
        inter.push("等你输入");
    }
    if action("碰光标左") && action("碰光标右") {
        inter.push("碰光标");
    }
    let catalog = super::catalog::Catalog::new(set.clone());
    if HANDS.iter().all(|(pose, palm)| {
        anchor(palm) && [pk::POSE_ENTER, pk::POSE_STAY, pk::POSE_EXIT].iter().all(|part|
            catalog.pose_clip(pose, part).is_some_and(|clip| pack.anim_index.contains_key(&clip)))
            && set[pk::ACTION]["坐沿碰手"][pk::FROM_POSE][*pose].as_str().is_some_and(|clip| pack.anim_index.contains_key(clip))
    }) {
        inter.push("碰手");
    }
    if action("挡手别脸") {
        inter.push("挡手");
    }
    // 缺正侧转身的只作侧身调试，不能在宿主冒称完整互动能力
    if has_pose("躲屏幕边左") && has_pose("躲屏幕边右") && walk.len() == 2 {
        inter.push("躲边");
    }
    let names = |k: &str| -> Vec<String> {
        match set.get(k) {
            Some(Value::Object(m)) => m.iter().filter(|(_, v)| catalog.host_supports(v, |n| pack.anim_index.contains_key(n))).map(|(n, _)| n.clone()).collect(),
            _ => vec![],
        }
    };
    json!({"walk": walk, "actions": names(pk::ACTION), "poses": names(pk::POSE), "interactions": inter})
}

impl Eng<'_> {
    // ---------------- 挂载：帧循环 ----------------
    pub(crate) fn tick(&mut self, now: f64) {
        self.mount.frame_requested = false;
        if !self.mount.active || self.mount.destroyed {
            return;
        }
        let gap = self.mount.hold_frame_ms;
        if gap > 0.0 && self.mount.last_time.is_some_and(|l| now.is_finite() && now - l < gap) && self.holding() {
            self.mount.frame_requested = true;
            return;
        }
        let delta = match self.mount.last_time {
            None => 0.0,
            Some(l) => crate::jsmath::max(0.0, now - l),
        };
        self.mount.last_time = Some(now);
        let r = with_rt!(self, |rt, p, up| rt.advance(p, delta, up));
        match r {
            Err(err) => self.fail(err.0),
            Ok(()) => {
                self.seat_bridge_check();
                self.draw();
                if self.mount.active && self.p.running {
                    self.mount.frame_requested = true;
                } else {
                    self.stop_frame();
                }
            }
        }
    }
    /// holding()：停住循环（没有排队段、待办、取消回执、不在走）时降帧
    fn holding(&self) -> bool {
        holding_of(self.p, self.rt)
    }
    fn stop_frame(&mut self) {
        self.mount.active = false;
        self.mount.last_time = None;
        self.mount.frame_requested = false;
    }
    fn fail(&mut self, why: String) {
        if self.mount.failed.is_some() {
            return;
        }
        self.mount.failed = Some(why.clone());
        self.mount.want_playing = false;
        self.stop_frame();
        self.p.pause();
        if self.st.ready {
            self.destroy();
            self.host.send(json!({"type": "engine", "state": "failed", "why": why}));
        }
    }
    fn mount_error(&self) -> Option<String> {
        if self.mount.destroyed {
            Some("挂载已销毁".into())
        } else {
            self.mount.failed.clone()
        }
    }
    /// mount.start()：同步部分；恢复播放在下一拍微任务里
    pub(crate) fn mount_start(&mut self) {
        if let Some(why) = self.mount_error() {
            self.no(&why);
            return;
        }
        self.mount.want_playing = true;
        self.st.microtasks.push_back(Microtask::MountStart);
    }
    fn mount_pause(&mut self) {
        self.mount.want_playing = false;
        self.stop_frame();
        self.p.pause();
        if self.mount.loaded {
            self.draw();
        }
    }
    fn mount_set_view(&mut self, v: &[(&str, Option<Value>)]) {
        for (k, val) in v {
            match val {
                Some(x) => {
                    self.mount.view.insert((*k).into(), x.clone());
                }
                None => {
                    self.mount.view.shift_remove(*k);
                }
            }
        }
        if self.mount.loaded {
            self.draw();
        }
    }
    fn mount_set_face(&mut self, face: &FaceConfig, remove: &[&str]) {
        self.p.set_face(face);
        for k in remove {
            self.p.face.shift_remove(*k);
        }
        if self.mount.loaded {
            self.draw();
        }
    }
    /// viewOf(pose)：视图（含运行约束；裁切改名 clip）
    pub fn view_of(&self) -> Map<String, Value> {
        let v = &self.mount.view;
        let g = |k: &str| v.get(k).and_then(|x| x.as_f64());
        let z = g("zoom").unwrap_or(1.0);
        let width = g("width").unwrap_or(110.0 * z);
        let height = g("height").unwrap_or(138.0 * z);
        let mut out = v.clone();
        if let Value::Object(c) = self.rt.constraints(self.p) {
            for (k, x) in c {
                out.insert(k, x);
            }
        }
        out.insert("width".into(), json!(width));
        out.insert("height".into(), json!(height));
        out.insert("zoom".into(), json!(z));
        out.insert("density".into(), json!(self.model.pack.density));
        out.insert("rootX".into(), json!(g("rootX").unwrap_or(width / 2.0)));
        out.insert("rootY".into(), json!(g("rootY").unwrap_or(height)));
        out.insert("dpr".into(), json!(self.host.display_dpr()));
        if let Some(c) = out.shift_remove(pk::CROP) {
            out.insert("clip".into(), c);
        }
        out
    }
    pub fn frame_desc(&mut self) -> FrameDesc {
        let mut face = self.rt.frame_face(self.p);
        self.hold_paste_card(&mut face);
        let clip = self.p.state.internal.clone().map(|c| {
            let id = match self.mount.clip_ids.iter().find(|x| Rc::ptr_eq(&x.0, &c)) {
                Some(x) => x.1.clone(),
                None => {
                    self.mount.clip_seq += 1;
                    let id = format!("c{}", self.mount.clip_seq);
                    self.mount.clip_ids.push((c.clone(), id.clone()));
                    id
                }
            };
            (id, c)
        });
        let mut view = self.view_of();
        self.seated_motion(&mut face, &mut view);
        FrameDesc { name: self.p.state.name.clone(), t: crate::jsmath::min(self.p.state.t, self.p.animation().ms), clip, face, view }
    }

    fn seated_motion(&mut self, face: &mut FaceConfig, view: &mut Map<String, Value>) {
        if !self.st.drag_sit || self.st.overlay.as_deref() != Some("sit") || self.rt.phase() != Phase::Stay
            || !self.rt.logical().is_pose_named("坐窗口边沿") {
            return;
        }
        let reduced = self.host.reduced_motion();
        if self.st.drag_sit_settled_at.is_none() {
            self.host.send(json!({"type":"sit", "state":"settled"}));
        }
        let seated_at = *self.st.drag_sit_settled_at.get_or_insert(self.p.face_elapsed);
        let cue = self.st.seat_feedback.as_mut().map(|(key, start)| {
            let now = self.host.now();
            (*key, (now - *start.get_or_insert(now)) / 900.0)
        });
        if cue.is_some_and(|(_, t)| t >= 1.0) { self.st.seat_feedback = None; }
        let cue = cue.filter(|(_, t)| (0.0..1.0).contains(t));
        let phase = cue.map_or((self.p.face_elapsed - seated_at) / 660.0, |(_, t)| t);
        let sway = !reduced && (0.0..1.0).contains(&phase);
        if !sway && cue.is_none() { return; }
        let Ok(anchors) = self.rt.anchors(self.p) else { return };
        if sway {
            if let (Some(left), Some(right)) = (anchors.get("左膝"), anchors.get("右膝")) {
                view.insert("seatToeSway".into(), json!({"progress":phase, "left":left, "right":right}));
            }
        }
        let Some((key, t)) = cue else { return };
        // 旧包缺少道具时，表情和脚尖仍能回应。
        if !self.st.snapshot.expression_override {
            face.insert("expression".into(), json!(if key == "pasted" { "shy" } else { "smile" }));
        }
        let slot = if key == "saved" { "系统批量.道具.纸张" } else { "系统批量.道具.卡片" };
        let Some(anchor) = anchors.get("窗口座面") else { return };
        let has_prop = self.model.pack.slot_index.get(slot).is_some_and(|&i| self.model.pack.slots[i].has_real("默认").is_some());
        if !has_prop { return; }
        let opacity = if reduced { 1.0 } else { (t * 8.0).min((1.0 - t) * 5.0).clamp(0.0, 1.0) };
        face.entry("slotOverrides").or_insert_with(|| json!({}))[slot] = json!({"attachment":"默认", "opacity":opacity});
        view.insert("seatFeedback".into(), json!({"kind":key, "slot":slot, "anchor":anchor,
            "progress": if reduced {0.5} else {t}, "density":self.model.pack.density}));
    }

    /// draw()：外部渲染——画面变了才交给宿主；然后 onFrame
    pub(crate) fn draw(&mut self) {
        if !self.mount.loaded || self.mount.destroyed {
            return;
        }
        if self.st.drag_sit && !self.st.drag_sit_lowering && self.st.overlay.as_deref() == Some("sit")
            && self.rt.catalog.pose_clip("坐窗口边沿", pk::POSE_ENTER).as_deref() == Some(self.p.state.name.as_str())
        {
            self.st.drag_sit_lowering = true;
            let clip = self.p.animation();
            let remaining = |at: f64| (at - self.p.state.t).max(0.0) / self.p.state.rate;
            let mut lower = json!({"type": "sit", "state": "lower", "ms": remaining(clip.ms)});
            if let Some((t, _)) = clip.events.iter().find(|(_, name)| name == "扶稳") {
                lower["contactMs"] = json!(remaining(*t));
            }
            self.host.send(lower);
        }
        let d = self.frame_desc();
        if !self.mount.last_frame.as_ref().is_some_and(|l| l.same(&d)) {
            self.host.on_frame(&d);
            self.mount.last_frame = Some(d);
        }
        self.on_frame();
    }
    /// frame(pose)：每画一帧；走路时挪人、挪窗（外加倾听预算的包装）
    pub(crate) fn on_frame(&mut self) {
        if self.st.ready {
            if self.st.sit_pinned {
                self.host.sit_pin_update();
            }
            if self.host.reduced_motion() && self.rt.phase() == Phase::Stay {
                self.p.pause();
            }
            if self.p.sequence.is_some() || self.st.walking {
                let at = self.st.walk_base + self.p.world_position() / self.model.pack.density;
                self.host.place_person(at);
                let fx = self.host.foot_root().0;
                self.host.place_window(at - fx);
            }
            self.hold_tick();
            self.feedback_drain();
        }
        self.listen_apply();
    }
    /// 等待位：手上的做完（不忙、没在走、没排着别的）就播最早的那一条，过期的丢（一次只取一条；见 FEEDBACK_EXPIRE_MS）
    fn feedback_drain(&mut self) {
        if self.st.fb_queue.is_empty() || self.feedback_busy() || self.p.sequence.is_some() || self.rt.has_pending() {
            return;
        }
        let w = self.st.fb_queue.pop_front().unwrap();
        if self.host.now() - w.at > w.expire_ms() {
            self.st.reason = Some(format!("反馈过期丢弃：{}", w.name));
        } else {
            let arg = gesture_arg(&w.name, w.hold.as_deref());
            self.listen_wrap("gesture", &arg);
        }
    }
    /// 持续姿势每帧的维护（PRO-565）：不再有效（被叫、拎起、走路、状态换了、被别的意图顶掉）就清掉；
    /// 姿势停稳了开始计时，没有后续（等待位空）满 HOLD_STAY_MS 就退出回状态机要的姿势。只在有持续姿势时才读时钟
    fn hold_tick(&mut self) {
        let Some(pose) = self.st.hold.as_ref().map(|h| h.pose.clone()) else { return };
        let base = self.base_pose();
        if self.hold_live(&base).is_none() {
            self.st.hold = None;
            return;
        }
        let steady = self.rt.logical().is_pose_named(&pose) && self.rt.phase() == Phase::Stay && self.rt.route().is_empty() && !self.rt.has_pending();
        let now = self.host.clock();
        let waiting = !self.st.fb_queue.is_empty();
        let Some(h) = self.st.hold.as_mut() else { return };
        if !steady {
            h.stay_at = None;
            return;
        }
        let at = *h.stay_at.get_or_insert(now);
        if now - at >= HOLD_STAY_MS && !waiting {
            self.st.hold = None;
            let t = self.target_pose();
            self.show_pose(&t);
        }
    }
    /// 持续姿势有效时它的姿势名：进行中、状态机要的是站姿、没有覆盖 / 扩框 / 走路、Runtime 还在这个姿势里（进入中、停住、
    /// 在播它的姿势内动作；不含正在退出）
    fn hold_live(&self, base: &str) -> Option<&str> {
        let h = self.st.hold.as_ref()?;
        if !HOLD_FROM_POSES.contains(&base) || self.st.overlay.is_some() || self.st.ext_gesture.is_some() || self.p.sequence.is_some() {
            return None;
        }
        // 路线上还排着这个姿势（从托腮之类的站姿先收退出段、再进拿纸：这时 logical 还是被收的姿势）也算
        let queued = self.rt.route().iter().any(|q| q.logical.as_ref().is_some_and(|l| l.is_pose_named(&h.pose)));
        let inside = (self.rt.logical().is_pose_named(&h.pose) && self.rt.phase() != Phase::Exit) || queued || self.table_action_pose().as_deref() == Some(h.pose.as_str());
        inside.then_some(h.pose.as_str())
    }
    /// 这条反馈动作 `n` 能不能「先进持续姿势再播」（PRO-565）：反馈表这一条写了「持续姿势」（gesture 的 arg 带来）、
    /// shell.json「姿势内动作」把 `n` 登记给这个姿势（复制、粘贴；保存没登记，走「从姿势」回候命）、姿势和它的进入 / 退出 /
    /// 动作段都在包里且已启用、她现在站着闲着（状态机要的是 HOLD_FROM_POSES、Runtime 停在这个姿势的停住里、没有排着的）。
    /// 条件不全就给 None，照旧走原来的动作
    fn hold_entry(&self, n: &str, arg: &Map<String, Value>) -> Option<String> {
        let pose = arg.get("sustainedPose").and_then(Value::as_str).filter(|s| !s.is_empty())?;
        if !self.pose_action_declared(pose, n) || !self.allowed("poses", pose) || !self.cap_has("poses", pose) || self.rt.pose_action_clips(n, pose).is_none() {
            return None;
        }
        let has = |kind: &str| self.rt.catalog.pose_clip(pose, kind).is_some_and(|c| self.model.pack.anim_index.contains_key(&c));
        if !has(pk::POSE_ENTER) || !has(pk::POSE_EXIT) {
            return None;
        }
        let base = self.base_pose();
        let idle = self.st.overlay.is_none()
            && self.st.ext_gesture.is_none()
            && self.p.sequence.is_none()
            && self.st.pending_walk.is_none()
            && !self.st.walking
            && self.st.paste_card.is_none();
        let settled = HOLD_FROM_POSES.contains(&base.as_str())
            && self.rt.pose_name() == Some(base.as_str())
            && self.rt.phase() == Phase::Stay
            && self.rt.route().is_empty()
            && !self.rt.has_pending()
            && !self.rt.logical().is_action();
        (idle && settled).then(|| pose.to_string())
    }
    /// 丢掉等待位里已过期的（按到达时间；不取、不播）。feedback_drain 取不到时（坐着、做着别的）靠它不让过期项一直占着等待位
    fn feedback_prune_expired(&mut self) {
        let now = self.host.now();
        while let Some(old) = self.st.fb_queue.front().filter(|o| now - o.at > o.expire_ms()) {
            self.st.reason = Some(format!("反馈过期丢弃：{}", old.name));
            self.st.fb_queue.pop_front();
        }
    }
    /// 同一接续组的还在等待位里（#171 PR-7）：等待位不空、里面每条都是这一组
    fn feedback_chain_waiting(&self, group: Option<&str>) -> bool {
        group.is_some() && !self.st.fb_queue.is_empty() && self.st.fb_queue.iter().all(|w| w.group.as_deref() == group)
    }
    /// 记进等待位：同一接续组的排到后面、排满顶掉最早的（先丢过期的）；别的照 11-12 只留最新一条（见 FEEDBACK_EXPIRE_MS）
    fn feedback_wait(&mut self, w: FeedbackWait) {
        if self.feedback_chain_waiting(w.group.as_deref()) {
            while let Some(old) = self.st.fb_queue.front().filter(|o| w.at - o.at > o.expire_ms()) {
                self.st.reason = Some(format!("反馈过期丢弃：{}", old.name));
                self.st.fb_queue.pop_front();
            }
            while self.st.fb_queue.len() >= FEEDBACK_CHAIN_MAX {
                let old = self.st.fb_queue.pop_front().unwrap();
                self.st.reason = Some(format!("反馈被新的顶掉：{}", old.name));
            }
        } else {
            for old in self.st.fb_queue.drain(..) {
                self.st.reason = Some(format!("反馈被新的顶掉：{}", old.name));
            }
        }
        self.st.fb_queue.push_back(w);
    }

    // ---------------- 微任务 ----------------
    pub(crate) fn run_microtasks(&mut self) {
        self.drain_microtasks();
        self.warn_error();
    }
    /// 等待意图 / 路线推进里出的错：JS 会让挂载失败，这里不停播放，只记 `rt.last_error`，
    /// 并发一条 {"type":"engine","state":"warn","why"} 给宿主（同一条错误只发一次）
    fn warn_error(&mut self) {
        let Some(e) = &self.rt.last_error else { return };
        if self.st.warned.iter().any(|w| w == e) {
            return;
        }
        self.st.warned.push(e.clone());
        self.host.send(json!({"type": "engine", "state": "warn", "why": e}));
    }
    fn drain_microtasks(&mut self) {
        let mut guard = 0;
        while let Some(m) = self.st.microtasks.pop_front() {
            guard += 1;
            if guard > 10000 {
                break;
            }
            match m {
                Microtask::MountStart => {
                    if let Some(why) = self.mount_error() {
                        self.no(&why);
                        continue;
                    }
                    if !self.mount.want_playing || self.mount.active {
                        continue;
                    }
                    self.p.resume();
                    self.mount.active = true;
                    self.mount.last_time = None;
                    self.mount.frame_requested = true;
                }
                Microtask::WalkStopCheck { stopped } => {
                    if self.st.destroyed || !self.st.ready || self.p.state.serial != stopped {
                        continue;
                    }
                    if self.p.sequence.is_none()
                        && !self.st.walking
                        && self.st.overlay.is_none()
                        && !self.rt.has_pending()
                        && self.rt.route().is_empty()
                        && self.rt.phase() == Phase::Walk
                        && self.rt.logical().is_walk()
                    {
                        let t = self.target_pose();
                        self.show_pose(&t);
                    }
                }
                Microtask::ListenPrepare { id } => self.listen_prepare(id),
            }
        }
    }

    // ---------------- 小工具 ----------------
    pub(crate) fn no(&mut self, reason: &str) -> bool {
        self.st.reason = Some(reason.to_string());
        false
    }
    fn allowed(&self, kind: &str, name: &str) -> bool {
        self.st.enabled.get(kind).and_then(|v| v.as_array()).is_some_and(|a| a.iter().any(|x| x.as_str() == Some(name)))
    }
    fn cap_has(&self, kind: &str, name: &str) -> bool {
        self.st.capabilities.get(kind).and_then(|v| v.as_array()).is_some_and(|a| a.iter().any(|x| x.as_str() == Some(name)))
    }
    fn has_interaction(&self, n: &str, force: bool) -> bool {
        self.cap_has("interactions", n) && (force || self.allowed("interactions", n))
    }
    fn frame_w(&self) -> f64 {
        self.host.frame_size().0.filter(|x| *x != 0.0).unwrap_or(118.0)
    }
    fn frame_h(&self) -> f64 {
        self.host.frame_size().1.filter(|x| *x != 0.0).unwrap_or(141.0)
    }
    /// wake()
    pub(crate) fn wake(&mut self) {
        if !self.st.destroyed {
            self.mount_start();
        }
    }
    /// targetPose()
    pub fn target_pose(&self) -> String {
        let base = self.base_pose();
        // 持续姿势有效时（PRO-565）：她停在拿纸之类的姿势里，状态机要的还是站姿，不让它把她退出来；失效 / 到时后还是 base
        match self.hold_live(&base) {
            Some(p) => p.to_string(),
            None => base,
        }
    }
    /// 状态机现在要的姿势（不看持续姿势）
    fn base_pose(&self) -> String {
        let s = &self.st.snapshot;
        let c = s.pose_key().map(|k| self.host.state_poses(k)).unwrap_or_default();
        let has_pose = |n: &str| self.st.set.get(pk::POSE).and_then(|p| p.get(n)).and_then(|p| p.get(pk::POSE_STAY)).is_some_and(|v| crate::face::truthy(Some(v)));
        let mut n = [c.pose, c.fallback]
            .into_iter()
            .flatten()
            .chain(std::iter::once("候命".to_string()))
            .find(|x| has_pose(x) && (x == "候命" || self.allowed("poses", x)))
            .unwrap_or_else(|| "候命".into());
        if n == "轻提裙边" && s.quiet && self.has_interaction("等你输入", false) {
            n = "等你输入".into();
        }
        n
    }
    /// showPose(name)
    /// actionQueued()（11-12）：动作已经排着（等姿势退出、取消退回或收步做完）时不因状态变化改摆姿势——
    /// 不然排着的动作被姿势意图冲掉（启动器提裙礼、礼中 react 后的反馈动作）。动作做完由 complete 接回状态机该显示的姿势
    fn action_queued(&self) -> bool {
        self.rt.intent().is_some_and(|i| i.kind == "action") && (self.rt.has_pending() || self.rt.route().iter().any(|q| q.logical.as_ref().is_some_and(Logical::is_action)))
    }
    /// 走路已经排着（等姿势退出或进入段播完）、状态机要的 `target` 还是站着闲着的姿势（候命、托腮）时也不改摆姿势（PRO-696）：
    /// 不然一次眨眼就把排着的走路顶掉，起步和停下都不报，roam 等到超时。
    /// 只看现在要的姿势，不看正在收的是哪个（轻提裙边、咖啡托盘收到一半也一样）；`target` 是回退后的结果，
    /// 状态没有自己的姿势、落到候命或托腮的也算。要别的姿势（被叫、说话是轻提裙边）照旧顶掉
    fn walk_queued(&self, target: &str) -> bool {
        HOLD_FROM_POSES.contains(&target) && self.rt.intent().is_some_and(|i| i.kind == "walk") && self.rt.has_pending()
    }
    /// 返场（#280）：把状态机现在要的姿势、它的返场段（宿主声明、包里有）、这一轮是不是返场请求告诉 Runtime。
    /// 每次状态变化都调（叠加姿势里、动作播着时也调：之后接回这个姿势时 Runtime 照它挑进入段还是返场段）
    fn sync_return(&mut self) {
        let t = self.target_pose();
        let again = self.st.snapshot.pose_key().is_some_and(|k| self.host.state_again(k));
        let clip = self.host.pose_return(&t).filter(|c| self.rt.model.pack.anim_index.contains_key(c));
        self.rt.set_return_target(&t, clip, again);
        // 姿势直转（PRO-564）：现在停着的姿势 → 状态机要的姿势，有声明、段在包里就告诉 Runtime（它在真要换姿势时才用）
        let link = self.rt.pose_name().and_then(|from| {
            let c = self.host.pose_link(from, &t).filter(|c| self.rt.model.pack.anim_index.contains_key(c))?;
            Some((from.to_string(), t.clone(), c))
        });
        self.rt.set_link_target(link);
    }
    pub(crate) fn show_pose(&mut self, name: &str) {
        if self.host.reduced_motion() {
            let r = with_rt!(self, |rt, p, up| rt.reset_pose(p, name, ResetOptions { paused: true, ..Default::default() }, up));
            if let Err(e) = r {
                self.no(&e.0);
            }
            self.mount_pause();
            self.draw();
        } else {
            let called = if name != "候命" { self.st.called_rate.take() } else { None };
            let r = with_rt!(self, |rt, p, up| match called {
                Some(c) => rt.pose_prep(p, name, Some(c), Some(c), up),
                None => rt.pose(p, name, up),
            });
            if let Err(e) = r {
                self.no(&e.0);
            }
            self.wake();
        }
    }

    // ---------------- 状态变化 ----------------
    /// 状态变化(快照)（含倾听预算的包装）
    pub(crate) fn state_change(&mut self, s: &Snapshot) {
        self.state_change_raw(s);
        if !self.st.destroyed && self.st.ext_gesture.is_some() {
            self.ext_check();
        }
        if self.st.listen.active_prepared() && Some(self.target_pose()) != self.st.listen.active_target() {
            self.listen_finish("replaced", Some("snapshot target changed"));
            let t = self.target_pose();
            self.show_pose(&t);
        } else {
            self.listen_apply();
        }
    }
    fn state_change_raw(&mut self, s: &Snapshot) -> bool {
        if self.st.destroyed {
            return self.no("引擎已销毁");
        }
        self.st.snapshot = s.clone();
        // 交给五官的配置（五官本身的输入格式，同 setFace）
        let mut face = Map::new();
        face.insert("expression".into(), json!(s.expression.as_deref().unwrap_or("normal")));
        face.insert("blink".into(), json!(s.eye.as_ref().map_or("open", Eye::face_key)));
        if let Some(m) = &s.mouth {
            face.insert("mouth".into(), json!(m.face_key()));
        }
        face.insert("followEvents".into(), json!(!s.expression_override));
        let remove: &[&str] = if s.mouth.is_none() { &["mouth"] } else { &[] };
        self.mount_set_face(&face, remove);
        self.sync_return();
        if self.st.overlay.is_none() && !self.rt.logical().is_action() && self.p.sequence.is_none() && !self.action_queued() {
            let t = self.target_pose();
            if !self.walk_queued(&t) {
                self.show_pose(&t);
            }
        }
        true
    }

    // ---------------- 指令 ----------------
    /// 不经倾听预算包装的指令
    pub(crate) fn command_raw(&mut self, name: &str, arg: &Map<String, Value>) -> Value {
        if self.st.destroyed && name != "destroy" {
            return json!(self.no("引擎已销毁"));
        }
        // 动作预览中来了拎起、躲边、坐 / 站、悬空、调试试播：先收掉预览（接回原来的样子），再照常做（PRO-671）
        if self.previewing() && super::preview::PREVIEW_BREAKERS.contains(&name) {
            self.preview_end("stopped");
        }
        let b = |x: bool| json!(x);
        // 走路、拎起、躲边、坐下、悬空、落地这类换姿势的指令：持续姿势（拿纸）结束，由指令自己收（PRO-565）
        if matches!(name, "walk" | "lead" | "edge" | "sit" | "air" | "land") {
            self.st.hold = None;
        }
        let v = match name {
            "walk" => b(self.walk(arg)),
            "stopWalk" => b(self.stop_walk()),
            "gesture" => b(self.gesture(arg.get("kind").and_then(|v| v.as_str()).unwrap_or(""), arg.get("__force") == Some(&json!(true)), arg)),
            "feedback" => b(self.feedback_for("feedback", arg.get("name"))),
            "interrupt" => b(self.interrupt()),
            "react" => b(self.react(arg)),
            "turn" => b(self.turn(arg)),
            "place" => b(self.place()),
            "world" => b(self.world()),
            "reset" => {
                self.reset();
                Value::Null
            }
            "edge" => b(self.edge(arg)),
            "edgePeek" => b(self.edge_peek(arg)),
            "pasteCard" => b(self.paste_card(arg)),
            "edgeGo" => b(if self.st.overlay.as_deref() == Some("edgeReady") {
                let pose = self.edge_pose();
                self.enter_overlay("edge", &pose)
            } else {
                self.no("未等到edge ready")
            }),
            "sit" => b(self.sit(arg)),
            "sitGo" => b(self.sit_go()),
            "seatPointer" => b(self.seat_pointer(arg, false)),
            "seatTap" => b(self.seat_pointer(arg, true)),
            "gestureGo" => b(self.gesture_go()),
            "gestureDone" => b(self.gesture_done()),
            "sitDone" => {
                self.pin_end();
                let (fy, h) = (self.host.foot_root().1, self.frame_h());
                self.mount_set_view(&[("rootY", Some(json!(fy))), ("height", Some(json!(h)))]);
                b(true)
            }
            "lead" => b(self.lead(arg)),
            "land" => b(self.land(arg)),
            "air" => b(self.air(arg)),
            "setEnabled" => b(self.set_enabled(arg)),
            "setInteraction" => b(self.set_interaction(arg)),
            "tryAction" => {
                let n = arg.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                // this.gesture({kind}, true)：经倾听预算包装，不看启用名单
                let ok = self.listen_wrap("gesture", json!({"kind": n, "__force": true}).as_object().unwrap()) == json!(true);
                if ok { b(true) } else { json!(self.st.reason) }
            }
            "tryPose" => {
                let n = arg.get("name").and_then(|v| v.as_str()).map(String::from);
                if self.try_pose(n.as_deref()) { b(true) } else { json!(self.st.reason) }
            }
            // 动作预览（PRO-671，preview.rs）
            "segmentTable" => self.send_clip_table(),
            "trySegment" => b(self.preview_start(arg)),
            "stopSegment" => b(self.preview_end("stopped")),
            "destroy" => {
                self.destroy();
                Value::Null
            }
            _ => b(self.no(&format!("未知指令：{name}"))),
        };
        if !self.st.destroyed && self.st.ext_gesture.is_some() {
            self.ext_check();
        }
        v
    }
    fn place(&mut self) -> bool {
        // 动作预览中摆位置不复位（复位会切回候命、把预览剪掉）；预览完了接回的姿势照常
        if !self.previewing() && !self.keeps_held_pose() {
            self.listen_wrap("reset", &Map::new());
        }
        true
    }
    /// 换屏、改大小、落地后摆位置（Lua placeAt → syncWorld）。悬空、牵光标是 Lua 管进出的覆盖（接口 4.3：引擎不能因为别的指令打断），
    /// 这里不清：不然掉到 Dock 上沿时 world 先把「窗口悬空」清成候命，紧跟的 air off / land 就没有退出可播（11-12 用户报「没有落地动作」）。
    /// 躲边阶段的坐标同步也保留覆盖和退出回执；强制重定位先走 edge(relocate)。
    /// 坐在窗口边上（sit 覆盖，拖上去坐的、扶边坐的都算，起身途中也算）同样不清：Lua 的 sitState 只认 sit out，reset 不报它，
    /// 清了画面站着、Lua 还当她坐着（sitting() 一直为 true，再也坐不下）。点设置页之类任何一次鼠标松开（watch/window.lua 的
    /// windowMoved(f, true) → tellWorld）、改大小换屏（syncWorld 先 sit off 再 world）都会发 world（PRO-671 黑盒第 10 项）
    fn world(&mut self) -> bool {
        if !self.previewing() && !matches!(self.st.overlay.as_deref(), Some("edge") | Some("edgeReady") | Some("sit") | Some("sitReady") | Some("air") | Some("lead"))
            && !self.keeps_held_pose()
        {
            self.listen_wrap("reset", &Map::new());
        }
        true
    }
    /// world / place 摆位置时不 reset 的情形（#279 Mac 回报 issuecomment-7319024312）：状态机一直要的、声明了姿势内动作的姿势
    /// （shell.json「姿势内动作」，专注陪伴：study 没有停留毫秒，一停 25 分钟）正摆着——进入中、停住，或在做它的姿势内动作（翻页、换重心），
    /// 没有覆盖、没在走、没有排着的意图。reset 会不播退出直接切回候命停住，状态机还在 study，下一次状态变化（眨眼、气泡……）
    /// 又从候命重进一遍（0.3.17 重翻沙漏）。Lua 发 world 的地方很多、和专注无关：点一下她附近的窗口松手（watch/window.lua 的
    /// stopPush → N.pushed → tellWorld，不管挤没挤动）、改大小、换屏、上下卡片。她在这里没有走路位移要清，位置由外壳的 world 摆。
    /// 别的姿势（候命、倾听、回话姿势……）照旧 reset
    fn keeps_held_pose(&self) -> bool {
        if self.st.overlay.is_some() || self.p.sequence.is_some() || self.st.ext_gesture.is_some() || self.st.pending_walk.is_some() || self.st.walking || self.st.paste_card.is_some() {
            return false;
        }
        let t = self.target_pose();
        if t == "候命" || (self.host.pose_actions(&t).is_empty() && !self.host.pose_kept(&t)) {
            return false;
        }
        if self.table_action_pose().as_deref() == Some(t.as_str()) {
            return true;
        }
        self.rt.logical().is_pose_named(&t) && self.rt.phase() != Phase::Exit && !self.rt.has_pending()
    }
    fn white_walk(&mut self, why: &str) -> bool {
        self.st.reason = Some(why.into());
        let x = self.host.window_x();
        self.host.send(json!({"type": "walk", "state": "start", "x": x}));
        let x = self.host.window_x();
        self.host.send(json!({"type": "walk", "state": "stop", "x": x}));
        false
    }
    pub(crate) fn walk(&mut self, o: &Map<String, Value>) -> bool {
        let left = o.get("dir").and_then(|v| v.as_str()) == Some("left");
        let direction = if left { pk::LEFT } else { pk::RIGHT };
        if !self.cap_has("walk", if left { "left" } else { "right" }) || self.host.reduced_motion() {
            return self.white_walk("当前未具备完整转入/回正，或系统减弱动态");
        }
        if let Some(ov) = self.st.overlay.clone() {
            if ["edge", "edgeReady", "sit", "sitReady"].contains(&ov.as_str()) {
                self.st.pending_walk = Some(o.clone());
            }
            return self.white_walk("姿势交互中，等待退出");
        }
        if self.st.ext_gesture.as_ref().is_some_and(|g| g.stage == "ready") {
            return self.white_walk("扩框动作准备中");
        }
        let density = self.model.pack.density;
        if !self.st.walking {
            self.st.walk_base = self.host.root_x() - self.p.world_position() / density;
        }
        let current = self.host.root_x();
        let to = o.get("to").and_then(|v| v.as_f64()).filter(|x| x.is_finite()).map(|x| x + self.host.foot_root().0);
        let wo = WalkOptions {
            direction: Some(direction.into()),
            duration: o.get("ms").and_then(|v| v.as_f64()).filter(|x| x.is_finite()).map(|x| crate::jsmath::max(0.0, x)),
            distance: to.map(|t| (t - current).abs() * density),
            rate: Some(match o.get("speed") {
                None | Some(Value::Null) => 1.0,
                Some(v) => v.as_f64().unwrap_or(f64::NAN),
            }),
            ..Default::default()
        };
        let r = with_rt!(self, |rt, p, up| rt.walk(p, &wo, up));
        match r {
            Err(e) => self.no(&e.0),
            Ok(v) if v["ok"] != json!(true) => {
                let why = v["reason"].as_str().unwrap_or("").to_string();
                self.white_walk(&why)
            }
            Ok(_) => {
                self.wake();
                true
            }
        }
    }
    pub(crate) fn stop_walk(&mut self) -> bool {
        if self.p.sequence.is_some() {
            let r = crate::jsmath::max(1.75, self.p.state.rate);
            if let Err(e) = self.p.set_rate(r) {
                return self.no(&e.0);
            }
        }
        if let Err(e) = self.p.stop_walk(false, None, None) {
            return self.no(&e.0);
        }
        self.wake();
        true
    }
    /// gesture({kind, speed?, prepSpeed?})：speed = 动作本身倍速，prepSpeed = 先收的姿势用的倍速（11-12，都可选）
    pub(crate) fn gesture(&mut self, n: &str, force: bool, arg: &Map<String, Value>) -> bool {
        if crate::face::truthy(arg.get("idle")) {
            // 坐着时 feedback_drain 因 overlay 恒为 busy 不会取、也不会丢过期项（PRO-563 黑盒：坐稳 41 秒后仍被挡）：闸这里先丢过期的
            self.feedback_prune_expired();
            if !self.st.fb_queue.is_empty() {
                return self.no("等待位有反馈动作，日常小动作让路");
            }
        }
        let act = self.st.set.get(pk::ACTION).and_then(|a| a.get(n)).cloned();
        if let Some(t) = act.as_ref().and_then(|a| a.get(pk::HOST_TAKEOVER)).filter(|v| crate::face::truthy(Some(v))) {
            return self.no(&format!("动作需宿主接管协议：{}", crate::pack::js_to_string(t)));
        }
        if !self.cap_has("actions", n) {
            return self.no(&format!("缺完整动作或转身包装：{n}"));
        }
        // #171 第 7 组：坐稳（坐窗口边沿停住）时，动作的「从姿势」里登记了坐姿段的，在坐姿里播、播完回坐姿停住，覆盖不丢；
        // 没登记的照旧拒。坐下途中、起身途中、上一个坐姿小动作还在播时都拒（不排队：排在后面的意图会丢掉坐姿，见 seat_gesture_block）
        let seated = self.st.overlay.is_some();
        if n == "坐沿碰手" || (!seated && self.allowed("sitEdgeIdle", n)) {
            return self.no("这个动作只从对应的坐姿触发");
        }
        if seated {
            // 坐姿段要真在包里（登记了、缺段文件的照旧拒，不然播不起来、卡在「进行中」）
            let in_seat = self.rt.pose_action_clips(n, SEAT).is_some();
            if !in_seat || self.st.overlay.as_deref() != Some("sit") {
                return self.no("姿势交互中");
            }
            if let Some(why) = self.seat_gesture_block(act.as_ref()) {
                return self.no(why);
            }
        }
        // #236 姿势内动作（shell.json「姿势内动作」声明）：停在声明过的姿势里（不是叠加，是状态机要的姿势，如专注陪伴）时，名单上的动作
        // 按「从姿势」段在这个姿势里播、播完回它的停住（不接候命，道具不收）。段文件不在包里、上一个姿势内动作还在播、姿势还没停稳
        // 都拒，不排队（排着的动作执行时 Runtime 已不在这个姿势里，会按 run_action 接候命）
        let in_pose = if seated {
            None
        } else {
            let pose = self.rt.logical().pose_name().map(String::from).or_else(|| self.table_action_pose());
            pose.filter(|p| self.pose_action_declared(p, n))
        };
        if let Some(pose) = &in_pose {
            if self.rt.pose_action_clips(n, pose).is_none() {
                return self.no(&format!("姿势内动作缺段：{n}"));
            }
            if self.rt.logical().is_action() {
                return self.no("姿势内动作进行中");
            }
            if self.rt.phase() != Phase::Stay || self.rt.has_pending() || !self.rt.route().is_empty() || self.p.sequence.is_some() {
                return self.no("姿势还没停稳");
            }
        }
        let inter = match n {
            "碰光标左" | "碰光标右" => Some("碰光标"),
            "挡手别脸" => Some("挡手"),
            _ => None,
        };
        if !force && !self.allowed("actions", n) && !inter.is_some_and(|i| self.has_interaction(i, false)) {
            return self.no(&format!("动作未启用：{n}"));
        }
        if self.host.reduced_motion() {
            return self.no("系统减弱动态");
        }
        let mut rates = [None, None];
        for (i, k) in ["speed", "prepSpeed"].iter().enumerate() {
            if let Some(v) = arg.get(*k) {
                match v.as_f64() {
                    Some(x) if x.is_finite() && x > 0.0 => rates[i] = Some(x),
                    _ => return self.no(&format!("{k}必须为有限正数")),
                }
            }
        }
        // 持续姿势（PRO-565）：站着闲着、反馈表这条写了「持续姿势」、动作登记给了这个姿势（复制、粘贴）：先进姿势（拿纸）、
        // 播「从姿势」段、停在姿势的停住里，同组下一条从停住接（上面的 in_pose 路）。条件不全（没写、包里没有、没启用、在忙）
        // 回 None，照旧走下面原来的动作。动作自己回候命的（保存）不进来：停在姿势里时它走下面的普通路（「从姿势」直达、回候命）
        if in_pose.is_none() && !seated {
            if let Some(pose) = self.hold_entry(n, arg) {
                let rate = rates[0];
                self.st.hold = Some(HoldPose { pose: pose.clone(), stay_at: None });
                let r = with_rt!(self, |rt, p, up| rt.action_enter_pose(p, n, &pose, rate, up));
                if let Err(e) = r {
                    self.st.hold = None;
                    return self.no(&e.0);
                }
                self.wake();
                return true;
            }
        }
        if seated {
            let rate = rates[0];
            let r = with_rt!(self, |rt, p, up| rt.action_in_pose(p, n, SEAT, rate, up));
            if let Err(e) = r {
                return self.no(&e.0);
            }
            // 播的时候程序化晃脚、复制粘贴保存的道具反馈让路（seated_motion 只在坐姿停住时出，这里把没出完的反馈收掉）
            self.st.seat_feedback = None;
            self.wake();
            return true;
        }
        if let Some(pose) = in_pose {
            let rate = rates[0];
            let r = with_rt!(self, |rt, p, up| rt.action_in_pose(p, n, &pose, rate, up));
            if let Err(e) = r {
                return self.no(&e.0);
            }
            self.wake();
            return true;
        }
        // 11-12 普通动作扩框（#44）：照扶边坐的握手——先钉住画面、视图往下伸，报 ready；宿主伸好窗口发 gestureGo 才播
        if let Some(ext) = act.as_ref().and_then(|a| a.get(pk::HOST_EXTENSION)).and_then(|v| v.get(pk::EXTEND_DOWN)).and_then(|v| v.as_f64()).filter(|x| *x > 0.0) {
            if self.st.ext_gesture.is_some() {
                return self.no("扩框动作进行中");
            }
            if self.p.sequence.is_some() {
                return self.no("在走，扩框动作等站定");
            }
            self.st.ext_gesture = Some(ExtGesture { kind: n.into(), stage: "ready".into(), ext, rate: rates[0], prep_rate: rates[1], intent: 0, started: false });
            self.st.sit_pinned = true;
            self.host.sit_pin_begin();
            let (ry, h) = (self.st.root_point.1, self.frame_h());
            self.mount_set_view(&[("rootY", Some(json!(ry))), ("height", Some(json!(h + ext)))]);
            self.host.send(json!({"type": "gesture", "state": "ready", "kind": n, "reachDown": ext}));
            return true;
        }
        let r = with_rt!(self, |rt, p, up| rt.action_prep(p, n, rates[0], rates[1], up));
        if let Err(e) = r {
            return self.no(&e.0);
        }
        // 持续姿势里播了不在姿势内动作名单上的动作（保存：「从姿势」直达、播完回候命；别的动作先收姿势再播）：这一轮持续姿势结束
        self.st.hold = None;
        self.wake();
        true
    }
    fn gesture_go(&mut self) -> bool {
        let Some(g) = self.st.ext_gesture.as_mut().filter(|g| g.stage == "ready") else {
            return self.no("未等到gesture ready");
        };
        g.stage = "playing".into();
        let (k, rate, prep) = (g.kind.clone(), g.rate, g.prep_rate);
        let r = with_rt!(self, |rt, p, up| rt.action_prep(p, &k, rate, prep, up));
        if let Err(e) = r {
            return self.no(&e.0);
        }
        let serial = self.rt.intent_serial();
        if let Some(g) = self.st.ext_gesture.as_mut() {
            g.intent = serial;
        }
        self.wake();
        true
    }
    fn gesture_done(&mut self) -> bool {
        if !self.st.ext_gesture.as_ref().is_some_and(|g| g.stage == "out") {
            return self.no("没有收尾的扩框动作");
        }
        self.st.ext_gesture = None;
        self.pin_end();
        let (fy, h) = (self.host.foot_root().1, self.frame_h());
        self.mount_set_view(&[("rootY", Some(json!(fy))), ("height", Some(json!(h)))]);
        true
    }
    fn ext_out(&mut self) {
        let Some(g) = self.st.ext_gesture.as_mut() else { return };
        if g.stage == "out" {
            return;
        }
        g.stage = "out".into();
        let k = g.kind.clone();
        self.host.send(json!({"type": "gesture", "state": "out", "kind": k}));
    }
    /// 扩框动作做完没有：开播前意图就被换掉 → 收；开播后离开了这个动作、又不在取消过渡里 → 收
    fn ext_check(&mut self) {
        let Some(g) = self.st.ext_gesture.as_mut() else { return };
        if g.stage != "playing" {
            return;
        }
        if self.rt.logical().action_name() == Some(g.kind.as_str()) {
            g.started = true;
            return;
        }
        let done = if g.started { self.p.state.internal.is_none() } else { self.rt.intent_serial() != g.intent };
        if done {
            self.ext_out();
        }
    }
    /// feedbackFor(kind, key)
    pub(crate) fn feedback_for(&mut self, kind: &str, key: Option<&Value>) -> bool {
        if self.st.destroyed {
            return self.no("引擎已销毁");
        }
        if matches!(self.st.overlay.as_deref(), Some("edge") | Some("edgeReady")) {
            return self.no("躲边期间跳过反馈");
        }
        let row = match self.st.feedback.get("feedback") {
            // JS 是 `触发?.[kind] === key`：key 是 undefined（指令没带）时，配到第一条没写这一类触发的
            Some(Value::Object(m)) => m
                .iter()
                .find(|(_, v)| match (v.get("trigger").and_then(|t| t.get(kind)), key) {
                    (None, None) => true,
                    (Some(a), Some(b)) => a == b,
                    _ => false,
                })
                .map(|(n, v)| (n.clone(), v.clone())),
            _ => None,
        };
        let Some((name, value)) = row else { return self.no("没有反馈映射") };
        // 接续组（#171 PR-7）：同组的几条在等待位里按到达顺序排（见 FEEDBACK_CHAIN_MAX）。空字符串当没写
        let group = value.get("continuationGroup").and_then(Value::as_str).filter(|g| !g.is_empty()).map(String::from);
        // 持续姿势（PRO-565）：同组接续时想停在的姿势（拿纸）。空字符串当没写。随动作一起带给 gesture（立刻播和等待位里取出来播都带）
        let hold = value.get("sustainedPose").and_then(Value::as_str).filter(|g| !g.is_empty()).map(String::from);
        // 手还在唇前时，姿势自己的退出段就是取消静音。回候命后才用普通试声动作。
        if value.get("preferredExitPose").and_then(Value::as_str).is_some_and(|p| self.rt.logical().is_pose_named(p)) {
            return true;
        }
        let now = self.host.now();
        if !now.is_finite() {
            return self.no("反馈时钟必须为有限毫秒");
        }
        let last = self.st.feedback_history.iter().find(|x| x.0 == name).map(|x| x.1).unwrap_or(f64::NEG_INFINITY);
        if now - last < 10000.0 {
            return self.no("反馈冷却中");
        }
        let names: Vec<String> = value
            .get("actions")
            .and_then(|v| v.as_array())
            .map(|a| a.iter().filter_map(|x| x.as_str()).filter(|x| self.cap_has("actions", x) && self.allowed("actions", x)).map(String::from).collect())
            .unwrap_or_default();
        if names.is_empty() {
            return self.no("反馈没有可用且已启用的动作");
        }
        let different: Vec<&String> = names.iter().filter(|x| Some(*x) != self.st.feedback_last.as_ref()).collect();
        let choices: Vec<&String> = if different.is_empty() { names.iter().collect() } else { different };
        let random = self.host.random();
        if !random.is_finite() || !(0.0..1.0).contains(&random) {
            return self.no("反馈随机值必须在[0,1)内");
        }
        let n = choices[(random * choices.len() as f64).floor() as usize].clone();
        // 正在做动作 / 叠加 / 扩框：不抢，记进等待位（见 FEEDBACK_EXPIRE_MS）
        let seated = self.st.drag_sit && self.st.exit_overlay.is_none()
            && matches!(self.st.overlay.as_deref(), Some("sit") | Some("sitReady"));
        let seat_cue = ["copied", "pasted", "saved"].into_iter().find(|&k| kind == "feedback" && key.and_then(Value::as_str) == Some(k));
        if let Some(cue) = seat_cue.filter(|_| seated) {
            self.st.seat_feedback = Some((cue, None));
            self.wake();
        } else if self.feedback_busy() || self.feedback_chain_waiting(group.as_deref()) {
            // 同组的还在等、手上闲着（上一条刚做完、这一帧还没取）：排到后面再取，不插到前面
            self.feedback_wait(FeedbackWait { name: n.clone(), at: now, group, hold });
            self.feedback_drain();
        } else if self.listen_wrap("gesture", &gesture_arg(&n, hold.as_deref())) != json!(true) {
            return false;
        }
        match self.st.feedback_history.iter_mut().find(|x| x.0 == name) {
            Some(x) => x.1 = now,
            None => self.st.feedback_history.push((name, now)),
        }
        self.st.feedback_last = Some(n);
        true
    }
    /// 反馈动作要不要让路（记进等待位）：在做动作（含排着的）、姿势叠加（躲边、坐着……）、宿主扩框动作（坐下）
    fn feedback_busy(&self) -> bool {
        self.st.overlay.is_some() || self.st.ext_gesture.is_some() || self.rt.logical().is_action() || self.action_queued()
    }
    /// 反馈类 react / turn 的打断（11-12）：不抢正在做的动作、不动叠加和扩框；只在走着时收步（同以前）
    fn interrupt_soft(&mut self) {
        self.st.called_rate = None;
        if self.st.overlay.is_none() && self.p.sequence.is_some() {
            self.stop_walk();
        }
    }
    fn interrupt(&mut self) -> bool {
        self.st.called_rate = None;
        if self.st.ext_gesture.as_ref().is_some_and(|g| g.stage == "ready") {
            self.ext_out();
        }
        if self.st.overlay.is_some() {
            return self.no("姿势交互中，须使用对应退出指令");
        }
        if self.p.sequence.is_some() {
            return self.stop_walk();
        }
        if self.rt.logical().is_action() {
            let r = with_rt!(self, |rt, p, up| rt.cancel(p, 160.0, up));
            match r {
                Err(e) => return self.no(&e.0),
                Ok(v) if v["ok"] != json!(true) => {
                    let why = v["reason"].as_str().unwrap_or("动作缺少合法取消路线").to_string();
                    return self.no(&why);
                }
                Ok(_) => self.wake(),
            }
        }
        true
    }
    /// 被叫的打断（11-12）：called = {blendMs, speed, poseSpeed?}（Lua 只在 react listen、turn listen_start、启动器呼出时带）。
    /// 在做动作或姿势时不播完美术的取消接续 / 退出，按 quick_lead_in 从当前画面缓 blendMs 接到回候命路上离候命最近、插值得过去的一帧，
    /// 余段 speed 倍速播完；接不上照旧 interrupt。poseSpeed：接下来倾听姿势的进入段倍速（show_pose 用一次）
    pub(crate) fn called_opts(&mut self, o: &Map<String, Value>) -> std::result::Result<Option<(f64, f64, Option<f64>)>, ()> {
        let Some(c) = o.get("called").filter(|v| crate::face::truthy(Some(v))) else { return Ok(None) };
        let mut v = [None, None, None];
        for (i, k) in ["blendMs", "speed", "poseSpeed"].iter().enumerate() {
            if let Some(x) = c.get(*k) {
                match x.as_f64() {
                    Some(x) if x.is_finite() && x > 0.0 => v[i] = Some(x),
                    _ => {
                        self.no(&format!("called.{k}必须为有限正数"));
                        return Err(());
                    }
                }
            }
        }
        Ok(Some((v[0].unwrap_or(80.0), v[1].unwrap_or(1.0), v[2])))
    }
    /// 被叫的快路回候命（react / turn 的打断、listen_start 的倾听预算共用）：接上了返回 true
    pub(crate) fn called_lead_in(&mut self, c: (f64, f64, Option<f64>)) -> bool {
        self.st.called_rate = c.2;
        self.st.fb_queue.clear();
        self.st.hold = None; // 被叫：持续姿势结束，Runtime 还在姿势里，照姿势内动作的老路（取消接续）收
        if self.st.overlay.is_some() || self.p.sequence.is_some() || self.st.ext_gesture.is_some() {
            return false;
        }
        // #236 停在声明了姿势内动作的姿势里、或在做它的姿势内动作：姿势内动作的段尾是这个姿势的停住（带道具），不能拿它当候命。
        // 当前段在动作集「取消接续」里有登记就照登记的路收（专注的取消退出：先收道具，倾听排在后面）。没登记的：停住照旧走下面的
        // 快路（本来就接到姿势的退出段上）；姿势内动作接到这个姿势的退出段上回候命，接不上就让它播完回停住——状态机要的姿势
        // 排在后面（倾听预算的 listen_prepare），或播完时由 event_raw 接回，都先播这个姿势的退出（Runtime::settle_after_pose_action）
        if let Some(pose) = self.pose_action_context() {
            if self.cancel_by_policy() {
                return true;
            }
            if self.rt.logical().is_action() {
                if let Some(lead_in) = self.rt.quick_lead_in_exit(self.p, &pose, c.0, c.1, Phase::Exit, &Logical::Retreat) {
                    with_rt!(self, |rt, p, up| {
                        rt.lead_in_idle(p, lead_in, up);
                        Ok::<(), crate::Error>(())
                    })
                    .ok();
                    self.wake();
                }
                return true;
            }
        }
        let Some(lead_in) = self.rt.quick_lead_in(self.p, c.0, c.1, Phase::Exit, &Logical::Retreat) else { return false };
        with_rt!(self, |rt, p, up| {
            rt.lead_in_idle(p, lead_in, up);
            Ok::<(), crate::Error>(())
        })
        .ok();
        self.wake();
        true
    }
    fn interrupt_called(&mut self, c: (f64, f64, Option<f64>)) -> bool {
        self.st.fb_queue.clear();
        self.st.hold = None;
        if self.st.overlay.is_some() || self.p.sequence.is_some() || self.st.ext_gesture.is_some() {
            return self.interrupt();
        }
        if self.called_lead_in(c) {
            return true;
        }
        let rate = self.st.called_rate;
        let ok = self.interrupt();
        self.st.called_rate = rate;
        ok
    }
    /// react：被叫（带 called）立刻打断；别的（反馈、状态变化）不抢正在做的动作，反馈动作按等待位走（见 FEEDBACK_EXPIRE_MS）
    fn react(&mut self, o: &Map<String, Value>) -> bool {
        match self.called_opts(o) {
            Err(()) => return false,
            Ok(Some(c)) => {
                if !self.interrupt_called(c) {
                    return false;
                }
            }
            Ok(None) => self.interrupt_soft(),
        }
        if o.get("pose").and_then(Value::as_str).is_some_and(|p| self.cap_has("poses", p) && self.allowed("poses", p)) {
            return true;
        }
        if let Some(f) = o.get("feedback").filter(|v| crate::face::truthy(Some(v))) {
            return self.feedback_for("feedback", Some(f));
        }
        self.feedback_for("react", o.get("kind"))
    }
    fn turn(&mut self, o: &Map<String, Value>) -> bool {
        match self.called_opts(o) {
            Err(()) => return false,
            Ok(Some(c)) => {
                if !self.interrupt_called(c) {
                    return false;
                }
            }
            Ok(None) => self.interrupt_soft(),
        }
        self.feedback_for("turn", o.get("event"))
    }
    pub(crate) fn reset(&mut self) {
        self.preview_dropped();
        self.end_paste_card("cancelled");
        self.st.called_rate = None;
        self.st.fb_queue.clear();
        self.st.hold = None;
        if self.st.ext_gesture.is_some() {
            self.ext_out();
        }
        self.st.peek = None;
        self.st.overlay = None;
        self.st.exit_overlay = None;
        self.st.wait_land = false;
        self.st.landed = false;
        self.st.land_rush = None;
        self.st.air_jump = false;
        self.st.pending_walk = None;
        self.st.walking = false;
        self.pin_end();
        let r = with_rt!(self, |rt, p, up| rt.reset_pose(p, "候命", ResetOptions::default(), up));
        if let Err(e) = r {
            self.no(&e.0);
        }
        let (h, fy) = (self.frame_h(), self.host.foot_root().1);
        self.mount_set_view(&[("clip", None), ("height", Some(json!(h))), ("rootY", Some(json!(fy)))]);
        self.wake();
    }
    fn enter_overlay(&mut self, kind: &str, pose: &str) -> bool {
        self.enter_overlay_rate(kind, pose, None, None)
    }
    fn enter_overlay_rate(&mut self, kind: &str, pose: &str, rate: Option<f64>, prep: Option<f64>) -> bool {
        self.st.overlay = Some(kind.into());
        let r = with_rt!(self, |rt, p, up| rt.pose_prep(p, pose, rate, prep, up));
        if let Err(e) = r {
            return self.no(&e.0);
        }
        self.wake();
        true
    }
    fn exit(&mut self, kind: &str, pose: &str) -> bool {
        // 正在播这个姿势登记的进入 / 停住 / 退出段，或进它的短过渡（内部.过渡，逻辑段是这个姿势）：退出照常排在它后面播，不走取消
        let cur = self.p.state.name.as_str();
        let own = [pk::POSE_ENTER, pk::POSE_STAY, pk::POSE_EXIT].into_iter().any(|k| self.rt.catalog.pose_clip(pose, k).as_deref() == Some(cur));
        // 坐着被拎起的过渡段（#171 第 7 组，逻辑段记在被拎起名下）也算进被拎起：中途松手排在它后面播被拎起的退出，不走取消
        let bridge = kind == "lead" && self.seat_lift_clip().as_deref() == Some(cur);
        let entered = own || ((cur.starts_with(crate::play::runtime::BLEND_CLIP) || bridge) && self.rt.logical().is_pose_named(pose));
        if entered && self.rt.phase() == Phase::Enter && (kind == "edge" || kind == "sit") {
            let r = with_rt!(self, |rt, p, up| rt.reverse_to_idle(p, up));
            if let Err(e) = r {
                return self.no(&e.0);
            }
            self.st.exit_overlay = Some(ExitOverlay { kind: kind.into(), clip: Some(self.p.state.name.clone()) });
        } else if !entered {
            if self.p.sequence.is_some() {
                return self.no("仍在安全收步，尚不能开始该姿势退出");
            }
            let r = with_rt!(self, |rt, p, up| rt.cancel(p, 160.0, up));
            match r {
                Err(e) => return self.no(&e.0),
                Ok(v) if v["ok"] != json!(true) => {
                    let why = v["reason"].as_str().unwrap_or("缺少合法退出路线").to_string();
                    return self.no(&why);
                }
                Ok(_) => {}
            }
            let clip = self.rt.last_cancel.as_ref().and_then(|c| c.completion_segment.clone()).unwrap_or_else(|| "内部.退回".into());
            self.st.exit_overlay = Some(ExitOverlay { kind: kind.into(), clip: Some(clip) });
        } else {
            let clip = self.rt.catalog.pose_clip(pose, pk::POSE_EXIT);
            self.st.exit_overlay = Some(ExitOverlay { kind: kind.into(), clip });
            let r = with_rt!(self, |rt, p, up| rt.stop(p, up));
            if let Err(e) = r {
                return self.no(&e.0);
            }
        }
        self.wake();
        true
    }
    /// 探头要的东西：（退出段名、退出段毫秒、退出段的运行约束、逻辑段名）
    fn peek_parts(&self) -> Option<(String, f64, Value, Logical)> {
        let pose = self.edge_pose();
        let exit = self.rt.catalog.pose_clip(&pose, pk::POSE_EXIT)?;
        self.rt.catalog.pose_clip(&pose, pk::POSE_STAY)?;
        let ms = self.model.pack.animation(&exit)?.ms;
        let cut = self.st.set.get(pk::CONSTRAINTS).and_then(|m| m.get(&exit)).cloned().unwrap_or_else(|| json!({}));
        Some((exit, ms, cut, Logical::Pose(pose)))
    }
    /// 现在在退出段的哪一刻（探头中 / 缩回中）
    fn peek_at(&self) -> f64 {
        let s = &self.p.state;
        match (s.name.as_str(), s.internal.as_deref()) {
            ("内部.探头", Some(c)) => crate::jsmath::min(s.t, c.anim.ms) + c.source.as_ref().map(|q| q.start).unwrap_or(0.0),
            ("内部.探头回", Some(c)) => crate::jsmath::max(0.0, c.reverse.as_ref().map(|q| q.until).unwrap_or(0.0) - s.t),
            _ => 0.0,
        }
    }
    /// 退出段的源采样内部段：从 start 起播 ms 毫秒
    fn peek_source(&self, exit: &str, ms: f64, start: f64, cut: Value) -> InternalClip {
        let mut anim = self.model.pack.empty_animation(ms);
        anim.ms = ms;
        InternalClip {
            anim,
            source: Some(SourceSample { name: exit.into(), clip: ClipRef::Pack(exit.into()), start, rate: 1.0, internal_source: false, direction: 1.0 }),
            reverse: None,
            start_pose: None,
            start_input_face: None,
            inherit_expression: None,
            run_constraints: Some(cut),
            max_rate: None,
        }
    }
    /// edgePeek({on})（11-12 用户：鼠标停在躲着的她露出来的那块上，她探出头）：探头 = 躲边退出段播到 EDGE_PEEK 毫秒停住；
    /// off 反向采样倒回、接停住循环。探着头她没出来：覆盖还是 edge、不报 edge out
    fn edge_peek(&mut self, o: &Map<String, Value>) -> bool {
        let parts = self.peek_parts();
        if self.st.overlay.as_deref() != Some("edge") || self.st.exit_overlay.is_some() || parts.is_none() {
            return self.no("没躲好");
        }
        let (exit, ms, cut, logical) = parts.unwrap();
        let pose = self.edge_pose();
        if crate::face::truthy(o.get("on")) {
            let at = match self.st.peek.as_deref() {
                Some("out") => return self.no("已经探着"),
                Some("back") => self.peek_at(),
                _ => {
                    if self.rt.pose_name() != Some(pose.as_str()) || self.rt.phase() != Phase::Stay {
                        return self.no("还没躲好");
                    }
                    0.0
                }
            };
            let end = crate::jsmath::min(EDGE_PEEK, ms);
            self.st.peek = Some("out".into());
            let clip = self.peek_source(&exit, crate::jsmath::max(1.0, end - at), at, cut);
            let item = RouteItem { clip: "内部.探头".into(), internal: Some(Rc::new(clip)), looped: None, phase: Some(Phase::Peek), logical: Some(logical), rate: None };
            with_rt!(self, |rt, p, up| { rt.start(p, vec![item], up); Ok::<(), crate::Error>(()) }).ok();
            self.wake();
            return true;
        }
        if self.st.peek.as_deref() != Some("out") {
            return self.no("没在探头");
        }
        let at = self.peek_at();
        self.st.peek = Some("back".into());
        let ms_back = crate::jsmath::max(1.0, at);
        let mut anim = self.model.pack.empty_animation(ms_back);
        anim.ms = ms_back;
        let clip = InternalClip {
            anim,
            source: None,
            reverse: Some(ReverseSample { name: exit.clone(), clip: ClipRef::Pack(exit.clone()), until: at }),
            start_pose: None,
            start_input_face: None,
            inherit_expression: None,
            run_constraints: None,
            max_rate: None,
        };
        let stay = self.rt.catalog.pose_clip(&pose, pk::POSE_STAY).unwrap_or_default();
        let back = RouteItem { clip: "内部.探头回".into(), internal: Some(Rc::new(clip)), looped: None, phase: Some(Phase::Peek), logical: Some(logical.clone()), rate: None };
        let hold = RouteItem { clip: stay, internal: None, looped: Some(true), phase: Some(Phase::Stay), logical: Some(logical), rate: None };
        with_rt!(self, |rt, p, up| { rt.start(p, vec![back, hold], up); Ok::<(), crate::Error>(()) }).ok();
        self.wake();
        true
    }
    fn edge_pose(&self) -> String {
        format!("躲屏幕边{}", if self.st.edge_side.as_deref() == Some("left") { pk::LEFT } else { pk::RIGHT })
    }
    fn edge(&mut self, o: &Map<String, Value>) -> bool {
        if crate::face::truthy(o.get("on")) {
            let side = if o.get("side").and_then(|v| v.as_str()) == Some("left") { "left" } else { "right" };
            if !self.has_interaction("躲边", false) || self.st.overlay.is_some() || self.p.sequence.is_some() {
                self.host.send(json!({"type": "edge", "state": "no", "side": side, "why": "缺完整转身或当前有其他互动"}));
                return false;
            }
            self.st.fb_queue.clear();
            self.st.edge_side = Some(side.into());
            self.st.overlay = Some("edgeReady".into());
            let pose = self.edge_pose();
            let clip = self.rt.catalog.pose_clip(&pose, pk::POSE_STAY).unwrap_or_default();
            let cut = self.st.set.get(pk::CONSTRAINTS).and_then(|m| m.get(&clip)).and_then(|m| m.get(pk::CROP));
            let line = cut.and_then(|c| c.get(side)).and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
            let (d, rx) = (self.model.pack.density, self.host.foot_root().0);
            let distance = if side == "left" { -(rx + line / d) } else { rx + line / d - self.frame_w() };
            let dv = if distance.is_finite() { json!(distance) } else { Value::Null };
            self.host.send(json!({"type": "edge", "state": "ready", "side": side, "lineGap": dv}));
            return true;
        }
        if crate::face::truthy(o.get("relocate")) {
            if matches!(self.st.overlay.as_deref(), Some("edge") | Some("edgeReady")) {
                self.reset();
                self.st.edge_side = None;
                self.host.send(json!({"type": "edge", "state": "out"}));
            }
            return true;
        }
        if self.st.exit_overlay.as_ref().is_some_and(|exit| exit.kind == "edge") {
            return true;
        }
        match self.st.overlay.as_deref() {
            Some("edgeReady") => {
                self.st.overlay = None;
                self.st.edge_side = None;
                self.host.send(json!({"type": "edge", "state": "out"}));
                true
            }
            Some("edge") if self.st.peek.is_some() && self.st.exit_overlay.is_none() && self.peek_parts().is_some() => {
                // 探着头叫出来：从探头那一刻接着播退出
                let (exit, ms, cut, logical) = self.peek_parts().unwrap();
                let at = self.peek_at();
                self.st.peek = None;
                self.st.exit_overlay = Some(ExitOverlay { kind: "edge".into(), clip: Some("内部.探头出".into()) });
                let clip = self.peek_source(&exit, crate::jsmath::max(1.0, ms - at), at, cut);
                let item = RouteItem { clip: "内部.探头出".into(), internal: Some(Rc::new(clip)), looped: None, phase: Some(Phase::Exit), logical: Some(logical), rate: None };
                with_rt!(self, |rt, p, up| { rt.start(p, vec![item], up); Ok::<(), crate::Error>(()) }).ok();
                self.wake();
                true
            }
            Some("edge") => {
                let pose = self.edge_pose();
                self.exit("edge", &pose)
            }
            _ => self.no("没有躲边"),
        }
    }
    fn sit_extension(&mut self) -> f64 {
        if let Some(x) = self.st.sit_extension {
            return x;
        }
        let mut max_y = 0.0f64;
        if let Some(Value::Object(m)) = self.st.set.get(pk::POSE).and_then(|p| p.get("坐窗口边沿")) {
            for v in m.values() {
                let Some(name) = v.as_str() else { continue };
                let Some(a) = self.model.pack.animation(name) else { continue };
                let ms = a.ms;
                for i in 0..=24 {
                    let Ok(pose) = self.model.sample(name, ms * i as f64 / 24.0, &Map::new(), None) else { continue };
                    let Ok(ds) = self.model.drawables(&pose, None) else { continue };
                    for d in ds {
                        for j in (1..d.positions.len()).step_by(2) {
                            max_y = crate::jsmath::max(max_y, d.positions[j] as f64);
                        }
                    }
                }
            }
        }
        let x = crate::jsmath::max(0.0, (self.st.root_point.1 + max_y / self.model.pack.density - self.frame_h() + 2.0).ceil());
        self.st.sit_extension = Some(x);
        x
    }
    /// 停住帧的座面锚相对未下伸的人物框左边和底边的位置，单位为一倍点。
    fn sit_surface(&self) -> Option<Value> {
        let clip = self.rt.catalog.pose_clip("坐窗口边沿", pk::POSE_STAY)?;
        let pose = self.model.sample(&clip, 0.0, &Map::new(), None).ok()?;
        let visible = self.rt.anchor_point(&pose, pk::VISIBLE_SEAT);
        let [x, y] = visible.or_else(|| self.rt.anchor_point(&pose, "窗口座面"))?;
        if !x.is_finite() || !y.is_finite() {
            return None;
        }
        let ((rx, ry), density) = (self.st.root_point, self.model.pack.density);
        Some(json!({ "left": rx + x / density, "bottom": self.frame_h() - ry - y / density, "visible": visible.is_some() }))
    }
    /// 坐着时一个带坐姿段的动作现在能不能播（#171 第 7 组）：只在坐稳停住、没在起身、没排着别的时候播；不能播给原因。
    /// 坐下途中 / 起身途中 / 上一个坐姿小动作还在播都拒，不排队：Runtime 排着的动作播完接的是候命，坐姿会丢
    fn seat_gesture_block(&self, act: Option<&Value>) -> Option<&'static str> {
        if self.st.exit_overlay.is_some() {
            return Some("坐姿退出中");
        }
        if self.seat_action_playing() {
            return Some("坐姿小动作进行中");
        }
        if self.rt.phase() != Phase::Stay || !self.rt.logical().is_pose_named(SEAT) || self.rt.has_pending() || !self.rt.route().is_empty() {
            return Some("还没坐稳");
        }
        if act.and_then(|a| a.get(pk::HOST_EXTENSION)).is_some_and(|v| crate::face::truthy(Some(v))) {
            return Some("坐着不做扩框动作");
        }
        None
    }
    // 坐姿画布上的 1 倍点，点击已通过原生人物像素命中。离开用稍大的半径，允许从原来的手位跟到伸出的手。
    fn seat_pointer(&mut self, arg: &Map<String, Value>, tap: bool) -> bool {
        if self.st.overlay.as_deref() != Some("sit") || self.st.exit_overlay.is_some() {
            return false;
        }
        let enabled = self.has_interaction("碰手", false) && !self.host.reduced_motion();
        let point = arg.get("x").and_then(Value::as_f64).zip(arg.get("y").and_then(Value::as_f64));
        let Some((x, y)) = point.filter(|_| enabled) else {
            let changed = self.retract_hand();
            return !tap && changed;
        };
        if self.st.hand_side.is_none() && (tap || self.seat_gesture_block(None).is_some()) {
            self.st.hand_hover = None;
            return false;
        }
        let Some(palms) = self.seat_palms() else { return false };
        let distance = |p: [f64; 2]| (x - p[0]).hypot(y - p[1]);
        if let Some(side) = self.st.hand_side {
            let near = palms[side].map(distance).unwrap_or(f64::INFINITY);
            if tap && near <= 5.0 {
                // 回碰途中也消费点手，避免连点排第二次回碰或打开聊天。
                if self.rt.logical().is_pose_named(HANDS[side].0) {
                    if let Err(e) = with_rt!(self, |rt, p, up| rt.action_in_pose(p, "坐沿碰手", HANDS[side].0, None, up)) {
                        self.no(&e.0);
                    }
                    self.wake();
                }
                return true;
            }
            if tap || (near > 18.0 && self.st.hand_hover.is_none_or(|(_, _, origin)| distance(origin) > 14.0)) {
                let changed = self.retract_hand();
                return !tap && changed;
            }
            return false;
        }
        let nearest = palms.into_iter().enumerate().filter_map(|(side, p)| p.map(|p| (side, p, distance(p))))
            .filter(|(_, _, d)| *d <= 10.0).min_by(|a, b| a.2.total_cmp(&b.2));
        let Some((side, palm, _)) = nearest else { self.st.hand_hover = None; return false };
        let pose = HANDS[side].0;
        if !self.allowed("poses", pose) || !self.allowed("actions", "坐沿碰手") || self.rt.pose_action_clips("坐沿碰手", pose).is_none() {
            return false;
        }
        let now = self.host.clock();
        if !self.st.hand_hover.is_some_and(|(s, _, _)| s == side) {
            self.st.hand_hover = Some((side, now, palm));
        } else if self.st.hand_hover.is_some_and(|(_, start, _)| now - start >= 350.0) {
            if let Err(e) = with_rt!(self, |rt, p, up| rt.pose_after(p, pose, vec![], None, up)) {
                return self.no(&e.0);
            }
            self.st.hand_side = Some(side);
            self.wake();
            return true;
        }
        false
    }

    fn seat_palms(&self) -> Option<[Option<[f64; 2]>; 2]> {
        let frame = self.rt.frame(self.p).ok()?;
        Some(HANDS.map(|(_, name)| self.rt.anchor_point(&frame, name).map(|[x, y]| [
            self.st.root_point.0 + x / self.model.pack.density,
            self.st.root_point.1 + y / self.model.pack.density,
        ])))
    }

    fn retract_hand(&mut self) -> bool {
        self.st.hand_hover = None;
        if let Some(side) = self.st.hand_side.take() {
            if let Err(e) = with_rt!(self, |rt, p, up| rt.retract_hand(p, HANDS[side].0, SEAT, up)) {
                self.no(&e.0);
            }
            self.wake();
            return true;
        }
        false
    }

    /// 正在播坐姿小动作（action_in_pose 排的：当前是动作段，后面接的是坐姿停住）。只看「覆盖是 sit + 在做动作」不够：
    /// 普通动作播着时 sit on / sitGo，坐姿排在动作后面、覆盖已经是 sit，那个动作不是坐姿小动作（验收预核对 #245 第 3 条）
    fn seat_action_playing(&self) -> bool {
        self.rt.logical().is_action()
            && self.rt.route().back().is_some_and(|q| q.phase == Some(Phase::Stay) && q.logical.as_ref().is_some_and(|l| l.is_pose_named(SEAT)))
    }
    /// 坐着做小动作时要起身 / 被拎起：先直接切回坐姿停住，后面照坐稳时的路走（硬切。排在小动作后面的话 Runtime 那时已经
    /// 不记得在坐姿里，姿势退出段排不上，起身会卡住，见 seat_gesture_block）
    fn seat_settle(&mut self) {
        let hand = self.st.hand_side.take().is_some() || (self.rt.phase() == Phase::Exit && self.rt.logical().is_pose_named(SEAT) && self.st.exit_overlay.is_none());
        self.st.hand_hover = None;
        if self.st.overlay.as_deref() != Some("sit") || !(hand || self.seat_action_playing()) {
            return;
        }
        let opts = ResetOptions { keep_world: true, ..Default::default() };
        if let Err(e) = with_rt!(self, |rt, p, up| rt.reset_pose(p, SEAT, opts, up)) {
            self.no(&e.0);
        }
    }
    /// 放开坐姿覆盖：清覆盖和退出回执、放开钉住的画面、视图按现在的框重算，报 sit out（sit relocate、坐着被拎起共用）
    /// `bridge` = 坐着被拎起、有过渡段（PRO-563）：钉住的画面不放（窗口的下伸也留着，sit out 带「过渡」告诉 Lua 先别缩窗口），
    /// 等过渡段播完、进了被拎起，seat_bridge_check 报 lead bridged，Lua 缩好窗口发 sitDone 才放开（这期间视图不动，不重算布局）
    fn seat_release(&mut self, bridge: Option<String>) {
        self.st.overlay = None;
        self.st.exit_overlay = None;
        let bridging = bridge.is_some();
        if let Some(clip) = bridge {
            self.st.drag_sit = false;
            self.st.hand_hover = None;
            self.st.hand_side = None;
            self.st.drag_sit_settled_at = None;
            self.st.seat_feedback = None;
            self.st.seat_bridge = Some((clip, false));
        } else {
            self.pin_end();
            self.layout_changed();
        }
        let mut out = json!({"type": "sit", "state": "out"});
        if bridging {
            out["transition"] = json!(true);
        }
        self.host.send(out);
    }
    /// 坐着被拎起的过渡段播完了（现在播的不是过渡段、也不是前面接它的内部缓接段）：报一次 lead bridged，让 Lua 收下伸。
    /// 过渡段中途松手也一样，等播到别的段（被拎起的退出）就报
    fn seat_bridge_check(&mut self) {
        let Some((clip, seen)) = self.st.seat_bridge.clone() else { return };
        let name = self.p.state.name.clone();
        let playing = name == clip || self.p.state.internal.is_some() || name.starts_with("内部.");
        if playing {
            if !seen {
                self.st.seat_bridge = Some((clip, true));
            }
            return;
        }
        if !seen {
            return;
        }
        self.st.seat_bridge = None;
        self.host.send(json!({"type": "lead", "state": "bridged"}));
    }
    /// 坐着被拎起的过渡段（#171 第 7 组）：动作集 姿势.坐窗口边沿.拎起，没登记就按包里的「姿势.坐窗口边沿.拎起」；包里没有给 None
    fn seat_lift_clip(&self) -> Option<String> {
        let named = self.rt.catalog.pose_clip(SEAT, "拎起").unwrap_or_else(|| format!("姿势.{SEAT}.拎起"));
        Some(named).filter(|c| self.model.pack.anim_index.contains_key(c))
    }
    /// 姿势 `pose` 声明了姿势内动作 `n`（shell.json「姿势内动作」，#236）
    fn pose_action_declared(&self, pose: &str, n: &str) -> bool {
        self.host.pose_actions(pose).iter().any(|x| x == n)
    }
    /// 正在播的姿势内动作是在哪个声明过的姿势里（action_in_pose 排的：当前是动作段，后面接的是这个姿势的停住）。坐姿不算：
    /// 扶边坐是叠加，坐姿小动作有自己的路（seat_action_playing）
    pub(crate) fn table_action_pose(&self) -> Option<String> {
        if self.st.overlay.is_some() || !self.rt.logical().is_action() {
            return None;
        }
        let q = self.rt.route().back()?;
        let pose = q.logical.as_ref()?.pose_name()?;
        (q.phase == Some(Phase::Stay) && pose != "候命" && !self.host.pose_actions(pose).is_empty()).then(|| pose.to_string())
    }
    /// 正在播姿势内动作、当前段没登记取消接续（#236）：倾听预算不按默认退回收它（带道具的段对不上候命，会被拒成 unsupported），
    /// 让它播完回这个姿势的停住，排着的倾听姿势先播姿势退出（Runtime::settle_after_pose_action）
    pub(crate) fn pose_action_waits(&self) -> bool {
        self.table_action_pose().is_some() && !self.has_cancel_policy()
    }
    /// 当前段（包里的段，不是内部段）在动作集「取消接续」里有登记
    fn has_cancel_policy(&self) -> bool {
        self.p.state.internal.is_none() && self.rt.catalog.set.get(pk::CANCEL_POLICY).and_then(|m| m.get(&self.p.state.name)).is_some_and(|v| crate::face::truthy(Some(v)))
    }
    /// 停在声明了姿势内动作（或「保持姿势」，PRO-635）的姿势的停住里、或正在播它的姿势内动作（#236：被叫、拎起要另走）：给这个姿势
    fn pose_action_context(&self) -> Option<String> {
        if self.st.overlay.is_some() || self.p.sequence.is_some() {
            return None;
        }
        if self.rt.phase() == Phase::Stay && self.rt.route().is_empty() {
            // 名单上至少一个动作的段真在包里才算（同 gesture 的 pose_action_clips）：段全缺时这张表不起作用，被叫、拎起照原来的路。
            // 保持姿势（PRO-635，递茶）没有姿势内动作也算：停在它的停住里被叫、被拎起走动作集「取消接续」登记的取消退出（先收杯再进倾听 / 被拎起）
            if let Some(pose) = self.rt.logical().pose_name().filter(|p| self.host.pose_kept(p) || self.host.pose_actions(p).iter().any(|n| self.rt.pose_action_clips(n, p).is_some())) {
                return Some(pose.to_string());
            }
        }
        self.table_action_pose()
    }
    /// 当前段（包里的段，不是内部段）在动作集「取消接续」里有登记时照登记的路收（#236：专注停住、翻页、换重心 → 取消退出，
    /// 先收道具再回候命）。没登记、或登记的路规划不出来（端点对不上……）给 false，当前播放不动
    fn cancel_by_policy(&mut self) -> bool {
        if !self.has_cancel_policy() {
            return false;
        }
        let r = with_rt!(self, |rt, p, up| rt.cancel(p, 160.0, up));
        let ok = r.is_ok_and(|v| v["ok"] == json!(true));
        if ok {
            self.wake();
        }
        ok
    }
    fn sit(&mut self, o: &Map<String, Value>) -> bool {
        if crate::face::truthy(o.get("on")) {
            let from_drag = crate::face::truthy(o.get("fromDrag"));
            let busy_overlay = self.st.overlay.is_some()
                && !(from_drag && matches!(self.st.overlay.as_deref(), Some("lead") | Some("air")));
            if !self.has_interaction("扶边坐", false) || busy_overlay || self.p.sequence.is_some() || self.st.ext_gesture.is_some() {
                self.host.send(json!({"type": "sit", "state": "no", "why": "缺姿势或当前忙"}));
                return false;
            }
            self.st.drag_sit = from_drag;
            self.st.drag_sit_lowering = false;
            self.st.drag_sit_settled_at = None;
            self.st.overlay = Some("sitReady".into());
            self.st.exit_overlay = None;
            self.st.wait_land = false;
            self.st.landed = false;
            self.st.land_rush = None;
            self.st.sit_pinned = true;
            self.host.sit_pin_begin();
            let ext = self.sit_extension();
            let (ry, h) = (self.st.root_point.1, self.frame_h());
            self.mount_set_view(&[("rootY", Some(json!(ry))), ("height", Some(json!(h + ext)))]);
            let mut ready = json!({"type": "sit", "state": "ready", "reachDown": ext});
            if from_drag {
                if let Some(surface) = self.sit_surface() {
                    ready["seat"] = surface;
                }
            }
            self.host.send(ready);
            return true;
        }
        // 坐姿小动作播着时起身 / 强制摆位：先切回坐姿停住，再照坐稳时的路走（#171 第 7 组）
        self.seat_settle();
        if self.st.drag_sit && crate::face::truthy(o.get("relocate"))
            && matches!(self.st.overlay.as_deref(), Some("sit") | Some("sitReady"))
        {
            self.seat_release(None);
            if !crate::face::truthy(o.get("hold")) {
                if let Err(e) = with_rt!(self, |rt, p, up| rt.reset_pose(p, "候命", ResetOptions::default(), up)) {
                    return self.no(&e.0);
                }
            }
            self.wake();
            return true;
        }
        match self.st.overlay.as_deref() {
            Some("sitReady") => {
                self.st.overlay = None;
                self.host.send(json!({"type": "sit", "state": "out"}));
                true
            }
            Some("sit") => self.exit("sit", "坐窗口边沿"),
            _ => self.no("没有坐着"),
        }
    }
    fn sit_go(&mut self) -> bool {
        if self.st.overlay.as_deref() != Some("sitReady") {
            return self.no("未等到sit ready");
        }
        if !self.st.drag_sit {
            return self.enter_overlay("sit", "坐窗口边沿");
        }
        let pose = "坐窗口边沿";
        let rate = Some(1.55);
        if let Some(route) = self.rt.quick_lead_in(self.p, 130.0, 5.0, Phase::Enter, &Logical::pose("坐窗口边沿")) {
            self.st.overlay = Some("sit".into());
            let r = with_rt!(self, |rt, p, up| rt.pose_after(p, pose, route, rate, up));
            if r.is_ok() {
                self.wake();
                return true;
            }
        }
        self.enter_overlay_rate("sit", pose, rate, Some(4.0))
    }

    fn lead(&mut self, o: &Map<String, Value>) -> bool {
        // 11-12 用户：躲着 / 探着头时按住拖，直接从躲边接过来：清掉躲边覆盖、报 edge out，先回候命，再照常播被拎起的进入
        if crate::face::truthy(o.get("on")) && matches!(self.st.overlay.as_deref(), Some("edge") | Some("edgeReady")) && self.has_interaction("牵光标", false) && self.p.sequence.is_none() {
            self.st.overlay = None;
            self.st.exit_overlay = None;
            self.st.peek = None;
            self.st.pending_walk = None;
            self.host.send(json!({"type": "edge", "state": "out"}));
            if let Err(e) = with_rt!(self, |rt, p, up| rt.reset_pose(p, "候命", ResetOptions::default(), up)) {
                self.no(&e.0);
            }
        }
        if crate::face::truthy(o.get("on")) {
            // 11-12 拖动要马上有动作：speed = 被拎起进入段倍速，prepSpeed = 先收的姿势（托腮、核对账单的退出……）倍速，都可选（同 gesture）
            // blendMs：拖动的快路（11-12）——不播完先收的退出 / 动作，从当前画面缓 blendMs 毫秒接进去（Runtime::quick_lead_in），接不上照旧
            let mut rates = [None, None, None];
            for (i, k) in ["speed", "prepSpeed", "blendMs"].iter().enumerate() {
                if let Some(v) = o.get(*k) {
                    match v.as_f64() {
                        Some(x) if x.is_finite() && x > 0.0 => rates[i] = Some(x),
                        _ => return self.no(&format!("{k}必须为有限正数")),
                    }
                }
            }
            // #171 第 7 组：坐着（含 sitReady、坐下途中）按住拖，照躲边那样直接接过来：放开座板、报 sit out，再拎起。
            // 坐稳（停住或在做坐姿小动作）且包里有「姿势.坐窗口边沿.拎起」过渡段：从当前画面接过渡段再进被拎起；
            // 否则先切回坐姿停住（小动作收掉），之后照下面的老路（同 Lua 先发 sit relocate hold 再 lead on：快路或先播坐姿退出）。
            // Lua 拖走时直接发 lead on。已经在起身（收到过 sit off、退出没播完）的仍走原回退路径。
            let mut bridge: Option<String> = None;
            if matches!(self.st.overlay.as_deref(), Some("sit") | Some("sitReady")) && self.st.exit_overlay.is_none()
                && self.has_interaction("牵光标", false) && self.p.sequence.is_none()
            {
                let settled = self.rt.phase() == Phase::Stay && self.rt.logical().is_pose_named(SEAT);
                if self.st.overlay.as_deref() == Some("sit") && (settled || self.seat_action_playing() || self.st.hand_side.is_some()
                    || (self.rt.phase() == Phase::Exit && self.rt.logical().is_pose_named(SEAT))) {
                    bridge = self.seat_lift_clip();
                }
                if bridge.is_none() {
                    self.seat_settle();
                }
                self.st.fb_queue.clear(); // 放开座板会重画一帧，那一帧不能把等着的反馈动作播出来
                self.st.pending_walk = None;
                self.seat_release(bridge.clone());
            }
            if !self.has_interaction("牵光标", false) || self.st.overlay.is_some() || self.p.sequence.is_some() {
                self.host.send(json!({"type": "lead", "state": "no", "why": "缺姿势或当前忙"}));
                return false;
            }
            self.st.wait_land = false;
            self.st.landed = false;
            self.st.land_rush = None;
            self.st.fb_queue.clear();   // 拖动：用户直接互动，等着的反馈动作不要了
            if let Some(clip) = bridge {
                // 坐着被拎起：从当前画面（坐姿停住或做到一半的坐姿小动作）缓 blendMs 接过渡段，接不上直接播；过渡段后进被拎起
                let logical = Logical::pose("被拎起");
                let rate = rates[0];
                let mut lead_in: Vec<RouteItem> = self.rt.blend_into(self.p, &clip, rates[2].unwrap_or(80.0), Phase::Enter, &logical).into_iter().collect();
                lead_in.push(RouteItem { clip, internal: None, looped: None, phase: Some(Phase::Enter), logical: Some(logical), rate: Some(1.0) });
                self.st.overlay = Some("lead".into());
                let r = with_rt!(self, |rt, p, up| rt.pose_after(p, "被拎起", lead_in, rate, up));
                if let Err(e) = r {
                    self.st.overlay = None;
                    if self.st.seat_bridge.take().is_some() {
                        self.host.send(json!({"type": "lead", "state": "bridged"}));   // 过渡段没排上：让 Lua 照常收下伸
                    }
                    return self.no(&e.0);
                }
                self.wake();
                return true;
            }
            // #236 停在声明了姿势内动作的姿势里、或在做它的姿势内动作：当前段登记了取消接续就照它收（先收道具），被拎起排在后面；
            // 没登记的快路：姿势内动作接到这个姿势的退出段上（不拿它的末帧当候命），停住照旧。不带快路的照旧走下面（先收再进）
            let ctx = self.pose_action_context();
            if ctx.is_some() && self.cancel_by_policy() {
                return self.enter_overlay_rate("lead", "被拎起", rates[0], rates[1]);
            }
            if let Some(ms) = rates[2] {
                let lifted = Logical::pose("被拎起");
                let lead_in = match ctx.as_deref() {
                    Some(pose) if self.rt.logical().is_action() => self.rt.quick_lead_in_exit(self.p, pose, ms, rates[0].unwrap_or(1.0), Phase::Enter, &lifted),
                    _ => self.rt.quick_lead_in(self.p, ms, rates[0].unwrap_or(1.0), Phase::Enter, &lifted),
                };
                if let Some(lead_in) = lead_in {
                    self.st.overlay = Some("lead".into());
                    let rate = rates[0];
                    let r = with_rt!(self, |rt, p, up| rt.pose_after(p, "被拎起", lead_in, rate, up));
                    if let Err(e) = r {
                        return self.no(&e.0);
                    }
                    self.wake();
                    return true;
                }
            }
            // 落座准备尚未换掉旧拎起姿势时，再拎是新手势，必须经过进入段的抓牢回执。
            if self.rt.logical().is_pose_named("被拎起") {
                self.st.overlay = Some("lead".into());
                let result = with_rt!(self, |rt, p, up| rt.reenter_pose(p, "被拎起", rates[2].unwrap_or(80.0), rates[0], up));
                if let Err(e) = result {
                    self.st.overlay = None;
                    return self.no(&e.0);
                }
                self.wake();
                return true;
            }
            // 正在做动作（点头、挥手……）：先按美术的取消接续收掉（同 react 打断），不等它做完才伸手。
            // 姿势内动作（#236）收不掉（没登记取消接续、快路也接不上）时回 lead no、不设覆盖（验收预核对第 3 条）：不然覆盖已是 lead，
            // 被拎起却要等动作和姿势退出播完才开始；Lua 照没牵光标拎
            if self.table_action_pose().is_some() {
                if !self.interrupt() {
                    let why = self.st.reason.clone().unwrap_or_else(|| "姿势内动作收不掉".into());
                    self.host.send(json!({"type": "lead", "state": "no", "why": why}));
                    return false;
                }
                return self.enter_overlay_rate("lead", "被拎起", rates[0], rates[1]);
            }
            self.interrupt();
            return self.enter_overlay_rate("lead", "被拎起", rates[0], rates[1]);
        }
        if self.st.overlay.as_deref() != Some("lead") {
            return self.no("没有牵光标");
        }
        self.exit("lead", "被拎起")
    }
    /// 着地。带 `毫秒` 是预报（离着地还有多久）：空中准备来得及播完就不接（到「等落地」照常停住，真着地时 Lua 再发不带毫秒的）；
    /// 来不及才接下，把空中准备加速到那时播完、到「等落地」直接接理裙
    fn land(&mut self, o: &Map<String, Value>) -> bool {
        if self.st.overlay.as_deref() != Some("lead") {
            return self.no("没有牵光标退出");
        }
        let ahead = o.get("ms").and_then(|v| v.as_f64()).filter(|w| w.is_finite() && *w > 0.0);
        if !self.st.wait_land {
            if let Some(w) = ahead {
                if self.prep_left().is_none_or(|left| left < w) {
                    return true;
                }
            }
            self.st.landed = true;
            self.land_rush(ahead.unwrap_or(LAND_RUSH_MS));
            return true;
        }
        if ahead.is_some() {
            return true;
        }
        self.st.landed = false;
        self.st.wait_land = false;
        self.p.resume();
        self.wake();
        true
    }
    /// 被拎起.退出 正在播、还没到「等落地」：还剩多少毫秒（段内时间）
    fn prep_left(&self) -> Option<f64> {
        if self.p.state.internal.is_some() || self.rt.catalog.pose_clip("被拎起", pk::POSE_EXIT).as_deref() != Some(self.p.state.name.as_str()) {
            return None;
        }
        let cue = self.p.animation().events.iter().find(|e| e.1 == "等落地").map(|e| e.0)?;
        Some(cue - self.p.state.t).filter(|l| *l > 0.0)
    }
    /// 着地时空中准备还没播完（被拎起.退出 开头到「等落地」那段，脚收着、往下伸）：在地上照原速播完 = 先落地、脚再放下去（11-12 用户：
    /// 「落地动作和落地不匹配」）。把剩下的加速到 `within` 毫秒播完（预报的离着地多久；已经着地 = LAND_RUSH_MS），
    /// 最多 3 倍（同提裙边取消接续的速率上限），不减速；到「等落地」还原倍速接着理裙
    fn land_rush(&mut self, within: f64) {
        if self.st.land_rush.is_some() {
            return;
        }
        let Some(left) = self.prep_left() else { return };
        let (rate, was) = (crate::jsmath::min(3.0, left / within), self.p.state.rate);
        if rate > was && self.p.set_rate(rate).is_ok() {
            self.st.land_rush = Some(was);
            self.wake();
        }
    }
    fn air(&mut self, o: &Map<String, Value>) -> bool {
        if crate::face::truthy(o.get("on")) {
            let force = crate::face::truthy(o.get("force"));
            if !self.cap_has("poses", "窗口悬空") || (!force && !self.allowed("poses", "窗口悬空")) || self.st.overlay.is_some() {
                return self.no("窗口悬空不可用");
            }
            if crate::face::truthy(o.get("direct")) {
                // 11-12：不再直接切到停住（脚一下抬 2.4 点），AIR_BLEND_MS 里从进入首帧（接候命那一帧）缓过去
                let from_hold = crate::face::truthy(o.get("fromNow")) && self.holding();
                self.st.overlay = Some("air".into());
                let r = with_rt!(self, |rt, p, up| rt.blend_pose(p, "窗口悬空", AIR_BLEND_MS, up));
                if let Err(e) = r {
                    return self.no(&e.0);
                }
                if from_hold {
                    // 候命时会跳帧。新过渡从请求这一刻计时，避免第一帧补算上一段的空档。
                    self.mount.last_time = Some(self.host.now());
                }
                self.wake();
                return true;
            }
            self.st.air_jump = true;
            let r = self.enter_overlay("air", "窗口悬空");
            self.air_jump_check();
            return r;
        }
        self.st.air_jump = false;
        if self.st.overlay.as_deref() != Some("air") {
            return self.no("没有窗口悬空");
        }
        self.exit("air", "窗口悬空")
    }
    /// 起跳段开始播了（前面可能先播完原姿势的退出）：报一次 air jump
    fn air_jump_check(&mut self) {
        if self.st.air_jump && self.st.overlay.as_deref() == Some("air") && self.rt.catalog.pose_clip("窗口悬空", pk::POSE_ENTER).as_deref() == Some(self.p.state.name.as_str()) {
            self.st.air_jump = false;
            self.host.send(json!({"type": "air", "state": "jump"}));
        }
    }
    fn set_enabled(&mut self, o: &Map<String, Value>) -> bool {
        let mut next = self.st.enabled.clone();
        for k in ["actions", "poses", "interactions", "sitEdgeIdle"] {
            match o.get(k) {
                None => {}
                Some(Value::Array(a)) if a.iter().all(|x| x.is_string()) => {
                    let mut seen: Vec<Value> = vec![];
                    for x in a {
                        if !seen.contains(x) {
                            seen.push(x.clone());
                        }
                    }
                    next.insert(k.into(), Value::Array(seen));
                }
                _ => return self.no("启用名单须为字符串数组"),
            }
        }
        self.st.enabled = next;
        true
    }
    fn set_interaction(&mut self, o: &Map<String, Value>) -> bool {
        let Some(name) = o.get("name").and_then(|v| v.as_str()) else { return self.no("交互名须为字符串") };
        let mut a: Vec<Value> = self.st.enabled.get("interactions").and_then(|v| v.as_array()).cloned().unwrap_or_default();
        if crate::face::truthy(o.get("on")) {
            if !a.iter().any(|x| x.as_str() == Some(name)) {
                a.push(json!(name));
            }
        } else {
            a.retain(|x| x.as_str() != Some(name));
        }
        self.st.enabled.insert("interactions".into(), Value::Array(a));
        true
    }
    /// 试姿势(名 | null)
    pub(crate) fn try_pose(&mut self, name: Option<&str>) -> bool {
        if self.st.destroyed {
            return self.no("引擎已销毁");
        }
        let Some(name) = name else {
            if self.st.overlay.as_deref() == Some("debug") {
                self.st.overlay = None;
            }
            let t = self.target_pose();
            let r = with_rt!(self, |rt, p, up| rt.pose(p, &t, up));
            if let Err(e) = r {
                return self.no(&e.0);
            }
            self.wake();
            return true;
        };
        if self.st.set.get(pk::POSE).and_then(|p| p.get(name)).is_none_or(|v| !crate::face::truthy(Some(v))) {
            return self.no(&format!("缺姿势：{name}"));
        }
        if self.st.overlay.as_ref().is_some_and(|o| o != "debug") {
            return self.no("姿势交互中");
        }
        self.st.overlay = Some("debug".into());
        let r = with_rt!(self, |rt, p, up| rt.pose(p, name, up));
        if let Err(e) = r {
            return self.no(&e.0);
        }
        self.wake();
        true
    }
    pub(crate) fn destroy(&mut self) {
        self.st.destroyed = true;
        self.st.ready = false;
        self.st.overlay = None;
        self.st.exit_overlay = None;
        self.st.pending_walk = None;
        self.pin_end();
        self.mount.want_playing = false;
        self.stop_frame();
        self.p.pause();
        self.mount.destroyed = true;
    }
    /// 坐边结束：放开钉住的画面
    fn pin_end(&mut self) {
        self.st.drag_sit = false;
        self.st.hand_hover = None;
        self.st.hand_side = None;
        self.st.drag_sit_settled_at = None;
        self.st.seat_feedback = None;
        self.st.seat_bridge = None;
        self.st.sit_pinned = false;
        self.host.sit_pin_end();
    }
    fn layout_changed(&mut self) {
        let r = self.host.foot_root();
        let (fw, _) = self.host.frame_size();
        self.st.root_point = r;
        // 下伸量取决于根点和框高，重算
        self.st.sit_extension = None;
        let h = self.frame_h();
        let ext = match self.st.ext_gesture.as_ref() {
            Some(g) => g.ext,
            None if self.st.sit_pinned => self.sit_extension(),
            None => 0.0,
        };
        let height = if self.st.sit_pinned { h + ext } else { h };
        let w = fw.filter(|x| *x != 0.0).unwrap_or(118.0);
        self.mount_set_view(&[("width", Some(json!(w))), ("height", Some(json!(height))), ("rootX", Some(json!(r.0))), ("rootY", Some(json!(r.1)))]);
    }
    /// 接口状态()
    pub fn interface_status(&self) -> Value {
        let walking = self.p.sequence.is_some();
        let r = &*self.rt;
        let mut status = json!({
            "interface": INTERFACE_VERSION,
            "ready": self.st.ready,
            "activity": activity(self.p, r).as_str(),
            "actions": r.logical().action_name().map(|n| json!(n)).unwrap_or(Value::Null),
            "poses": r.pose_name().map(String::from).unwrap_or_else(|| "候命".into()),
            "override": self.st.overlay,
            "playing": self.p.running && (walking || r.phase() != Phase::Stay),
            "capabilities": self.st.capabilities,
            "lastReason": self.st.reason,
        });
        if self.st.overlay.as_deref() == Some("sit") && self.has_interaction("碰手", false) {
            if let Some([left, right]) = self.seat_palms() {
                status["touchPalms"] = json!({"left":left, "right":right});
            }
        }
        status
    }

    // ---------------- 事件（HostEngine.event + 倾听预算包装） ----------------
    pub(crate) fn event(&mut self, e: &RtEvent) {
        let ev_json = match e {
            RtEvent::Player(x) => x.to_json(),
            RtEvent::Cancel(c) => c.to_json(),
        };
        self.host.on_event(&ev_json);
        self.event_raw(e);
        if matches!(e, RtEvent::Player(PlayerEvent::Complete { .. } | PlayerEvent::WalkStart { .. } | PlayerEvent::WalkStop { .. })) {
            self.listen_apply();
        }
    }
    fn event_raw(&mut self, e: &RtEvent) {
        if !self.st.ready {
            return;
        }
        let RtEvent::Player(ev) = e else { return };
        match ev {
            PlayerEvent::Cue { name, segment, time, .. } if name == "卡片接管" => {
                self.paste_card_cue(segment, *time);
            }
            PlayerEvent::WalkStart { .. } => {
                self.st.walking = true;
                let x = self.host.window_x();
                self.host.send(json!({"type": "walk", "state": "start", "x": x}));
            }
            PlayerEvent::WalkStop { .. } => {
                let stopped = self.p.state.serial;
                // Runtime.pending 可能已在旧 stop 通知前启动新 walk；不让旧 stop 覆盖新 start
                if self.newer_walk() {
                    return;
                }
                self.on_frame();
                if self.newer_walk() {
                    return;
                }
                self.st.walking = false;
                let x = self.host.root_x() - self.host.foot_root().0;
                self.host.place_window(x);
                if self.newer_walk() {
                    return;
                }
                let x = self.host.window_x();
                self.host.send(json!({"type": "walk", "state": "stop", "x": x}));
                // 播放器还可能在本次 stop 回调后消费它自己的 pending；下一拍再判要不要回姿势
                self.st.microtasks.push_back(Microtask::WalkStopCheck { stopped });
            }
            PlayerEvent::Cue { name, .. } if name == "收手" && self.st.overlay.as_deref() == Some("lead") && self.st.exit_overlay.is_none() => {
                self.host.send(json!({"type": "lead", "state": "grip", "pressPoint": true}));
            }
            PlayerEvent::Cue { name, .. } if name == "抓牢" && self.st.overlay.as_deref() == Some("lead") && self.st.exit_overlay.is_none() => {
                let point = self.rt.anchors(self.p).ok().and_then(|a| a.get("光标握点").cloned()).and_then(|v| v.as_array().cloned());
                let Some(pt) = point else {
                    self.no("缺光标握点");
                    return;
                };
                let (zoom, r, d) = (self.host.zoom(), self.host.foot_root(), self.model.pack.density);
                let (px, py) = (pt[0].as_f64().unwrap_or(f64::NAN), pt[1].as_f64().unwrap_or(f64::NAN));
                self.host.send(json!({"type": "lead", "state": "grip", "root": [r.0 * zoom, r.1 * zoom], "pull": [px / d * zoom, py / d * zoom]}));
            }
            // 新一轮拎起的接续可以借用旧退出段；没有松手时，经过它的落地事件不暂停。
            PlayerEvent::Cue { name, .. } if name == "等落地" && self.st.overlay.as_deref() == Some("lead")
                && (self.rt.logical() != &Logical::Retreat || self.st.exit_overlay.is_some()) =>
            {
                if self.st.landed {
                    self.st.landed = false;
                    self.st.wait_land = false;
                    if let Some(r) = self.st.land_rush.take() {
                        let _ = self.p.set_rate(r);
                    }
                } else {
                    self.st.wait_land = true;
                    self.p.pause();
                }
            }
            PlayerEvent::Complete { name, .. } => {
                // 动作预览的那一段播完了：接回原来的样子，别的不管（PRO-671）
                if self.preview_complete(name) {
                    return;
                }
                self.paste_card_finished(name);
                if self.st.overlay.as_deref() == Some("edge") && self.st.exit_overlay.is_none() {
                    let pose = self.edge_pose();
                    if self.rt.catalog.pose_clip(&pose, pk::POSE_ENTER).as_deref() == Some(name.as_str()) {
                        let s = self.st.edge_side.clone();
                        self.host.send(json!({"type": "edge", "state": "hidden", "side": s}));
                    }
                }
                self.air_jump_check();
                if name == "内部.探头回" && self.st.peek.as_deref() == Some("back") {
                    self.st.peek = None;
                }
                if self.st.exit_overlay.as_ref().is_some_and(|x| x.clip.as_deref() == Some(name.as_str())) {
                    let kind = self.st.exit_overlay.take().unwrap().kind;
                    self.st.overlay = None;
                    if kind == "edge" {
                        self.st.edge_side = None;
                    }
                    if kind == "edge" || kind == "sit" {
                        self.host.send(json!({"type": kind, "state": "out"}));
                    }
                    let t = self.target_pose();
                    let r = with_rt!(self, |rt, p, up| rt.pose(p, &t, up));
                    if let Err(err) = r {
                        self.no(&err.0);
                    }
                    if let Some(o) = self.st.pending_walk.take() {
                        self.listen_wrap("walk", &o);
                    }
                }
                // 姿势内动作播完、接回了姿势停住（#236）：美术的段不一定以「动作.」开头，按 Runtime 当时的路线认，不记段名（记段名
                // 会在被别的意图换掉时留下，之后同名段播完误接）；后面排着意图的由那个意图接手，这里不另排
                let pose_action = self.rt.pose_action_done().is_some();
                if self.st.overlay.is_none() && !self.rt.pose_action_handed() && (name.starts_with("动作.") || pose_action) {
                    let t = self.target_pose();
                    let r = with_rt!(self, |rt, p, up| rt.pose(p, &t, up));
                    if let Err(err) = r {
                        self.no(&err.0);
                    }
                }
            }
            _ => {}
        }
        if self.st.ext_gesture.is_some() {
            self.ext_check();
        }
    }
    fn newer_walk(&mut self) -> bool {
        if self.p.sequence.is_some() {
            self.st.walking = true;
            true
        } else {
            false
        }
    }
}

#[allow(dead_code)]
fn _assert_types(_: &Model) {}
