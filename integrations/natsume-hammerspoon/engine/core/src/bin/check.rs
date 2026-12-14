//! 核对工具：和 JS 参考哈希逐帧对照、单帧差异定位、计时。
//!   check verify <资源.json> <参考.json> [--node reference.js] [--detail N]
//!   check diff   <资源.json> <任务.json> <t> [--node reference.js]
//!   check bench  <资源.json> [轮数]
use natsume_core::canon::{self, Canon};
use natsume_core::{FaceConfig, Model, ParameterState, Resource};
use serde_json::{Map, Value};
use std::collections::BTreeMap;
use std::io::{BufReader, Read};
use std::sync::{mpsc, Arc};
use std::time::Instant;

/// 容差：|Rust − JS| ≤ TOL × max(1, |JS|)
const TOL: f64 = 1e-4;

const STEP: f64 = 17.0;

fn times(ms: f64) -> Vec<f64> {
    let mut out = vec![];
    let mut k = 0u32;
    while (k as f64) * STEP <= ms {
        out.push(k as f64 * STEP);
        k += 1;
    }
    if out.last() != Some(&ms) {
        out.push(ms);
    }
    out
}

struct Ctx {
    model: Model,
    set: Value,
}
fn load(res: &str) -> Ctx {
    let t = Instant::now();
    let bytes = std::fs::read(res).expect("读资源失败");
    let r = Resource::from_slice(&bytes).expect("资源解析失败");
    let model = Model::new(r.pack).expect("模型建立失败");
    eprintln!("载入资源 {:.2} 秒", t.elapsed().as_secs_f64());
    Ctx { model, set: r.action_set }
}

fn frame_face(ctx: &Ctx, task: &Value) -> FaceConfig {
    let face = task.get("face").and_then(|f| f.as_object()).cloned().unwrap_or_default();
    let Some(p) = task.get("params").and_then(|p| p.as_object()) else { return face };
    let mut ps = ParameterState::default();
    ps.update(p).expect("参数");
    let seg = task["seg"].as_str().unwrap();
    let over = ps.overrides(&ctx.set, seg, || (0, 0));
    natsume_core::params::apply_overrides(&face, &over)
}

/// 返回 [drawables 哈希, pose 哈希] 以及两段字节流
fn run_frame(ctx: &Ctx, name: &str, clip: Option<&natsume_core::InternalClip>, face: &FaceConfig, t: f64, c: &mut Canon, keep: bool) -> ([String; 2], Vec<u8>, Vec<u8>) {
    c.clear();
    let pose = match ctx.model.sample(name, t, face, clip) {
        Ok(p) => p,
        Err(e) => {
            c.err(&format!("ERR:{}", e.0));
            let ph = c.hash();
            let pb = if keep { c.buf.clone() } else { vec![] };
            c.clear();
            c.u32(u32::MAX as usize);
            c.err("ERR:无姿态");
            let db = if keep { c.buf.clone() } else { vec![] };
            return ([c.hash(), ph], db, pb);
        }
    };
    c.pose(&ctx.model, &pose);
    let ph = c.hash();
    let pb = if keep { c.buf.clone() } else { vec![] };
    c.clear();
    match ctx.model.drawables(&pose, None) {
        Ok(ds) => c.drawables(&ctx.model, &ds),
        Err(e) => {
            c.clear();
            c.u32(u32::MAX as usize);
            c.err(&format!("ERR:{}", e.0))
        }
    }
    let db = if keep { c.buf.clone() } else { vec![] };
    ([c.hash(), ph], db, pb)
}

fn task_clip(ctx: &Ctx, task: &Value) -> Option<natsume_core::InternalClip> {
    task.get("internal").filter(|v| v.is_object()).map(|v| ctx.model.internal_clip_from_json(v).expect("内部段解析"))
}
fn category(task: &Value) -> &'static str {
    if task.get("internal").is_some_and(|v| v.is_object()) {
        "内部段（源采样/反向/嵌套/继承表情/起始姿态）"
    } else if task.get("params").is_some() {
        "参数覆盖（电子钟×电量）"
    } else if task["face"].as_object().is_some_and(|f| !f.is_empty()) {
        "循环段×五官配置"
    } else {
        "140 段默认五官"
    }
}

