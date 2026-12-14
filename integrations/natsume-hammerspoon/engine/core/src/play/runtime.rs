//! 动作集调度（Runtime）：动作、姿势的进入 / 停住 / 退出路线，走路，等待意图（pending），取消接续，参数覆盖。
//!
//! 等待意图（pending）是 [`PendingFn`] 枚举：走着或在播非循环段时排着，当前段播完 / 收完步再执行。
//! 播放器单独传进来（`p: &mut Player`），事件往上交给 [`RuntimeSink`]（宿主）。
use crate::pack_keys as pk;
use super::cancel;
use super::catalog::Catalog;
use super::player::{NoSink, PlayOptions, Player, PlayerEvent, PlayerSink, StopPlan, WalkOptions};
use crate::face::FaceConfig;
use crate::model::{ClipRef, InternalClip, Model, Pose, ReverseSample};
use crate::params::ParameterState;
use crate::{Error, Result};
use serde_json::{json, Map, Value};
use std::collections::VecDeque;
use std::rc::Rc;

/// Runtime 当前在做的这一段属于哪个阶段（#102：原来是中文字符串，调用处直接比 `phase == "停住"`）。
/// 对外（状态 JSON、回归日志）仍写原来的中文名，见 [`Phase::as_str`]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    /// 停住：姿势停住段循环
    Stay,
    /// 进入：姿势进入段（或接入过渡）
    Enter,
    /// 退出：姿势退出段、取消退回
    Exit,
    /// 动作：动作段（路线项没写阶段时也算动作）
    Action,
    /// 行走：走路序列
    Walk,
    /// 片段：美术工具直接播 / 拖进度条的一段（play_clip / seek）
    Clip,
    /// 探头：躲边时探出 / 缩回
    Peek,
}
impl Phase {
    pub fn as_str(self) -> &'static str {
        match self {
            Phase::Stay => "停住",
            Phase::Enter => "进入",
            Phase::Exit => "退出",
            Phase::Action => "动作",
            Phase::Walk => "行走",
            Phase::Clip => "片段",
            Phase::Peek => "探头",
        }
    }
    /// 中文名 → 阶段（WASM 入参用）；不认识的给 None
    pub fn parse(s: &str) -> Option<Phase> {
        [Phase::Stay, Phase::Enter, Phase::Exit, Phase::Action, Phase::Walk, Phase::Clip, Phase::Peek].into_iter().find(|p| p.as_str() == s)
    }
}
impl std::fmt::Display for Phase {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}
impl serde::Serialize for Phase {
    fn serialize<S: serde::Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        s.serialize_str(self.as_str())
    }
}

/// 逻辑段：这一段在动作集里是什么（#102：原来是「姿势.xx」「动作.xx」这样的字符串，调用处拼 `format!` 再比前缀）。
/// 对外仍写原来的字符串（[`Display`](std::fmt::Display)），[`Logical::parse`] 是它的反向：
/// 按前缀拆，所以 `parse(x).to_string() == x`，判断「在不在姿势 / 动作里」和原来按前缀判断一致
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Logical {
    /// 姿势.<姿势名>
    Pose(String),
    /// 动作.<动作名>
    Action(String),
    /// 走.<方向>
    Walk(String),
    /// 退回：取消接续、反向退回
    Retreat,
    /// 其他：美术工具直接播的段名（不带上面这些前缀）
    Clip(String),
}
impl Logical {
    pub fn pose(name: impl Into<String>) -> Logical {
        Logical::Pose(name.into())
    }
    pub fn parse(s: &str) -> Logical {
        if let Some(n) = s.strip_prefix("姿势.") {
            Logical::Pose(n.into())
        } else if let Some(n) = s.strip_prefix("动作.") {
            Logical::Action(n.into())
        } else if let Some(n) = s.strip_prefix("走.") {
            Logical::Walk(n.into())
        } else if s == "退回" {
            Logical::Retreat
        } else {
            Logical::Clip(s.into())
        }
    }
    /// 在姿势里时的姿势名
    pub fn pose_name(&self) -> Option<&str> {
        match self {
            Logical::Pose(n) => Some(n),
            _ => None,
        }
    }
    /// 在做动作时的动作名
    pub fn action_name(&self) -> Option<&str> {
        match self {
            Logical::Action(n) => Some(n),
            _ => None,
        }
    }
    pub fn is_pose(&self) -> bool {
        matches!(self, Logical::Pose(_))
    }
    pub fn is_action(&self) -> bool {
        matches!(self, Logical::Action(_))
    }
    pub fn is_walk(&self) -> bool {
        matches!(self, Logical::Walk(_))
    }
    pub fn is_pose_named(&self, name: &str) -> bool {
        self.pose_name() == Some(name)
    }
}
impl std::fmt::Display for Logical {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Logical::Pose(n) => write!(f, "姿势.{n}"),
            Logical::Action(n) => write!(f, "动作.{n}"),
            Logical::Walk(n) => write!(f, "走.{n}"),
            Logical::Retreat => f.write_str("退回"),
            Logical::Clip(n) => f.write_str(n),
        }
    }
}
impl serde::Serialize for Logical {
    fn serialize<S: serde::Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        s.collect_str(self)
    }
}

/// 路线上的一段
#[derive(Clone, Debug)]
pub struct RouteItem {
    pub clip: String,
    pub internal: Option<Rc<InternalClip>>,
    pub looped: Option<bool>,
    pub phase: Option<Phase>,
    pub logical: Option<Logical>,
    pub rate: Option<f64>,
}
impl RouteItem {
    fn pack(clip: String, looped: Option<bool>, phase: Phase, logical: Logical, rate: Option<f64>) -> RouteItem {
        RouteItem { clip, internal: None, looped, phase: Some(phase), logical: Some(logical), rate }
    }
}

/// blend_pose 的过渡段名（quick_lead_in 的余段叫「内部.过渡余段」）
pub const BLEND_CLIP: &str = "内部.过渡";
/// quick_lead_in 找接入点的步长（毫秒）
const LEAD_IN_STEP: f64 = 50.0;

/// 等待中的意图（JS 的 pending 闭包）
#[derive(Clone, Debug)]
pub enum PendingFn {
    /// prep：动作前先收的姿势（退出、正在播的进入 / 退出）用的倍速（11-12，gesture 的 prepSpeed）
    Action { name: String, rate: Option<f64>, prep: Option<f64> },
    /// rate：进入段倍速；prep：进姿势前先收的姿势（退出、正在播的进入 / 退出）用的倍速（11-12，lead 的 speed / prepSpeed）
    Pose { name: String, rate: Option<f64>, prep: Option<f64> },
    Walk { direction: String, options: WalkOptions },
    WalkStart { direction: String, options: WalkOptions },
    FinishWalkCancel { duration: f64, id: u64 },
}

