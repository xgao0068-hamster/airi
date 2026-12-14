//! 宿主外壳：把宿主页（桌面宿主.html）里除了画面以外的东西都搬到这里——页面状态机（状态机2.js）、
//! 旧挂载的口型 / 眨眼 / 表情覆盖、回话框和「念完再收」（bubble.js）、输入判定（单击 / 双击 / 右键 / ⌥ 滚轮 / 按下）、
//! 身体布局的最小集（舞台、左、位、缩放、贴边）；里面装着动作引擎（[`HostEngine`]），自己实现它的 [`Host`]。
//! 去网页方案见 `engine/web-removal-plan.md` 第 2、3、7 节。宿主页原文：`语音助手/桌面宿主.html`（脚本源文件在 `语音助手/走路阶段/控制/`，
//! host-adapter.js、bubble.js 在 `compare/reference-page/`）。当初和宿主页逐条对照用的 `compare/shell-reference.js` 已退役；现在行为以标准结果为准（`bin/shell_check`、`compare/regress.sh`）。
//!
//! ## 时间模型（和网页一样，对照才能一字不差）
//! - **页面时钟**（[`clock`]）：由每个显示帧的 requestAnimationFrame 推进（每次最多 100 毫秒，内部按 1/60 秒一小步）；
//!   状态机的过渡、停留、口型、眨眼都在它上面。
//! - **setTimeout**：单击等双击、say 的收起、念完再收，按墙上时间（`ShellEnv::now`）。
//! - **微任务**：状态机等驱动做完再往下（JS 的 await）、MutationObserver（缩放 / 贴边变了让引擎重画）、引擎自己的微任务，
//!   每个对外入口（指令、输入、一个定时器、一个帧回调）跑完都跑空。
//! - 帧回调的次序同 JS：页面时钟和引擎各占一个 requestAnimationFrame，按登记先后。
//!
//! ## 给渲染器的用法
//! ```text
//! let mut sh = Shell::new(外壳配置, Box::new(环境))?;            // 报 pos、ready
//! sh.install_engine(EngineConfig { model, action_set, enabled, feedback, local_time })?;  // 报 engine ready
//! 每个显示帧：sh.frame(now)；取 sh.drain() 发给 Lua / 交给帧引擎；按 sh.view() 画气泡、角标、雨、淡入淡出
//! Lua 的 {"type":"natsume","fn","arg"}：sh.command(fn, arg)
//! 点到她（像素命中由渲染器判）：sh.input(Input::Click { y })，y = 点在人物框里离框顶多少点（框高 = 框高·k）
//! ```
pub mod config;
mod arm;
mod clock;
mod fsm;
mod host;

pub use config::ShellConfig;

#[cfg(test)]
mod tests;

use crate::play::host::{Activity, EngineConfig, FrameDesc, HostEngine};
use crate::Result;
use arm::Seg;
use clock::Clock;
use config::ArmPose;
use serde_json::{json, Map, Value};
use std::cell::{RefCell, RefMut};
use std::collections::{HashMap, VecDeque};
use std::rc::Rc;

/// 外壳要的宿主环境（渲染器 / 对照工具各实现一个）
pub trait ShellEnv {
    /// 单调毫秒（performance.now：setTimeout、引擎的时钟和 now）
    fn now(&mut self) -> f64;
    /// Date.now()（念完再收）
    fn wall(&mut self) -> f64;
    /// 气泡时间头用的本机时、分
    fn local_hm(&mut self) -> (u32, u32);
    /// 页面的 Math.random（自动眨眼）
    fn page_random(&mut self) -> f64;
    /// 引擎的 environment.random（反馈挑候选）
    fn engine_random(&mut self) -> f64;
    /// 气泡排版：正文（页头「夏目 · 时:分」固定一行）→ 整个气泡的尺寸（点，可带小数，外壳向上取整再报）
    fn measure_bubble(&mut self, text: &str) -> (f64, f64);
    /// devicePixelRatio
    fn device_pixel_ratio(&self) -> f64 {
        2.0
    }
    /// 装的时候系统「减弱动态效果」开着没有（之后变了调 `Shell::set_reduced_motion`）
    fn reduced_motion(&self) -> bool {
        false
    }
}

