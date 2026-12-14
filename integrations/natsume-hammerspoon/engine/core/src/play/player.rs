//! 播放器：当前段、时间推进、循环、事件（cue / loop / complete / walk）、
//! 走路序列（转入 → 起步 → 循环 → 安全入口收步 → 转出）、世界位置、五官时间（自动眨眼）。
//!
//! JS 里事件是同步回调（onEvent），回调里会改播放器（接下一段、开始走路……），推进循环接着用剩下的时间。
//! Rust 用「回调拿到播放器的可变引用」实现同样的时序：会发事件的方法都带一个 [`PlayerSink`]，
//! 发事件时调 `sink.on_event(self, 事件)`，回来后按 JS 的规则检查「状态换没换」（`PlayState::serial`）。
use crate::pack_keys as pk;
use crate::face::FaceConfig;
use crate::model::{ClipRef, InternalClip, Model, ReverseSample};
use crate::pack::Animation;
use crate::{Error, Result};
use serde_json::{json, Map, Value};
use std::rc::Rc;

pub const EPS: f64 = 1e-8;

/// JS 数字转字符串（段名里的入口时刻，如 `走.右.收步.600`）
pub fn js_num(x: f64) -> String {
    if x.fract() == 0.0 && x.abs() < 1e21 { format!("{}", x as i64) } else { format!("{x}") }
}

#[derive(Clone, Debug)]
pub struct PlayState {
    pub name: String,
    pub t: f64,
    pub looped: bool,
    pub rate: f64,
    /// 已发到第几个事件（-1 = 还没发）
    pub emitted: isize,
    pub completed: bool,
    pub internal: Option<Rc<InternalClip>>,
    /// 包内段下标（内部段为 None）
    pub pack_index: Option<usize>,
    /// 每次整体换状态 +1（对应 JS 里 `this.state!==s` 的对象身份比较）
    pub serial: u64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct StopPlan {
    pub source_remaining: f64,
    pub original_rate: f64,
    pub rate: f64,
    pub requested_rate: f64,
    pub budget: f64,
    pub estimated_wall_duration: f64,
    pub limited: bool,
    pub reverse_entry: bool,
}
impl StopPlan {
    pub fn to_json(&self) -> Value {
        json!({"sourceRemaining": self.source_remaining, "originalRate": self.original_rate, "rate": self.rate, "requestedRate": self.requested_rate,
               "budget": self.budget, "estimatedWallDuration": self.estimated_wall_duration, "limited": self.limited, "reverseEntry": self.reverse_entry})
    }
}

/// 走路选项（startWalk）
#[derive(Clone, Debug, Default)]
pub struct WalkOptions {
    pub direction: Option<String>,
    pub duration: Option<f64>,
    pub distance: Option<f64>,
    pub base: Option<f64>,
    pub rate: Option<f64>,
    /// false = 不播转入
    pub turn: Option<bool>,
}

/// 走路序列（JS 的 sequence，kind 只有 walk）
#[derive(Clone, Debug)]
pub struct WalkSeq {
    pub prefix: String,
    pub sign: f64,
    pub turn: bool,
    pub entries: Vec<f64>,
    pub until: f64,
    pub target: f64,
    pub elapsed: f64,
    pub pending: Option<WalkOptions>,
    pub returning: bool,
    pub return_after: Option<String>,
    pub stop_plan: Option<StopPlan>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum PlayerEvent {
    WalkStart { world: f64 },
    WalkStop { world: f64, elapsed: f64, stop_plan: Option<StopPlan> },
    Cue { name: String, segment: String, time: f64, world: f64 },
    Loop { name: String, count: f64, world: f64 },
    Complete { name: String, world: f64 },
}
impl PlayerEvent {
    pub fn to_json(&self) -> Value {
        match self {
            PlayerEvent::WalkStart { world } => json!({"type": "walk", "state": "start", "world": world}),
            PlayerEvent::WalkStop { world, elapsed, stop_plan } => {
                let mut v = json!({"type": "walk", "state": "stop", "world": world, "elapsed": elapsed});
                if let Some(p) = stop_plan {
                    v["stopPlan"] = p.to_json();
                }
                v
            }
            PlayerEvent::Cue { name, segment, time, world } => json!({"type": "cue", "name": name, "segment": segment, "time": time, "world": world}),
            PlayerEvent::Loop { name, count, world } => json!({"type": "loop", "name": name, "count": count, "world": world}),
            PlayerEvent::Complete { name, world } => json!({"type": "complete", "name": name, "world": world}),
        }
    }
}

/// 收播放器事件的一方（Runtime / 宿主）。回调里可以改播放器
pub trait PlayerSink {
    fn on_event(&mut self, p: &mut Player, e: PlayerEvent);
}
/// 不收事件
pub struct NoSink;
impl PlayerSink for NoSink {
    fn on_event(&mut self, _: &mut Player, _: PlayerEvent) {}
}

/// play() 的选项
#[derive(Clone, Debug, Default)]
pub struct PlayOptions {
    pub time: Option<f64>,
    pub rate: Option<f64>,
    pub base: Option<f64>,
    pub keep_world: bool,
    pub looped: Option<bool>,
    pub paused: bool,
}

pub struct Player {
    pub model: Rc<Model>,
    /// 五官输入（setFace 合并进来）；初始 {expression:'normal', blink:'auto', visible:true}
    pub face: FaceConfig,
    pub state: PlayState,
    pub base: f64,
    pub running: bool,
    pub sequence: Option<WalkSeq>,
    pub stop_requested: bool,
    pub face_elapsed: f64,
    /// 动作集 表情行为（自动眨眼开关）
    pub expression_behavior: Value,
    serial: u64,
}

fn positive(x: f64, label: &str) -> Result<f64> {
    if !x.is_finite() || x <= 0.0 {
        return Err(Error::new(format!("{label}必须为有限正数")));
    }
    Ok(x)
}

impl Player {
    pub fn new(model: Rc<Model>, initial: Option<&str>, expression_behavior: Value) -> Result<Player> {
        let mut face = Map::new();
        face.insert("expression".into(), json!("normal"));
        face.insert("blink".into(), json!("auto"));
        face.insert("visible".into(), json!(true));
        let first = match initial {
            Some(n) => n.to_string(),
            None if model.pack.anim_index.contains_key("姿势.候命.停住") => "姿势.候命.停住".to_string(),
            None => model.pack.animations.first().map(|a| a.0.clone()).unwrap_or_default(),
        };
        let mut p = Player {
            model,
            face,
            state: PlayState { name: String::new(), t: 0.0, looped: false, rate: 1.0, emitted: -1, completed: false, internal: None, pack_index: None, serial: 0 },
            base: 0.0,
            running: false,
            sequence: None,
            stop_requested: false,
            face_elapsed: 0.0,
            expression_behavior,
            serial: 0,
        };
        p.play(&first, PlayOptions::default())?;
        Ok(p)
    }