/// reset_pose 的选项（美术包 resetPose 的 {paused, keepWorld, rate}）；默认：不暂停、世界位置归零、1 倍速
#[derive(Clone, Copy, Debug)]
pub struct ResetOptions {
    pub paused: bool,
    pub keep_world: bool,
    pub rate: f64,
}
impl Default for ResetOptions {
    fn default() -> ResetOptions {
        ResetOptions { paused: false, keep_world: false, rate: 1.0 }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Intent {
    pub kind: String,
    pub name: Option<String>,
}

/// 取消回执（activeCancel / lastCancel）
#[derive(Clone, Debug, Default)]
pub struct CancelRec {
    pub id: u64,
    pub ok: bool,
    pub state: String,
    pub source: Option<String>,
    pub mode: Option<String>,
    pub completion_segment: Option<String>,
    pub logical_duration: Option<f64>,
    pub wall_duration: Option<f64>,
    pub source_speed: Option<f64>,
    pub limited: Option<bool>,
    pub reason: Option<String>,
    pub stop_plan: Option<StopPlan>,
}
impl CancelRec {
    pub fn to_json(&self) -> Value {
        let mut m = Map::new();
        m.insert("type".into(), json!("cancel"));
        m.insert("id".into(), json!(self.id));
        m.insert("ok".into(), json!(self.ok));
        m.insert("state".into(), json!(self.state));
        let mut put = |k: &str, v: Option<Value>| {
            if let Some(v) = v {
                m.insert(k.into(), v);
            }
        };
        put("source", self.source.clone().map(Value::String));
        put("mode", self.mode.clone().map(Value::String));
        put("completionSegment", self.completion_segment.clone().map(Value::String));
        put("logicalDuration", self.logical_duration.map(|x| json!(x)));
        put("wallDuration", self.wall_duration.map(|x| json!(x)));
        put("sourceSpeed", self.source_speed.map(|x| json!(x)));
        put("limited", self.limited.map(|x| json!(x)));
        put("reason", self.reason.clone().map(Value::String));
        put("stopPlan", self.stop_plan.as_ref().map(|p| p.to_json()));
        Value::Object(m)
    }
}

/// 往上交的事件
#[derive(Clone, Debug)]
pub enum RtEvent {
    Player(PlayerEvent),
    Cancel(CancelRec),
}

/// 收 Runtime 事件的一方（宿主）。回调里可以改 Runtime 和播放器
pub trait RuntimeSink {
    fn on_event(&mut self, rt: &mut Runtime, p: &mut Player, e: RtEvent);
}
pub struct NoRtSink;
impl RuntimeSink for NoRtSink {
    fn on_event(&mut self, _: &mut Runtime, _: &mut Player, _: RtEvent) {}
}

/// 把播放器事件转进 Runtime.event
struct Fwd<'a> {
    rt: &'a mut Runtime,
    up: &'a mut dyn RuntimeSink,
}
impl PlayerSink for Fwd<'_> {
    fn on_event(&mut self, p: &mut Player, e: PlayerEvent) {
        self.rt.event(p, e, self.up);
    }
}

pub struct Runtime {
    pub model: Rc<Model>,
    pub catalog: Catalog,
    pub cancel_serial: u64,
    pub active_cancel: Option<CancelRec>,
    pub last_cancel: Option<CancelRec>,
    // 路线、等待意图、姿势 / 阶段 / 逻辑段、意图只由 Runtime 自己的方法改（#103）：外部经下面的只读方法取，
    // 要切状态就加 Runtime 方法（reset_pose / play_clip / seek …），不在调用方直接写字段
    route: VecDeque<RouteItem>,
    pending: Option<(u64, PendingFn)>,
    /// (类型, 取消 id, 对应的 pending 编号)
    pending_owner: Option<(String, Option<u64>, u64)>,
    pending_serial: u64,
    pose_name: Option<String>,
    phase: Phase,
    logical: Logical,
    pub params: ParameterState,
    intent: Option<Intent>,
    /// 走路取消预算（JS options.walkCancel）
    walk_cancel_max_duration: f64,
    walk_cancel_max_rate: f64,
    /// 本机时间（电子钟跟本机时间时用）：返回 (时, 分)
    pub local_time: Rc<dyn Fn() -> (u32, u32)>,
    /// 每次给 intent 赋值 +1（JS 里比较 intent 对象身份）
    intent_serial: u64,
    /// 等待意图闭包里抛的错误（JS 会冒到推进循环外）
    pub last_error: Option<String>,
    /// 刚播完的是姿势内动作、Runtime 接回了这个姿势的停住（没有排着的意图）：给这个姿势（#236；每次 complete 重算，
    /// 宿主在同一个 complete 事件里读，见 pose_action_done）
    done_pose_action: Option<String>,
    /// 刚播完的是姿势内动作、后面排着的意图接手了（settle_after_pose_action）：宿主不再另排姿势（#236 验收预核对第 2 条）
    pose_action_handed: bool,
    /// 返场（#280，美术 0.3.18）：状态机现在要的姿势（宿主每次状态变化时经 set_return_target 告诉）、它的返场段
    /// （shell.json「返场段」声明、段在包里；没有就 None）、下一次进这个姿势是不是走返场段。
    /// 姿势一直是它的这段时间里第一次进走进入段，之后再进（被拎起放下、动作播完接回……）走返场段；宿主说 again（Lua 返场）时第一次就走返场。
    /// 姿势换成别的就重来。没有返场段时一律走进入段（同以前）
    return_pose: Option<String>,
    return_clip: Option<String>,
    return_ready: bool,
    /// 姿势直转（PRO-564）：（从姿势、到姿势、段）。宿主每次状态变化时经 set_link_target 告诉；
    /// run_pose 真要从「从姿势」换到「到姿势」时用这一段，不播退出和进入
    link: Option<(String, String, String)>,
}

impl Runtime {
    /// new Runtime(model, set)：建播放器并播候命停住
    pub fn new(model: Rc<Model>, set: Value, local_time: Rc<dyn Fn() -> (u32, u32)>) -> Result<(Runtime, Player)> {
        let behavior = set.get(pk::EXPRESSION_BEHAVIOR).cloned().unwrap_or(Value::Null);
        let mut p = Player::new(model.clone(), None, behavior)?;
        let rt = Runtime {
            model,
            catalog: Catalog::new(set),
            cancel_serial: 0,
            active_cancel: None,
            last_cancel: None,
            route: VecDeque::new(),
            pending: None,
            pending_owner: None,
            pending_serial: 0,
            pose_name: Some("候命".into()),
            phase: Phase::Stay,
            logical: Logical::pose("候命"),
            params: ParameterState::default(),
            intent: None,
            walk_cancel_max_duration: 1200.0,
            walk_cancel_max_rate: 2.0,
            local_time,
            intent_serial: 0,
            last_error: None,
            done_pose_action: None,
            pose_action_handed: false,
            return_pose: None,
            return_clip: None,
            return_ready: false,
            link: None,
        };
        if let Some(idle) = rt.catalog.pose_clip("候命", "停住") {
            p.play(&idle, PlayOptions { looped: Some(true), ..Default::default() })?;
        }
        Ok((rt, p))
    }

    /// 走路时取消的收步预算（美术包 Runtime 的 options.walkCancel）：收步最长多少毫秒、最多几倍速；不给的留默认（1200、2）
    pub fn set_walk_cancel_budget(&mut self, max_duration: Option<f64>, max_rate: Option<f64>) {
        if let Some(x) = max_duration {
            self.walk_cancel_max_duration = x;
        }
        if let Some(x) = max_rate {
            self.walk_cancel_max_rate = x;
        }
    }

    // ---------------- 只读状态 ----------------
    /// 当前阶段
    pub fn phase(&self) -> Phase {
        self.phase
    }
    /// 当前逻辑段
    pub fn logical(&self) -> &Logical {
        &self.logical
    }
    /// 当前姿势名（在姿势里时）
    pub fn pose_name(&self) -> Option<&str> {
        self.pose_name.as_deref()
    }
    /// 排着的路线（下一段在前）
    pub fn route(&self) -> &VecDeque<RouteItem> {
        &self.route
    }
    pub fn intent(&self) -> Option<&Intent> {
        self.intent.as_ref()
    }
    /// 意图赋值次数（JS 比较 intent 对象身份）
    pub fn intent_serial(&self) -> u64 {
        self.intent_serial
    }
    pub fn has_pending(&self) -> bool {
        self.pending.is_some()
    }
    /// 等待意图的主人：(类型, 取消 id)
    pub fn pending_owner(&self) -> Option<(&str, Option<u64>)> {
        self.pending_owner.as_ref().map(|(k, id, _)| (k.as_str(), *id))
    }