/// 点到她（渲染器做完像素命中以后交来）
#[derive(Clone, Copy, Debug)]
pub struct ClickSample {
    pub point: [f64; 2],
    pub bounds: [f64; 4],
    pub count: isize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ScrollPhase {
    Unspecified,
    Began,
    Changed,
    Ended,
    Cancelled,
}

#[derive(Clone, Copy, Debug)]
pub enum Input {
    /// 左键按下（Lua 据此开始跟拖动）
    Down,
    /// 原生按下当时的屏幕点和窗内点。Lua 收到通知前，鼠标和面板都可能已移动。
    DownAt { screen: [f64; 2], offset: [f64; 2] },
    /// 单击（按下抬起都在她身上）；y = 离人物框顶多少点
    Click { y: f64 },
    ClickAt { y: f64, sample: ClickSample },
    /// 右键（或 ctrl+单击）；y 同上
    RightClick { y: f64 },
    RightClickAt { y: f64, screen: [f64; 2], control_left: bool },
    /// 滚轮：alt = 按着 ⌥；delta_y 按 DOM 的 deltaY（往下滚为正）
    Wheel { alt: bool, delta_y: f64 },
    Scroll { alt: bool, delta_y: f64, precise: bool, phase: ScrollPhase, at_ms: f64 },
    WheelReset,
}

/// 外壳的产出
#[derive(Clone, Debug)]
pub enum ShellOut {
    /// 发给 Lua 的消息（和网页 window.webkit…postMessage 的一样：bubble、line、settled、pos、tap、engine、walk……）
    Msg(Value),
    /// 引擎这一帧要画什么（交给 FrameEngine）
    Frame(FrameDesc),
    /// 引擎内部事件（cue / loop / complete / walk / cancel），日志用
    Event(Value),
    /// 状态机的几个量变了（给 Lua 缓存：会话轮次、roam 判断闲不闲用）：
    /// `{"type":"state","state","target","stage","sessionTurn","bubble":开着没,"reduceMotion"}`。网页没有这条（Lua 原来是同步读页面），对照时不比
    State(Value),
}

/// 渲染器要画的外壳部分
#[derive(Clone, Debug, PartialEq)]
pub struct View {
    /// 气泡：None = 收着
    pub bubble: Option<BubbleView>,
    /// 角标文字（只在悬停且气泡开着时显示）
    pub badge: Option<String>,
    pub hover: bool,
    pub rain: bool,
    /// 整体透明度和过渡毫秒（fade）；None = 没调过
    pub fade: Option<(f64, f64)>,
    /// 人物和气泡贴窗口左边
    pub side_left: bool,
    /// 缩放 k
    pub zoom: f64,
    /// 舞台宽（1 倍点）
    pub stage_w: f64,
    /// 人物画布相对人物框的平移（1 倍点，(左 − 位)；只在躲边时不为 0）
    pub canvas_dx: f64,
    /// 扶边坐钉住画面中（人物框底边 = 窗口底边 − 下伸·k）
    pub sit_pinned: bool,
    /// 扶边坐的下伸量（1 倍点，钉住时才有，否则 0）：Lua 把窗口往下伸 ceil(下伸·k)，人物框顶不动
    pub sit_ext: f64,
}
#[derive(Clone, Debug, PartialEq)]
pub struct BubbleView {
    /// 页头的时间「12:34」（「夏目 · 」固定）
    pub time: String,
    pub text: String,
    pub w: f64,
    pub h: f64,
}

// ---------------- 内部 ----------------

/// 页面时钟上的任务
#[derive(Clone, Debug)]
pub(crate) enum Task {
    ReactionDone(u64),
    KeyframeStep(u64),
    Back(BackSpec),
    /// 「气泡自动收起」到点：还是那个目标、还是那句话才收（PRO-684）
    BubbleTimeUp { gid: u64, line: String },
    /// 气泡收起以后停够了：回候命（PRO-684）
    AfterBubble(BubbleBack),
    Eye(Eye),
    BlinkCycle,
    Blink,
    Talk(Mouth),
    TalkClose,
    TalkEnd(Option<BackSpec>),
}
/// 停留 / 念完以后回候命
#[derive(Clone, Copy, Debug)]
pub(crate) struct BackSpec {
    pub gid: u64,
    pub inspect: bool,
    pub cause: &'static str,
}
/// 到了带「气泡自动收起」的状态（没听懂、做不到）、气泡开着时记下：气泡收起后过 `after_ms` 回候命（PRO-684）
#[derive(Clone, Copy, Debug)]
pub(crate) struct BubbleBack {
    pub back: BackSpec,
    pub after_ms: f64,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Eye {
    Open,
    Half,
    Closed,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Mouth {
    Closed,
    Half,
    Open,
}
impl Mouth {
    fn as_str(self) -> &'static str {
        match self {
            Mouth::Closed => "closed",
            Mouth::Half => "half",
            Mouth::Open => "open",
        }
    }
}

/// setTimeout 的任务
#[derive(Clone, Copy, Debug)]
enum Macro {
    SayHide,
    Tap(f64, Option<ClickSample>),
    RealHide,
}
struct Timeout {
    id: u64,
    due: f64,
    task: Macro,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Raf {
    Clock,
    Engine,
}

/// 状态机在等哪个驱动做完（JS 的 await this.cur.promise）
#[derive(Clone, Debug)]
pub(crate) struct Await {
    pub epoch: u64,
    pub driver: u64,
    /// Some(目标编号) = 等反应半拍；None = 等一段
    pub reaction_gid: Option<u64>,
    pub seg: Option<Seg>,
}

pub(crate) enum Micro {
    Resume(Await, bool),
    Redraw,
    EngineFlush,
    Ready,
}

/// 驱动（驱动.js 的 反应 / 手臂 / 关键帧）
pub(crate) struct Driver {
    pub kind: &'static str,
    pub offs: Vec<Off>,
    pub done: Option<bool>,
    /// 关键帧：剩下的边（下标）
    pub keyframes: VecDeque<usize>,
    /// 手臂：采样表、毫秒、起点时刻、目标姿势
    pub arm: Option<(arm::ArmPlan, f64, f64, String)>,
}
#[derive(Clone, Copy, Debug)]
pub(crate) enum Off {
    Timer(u64),
    Listener(u64),
}

pub(crate) struct Goal {
    pub id: String,
    pub s: Map<String, Value>,
    pub pose: String,
    /// 这一句回话专用的骨骼姿势，和本次目标一起结束。
    pub reply_pose: Option<String>,
    /// 返场请求（#280，react study 带 again）：进回话姿势时第一次就走它的返场段（shell.json「返场段」），和本次目标一起结束
    pub again: bool,
    pub walk: bool,
    pub automatic: bool,
    pub inspect: bool,
    pub immediate: bool,
    pub cause: String,
    pub reaction: f64,
    pub reaction_done: bool,
    pub gid: u64,
}

#[derive(Default)]
pub(crate) struct Fsm {
    pub state: String,
    pub target: String,
    pub phase: String,
    /// 状态机的表情（None = undefined）
    pub expr: Option<String>,
    pub turn_id: i64,
    pub goal: Option<Goal>,
    pub goal_id: u64,
    pub epoch: u64,
    pub cur: Option<u64>,
    pub cur_seg: Option<Seg>,
    pub running: bool,
    pub history: VecDeque<(f64, String, String)>,
    pub route: Vec<Seg>,
    pub note: String,
    pub awaiting: Option<Await>,
    /// 这一轮语音是按住说话、麦克风真开始收音的（listen_start 的 payload 带 `ear`，PRO-564）：松手的 listen_end 用「等字」姿势。
    /// 下一个别的事件、新的 listen_start 都会清掉
    pub ear_turn: bool,
    /// 在等气泡收起（PRO-684）。换了目标就作废（按 gid 认）
    pub bubble_back: Option<BubbleBack>,
}

pub(crate) struct Body {
    pub pose: String,
    pub arm: Option<ArmPose>,
    pub left: f64,
    pub anchor_x: f64,
}

pub(crate) struct Page {
    pub clock: Clock,
    pub body: Body,
    pub fsm: Fsm,
    pub drivers: HashMap<u64, Driver>,
    pub next_driver: u64,
    // 挂载
    pub eye: Eye,
    pub mouth: Option<Mouth>,
    pub talk: Vec<u64>,
    /// 这段嘴是 mouth 带 ms（按真实声音时长）动的：只有它听 mouth {stop}（#200）
    pub talk_timed: bool,
    pub blink_off: Option<u64>,
    pub expr_override: Option<String>,
    pub override_at: Option<String>,
    pub reduced: bool,
    pub api_ready: bool,
    // 宿主页模板
    cover: Option<String>,
    say_hide: Option<u64>,
    settled: bool,
    sentence: String,
    pos: Option<f64>,
    walking: bool,
    quiet: bool,
    dbl_wait: Option<u64>,
    dbl_last: Option<(f64, Option<ClickSample>)>,
    dbl_ms: f64,
    head_ratio: f64,
    wheel: f64,
    wheel_at: Option<f64>,
    badge: Option<String>,
    hover: bool,
    rain: bool,
    zoom: Option<f64>,
    side_left: bool,
    stage_w: Option<f64>,
    fade: Option<(f64, f64)>,
    // 气泡（含 bubble.js 的念完再收）
    hidden: bool,
    until: f64,
    wanted: bool,
    hide_timer: Option<u64>,
    bubble_time: String,
    bubble_text: String,
    bubble_size: (f64, f64),
    // 宿主
    pub system_reduced: bool,
    pub sit_pinned: bool,
    // 调度
    time: f64,
    timeouts: Vec<Timeout>,
    tseq: u64,
    raf: Vec<(u64, Raf)>,
    raf_seq: u64,
    engine_raf: Option<u64>,
    redraw_pending: bool,
    flush_pending: bool,
}

pub(crate) struct Cx {
    pub cfg: Rc<ShellConfig>,
    page: RefCell<Page>,
    engine: RefCell<Option<HostEngine>>,
    env: RefCell<Box<dyn ShellEnv>>,
    out: RefCell<Vec<ShellOut>>,
    micro: RefCell<VecDeque<Micro>>,
    last_state: RefCell<Option<Value>>,
}

/// 宿主外壳
pub struct Shell {
    cx: Rc<Cx>,
}

/// JS 的 Number(v)
pub(crate) fn js_num(v: Option<&Value>) -> f64 {
    match v {
        None => f64::NAN,
        Some(Value::Null) => 0.0,
        Some(Value::Bool(b)) => *b as u8 as f64,
        Some(Value::Number(n)) => n.as_f64().unwrap_or(f64::NAN),
        Some(Value::String(s)) => {
            let t = s.trim();
            if t.is_empty() { 0.0 } else { t.parse().unwrap_or(f64::NAN) }
        }
        Some(Value::Array(a)) if a.is_empty() => 0.0,
        Some(Value::Array(a)) if a.len() == 1 => js_num(a.first()),
        Some(_) => f64::NAN,
    }
}
/// `x || d`（x 是数）
fn or_num(x: f64, d: f64) -> f64 {
    if x == 0.0 || x.is_nan() { d } else { x }
}
/// Math.round
pub(crate) fn js_round(x: f64) -> f64 {
    (x + 0.5).floor()
}
/// 数 → JS 字符串（String(n)）
fn num_str(x: f64) -> String {
    crate::pack::js_to_string(&json!(x))
}
/// `(+x).toFixed(3)` 再转回数
fn fixed3(x: f64) -> f64 {
    format!("{x:.3}").parse().unwrap_or(x)
}
fn truthy(v: Option<&Value>) -> bool {
    crate::face::truthy(v)
}
/// JS `v || null` 取字符串（非空字符串原样，其他真值转字符串）
/// mouth 的 ms 最多认 60 秒（一句台词没这么长；防一个离谱的数排出几十万个任务）
const MOUTH_MS_MAX: f64 = 60_000.0;

fn text_or_none(v: Option<&Value>) -> Option<String> {
    if !truthy(v) {
        return None;
    }
    Some(match v {
        Some(Value::String(s)) => s.clone(),
        Some(x) => crate::pack::js_to_string(x),
        None => return None,
    })
}

impl Cx {
    pub(crate) fn p(&self) -> RefMut<'_, Page> {
        self.page.borrow_mut()
    }
    pub(crate) fn emit(&self, m: Value) {
        self.out.borrow_mut().push(ShellOut::Msg(m));
    }
    pub(crate) fn micro_push(&self, m: Micro) {
        self.micro(m);
    }
    fn micro(&self, m: Micro) {
        self.micro.borrow_mut().push_back(m);
    }
    fn has_engine(&self) -> bool {
        self.engine.borrow().is_some()
    }