// ---------------- 差异定位 ----------------
type Item = (String, u8, Vec<u8>);
fn rv(buf: &[u8], i: &mut usize) -> (u8, Vec<u8>) {
    let (t, p, n) = canon::read_value(buf, *i).expect("流损坏");
    *i = n;
    (t, p.to_vec())
}
fn rc(buf: &[u8], i: &mut usize) -> usize {
    let (n, j) = canon::read_count(buf, *i).expect("流损坏");
    *i = j;
    n
}
fn parse_draw(buf: &[u8]) -> Vec<Item> {
    let mut out = vec![];
    // 绘制流出错时以 u32 0xFFFFFFFF 开头（项数 9 的首字节会和错误标签 9 撞上，所以不能只看首字节）
    if buf.get(0..4) == Some(&[0xff, 0xff, 0xff, 0xff]) {
        let mut i = 4;
        let (t, p) = rv(buf, &mut i);
        return vec![("错误".into(), t, p)];
    }
    let mut i = 0;
    let n = rc(buf, &mut i);
    out.push(("项数".into(), 0xfe, (n as u32).to_le_bytes().to_vec()));
    let mut slot = String::new();
    for k in 0..n {
        for f in canon::DRAW_FIELDS {
            let (t, p) = rv(buf, &mut i);
            if f == "slot" {
                slot = String::from_utf8_lossy(&p).into_owned();
            }
            out.push((format!("第{k}项[{slot}].{f}"), t, p));
        }
    }
    out
}
fn parse_pose(buf: &[u8], model: &Model) -> Vec<Item> {
    let mut out = vec![];
    if buf.first() == Some(&canon::T_ERR) {
        let mut i = 0;
        let (t, p) = rv(buf, &mut i);
        return vec![("错误".into(), t, p)];
    }
    let mut i = 0;
    let push = |out: &mut Vec<Item>, l: String, (t, p): (u8, Vec<u8>)| out.push((l, t, p));
    push(&mut out, "name".into(), rv(buf, &mut i));
    push(&mut out, "t".into(), rv(buf, &mut i));
    let nb = rc(buf, &mut i);
    for b in 0..nb {
        let bn = model.pack.bones.get(b).map(|x| x.name.as_str()).unwrap_or("?");
        for f in ["world", "local.x", "local.y", "local.rotation", "local.scale"] {
            push(&mut out, format!("骨[{bn}].{f}"), rv(buf, &mut i));
        }
    }
    let ns = rc(buf, &mut i);
    for s in 0..ns {
        let sn = model.pack.slots.get(s).map(|x| x.name.as_str()).unwrap_or("?");
        for f in ["attachment", "opacity", "blend"] {
            push(&mut out, format!("槽[{sn}].{f}"), rv(buf, &mut i));
        }
    }
    let no = rc(buf, &mut i);
    for k in 0..no {
        push(&mut out, format!("order[{k}]"), rv(buf, &mut i));
    }
    push(&mut out, "position".into(), rv(buf, &mut i));
    for f in ["face.expression", "face.blink", "face.mouth"] {
        push(&mut out, f.into(), rv(buf, &mut i));
    }
    let nm = rc(buf, &mut i);
    for k in 0..nm {
        push(&mut out, format!("missing[{k}]"), rv(buf, &mut i));
    }
    let nf = rc(buf, &mut i);
    for k in 0..nf {
        for f in ["slot", "expression", "role", "to"] {
            push(&mut out, format!("fallbacks[{k}].{f}"), rv(buf, &mut i));
        }
    }
    out
}
fn floats(t: u8, p: &[u8]) -> Option<Vec<f64>> {
    match t {
        canon::T_F32A => Some(p.chunks_exact(4).map(|c| f32::from_le_bytes(c.try_into().unwrap()) as f64).collect()),
        canon::T_F64A | canon::T_F64 => Some(p.chunks_exact(8).map(|c| f64::from_le_bytes(c.try_into().unwrap())).collect()),
        canon::T_U16A => Some(p.chunks_exact(2).map(|c| u16::from_le_bytes(c.try_into().unwrap()) as f64).collect()),
        _ => None,
    }
}
fn show(t: u8, p: &[u8]) -> String {
    match t {
        canon::T_ABSENT => "缺".into(),
        canon::T_NULL => "null".into(),
        canon::T_STR | canon::T_JSON | canon::T_ERR => format!("{:?}", String::from_utf8_lossy(p)),
        canon::T_BOOL => format!("{}", p[0] != 0),
        _ => match floats(t, p) {
            Some(v) if v.len() <= 6 => format!("{v:?}"),
            Some(v) => format!("[{} 个]", v.len()),
            None => format!("标签{t}"),
        },
    }
}
fn diff_lists(what: &str, js: &[Item], rs: &[Item], limit: usize) -> usize {
    let mut n = 0;
    if js.len() != rs.len() {
        println!("    {what}：条目数不同 JS {} / Rust {}", js.len(), rs.len());
    }
    for (a, b) in js.iter().zip(rs) {
        if a.1 == b.1 && a.2 == b.2 && a.0 == b.0 {
            continue;
        }
        n += 1;
        if n > limit {
            continue;
        }
        match (floats(a.1, &a.2), floats(b.1, &b.2)) {
            (Some(x), Some(y)) if a.1 == b.1 && x.len() == y.len() => {
                let diffs: Vec<usize> = (0..x.len()).filter(|&i| x[i].to_bits() != y[i].to_bits()).collect();
                let maxd = diffs.iter().map(|&i| (x[i] - y[i]).abs()).fold(0.0, f64::max);
                let i0 = diffs[0];
                println!("    {what} {}：{} 个分量不同，最大差 {maxd:e}；首个 [{i0}] JS {:e} / Rust {:e}", a.0, diffs.len(), x[i0], y[i0]);
            }
            _ => println!("    {what} {} / {}：JS {} / Rust {}", a.0, b.0, show(a.1, &a.2), show(b.1, &b.2)),
        }
    }
    if n > limit {
        println!("    {what}：另有 {} 处不同未列出", n - limit);
    }
    n
}

