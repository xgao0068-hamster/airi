//! 外壳小桥：把 natsume_core::shell 包成「假渲染器」，给 Lua 侧离线联调用（plugins/natsume/shell_bridge_spec.lua）。
//!   shell_bridge <shell.json> <资源.json> <enabled.json> <feedback-table.json>
//! 标准输入一行一个 JSON，每处理完一行把外壳的产出（发给 Lua 的消息、state）一行一个写到标准输出，最后写 {"type":"__end"}：
//!   Lua → 渲染器的那几种（load / install / natsume / window / show / hide；load、install 这里只认不做，开桥时已经装好）
//!   {"type":"tick","t":毫秒} —— 把时钟拨到 t，跑一帧（Shell::frame）
//!   {"type":"__down"} —— 她身上按下左键（Shell::input(Down)）
//!   {"type":"__probe"} —— 回 {"type":"__probe","page":页面状态,"snap":快照,"view":…,"engine":引擎接口状态}（测试看内部用）
use natsume_core::pack_keys as pk;
use natsume_core::play::host::{EngineConfig, INTERFACE_VERSION};
use natsume_core::shell::{Shell, ShellConfig, ShellEnv, ShellOut};
use natsume_core::{Model, Resource};
use serde_json::{json, Value};
use std::cell::Cell;
use std::io::{BufRead, Write};
use std::rc::Rc;

struct Env(Rc<Cell<f64>>, u32);
impl ShellEnv for Env {
    fn now(&mut self) -> f64 {
        self.0.get()
    }
    fn wall(&mut self) -> f64 {
        1.7e12 + self.0.get()
    }
    fn local_hm(&mut self) -> (u32, u32) {
        (12, 0)
    }
    fn page_random(&mut self) -> f64 {
        self.1 = self.1.wrapping_mul(1664525).wrapping_add(1013904223);
        self.1 as f64 / 4294967296.0
    }
    fn engine_random(&mut self) -> f64 {
        0.3
    }
    fn measure_bubble(&mut self, text: &str) -> (f64, f64) {
        let lines: usize = text.split('\n').map(|l| l.chars().count().div_ceil(19).max(1)).sum();
        (340.0, 48.0 + 20.0 * lines as f64)
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let read = |p: &str| -> Value { serde_json::from_slice(&std::fs::read(p).unwrap()).unwrap() };
    let cfg = ShellConfig::from_json(&read(&a[1])).expect("外壳配置");
    let box_size = (cfg.layout.box_w, cfg.layout.box_h);
    let r = Resource::open(std::path::Path::new(&a[2])).expect("装包");
    let enabled = read(&a[3]);
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone(), 7)));
    let model = Rc::new(Model::new(r.pack).unwrap());
    let seat_anchors: Vec<_> = ["窗口座面", "左掌根接触点", "右掌根接触点"].into_iter().filter_map(|name| {
        let a = &r.action_set[pk::ANCHORS][name];
        let bone = model.pack.bone_index.get(a[pk::BONE].as_str()?)?;
        Some((name, *bone, a["x"].as_f64()?, a["y"].as_f64()?))
    }).collect();
    sh.install_engine(EngineConfig { model: model.clone(), action_set: r.action_set, enabled, feedback: read(&a[4]), local_time: Rc::new(|| (12, 0)) }).expect("装引擎");
    let out = std::io::stdout();
    let mut out = out.lock();
    // NATSUME_BRIDGE_FRAMES=1：引擎每帧画什么也写出来（{"type":"__frame",name,t,view,bbox,expr}，离线看落地 / 呼出启动器播了哪段）
    let frames = std::env::var("NATSUME_BRIDGE_FRAMES").is_ok_and(|v| v == "1");
    let emit = |sh: &mut Shell, out: &mut std::io::StdoutLock| {
        for o in sh.drain() {
            match o {
                ShellOut::Msg(m) | ShellOut::State(m) => {
                    writeln!(out, "{m}").unwrap();
                }
                ShellOut::Frame(f) if frames => {
                    let pose = model.sample(&f.name, f.t, &f.face, f.clip.as_ref().map(|c| &*c.1)).ok();
                    // 人物外框（模型坐标，min x, min y, max x, max y）：看有没有哪帧突然变小
                    let bbox = pose.as_ref().and_then(|p| model.drawables(p, None).ok()).map(|ds| {
                        let mut b = [f64::MAX, f64::MAX, f64::MIN, f64::MIN];
                        for d in &ds {
                            for q in d.positions.chunks(2) {
                                b = [b[0].min(q[0] as f64), b[1].min(q[1] as f64), b[2].max(q[0] as f64), b[3].max(q[1] as f64)];
                            }
                        }
                        b
                    });
                    let mut line = json!({"type": "__frame", "name": f.name, "t": f.t, "view": f.view, "bbox": bbox, "expr": f.face.get("expression")});
                    if let Some(p) = pose.filter(|_| f.name.starts_with("姿势.坐窗口边沿.")) {
                        let v = sh.view();
                        let anchors: serde_json::Map<_, _> = seat_anchors.iter().map(|(name, bone, x, y)| {
                            ((*name).into(), json!(natsume_core::math::point(&p.world[*bone], *x, *y)))
                        }).collect();
                        line["seat"] = json!({"zoom": v.zoom, "left": v.side_left, "canvasDx": v.canvas_dx,
                            "boxW": box_size.0, "boxH": box_size.1, "extension": v.sit_ext, "anchors": anchors});
                    }
                    writeln!(out, "{line}").unwrap();
                }
                _ => {}
            }
        }
        writeln!(out, "{{\"type\":\"__end\"}}").unwrap();
        out.flush().unwrap();
    };
    // 开桥时的产出（pos、ready、engine ready）留到第一条输入时一起给
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        let Ok(m) = serde_json::from_str::<Value>(&line) else { continue };
        match m["type"].as_str().unwrap_or("") {
            "status" => {
                let status = json!({"type": "status", "interface": INTERFACE_VERSION});
                writeln!(out, "{status}\n{{\"type\":\"__end\"}}").unwrap();
                out.flush().unwrap();
                continue;
            }
            "tick" => {
                t.set(m["t"].as_f64().unwrap_or(t.get()));
                sh.frame();
            }
            "natsume" => {
                let f = m["fn"].as_str().unwrap_or("").to_string();
                let arg = if m["arg"].is_object() { m["arg"].clone() } else { json!({}) };
                sh.command(&f, &arg);
            }
            "__probe" => {
                let v = json!({"type": "__probe", "page": sh.page_state(), "snap": sh.snapshot(), "iface": sh.interface_status(), "engine": sh.interface_status(), "view": format!("{:?}", sh.view())});   // iface（落地联调）和 engine（提裙礼联调）是同一份，两边测试各用各的名字
                writeln!(out, "{v}").unwrap();
            }
            "__down" => {
                use natsume_core::shell::Input;
                let point = |key: &str| serde_json::from_value::<[f64; 2]>(m[key].clone()).ok();
                sh.input(match point("screen").zip(point("offset")) {
                    Some((screen, offset)) => Input::DownAt { screen, offset },
                    None => Input::Down,
                });
            }
            "quit" => break,
            _ => {}
        }
        emit(&mut sh, &mut out);
    }
}