    // ---------------- 事件 ----------------
    /// event(e)：播放器事件 → 接路线 / 跑等待意图 → 往上交
    pub fn event(&mut self, p: &mut Player, e: PlayerEvent, up: &mut dyn RuntimeSink) {
        if let PlayerEvent::Complete { name, .. } = &e {
            let cancelling = self.active_cancel.as_ref().is_some_and(|c| c.state == "running");
            let terminal = cancelling && self.active_cancel.as_ref().and_then(|c| c.completion_segment.as_deref()) == Some(name.as_str());
            let mut completed = None;
            if terminal {
                let c = self.active_cancel.as_mut().unwrap();
                c.state = "completed".into();
                self.last_cancel = Some(c.clone());
                completed = self.last_cancel.clone();
            }
            self.done_pose_action = None;
            self.pose_action_handed = false;
            // 正式退出可能有多段；后续意图只能在整条退出完成后接管
            if cancelling && !terminal {
                if !self.route.is_empty() {
                    self.next(p);
                }
            } else if self.route.front().is_some_and(|q| q.clip.starts_with(BLEND_CLIP)) {
                // 快路接入（拖动、被叫：内部.过渡 → 内部.过渡余段）也要整段走完才接排着的意图，不然余段被截掉、从接入点直接跳
                self.next(p);
            } else if let Some((_, f)) = self.pending.take() {
                self.clear_pending();
                self.pose_action_handed = self.settle_after_pose_action();
                self.route.clear();
                self.run_pending(p, f, up);
            } else if !self.route.is_empty() {
                let pose_action = self.pose_action_stay();
                self.next(p);
                self.done_pose_action = pose_action;
            }
            // 先提交接续结果，再通知外部
            if let Some(c) = completed {
                up.on_event(self, p, RtEvent::Cancel(c));
            }
        }
        if matches!(e, PlayerEvent::WalkStop { .. }) {
            if let Some((_, f)) = self.pending.take() {
                self.clear_pending();
                self.route.clear();
                self.pose_name = None;
                self.run_pending(p, f, up);
            }
        }
        up.on_event(self, p, RtEvent::Player(e));
    }

    fn run_pending(&mut self, p: &mut Player, f: PendingFn, up: &mut dyn RuntimeSink) {
        let r = match f {
            PendingFn::Action { name, rate, prep } => self.run_action(p, &name, rate, prep, up),
            PendingFn::Pose { name, rate, prep } => self.run_pose(p, &name, rate, prep, up),
            PendingFn::Walk { direction, options } => self.run_walk(p, &direction, &options, up),
            PendingFn::WalkStart { direction, options } => self.walk_start(p, &direction, &options, up),
            PendingFn::FinishWalkCancel { duration, id } => self.finish_walk_cancel(p, duration, id, up).map(|_| ()),
        };
        // JS 里闭包抛错会沿 onEvent 冒到推进循环外；这里记下，不中断
        if let Err(e) = r {
            self.last_error = Some(e.0);
        }
    }

    /// 姿势内动作（action_in_pose 排的：动作段后面接的是这个姿势的停住）播完、后面排着别的意图时：先算回到这个姿势停住
    /// （画面就是动作末帧 = 停住首帧，不播），排着的意图从这个姿势走——姿势照常先播它的退出，动作按「从姿势」（#236：
    /// 不然 pose_name 是空的，leave() 没有退出段，带道具的末帧直接接被拎起 / 倾听 / 走路）
    fn settle_after_pose_action(&mut self) -> bool {
        let Some(pose) = self.pose_action_stay() else { return false };
        self.logical = Logical::pose(pose.as_str());
        self.pose_name = Some(pose);
        self.phase = Phase::Stay;
        true
    }

    /// 正在播的是姿势内动作（action_in_pose 排的：当前是动作段，下一段是一个不是候命的姿势的停住）：给这个姿势
    fn pose_action_stay(&self) -> Option<String> {
        if !self.logical.is_action() {
            return None;
        }
        self.route.front().filter(|q| q.phase == Some(Phase::Stay)).and_then(|q| q.logical.as_ref()).and_then(Logical::pose_name).filter(|n| *n != "候命").map(String::from)
    }
    /// 这次 complete 是姿势内动作播完、接回了姿势停住（没有排着的意图接手）：给这个姿势。宿主据此像普通动作播完那样接回状态机
    /// 该显示的姿势；排着意图的（settle_after_pose_action 接手了）给 None，不再另排姿势把它冲掉（#236 验收预核对第 2 条）
    pub fn pose_action_done(&self) -> Option<&str> {
        self.done_pose_action.as_deref()
    }
    /// 这次 complete 是姿势内动作播完、排着的意图接手了（先播姿势退出再做它）：宿主不要再按状态另排姿势，不然把它冲掉
    pub fn pose_action_handed(&self) -> bool {
        self.pose_action_handed
    }

    fn next(&mut self, p: &mut Player) {
        let Some(q) = self.route.pop_front() else { return };
        self.phase = q.phase.unwrap_or(Phase::Action);
        if let Some(l) = &q.logical {
            self.logical = l.clone();
        }
        self.pose_name = self.logical.pose_name().map(String::from);
        let r = if let Some(c) = q.internal {
            p.play_internal(&q.clip, c).and_then(|_| match q.rate {
                Some(r) => p.set_rate(r),
                None => Ok(()),
            })
        } else {
            p.play(&q.clip, PlayOptions { keep_world: true, looped: Some(q.looped.unwrap_or(false)), rate: Some(q.rate.unwrap_or(1.0)), ..Default::default() })
        };
        if let Err(e) = r {
            self.last_error = Some(e.0);
        }
    }
    pub(crate) fn start(&mut self, p: &mut Player, route: Vec<RouteItem>, up: &mut dyn RuntimeSink) {
        self.supersede_cancel(p, up);
        self.route = route.into();
        self.next(p);
    }
    fn idle_route(&self) -> Vec<RouteItem> {
        match self.catalog.pose_clip("候命", "停住") {
            Some(c) => vec![RouteItem::pack(c, Some(true), Phase::Stay, Logical::pose("候命"), None)],
            None => vec![],
        }
    }
    fn leave(&self) -> Vec<RouteItem> {
        let Some(pose) = &self.pose_name else { return vec![] };
        match self.catalog.pose_clip(pose, "退出") {
            Some(c) if self.phase != Phase::Exit => vec![RouteItem::pack(c, None, Phase::Exit, Logical::pose(pose.as_str()), None)],
            _ => vec![],
        }
    }
    /// 给 intent 赋值（JS 每次赋新对象；null 赋 null 身份不变）
    fn set_intent(&mut self, i: Option<Intent>) {
        if i.is_some() || self.intent.is_some() {
            self.intent_serial += 1;
        }
        self.intent = i;
    }
    /// pending 的身份（JS 比较闭包对象）
    pub fn pending_id(&self) -> Option<u64> {
        self.pending.as_ref().map(|x| x.0)
    }
    fn clear_pending(&mut self) {
        self.pending = None;
        self.pending_owner = None;
    }
    fn queue(&mut self, f: PendingFn, owner_kind: &str, id: Option<u64>) {
        self.pending_serial += 1;
        self.pending = Some((self.pending_serial, f));
        self.pending_owner = Some((owner_kind.into(), id, self.pending_serial));
    }
    /// defer(fn)：走着或在播非循环段时排队
    fn defer(&mut self, p: &mut Player, f: PendingFn, up: &mut dyn RuntimeSink) -> bool {
        if p.sequence.is_some() {
            self.queue(f, "intent", None);
            let _ = p.stop_walk(false, None, None);
            // queued 取消只拥有自己的等待回调；新的等待意图一经接受，旧取消立即终结
            if self.active_cancel.as_ref().is_some_and(|c| c.state == "queued") {
                self.supersede_cancel(p, up);
            }
            return true;
        }
        if p.running && !p.state.looped && self.phase != Phase::Stay {
            self.queue(f, "intent", None);
            if self.active_cancel.as_ref().is_some_and(|c| c.state == "queued") {
                self.supersede_cancel(p, up);
            }
            return true;
        }
        false
    }

