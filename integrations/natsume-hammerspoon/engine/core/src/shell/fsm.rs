//! 页面状态机（宿主页 语音助手/走路阶段/控制/状态机2.js 逐条移植）和它的三个驱动（驱动.js 的 反应 / 手臂 / 关键帧）。
//! 只搬正面那一半：走路、转向由动作引擎做（走路状态 walk_* 现在没人触发；真来了规划不出路，记「拒绝 没有可用路径」）。
//!
//! JS 的 `async #运行()` 用「等哪个驱动」记下来（[`Await`]），驱动做完（或被打断）时排一个微任务接着跑，
//! 和 `await this.cur.promise` 的时机一样（做完那一刻排队，当前任务跑完才接着）。
use super::arm::{self, Seg};
use super::config::ShellConfig;
use super::{Await, BackSpec, Cx, Driver, Goal, Micro, Off, Task};
use serde_json::{Map, Value};

#[derive(Default, Clone)]
pub(crate) struct Opts {
    pub automatic: bool,
    pub inspect: bool,
    pub immediate: bool,
    pub cause: String,
    pub reply_pose: Option<String>,
    /// 返场请求（#280，见 Goal.again）
    pub again: bool,
}

/// 段名(s)
pub(crate) fn seg_name(cfg: &ShellConfig, s: &Seg) -> String {
    format!("{} → {}", s.kind(), cfg.pose_name(&s.to))
}

impl Cx {
    fn publish(&self) {
        self.report();
    }
    fn log(&self, event: &str, reason: &str) {
        {
            let mut p = self.p();
            let t = super::js_round(p.clock.t);
            p.fsm.history.push_back((t, event.to_string(), reason.to_string()));
            if p.fsm.history.len() > 80 {
                p.fsm.history.pop_front();
            }
        }
        self.publish();
    }

    /// cancel()：硬中止（减弱动态效果用）
    pub(crate) fn fsm_cancel(&self) {
        let cur = {
            let mut p = self.p();
            p.fsm.epoch += 1;
            p.fsm.goal_id += 1;
            p.fsm.cur
        };
        if let Some(c) = cur {
            self.driver_end(c, false);
        }
        {
            let mut p = self.p();
            p.fsm.cur = None;
            p.fsm.running = false;
        }
        self.cancel_talk();
    }

    /// dispatch(event, payload)；payload None = `{turnId: 当前轮次}`
    pub(crate) fn dispatch(&self, event: &str, payload: Option<&Value>) -> bool {
        let Some(e) = self.cfg.event(event).cloned() else {
            self.log("拒绝事件", &format!("未知事件 {event}"));
            return false;
        };
        let turn = self.p().fsm.turn_id;
        if super::truthy(e.get("receipt")) {
            let ok = match payload {
                None => true,
                Some(p) => p.get("turnId").and_then(|x| x.as_f64()).is_some_and(|x| x == turn as f64),
            };
            if !ok {
                self.log("丢弃旧回执", event);
                return false;
            }
        }
        let target = self.p().fsm.target.clone();
        let from: Vec<&str> = e.get("source").and_then(|x| x.as_array()).map(|a| a.iter().filter_map(|x| x.as_str()).collect()).unwrap_or_default();
        if !from.contains(&"*") && !from.contains(&target.as_str()) {
            self.log("拒绝事件", &format!("{event} 不适用于 {target}"));
            return false;
        }
        let to = e.get("to").and_then(|x| x.as_str()).unwrap_or("").to_string();
        let kind = if super::truthy(e.get("auto")) {
            "自动"
        } else if super::truthy(e.get("newTurn")) {
            "用户发起"
        } else if super::truthy(e.get("receipt")) {
            "回执"
        } else {
            "交互"
        };
        let prio = |id: &str| self.cfg.state(id).and_then(|s| s.get("priority")).and_then(|x| x.as_f64()).filter(|x| *x != 0.0 && !x.is_nan()).unwrap_or(0.0);
        if kind == "交互" && prio(&target) > prio(&to) {
            self.log("拒绝事件", &format!("{event} 低于当前工作"));
            return false;
        }
        if super::truthy(e.get("newTurn")) {
            self.p().fsm.turn_id += 1;
        }
        let cause = e.get("name").map(|x| x.as_str().map(String::from).unwrap_or_else(|| crate::pack::js_to_string(x))).unwrap_or_else(|| "undefined".into());
        // 语音姿势（PRO-564）：麦克风真开始收音的这一轮，listen_start 摆「侧耳听」，同一轮松手的 listen_end 摆「等字」；
        // 状态仍是 listen / think。别的事件（取消、识别失败、执行开始……）把这一轮的记号清掉
        let ear = payload.and_then(|p| p.get("ear")).is_some_and(|x| super::truthy(Some(x)));
        let reply_pose = match event {
            "listen_start" => {
                self.p().fsm.ear_turn = ear;
                if ear { self.cfg.voice_pose("listen_start").map(str::to_owned) } else { None }
            }
            "listen_end" => {
                let had = std::mem::take(&mut self.p().fsm.ear_turn);
                if had { self.cfg.voice_pose("listen_end").map(str::to_owned) } else { None }
            }
            _ => {
                self.p().fsm.ear_turn = false;
                None
            }
        };
        self.request(&to, Opts { automatic: super::truthy(e.get("auto")), immediate: super::truthy(e.get("immediate")), cause, reply_pose, ..Default::default() })
    }