    fn next_serial(&mut self) -> u64 {
        self.serial += 1;
        self.serial
    }

    /// animation()：当前段（内部段或包内段）
    pub fn animation(&self) -> &Animation {
        match &self.state.internal {
            Some(c) => &c.anim,
            None => &self.model.pack.animations[self.state.pack_index.unwrap()].1,
        }
    }
    fn pack_anim(&self, name: &str) -> Option<&Animation> {
        self.model.pack.animation(name)
    }
    fn pack_ms(&self, name: &str) -> f64 {
        self.pack_anim(name).map(|a| a.ms).unwrap_or(f64::NAN)
    }
    pub fn elapsed(&self) -> f64 {
        self.state.t
    }
    pub fn direction_sign(name: &str) -> f64 {
        if name.starts_with("走.左.") { -1.0 } else { 1.0 }
    }

    /// motionAt(animation, time, internal)
    pub fn motion_at(&self, anim: &Animation, clip: Option<&InternalClip>, time: f64) -> f64 {
        if let Some(c) = clip {
            if let Some(q) = &c.source {
                let (src_anim, src_clip) = self.resolve_ref(&q.clip, q.internal_source);
                let at = crate::jsmath::max(0.0, crate::jsmath::min(src_anim.ms, q.start + time * q.rate));
                return q.direction * (self.motion_at(src_anim, src_clip, at) - self.motion_at(src_anim, src_clip, q.start));
            }
            if let Some(q) = &c.reverse {
                let internal = matches!(q.clip, ClipRef::Internal(_));
                let (src_anim, src_clip) = self.resolve_ref(&q.clip, internal);
                let at = crate::jsmath::max(0.0, crate::jsmath::min(src_anim.ms, q.until - time));
                return Self::direction_sign(&q.name) * (self.motion_at(src_anim, src_clip, at) - self.motion_at(src_anim, src_clip, q.until));
            }
        }
        anim.pos_at(time)
    }
    /// 源段引用 → (段, 当内部段处理时的内部段)
    fn resolve_ref<'a>(&'a self, r: &'a ClipRef, internal: bool) -> (&'a Animation, Option<&'a InternalClip>) {
        match r {
            ClipRef::Pack(n) => (self.pack_anim(n).expect("源段不存在"), None),
            ClipRef::Internal(c) => (&c.anim, if internal { Some(c) } else { None }),
        }
    }