    // ---------------- 意图 ----------------
    pub fn action(&mut self, p: &mut Player, name: &str, rate: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        self.action_prep(p, name, rate, None, up)
    }
    /// action(name, {rate, prepRate})（11-12）：prep = 先收的姿势退出、和排在后面时正在播的姿势进入 / 退出用的倍速
    pub fn action_prep(&mut self, p: &mut Player, name: &str, rate: Option<f64>, prep: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        self.catalog.action(name)?;
        self.set_intent(Some(Intent { kind: "action".into(), name: Some(name.into()) }));
        let f = PendingFn::Action { name: name.into(), rate, prep };
        if !self.defer(p, f, up) {
            self.run_action(p, name, rate, prep, up)?;
        } else if let Some(r) = prep {
            // 排在正在播的姿势进入 / 退出后面：这一段也按 prep 加快（取消退回、收步不动，它们有自己的速率上限）
            if p.sequence.is_none() && matches!(self.phase, Phase::Enter | Phase::Exit) && self.logical.is_pose() && r > p.state.rate {
                p.set_rate(r)?;
            }
        }
        Ok(())
    }
    fn run_action(&mut self, p: &mut Player, name: &str, rate: Option<f64>, prep: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        let settled = self.phase == Phase::Stay || (self.phase == Phase::Enter && p.elapsed() >= p.animation().ms);
        let from = if settled { self.pose_name.clone() } else { None };
        let (clip, direct) = self.catalog.resolve_action(name, &self.params, from.as_deref())?;
        let mut route = if direct { vec![] } else { self.leave() };
        if prep.is_some() {
            for q in &mut route {
                q.rate = prep;
            }
        }
        self.pose_name = None;
        route.push(RouteItem::pack(clip, None, Phase::Action, Logical::Action(name.into()), rate));
        route.extend(self.idle_route());
        self.start(p, route, up);
        Ok(())
    }
    /// 姿势里的小动作（#171 第 7 组：坐稳后换手、并脚、晃脚尖……）：按动作 `从姿势[pose]` 登记的段播，
    /// 播完回这个姿势的停住循环，不回候命（run_action 是接候命的）。动作没给这个姿势登记段时报错（宿主先查过）
    pub fn action_in_pose(&mut self, p: &mut Player, name: &str, pose: &str, rate: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        let (clip, stay) = self.pose_action_clips(name, pose).ok_or_else(|| Error::new(format!("动作没有从姿势「{pose}」的段：{name}")))?;
        self.set_intent(Some(Intent { kind: "action".into(), name: Some(name.into()) }));
        self.clear_pending();
        self.pose_name = None;
        let logical = Logical::Action(name.into());
        let mut route = Vec::new();
        if self.phase == Phase::Enter && self.logical.is_pose_named(pose) {
            // 点中还在伸出的手，从当前画面接回碰，不等进入段播完。
            route.extend(self.blend_into(p, &clip, 30.0, Phase::Action, &logical));
        }
        route.push(RouteItem::pack(clip, None, Phase::Action, logical, rate));
        route.push(RouteItem::pack(stay, Some(true), Phase::Stay, Logical::pose(pose), None));
        self.start(p, route, up);
        Ok(())
    }
    /// 持续姿势（PRO-565，反馈表「持续姿势」）：从站着一口气排好「先收现在的姿势 → 进入 `pose` → 动作的「从姿势[pose]」段 → `pose` 的停住循环」。
    /// 整条是一条路线：进入段里动作也算「已排着」（action_queued / feedback_busy 为真，同组下一条排到等待位，不插进来），
    /// 播完动作停在 `pose` 的停住（路线末尾同 action_in_pose，之后的复制 / 粘贴 / 保存、被叫、拎起照姿势内动作的老路走）。
    /// 进入段不在包里时报错、不动现状（宿主先查过）
    pub fn action_enter_pose(&mut self, p: &mut Player, name: &str, pose: &str, rate: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        let (clip, stay) = self.pose_action_clips(name, pose).ok_or_else(|| Error::new(format!("动作没有从姿势「{pose}」的段：{name}")))?;
        let enter = self.catalog.pose_clip(pose, "进入").filter(|c| self.model.pack.anim_index.contains_key(c)).ok_or_else(|| Error::new(format!("姿势缺进入：{pose}")))?;
        self.set_intent(Some(Intent { kind: "action".into(), name: Some(name.into()) }));
        self.clear_pending();
        let mut route = self.leave();
        self.pose_name = None;
        route.push(RouteItem::pack(enter, None, Phase::Enter, Logical::pose(pose), None));
        route.push(RouteItem::pack(clip, None, Phase::Action, Logical::Action(name.into()), rate));
        route.push(RouteItem::pack(stay, Some(true), Phase::Stay, Logical::pose(pose), None));
        self.start(p, route, up);
        Ok(())
    }
    /// 动作在姿势里能播的段：（「从姿势[pose]」登记的段（含参数绑定换过的）、这个姿势的停住段），两段都要在包里；
    /// 没登记、或登记了包里缺段文件，给 None（验收预核对 #245：缺段文件时 Player 播不起来、等不到 complete，会一直卡在「进行中」）
    pub fn pose_action_clips(&self, name: &str, pose: &str) -> Option<(String, String)> {
        let (clip, direct) = self.catalog.resolve_action(name, &self.params, Some(pose)).ok()?;
        let stay = self.catalog.pose_clip(pose, "停住")?;
        let has = |c: &str| self.model.pack.anim_index.contains_key(c);
        (direct && has(&clip) && has(&stay)).then_some((clip, stay))
    }
    /// 从当前画面缓 `blend_ms` 毫秒接到 `clip` 的首帧（#171 第 7 组：坐着被拎起时接「姿势.坐窗口边沿.拎起」过渡段；接法同 reenter_pose）。
    /// 接不上（附件、约束对不上……）给 None，调用方直接播
    pub fn blend_into(&self, p: &Player, clip: &str, blend_ms: f64, phase: Phase, logical: &Logical) -> Option<RouteItem> {
        if !(blend_ms > 0.0) {
            return None;
        }
        let from = self.frame(p).ok()?;
        let c = cancel::blend(self, p, &from, self.constraints(p), clip, 0.0, p.face_elapsed + blend_ms, blend_ms, "过渡段", false).ok()?;
        // 倍速定成 1：不继承被打断的坐姿小动作的倍速（play_internal 沿用当前倍速），过渡就是 blend_ms 毫秒
        Some(RouteItem { clip: BLEND_CLIP.into(), internal: Some(Rc::new(c)), looped: None, phase: Some(phase), logical: Some(logical.clone()), rate: Some(1.0) })
    }
    pub fn pose(&mut self, p: &mut Player, name: &str, up: &mut dyn RuntimeSink) -> Result<()> {
        self.pose_prep(p, name, None, None, up)
    }
    /// pose(name, {rate, prepRate})：进入段按 rate 倍速，先收的姿势按 prep 倍速（11-12 拖动牵光标要马上有动作；同 action_prep）
    pub fn pose_prep(&mut self, p: &mut Player, name: &str, rate: Option<f64>, prep: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        self.catalog.pose(name)?;
        if self.intent.as_ref().is_some_and(|i| i.kind == "pose" && i.name.as_deref() == Some(name))
            && (self.pose_name.as_deref() == Some(name) || self.pending.is_some() || self.route.iter().any(|q| q.logical.as_ref().is_some_and(|l| l.is_pose_named(name))))
        {
            return Ok(());
        }
        self.set_intent(Some(Intent { kind: "pose".into(), name: Some(name.into()) }));
        if self.pose_name.as_deref() == Some(name) && self.phase == Phase::Stay && self.pending.is_none() {
            return Ok(());
        }
        let f = PendingFn::Pose { name: name.into(), rate, prep };
        if !self.defer(p, f, up) {
            self.run_pose(p, name, rate, prep, up)?;
        } else if let Some(r) = prep {
            // 排在正在播的姿势进入 / 退出后面：这一段也按 prep 加快（同 action_prep）
            if p.sequence.is_none() && matches!(self.phase, Phase::Enter | Phase::Exit) && self.logical.is_pose() && r > p.state.rate {
                p.set_rate(r)?;
            }
        }
        Ok(())
    }
    /// 从现在的姿势直转到 `name` 的段（姿势停在停住或进入里、宿主声明了这一对、段在包里）。PRO-564
    fn direct_link(&self, name: &str) -> Option<String> {
        let (from, to, clip) = self.link.as_ref()?;
        let steady = matches!(self.phase, Phase::Stay | Phase::Enter);
        (steady && to == name && self.pose_name.as_deref() == Some(from.as_str()) && self.model.pack.anim_index.contains_key(clip)).then(|| clip.clone())
    }
    fn run_pose(&mut self, p: &mut Player, name: &str, rate: Option<f64>, prep: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        if let Some(c) = self.direct_link(name) {
            // 姿势直转：这一段首帧是从姿势的停住、末帧是到姿势的停住，不经候命；也算进过一次到姿势（返场段的判断同 take_enter_clip）
            if self.return_pose.as_deref() == Some(name) {
                self.return_ready = true;
            }
            self.pose_name = Some(name.into());
            let stay = self.catalog.pose_clip(name, "停住").ok_or_else(|| Error::new(format!("姿势缺停住：{name}")))?;
            let route = vec![
                RouteItem::pack(c, None, Phase::Enter, Logical::pose(name), rate),
                RouteItem::pack(stay, Some(true), Phase::Stay, Logical::pose(name), None),
            ];
            self.start(p, route, up);
            return Ok(());
        }
        let mut route = self.leave();
        if prep.is_some() {
            for q in &mut route {
                q.rate = prep;
            }
        }
        self.pose_name = Some(name.into());
        if let Some(c) = self.take_enter_clip(name) {
            route.push(RouteItem::pack(c, None, Phase::Enter, Logical::pose(name), rate));
        }
        let stay = self.catalog.pose_clip(name, "停住").ok_or_else(|| Error::new(format!("姿势缺停住：{name}")))?;
        route.push(RouteItem::pack(stay, Some(true), Phase::Stay, Logical::pose(name), None));
        self.start(p, route, up);
        Ok(())
    }
    /// 宿主告诉状态机现在要的姿势 `pose`、它的返场段 `clip`（shell.json「返场段」，宿主已核过在包里）、
    /// `again`（这一轮状态是 Lua 返场发的：第一次进就走返场段）。姿势和上次不同就重来（下一次进走进入段，除非 again）。#280
    pub fn set_return_target(&mut self, pose: &str, clip: Option<String>, again: bool) {
        if self.return_pose.as_deref() != Some(pose) {
            self.return_pose = Some(pose.into());
            self.return_ready = false;
        }
        self.return_clip = clip;
        self.return_ready |= again;
    }
    /// 宿主告诉 Runtime：现在停着的姿势直转到状态机要的姿势有哪一段（shell.json「姿势直转」，宿主已核过在包里；没有给 None）。PRO-564
    pub fn set_link_target(&mut self, link: Option<(String, String, String)>) {
        self.link = link;
    }
    /// 进姿势 `name` 用哪一段：状态机要的姿势、已经进过一次（或宿主说 again）、有返场段 → 返场段；否则进入段。
    /// 进的是状态机要的姿势时记下「进过了」，之后再进走返场段（#280：被拎起放下、动作播完接回不再重翻沙漏）
    fn take_enter_clip(&mut self, name: &str) -> Option<String> {
        let c = self.next_enter_clip(name);
        if self.return_pose.as_deref() == Some(name) {
            self.return_ready = true;
        }
        c
    }
    /// 下一次进姿势 `name` 走的段（不改状态）
    pub fn next_enter_clip(&self, name: &str) -> Option<String> {
        let mine = self.return_pose.as_deref() == Some(name);
        let back = if mine && self.return_ready { self.return_clip.clone().filter(|c| self.model.pack.anim_index.contains_key(c)) } else { None };
        back.or_else(|| self.catalog.pose_clip(name, "进入"))
    }
    /// walk(options) → {ok, reason?, deferred?, queued?, updated?}
    pub fn walk(&mut self, p: &mut Player, o: &WalkOptions, up: &mut dyn RuntimeSink) -> Result<Value> {
        let direction = o.direction.clone().unwrap_or_else(|| pk::RIGHT.into());
        if self.catalog.set.get(pk::WALK).and_then(|w| w.get(&direction)).is_none_or(|v| !crate::face::truthy(Some(v))) {
            return Ok(json!({"ok": false, "reason": format!("动作集未登记方向：{direction}")}));
        }
        for (k, v) in [("duration", o.duration), ("distance", o.distance)] {
            if let Some(v) = v {
                if !v.is_finite() || v < 0.0 {
                    return Ok(json!({"ok": false, "reason": format!("{k}必须为非负有限数值")}));
                }
            }
        }
        if o.rate.is_some_and(|r| !r.is_finite() || r <= 0.0) {
            return Ok(json!({"ok": false, "reason": "倍速必须为有限正数"}));
        }
        if o.base.is_some_and(|b| !b.is_finite()) {
            return Ok(json!({"ok": false, "reason": "世界base必须为有限数值"}));
        }
        if p.sequence.is_some() {
            let result = p.start_walk(o, &mut Fwd { rt: self, up })?;
            if result["ok"] != json!(true) {
                return Ok(result);
            }
            self.set_intent(Some(Intent { kind: "walk".into(), name: None }));
            self.clear_pending();
            self.supersede_cancel(p, up);
            return Ok(result);
        }
        self.set_intent(Some(Intent { kind: "walk".into(), name: None }));
        let f = PendingFn::Walk { direction: direction.clone(), options: o.clone() };
        if !self.defer(p, f, up) {
            self.run_walk(p, &direction, o, up)?;
        }
        Ok(json!({"ok": true, "deferred": self.pending.is_some()}))
    }
    fn run_walk(&mut self, p: &mut Player, direction: &str, o: &WalkOptions, up: &mut dyn RuntimeSink) -> Result<()> {
        let lead = self.leave();
        if !lead.is_empty() {
            self.start(p, lead, up);
            self.queue(PendingFn::WalkStart { direction: direction.into(), options: o.clone() }, "walk", None);
            Ok(())
        } else {
            self.walk_start(p, direction, o, up)
        }
    }
    fn walk_start(&mut self, p: &mut Player, direction: &str, o: &WalkOptions, up: &mut dyn RuntimeSink) -> Result<()> {
        self.supersede_cancel(p, up);
        self.pose_name = None;
        self.logical = Logical::Walk(direction.into());
        self.phase = Phase::Walk;
        p.start_walk(o, &mut Fwd { rt: self, up })?;
        Ok(())
    }
    pub fn stop(&mut self, p: &mut Player, up: &mut dyn RuntimeSink) -> Result<()> {
        self.pose(p, "候命", up)
    }
    /// resetPose(name, {paused, keepWorld, rate})：直接切到姿势停住循环（不播进入），清掉路线和等待意图
    pub fn reset_pose(&mut self, p: &mut Player, name: &str, o: ResetOptions, up: &mut dyn RuntimeSink) -> Result<()> {
        self.catalog.pose(name)?;
        let stay = self.catalog.pose_clip(name, "停住").ok_or_else(|| Error::new(format!("姿势缺停住：{name}")))?;
        self.supersede_cancel(p, up);
        p.play(&stay, PlayOptions { looped: Some(true), paused: o.paused, keep_world: o.keep_world, rate: Some(o.rate), ..Default::default() })?;
        self.clear_pending();
        self.route.clear();
        self.set_intent(Some(Intent { kind: "pose".into(), name: Some(name.into()) }));
        self.pose_name = Some(name.into());
        self.logical = Logical::pose(name);
        self.phase = Phase::Stay;
        Ok(())
    }
    /// playClip(name, options)：直接播包里的一段（美术预览 / 调试），清掉路线和等待意图，阶段记「片段」
    pub fn play_clip(&mut self, p: &mut Player, name: &str, o: PlayOptions, up: &mut dyn RuntimeSink) -> Result<()> {
        if self.model.pack.animation(name).is_none() {
            return Err(Error::new(format!("动作段不存在：{name}")));
        }
        self.supersede_cancel(p, up);
        p.play(name, o)?;
        self.enter_clip(name.to_string());
        Ok(())
    }
    /// 动作预览（PRO-671）：先收当前姿势（在某个姿势里就播它的退出），再按 rate 倍速播包里任意一段，looped 时一直循环。
    /// 不看启用名单、不排队（宿主已经确认可以抢）。段名是「姿势.<名>.<部分>」的，播的时候算在那个姿势里：
    /// 进入、返场、停住播完接着回去时先播这个姿势的退出（画面停在姿势里，不直接跳回候命）；退出类的段本身就回到候命
    pub(crate) fn preview_clip(&mut self, p: &mut Player, name: &str, rate: f64, looped: bool, up: &mut dyn RuntimeSink) -> Result<()> {
        if self.model.pack.animation(name).is_none() {
            return Err(Error::new(format!("动作段不存在：{name}")));
        }
        if !(rate.is_finite() && rate > 0.0) {
            return Err(Error::new("倍速必须为有限正数"));
        }
        let mut route = if p.sequence.is_some() { vec![] } else { self.leave() };
        let (phase, logical) = preview_role(name);
        route.push(RouteItem::pack(name.to_string(), Some(looped), phase, logical, Some(rate)));
        self.clear_pending();
        self.set_intent(Some(Intent { kind: "clip".into(), name: Some(name.to_string()) }));
        self.start(p, route, up);
        Ok(())
    }
    /// 动作预览结束（播完、停下、被换掉）：马上接回 name 姿势（预览段停在某个姿势里就先播它的退出，再进 name），不等当前段播完
    pub(crate) fn preview_back(&mut self, p: &mut Player, name: &str, up: &mut dyn RuntimeSink) -> Result<()> {
        self.catalog.pose(name)?;
        self.clear_pending();
        self.set_intent(Some(Intent { kind: "pose".into(), name: Some(name.into()) }));
        self.run_pose(p, name, None, None, up)
    }
    /// seek(t)：当前段跳到 t 毫秒（美术预览拖进度条），之后按「片段」处理
    pub fn seek(&mut self, p: &mut Player, t: f64, up: &mut dyn RuntimeSink) -> Result<()> {
        self.supersede_cancel(p, up);
        p.seek(t)?;
        self.enter_clip(p.state.name.clone());
        Ok(())
    }
    /// play_clip / seek 之后的状态：不在姿势里，逻辑段按段名拆（「动作.点头」算在做点头，同原来按前缀判断）
    fn enter_clip(&mut self, name: String) {
        self.clear_pending();
        self.route.clear();
        self.logical = Logical::parse(&name);
        self.set_intent(Some(Intent { kind: "clip".into(), name: Some(name) }));
        self.pose_name = None;
        self.phase = Phase::Clip;
    }
    /// 短过渡进姿势（11-12 掉落开头进悬空：原来直接切到停住，脚一下抬 2.4 点）：从这个姿势进入段的首帧
    /// （美术从候命接过来的那一帧）缓到停住首帧，`duration` 毫秒，再循环停住。对不上（层序、附件……）照旧直接切（reset_pose）。
    /// 返回用没用过渡
    pub fn blend_pose(&mut self, p: &mut Player, name: &str, duration: f64, up: &mut dyn RuntimeSink) -> Result<bool> {
        self.catalog.pose(name)?;
        let stay = self.catalog.pose_clip(name, "停住").ok_or_else(|| Error::new(format!("姿势缺停住：{name}")))?;
        let start = self.catalog.pose_clip(name, "进入").filter(|c| self.model.pack.anim_index.contains_key(c)).unwrap_or_else(|| stay.clone());
        let now = p.face_elapsed;
        let clip = crate::play::cancel::physical(self, p, &start, None, 0.0, now)
            .map_err(crate::play::cancel::BlendErr::Fail)
            .and_then(|from| crate::play::cancel::blend(self, p, &from, crate::play::cancel::constraints_of(self, &start, None), &stay, 0.0, now + duration, duration, name, true));
        let Ok(clip) = clip else {
            self.reset_pose(p, name, ResetOptions::default(), up)?;
            return Ok(false);
        };
        self.clear_pending();
        self.set_intent(Some(Intent { kind: "pose".into(), name: Some(name.into()) }));
        self.pose_name = Some(name.into());
        let logical = Logical::pose(name);
        let first = RouteItem { clip: BLEND_CLIP.into(), internal: Some(Rc::new(clip)), looped: None, phase: Some(Phase::Enter), logical: Some(logical.clone()), rate: None };
        self.start(p, vec![first, RouteItem::pack(stay, Some(true), Phase::Stay, logical, None)], up);
        Ok(true)
    }
    /// 拖动牵光标的接入（11-12 用户：拖动要「最快」，被一把拎起本来就猝不及防）：不播完先收的姿势退出 / 动作，
    /// 从当前画面直接缓 `blend_ms` 毫秒到美术那条回候命的路上「离候命最近、还插值得过去」的一帧，剩下那一小截按 `rest_rate` 倍速播到头
    /// （到头就是美术接候命的那一帧，和被拎起进入段首帧看起来一样），返回这两段路由；没法这样接（候命里、走着、在取消接续里、
    /// 部件一路都对不上）返回 None，调用方照旧先收再进。
    ///   做动作：本段往后（段尾回候命）；姿势停住：它的退出段（段尾回候命）；姿势退出中：本段往后；姿势进入中：本段往前（段首接候命）。
    ///   候选每 LEAD_IN_STEP 毫秒一个，从离候命最近的那头找起；层序不比（不一样就在过渡完那一帧换，部件对得上就看不出）
    pub fn quick_lead_in(&self, p: &Player, blend_ms: f64, rest_rate: f64, phase: Phase, logical: &Logical) -> Option<Vec<RouteItem>> {
        if p.sequence.is_some() || p.state.internal.is_some() || !(blend_ms > 0.0) || !(rest_rate > 0.0) {
            return None;
        }
        let cur = p.state.name.clone();
        let pose = self.logical.pose_name();
        let (x, end, lo, hi) = if self.logical.is_action() || (pose.is_some() && self.phase == Phase::Exit) {
            let ms = self.model.pack.animation(&cur)?.ms;
            (cur, ms, p.state.t, ms)
        } else if self.phase == Phase::Stay && pose.is_some_and(|n| n != "候命") {
            let e = self.catalog.pose_clip(pose?, "退出")?;
            let ms = self.model.pack.animation(&e)?.ms;
            (e, ms, 0.0, ms)
        } else if self.phase == Phase::Enter && pose.is_some() {
            (cur, 0.0, 0.0, p.state.t)
        } else {
            return None;
        };
        self.lead_in_on(p, x, end, lo, hi, blend_ms, rest_rate, phase, logical)
    }
    /// 同 quick_lead_in，但接到姿势 `pose` 的退出段上（#236：在这个姿势里做的姿势内动作，段尾是姿势的停住、不是候命，
    /// 不能拿它的末帧当候命；从当前画面接到退出段上离候命最近、插值得过去的一帧，余段播完就是候命）。没有退出段或接不上给 None
    pub fn quick_lead_in_exit(&self, p: &Player, pose: &str, blend_ms: f64, rest_rate: f64, phase: Phase, logical: &Logical) -> Option<Vec<RouteItem>> {
        if p.sequence.is_some() || p.state.internal.is_some() || !(blend_ms > 0.0) || !(rest_rate > 0.0) {
            return None;
        }
        let e = self.catalog.pose_clip(pose, "退出")?;
        let ms = self.model.pack.animation(&e)?.ms;
        self.lead_in_on(p, e, ms, 0.0, ms, blend_ms, rest_rate, phase, logical)
    }
    /// quick_lead_in 的后半：在段 `x` 的 [lo, hi] 里从 `end` 那头起每 LEAD_IN_STEP 毫秒找一帧，从当前画面缓过去，余段 rest_rate 倍速播到 `end`
    #[allow(clippy::too_many_arguments)]
    fn lead_in_on(&self, p: &Player, x: String, end: f64, lo: f64, hi: f64, blend_ms: f64, rest_rate: f64, phase: Phase, logical: &Logical) -> Option<Vec<RouteItem>> {
        let from = self.frame(p).ok()?;
        let fc = self.constraints(p);
        let at = p.face_elapsed + blend_ms;
        let ok = |t: f64| cancel::blend_check(self, p, &from, &fc, &x, t, at, "接入点", false).is_ok();
        let mut k = 0.0;
        let t = loop {
            let t = if end > 0.0 { end - k * LEAD_IN_STEP } else { k * LEAD_IN_STEP };
            if t < lo || t > hi {
                return None;
            }
            if ok(t) {
                break t;
            }
            k += 1.0;
        };
        self.blend_remainder(p, &from, fc, x, t, end, blend_ms, rest_rate, phase, logical)
    }