    // ---------------- 页面时钟 ----------------
    pub(crate) fn after(&self, ms: f64, task: Task) -> u64 {
        self.p().clock.after(ms, task)
    }
    /// 推进(ms)
    fn advance(&self, ms: f64) {
        let mut left = ms;
        while left > 1e-9 {
            let (batch, d) = {
                let mut p = self.p();
                let d = left.min(p.clock.step);
                p.prune_drivers();
                (p.clock.take_due(d), d)
            };
            left -= d;
            for (due, task) in batch {
                self.p().clock.base = Some(due);
                self.run_task(task);
                self.p().clock.base = None;
            }
            let (ls, t) = {
                let p = self.p();
                (p.clock.listeners.clone(), p.clock.t)
            };
            for id in ls {
                self.arm_frame(id, t);
            }
        }
    }
    fn run_task(&self, task: Task) {
        match task {
            Task::ReactionDone(d) => self.driver_end(d, true),
            Task::KeyframeStep(d) => self.keyframe_step(d),
            Task::Back(b) => self.back(b),
            Task::BubbleTimeUp { gid, line } => {
                let same = {
                    let p = self.p();
                    p.fsm.goal_id == gid && p.sentence == line
                };
                if same {
                    self.say_box("");
                }
            }
            Task::AfterBubble(b) => {
                // 目标换过了就作废（不能盖掉新目标自己记的那份）
                let (current, open) = {
                    let p = self.p();
                    (p.fsm.goal_id == b.back.gid, !p.hidden)
                };
                if current && open {
                    // 这半秒里又冒出一句话：等它也收起
                    self.p().fsm.bubble_back = Some(b);
                } else if current {
                    self.back(b.back);
                }
            }
            Task::Eye(e) => self.eye_phase(e),
            Task::BlinkCycle => {
                self.blink();
                let r = self.env.borrow_mut().page_random();
                if r < 0.14 {
                    self.after(350.0, Task::Blink);
                }
                self.schedule_blink();
            }
            Task::Blink => self.blink(),
            Task::Talk(m) => {
                self.p().mouth = Some(m);
                self.show();
            }
            Task::TalkClose => {
                self.p().mouth = Some(Mouth::Closed);
                self.show();
            }
            Task::TalkEnd(done) => {
                self.cancel_talk();
                if let Some(b) = done {
                    self.back(b);
                }
            }
        }
    }

    // ---------------- 挂载（旧甲不画了，只留状态） ----------------
    /// show()：表情覆盖过期就清掉，然后报告快照
    pub(crate) fn show(&self) {
        {
            let mut p = self.p();
            if p.expr_override.is_some() && p.override_active().is_none() {
                p.expr_override = None;
                p.override_at = None;
            }
        }
        self.report();
    }
    fn eye_phase(&self, e: Eye) {
        self.p().eye = e;
        self.show();
    }
    fn blink(&self) {
        self.eye_phase(Eye::Half);
        self.after(65.0, Task::Eye(Eye::Closed));
        self.after(150.0, Task::Eye(Eye::Half));
        self.after(210.0, Task::Eye(Eye::Open));
    }
    /// 排眨眼()：3–6 秒后眨一次，14% 接着再眨
    fn schedule_blink(&self) {
        let off = self.p().blink_off.take();
        if let Some(id) = off {
            self.p().clock.cancel(id);
        }
        let r = self.env.borrow_mut().page_random();
        let id = self.after(3000.0 + r * 3000.0, Task::BlinkCycle);
        self.p().blink_off = Some(id);
    }
    pub(crate) fn cancel_talk(&self) {
        {
            let mut p = self.p();
            for id in std::mem::take(&mut p.talk) {
                p.clock.cancel(id);
            }
            p.mouth = None;
            p.talk_timed = false;
        }
        self.show();
    }
    /// mouth 带 ms（#200）：Lua 拿到播放器报回的真实声音时长时用。照逐字的节奏（标点闭嘴）动，
    /// 节奏按声音长短放慢或加快一点（0.6–1.6 倍）；字念完了声音还没完就从头再来一遍，声音先完就截住——到 ms 正好停。
    /// 台词是中文、声音是日语，长短对不上是常事，所以不硬拉伸。
    /// 收尾贴着 ms（#213 Mac 实测短句早停 559 / 385 ms）：
    /// - 标点闭嘴只随节奏变快、不随它放慢（最多 260 ms），不然短句一个「。」就合上 416 ms；
    /// - 快到 ms 时，闭上以后再张不开（剩下不到 MIN_OPEN）的标点跳过不闭；张开不到 MIN_OPEN 的字不张（看不见，只闪一下）；
    /// - 最后一次开口一直张到 ms，由 TalkEnd 合上。
    pub(crate) fn speak_timed(&self, text: &str, ms: f64) {
        const MIN_OPEN: f64 = 60.0;
        self.cancel_talk();
        let ms = ms.min(MOUTH_MS_MAX);
        let chars: Vec<char> = text.chars().collect();
        let mark = |ch: char| "，。！？、；：…".contains(ch);
        let natural: f64 = chars.iter().map(|&c| if mark(c) { 260.0 } else { 145.0 }).sum();
        if chars.is_empty() || !(natural > 0.0) {
            return;
        }
        let k = (ms / natural).clamp(0.6, 1.6);
        let pause = 260.0 * k.min(1.0);
        // 全是标点的台词没有能张嘴的字：标点照常闭嘴往前走，不跳（跳了会原地打转）
        let has_word = chars.iter().any(|&c| !mark(c));
        let (mut time, mut n) = (0.0, 0usize);
        let mut ids = vec![];
        let mut opens: Vec<f64> = vec![];
        while time < ms {
            let i = n % chars.len();
            let ch = chars[i];
            n += 1;
            if mark(ch) {
                if has_word && time + pause + MIN_OPEN > ms {
                    continue;
                }
                ids.push(self.after(time, Task::Talk(Mouth::Closed)));
                time += pause;
            } else {
                if !opens.is_empty() && ms - time < MIN_OPEN {
                    break;
                }
                ids.push(self.after(time, Task::Talk(if i % 3 == 0 { Mouth::Open } else { Mouth::Half })));
                opens.push(time);
                time += 145.0 * k;
            }
        }
        // 每次开口 95k 后合上；最后一次不合，张到 ms
        if let Some((_, rest)) = opens.split_last() {
            for &t in rest {
                ids.push(self.after(t + 95.0 * k, Task::TalkClose));
            }
        }
        ids.push(self.after(ms, Task::TalkEnd(None)));
        let mut p = self.p();
        p.talk.extend(ids);
        p.talk_timed = true;
    }
    /// speak(t, done)：逐字动嘴，标点闭嘴
    pub(crate) fn speak(&self, text: &str, done: Option<BackSpec>) {
        self.cancel_talk();
        let mut time = 0.0;
        let mut ids = vec![];
        for (n, ch) in text.chars().enumerate() {
            let mark = "，。！？、；：…".contains(ch);
            let m = if mark {
                Mouth::Closed
            } else if n % 3 == 0 {
                Mouth::Open
            } else {
                Mouth::Half
            };
            ids.push(self.after(time, Task::Talk(m)));
            if !mark {
                ids.push(self.after(time + 95.0, Task::TalkClose));
            }
            time += if mark { 260.0 } else { 145.0 };
        }
        ids.push(self.after(time + 120.0, Task::TalkEnd(done)));
        self.p().talk.extend(ids);
    }
    /// api.表情(名)
    fn set_override(&self, name: Option<String>) -> bool {
        if let Some(n) = &name {
            if !self.cfg.expressions.contains(n) {
                return false;
            }
        }
        {
            let mut p = self.p();
            p.override_at = name.as_ref().map(|_| p.fsm.target.clone());
            p.expr_override = name;
        }
        self.show();
        true
    }
    /// api.减少动态(v)
    fn set_page_reduced(&self, v: bool) {
        self.p().reduced = v;
        if v {
            self.request("wait", fsm::Opts { inspect: true, immediate: true, cause: "减少动态效果".into(), ..Default::default() });
        }
        self.show();
    }