    pub fn world_position(&self) -> f64 {
        self.base + Self::direction_sign(&self.state.name) * self.motion_at(self.animation(), self.state.internal.as_deref(), self.state.t)
    }

    pub fn play(&mut self, name: &str, o: PlayOptions) -> Result<()> {
        let Some(&idx) = self.model.pack.anim_index.get(name) else { return Err(Error::new(format!("动作段不存在：{name}"))) };
        let time = o.time.unwrap_or(0.0);
        let rate = o.rate.unwrap_or(1.0);
        if !time.is_finite() {
            return Err(Error::new("初始时间必须为有限毫秒"));
        }
        positive(rate, "倍速")?;
        let a = &self.model.pack.animations[idx].1;
        let bounded = crate::jsmath::max(0.0, crate::jsmath::min(time, a.ms));
        let base = match o.base {
            Some(b) => b,
            None if o.keep_world && !self.state.name.is_empty() => self.world_position() - Self::direction_sign(name) * a.pos_at(bounded),
            None => 0.0,
        };
        if !base.is_finite() {
            return Err(Error::new("世界base必须是有限数值"));
        }
        let looped = o.looped.unwrap_or(a.looped);
        self.sequence = None;
        self.stop_requested = false;
        self.base = base;
        let serial = self.next_serial();
        self.state = PlayState { name: name.to_string(), t: bounded, looped, rate, emitted: -1, completed: false, internal: None, pack_index: Some(idx), serial };
        self.running = !o.paused;
        Ok(())
    }

    pub fn play_internal(&mut self, name: &str, clip: Rc<InternalClip>) -> Result<()> {
        if !name.starts_with("内部.") || !clip.anim.ms.is_finite() || clip.anim.ms <= 0.0 {
            return Err(Error::new("非法内部接续"));
        }
        let world = self.world_position();
        let rate = self.state.rate;
        self.sequence = None;
        self.stop_requested = false;
        self.base = world;
        let serial = self.next_serial();
        self.state = PlayState { name: name.to_string(), t: 0.0, looped: false, rate, emitted: -1, completed: false, internal: Some(clip), pack_index: None, serial };
        self.running = true;
        Ok(())
    }

    pub fn pause(&mut self) {
        self.running = false;
    }
    pub fn resume(&mut self) {
        if !self.running {
            if !self.state.looped && self.state.t >= self.animation().ms {
                self.state.t = 0.0;
                self.state.emitted = -1;
                self.state.completed = false;
            }
            self.running = true;
        }
    }
    pub fn seek(&mut self, t: f64) -> Result<()> {
        if !t.is_finite() {
            return Err(Error::new("时间必须为有限毫秒"));
        }
        self.sequence = None;
        self.stop_requested = false;
        let ms = self.animation().ms;
        self.state.t = crate::jsmath::max(0.0, crate::jsmath::min(t, ms));
        let tt = self.state.t;
        self.state.emitted = self.animation().events.iter().rposition(|r| r.0 <= tt).map(|i| i as isize).unwrap_or(-1);
        self.state.completed = false;
        self.running = false;
        Ok(())
    }
    /// setFace：合并五官输入
    pub fn set_face(&mut self, config: &FaceConfig) {
        for (k, v) in config {
            self.face.insert(k.clone(), v.clone());
        }
    }
    pub fn set_rate(&mut self, rate: f64) -> Result<()> {
        positive(rate, "倍速")?;
        if let Some(m) = self.state.internal.as_ref().and_then(|c| c.max_rate) {
            if rate > m + 1e-12 {
                return Err(Error::new("倍速超过已声明取消源采样速率上限"));
            }
        }
        self.state.rate = rate;
        Ok(())
    }
    pub fn switch_segment(&mut self, name: &str, time: f64) -> Result<()> {
        let Some(&idx) = self.model.pack.anim_index.get(name) else { return Err(Error::new(format!("动作段不存在：{name}"))) };
        let a = &self.model.pack.animations[idx].1;
        if !time.is_finite() || time < 0.0 || time > a.ms {
            return Err(Error::new("接续时间须在新段内"));
        }
        let emitted = if time == 0.0 { -1 } else { a.events.iter().rposition(|r| r.0 <= time).map(|i| i as isize).unwrap_or(-1) };
        let pos_t = a.pos_at(time);
        let world = self.world_position();
        let rate = self.state.rate;
        self.base = world - Self::direction_sign(name) * pos_t;
        let serial = self.next_serial();
        self.state = PlayState { name: name.to_string(), t: time, looped: false, rate, emitted, completed: false, internal: None, pack_index: Some(idx), serial };
        Ok(())
    }