    #[allow(clippy::too_many_arguments)]
    fn blend_remainder(&self, p: &Player, from: &Pose, constraints: Value, x: String, t: f64, end: f64,
        blend_ms: f64, rest_rate: f64, phase: Phase, logical: &Logical) -> Option<Vec<RouteItem>> {
        let clip = cancel::blend(self, p, from, constraints, &x, t, p.face_elapsed + blend_ms, blend_ms, "接入点", false).ok()?;
        let item = |clip: String, c: InternalClip| RouteItem { clip, internal: Some(Rc::new(c)), looped: None, phase: Some(phase), logical: Some(logical.clone()), rate: Some(1.0) };
        let mut route = vec![item(BLEND_CLIP.into(), clip)];
        let span = end - t;
        if span != 0.0 {
            let d = span.abs() / rest_rate;
            let mut anim = self.model.pack.empty_animation(d);
            anim.ms = d;
            let rest = InternalClip {
                anim,
                source: Some(crate::model::SourceSample { name: x.clone(), clip: ClipRef::Pack(x.clone()), start: t, rate: span / d, internal_source: false, direction: 1.0 }),
                reverse: None,
                start_pose: None,
                start_input_face: None,
                inherit_expression: None,
                run_constraints: Some(cancel::constraints_of(self, &x, None)),
                max_rate: None,
            };
            route.push(item(format!("{BLEND_CLIP}余段"), rest));
        }
        Some(route)
    }
    /// 被叫（11-12，美术 0.3.9 交接：倒茶时被叫要 3.32 秒才进倾听）：按 lead_in 快路回候命（之后状态机要的倾听姿势排在它后面）
    pub fn lead_in_idle(&mut self, p: &mut Player, lead_in: Vec<RouteItem>, up: &mut dyn RuntimeSink) {
        self.set_intent(None);
        self.clear_pending();
        self.pose_name = None;
        let mut route = lead_in;
        route.extend(self.idle_route());
        self.start(p, route, up);
    }
    /// 接在 lead_in 后面进姿势（进入段 rate 倍速，再循环停住）：拖动牵光标的快路（见 quick_lead_in）
    pub fn pose_after(&mut self, p: &mut Player, name: &str, lead_in: Vec<RouteItem>, rate: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        self.catalog.pose(name)?;
        self.set_intent(Some(Intent { kind: "pose".into(), name: Some(name.into()) }));
        self.clear_pending();
        self.pose_name = Some(name.into());
        let mut route = lead_in;
        if let Some(c) = self.take_enter_clip(name) {
            route.push(RouteItem::pack(c, None, Phase::Enter, Logical::pose(name), rate));
        }
        let stay = self.catalog.pose_clip(name, "停住").ok_or_else(|| Error::new(format!("姿势缺停住：{name}")))?;
        route.push(RouteItem::pack(stay, Some(true), Phase::Stay, Logical::pose(name), None));
        self.start(p, route, up);
        Ok(())
    }