    /// request(id, options)
    pub(crate) fn request(&self, id: &str, o: Opts) -> bool {
        let Some(s) = self.cfg.state(id).cloned() else {
            self.log("拒绝", &format!("未知状态 {id}"));
            return false;
        };
        if o.automatic {
            let busy = {
                let p = self.p();
                !(p.fsm.state == "idle" || p.fsm.state == "wait") || p.fsm.phase != "稳态" || p.fsm.target != p.fsm.state
            };
            if busy {
                self.log("忽略", "工作中不接受自动待机");
                return false;
            }
        }
        let reduced = self.p().reduced;
        let walk = super::truthy(s.get("walkDirection"));
        if walk && reduced {
            self.log("拒绝", "减少动态效果下不走动");
            return false;
        }
        let pose = s.get("poses").map(|x| x.as_str().map(String::from).unwrap_or_else(|| crate::pack::js_to_string(x))).unwrap_or_else(|| "undefined".into());
        let cause = if o.cause.is_empty() { "请求".to_string() } else { o.cause.clone() };
        let mut goal = Goal { id: id.to_string(), pose, reply_pose: o.reply_pose, again: o.again, walk, automatic: o.automatic, inspect: o.inspect, immediate: o.immediate, cause, reaction: 0.0, reaction_done: false, gid: 0, s };
        let mut plan = self.plan(&goal);
        let Some(mut pl) = plan.take() else {
            self.log("拒绝", "没有可用路径");
            return false;
        };
        let pending = pl.iter().any(|x| x.pending_art);
        if pending && o.automatic {
            self.log("暂缓", "自动待机不使用待补画路径");
            return false;
        }
        let spare = goal.s.get("fallbackPose").filter(|x| super::truthy(Some(x))).map(|x| x.as_str().map(String::from).unwrap_or_else(|| crate::pack::js_to_string(x)));
        if pending && !o.inspect {
            if let Some(sp) = spare {
                goal.pose = sp;
                match self.plan(&goal) {
                    Some(p2) => pl = p2,
                    None => {
                        self.log("暂缓", "备用姿势没有可用路径");
                        return false;
                    }
                }
            }
        }
        let s_pose = goal.s.get("poses").and_then(|x| x.as_str()).unwrap_or("");
        let note = if goal.pose != s_pose { format!("道具收放待补画，运行使用{}", self.cfg.pose_name(&goal.pose)) } else { String::new() };
        // 站着（没在走）：不是「立即」、没减弱动态时先慢半拍
        goal.reaction = if !goal.immediate && !reduced { self.cfg.reaction_ms } else { 0.0 };
        let (gid, cause, state) = {
            let mut p = self.p();
            p.fsm.goal_id += 1;
            goal.gid = p.fsm.goal_id;
            p.fsm.target = id.to_string();
            p.fsm.route = pl;
            p.fsm.note = note;
            p.fsm.phase = if goal.reaction != 0.0 { "反应半拍".into() } else { "姿势过渡".into() };
            let r = (goal.gid, goal.cause.clone(), p.fsm.state.clone());
            p.fsm.goal = Some(goal);
            r
        };
        self.log(&cause, &format!("{state} → {id}"));
        let (has_reaction, s_expr, line, speaking) = {
            let p = self.p();
            let g = p.fsm.goal.as_ref().unwrap();
            (
                g.reaction != 0.0,
                g.s.get("expression").and_then(|x| x.as_str()).map(String::from),
                g.s.get("reply").filter(|x| super::truthy(Some(x))).map(|x| x.as_str().map(String::from).unwrap_or_else(|| crate::pack::js_to_string(x))),
                super::truthy(g.s.get("speaking")),
            )
        };
        if !has_reaction {
            self.p().fsm.expr = s_expr;
        }
        if let (Some(l), false) = (&line, speaking) {
            self.say_box(l);
        } else if !speaking {
            self.say_box("");
        }
        // new Promise(...) 的同步部分
        if reduced {
            self.fsm_cancel();
            self.p().fsm.goal_id = gid;
            self.instant();
            return true;
        }
        let cur = self.p().fsm.cur;
        if let Some(c) = cur {
            // 软打断：反应、手臂、关键帧立即停在实时位置
            self.driver_end(c, false);
        }
        let (running, epoch) = {
            let p = self.p();
            (p.fsm.running, p.fsm.epoch)
        };
        if !running {
            self.p().fsm.running = true;
            self.run_loop(epoch, true);
        }
        true
    }