    /// startWalk(options) → Ok(结果 JSON：{ok, reason?, queued?, updated?})
    pub fn start_walk(&mut self, o: &WalkOptions, sink: &mut dyn PlayerSink) -> Result<Value> {
        let direction = o.direction.clone().unwrap_or_else(|| pk::RIGHT.into());
        if direction != pk::RIGHT && direction != pk::LEFT {
            return Ok(json!({"ok": false, "reason": "方向只支持左或右"}));
        }
        let prefix = format!("走.{direction}.");
        let sign = if direction == pk::LEFT { -1.0 } else { 1.0 };
        for n in ["起步", pk::LOOP] {
            if self.pack_anim(&format!("{prefix}{n}")).is_none() {
                return Ok(json!({"ok": false, "reason": format!("缺少{prefix}{n}")}));
            }
        }
        let mut entries: Vec<f64> = self.pack_anim(&format!("{prefix}循环")).unwrap().events.iter().filter(|r| r.1 == "入口").map(|r| r.0).collect();
        entries.sort_by(|a, b| a.partial_cmp(b).unwrap());
        if entries.is_empty() || entries.iter().any(|e| self.pack_anim(&format!("{prefix}收步.{}", js_num(*e))).is_none()) {
            return Ok(json!({"ok": false, "reason": "缺少安全收步入口"}));
        }
        for (k, v) in [("duration", o.duration), ("distance", o.distance)] {
            if let Some(v) = v {
                if !v.is_finite() || v < 0.0 {
                    return Ok(json!({"ok": false, "reason": format!("{k}必须为非负有限数值")}));
                }
            }
        }
        if o.base.is_some_and(|b| !b.is_finite()) {
            return Ok(json!({"ok": false, "reason": "世界base必须是有限数值"}));
        }
        if o.rate.is_some_and(|r| !r.is_finite() || r <= 0.0) {
            return Ok(json!({"ok": false, "reason": "倍速必须为有限正数"}));
        }
        let previous = self.world_position();
        if let Some(q) = self.sequence.as_mut() {
            let normal_rate = q.stop_plan.as_ref().map(|p| p.original_rate).unwrap_or(self.state.rate);
            if q.returning || q.prefix != prefix || self.state.name.starts_with(&format!("{prefix}收步.")) || self.state.name == format!("{prefix}转出") {
                let mut pend = o.clone();
                pend.rate = Some(o.rate.unwrap_or(normal_rate));
                q.pending = Some(pend);
                self.stop_requested = true;
                return Ok(json!({"ok": true, "queued": true}));
            }
            q.until = match o.duration {
                None => f64::INFINITY,
                Some(d) => q.elapsed + d,
            };
            q.target = match o.distance {
                None => f64::INFINITY,
                Some(d) => previous + sign * d,
            };
            self.stop_requested = false;
            let had_plan = q.stop_plan.is_some();
            q.stop_plan = None;
            if o.rate.is_some() || had_plan {
                self.set_rate(o.rate.unwrap_or(normal_rate))?;
            }
            return Ok(json!({"ok": true, "updated": true}));
        }
        let turn = o.turn != Some(false) && self.pack_anim(&format!("{prefix}转入")).is_some();
        self.play(&format!("{prefix}{}", if turn { "转入" } else { "起步" }), PlayOptions { base: Some(o.base.unwrap_or(previous)), rate: Some(o.rate.unwrap_or(1.0)), ..Default::default() })?;
        let target = match o.distance {
            None => f64::INFINITY,
            Some(d) => self.base + sign * d,
        };
        self.sequence = Some(WalkSeq {
            prefix,
            sign,
            turn,
            entries,
            until: o.duration.unwrap_or(f64::INFINITY),
            target,
            elapsed: 0.0,
            pending: None,
            returning: false,
            return_after: None,
            stop_plan: None,
        });
        let world = self.world_position();
        sink.on_event(self, PlayerEvent::WalkStart { world });
        Ok(json!({"ok": true}))
    }