    /// 伸手退出与进入反向对应。取当前伸出比例对应的退出帧，先从眼下的画面缓接，再播同侧退出的余段。
    pub fn retract_hand(&mut self, p: &mut Player, hand: &str, seat: &str, up: &mut dyn RuntimeSink) -> Result<()> {
        let exit = self.catalog.pose_clip(hand, "退出").ok_or_else(|| Error::new("伸手姿势缺退出段"))?;
        let end = self.model.pack.animation(&exit).ok_or_else(|| Error::new("伸手退出段不存在"))?.ms;
        let stay = self.catalog.pose_clip(seat, "停住").ok_or_else(|| Error::new("坐姿缺停住段"))?;
        let amount = if self.phase == Phase::Enter {
            (p.state.t / p.animation().ms).clamp(0.0, 1.0)
        } else { 1.0 };
        let logical = Logical::pose(seat);
        let start = end * (1.0 - amount);
        let rate = (end / 120.0).max(1.0);
        let route = self.blend_remainder(p, &self.frame(p)?, self.constraints(p), exit.clone(), start,
            end, 30.0, rate, Phase::Exit, &logical);
        let seek = route.is_none();
        let mut items = route.unwrap_or_else(|| vec![RouteItem::pack(exit, None, Phase::Exit, logical.clone(), Some(rate))]);
        items.push(RouteItem::pack(stay, Some(true), Phase::Stay, logical, None));
        self.set_intent(Some(Intent { kind: "pose".into(), name: Some(seat.into()) }));
        self.clear_pending();
        self.start(p, items, up);
        if seek {
            p.seek(start)?;
            p.resume();
        }
        Ok(())
    }

