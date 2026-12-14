//! 外壳对照（Rust 侧）：和 `compare/shell-reference.js run` 跑同一个脚本，记同样的日志，逐条比。
//!   shell_check <shell.json> <资源.json> <脚本.json> <输出日志.json> [JS 日志.json]
//! 时间规则同 shell-reference.js 文件头：每步 T += 1000/60；到期 setTimeout → 指令 / 输入 → 帧回调 → 记录。
use natsume_core::play::host::EngineConfig;
use natsume_core::shell::{Input, Shell, ShellConfig, ShellEnv, ShellOut};
use natsume_core::{Model, Resource};
use serde_json::{json, Map, Value};
use std::cell::Cell;
use std::rc::Rc;

const ENGINE_DIR: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../hammerspoon/plugins/动作引擎");

fn lcg(seed: u32) -> impl FnMut() -> f64 {
    let mut s = seed;
    move || {
        s = s.wrapping_mul(1664525).wrapping_add(1013904223);
        s as f64 / 4294967296.0
    }
}

struct Env {
    t: Rc<Cell<f64>>,
    base: f64,
    page: Box<dyn FnMut() -> f64>,
    engine: Box<dyn FnMut() -> f64>,
}
impl ShellEnv for Env {
    fn now(&mut self) -> f64 {
        self.t.get()
    }
    fn wall(&mut self) -> f64 {
        self.base + self.t.get()
    }
    fn local_hm(&mut self) -> (u32, u32) {
        hm(self.t.get())
    }
    fn page_random(&mut self) -> f64 {
        (self.page)()
    }
    fn engine_random(&mut self) -> f64 {
        (self.engine)()
    }
    fn measure_bubble(&mut self, text: &str) -> (f64, f64) {
        // 同 shell-reference.js 测气泡：每行 19 个字
        let lines: usize = text.split('\n').map(|l| l.chars().count().div_ceil(19).max(1)).sum();
        (340.0, 48.0 + 20.0 * lines as f64)
    }
}
/// 基准 12:34:00 起过了 t 毫秒
fn hm(t: f64) -> (u32, u32) {
    let m = 34 + (t.floor() as u64 / 60000) as u32;
    (12 + m / 60, m % 60)
}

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