    /// stopWalk({reverseEntry, maxDuration, maxRate})
    pub fn stop_walk(&mut self, reverse_entry: bool, max_duration: Option<f64>, max_rate: Option<f64>) -> Result<()> {
        if self.sequence.is_none() {
            return Ok(());
        }
        if let Some(d) = max_duration {
            positive(d, "收步预算")?;
        }
        if let Some(r) = max_rate {
            positive(r, "收步速率上限")?;
        }
        self.stop_requested = true;
        let mut q = self.sequence.take().unwrap();
        q.pending = None;
        let turn_out = if q.turn { self.pack_anim(&format!("{}转出", q.prefix)).map(|a| a.ms).filter(|m| *m != 0.0).unwrap_or(0.0) } else { 0.0 };
        let (sname, st) = (self.state.name.clone(), self.state.t);
        // 只有尚未进入循环的入场允许原轨退回；循环承重脚仍走已登记安全入口
        if reverse_entry && !q.returning && (sname == format!("{}转入", q.prefix) || sname == format!("{}起步", q.prefix)) {
            let is_turn = sname == format!("{}转入", q.prefix);
            let mut anim = self.model.pack.empty_animation(crate::jsmath::max(1.0, st));
            anim.ms = crate::jsmath::max(1.0, st);
            let clip = InternalClip {
                anim,
                source: None,
                reverse: Some(ReverseSample { name: sname.clone(), clip: ClipRef::Pack(sname.clone()), until: st }),
                start_pose: None,
                start_input_face: None,
                inherit_expression: None,
                run_constraints: None,
                max_rate: None,
            };
            self.play_internal("内部.行走入场退回", Rc::new(clip))?;
            self.stop_requested = true;
            q.returning = true;
            q.return_after = if !is_turn && q.turn { Some(format!("{}转出", q.prefix)) } else { None };
        }
        let a_ms = self.animation().ms;
        let (name, t) = (self.state.name.clone(), self.state.t);
        let source_remaining = if q.returning {
            a_ms - t + if q.return_after.is_some() { turn_out } else { 0.0 }
        } else if name == format!("{}转入", q.prefix) {
            let e0 = q.entries[0];
            a_ms - t + self.pack_ms(&format!("{}起步", q.prefix)) + e0 + self.pack_ms(&format!("{}收步.{}", q.prefix, js_num(e0))) + turn_out
        } else if name == format!("{}起步", q.prefix) {
            let e0 = q.entries[0];
            a_ms - t + e0 + self.pack_ms(&format!("{}收步.{}", q.prefix, js_num(e0))) + turn_out
        } else if name == format!("{}循环", q.prefix) {
            let next = q.entries.iter().copied().find(|e| *e >= t - EPS).unwrap_or(q.entries[0]);
            let wait = if next >= t - EPS { crate::jsmath::max(0.0, next - t) } else { a_ms - t + next };
            wait + self.pack_ms(&format!("{}收步.{}", q.prefix, js_num(next))) + turn_out
        } else {
            a_ms - t + if name.starts_with(&format!("{}收步.", q.prefix)) { turn_out } else { 0.0 }
        };
        if let Some(budget) = max_duration {
            let original = q.stop_plan.as_ref().map(|p| p.original_rate).unwrap_or(self.state.rate);
            let requested = source_remaining / budget;
            // 已由宿主指定的更高倍速不被降速；上限只约束本次新增的加速
            let cap = crate::jsmath::max(original, max_rate.unwrap_or(original));
            let rate = crate::jsmath::min(cap, crate::jsmath::max(original, requested));
            self.state.rate = rate;
            q.stop_plan = Some(StopPlan {
                source_remaining,
                original_rate: original,
                rate,
                requested_rate: requested,
                budget,
                estimated_wall_duration: source_remaining / rate,
                limited: rate + EPS < requested,
                reverse_entry: q.returning,
            });
        }
        self.sequence = Some(q);
        Ok(())
    }