    // ---------------- 宿主页：报告、镜头 ----------------
    /// 报告(s)：稳了（wait / idle / study、稳态、没气泡）且之前没稳时报 settled；然后 镜头。
    /// study（#171 专注陪伴）一停就是 25 分钟：不算稳的话 Lua 收不到 settled，开始专注那句话浮到最前面以后一直不退回桌面层
    pub(crate) fn report(&self) {
        let stable_now = {
            let mut p = self.p();
            let stable = (p.fsm.state == "wait" || p.fsm.state == "idle" || p.fsm.state == "study" || p.fsm.state == "tea") && p.fsm.phase == "稳态" && p.hidden;
            let was = p.settled;
            p.settled = stable;
            stable && !was
        };
        if stable_now {
            self.emit(json!({"type": "settled"}));
        }
        self.camera();
    }
    /// 镜头：装了引擎时先告诉引擎状态变了，引擎空着才走页面原来的镜头（host-adapter.js）
    fn camera(&self) {
        if self.has_engine() {
            let snap = self.engine_snapshot();
            if let Some(e) = self.engine.borrow_mut().as_mut() {
                e.state_change_deferred(&snap);
            }
            self.engine_after();
            let busy = self.engine.borrow().as_ref().map(|e| e.busy() != Activity::Idle).unwrap_or(false);
            if busy {
                return;
            }
        }
        self.camera_orig();
    }
    fn camera_orig(&self) {
        let msgs = {
            let mut p = self.p();
            if !p.api_ready {
                return;
            }
            let mut msgs = vec![];
            if p.pos != Some(p.body.left) {
                p.pos = Some(p.body.left);
                msgs.push(json!({"type": "pos", "x": p.body.left}));
            }
            let walking = p.fsm.state.starts_with("walk_");
            if walking != p.walking {
                p.walking = walking;
                msgs.push(json!({"type": "walk", "state": if walking { "start" } else { "stop" }, "x": p.pos}));
            }
            msgs
        };
        for m in msgs {
            self.emit(m);
        }
    }
    /// 交给引擎的快照（宿主.快照() 里引擎读的那几项；#102 前是下面整张页面快照）
    pub(crate) fn engine_snapshot(&self) -> crate::play::host::Snapshot {
        use crate::play::host::{Eye as EngineEye, Mouth as EngineMouth, Snapshot};
        let p = self.page.borrow();
        let f = &p.fsm;
        Snapshot {
            state: Some(f.state.clone()),
            stage: Some(f.phase.clone()).filter(|x| !x.is_empty()),
            target: Some(f.target.clone()),
            quiet: p.quiet,
            expression: Some(p.current_expr()).filter(|x| !x.is_empty()),
            expression_override: p.override_active().is_some_and(|x| !x.is_empty()),
            // 页面快照保留图名，引擎用眼相枚举选择当前素材包的眨眼图。
            eye: match p.eye {
                Eye::Open => None,
                Eye::Half => Some(EngineEye::Half),
                Eye::Closed => Some(EngineEye::Closed),
            },
            mouth: p.mouth.map(|m| match m {
                Mouth::Closed => EngineMouth::Closed,
                Mouth::Half => EngineMouth::Half,
                Mouth::Open => EngineMouth::Open,
            }),
        }
    }
    /// 页面快照 + 静（api.快照()；探针、回归日志用）
    pub(crate) fn host_snapshot(&self) -> Map<String, Value> {
        let p = self.page.borrow();
        let mut s = p.snapshot(&self.cfg);
        s.insert("still".into(), json!(p.quiet));
        s
    }
    /// 放到(x, 宽)
    fn place_at(&self, x: f64, w: f64) {
        let moved = {
            let mut p = self.p();
            let bw = self.cfg.layout.box_w;
            let d = crate::jsmath::max(0.0, crate::jsmath::min(w - bw, x)) - p.body.left;
            if d == 0.0 || d.is_nan() {
                false
            } else {
                p.body.left += d;
                p.body.anchor_x += d;
                true
            }
        };
        if moved {
            self.show();
        }
    }

    // ---------------- 引擎 ----------------
    /// 引擎调完：有排着的微任务就排一次 flush；按要不要下一帧登记 / 撤销它的 requestAnimationFrame
    fn engine_after(&self) {
        let (micro, want) = match self.engine.borrow().as_ref() {
            Some(e) => (!e.state.microtasks.is_empty(), e.mount.frame_requested),
            None => return,
        };
        let mut p = self.p();
        if micro && !p.flush_pending {
            p.flush_pending = true;
            drop(p);
            self.micro(Micro::EngineFlush);
            p = self.p();
        }
        if want && p.engine_raf.is_none() {
            p.raf_seq += 1;
            let id = p.raf_seq;
            p.raf.push((id, Raf::Engine));
            p.engine_raf = Some(id);
        } else if !want && p.engine_raf.is_some() {
            let id = p.engine_raf.take();
            p.raf.retain(|x| Some(x.0) != id);
        }
    }
    fn engine_command(&self, name: &str, arg: &Value) -> Value {
        let a = arg.as_object().cloned().unwrap_or_default();
        let r = match self.engine.borrow_mut().as_mut() {
            Some(e) => e.command_deferred(name, &a),
            None => return Value::Null,
        };
        self.engine_after();
        r
    }

    // ---------------- 调度 ----------------
    fn checkpoint(&self) {
        self.drain_micro();
        let st = {
            let p = self.page.borrow();
            json!({"type": "state", "state": p.fsm.state, "target": p.fsm.target, "stage": p.fsm.phase, "sessionTurn": p.fsm.turn_id, "bubble": !p.hidden, "reduceMotion": p.system_reduced})
        };
        let mut last = self.last_state.borrow_mut();
        if last.as_ref() != Some(&st) {
            *last = Some(st.clone());
            self.out.borrow_mut().push(ShellOut::State(st));
        }
    }
    fn drain_micro(&self) {
        loop {
            let m = self.micro.borrow_mut().pop_front();
            let Some(m) = m else { break };
            match m {
                Micro::Resume(a, ok) => self.resume(a, ok),
                Micro::Redraw => {
                    self.p().redraw_pending = false;
                    if let Some(e) = self.engine.borrow_mut().as_mut() {
                        e.redraw();
                    }
                    self.engine_after();
                }
                Micro::EngineFlush => {
                    self.p().flush_pending = false;
                    if let Some(e) = self.engine.borrow_mut().as_mut() {
                        e.flush();
                    }
                    self.engine_after();
                }
                Micro::Ready => {
                    let l = &self.cfg.layout;
                    self.emit(json!({"type": "ready", "box": {"w": l.box_w, "h": l.box_h}, "gap": l.gap}));
                }
            }
        }
    }
    fn set_timeout(&self, ms: f64, task: Macro) -> u64 {
        let d = if ms.is_finite() { ms.trunc().max(0.0) } else { 0.0 };
        let mut p = self.p();
        p.tseq += 1;
        let id = p.tseq;
        let due = p.time + d;
        p.timeouts.push(Timeout { id, due, task });
        id
    }
    fn clear_timeout(&self, id: Option<u64>) {
        if let Some(id) = id {
            self.p().timeouts.retain(|t| t.id != id);
        }
    }
    fn run_macro(&self, t: Macro) {
        match t {
            Macro::SayHide => {
                self.p().cover = None;
                self.say_box("");
            }
            Macro::Tap(y, sample) => {
                let mut p = self.p();
                p.dbl_wait = None;
                p.dbl_last = None;
                drop(p);
                self.single_tap(y, sample);
            }
            Macro::RealHide => self.real_hide(),
        }
    }
    /// 页面时钟的 requestAnimationFrame 回调
    fn clock_raf(&self, now: f64) {
        let adv = {
            let p = self.p();
            p.clock.last.map(|l| crate::jsmath::min(100.0, now - l))
        };
        if let Some(ms) = adv {
            self.advance(ms);
        }
        let mut p = self.p();
        p.clock.last = Some(now);
        p.raf_seq += 1;
        let id = p.raf_seq;
        p.raf.push((id, Raf::Clock));
    }