    /// 新的手势可以重新进入当前姿势，从眼下这一帧衔接到进入段。
    pub fn reenter_pose(&mut self, p: &mut Player, name: &str, blend_ms: f64, rate: Option<f64>, up: &mut dyn RuntimeSink) -> Result<()> {
        let transition = self.catalog.pose_clip(name, "进入").and_then(|enter| {
            let from = self.frame(p).ok()?;
            cancel::blend(self, p, &from, self.constraints(p), &enter, 0.0,
                p.face_elapsed + blend_ms, blend_ms, name, false).ok()
        });
        let lead_in = match transition {
            Some(clip) => vec![RouteItem {
                clip: BLEND_CLIP.into(), internal: Some(Rc::new(clip)), looped: None,
                phase: Some(Phase::Enter), logical: Some(Logical::pose(name)), rate: None,
            }],
            None => {
                let mut exit = self.leave();
                for item in &mut exit {
                    item.logical = Some(Logical::Retreat);
                    item.rate = rate;
                }
                exit
            }
        };
        self.pose_after(p, name, lead_in, rate, up)
    }

    /// reverseToIdle：从当前进度倒着播回（姿势进入一半被叫出来）
    pub fn reverse_to_idle(&mut self, p: &mut Player, up: &mut dyn RuntimeSink) -> Result<()> {
        self.supersede_cancel(p, up);
        let end = p.elapsed();
        let clip_ref = match &p.state.internal {
            Some(c) => ClipRef::Internal(c.clone()),
            None => ClipRef::Pack(p.state.name.clone()),
        };
        let ms = crate::jsmath::max(1.0, end);
        let mut anim = self.model.pack.empty_animation(ms);
        anim.ms = ms;
        let clip = InternalClip {
            anim,
            source: None,
            reverse: Some(ReverseSample { name: p.state.name.clone(), clip: clip_ref, until: end }),
            start_pose: None,
            start_input_face: None,
            inherit_expression: None,
            run_constraints: None,
            max_rate: None,
        };
        self.set_intent(None);
        self.clear_pending();
        self.route = self.idle_route().into();
        self.pose_name = None;
        self.logical = Logical::Retreat;
        self.phase = Phase::Exit;
        p.play_internal("内部.反向退回", Rc::new(clip))
    }