    fn should_stop(&self, entry: f64) -> bool {
        let q = self.sequence.as_ref().unwrap();
        if self.stop_requested || q.elapsed >= q.until {
            return true;
        }
        if !q.target.is_finite() {
            return false;
        }
        let cycle = self.pack_anim(&format!("{}循环", q.prefix)).unwrap();
        let stop = self.pack_anim(&format!("{}收步.{}", q.prefix, js_num(entry))).unwrap();
        let w = self.world_position();
        let current_end = w + q.sign * (stop.pos_at(stop.ms) - stop.pos_at(0.0));
        let (next, wrapped) = match q.entries.iter().copied().find(|e| *e > entry) {
            Some(n) => (n, false),
            None => (q.entries[0], true),
        };
        let next_stop = self.pack_anim(&format!("{}收步.{}", q.prefix, js_num(next))).unwrap();
        let delta = cycle.pos_at(next) - cycle.pos_at(entry) + if wrapped { cycle.pos_at(cycle.ms) - cycle.pos_at(0.0) } else { 0.0 };
        let next_end = w + q.sign * (delta + next_stop.pos_at(next_stop.ms) - next_stop.pos_at(0.0));
        q.sign * (current_end - q.target) >= 0.0 || (current_end - q.target).abs() <= (next_end - q.target).abs()
    }
    fn enter_stop(&mut self, entry: f64) -> Result<()> {
        let prefix = self.sequence.as_ref().unwrap().prefix.clone();
        self.switch_segment(&format!("{prefix}收步.{}", js_num(entry)), 0.0)?;
        self.running = true;
        Ok(())
    }

    /// emitCues(this.state, from, to)：返回 false 表示回调里换了状态
    fn emit_cues(&mut self, from: f64, to: f64, sink: &mut dyn PlayerSink) -> bool {
        let serial = self.state.serial;
        let mut i = (self.state.emitted + 1) as usize;
        loop {
            let (at, name) = {
                let ev = &self.animation().events;
                if i >= ev.len() || ev[i].0 > to + EPS {
                    break;
                }
                (ev[i].0, ev[i].1.clone())
            };
            self.state.emitted = i as isize;
            i += 1;
            if at + EPS < from {
                continue;
            }
            let world = self.base + Self::direction_sign(&self.state.name) * self.animation().pos_at(at);
            let segment = self.state.name.clone();
            sink.on_event(self, PlayerEvent::Cue { name, segment, time: at, world });
            if self.state.serial != serial {
                return false;
            }
        }
        true
    }