    // ---------------- 回话框 + 念完再收 ----------------
    /// 回话框(t)
    pub(crate) fn say_box(&self, t: &str) {
        let mut t = t.to_string();
        let (new, hide) = {
            let p = self.p();
            if p.quiet {
                t.clear();
            }
            if !t.is_empty() {
                if let Some(c) = &p.cover {
                    t = c.clone();
                }
            }
            let st = p.say_hide;
            drop(p);
            self.clear_timeout(st);
            let mut p = self.p();
            if t.is_empty() {
                p.cover = None;
                p.sentence.clear();
                (false, true)
            } else {
                (p.hidden || p.sentence != t, false)
            }
        };
        if hide {
            self.set_hidden(true);
            self.emit(json!({"type": "bubble", "w": 0, "h": 0}));
            return;
        }
        if new {
            let (h, m) = self.env.borrow_mut().local_hm();
            let mut p = self.p();
            p.bubble_time = format!("{h:02}:{m:02}");
            p.bubble_text = t.clone();
            p.sentence = t.clone();
        }
        self.set_hidden(false);
        let text = self.p().bubble_text.clone();
        let (w, h) = self.env.borrow_mut().measure_bubble(&text);
        self.p().bubble_size = (w, h);
        self.emit(json!({"type": "bubble", "w": w.ceil() as i64, "h": h.ceil() as i64}));
        if new {
            self.emit(json!({"type": "line", "text": t}));
        }
    }
    /// 泡.hidden = v（bubble.js 拦着：还在念时先不收，到点再看）
    fn set_hidden(&self, v: bool) {
        let wall = self.env.borrow_mut().wall();
        let (holding, timer, until) = {
            let p = self.p();
            (v && wall < p.until, p.hide_timer, p.until)
        };
        if holding {
            self.p().wanted = true;
            self.clear_timeout(timer);
            let wall2 = self.env.borrow_mut().wall();
            let id = self.set_timeout(until - wall2, Macro::RealHide);
            self.p().hide_timer = Some(id);
            return;
        }
        {
            let mut p = self.p();
            if !v {
                p.wanted = false;
            }
            p.hidden = v;
        }
        if v {
            self.bubble_closed();
        }
    }
    fn real_hide(&self) {
        {
            let mut p = self.p();
            p.hide_timer = None;
            if !p.wanted {
                return;
            }
            p.wanted = false;
            p.hidden = true;
        }
        self.emit(json!({"type": "bubble", "w": 0, "h": 0}));
        self.bubble_closed();
    }
    /// 到了带「气泡自动收起」的状态、气泡开着：按字数定时收（到达时起算），收起后回候命（PRO-684）。
    /// 念出声的、选项小卡留着气泡的（holdBubble）到点也先不收，等放开；别处提前收的（clearBubble）一样接着回候命
    pub(crate) fn wait_bubble(&self, back: BackSpec, rule: &Map<String, Value>) {
        let n = |k: &str| rule.get(k).and_then(Value::as_f64).unwrap_or(0.0);
        let line = {
            let mut p = self.p();
            p.fsm.bubble_back = Some(BubbleBack { back, after_ms: n("afterCollapseMs") });
            p.sentence.clone()
        };
        // 空的 = 已经叫收、只是还被留着：不用再定时
        if line.is_empty() {
            return;
        }
        let extra = crate::jsmath::max(0.0, line.chars().count() as f64 - n("startChars"));
        let ms = crate::jsmath::min(n("maxMs"), n("minMs") + extra * n("msPerExtraChar"));
        self.after(ms, Task::BubbleTimeUp { gid: back.gid, line });
    }
    /// 气泡真的收起来了
    fn bubble_closed(&self) {
        let waiting = {
            let mut p = self.p();
            let gid = p.fsm.goal_id;
            p.fsm.bubble_back.take().filter(|b| b.back.gid == gid)
        };
        if let Some(b) = waiting {
            self.after(b.after_ms, Task::AfterBubble(b));
        }
    }
    fn hold_bubble(&self, arg: &Value) {
        let ms = crate::jsmath::max(0.0, or_num(js_num(arg.get("ms")), 0.0));
        let wall = self.env.borrow_mut().wall();
        let (wanted, timer, until) = {
            let mut p = self.p();
            p.until = crate::jsmath::max(p.until, wall + ms);
            (p.wanted, p.hide_timer, p.until)
        };
        if wanted {
            self.clear_timeout(timer);
            let wall2 = self.env.borrow_mut().wall();
            let id = self.set_timeout(until - wall2, Macro::RealHide);
            self.p().hide_timer = Some(id);
        }
    }
    fn release_bubble(&self) {
        let (wanted, timer) = {
            let mut p = self.p();
            p.until = 0.0;
            (p.wanted, p.hide_timer)
        };
        if wanted {
            self.clear_timeout(timer);
            self.real_hide();
        }
    }

