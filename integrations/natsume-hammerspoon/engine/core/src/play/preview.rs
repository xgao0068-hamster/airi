//! 动作预览（PRO-671，夏目设置「动作预览」页和 hs 的 natsume.preview 走的同一条路）：
//!
//! - `段表`：回报一次 `{type:'clips', 段:[{名, 毫秒, 循环, 动作:[…], 姿势:[…], 走}]}`，包里全部段，按包里的顺序；
//!   `动作` / `姿势` 是动作集里用到这一段的动作名、姿势名（Lua 拿它和启用名单比，标「未接入」），`走` = 走路用的段。
//!   宿主（shell.json「返场段」）声明的返场段归到它的姿势（#280，返场段不在动作集里）。
//!   宿主（shell.json「姿势直转」）声明的直转段归到它的从姿势和到姿势（PRO-564，也不在动作集里）。
//! - `试段 {name, speed?, loop?}`：不看启用名单，在桌面上当场播包里任意一段。先收当前姿势（有退出就播），段按 speed 倍速播，
//!   loop 时一直循环到 `停段`。播的时候是一层叠加（覆盖「preview」）：状态机换状态不换姿势、动作和反馈不插进来、走路白走、
//!   world / place 不复位。播完（或 `停段`）马上接回原来的样子：坐在窗口边上的回坐姿，其余回状态机这会儿要的姿势。
//!   播放中再来一次 `试段`：直接换成新的一段，不叠两段。开始、播完、停下、做不了都回报 `{type:'preview', state, 名, …}`。
//! - 预览中来了拎起、躲边、坐 / 站、悬空、试动作、试姿势：先结束预览（回报 stopped），再照常做那件事；reset 同样清掉预览。
use crate::pack_keys as pk;
use super::host::{with_rt, Eng, Up};
use super::runtime::Phase;
use serde_json::{json, Map, Value};
use std::collections::BTreeSet;

/// 正在预览的那一段
pub(crate) struct Preview {
    pub clip: String,
    pub looped: bool,
    /// 开始前的叠加（None，或坐着时的「sit」）：结束时还原
    pub overlay: Option<String>,
    /// 坐着时开始前的姿势（坐窗口边沿……）：结束时回到它
    pub back: Option<String>,
}

/// 会打断预览的指令：先收掉预览再照常做
pub(crate) const PREVIEW_BREAKERS: [&str; 6] = ["lead", "edge", "sit", "air", "tryAction", "tryPose"];

/// 动作集里所有字符串（递归）
fn strings<'a>(v: &'a Value, out: &mut Vec<&'a str>) {
    match v {
        Value::String(s) => out.push(s),
        Value::Array(a) => a.iter().for_each(|x| strings(x, out)),
        Value::Object(m) => m.values().for_each(|x| strings(x, out)),
        _ => {}
    }
}