    /// advance(delta) 的推进部分（不求姿态）
    pub fn advance_state(&mut self, delta: f64, sink: &mut dyn PlayerSink) -> Result<()> {
        if !delta.is_finite() || delta < 0.0 {
            return Err(Error::new("推进时间必须为非负有限毫秒"));
        }
        if !self.running {
            return Ok(());
        }
        let mut remaining = delta;
        let mut guard = 0u32;
        let t0 = self.state.t;
        self.emit_cues(t0, t0, sink);
        while remaining > EPS && self.running {
            guard += 1;
            if guard > 100000 {
                return Err(Error::new("动作在零时长边界反复跳转"));
            }
            let t = self.state.t;
            if !self.emit_cues(t, t, sink) {
                continue;
            }
            if !self.running {
                break;
            }
            let serial = self.state.serial;
            let (tt, rate) = (self.animation().ms, self.state.rate);
            let has_events = !self.animation().events.is_empty();
            let walk_cycle = self.sequence.as_ref().is_some_and(|q| self.state.name == format!("{}循环", q.prefix));
            if walk_cycle {
                let st = self.state.t;
                let cur = self.sequence.as_ref().unwrap().entries.iter().copied().find(|e| (e - st).abs() < EPS);
                if let Some(c) = cur {
                    if self.should_stop(c) {
                        self.enter_stop(c)?;
                        continue;
                    }
                }
            }
            // 没有事件的普通循环可以整圈累计，长时间后台恢复也不会逐圈死转
            if self.sequence.is_none() && self.state.looped && !has_events && self.state.t == 0.0 && remaining * rate >= 2.0 * tt {
                let count = (remaining * rate / tt).floor();
                let used = count * tt / rate;
                let a = self.animation();
                let step = a.pos_at(tt) - a.pos_at(0.0);
                self.base += Self::direction_sign(&self.state.name) * count * step;
                self.face_elapsed += used;
                remaining -= used;
                let (name, world) = (self.state.name.clone(), self.world_position());
                sink.on_event(self, PlayerEvent::Loop { name, count, world });
                continue;
            }
            // 无限时长 / 距离的调试行走，在完整周期处可整圈跳过
            if walk_cycle && self.state.t == 0.0 && !self.stop_requested && remaining * rate >= 2.0 * tt {
                let q = self.sequence.as_ref().unwrap();
                if q.until == f64::INFINITY && q.target == f64::INFINITY {
                    let count = (remaining * rate / tt).floor() - 1.0;
                    let used = count * tt / rate;
                    let a = self.animation();
                    let step = a.pos_at(tt) - a.pos_at(0.0);
                    let sign = q.sign;
                    self.base += sign * count * step;
                    self.sequence.as_mut().unwrap().elapsed += used;
                    self.face_elapsed += used;
                    remaining -= used;
                    let (name, world) = (self.state.name.clone(), self.world_position());
                    sink.on_event(self, PlayerEvent::Loop { name, count, world });
                    continue;
                }
            }
            let mut boundary = tt;
            let mut entry = None;
            if walk_cycle {
                let st = self.state.t;
                entry = self.sequence.as_ref().unwrap().entries.iter().copied().find(|e| *e > st + EPS);
                if let Some(e) = entry {
                    boundary = e;
                }
            }
            // 事件也是推进边界：抓牢 / 等落地必须在该时刻交回控制
            {
                let st = self.state.t;
                if let Some(c) = self.animation().events.iter().find(|r| r.0 > st + EPS) {
                    boundary = crate::jsmath::min(boundary, c.0);
                }
            }
            let from = self.state.t;
            let step = crate::jsmath::min(remaining * rate, crate::jsmath::max(0.0, boundary - from));
            if step > EPS {
                guard = 0;
            }
            self.state.t += step;
            if (self.state.t - boundary).abs() <= EPS {
                self.state.t = boundary;
            }
            remaining -= step / rate;
            self.face_elapsed += step / rate;
            if let Some(q) = self.sequence.as_mut() {
                q.elapsed += step / rate;
            }
            let now_t = self.state.t;
            if !self.emit_cues(from, now_t, sink) {
                continue;
            }
            if !self.running {
                break;
            }
            let st = self.state.t;
            if st >= boundary - EPS {
                if self.sequence.is_some() {
                    let name = self.state.name.clone();
                    let (prefix, returning, return_after, turn) = {
                        let q = self.sequence.as_ref().unwrap();
                        (q.prefix.clone(), q.returning, q.return_after.clone(), q.turn)
                    };
                    if returning && name == "内部.行走入场退回" && st >= tt - EPS && return_after.is_some() {
                        let next = return_after.unwrap();
                        let q = self.sequence.as_mut().unwrap();
                        q.return_after = None;
                        q.returning = false;
                        self.switch_segment(&next, 0.0)?;
                        continue;
                    }
                    if name == format!("{prefix}转入") && st >= tt - EPS {
                        self.switch_segment(&format!("{prefix}起步"), 0.0)?;
                        continue;
                    }
                    if name == format!("{prefix}起步") && st >= tt - EPS {
                        self.switch_segment(&format!("{prefix}循环"), 0.0)?;
                        if self.sequence.as_ref().unwrap().entries.contains(&0.0) && self.should_stop(0.0) {
                            self.enter_stop(0.0)?;
                        }
                        continue;
                    }
                    if name == format!("{prefix}循环") {
                        if st >= tt - EPS {
                            self.switch_segment(&format!("{prefix}循环"), 0.0)?;
                            if self.sequence.as_ref().unwrap().entries.contains(&0.0) && self.should_stop(0.0) {
                                self.enter_stop(0.0)?;
                            }
                        } else if let Some(e) = entry {
                            if (st - e).abs() < EPS && self.should_stop(e) {
                                self.enter_stop(e)?;
                            }
                        }
                        continue;
                    }
                    let is_stop = name.starts_with(&format!("{prefix}收步."));
                    if is_stop && st >= tt - EPS && turn && self.pack_anim(&format!("{prefix}转出")).is_some() {
                        self.switch_segment(&format!("{prefix}转出"), 0.0)?;
                        continue;
                    }
                    if (is_stop || name == format!("{prefix}转出") || returning && name == "内部.行走入场退回") && st >= tt - EPS {
                        let q = self.sequence.take().unwrap();
                        self.running = false;
                        self.state.completed = true;
                        let world = self.world_position();
                        sink.on_event(self, PlayerEvent::WalkStop { world, elapsed: q.elapsed, stop_plan: q.stop_plan.clone() });
                        if self.state.serial != serial {
                            continue;
                        }
                        if let Some(p) = q.pending {
                            let mut o = p.clone();
                            o.base = Some(self.world_position());
                            self.start_walk(&o, sink)?;
                            continue;
                        }
                        break;
                    }
                }
                if st >= tt - EPS {
                    if self.state.looped {
                        let a = self.animation();
                        let step = a.pos_at(tt) - a.pos_at(0.0);
                        self.base += Self::direction_sign(&self.state.name) * step;
                        self.state.t = 0.0;
                        self.state.emitted = -1;
                        let (name, world) = (self.state.name.clone(), self.world_position());
                        sink.on_event(self, PlayerEvent::Loop { name, count: 1.0, world });
                    } else {
                        self.running = false;
                        self.state.t = tt;
                        self.state.completed = true;
                        let (name, world) = (self.state.name.clone(), self.world_position());
                        sink.on_event(self, PlayerEvent::Complete { name, world });
                        if self.state.serial != serial {
                            continue;
                        }
                        break;
                    }
                }
            }
            if step == 0.0 && self.state.serial == serial && self.state.t == boundary && remaining > EPS {
                return Err(Error::new("动作推进停在无效边界"));
            }
        }
        Ok(())
    }