    // ---------------- window.natsume.* ----------------
    fn page_command(&self, name: &str, o: &Value) -> Value {
        match name {
            "react" => {
                let k = o.get("kind").and_then(|x| x.as_str()).unwrap_or("");
                self.p().quiet = k == "listen" && truthy(o.get("quiet"));
                match k {
                    "listen" => {
                        self.p().cover = text_or_none(o.get("text"));
                        self.dispatch("listen_start", None);
                    }
                    "cancel" => {
                        self.p().cover = None;
                        self.dispatch("cancel", None);
                    }
                    "idle" => {
                        self.dispatch("idle_chin", None);
                    }
                    // coffee（咖啡待机，咖啡托盘姿势）：宿主页本来不认，由宿主适配.js（现 compare/reference-page/）补上（11-12 美术资源盘点），这里照做
                    "success" | "failure" | "touch" | "praise" | "unclear" | "coffee" => {
                        self.p().cover = text_or_none(o.get("text"));
                        let reply_pose = o.get("pose").and_then(Value::as_str).map(str::to_owned);
                        self.request(k, fsm::Opts { inspect: true, reply_pose, ..Default::default() });
                    }
                    // study（专注陪伴，#171 第 4 组）：一直停在外壳.json 里这个状态的「回话姿势」（0.3.17 起是专注陪伴，#236），没有停留毫秒，
                    // 直到别的反应、被叫、cancel 换掉它。Lua 带 feedback hourglass（只在旧包）时引擎先播完翻沙漏（捧沙漏计时）再进姿势；
                    // react 带 pose 时引擎不播 feedback，所以姿势名在这里从配置补上、不让 Lua 传。包里没有这个姿势时引擎按状态的「姿势」（候命）摆。
                    // again（#280，美术 0.3.18）：返场——这一轮专注已经进过（被叫、点她后回来，重载后接着专注），进专注陪伴走外壳.json「返场段」
                    // （从候命直接拿起写字板和在漏的沙漏，不重翻）；不带 = 第一次进，走进入段。包里没有返场段时照旧走进入段
                    "study" => {
                        self.p().cover = None;
                        let reply_pose = o
                            .get("pose")
                            .and_then(Value::as_str)
                            .or_else(|| self.cfg.state("study").and_then(|s| s.get("replyPose")).and_then(Value::as_str))
                            .map(str::to_owned);
                        let again = truthy(o.get("again"));
                        self.request("study", fsm::Opts { inspect: true, reply_pose, again, ..Default::default() });
                    }
                    // tea（一起喝茶，PRO-635，美术 0.3.23 递茶）：一直停在外壳.json 里这个状态的「回话姿势」（递茶），没有停留毫秒，
                    // 到 Lua 收（react cancel：播递茶退出；碰杯是先发 gesture 碰杯、再 react cancel，同专注完成）、被叫、被拎起换掉它。
                    // 不带 again：没有返场段。包里没有递茶姿势时引擎按状态的「姿势」（候命）摆，Lua 那边先看包里有没有再发
                    "tea" => {
                        self.p().cover = None;
                        let reply_pose = o
                            .get("pose")
                            .and_then(Value::as_str)
                            .or_else(|| self.cfg.state("tea").and_then(|s| s.get("replyPose")).and_then(Value::as_str))
                            .map(str::to_owned);
                        self.request("tea", fsm::Opts { inspect: true, reply_pose, ..Default::default() });
                    }
                    _ => {}
                }
            }
            "turn" => {
                self.p().quiet = false;
                let ev = match o.get("event") {
                    None => "undefined".to_string(),
                    Some(Value::String(s)) => s.clone(),
                    Some(x) => crate::pack::js_to_string(x),
                };
                if ev == "listen_start" {
                    self.p().cover = None;
                }
                let payload = if truthy(o.get("payload")) || o.get("payload").is_some_and(|p| p.is_object()) { o.get("payload").cloned().unwrap_or(json!({})) } else { json!({}) };
                self.dispatch(&ev, Some(&payload));
            }
            "say" => {
                if !truthy(o.get("text")) {
                    return Value::Null;
                }
                let t = text_or_none(o.get("text")).unwrap_or_default();
                {
                    let mut p = self.p();
                    p.quiet = false;
                    p.cover = Some(t.clone());
                }
                self.say_box(&t);
                let hold = match o.get("hold") {
                    None | Some(Value::Null) => 3000.0,
                    x => js_num(x),
                };
                let id = self.set_timeout(hold, Macro::SayHide);
                self.p().say_hide = Some(id);
            }
            // {text}：按字数动嘴；{text, ms}：按真实声音时长动到 ms（#200）；{stop}：停掉按时长动的那段（声音停了、被顶掉）。
            // 旧渲染器只看 text：多出来的 ms 不认、{stop} 没有 text 什么都不做，新 Lua 配旧渲染器照旧按字数动
            "mouth" => {
                if truthy(o.get("stop")) {
                    if self.p().talk_timed {
                        self.cancel_talk();
                    }
                } else if let Some(t) = text_or_none(o.get("text")) {
                    let ms = js_num(o.get("ms"));
                    if ms.is_finite() && ms > 0.0 {
                        self.speak_timed(&t, ms);
                    } else {
                        self.speak(&t, None);
                    }
                }
            }
            "face" => {
                let e = text_or_none(o.get("expr"));
                self.set_override(e);
            }
            "setDouble" => {
                let ms = js_num(o.get("ms"));
                if (100.0..=3000.0).contains(&ms) {
                    self.p().dbl_ms = ms;
                }
                let ratio = js_num(o.get("headRatio"));
                if (0.0..=1.0).contains(&ratio) {
                    self.p().head_ratio = ratio;
                }
            }
            "setBadge" => {
                let n = or_num(js_num(o.get("n")), 0.0);
                self.p().badge = if n == 0.0 {
                    None
                } else if n < 0.0 {
                    Some("•".into())
                } else if n > 99.0 {
                    Some("99+".into())
                } else {
                    Some(num_str(n))
                };
            }
            "setHover" => self.p().hover = truthy(o.get("on")),
            "setWeather" => self.p().rain = o.get("kind").and_then(|x| x.as_str()) == Some("rain"),
            "setScale" => {
                let k = or_num(js_num(o.get("k")), 1.0);
                let changed = {
                    let mut p = self.p();
                    let c = p.zoom.map(num_str) != Some(num_str(k));
                    p.zoom = Some(k);
                    c
                };
                if changed {
                    self.observe_cam();
                }
            }
            "world" => {
                let w = crate::jsmath::max(self.cfg.layout.box_w, or_num(js_num(o.get("w")), self.cfg.layout.box_w));
                self.p().stage_w = Some(w);
                if o.get("x").is_some_and(|x| !x.is_null()) {
                    self.place_at(js_num(o.get("x")), w);
                }
            }
            "place" => {
                if o.get("x").is_some_and(|x| !x.is_null()) {
                    let w = self.p().stage_offset();
                    self.place_at(js_num(o.get("x")), w);
                }
            }
            "side" => {
                let l = truthy(o.get("left"));
                let changed = {
                    let mut p = self.p();
                    let c = p.side_left != l;
                    p.side_left = l;
                    c
                };
                if changed {
                    self.observe_cam();
                }
            }
            "fade" => {
                let ms = or_num(js_num(o.get("ms")), 120.0);
                let to = match o.get("to") {
                    None | Some(Value::Null) => 1.0,
                    x => js_num(x),
                };
                self.p().fade = Some((to, ms));
            }
            "snapshot" => return Value::Object(self.page.borrow().snapshot(&self.cfg)),
            "holdBubble" => self.hold_bubble(o),
            "releaseBubble" => self.release_bubble(),
            "clearBubble" => self.say_box(""),
            _ => {}
        }
        Value::Null
    }
    /// 镜（人物框）的样式 / 类变了：装了引擎时它的 MutationObserver 在微任务里让引擎重画
    fn observe_cam(&self) {
        if !self.has_engine() {
            return;
        }
        let mut p = self.p();
        if !p.redraw_pending {
            p.redraw_pending = true;
            drop(p);
            self.micro(Micro::Redraw);
        }
    }
    fn input(&self, ev: Input) {
        let h = self.cfg.layout.box_h * self.p().zoom.unwrap_or(1.0);
        match ev {
            Input::Down => self.emit(json!({"type": "down"})),
            Input::DownAt { screen, offset } => self.emit(json!({"type": "down", "screen": screen, "offset": offset})),
            Input::Click { y } => self.click(y, h, None),
            Input::ClickAt { y, sample } => self.click(y, h, Some(sample)),
            Input::RightClick { y } => {
                let r = if h != 0.0 { fixed3((y - 0.0) / h) } else { 0.0 };
                self.emit(json!({"type": "rightClick", "y": r}));
            }
            Input::RightClickAt { y, screen, control_left } => {
                let r = if h != 0.0 { fixed3(y / h) } else { 0.0 };
                self.emit(json!({"type": "rightClick", "y": r, "screen": screen,
                    "button": if control_left { "left" } else { "right" }}));
            }
            Input::Wheel { alt, delta_y } => {
                if !alt {
                    return;
                }
                let step = {
                    let mut p = self.p();
                    p.wheel += delta_y;
                    if p.wheel.abs() >= 40.0 {
                        let s = if p.wheel < 0.0 { 1 } else { -1 };
                        p.wheel = 0.0;
                        Some(s)
                    } else {
                        None
                    }
                };
                if let Some(s) = step {
                    self.emit(json!({"type": "scale", "step": s}));
                }
            }
            Input::WheelReset => {
                let mut p = self.p();
                p.wheel = 0.0;
                p.wheel_at = None;
            }
            Input::Scroll { alt, delta_y, precise, phase, at_ms } => {
                let mut p = self.p();
                let idle = phase == ScrollPhase::Unspecified && p.wheel_at.is_some_and(|at| at_ms - at >= 200.0);
                if !alt || !precise || idle || matches!(phase, ScrollPhase::Began | ScrollPhase::Cancelled) {
                    p.wheel = 0.0;
                }
                let step = if !alt || phase == ScrollPhase::Cancelled || !delta_y.is_finite() {
                    None
                } else if !precise {
                    (delta_y != 0.0).then_some(if delta_y < 0.0 { 1 } else { -1 })
                } else {
                    p.wheel += delta_y;
                    if p.wheel.abs() >= 40.0 {
                        let step = if p.wheel < 0.0 { 1 } else { -1 };
                        p.wheel = 0.0;
                        Some(step)
                    } else { None }
                };
                if matches!(phase, ScrollPhase::Ended | ScrollPhase::Cancelled) {
                    p.wheel = 0.0;
                }
                p.wheel_at = (alt && precise).then_some(at_ms);
                drop(p);
                if let Some(s) = step { self.emit(json!({"type": "scale", "step": s})); }
            }
        }
    }

    fn single_tap(&self, ratio: f64, sample: Option<ClickSample>) {
        let mut msg = json!({"type": "tap", "y": fixed3(ratio)});
        if let Some(sample) = sample { msg["screen"] = json!(sample.point); }
        self.emit(msg);
    }