    /// body.规划(goal)：只有正面——从当前姿势到目标姿势的手部段；走路目标规划不出路
    fn plan(&self, goal: &Goal) -> Option<Vec<Seg>> {
        if goal.walk {
            return None;
        }
        let p = self.p();
        arm::hand_segments(&self.cfg, &p.body.pose, &goal.pose, p.body.arm.as_ref())
    }

    /// #运行(epoch) 循环开头（first = 还没过这一轮的反应半拍）：跑到下一个 await 或结束
    fn run_loop(&self, epoch: u64, first: bool) {
        if self.p().fsm.epoch != epoch {
            self.p().fsm.running = false;
            return;
        }
        let (gid, reaction, reaction_done) = {
            let p = self.p();
            let g = p.fsm.goal.as_ref().unwrap();
            (g.gid, g.reaction, g.reaction_done)
        };
        if reaction != 0.0 && first && !reaction_done {
            let d = self.driver_reaction(reaction);
            self.p().fsm.cur = Some(d);
            self.publish();
            self.await_driver(Await { epoch, driver: d, reaction_gid: Some(gid), seg: None });
            return;
        }
        self.after_reaction(epoch, gid);
    }

    /// 循环里 first = false 的那部分：按当前目标规划、跑第一段（await），或者到了
    fn after_reaction(&self, epoch: u64, gid: u64) {
        let plan = {
            let p = self.p();
            let g = p.fsm.goal.as_ref().unwrap();
            if g.walk {
                None
            } else {
                arm::hand_segments(&self.cfg, &p.body.pose, &g.pose, p.body.arm.as_ref())
            }
        };
        self.p().fsm.route = plan.clone().unwrap_or_default();
        let plan = match plan {
            Some(pl) if !pl.is_empty() => pl,
            other => {
                self.p().fsm.running = false;
                self.arrive(gid, if other.is_some() { "" } else { "没有可用路径" });
                return;
            }
        };
        let seg = plan[0].clone();
        let expr = {
            let mut p = self.p();
            p.fsm.phase = "姿势过渡".into();
            p.fsm.goal.as_ref().unwrap().s.get("expression").and_then(|x| x.as_str()).map(String::from)
        };
        // 正面朝向、不是走路段：表情跟上目标
        self.p().fsm.expr = expr;
        let d = self.driver_start(&seg);
        {
            let mut p = self.p();
            p.fsm.cur = Some(d);
            p.fsm.cur_seg = Some(seg.clone());
        }
        self.publish();
        self.await_driver(Await { epoch, driver: d, reaction_gid: None, seg: Some(seg) });
    }