struct Rec {
    log: Vec<Value>,
    clips: Vec<String>,
    events: bool,
    last_snap: String,
    last_page: String,
    last_state: String,
}
impl Rec {
    fn take(&mut self, sh: &mut Shell, t: f64) {
        for o in sh.drain() {
            match o {
                ShellOut::Msg(m) => self.log.push(json!({"T": t, "kind": "msg", "msg": m})),
                ShellOut::Frame(f) => {
                    if let Some((id, c)) = &f.clip {
                        if !self.clips.contains(id) {
                            self.clips.push(id.clone());
                            self.log.push(json!({"T": t, "kind": "clip", "id": id, "ms": c.anim.ms}));
                        }
                    }
                    self.log.push(json!({"T": t, "kind": "frame", "name": f.name, "t": f.t, "clip": f.clip.as_ref().map(|c| c.0.clone()), "face": f.face, "view": f.view}));
                }
                ShellOut::State(_) => {}
                ShellOut::Event(e) => {
                    if self.events {
                        self.log.push(json!({"T": t, "kind": "event", "e": e}));
                    }
                }
            }
        }
    }
    fn rec(&mut self, sh: &mut Shell, t: f64) {
        let s = sh.snapshot();
        let mut rest = s.clone();
        rest.remove("time");
        let k = Value::Object(rest).to_string();
        if k != self.last_snap {
            self.last_snap = k;
            self.log.push(json!({"T": t, "kind": "snap", "s": s}));
        }
        let p = sh.page_state();
        let pk = p.to_string();
        if pk != self.last_page {
            self.last_page = pk;
            self.log.push(json!({"T": t, "kind": "page", "p": p}));
        }
        let z = sh.interface_status().unwrap_or(Value::Null);
        let st = json!({"activity": z["activity"], "actions": z["actions"], "poses": z["poses"], "override": z["override"], "playing": z["playing"], "lastReason": z["lastReason"]});
        let sk = st.to_string();
        if sk != self.last_state {
            self.last_state = sk;
            self.log.push(json!({"T": t, "kind": "state", "st": st}));
        }
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (cfg_p, res, script_p, out_p) = (&a[1], &a[2], &a[3], &a[4]);
    let js: Option<Value> = a.get(5).map(|p| serde_json::from_slice(&std::fs::read(p).unwrap()).unwrap());
    let base = js.as_ref().and_then(|j| j["base"].as_f64()).unwrap_or(0.0);
    let script: Value = serde_json::from_slice(&std::fs::read(script_p).unwrap()).unwrap();
    let cfg = ShellConfig::from_json(&serde_json::from_slice(&std::fs::read(cfg_p).unwrap()).unwrap()).expect("外壳配置");
    let r = Resource::without_images(&std::fs::read(res).unwrap()).unwrap();
    let set = r.action_set.clone();
    let model = Rc::new(Model::new(r.pack).unwrap());
    // enabled.json、feedback-table.json 读 NATSUME_HOME（同 shell-reference.js），没给照旧（11-12：别的 worktree 改了名单时两边读同一份）
    let plugin = match std::env::var("NATSUME_HOME") { Ok(h) => std::path::Path::new(&h).join("hammerspoon/plugins/natsume"), Err(_) => std::path::Path::new(ENGINE_DIR).join("../natsume") };
    let enabled_raw: Value = serde_json::from_slice(&std::fs::read(plugin.join("enabled.json")).unwrap()).unwrap();
    let feedback: Value = serde_json::from_slice(&std::fs::read(plugin.join("feedback-table.json")).unwrap()).unwrap();
    let names = json!({"actions": enabled_raw.get("actions").cloned().unwrap_or(json!([])), "poses": enabled_raw.get("poses").cloned().unwrap_or(json!([])), "interactions": enabled_raw.get("interactions").cloned().unwrap_or(json!([]))});

    let t = Rc::new(Cell::new(0.0f64));
    let env = Env { t: t.clone(), base, page: Box::new(lcg(777)), engine: Box::new(lcg(12345)) };
    let t0 = std::time::Instant::now();
    let mut rec = Rec { log: vec![], clips: vec![], events: false, last_snap: String::new(), last_page: String::new(), last_state: String::new() };
    let mut sh = Shell::new(cfg, Box::new(env));
    rec.take(&mut sh, 0.0);
    sh.command("setScale", &json!({"k": 2}));
    rec.take(&mut sh, 0.0);
    let tl = t.clone();
    sh.install_engine(EngineConfig { model, action_set: set, enabled: names.clone(), feedback, local_time: Rc::new(move || hm(tl.get())) }).expect("装引擎");
    rec.take(&mut sh, 0.0);
    rec.events = true;
    sh.command("setDouble", &json!({"ms": 400}));
    sh.command("world", &json!({"w": 700, "x": 300}));
    sh.command("side", &json!({"left": false}));
    rec.take(&mut sh, 0.0);
    rec.log.push(json!({"T": 0.0, "kind": "init"}));
    rec.rec(&mut sh, 0.0);

    let ops = script["ops"].as_array().unwrap().clone();
    let (step, end) = (script["step"].as_f64().unwrap(), script["end"].as_f64().unwrap());
    let mut i = 0;
    let mut tt = step;
    while tt <= end + 1e-9 {
        t.set(tt);
        sh.run_timeouts();
        rec.take(&mut sh, tt);
        while i < ops.len() && ops[i]["at"].as_f64().unwrap() <= tt + 1e-9 {
            let o = &ops[i];
            i += 1;
            if let Some(cmd) = o.get("cmd").and_then(|c| c.as_str()) {
                let mut arg = if o["arg"] == json!("ENABLED") { names.clone() } else { o["arg"].clone() };
                if let Some(tid) = arg.get("payload").and_then(|p| p.get("turnId")).and_then(|x| x.as_str()).map(String::from) {
                    let cur = sh.snapshot()["sessionTurn"].as_i64().unwrap();
                    arg["payload"]["turnId"] = json!(if tid == "CUR" { cur } else { cur - 1 });
                }
                let ret = sh.command(cmd, &arg);
                rec.take(&mut sh, tt);
                let mut ret = ret;
                if cmd == "snapshot" {
                    // JS 返回的快照经 JSON 往返；Rust 的同样
                    ret = serde_json::from_str(&ret.to_string()).unwrap();
                }
                rec.log.push(json!({"T": tt, "kind": "cmd", "cmd": cmd, "ret": ret}));
            } else if let Some(inp) = o.get("input").and_then(|x| x.as_str()) {
                let z = sh.page_state()["zoom"].as_f64().unwrap_or(1.0);
                let h = 141.0 * z;
                let y = o.get("y").and_then(|x| x.as_f64()).unwrap_or(0.0) * h;
                let ev = match inp {
                    "click" => Input::Click { y },
                    "rightClick" => Input::RightClick { y },
                    "down" => Input::Down,
                    _ => Input::Wheel { alt: o.get("alt").and_then(|x| x.as_bool()).unwrap_or(false), delta_y: o.get("dy").and_then(|x| x.as_f64()).unwrap_or(0.0) },
                };
                sh.input(ev);
                rec.take(&mut sh, tt);
                rec.log.push(json!({"T": tt, "kind": "input", "input": inp}));
            } else if let Some(v) = o.get("reduced").and_then(|x| x.as_bool()) {
                sh.set_reduced_motion(v);
                rec.take(&mut sh, tt);
                rec.log.push(json!({"T": tt, "kind": "reduced", "v": v}));
            }
        }
        sh.animation_frame();
        rec.take(&mut sh, tt);
        rec.rec(&mut sh, tt);
        tt += step;
    }
    let log = std::mem::take(&mut rec.log);
    std::fs::write(out_p, serde_json::to_vec(&json!({"kind": script["kind"], "log": log})).unwrap()).unwrap();
    eprintln!("Rust：{} 条日志，用时 {:.1} 秒", log.len(), t0.elapsed().as_secs_f64());
    if let Some(js) = js {
        let jl = js["log"].as_array().unwrap();
        let n = jl.len().min(log.len());
        let mut bad = 0;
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
                if bad <= 10 {
                    println!("第 {k} 条（T={} {}）不同：{}", x["T"], x["kind"], d.iter().take(6).cloned().collect::<Vec<_>>().join("；"));
                }
            }
        }
        println!("对照 {}：JS {} 条 / Rust {} 条；比了 {n} 条，不同 {bad} 条", script["kind"], jl.len(), log.len());
        for (k, (c, b)) in &kinds {
            println!("  {k}：{c} 条，不同 {b}");
        }
        if !js["errors"].as_array().map(|e| e.is_empty()).unwrap_or(true) {
            println!("  JS 页面报错：{}", js["errors"]);
        }
        if jl.len() != log.len() || bad > 0 {
            std::process::exit(1);
        }
    }
    let _ = Map::<String, Value>::new();
}