    fn click(&self, y: f64, h: f64, sample: Option<ClickSample>) {
        let ratio = if h != 0.0 { crate::jsmath::max(0.0, crate::jsmath::min(1.0, y / h)) } else { 0.0 };
        let (wait, last, ms, head) = {
            let mut p = self.p();
            (p.dbl_wait.take(), p.dbl_last.take(), p.dbl_ms, p.head_ratio)
        };
        let hand = sample.is_some_and(|s| {
            let k = self.p().zoom.unwrap_or(1.0);
            let pinned = self.p().sit_pinned;
            pinned && self.engine_command("seatTap", &json!({
                "x": (s.point[0] - s.bounds[0]) / k, "y": (s.point[1] - s.bounds[1]) / k
            })) == json!(true)
        });
        if let Some(id) = wait {
            self.clear_timeout(Some(id));
            if let Some((previous, position)) = last {
                let same = match (position, sample) {
                    (Some(a), Some(b)) => b.count >= 2 && (previous >= head) == (ratio >= head)
                        && a.bounds == b.bounds
                        && (a.point[0] - b.point[0]).hypot(a.point[1] - b.point[1]) <= 6.0,
                    (None, None) => true,
                    _ => false,
                };
                if same && !hand {
                    self.emit(json!({"type": "doubleTap"}));
                    return;
                }
                self.single_tap(previous, position);
            }
        }
        if hand { return; }
        let id = self.set_timeout(ms, Macro::Tap(ratio, sample));
        let mut p = self.p();
        p.dbl_wait = Some(id);
        p.dbl_last = Some((ratio, sample));
    }
}

impl Page {
    /// 覆盖中()
    pub(crate) fn override_active(&self) -> Option<&String> {
        match (&self.expr_override, &self.override_at) {
            (Some(n), Some(at)) if *at == self.fsm.target => Some(n),
            _ => None,
        }
    }
    fn current_expr(&self) -> String {
        if let Some(o) = self.override_active() {
            return o.clone();
        }
        self.fsm.expr.clone().filter(|x| !x.is_empty()).unwrap_or_else(|| "normal".into())
    }
    /// api.快照()
    pub(crate) fn snapshot(&self, cfg: &ShellConfig) -> Map<String, Value> {
        let f = &self.fsm;
        let mut s = Map::new();
        s.insert("state".into(), json!(f.state));
        s.insert("target".into(), json!(f.target));
        s.insert("stage".into(), json!(f.phase));
        let seg = f.cur.and_then(|c| self.drivers.get(&c)).map(|d| d.kind).unwrap_or("");
        s.insert("segment".into(), json!(seg));
        s.insert("currentPose".into(), json!(self.body.pose));
        s.insert("frame".into(), json!(cfg.stand));
        s.insert("facing".into(), json!(cfg.facing));
        s.insert("mirrored".into(), json!(false));
        if let Some(l) = &cfg.load_foot {
            s.insert("supportFoot".into(), l.clone());
        }
        s.insert("groundWorld".into(), json!({}));
        s.insert("rootX".into(), json!(self.body.left));
        s.insert("anchorX".into(), json!(self.body.anchor_x));
        s.insert("stepPhase".into(), Value::Null);
        s.insert("sessionTurn".into(), json!(f.turn_id));
        s.insert("actionEpoch".into(), json!(f.epoch));
        s.insert("route".into(), Value::Array(f.route.iter().map(|x| json!(fsm::seg_name(cfg, x))).collect()));
        s.insert("note".into(), json!(f.note));
        s.insert("time".into(), json!(self.clock.t));
        let start = f.history.len().saturating_sub(10);
        s.insert("history".into(), Value::Array(f.history.iter().skip(start).map(|(t, e, r)| json!({"time": t, "events": e, "description": r})).collect()));
        s.insert("expression".into(), json!(self.current_expr()));
        s.insert("expressionOverride".into(), self.override_active().map(|x| json!(x)).unwrap_or(Value::Null));
        s.insert(
            "eye".into(),
            match self.eye {
                Eye::Open => Value::Null,
                Eye::Half => json!("blink_half"),
                Eye::Closed => json!("blink_closed"),
            },
        );
        s.insert("mouth".into(), self.mouth.map(|m| json!(m.as_str())).unwrap_or(Value::Null));
        s
    }
    /// 台.offsetWidth
    fn stage_offset(&self) -> f64 {
        js_round(self.stage_w.unwrap_or(118.0))
    }
    /// 做完了、也没有谁还会用到的驱动扔掉（还在监听表、定时器里、是当前段、在被等的留着）
    fn prune_drivers(&mut self) {
        if self.drivers.len() < 8 {
            return;
        }
        let mut used: Vec<u64> = self.clock.listeners.clone();
        for t in &self.clock.timers {
            if let Task::ReactionDone(d) | Task::KeyframeStep(d) = t.task {
                used.push(d);
            }
        }
        used.extend(self.fsm.cur);
        used.extend(self.fsm.awaiting.as_ref().map(|a| a.driver));
        self.drivers.retain(|id, d| d.done.is_none() || used.contains(id));
    }
}

impl Shell {
    /// 装宿主页（挂载、状态机、自动眨眼），报 pos 和 ready
    pub fn new(cfg: ShellConfig, env: Box<dyn ShellEnv>) -> Shell {
        let cfg = Rc::new(cfg);
        let page = Page {
            clock: Clock::new(),
            body: Body { pose: "wait".into(), arm: cfg.arm_pose("wait"), left: 0.0, anchor_x: cfg.anchor0 },
            fsm: Fsm { state: "wait".into(), target: "wait".into(), phase: "稳态".into(), expr: Some("normal".into()), ..Default::default() },
            drivers: HashMap::new(),
            next_driver: 0,
            eye: Eye::Open,
            mouth: None,
            talk: vec![],
            talk_timed: false,
            blink_off: None,
            expr_override: None,
            override_at: None,
            reduced: false,
            api_ready: false,
            cover: None,
            say_hide: None,
            settled: true,
            sentence: String::new(),
            pos: None,
            walking: false,
            quiet: false,
            dbl_wait: None,
            dbl_last: None,
            dbl_ms: 400.0,
            head_ratio: 0.42,
            wheel: 0.0,
            wheel_at: None,
            badge: None,
            hover: false,
            rain: false,
            zoom: None,
            side_left: false,
            stage_w: None,
            fade: None,
            hidden: true,
            until: 0.0,
            wanted: false,
            hide_timer: None,
            bubble_time: String::new(),
            bubble_text: String::new(),
            bubble_size: (0.0, 0.0),
            system_reduced: false,
            sit_pinned: false,
            time: 0.0,
            timeouts: vec![],
            tseq: 0,
            raf: vec![(1, Raf::Clock)],
            raf_seq: 1,
            engine_raf: None,
            redraw_pending: false,
            flush_pending: false,
        };
        let reduced = env.reduced_motion();
        let cx = Rc::new(Cx { cfg, page: RefCell::new(page), engine: RefCell::new(None), env: RefCell::new(env), out: RefCell::new(vec![]), micro: RefCell::new(VecDeque::new()), last_state: RefCell::new(None) });
        let sh = Shell { cx };
        let cx = &sh.cx;
        cx.p().time = cx.env.borrow_mut().now();
        // 挂载：状态机构造时发布一次，挂载完 show 一次，排眨眼
        cx.report();
        cx.show();
        cx.schedule_blink();
        cx.p().api_ready = true;
        // 跟慢()
        cx.p().system_reduced = reduced;
        cx.set_page_reduced(reduced);
        cx.micro(Micro::Ready);
        cx.checkpoint();
        sh
    }

    /// 装动作引擎（同 host-adapter.js：装好以后状态机的每次变化都告诉它，再按启用名单 setEnabled）
    pub fn install_engine(&mut self, cfg: EngineConfig) -> Result<()> {
        let enabled = cfg.enabled.clone();
        let cx = &self.cx;
        cx.p().time = cx.env.borrow_mut().now();
        let host = host::ShellHost { cx: Rc::downgrade(cx) };
        let e = HostEngine::install(Box::new(host), cfg)?;
        *cx.engine.borrow_mut() = Some(e);
        cx.engine_after();
        cx.engine_command("setEnabled", &enabled);
        cx.checkpoint();
        Ok(())
    }

