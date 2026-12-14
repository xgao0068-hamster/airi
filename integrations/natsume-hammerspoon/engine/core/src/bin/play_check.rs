//! 播放调度对照（Rust 侧）：和 compare/play-reference.js 跑同一个脚本（固定步长模拟时钟、同一个假宿主），逐条比日志。
//!   play_check <资源.json> <脚本.json> <Rust日志输出.json> [JS日志.json]
use natsume_core::play::host::{EngineConfig, Eye, FrameDesc, Host, HostEngine, Snapshot, StatePoses};
use natsume_core::{Model, Resource};
use serde_json::{json, Value};
use std::cell::RefCell;
use std::rc::Rc;

const ENGINE_DIR: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../hammerspoon/plugins/动作引擎");
const FOOT_X: f64 = 118.0 * 548.0 / 1075.0;

struct Shared {
    t: f64,
    log: Vec<Value>,
    reduced: bool,
    root_x: f64,
    win_x: Option<f64>,
    snapshot: Snapshot,
    rnd: u32,
    seen_clips: Vec<String>,
}

struct TestHost(Rc<RefCell<Shared>>);

impl Host for TestHost {
    fn send(&mut self, msg: Value) {
        let mut s = self.0.borrow_mut();
        let t = s.t;
        s.log.push(json!({"T": t, "kind": "msg", "msg": msg}));
    }
    fn place_window(&mut self, x: f64) {
        let x = (x * 100.0).round() / 100.0;
        let changed = self.0.borrow().win_x != Some(x);
        if changed {
            self.0.borrow_mut().win_x = Some(x);
            self.send(json!({"type": "pos", "x": x}));
        }
    }
    fn window_x(&self) -> f64 {
        let s = self.0.borrow();
        s.win_x.unwrap_or(s.root_x - FOOT_X)
    }
    fn place_person(&mut self, at: f64) {
        self.0.borrow_mut().root_x = at;
    }
    fn root_x(&self) -> f64 {
        self.0.borrow().root_x
    }
    fn foot_root(&self) -> (f64, f64) {
        (FOOT_X, 141.0)
    }
    fn frame_size(&self) -> (Option<f64>, Option<f64>) {
        (Some(118.0), Some(141.0))
    }
    fn snapshot(&self) -> Snapshot {
        self.0.borrow().snapshot.clone()
    }
    /// 状态机配置（同 play-reference.js 的 SM）
    fn state_poses(&self, state: &str) -> StatePoses {
        let (pose, fallback) = match state {
            "idle" | "speak" => ("候命", None),
            "listen" => ("轻提裙边", Some("候命")),
            "process" => ("核对账单", Some("候命")),
            "coffee" => ("咖啡托盘", Some("候命")),
            "chin" => ("托腮", Some("候命")),
            _ => return StatePoses::default(),
        };
        StatePoses { pose: Some(pose.into()), fallback: fallback.map(String::from) }
    }
    fn reduced_motion(&self) -> bool {
        self.0.borrow().reduced
    }
    fn display_dpr(&self) -> f64 {
        2.0
    }
    fn now(&mut self) -> f64 {
        self.0.borrow().t
    }
    fn clock(&mut self) -> f64 {
        self.0.borrow().t
    }
    fn random(&mut self) -> f64 {
        // 和 JS 侧同一个 LCG（种子 12345）
        let mut s = self.0.borrow_mut();
        s.rnd = s.rnd.wrapping_mul(1664525).wrapping_add(1013904223);
        s.rnd as f64 / 4294967296.0
    }
    fn on_frame(&mut self, f: &FrameDesc) {
        let mut s = self.0.borrow_mut();
        let t = s.t;
        if let Some((id, c)) = &f.clip {
            if !s.seen_clips.contains(id) {
                s.seen_clips.push(id.clone());
                let mut keys = vec![];
                if c.source.is_some() {
                    keys.push("源采样");
                }
                if c.reverse.is_some() {
                    keys.push("反向采样");
                }
                if c.start_pose.is_some() {
                    keys.push("起始姿态");
                }
                if c.inherit_expression.is_some() {
                    keys.push("继承表情");
                }
                keys.sort();
                s.log.push(json!({"T": t, "kind": "clip", "id": id, "ms": c.anim.ms, "keys": keys}));
            }
        }
        let mut v = f.to_json();
        v["T"] = json!(t);
        v["kind"] = json!("frame");
        s.log.push(v);
    }
    fn on_event(&mut self, e: &Value) {
        let mut s = self.0.borrow_mut();
        let t = s.t;
        s.log.push(json!({"T": t, "kind": "event", "e": e}));
    }
}

