//! 倾听预算：listen_start 时把「到倾听姿势」的整条路径压进 1 秒逻辑预算，
//! 按剩余路径算倍速；新的显式意图出现就结束。JS 是把宿主引擎的方法整个包一层，这里是 [`Eng::listen_wrap`]。
use crate::pack_keys as pk;
use super::host::{with_rt, Eng, Microtask, Up};
use super::runtime::Phase;
use serde_json::{json, Map, Value};

const EPS: f64 = 1e-7;
/// 被包装的指令（其余指令不经倾听预算）
const WRAPPED: [&str; 20] = ["turn", "walk", "gesture", "gestureGo", "gestureDone", "tryAction", "tryPose", "reset", "place", "world", "react", "edge", "edgeGo", "lead", "land", "air", "sit", "sitGo", "sitDone", "destroy"];

#[derive(Clone, Debug)]
struct RateRec {
    original: f64,
    applied: f64,
}

#[derive(Clone, Debug)]
struct Gate {
    id: u64,
    deadline: f64,
    target: Option<String>,
    prepared: bool,
    /// 播放状态编号 → 原倍速 / 已施加倍速
    rates: Vec<(u64, RateRec)>,
    max_rate: f64,
    intent_serial: u64,
    walk_rate: Option<f64>,
    repeated: u32,
    changes: u32,
}

#[derive(Default)]
pub struct ListenBudget {
    active: Option<Gate>,
    serial: u64,
    internal: bool,
    /// 最近一次结束的结果 (status, reason)
    pub last: Option<(String, Option<String>)>,
}
impl ListenBudget {
    pub fn active_prepared(&self) -> bool {
        self.active.as_ref().is_some_and(|g| g.prepared)
    }
    pub fn active_target(&self) -> Option<String> {
        self.active.as_ref().and_then(|g| g.target.clone())
    }
    /// 对照用摘要
    pub fn summary(&self) -> Value {
        json!({"active": self.active.as_ref().map(|g| json!({"id": g.id, "target": g.target, "prepared": g.prepared, "maxRate": g.max_rate, "changes": g.changes, "repeated": g.repeated})),
               "last": self.last.as_ref().map(|l| json!({"status": l.0, "reason": l.1}))})
    }
}

struct Part {
    span: f64,
    min: f64,
    max: f64,
}
fn clip_part(span: f64, max_rate: Option<f64>, base: f64) -> Part {
    let max = crate::jsmath::min(max_rate.unwrap_or(f64::INFINITY), crate::jsmath::max(4.0, base));
    Part { span: crate::jsmath::max(0.0, span), min: crate::jsmath::min(base, max), max }
}
fn fit(list: &[Part], budget: f64) -> Option<f64> {
    let time = |rate: f64| list.iter().fold(0.0, |n, p| n + p.span / crate::jsmath::min(p.max, crate::jsmath::max(p.min, rate)));
    if budget <= 0.0 {
        return None;
    }
    let (mut lo, mut hi) = (0.0f64, 1.0f64);
    while time(hi) > budget && hi < 1e6 {
        hi *= 2.0;
    }
    if time(hi) > budget {
        return None;
    }
    for _ in 0..55 {
        let mid = (lo + hi) / 2.0;
        if time(mid) > budget {
            lo = mid
        } else {
            hi = mid
        }
    }
    Some(crate::jsmath::max(1.0, hi))
}