    /// Lua 的 window.natsume.<name>(arg)，外加 clearBubble、snapshot、试动作 / 试姿势，动作预览的段表 / 试段 / 停段（PRO-671）。返回值同网页
    pub fn command(&mut self, name: &str, arg: &Value) -> Value {
        let cx = &self.cx;
        cx.p().time = cx.env.borrow_mut().now();
        const ENGINE: [&str; 24] = ["walk", "stopWalk", "gesture", "gestureGo", "gestureDone", "feedback", "pasteCard", "edge", "edgeGo", "edgePeek", "lead", "land", "air", "sit", "sitGo", "sitDone", "seatPointer", "setEnabled", "setInteraction", "tryAction", "tryPose", "segmentTable", "trySegment", "stopSegment"];
        const BOTH: [&str; 4] = ["react", "turn", "place", "world"];
        let empty = json!({});
        let o = if arg.is_object() { arg } else { &empty };
        let r = if ENGINE.contains(&name) {
            if name == "tryAction" || name == "tryPose" {
                cx.engine_command(name, &json!({"name": o.get("name").cloned().unwrap_or(Value::Null)}))
            } else {
                cx.engine_command(name, o)
            }
        } else if BOTH.contains(&name) {
            cx.engine_command(name, o);
            cx.page_command(name, o)
        } else {
            cx.page_command(name, o)
        };
        cx.checkpoint();
        r
    }

    /// 点到她（渲染器做完命中测试交来）
    pub fn input(&mut self, ev: Input) {
        let cx = &self.cx;
        cx.p().time = cx.env.borrow_mut().now();
        cx.input(ev);
        cx.checkpoint();
    }

    /// 系统「减弱动态效果」变了
    pub fn set_reduced_motion(&mut self, v: bool) {
        let cx = &self.cx;
        cx.p().time = cx.env.borrow_mut().now();
        cx.p().system_reduced = v;
        cx.set_page_reduced(v);
        cx.checkpoint();
    }

    /// 显示器的像素倍率改变，静止画面也要用新的视口重画。
    pub fn viewport_changed(&mut self) {
        self.cx.observe_cam();
        self.cx.checkpoint();
    }

    /// 跑到期的 setTimeout（单击等双击、say 收起、念完再收）
    pub fn run_timeouts(&mut self) {
        let cx = &self.cx;
        let now = cx.env.borrow_mut().now();
        cx.p().time = now;
        loop {
            let t = {
                let mut p = cx.p();
                let best = p.timeouts.iter().enumerate().filter(|(_, t)| t.due <= now + 1e-9).min_by(|a, b| a.1.due.partial_cmp(&b.1.due).unwrap().then(a.1.id.cmp(&b.1.id))).map(|x| x.0);
                best.map(|i| p.timeouts.remove(i).task)
            };
            let Some(t) = t else { break };
            cx.run_macro(t);
            cx.checkpoint();
        }
    }

    /// 一个显示帧（requestAnimationFrame）：页面时钟、引擎，按登记先后
    pub fn animation_frame(&mut self) {
        let cx = &self.cx;
        let now = cx.env.borrow_mut().now();
        cx.p().time = now;
        let batch = std::mem::take(&mut cx.p().raf);
        for (id, kind) in batch {
            match kind {
                Raf::Clock => cx.clock_raf(now),
                Raf::Engine => {
                    if cx.p().engine_raf != Some(id) {
                        continue; // 撤销过
                    }
                    cx.p().engine_raf = None;
                    if let Some(e) = cx.engine.borrow_mut().as_mut() {
                        e.tick(now);
                    }
                    cx.engine_after();
                }
            }
            cx.checkpoint();
        }
    }

    /// 渲染器每帧调：先到期的 setTimeout，再帧回调。
    /// 和网页不同的一处：网页的 requestAnimationFrame 一直 60 帧，页面时钟每次最多推进 100 毫秒；渲染器空闲时会睡得更久，
    /// 这里先按 100 毫秒一段把页面时钟补到「现在 − 100 毫秒」，免得睡醒以后定时器整体往后拖
    pub fn frame(&mut self) {
        self.run_timeouts();
        let now = self.cx.env.borrow_mut().now();
        loop {
            let last = self.cx.p().clock.last;
            let Some(l) = last.filter(|l| now - l > 100.0) else { break };
            self.cx.advance(100.0);
            self.cx.p().clock.last = Some(l + 100.0);
            self.cx.checkpoint();
        }
        self.animation_frame();
    }

    /// 取走产出（发给 Lua 的消息、帧描述、引擎事件）
    pub fn drain(&mut self) -> Vec<ShellOut> {
        std::mem::take(&mut self.cx.out.borrow_mut())
    }

    /// 页面快照（api.快照()，含 静）
    pub fn snapshot(&self) -> Map<String, Value> {
        self.cx.host_snapshot()
    }

    /// 引擎的接口状态（没装引擎时 None）
    pub fn interface_status(&mut self) -> Option<Value> {
        self.cx.engine.borrow_mut().as_mut().map(|e| e.interface_status())
    }

    /// 页面里几个给对照 / 调试看的量（回归日志里的 page）
    pub fn page_state(&self) -> Value {
        let p = self.cx.page.borrow();
        json!({
            "bubble": !p.hidden, "sentence": p.sentence, "override": p.cover, "still": p.quiet, "bit": p.pos, "settled": p.settled, "doubleClickMs": p.dbl_ms,
            "waitingDoubleClick": p.dbl_wait.is_some(), "wheelAccum": p.wheel, "badge": p.badge, "hover": p.hover, "rain": p.rain,
            "zoom": p.zoom, "leftSide": p.side_left, "stage": p.stage_w.map(|w| format!("{}px", num_str(w))),
            "fade": p.fade.map(|f| f.0), "fadeTime": p.fade.map(|f| format!("opacity {}ms", num_str(f.1))),
        })
    }

    /// 渲染器要画的外壳部分
    pub fn view(&self) -> View {
        let p = self.cx.page.borrow();
        View {
            bubble: (!p.hidden).then(|| BubbleView { time: p.bubble_time.clone(), text: p.bubble_text.clone(), w: p.bubble_size.0, h: p.bubble_size.1 }),
            badge: p.badge.clone(),
            hover: p.hover,
            rain: p.rain,
            fade: p.fade,
            side_left: p.side_left,
            zoom: p.zoom.unwrap_or(1.0),
            stage_w: p.stage_w.unwrap_or(self.cx.cfg.layout.box_w),
            canvas_dx: p.body.left - p.pos.unwrap_or(p.body.left),
            sit_pinned: p.sit_pinned,
            sit_ext: if p.sit_pinned { self.cx.engine.borrow().as_ref().and_then(|e| e.sit_extension()).unwrap_or(0.0) } else { 0.0 },
        }
    }

    /// 下一次调 `frame` 最早什么时候会有事做（`ShellEnv::now` 的毫秒）。None = 什么都没排着（等指令、输入）。
    /// NEG_INFINITY = 下一个显示帧就要（手臂在动、引擎在播）。合起来看：页面时钟的每帧监听、引擎要帧（停住降帧时取它下次真推进的时刻）、
    /// 页面时钟上的定时器（眨眼、口型、停留……，按页面时钟离现在多远换算）、setTimeout。
    /// 渲染器按它睡、醒来按 60 帧的格子对齐再调 frame，和每个显示帧都调结果一样（中间那些调用什么都不做）
    pub fn wake_at(&self) -> Option<f64> {
        let p = self.cx.page.borrow();
        let mut t: Option<f64> = None;
        let mut put = |x: f64| t = Some(t.map_or(x, |a: f64| a.min(x)));
        if !p.clock.listeners.is_empty() {
            put(f64::NEG_INFINITY);
        }
        if p.engine_raf.is_some() {
            match self.cx.engine.borrow().as_ref().and_then(|e| e.next_advance()) {
                Some(a) => put(a),
                None => put(f64::NEG_INFINITY),
            }
        }
        if let Some(d) = p.clock.next_due() {
            put(p.time + (d - p.clock.t));
        }
        for x in &p.timeouts {
            put(x.due);
        }
        t
    }

    /// 要不要尽快再来一帧（引擎在播、手臂在动）；否则最早到 `next_due` 再来就行
    pub fn needs_frame(&self) -> bool {
        let p = self.cx.page.borrow();
        p.engine_raf.is_some() || !p.clock.listeners.is_empty()
    }
    /// 页面时钟上最早的定时器还要多少毫秒（以页面时钟计）；setTimeout 最早的到期时刻
    pub fn next_due(&self) -> (Option<f64>, Option<f64>) {
        let p = self.cx.page.borrow();
        (p.clock.next_due().map(|d| d - p.clock.t), p.timeouts.iter().map(|t| t.due).fold(None, |a: Option<f64>, b| Some(a.map_or(b, |a| a.min(b)))))
    }
}