fn record(e: &mut HostEngine, sh: &Rc<RefCell<Shared>>) {
    let st = e.interface_status();
    let p = &e.player;
    let r = &e.rt;
    let v = json!({
        "kind": "state", "seg": p.state.name, "t": p.state.t, "clipMs": p.state.internal.as_ref().map(|c| c.anim.ms), "loop": p.state.looped, "rate": p.state.rate,
        "running": p.running, "world": p.world_position(), "base": p.base, "faceElapsed": p.face_elapsed, "walk": p.sequence.is_some(),
        "logical": r.logical(), "phase": r.phase(), "pose": r.pose_name(), "route": r.route().iter().map(|x| x.clip.clone()).collect::<Vec<_>>(),
        "pending": r.has_pending(), "overlay": e.state.overlay, "walking": e.state.walking, "cancel": r.active_cancel.as_ref().map(|c| c.state.clone()),
        "activity": st["activity"], "actions": st["actions"], "poses": st["poses"], "playing": st["playing"], "lastReason": st["lastReason"], "根位": sh.borrow().root_x,
    });
    let mut s = sh.borrow_mut();
    let mut v = v;
    v["T"] = json!(s.t);
    s.log.push(v);
}

/// 数值容差：时刻 / 世界位置等 1e-3×max(1,|x|)；窗位按 0.01 取整，允许差一档
fn num_close(key: &str, a: f64, b: f64) -> bool {
    if a == b {
        return true;
    }
    let tol = if key == "x" || key == "根位" { 0.0101 } else { 1e-3 * a.abs().max(1.0) };
    (a - b).abs() <= tol
}
fn diff(path: &str, a: &Value, b: &Value, out: &mut Vec<String>) {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => {
            let key = path.rsplit('.').next().unwrap_or("");
            if !num_close(key, x.as_f64().unwrap(), y.as_f64().unwrap()) {
                out.push(format!("{path}：JS {x} / Rust {y}"));
            }
        }
        (Value::Object(x), Value::Object(y)) => {
            let mut keys: Vec<&String> = x.keys().chain(y.keys()).collect();
            keys.sort();
            keys.dedup();
            for k in keys {
                match (x.get(k), y.get(k)) {
                    (Some(p), Some(q)) => diff(&format!("{path}.{k}"), p, q, out),
                    (Some(Value::Null), None) | (None, Some(Value::Null)) => {}
                    (p, q) => out.push(format!("{path}.{k}：JS {} / Rust {}", p.map(|v| v.to_string()).unwrap_or("缺".into()), q.map(|v| v.to_string()).unwrap_or("缺".into()))),
                }
            }
        }
        (Value::Array(x), Value::Array(y)) => {
            if x.len() != y.len() {
                out.push(format!("{path}：长度 JS {} / Rust {}", x.len(), y.len()));
                return;
            }
            for (i, (p, q)) in x.iter().zip(y).enumerate() {
                diff(&format!("{path}[{i}]"), p, q, out);
            }
        }
        _ => {
            if a != b {
                out.push(format!("{path}：JS {a} / Rust {b}"));
            }
        }
    }
}