    /// await this.cur.promise：驱动已经做完就马上排微任务，否则做完时排
    fn await_driver(&self, a: Await) {
        let done = self.p().drivers.get(&a.driver).and_then(|d| d.done);
        match done {
            Some(ok) => self.micro_resume(a, ok),
            None => self.p().fsm.awaiting = Some(a),
        }
    }
    fn micro_resume(&self, a: Await, ok: bool) {
        self.micro_push(Micro::Resume(a, ok));
    }

    /// await 之后接着跑
    pub(crate) fn resume(&self, a: Await, ok: bool) {
        {
            let mut p = self.p();
            p.fsm.cur = None;
            if a.seg.is_some() {
                p.fsm.cur_seg = None;
            }
        }
        if self.p().fsm.epoch != a.epoch {
            return;
        }
        if let Some(gid) = a.reaction_gid {
            let same = self.p().fsm.goal.as_ref().is_some_and(|g| g.gid == gid);
            if !same {
                return self.run_loop(a.epoch, true);
            }
            self.p().fsm.goal.as_mut().unwrap().reaction_done = true;
            if !ok {
                return self.run_loop(a.epoch, true);
            }
            {
                let mut p = self.p();
                let e = p.fsm.goal.as_ref().unwrap().s.get("expression").and_then(|x| x.as_str()).map(String::from);
                p.fsm.expr = e;
                p.fsm.phase = "姿势过渡".into();
            }
            self.show();
            let gid = self.p().fsm.goal.as_ref().unwrap().gid;
            self.after_reaction(a.epoch, gid);
            return;
        }
        let seg = a.seg.unwrap();
        self.log(if ok { "完成段" } else { "中止段" }, &seg_name(&self.cfg, &seg));
        // 接着下一轮（first = false）
        if self.p().fsm.epoch != a.epoch {
            self.p().fsm.running = false;
            return;
        }
        let gid = self.p().fsm.goal.as_ref().unwrap().gid;
        self.after_reaction(a.epoch, gid);
    }