    /// faceAt(animation, time, elapsed, internal)：五官输入 + 自动眨眼
    pub fn face_at(&self, elapsed: f64) -> FaceConfig {
        self.face_at_clip(self.animation(), self.state.internal.as_deref(), self.state.t, elapsed)
    }
    pub fn face_at_clip(&self, anim: &Animation, clip: Option<&InternalClip>, time: f64, elapsed: f64) -> FaceConfig {
        let mut face = self.face.clone();
        let mut expression: String = face.get("expression").map(crate::pack::js_to_string).unwrap_or_else(|| "undefined".into());
        let (mut a, mut c, mut t) = (anim, clip, time);
        loop {
            let Some(cl) = c else { break };
            if let Some(q) = &cl.source {
                t = q.start + t * q.rate;
                let (na, nc) = self.resolve_ref(&q.clip, q.internal_source);
                a = na;
                c = nc;
            } else if let Some(q) = &cl.reverse {
                t = q.until - t;
                let internal = matches!(q.clip, ClipRef::Internal(_));
                let (na, nc) = self.resolve_ref(&q.clip, internal);
                a = na;
                c = nc;
            } else {
                break;
            }
        }
        if !matches!(face.get("followEvents"), Some(Value::Bool(false))) {
            if let Some(e) = c.and_then(|c| c.inherit_expression.as_ref()) {
                expression = e.clone();
            }
            for (at, cue) in &a.events {
                if *at <= t {
                    if let Some(x) = cue.strip_prefix("表情:") {
                        expression = x.to_string();
                    }
                }
            }
        }
        if face.get("blink").and_then(|v| v.as_str()) == Some("auto") {
            let tt = elapsed % 4200.0;
            let off = self.expression_behavior.get(&expression).and_then(|v| v.get("自动眨眼")) == Some(&Value::Bool(false));
            let b = if off {
                "open"
            } else if tt < 3600.0 {
                "open"
            } else if tt < 3660.0 {
                "half"
            } else if tt < 3740.0 {
                "closed"
            } else if tt < 3800.0 {
                "half"
            } else {
                "open"
            };
            face.insert("blink".into(), json!(b));
        }
        face
    }
}