/// `play_check clips <资源> <js-xxx.内部段.json>`：mount.js serializeClip 写出的内部段（$ref / $typed / $num 原样），
/// Rust 直接用 internal_clip_from_json 解析，在 JS 记下的那些帧上求姿态，和 JS 的姿态比（世界矩阵、不透明度、位置，容差同数值对照）
fn clips(res: &str, path: &str) {
    let r = Resource::without_images(&std::fs::read(res).unwrap()).unwrap();
    let model = Model::new(r.pack).unwrap();
    let v: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    let mut parsed = std::collections::HashMap::new();
    for (id, c) in v["clips"].as_object().unwrap() {
        parsed.insert(id.clone(), model.internal_clip_from_json(c).unwrap_or_else(|e| panic!("内部段 {id} 解析失败：{}", e.0)));
    }
    let close = |a: f64, b: f64| (a.is_nan() && b.is_nan()) || (a - b).abs() <= 1e-4 * 1f64.max(b.abs());
    let (mut n, mut bad, mut marks) = (0, 0, [0usize; 3]);
    for c in v["clips"].as_object().unwrap().values() {
        let t = c.to_string();
        for (i, m) in ["\"$ref\"", "\"$typed\"", "\"$num\""].iter().enumerate() {
            marks[i] += t.matches(m).count();
        }
    }
    for s in v["samples"].as_array().unwrap() {
        if let Some(e) = s.get("error") {
            bad += 1;
            eprintln!("JS 求姿态出错：{} {e}", s["id"]);
            continue;
        }
        let clip = &parsed[s["id"].as_str().unwrap()];
        let face = s["face"].as_object().cloned().unwrap_or_default();
        let p = model.sample(s["name"].as_str().unwrap(), s["t"].as_f64().unwrap(), &face, Some(clip)).expect("求姿态");
        n += 1;
        let mut ok = close(p.position, s["position"].as_f64().unwrap_or(f64::NAN));
        for (b, w) in model.pack.bones.iter().zip(&p.world) {
            let js: Vec<f64> = s["world"][&b.name].as_array().unwrap().iter().map(|x| x.as_f64().unwrap_or(f64::NAN)).collect();
            ok &= js.len() == 6 && w.iter().zip(&js).all(|(a, b)| close(*a, *b));
        }
        for (sl, st) in model.pack.slots.iter().zip(&p.slots) {
            ok &= close(st.opacity, s["opacity"][&sl.name].as_f64().unwrap_or(f64::NAN));
        }
        if !ok {
            bad += 1;
            eprintln!("不同：{} {} t={}", s["id"], s["name"], s["t"]);
        }
    }
    println!("对照 内部段（挂载写法）：{} 个段（$ref {} 处、$typed {} 处、$num {} 处），{n} 帧姿态，不同 {bad}", parsed.len(), marks[0], marks[1], marks[2]);
    if bad > 0 {
        std::process::exit(1);
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    if a[1] == "clips" {
        return clips(&a[2], &a[3]);
    }
    let (res, script_p, out_p) = (&a[1], &a[2], &a[3]);
    let script: Value = serde_json::from_slice(&std::fs::read(script_p).unwrap()).unwrap();
    let r = Resource::without_images(&std::fs::read(res).unwrap()).unwrap();
    let set = r.action_set.clone();
    let model = Rc::new(Model::new(r.pack).unwrap());
    // enabled.json、feedback-table.json 跟 JS 侧一样读 NATSUME_ENGINE_DIR/../natsume（11-12：在别的 worktree 改了名单时两边才读同一份）
    let engine_dir = std::env::var("NATSUME_ENGINE_DIR").unwrap_or_else(|_| ENGINE_DIR.to_string());
    let plugin = std::path::Path::new(&engine_dir).join("../natsume");
    let enabled_raw: Value = serde_json::from_slice(&std::fs::read(plugin.join("enabled.json")).unwrap()).unwrap();
    let feedback: Value = serde_json::from_slice(&std::fs::read(plugin.join("feedback-table.json")).unwrap()).unwrap();
    let names = json!({"actions": enabled_raw.get("actions").cloned().unwrap_or(json!([])), "poses": enabled_raw.get("poses").cloned().unwrap_or(json!([])), "interactions": enabled_raw.get("interactions").cloned().unwrap_or(json!([]))});
    // 开始时的快照（同 play-reference.js：{状态:'idle', 阶段:'稳态', 表情:'normal', 眼相:'open', 口型:null}）
    let snap0 = Snapshot { state: Some("idle".into()), stage: Some("稳态".into()), expression: Some("normal".into()), eye: Some(Eye::Open), ..Default::default() };
    let sh = Rc::new(RefCell::new(Shared { t: 0.0, log: vec![], reduced: false, root_x: 600.0 + FOOT_X, win_x: None, snapshot: snap0, rnd: 12345, seen_clips: vec![] }));
    let cfg = EngineConfig { model, action_set: set, enabled: names.clone(), feedback, local_time: Rc::new(|| (12, 34)) };
    let t0 = std::time::Instant::now();
    let mut e = HostEngine::install(Box::new(TestHost(sh.clone())), cfg).expect("装载失败");
    let ops = script["ops"].as_array().unwrap().clone();
    let (step, end) = (script["step"].as_f64().unwrap(), script["end"].as_f64().unwrap());
    let mut i = 0;
    let mut tt = 0.0f64;
    let mut frames = 0u64;
    let mut busy = 0.0f64;
    while tt <= end + 1e-9 {
        sh.borrow_mut().t = tt;
        while i < ops.len() && ops[i]["at"].as_f64().unwrap() <= tt + 1e-9 {
            let o = &ops[i];
            i += 1;
            if let Some(cmd) = o.get("cmd").and_then(|c| c.as_str()) {
                let arg = if o["arg"] == json!("ENABLED") { names.as_object().unwrap().clone() } else { o["arg"].as_object().cloned().unwrap_or_default() };
                let ret = e.command_deferred(cmd, &arg);
                let reason = json!(e.state.reason);
                sh.borrow_mut().log.push(json!({"T": tt, "kind": "cmd", "cmd": cmd, "ret": ret, "reason": reason}));
                e.flush();
            } else if let Some(s) = o.get("snap").and_then(|s| s.as_object()) {
                // 脚本里的快照是宿主页的 JSON 形状：在这里（日志 / 输入的边界）换成结构
                let snap = Snapshot::from_json(s);
                sh.borrow_mut().snapshot = snap.clone();
                e.state_change_deferred(&snap);
                sh.borrow_mut().log.push(json!({"T": tt, "kind": "snap"}));
                e.flush();
            } else if let Some(r) = o.get("reduced").and_then(|r| r.as_bool()) {
                sh.borrow_mut().reduced = r;
            }
        }
        if e.mount.frame_requested {
            let s = std::time::Instant::now();
            e.tick(tt);
            busy += s.elapsed().as_secs_f64();
            frames += 1;
        }
        record(&mut e, &sh);
        tt += step;
    }
    let log = std::mem::take(&mut sh.borrow_mut().log);
    std::fs::write(out_p, serde_json::to_vec(&json!({"kind": script["kind"], "log": log})).unwrap()).unwrap();
    eprintln!("Rust：{} 条日志，推进 {frames} 帧，播放调度平均 {:.4} 毫秒/帧，总用时 {:.1} 秒", log.len(), busy * 1e3 / frames.max(1) as f64, t0.elapsed().as_secs_f64());
    if let Some(js_p) = a.get(4) {
        let js: Value = serde_json::from_slice(&std::fs::read(js_p).unwrap()).unwrap();
        let jl = js["log"].as_array().unwrap();
        let mut bad = 0;
        let n = jl.len().min(log.len());
        let mut kinds: std::collections::BTreeMap<String, (usize, usize)> = Default::default();
        for k in 0..n {
            let (x, y) = (&jl[k], &log[k]);
            let mut d = vec![];
            diff("", x, y, &mut d);
            let kind = x["kind"].as_str().unwrap_or("?").to_string();
            let e = kinds.entry(kind).or_default();
            e.0 += 1;
            if !d.is_empty() {
                e.1 += 1;
                bad += 1;
                if bad <= 12 {
                    println!("第 {k} 条（T={} {}）不同：{}", x["T"], x["kind"], d.iter().take(6).cloned().collect::<Vec<_>>().join("；"));
                }
            }
        }
        println!("对照 {}：JS {} 条 / Rust {} 条；比了 {n} 条，不同 {bad} 条", script["kind"], jl.len(), log.len());
        for (k, (c, b)) in &kinds {
            println!("  {k}：{c} 条，不同 {b}");
        }
        if jl.len() != log.len() || bad > 0 {
            std::process::exit(1);
        }
    }
}