    /// #到达(goal, why)
    fn arrive(&self, gid: u64, why: &str) {
        let cur_gid = self.p().fsm.goal.as_ref().map(|g| g.gid);
        if cur_gid != Some(gid) {
            return;
        }
        if !why.is_empty() {
            self.log("拒绝", why);
            self.p().fsm.phase = "稳态".into();
            self.publish();
            return;
        }
        let (name, back, speaking, line, hold, bubble_rule, s_expr) = {
            let mut p = self.p();
            let g = p.fsm.goal.as_ref().unwrap();
            let s: &Map<String, Value> = &g.s;
            let back = BackSpec { gid: g.gid, inspect: g.inspect, cause: "" };
            let name = s.get("name").map(|x| x.as_str().map(String::from).unwrap_or_else(|| crate::pack::js_to_string(x))).unwrap_or_else(|| "undefined".into());
            let speaking = super::truthy(s.get("speaking"));
            let line = s.get("reply").filter(|x| super::truthy(Some(x))).map(|x| x.as_str().map(String::from).unwrap_or_else(|| crate::pack::js_to_string(x)));
            let stay = s.get("dwellMs").and_then(|x| x.as_f64()).filter(|x| *x != 0.0 && !x.is_nan());
            let mut hold = stay.unwrap_or(if g.automatic { 4000.0 } else { 0.0 });
            // 行礼等一次性动作会先播完。把剩余的实播时间留给它，回话姿势才有时间进入并停住。
            // 只加在有停留的状态上（hold = 0 是一直停着，#171 study：加上去反而变成「动作播完就回候命」，捧沙漏刚进就退）
            if let (true, Some(pose), Some(engine)) = (hold != 0.0, &g.reply_pose, self.engine.borrow().as_ref()) {
                let player = &engine.player;
                if engine.state.overlay.is_none() && player.running && !player.state.looped && !engine.rt.logical().is_pose_named(pose) {
                    hold += (player.animation().ms - player.elapsed()).max(0.0) / player.state.rate;
                }
            }
            // 气泡自动收起（PRO-684：没听懂、做不到）。带指定姿势的（调试入口 netCycle 的网络未接通）自己发 cancel 收尾，照旧一直停着
            let mut bubble_rule = s.get("bubbleAutoCollapse").and_then(Value::as_object).cloned();
            if bubble_rule.is_some() && g.reply_pose.is_some() {
                bubble_rule = None;
                hold = 0.0;
            }
            let e = s.get("expression").and_then(|x| x.as_str()).map(String::from);
            let id = g.id.clone();
            p.fsm.state = id;
            p.fsm.phase = "稳态".into();
            (name, back, speaking, line, hold, bubble_rule, e)
        };
        self.p().fsm.expr = s_expr;
        self.show();
        self.log("到达", &name);
        let walk = self.p().fsm.goal.as_ref().is_some_and(|g| g.walk);
        if walk {
            self.back(BackSpec { cause: "走动结束", ..back });
            return;
        }
        if speaking {
            let l = line.clone().unwrap_or_default();
            self.say_box(&l);
            // host.speak(s.回话, …)：没有回话时 speak(undefined) 等于空串
            self.speak(&l, Some(BackSpec { cause: "说话结束", ..back }));
        }
        let back = BackSpec { cause: "短暂反应结束", ..back };
        let bubble_open = !self.p().hidden;
        match bubble_rule {
            // 有气泡：等它收起再回；没有气泡的照「停留毫秒」
            Some(rule) if bubble_open => self.wait_bubble(back, &rule),
            _ if hold != 0.0 => {
                self.after(hold, Task::Back(back));
            }
            _ => {}
        }
    }

    /// 回候命（停留到点、念完、走完）
    pub(crate) fn back(&self, b: BackSpec) {
        if b.gid == self.p().fsm.goal_id {
            self.request("wait", Opts { inspect: b.inspect, immediate: true, cause: b.cause.to_string(), ..Default::default() });
        }
    }

    /// #瞬到(goal)：减弱动态效果时直接到
    fn instant(&self) {
        let gid = {
            let mut p = self.p();
            let g = p.fsm.goal.as_ref().unwrap();
            let pose = if self.cfg.front.contains(&g.pose) { g.pose.clone() } else { "wait".to_string() };
            let e = g.s.get("expression").and_then(|x| x.as_str()).map(String::from);
            let gid = g.gid;
            p.body.arm = self.cfg.arm_pose(&pose);
            p.body.pose = pose;
            p.fsm.expr = e;
            gid
        };
        self.show();
        self.arrive(gid, "");
    }