impl Eng<'_> {
    /// 包装后的指令入口
    pub(crate) fn listen_wrap(&mut self, name: &str, arg: &Map<String, Value>) -> Value {
        // #55（0.3.10，7eefb05b）：react listen 不带 feedback 也和语音倾听共用完整姿势预算；显式 feedback 仍走原分派
        let react_listen = name == "react" && arg.get("kind").and_then(|v| v.as_str()) == Some("listen") && !crate::face::truthy(arg.get("feedback"));
        if (name == "turn" && arg.get("event").and_then(|v| v.as_str()) == Some("listen_start")) || react_listen {
            return json!(self.listen_begin(arg));
        }
        if self.st.listen.internal || !WRAPPED.contains(&name) {
            return self.command_raw(name, arg);
        }
        if name == "reset" || name == "destroy" {
            self.listen_finish("replaced", Some(name));
            return self.command_raw(name, arg);
        }
        let g = self.st.listen.active.as_ref().map(|g| g.id);
        let before = (self.rt.intent_serial(), self.rt.pending_id(), self.p.state.serial, self.p.state.rate, self.st.overlay.clone());
        let answer = self.command_raw(name, arg);
        let still = |s: &Self| g.is_some() && s.st.listen.active.as_ref().map(|x| x.id) == g;
        if still(self) && (self.rt.intent_serial() != before.0 || self.rt.pending_id() != before.1 || self.p.state.serial != before.2 || self.st.overlay != before.4) {
            // 同一 walk 实体可能被新请求显式指定为相同数值的 rate；此时已归新 walk 所有
            if name == "walk" && answer == json!(true) && self.p.sequence.as_ref().is_some_and(|q| q.pending.is_none()) && self.rt.intent().is_some_and(|i| i.kind == "walk") {
                let s = self.p.state.serial;
                self.st.listen.active.as_mut().unwrap().rates.retain(|x| x.0 != s);
            }
            self.listen_finish("replaced", Some(name));
        }
        // 拒绝的 turn 不取消倾听期限；若只调整了同一行走的速率，重新按原预算接管
        if name == "turn" && still(self) && self.p.state.serial == before.2 && self.p.state.rate != before.3 {
            self.listen_apply();
        }
        answer
    }

    fn listen_begin(&mut self, arg: &Map<String, Value>) -> bool {
        let start = self.host.clock();
        if let Some(g) = self.st.listen.active.as_mut() {
            g.repeated += 1;
            return true;
        }
        if !self.st.ready {
            return self.no("倾听预算需要已就绪的真实挂载");
        }
        if self.st.overlay.as_ref().is_some_and(|o| o != "debug") {
            let reason = "姿势交互中，须先完成真实Lua退出握手";
            self.st.listen.last = Some(("unsupported".into(), Some(reason.into())));
            return self.no(reason);
        }
        // 语音一轮开始：用户直接互动，等着的反馈动作不要了（见 host.rs FEEDBACK_EXPIRE_MS）
        self.st.fb_queue.clear();
        self.st.hold = None; // PRO-565：语音一轮开始，持续姿势（拿纸）结束，倾听预算按姿势内动作的老路收
        // 被叫（11-12，listen_start 带 called）：在做动作或姿势时按快路回候命，倾听姿势排在后面（见 host.rs interrupt_called）
        match self.called_opts(arg) {
            Err(()) => return false,
            Ok(Some(c)) => {
                self.called_lead_in(c);
            }
            Ok(None) => {}
        }
        let has_policy = self.rt.catalog.set.get(pk::CANCEL_POLICY).and_then(|m| m.get(&self.p.state.name)).is_some_and(|v| crate::face::truthy(Some(v)));
        // 姿势内动作（#236）没登记取消接续的：被叫时接不上退出段就让它播完回停住（called_lead_in），不按默认退回收（带道具的段对不上候命，会被拒）
        if self.p.sequence.is_none() && self.rt.pose_name().is_none() && self.rt.logical().is_action() && !has_policy && !self.pose_action_waits() {
            let r = with_rt!(self, |rt, p, up| rt.cancel(p, 160.0, up));
            let ok = r.as_ref().is_ok_and(|v| v["ok"] == json!(true));
            if !ok {
                let reason = match r {
                    Ok(v) => v["reason"].as_str().unwrap_or("").to_string(),
                    Err(e) => e.0,
                };
                self.st.listen.last = Some(("unsupported".into(), Some(reason.clone())));
                return self.no(&reason);
            }
        }
        self.st.listen.serial += 1;
        let id = self.st.listen.serial;
        self.st.listen.active = Some(Gate { id, deadline: start + 1000.0, target: None, prepared: false, rates: vec![], max_rate: 1.0, intent_serial: 0, walk_rate: None, repeated: 0, changes: 0 });
        self.st.reason = None;
        self.st.microtasks.push_back(Microtask::ListenPrepare { id });
        true
    }

    pub(crate) fn listen_prepare(&mut self, id: u64) {
        if self.st.listen.active.as_ref().map(|g| g.id) != Some(id) || self.st.destroyed {
            return;
        }
        let _ = self.host.clock();
        let target = self.target_pose();
        self.st.listen.active.as_mut().unwrap().target = Some(target.clone());
        if self.st.overlay.as_deref() == Some("debug") {
            self.st.listen.internal = true;
            self.try_pose(None);
            self.st.listen.internal = false;
        }
        if self.st.overlay.is_some() {
            self.listen_finish("unsupported", Some("real overlay requires Lua exit handshake"));
            return;
        }
        let already = self.rt.pose_name() == Some(target.as_str()) && (self.rt.phase() == Phase::Enter || self.rt.phase() == Phase::Stay);
        if self.p.sequence.is_some() {
            let wr = self.p.sequence.as_ref().unwrap().stop_plan.as_ref().map(|s| s.original_rate).unwrap_or(self.p.state.rate);
            self.st.listen.active.as_mut().unwrap().walk_rate = Some(wr);
            let _ = self.p.stop_walk(true, None, None);
        } else if !already && self.rt.pose_name().is_none() && self.rt.logical().is_action() && !self.pose_action_waits() {
            let r = with_rt!(self, |rt, p, up| rt.cancel(p, 160.0, up));
            let ok = r.as_ref().is_ok_and(|v| v["ok"] == json!(true));
            if !ok {
                let reason = match r {
                    Ok(v) => v["reason"].as_str().unwrap_or("").to_string(),
                    Err(e) => e.0,
                };
                self.listen_finish("unsupported", Some(&reason));
                return;
            }
        }
        let called = if target != "候命" { self.st.called_rate.take() } else { None };
        let r = with_rt!(self, |rt, p, up| match called {
            Some(c) => rt.pose_prep(p, &target, Some(c), Some(c), up),
            None => rt.pose(p, &target, up),
        });
        if let Err(e) = r {
            self.listen_finish("failed", Some(&e.0));
            return;
        }
        let serial = self.rt.intent_serial();
        if let Some(g) = self.st.listen.active.as_mut() {
            g.intent_serial = serial;
            g.prepared = true;
        }
        self.listen_apply();
        self.wake();
    }

    /// apply()：按剩余路径重算倍速
    pub(crate) fn listen_apply(&mut self) {
        let Some(g) = self.st.listen.active.as_ref() else { return };
        if !g.prepared {
            return;
        }
        if self.st.destroyed || self.rt.intent_serial() != g.intent_serial || Some(self.target_pose()) != g.target {
            self.listen_finish("replaced", Some("new explicit intent"));
            return;
        }
        let target = g.target.clone().unwrap();
        if self.rt.phase() == Phase::Stay && self.rt.pose_name() == Some(target.as_str()) && self.p.sequence.is_none() {
            self.listen_finish("settled", None);
            return;
        }
        let at = self.host.clock();
        let list = self.listen_parts();
        let g = self.st.listen.active.as_ref().unwrap();
        let budget = g.deadline - at;
        let Some(factor) = fit(&list, budget) else {
            self.listen_finish("limited", Some("legal source cap or deadline prevents complete path budget"));
            return;
        };
        let Some(part) = list.first() else { return };
        let rate = crate::jsmath::min(part.max, crate::jsmath::max(part.min, factor));
        let serial = self.p.state.serial;
        if (self.p.state.rate - rate).abs() > EPS {
            let _ = self.p.set_rate(rate);
            let g = self.st.listen.active.as_mut().unwrap();
            if let Some(r) = g.rates.iter_mut().find(|x| x.0 == serial) {
                r.1.applied = rate;
            }
            g.changes += 1;
        }
        let g = self.st.listen.active.as_mut().unwrap();
        g.max_rate = crate::jsmath::max(g.max_rate, rate);
    }

    /// parts(g)：从现在到目标姿势停住要播的各段
    fn listen_parts(&mut self) -> Vec<Part> {
        // 姿势内动作（#236）播着、后面排着倾听姿势：播完先回这个姿势停住、再播它的退出（Runtime::settle_after_pose_action），退出也算进去
        let pose_action = self.table_action_pose();
        let pack = &self.model.pack;
        let (s_serial, s_rate, s_name, s_t, s_loop) = (self.p.state.serial, self.p.state.rate, self.p.state.name.clone(), self.p.state.t, self.p.state.looped);
        let a_ms = self.p.animation().ms;
        let a_max = self.p.state.internal.as_ref().and_then(|c| c.max_rate);
        let g = self.st.listen.active.as_mut().unwrap();
        let walk_rate = g.walk_rate;
        let has_seq = self.p.sequence.is_some();
        if !g.rates.iter().any(|x| x.0 == s_serial) {
            let original = if has_seq { walk_rate.unwrap_or(s_rate) } else { s_rate };
            g.rates.push((s_serial, RateRec { original, applied: s_rate }));
        }
        let original = g.rates.iter().find(|x| x.0 == s_serial).unwrap().1.original;
        let target = g.target.clone().unwrap_or_default();
        let mut current = clip_part(a_ms - s_t, a_max, original);
        let mut out = vec![];
        let set = &self.st.set;
        let pose_clip = |pose: &str, kind: &str| set.get(pk::POSE).and_then(|p| p.get(pose)).and_then(|p| p.get(kind)).and_then(|v| v.as_str()).map(String::from);
        let pack_part = |name: &str, span: Option<f64>, base: f64| -> Option<Part> {
            let a = pack.animation(name)?;
            Some(clip_part(span.unwrap_or(a.ms), None, base))
        };
        if let Some(q) = self.p.sequence.as_ref() {
            let turn = if q.turn { pack.animation(&format!("{}转出", q.prefix)).map(|a| a.ms).filter(|m| *m != 0.0).unwrap_or(0.0) } else { 0.0 };
            if q.returning {
                current.span = a_ms - s_t + if q.return_after.is_some() { turn } else { 0.0 };
            } else if s_name == format!("{}循环", q.prefix) {
                let next = q.entries.iter().copied().find(|x| *x >= s_t - 1e-8).unwrap_or(q.entries[0]);
                let wait = if next >= s_t - 1e-8 { crate::jsmath::max(0.0, next - s_t) } else { a_ms - s_t + next };
                let stop_ms = pack.animation(&format!("{}收步.{}", q.prefix, super::player::js_num(next))).map(|a| a.ms).unwrap_or(f64::NAN);
                current.span = wait + stop_ms + turn;
            } else if s_name.starts_with(&format!("{}收步.", q.prefix)) {
                current.span = a_ms - s_t + turn;
            }
            current.max = crate::jsmath::max(4.0, current.min);
            out.push(current);
            if let Some(n) = pose_clip(&target, pk::POSE_ENTER) {
                if let Some(p) = pack_part(&n, None, 1.0) {
                    out.push(p);
                }
            }
            return out;
        }
        if !s_loop {
            out.push(current);
        }
        let route_parts = |out: &mut Vec<Part>| {
            for v in self.rt.route() {
                if v.looped == Some(true) {
                    continue;
                }
                let base = v.rate.unwrap_or(1.0);
                match &v.internal {
                    Some(c) => out.push(clip_part(c.anim.ms, c.max_rate, base)),
                    None => {
                        if let Some(p) = pack_part(&v.clip, None, base) {
                            out.push(p)
                        }
                    }
                }
            }
        };
        if self.rt.has_pending() {
            if self.rt.active_cancel.as_ref().is_some_and(|c| c.state == "running") {
                route_parts(&mut out);
            } else if let Some(pn) = self.rt.pose_name().filter(|_| self.rt.phase() != Phase::Exit).or(pose_action.as_deref()) {
                if let Some(n) = pose_clip(pn, pk::POSE_EXIT) {
                    if let Some(p) = pack_part(&n, None, 1.0) {
                        out.push(p);
                    }
                }
            }
            if let Some(n) = pose_clip(&target, pk::POSE_ENTER) {
                if let Some(p) = pack_part(&n, None, 1.0) {
                    out.push(p);
                }
            }
        } else {
            route_parts(&mut out);
        }
        out
    }

    /// finish(status, reason)
    pub(crate) fn listen_finish(&mut self, status: &str, reason: Option<&str>) {
        let Some(g) = self.st.listen.active.take() else { return };
        let serial = self.p.state.serial;
        if let Some(r) = g.rates.iter().find(|x| x.0 == serial) {
            if (self.p.state.rate - r.1.applied).abs() < EPS {
                let _ = self.p.set_rate(r.1.original);
            }
        }
        let _ = self.host.clock();
        if let Some(why) = reason {
            if ["limited", "unsupported", "failed"].contains(&status) {
                self.no(why);
            }
        }
        self.st.listen.last = Some((status.into(), reason.map(String::from)));
    }
}

#[allow(dead_code)]
fn _use(_: &Up) {}