fn diff_one(ctx: &Ctx, node_script: &str, res: &str, task: &Value, t: f64) {
    let dir = std::env::temp_dir().join(format!("natsume-diff-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let tj = dir.join("task.json");
    std::fs::write(&tj, serde_json::to_vec(task).unwrap()).unwrap();
    let prefix = dir.join("js");
    let st = std::process::Command::new("node")
        .args([node_script, "dump", res, tj.to_str().unwrap(), &format!("{t}"), prefix.to_str().unwrap()])
        .status()
        .expect("调用 node 失败");
    assert!(st.success(), "node dump 失败");
    let jd = std::fs::read(dir.join("js.draw.bin")).unwrap();
    let jp = std::fs::read(dir.join("js.pose.bin")).unwrap();
    let clip = task_clip(ctx, task);
    let face = frame_face(ctx, task);
    let (_, rd, rp) = run_frame(ctx, task["seg"].as_str().unwrap(), clip.as_ref(), &face, t, &mut Canon::default(), true);
    diff_lists("姿态", &parse_pose(&jp, &ctx.model), &parse_pose(&rp, &ctx.model), 12);
    diff_lists("绘制", &parse_draw(&jd), &parse_draw(&rd), 12);
    let _ = std::fs::remove_dir_all(&dir);
}

/// 一帧的对照结果
#[derive(Default, Clone)]
struct FrameCmp {
    structure: Option<String>, // 结构不同的第一处
    identical: bool,           // 两段字节流完全相同
    max_abs: f64,
    abs_at: String,
    max_scaled: f64, // |差| / max(1, |JS|)
    scaled_at: String,
    exceed: usize, // 超容差的分量数
    exceed_at: String,
}

fn cmp_items(what: &str, js: &[Item], rs: &[Item], r: &mut FrameCmp) {
    if js.len() != rs.len() {
        if r.structure.is_none() {
            let i = js.iter().zip(rs).position(|(a, b)| a.0 != b.0 || a.1 != b.1).unwrap_or(js.len().min(rs.len()));
            r.structure = Some(format!("{what}条目数 JS {} / Rust {}；首个不同 {:?} / {:?}", js.len(), rs.len(), js.get(i).map(|x| &x.0), rs.get(i).map(|x| &x.0)));
        }
        return;
    }
    for (a, b) in js.iter().zip(rs) {
        if a.0 != b.0 || a.1 != b.1 {
            if r.structure.is_none() {
                r.structure = Some(format!("{what} {}：JS {} / Rust {}", a.0, show(a.1, &a.2), show(b.1, &b.2)));
            }
            continue;
        }
        if a.2 == b.2 {
            continue;
        }
        let numeric = matches!(a.1, canon::T_F64 | canon::T_F32A | canon::T_F64A);
        if !numeric {
            if r.structure.is_none() {
                r.structure = Some(format!("{what} {}：JS {} / Rust {}", a.0, show(a.1, &a.2), show(b.1, &b.2)));
            }
            continue;
        }
        let (x, y) = (floats(a.1, &a.2).unwrap(), floats(b.1, &b.2).unwrap());
        if x.len() != y.len() {
            if r.structure.is_none() {
                r.structure = Some(format!("{what} {}：长度 JS {} / Rust {}", a.0, x.len(), y.len()));
            }
            continue;
        }
        for i in 0..x.len() {
            let (u, v) = (x[i], y[i]);
            if u.to_bits() == v.to_bits() || (u.is_nan() && v.is_nan()) {
                continue;
            }
            let d = (u - v).abs();
            let sc = if d.is_nan() { f64::INFINITY } else { d / u.abs().max(1.0) };
            if d > r.max_abs || d.is_nan() {
                r.max_abs = if d.is_nan() { f64::INFINITY } else { d };
                r.abs_at = format!("{what} {}[{i}] JS {u:e} Rust {v:e}", a.0);
            }
            if sc > r.max_scaled {
                r.max_scaled = sc;
                r.scaled_at = format!("{what} {}[{i}] JS {u:e} Rust {v:e}", a.0);
            }
            if sc > TOL {
                if r.exceed == 0 {
                    r.exceed_at = format!("{what} {}[{i}] JS {u:e} Rust {v:e}", a.0);
                }
                r.exceed += 1;
            }
        }
    }
}

struct TaskCtx {
    idx: usize,
    clip: Option<natsume_core::InternalClip>,
    face: FaceConfig,
}

#[derive(Default)]
struct Agg {
    frames: usize,
    identical: usize,
    structure: usize,
    exceed: usize,
    max_abs: f64,
    abs_at: String,
    max_scaled: f64,
    scaled_at: String,
    first_bad: Option<(f64, String)>,
}

fn verify(res: &str, node_script: &str, shards: usize, out: Option<String>, detail: usize) {
    use std::fmt::Write;
    let dir = std::env::temp_dir().join(format!("natsume-verify-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let tasks_path = dir.join("tasks.json");
    let st = std::process::Command::new("node").args([node_script, "tasks", res, tasks_path.to_str().unwrap()]).status().expect("调用 node 失败");
    assert!(st.success(), "node tasks 失败");
    let r: Value = serde_json::from_slice(&std::fs::read(&tasks_path).unwrap()).unwrap();
    let tasks: Arc<Vec<Value>> = Arc::new(r["tasks"].as_array().unwrap().clone());
    let bytes = Arc::new(std::fs::read(res).expect("读资源失败"));
    let started = Instant::now();
    let (tx, rx) = mpsc::channel::<(usize, f64, FrameCmp, f64)>();
    let mut handles = vec![];
    for shard in 0..shards {
        let (tx, tasks, bytes, res, node_script) = (tx.clone(), tasks.clone(), bytes.clone(), res.to_string(), node_script.to_string());
        handles.push(std::thread::spawn(move || {
            let r = Resource::from_slice(&bytes).expect("资源解析失败");
            let ctx = Ctx { model: Model::new(r.pack).expect("模型"), set: r.action_set };
            let mut child = std::process::Command::new("node")
                .args([&node_script, "stream", &res, &shard.to_string(), &shards.to_string()])
                .stdout(std::process::Stdio::piped())
                .spawn()
                .expect("node stream");
            let mut rd = BufReader::with_capacity(1 << 22, child.stdout.take().unwrap());
            let mut c = Canon::default();
            let mut cur: Option<TaskCtx> = None;
            let mut head = [0u8; 12];
            let mut len = [0u8; 4];
            loop {
                rd.read_exact(&mut head).expect("流中断");
                let idx = u32::from_le_bytes(head[0..4].try_into().unwrap());
                if idx == u32::MAX {
                    break;
                }
                let idx = idx as usize;
                let t = f64::from_le_bytes(head[4..12].try_into().unwrap());
                rd.read_exact(&mut len).unwrap();
                let mut jp = vec![0u8; u32::from_le_bytes(len) as usize];
                rd.read_exact(&mut jp).unwrap();
                rd.read_exact(&mut len).unwrap();
                let mut jd = vec![0u8; u32::from_le_bytes(len) as usize];
                rd.read_exact(&mut jd).unwrap();
                if cur.as_ref().map(|x| x.idx) != Some(idx) {
                    let task = &tasks[idx];
                    cur = Some(TaskCtx { idx, clip: task_clip(&ctx, task), face: frame_face(&ctx, task) });
                }
                let tc = cur.as_ref().unwrap();
                let t0 = Instant::now();
                let (_, rdw, rps) = run_frame(&ctx, tasks[idx]["seg"].as_str().unwrap(), tc.clip.as_ref(), &tc.face, t, &mut c, true);
                let rust_ms = t0.elapsed().as_secs_f64() * 1e3;
                let mut fc = FrameCmp { identical: jp == rps && jd == rdw, ..Default::default() };
                if !fc.identical {
                    // 解析失败时（流格式不一致）记成结构不同并存样本；注意 release 是 panic=abort，要调试时用 debug 构建
                    let ok = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        let mut f2 = FrameCmp::default();
                        cmp_items("姿态", &parse_pose(&jp, &ctx.model), &parse_pose(&rps, &ctx.model), &mut f2);
                        cmp_items("绘制", &parse_draw(&jd), &parse_draw(&rdw), &mut f2);
                        f2
                    }));
                    match ok {
                        Ok(f2) => fc = FrameCmp { identical: false, ..f2 },
                        Err(_) => {
                            // 只存前 3 个，免得占满磁盘
                            static SAVED: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
                            let p = std::env::temp_dir().join(format!("natsume-bad-{idx}-{t}"));
                            if SAVED.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 3 {
                                let _ = std::fs::write(p.with_extension("js.pose"), &jp);
                                let _ = std::fs::write(p.with_extension("js.draw"), &jd);
                                let _ = std::fs::write(p.with_extension("rs.pose"), &rps);
                                let _ = std::fs::write(p.with_extension("rs.draw"), &rdw);
                            }
                            fc.structure = Some(format!("字节流解析失败（已存 {}.*）", p.display()));
                        }
                    }
                }
                tx.send((idx, t, fc, rust_ms)).unwrap();
            }
            child.wait().unwrap();
        }));
    }
    drop(tx);
    let mut agg: Vec<Agg> = (0..tasks.len()).map(|_| Agg::default()).collect();
    let mut rust_ms_total = 0.0;
    let mut n = 0usize;
    for (idx, t, fc, ms) in rx {
        n += 1;
        rust_ms_total += ms;
        let g = &mut agg[idx];
        g.frames += 1;
        if fc.identical {
            g.identical += 1;
        }
        if fc.max_abs > g.max_abs {
            g.max_abs = fc.max_abs;
            g.abs_at = format!("t={t} {}", fc.abs_at);
        }
        if fc.max_scaled > g.max_scaled {
            g.max_scaled = fc.max_scaled;
            g.scaled_at = format!("t={t} {}", fc.scaled_at);
        }
        if let Some(s) = &fc.structure {
            g.structure += 1;
            if g.first_bad.is_none() {
                g.first_bad = Some((t, format!("结构：{s}")));
            }
        } else if fc.exceed > 0 {
            g.exceed += 1;
            if g.first_bad.is_none() {
                g.first_bad = Some((t, format!("超容差 {} 个分量，首个 {}", fc.exceed, fc.exceed_at)));
            }
        }
        if n % 20000 == 0 {
            eprintln!("已比 {n} 帧，{:.0} 秒", started.elapsed().as_secs_f64());
        }
    }
    for h in handles {
        h.join().unwrap();
    }
    let _ = std::fs::remove_dir_all(&dir);
    let mut rep = String::new();
    writeln!(rep, "对照：{n} 帧，{shards} 路并行，用时 {:.0} 秒；JS {} {}；容差 |差| ≤ {TOL:e}×max(1,|JS|)", started.elapsed().as_secs_f64(), r["node"], r["engine"]).unwrap();
    writeln!(rep, "Rust 每帧（求姿态+几何+规范化编码）平均 {:.3} 毫秒", rust_ms_total / n.max(1) as f64).unwrap();
    let mut cats: BTreeMap<&str, [usize; 5]> = BTreeMap::new();
    let mut cat_max: BTreeMap<&str, (f64, String, f64, String)> = BTreeMap::new();
    for (i, g) in agg.iter().enumerate() {
        let c = category(&tasks[i]);
        let e = cats.entry(c).or_default();
        e[0] += 1;
        e[1] += g.frames;
        e[2] += g.identical;
        e[3] += g.structure;
        e[4] += g.exceed;
        let m = cat_max.entry(c).or_insert((0.0, String::new(), 0.0, String::new()));
        if g.max_abs > m.0 {
            m.0 = g.max_abs;
            m.1 = format!("{} {}", tasks[i]["seg"], g.abs_at);
        }
        if g.max_scaled > m.2 {
            m.2 = g.max_scaled;
            m.3 = format!("{} {}", tasks[i]["seg"], g.scaled_at);
        }
    }
    writeln!(rep).unwrap();
    writeln!(rep, "{:<36} {:>5} {:>8} {:>9} {:>8} {:>8}", "类别", "任务", "帧", "逐位相同", "结构不同", "超容差").unwrap();
    let mut tot = [0usize; 5];
    for (k, v) in &cats {
        writeln!(rep, "{:<36} {:>5} {:>8} {:>9} {:>8} {:>8}", k, v[0], v[1], v[2], v[3], v[4]).unwrap();
        for i in 0..5 {
            tot[i] += v[i];
        }
    }
    writeln!(rep, "{:<36} {:>5} {:>8} {:>9} {:>8} {:>8}", "合计", tot[0], tot[1], tot[2], tot[3], tot[4]).unwrap();
    writeln!(rep).unwrap();
    writeln!(rep, "各类最大差：").unwrap();
    for (k, m) in &cat_max {
        writeln!(rep, "  {k}").unwrap();
        writeln!(rep, "    最大绝对差 {:.3e}：{}", m.0, m.1).unwrap();
        writeln!(rep, "    最大相对差 {:.3e}：{}", m.2, m.3).unwrap();
    }
    writeln!(rep).unwrap();
    writeln!(rep, "140 段（默认五官）逐段：段名 | 帧 | 逐位相同 | 结构不同 | 超容差 | 最大绝对差 | 最大相对差 | 最大绝对差位置").unwrap();
    for (i, g) in agg.iter().enumerate() {
        if category(&tasks[i]) != "140 段默认五官" {
            continue;
        }
        writeln!(rep, "{} | {} | {} | {} | {} | {:.3e} | {:.3e} | {}", tasks[i]["seg"].as_str().unwrap(), g.frames, g.identical, g.structure, g.exceed, g.max_abs, g.max_scaled, g.abs_at).unwrap();
    }
    let bad: Vec<usize> = (0..agg.len()).filter(|&i| agg[i].first_bad.is_some()).collect();
    writeln!(rep).unwrap();
    writeln!(rep, "有问题的任务 {} 个：", bad.len()).unwrap();
    for &i in &bad {
        let g = &agg[i];
        let (t, m) = g.first_bad.as_ref().unwrap();
        writeln!(rep, "  任务{i} {} face={} params={} 结构不同 {} 帧 超容差 {} 帧；首个 t={t}：{m}", tasks[i]["seg"], tasks[i]["face"], tasks[i].get("params").unwrap_or(&Value::Null), g.structure, g.exceed).unwrap();
    }
    print!("{rep}");
    if let Some(o) = out {
        std::fs::write(&o, &rep).unwrap();
        eprintln!("报告写到 {o}");
    }
    if !bad.is_empty() {
        let ctx = load(res);
        for &i in bad.iter().take(detail) {
            let t = agg[i].first_bad.as_ref().unwrap().0;
            println!("== 定位 任务{i} {} t={t} ==", tasks[i]["seg"]);
            diff_one(&ctx, node_script, res, &tasks[i], t);
        }
        std::process::exit(1);
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let opt = |name: &str| a.iter().position(|x| x == name).and_then(|i| a.get(i + 1)).cloned();
    let node_script = opt("--node").unwrap_or_else(|| concat!(env!("CARGO_MANIFEST_DIR"), "/compare/reference.js").to_string());
    match a.get(1).map(|s| s.as_str()) {
        Some("verify") => verify(&a[2], &node_script, opt("--shards").map(|s| s.parse().unwrap()).unwrap_or(4), opt("--out"), opt("--detail").map(|s| s.parse().unwrap()).unwrap_or(5)),
        Some("diff") => {
            let ctx = load(&a[2]);
            let task: Value = serde_json::from_slice(&std::fs::read(&a[3]).unwrap()).unwrap();
            diff_one(&ctx, &node_script, &a[2], &task, a[4].parse().unwrap());
        }
        Some("parse") => {
            // 调试：解析两段字节流文件 <资源> <pose> <draw>
            let ctx = load(&a[2]);
            let p = parse_pose(&std::fs::read(&a[3]).unwrap(), &ctx.model);
            let d = parse_draw(&std::fs::read(&a[4]).unwrap());
            println!("pose 条目 {} draw 条目 {}", p.len(), d.len());
        }
        Some("bench") => {
            let ctx = load(&a[2]);
            let rounds: usize = a.get(3).map(|s| s.parse().unwrap()).unwrap_or(3);
            let names: Vec<String> = ctx.model.pack.animations.iter().map(|x| x.0.clone()).collect();
            let face = Map::new();
            let run = |list: &[String], r: usize| -> (f64, usize) {
                let mut frames = 0;
                let t0 = Instant::now();
                for _ in 0..r {
                    for n in list {
                        for t in times(ctx.model.pack.animation(n).unwrap().ms) {
                            let p = ctx.model.sample(n, t, &face, None).unwrap();
                            std::hint::black_box(ctx.model.drawables(&p, None).unwrap());
                            frames += 1;
                        }
                    }
                }
                (t0.elapsed().as_secs_f64() * 1000.0 / frames as f64, frames)
            };
            run(&names, 1);
            let (all, fa) = run(&names, rounds);
            let idle = vec!["姿势.候命.停住".to_string()];
            run(&idle, 3);
            let (i, fi) = run(&idle, 20 * rounds);
            println!("{{\"rust\":\"release\",\"全部140段每帧毫秒\":{all:.4},\"帧数\":{fa},\"待机段每帧毫秒\":{i:.4},\"待机帧数\":{fi}}}");
        }
        _ => {
            eprintln!("用法：check verify <资源.json> <参考.json> [--detail N] | check diff <资源.json> <任务.json> <t> | check bench <资源.json> [轮数]");
            std::process::exit(2);
        }
    }
}