    // ---------------- 驱动 ----------------
    fn new_driver(&self, kind: &'static str) -> u64 {
        let mut p = self.p();
        p.next_driver += 1;
        let id = p.next_driver;
        p.drivers.insert(id, Driver { kind, offs: vec![], done: None, keyframes: Default::default(), arm: None });
        id
    }
    fn driver_on(&self, id: u64, off: Off) {
        if let Some(d) = self.p().drivers.get_mut(&id) {
            d.offs.push(off);
        }
    }
    fn driver_reaction(&self, ms: f64) -> u64 {
        let id = self.new_driver("反应");
        let t = self.after(ms, Task::ReactionDone(id));
        self.driver_on(id, Off::Timer(t));
        id
    }
    fn driver_start(&self, seg: &Seg) -> u64 {
        if seg.arm {
            let id = self.new_driver("手臂");
            let mut p = self.p();
            let start = p.body.arm.or_else(|| self.cfg.arm_pose(&p.body.pose)).unwrap_or([[f64::NAN; 5]; 2]);
            let targets: Vec<_> = if seg.path.is_empty() {
                vec![self.cfg.arm_pose(&seg.to).unwrap_or([[f64::NAN; 5]; 2])]
            } else {
                seg.path.iter().map(|&i| self.cfg.arm_pose(&self.cfg.edges[i].to).unwrap_or([[f64::NAN; 5]; 2])).collect()
            };
            let plan = arm::plan(&start, &targets);
            let sum: f64 = seg.path.iter().fold(0.0, |a, &i| a + self.cfg.edges[i].ms);
            let ms = crate::jsmath::max(460.0, sum * 1.25);
            let t0 = p.clock.t;
            let d = p.drivers.get_mut(&id).unwrap();
            d.arm = Some((plan, ms, t0, seg.to.clone()));
            d.offs.push(Off::Listener(id));
            p.clock.listeners.push(id);
            id
        } else {
            let id = self.new_driver("关键帧");
            self.p().drivers.get_mut(&id).unwrap().keyframes = seg.path.iter().copied().collect();
            self.keyframe_next(id);
            id
        }
    }
    fn keyframe_next(&self, id: u64) {
        let next = self.p().drivers.get_mut(&id).and_then(|d| d.keyframes.pop_front());
        match next {
            None => self.driver_end(id, true),
            Some(ei) => {
                let ms = self.cfg.edges[ei].ms;
                // 下一条边的目标记在任务里（同 JS 闭包里的 e）
                self.p().drivers.get_mut(&id).unwrap().keyframes.push_front(ei);
                let t = self.after(ms, Task::KeyframeStep(id));
                self.driver_on(id, Off::Timer(t));
            }
        }
    }
    pub(crate) fn keyframe_step(&self, id: u64) {
        let ei = match self.p().drivers.get_mut(&id).and_then(|d| d.keyframes.pop_front()) {
            Some(e) => e,
            None => return,
        };
        let to = self.cfg.edges[ei].to.clone();
        {
            let mut p = self.p();
            p.body.arm = self.cfg.arm_pose(&to);
            p.body.pose = to;
        }
        self.show();
        self.keyframe_next(id);
    }
    /// 手臂驱动的每帧监听
    pub(crate) fn arm_frame(&self, id: u64, t: f64) {
        let r = {
            let p = self.p();
            p.drivers.get(&id).and_then(|d| d.arm.as_ref()).map(|(plan, ms, t0, to)| {
                let q = crate::jsmath::min(1.0, (t - t0) / ms);
                (arm::sample(plan, q), q, to.clone())
            })
        };
        let Some((v, q, to)) = r else { return };
        {
            let mut p = self.p();
            p.body.arm = Some(v);
            p.body.pose = if q == 1.0 { to } else { arm::nearest(&self.cfg, &v) };
        }
        self.show();
        if q == 1.0 {
            self.driver_end(id, true);
        }
    }
    /// end(v)：撤掉驱动登记的定时器和监听，第一次结束时把结果交给在等它的
    pub(crate) fn driver_end(&self, id: u64, ok: bool) {
        let first = {
            let mut p = self.p();
            let Some(d) = p.drivers.get_mut(&id) else { return };
            let offs = std::mem::take(&mut d.offs);
            let first = d.done.is_none();
            if first {
                d.done = Some(ok);
            }
            for o in offs {
                match o {
                    Off::Timer(t) => p.clock.cancel(t),
                    Off::Listener(l) => p.clock.listeners.retain(|x| *x != l),
                }
            }
            first
        };
        if !first {
            return;
        }
        let a = {
            let mut p = self.p();
            match &p.fsm.awaiting {
                Some(a) if a.driver == id => p.fsm.awaiting.take(),
                _ => None,
            }
        };
        if let Some(a) = a {
            self.micro_resume(a, ok);
        }
    }
}