impl Eng<'_> {
    pub(crate) fn previewing(&self) -> bool {
        self.st.preview.is_some()
    }

    /// 段表：包里全部段和动作集里哪些动作、姿势、走路用到它
    pub(crate) fn clip_table(&self) -> Value {
        let pack = &self.model.pack;
        let set = &self.st.set;
        let n = pack.animations.len();
        let mut acts: Vec<BTreeSet<String>> = vec![BTreeSet::new(); n];
        let mut poses: Vec<BTreeSet<String>> = vec![BTreeSet::new(); n];
        let mut walk = vec![false; n];
        let mark = |v: &Value, f: &mut dyn FnMut(usize)| {
            let mut s = vec![];
            strings(v, &mut s);
            for c in s {
                if let Some(&i) = pack.anim_index.get(c) {
                    f(i);
                }
            }
        };
        for (kind, sets) in [(pk::ACTION, &mut acts), (pk::POSE, &mut poses)] {
            if let Some(Value::Object(m)) = set.get(kind) {
                for (name, entry) in m {
                    mark(entry, &mut |i| {
                        sets[i].insert(name.clone());
                    });
                }
            }
        }
        // 参数绑定（电池红绿、电子钟）：值里的段归触发它的动作
        if let Some(Value::Object(m)) = set.get(pk::PARAMETER_BINDINGS) {
            for (kind, b) in m {
                let triggers: Vec<String> = match b.get(pk::TRIGGER_ACTIONS) {
                    Some(Value::Array(a)) => a.iter().filter_map(|x| x.as_str().map(String::from)).collect(),
                    _ if kind == "电池" => vec!["接上电源".into()],
                    _ => vec![],
                };
                if let Some(v) = b.get(pk::PARAMETER_VALUES) {
                    mark(v, &mut |i| acts[i].extend(triggers.iter().cloned()));
                }
            }
        }
        if let Some(w) = set.get(pk::WALK) {
            mark(w, &mut |i| walk[i] = true);
        }
        for (i, (name, _)) in pack.animations.iter().enumerate() {
            if name.starts_with("走.") || name.starts_with("局部.走.") {
                walk[i] = true;
            }
        }
        // 返场段（#280）：不在动作集里，由宿主（shell.json「返场段」）声明，再进这个姿势时播它，归到这个姿势。
        // 放在取消接续前面：返场段下登记的接续段也跟着它归过去
        if let Some(Value::Object(m)) = set.get(pk::POSE) {
            for name in m.keys() {
                if let Some(&i) = self.host.pose_return(name).and_then(|c| pack.anim_index.get(&c)) {
                    poses[i].insert(name.clone());
                }
            }
            // 姿势直转（PRO-564）：也不在动作集的「姿势」里，由宿主（shell.json「姿势直转」）声明，停在从姿势时直转到到姿势播它，
            // 归到从姿势和到姿势（PRO-671）。同样放在取消接续前面
            for from in m.keys() {
                for to in m.keys().filter(|t| *t != from) {
                    if let Some(&i) = self.host.pose_link(from, to).and_then(|c| pack.anim_index.get(&c)) {
                        poses[i].insert(from.clone());
                        poses[i].insert(to.clone());
                    }
                }
            }
        }
        // 取消接续：登记在某段下的接续段跟着那段走（那段接进了日常，它的取消也算接进了）
        if let Some(Value::Object(m)) = set.get(pk::CANCEL_POLICY) {
            for (from, v) in m {
                let Some(&k) = pack.anim_index.get(from.as_str()) else { continue };
                let (a, p, w) = (acts[k].clone(), poses[k].clone(), walk[k]);
                mark(v, &mut |i| {
                    if i != k {
                        acts[i].extend(a.iter().cloned());
                        poses[i].extend(p.iter().cloned());
                        walk[i] |= w;
                    }
                });
            }
        }
        let rows: Vec<Value> = pack
            .animations
            .iter()
            .enumerate()
            .map(|(i, (name, a))| json!({"name": name, "ms": a.ms, "loop": a.looped, "actions": acts[i], "poses": poses[i], "walk": walk[i]}))
            .collect();
        Value::Array(rows)
    }

    /// 段表那条指令：回报整张表，返回段数
    pub(crate) fn send_clip_table(&mut self) -> Value {
        let t = self.clip_table();
        let n = t.as_array().map_or(0, Vec::len);
        self.host.send(json!({"type": "clips", "segment": t}));
        json!(n)
    }

    fn preview_no(&mut self, name: &str, why: &str) -> bool {
        self.host.send(json!({"type": "preview", "state": "no", "name": name, "why": why}));
        self.no(why)
    }

    /// 试段 {name, speed?, loop?}
    pub(crate) fn preview_start(&mut self, o: &Map<String, Value>) -> bool {
        let name = o.get("name").and_then(Value::as_str).unwrap_or("").to_string();
        let Some(ms) = self.model.pack.animation(&name).map(|a| a.ms) else {
            return self.preview_no(&name, &format!("包里没有这一段：{name}"));
        };
        let rate = match o.get("speed") {
            None | Some(Value::Null) => 1.0,
            Some(v) => v.as_f64().unwrap_or(f64::NAN),
        };
        if !(rate.is_finite() && rate > 0.0) {
            return self.preview_no(&name, "倍速必须为有限正数");
        }
        let looped = crate::face::truthy(o.get("loop"));
        // 已经在预览：直接换段，开始前的样子沿用最早那次的
        let (overlay, back) = match self.st.preview.take() {
            Some(pv) => (pv.overlay, pv.back),
            None => {
                let why = if self.p.sequence.is_some() || self.st.walking {
                    Some("在走")
                } else if self.st.ext_gesture.is_some() {
                    Some("扩框动作中")
                } else if self.st.paste_card.is_some() {
                    Some("在接卡")
                } else if self.st.exit_overlay.is_some() {
                    Some("姿势交互正在退出")
                } else {
                    None
                };
                if let Some(why) = why {
                    return self.preview_no(&name, why);
                }
                match self.st.overlay.as_deref() {
                    None | Some("debug") => (None, None),
                    Some("sit") if self.rt.phase() == Phase::Stay => (Some("sit".to_string()), self.rt.pose_name().map(String::from)),
                    Some("sit") => return self.preview_no(&name, "还没坐稳"),
                    Some(_) => return self.preview_no(&name, "姿势交互中"),
                }
            }
        };
        self.st.overlay = Some("preview".into());
        self.st.preview = Some(Preview { clip: name.clone(), looped, overlay, back });
        let r = with_rt!(self, |rt, p, up| rt.preview_clip(p, &name, rate, looped, up));
        if let Err(e) = r {
            // 播不起来：当没开始过，回到原来的样子
            self.preview_end("stopped");
            return self.preview_no(&name, &e.0);
        }
        self.wake();
        self.host.send(json!({"type": "preview", "state": "start", "name": name, "ms": ms, "speed": rate, "loop": looped}));
        true
    }

    /// 结束预览、接回原来的样子；state = done（播完）/ stopped（停段、被打断）。没在预览返回 false
    pub(crate) fn preview_end(&mut self, state: &str) -> bool {
        let Some(pv) = self.st.preview.take() else { return false };
        self.st.overlay = pv.overlay.clone();
        let back = match (pv.overlay.as_deref(), pv.back) {
            (Some(_), Some(b)) => b,
            _ => self.target_pose(),
        };
        let r = with_rt!(self, |rt, p, up| rt.preview_back(p, &back, up));
        if let Err(e) = r {
            self.no(&e.0);
        }
        self.wake();
        self.host.send(json!({"type": "preview", "state": state, "name": pv.clip}));
        true
    }

    /// 一段播完时：是预览的那一段（不是它前面先收的姿势退出）就结束预览。返回 true = 处理了
    pub(crate) fn preview_complete(&mut self, name: &str) -> bool {
        let mine = self.st.preview.as_ref().is_some_and(|pv| !pv.looped && pv.clip == name);
        // 先收的退出段和预览段同名（在托腮里预览 姿势.托腮.退出）时，它播完 Runtime 已经接着开始了预览段：看播放器是不是真的播完了
        if !mine || !self.p.state.completed || self.p.state.name != name || !self.rt.route().is_empty() {
            return false;
        }
        self.preview_end("done")
    }

    /// reset 清掉了覆盖：预览也就没了，告诉 Lua 一声
    pub(crate) fn preview_dropped(&mut self) {
        if let Some(pv) = self.st.preview.take() {
            self.host.send(json!({"type": "preview", "state": "stopped", "name": pv.clip}));
        }
    }
}

