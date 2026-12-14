//! 外壳给动作引擎的宿主（同宿主页 host-adapter.js 的「宿主」对象，原文在 compare/reference-page/；只是不再读页面 DOM）。
use super::{Cx, ShellOut};
use crate::play::host::{FrameDesc, Host, Snapshot, StatePoses};
use serde_json::{json, Value};
use std::rc::Weak;

pub(crate) struct ShellHost {
    pub cx: Weak<Cx>,
}

impl ShellHost {
    fn cx(&self) -> std::rc::Rc<Cx> {
        self.cx.upgrade().expect("外壳已释放")
    }
}

/// 状态机（状态机2.json）的姿势 → 动作集姿势名（host-adapter.js 的 姿名）；外壳的正面姿势只有这 5 个
fn action_set_pose(p: Option<&Value>) -> Option<String> {
    let name = match p.and_then(|x| x.as_str())? {
        "wait" => "候命",
        "chin" => "托腮",
        "down" => "轻提裙边",
        "process" => "核对账单",
        "tray" => "咖啡托盘",
        _ => return None,
    };
    Some(name.into())
}

impl Host for ShellHost {
    fn send(&mut self, msg: Value) {
        self.cx().out.borrow_mut().push(ShellOut::Msg(msg));
    }
    /// 放窗(x)：两位小数；和现在的位一样就不报
    fn place_window(&mut self, x: f64) {
        let cx = self.cx();
        let x = super::js_round(x * 100.0) / 100.0;
        let changed = {
            let mut p = cx.p();
            if p.pos != Some(x) {
                p.pos = Some(x);
                true
            } else {
                false
            }
        };
        if changed {
            cx.emit(json!({"type": "pos", "x": x}));
        }
    }
    fn window_x(&self) -> f64 {
        let cx = self.cx();
        let p = cx.p();
        p.pos.unwrap_or(p.body.left)
    }
    /// 放人(at)：人物框、锚点一起挪
    fn place_person(&mut self, at: f64) {
        let cx = self.cx();
        let off = cx.cfg.root_offset();
        let mut p = cx.p();
        let d = at - off - p.body.left;
        if d == 0.0 || d.is_nan() {
            return;
        }
        p.body.left += d;
        p.body.anchor_x += d;
    }
    fn root_x(&self) -> f64 {
        let cx = self.cx();
        let left = cx.p().body.left;
        cx.cfg.screen_x(cx.cfg.layout.root_src, left)
    }
    fn foot_root(&self) -> (f64, f64) {
        let cx = self.cx();
        let l = &cx.cfg.layout;
        (cx.cfg.root_offset(), l.box_h - l.safe_bottom)
    }
    fn frame_size(&self) -> (Option<f64>, Option<f64>) {
        let cx = self.cx();
        (Some(cx.cfg.layout.box_w), Some(cx.cfg.layout.box_h))
    }
    fn snapshot(&self) -> Snapshot {
        self.cx().engine_snapshot()
    }
    fn state_poses(&self, state: &str) -> StatePoses {
        let cx = self.cx();
        let v = cx.cfg.sm.get("state").and_then(|x| x.get(state));
        let normal = action_set_pose(v.and_then(|v| v.get("poses")));
        if let Some(pose) = cx.p().fsm.goal.as_ref().filter(|g| g.id == state).and_then(|g| g.reply_pose.clone()) {
            return StatePoses { pose: Some(pose), fallback: normal };
        }
        StatePoses { pose: normal, fallback: action_set_pose(v.and_then(|v| v.get("fallbackPose"))) }
    }
    fn pose_actions(&self, pose: &str) -> Vec<String> {
        self.cx().cfg.pose_actions(pose).to_vec()
    }
    fn pose_kept(&self, pose: &str) -> bool {
        self.cx().cfg.pose_kept(pose)
    }
    fn pose_return(&self, pose: &str) -> Option<String> {
        self.cx().cfg.pose_return(pose).map(str::to_owned)
    }
    fn pose_link(&self, from: &str, to: &str) -> Option<String> {
        self.cx().cfg.pose_link(from, to).map(str::to_owned)
    }
    fn state_again(&self, state: &str) -> bool {
        self.cx().p().fsm.goal.as_ref().is_some_and(|g| g.id == state && g.again)
    }
    fn reduced_motion(&self) -> bool {
        self.cx().p().system_reduced
    }
    fn zoom(&self) -> f64 {
        self.cx().p().zoom.unwrap_or(1.0)
    }
    fn display_dpr(&self) -> f64 {
        let dpr = self.cx().env.borrow().device_pixel_ratio();
        dpr * self.zoom()
    }
    fn now(&mut self) -> f64 {
        self.cx().env.borrow_mut().now()
    }
    fn random(&mut self) -> f64 {
        self.cx().env.borrow_mut().engine_random()
    }
    fn clock(&mut self) -> f64 {
        self.cx().env.borrow_mut().now()
    }
    fn sit_pin_begin(&mut self) {
        self.cx().p().sit_pinned = true;
    }
    fn sit_pin_end(&mut self) {
        self.cx().p().sit_pinned = false;
    }
    fn on_frame(&mut self, frame: &FrameDesc) {
        self.cx().out.borrow_mut().push(ShellOut::Frame(frame.clone()));
    }
    fn on_event(&mut self, e: &Value) {
        self.cx().out.borrow_mut().push(ShellOut::Event(e.clone()));
    }
}