    // ---------------- 取消 ----------------
    pub fn supersede_cancel(&mut self, p: &mut Player, up: &mut dyn RuntimeSink) {
        let previous = self.active_cancel.take();
        if let Some(mut prev) = previous {
            if prev.state == "running" || prev.state == "queued" {
                prev.state = "replaced".into();
                prev.ok = false;
                prev.reason = Some("取消路径被新的显式意图替换".into());
                self.last_cancel = Some(prev.clone());
                up.on_event(self, p, RtEvent::Cancel(prev));
            }
        }
    }
    fn perform_cancel(&mut self, p: &mut Player, duration: f64, id: u64, up: &mut dyn RuntimeSink) -> Result<Value> {
        let plan = cancel::plan(self, p, duration);
        let plan = match plan {
            Err((reason, source)) => {
                self.active_cancel = None;
                let rec = CancelRec { id, ok: false, state: "rejected".into(), source: Some(source), reason: Some(reason.clone()), ..Default::default() };
                self.last_cancel = Some(rec.clone());
                up.on_event(self, p, RtEvent::Cancel(rec));
                return Ok(json!({"ok": false, "reason": reason}));
            }
            Ok(x) => x,
        };
        self.set_intent(None);
        self.clear_pending();
        let mut route: VecDeque<RouteItem> = plan.after.clone().into();
        route.extend(self.idle_route());
        self.route = route;
        self.pose_name = None;
        self.logical = Logical::Retreat;
        self.phase = Phase::Exit;
        let mut clip = plan.clip;
        if clip.start_pose.is_some() {
            let face = cancel::input_face(self, p, &plan.name, &clip.anim, Some(&clip), 0.0, p.face_elapsed);
            clip.start_input_face = Some(face);
        }
        p.play_internal(&plan.name, Rc::new(clip))?;
        let rec = CancelRec {
            id,
            ok: true,
            state: "running".into(),
            source: Some(plan.source),
            mode: Some(plan.mode),
            completion_segment: Some(plan.completion_segment),
            logical_duration: Some(plan.logical_duration),
            wall_duration: Some(plan.wall_duration),
            source_speed: Some(plan.source_speed),
            limited: Some(plan.limited),
            ..Default::default()
        };
        self.active_cancel = Some(rec.clone());
        self.last_cancel = Some(rec.clone());
        up.on_event(self, p, RtEvent::Cancel(rec));
        Ok(json!({"ok": true}))
    }
    fn finish_walk_cancel(&mut self, p: &mut Player, duration: f64, id: u64, up: &mut dyn RuntimeSink) -> Result<Value> {
        if let Some(idle) = self.catalog.pose_clip("候命", "停住").filter(|n| self.model.pack.anim_index.contains_key(n)) {
            let from = self.frame(p)?;
            let target = cancel::physical(self, p, &idle, None, 0.0, p.face_elapsed)?;
            let err = cancel::difference(&from, &target, &self.constraints(p), &cancel::constraints_of(self, &idle, None));
            // 正式收步 / 回正已经完整回到候命时，不再制造第二个 160ms 空退出
            if err.is_none() {
                let stop_plan = self.active_cancel.as_ref().and_then(|c| c.stop_plan.clone());
                self.clear_pending();
                self.route.clear();
                self.set_intent(None);
                p.play(&idle, PlayOptions { keep_world: true, looped: Some(true), ..Default::default() })?;
                self.pose_name = Some("候命".into());
                self.phase = Phase::Stay;
                self.logical = Logical::pose("候命");
                self.active_cancel = None;
                let rec = CancelRec { id, ok: true, state: "completed".into(), source: Some(from.name.clone()), mode: Some("安全收步已回候命".into()), stop_plan, ..Default::default() };
                self.last_cancel = Some(rec.clone());
                up.on_event(self, p, RtEvent::Cancel(rec));
                return Ok(json!({"ok": true}));
            }
        }
        self.perform_cancel(p, duration, id, up)
    }
    /// cancel(duration=160) → {ok, reason?, cancelResult?}
    pub fn cancel(&mut self, p: &mut Player, duration: f64, up: &mut dyn RuntimeSink) -> Result<Value> {
        if !duration.is_finite() || duration <= 0.0 {
            return Err(Error::new("退回时间须为有限正数"));
        }
        if self.active_cancel.as_ref().is_some_and(|c| c.state == "running") {
            // 正在执行的合法退出实体不重启；最新取消撤掉排在其后的动作 / 姿势
            self.clear_pending();
            self.set_intent(None);
            let mut r = self.active_cancel.as_ref().unwrap().to_json();
            r["repeated"] = json!(true);
            return Ok(json!({"ok": true, "cancelResult": r}));
        }
        if self.active_cancel.as_ref().is_some_and(|c| c.state == "queued") {
            let id = self.active_cancel.as_ref().unwrap().id;
            let same = match (&self.pending_owner, &self.pending) {
                (Some((k, Some(oid), ser)), Some((ps, _))) => k == "cancel" && *oid == id && ser == ps,
                _ => false,
            };
            if same {
                let mut r = self.active_cancel.as_ref().unwrap().to_json();
                r["repeated"] = json!(true);
                return Ok(json!({"ok": true, "cancelResult": r}));
            }
            self.supersede_cancel(p, up);
        }
        self.cancel_serial += 1;
        let id = self.cancel_serial;
        if p.sequence.is_some() {
            let (max_d, max_r) = (self.walk_cancel_max_duration, self.walk_cancel_max_rate);
            self.queue(PendingFn::FinishWalkCancel { duration, id }, "cancel", Some(id));
            p.stop_walk(true, Some(crate::jsmath::max(1.0, max_d - duration)), Some(max_r))?;
            self.set_intent(None);
            let rec = CancelRec { id, ok: true, state: "queued".into(), mode: Some("安全收步".into()), stop_plan: p.sequence.as_ref().and_then(|q| q.stop_plan.clone()), ..Default::default() };
            self.active_cancel = Some(rec.clone());
            self.last_cancel = Some(rec);
            return Ok(json!({"ok": true}));
        }
        self.perform_cancel(p, duration, id, up)
    }

    // ---------------- 五官、参数、姿态 ----------------
    pub fn set_parameters(&mut self, v: &Map<String, Value>) -> Result<()> {
        self.params.update(v)
    }
    /// 来源段的参数覆盖
    pub fn overrides_for(&self, source: &str) -> Map<String, Value> {
        let lt = self.local_time.clone();
        self.params.overrides(&self.catalog.set, source, move || lt())
    }
    pub fn overrides(&self, p: &Player) -> Map<String, Value> {
        self.overrides_for(&cancel::source_of(&p.state.name, p.state.internal.as_deref()))
    }
    /// 这一帧交给模型的五官（播放器五官 + 参数覆盖）
    pub fn frame_face(&self, p: &Player) -> FaceConfig {
        crate::params::apply_overrides(&p.face_at(p.face_elapsed), &self.overrides(p))
    }
    /// frame()：完整姿态（姿态里的 t 已按段长截断）
    pub fn frame(&self, p: &Player) -> Result<Pose> {
        let t = crate::jsmath::min(p.state.t, p.animation().ms);
        self.model.sample(&p.state.name, t, &self.frame_face(p), p.state.internal.as_deref())
    }
    pub fn advance(&mut self, p: &mut Player, ms: f64, up: &mut dyn RuntimeSink) -> Result<()> {
        p.advance_state(ms, &mut Fwd { rt: self, up })
    }
    /// constraints()：当前运行约束（内部段自带的，或沿反向采样找来源段）
    pub fn constraints(&self, p: &Player) -> Value {
        let mut name = p.state.name.clone();
        let mut clip = p.state.internal.as_deref();
        if let Some(c) = clip {
            if let Some(v) = &c.run_constraints {
                return v.clone();
            }
        }
        while let Some(q) = clip.and_then(|c| c.reverse.as_ref()) {
            name = q.name.clone();
            clip = match &q.clip {
                ClipRef::Pack(_) => None,
                ClipRef::Internal(c) => Some(c),
            };
        }
        self.catalog.run_constraints(&name)
    }
    /// 动作集里一个锚点在该帧的模型坐标。
    pub fn anchor_point(&self, pose: &Pose, name: &str) -> Option<[f64; 2]> {
        let a = self.catalog.set.get(pk::ANCHORS)?.get(name)?;
        let &bone = self.model.pack.bone_index.get(a.get(pk::BONE)?.as_str()?)?;
        let x = a.get("x").and_then(crate::pack::num_value).unwrap_or(f64::NAN);
        let y = a.get("y").and_then(crate::pack::num_value).unwrap_or(f64::NAN);
        Some(crate::math::point(&pose.world[bone], x, y))
    }
    /// anchors()：动作集锚点在模型坐标里的位置
    pub fn anchors(&self, p: &Player) -> Result<Map<String, Value>> {
        let pose = self.frame(p)?;
        let mut out = Map::new();
        if let Some(Value::Object(m)) = self.catalog.set.get(pk::ANCHORS) {
            for name in m.keys() {
                if let Some(point) = self.anchor_point(&pose, name) {
                    out.insert(name.clone(), json!(point));
                }
            }
        }
        Ok(out)
    }
}

/// 动作预览（PRO-671）播一段时这段算什么：「姿势.<名>.进入 / 返场」算进这个姿势，「停住」算停在里面（之后要先播它的退出），
/// 「退出 / 取消退出 / 拎起」这类算退出（播完本身就离开了这个姿势）；「动作.」算动作；其余（走、局部、取消……）算片段
pub(crate) fn preview_role(name: &str) -> (Phase, Logical) {
    if let Some(rest) = name.strip_prefix("姿势.") {
        if let Some((pose, part)) = rest.rsplit_once('.') {
            let phase = match part {
                "进入" | "返场" => Phase::Enter,
                "停住" => Phase::Stay,
                _ => Phase::Exit,
            };
            return (phase, Logical::pose(pose));
        }
    }
    match Logical::parse(name) {
        l @ Logical::Action(_) => (Phase::Action, l),
        l => (Phase::Clip, l),
    }
}

/// 不用宿主时直接推进（测试用）
pub fn advance_alone(rt: &mut Runtime, p: &mut Player, ms: f64) -> Result<()> {
    rt.advance(p, ms, &mut NoRtSink)
}
#[allow(dead_code)]
fn _unused(_: NoSink) {}
