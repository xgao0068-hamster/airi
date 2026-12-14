//! 标准结果回归 · 数值部分（11-12，JS 参考引擎退役前录、退役后只跑 Rust；compare/regress.sh 调，规格见 compare-readme.md「标准结果回归」）。
//!   regress_num record  <资源.json> <任务.json> <输出目录> [--js reference.js] [--threads N]
//!       任务.json：`node reference.js tasks` 写的那份，或者标准结果里已有的（JS 退役后）。
//!       给了 --js：开 N 路 `node reference.js stream`，每帧 Rust 也算一遍——全部帧记 Rust 指纹，抽样帧记 JS 的摘要（并核对 Rust 摘要在容差内）；
//!       没给：只用 Rust，抽样帧记 Rust 的摘要。
//!   regress_num compare <资源.json> <标准目录> [--threads N] [--list K]
//!       只跑 Rust：全部帧比指纹（逐位），抽样帧比摘要（结构逐位、数值在容差内）。有不同退出码 1。
//!
//! 为什么是「指纹 + 抽样摘要」而不是存 JS 的字节流：一帧的规范化字节流平均约 1 MB（顶点、uv、下标），13.6 万帧整存要上百 GB；
//! JS 和 Rust 又只在容差内相同（末位不同、逐位相同的帧是 0），JS 的哈希没法直接拿来比 Rust。所以：
//!   · 指纹：每帧 Rust 姿态流 + 绘制流的 FNV-1a 32（录时 Rust 已经和 JS 全量对过、都在容差内），抓「Rust 变了」，逐位；
//!   · 摘要：抽样帧（全部 2042 个任务，每任务取第一帧、中间那帧、最后一帧）
//!     每条流按字段类（去掉方括号里的名字和数字，如「第项[].positions」「骨[].world」）记 个数、和、加权和、尺度 Σmax(1,|v|)，
//!     加一个结构哈希（字段名、标签、字符串、布尔、下标、JSON 原文、浮点数组长度）。这是 JS 端算出来的标准答案，比时
//!     结构哈希逐位、个数相同、|和差| ≤ 1e-6×尺度（加权和 1.5 倍）。现在 Rust 和 JS 每个分量最大相对差 6e-8，和差远在这之内。
use natsume_core::canon::{self, Canon};
use natsume_core::{FaceConfig, InternalClip, Model, ParameterState, Resource};
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;
use std::io::{BufReader, Read};
use std::sync::{mpsc, Arc};
use std::time::Instant;

const STEP: f64 = 17.0;
/// 摘要的数值容差：|和差| ≤ TOL × 尺度
const TOL: f64 = 1e-6;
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
fn load(bytes: &[u8]) -> Ctx {
    let r = Resource::from_slice(bytes).expect("资源解析失败");
    Ctx { model: Model::new(r.pack).expect("模型建立失败"), set: r.action_set }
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
fn task_clip(ctx: &Ctx, task: &Value) -> Option<InternalClip> {
    task.get("internal").filter(|v| v.is_object()).map(|v| ctx.model.internal_clip_from_json(v).expect("内部段解析"))
}
fn task_ms(ctx: &Ctx, task: &Value, clip: Option<&InternalClip>) -> f64 {
    match clip {
        Some(c) => c.anim.ms,
        None => ctx.model.pack.animation(task["seg"].as_str().unwrap()).map(|a| a.ms).unwrap_or(0.0),
    }
}
/// 每个任务抽哪几帧：第一帧、中间那帧、最后一帧（帧序号，去重）
fn picks(n: usize) -> Vec<usize> {
    let mut v = vec![0, n / 2, n.saturating_sub(1)];
    v.dedup();
    v.retain(|&k| k < n);
    v
}

/// 一帧的两段字节流（同 check.rs run_frame）：姿态、绘制
fn run_frame(ctx: &Ctx, name: &str, clip: Option<&InternalClip>, face: &FaceConfig, t: f64, c: &mut Canon) -> (Vec<u8>, Vec<u8>) {
    c.clear();
    let pose = match ctx.model.sample(name, t, face, clip) {
        Ok(p) => p,
        Err(e) => {
            c.err(&format!("ERR:{}", e.0));
            let pb = c.buf.clone();
            c.clear();
            c.u32(u32::MAX as usize);
            c.err("ERR:无姿态");
            return (pb, c.buf.clone());
        }
    };
    c.pose(&ctx.model, &pose);
    let pb = c.buf.clone();
    c.clear();
    match ctx.model.drawables(&pose, None) {
        Ok(ds) => c.drawables(&ctx.model, &ds),
        Err(e) => {
            c.clear();
            c.u32(u32::MAX as usize);
            c.err(&format!("ERR:{}", e.0))
        }
    }
    (pb, c.buf.clone())
}

fn fnv(h: u32, bytes: &[u8]) -> u32 {
    bytes.iter().fold(h, |h, &x| (h ^ x as u32).wrapping_mul(0x01000193))
}
/// 每帧指纹：姿态流接着绘制流，FNV-1a 32
fn fingerprint(pose: &[u8], draw: &[u8]) -> u32 {
    let h = fnv(0x811c9dc5, &(pose.len() as u32).to_le_bytes());
    fnv(fnv(h, pose), draw)
}

// ---------------- 摘要（流拆成字段：同 check.rs parse_pose / parse_draw）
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
    if buf.get(0..4) == Some(&[0xff, 0xff, 0xff, 0xff]) {
        let mut i = 4;
        let (t, p) = rv(buf, &mut i);
        return vec![("错误".into(), t, p)];
    }
    let mut out = vec![];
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
    if buf.first() == Some(&canon::T_ERR) {
        let mut i = 0;
        let (t, p) = rv(buf, &mut i);
        return vec![("错误".into(), t, p)];
    }
    let mut out = vec![];
    let mut i = 0;
    let push = |out: &mut Vec<Item>, l: String, (t, p): (u8, Vec<u8>)| out.push((l, t, p));
    push(&mut out, "name".into(), rv(buf, &mut i));
    push(&mut out, "t".into(), rv(buf, &mut i));
    let nb = rc(buf, &mut i);
    out.push(("骨数".into(), 0xfe, (nb as u32).to_le_bytes().to_vec()));
    for b in 0..nb {
        let bn = model.pack.bones.get(b).map(|x| x.name.as_str()).unwrap_or("?");
        for f in ["world", "local.x", "local.y", "local.rotation", "local.scale"] {
            push(&mut out, format!("骨[{bn}].{f}"), rv(buf, &mut i));
        }
    }
    let ns = rc(buf, &mut i);
    out.push(("槽数".into(), 0xfe, (ns as u32).to_le_bytes().to_vec()));
    for s in 0..ns {
        let sn = model.pack.slots.get(s).map(|x| x.name.as_str()).unwrap_or("?");
        for f in ["attachment", "opacity", "blend"] {
            push(&mut out, format!("槽[{sn}].{f}"), rv(buf, &mut i));
        }
    }
    let no = rc(buf, &mut i);
    out.push(("order数".into(), 0xfe, (no as u32).to_le_bytes().to_vec()));
    for k in 0..no {
        push(&mut out, format!("order[{k}]"), rv(buf, &mut i));
    }
    push(&mut out, "position".into(), rv(buf, &mut i));
    for f in ["face.expression", "face.blink", "face.mouth"] {
        push(&mut out, f.into(), rv(buf, &mut i));
    }
    let nm = rc(buf, &mut i);
    out.push(("missing数".into(), 0xfe, (nm as u32).to_le_bytes().to_vec()));
    for k in 0..nm {
        push(&mut out, format!("missing[{k}]"), rv(buf, &mut i));
    }
    let nf = rc(buf, &mut i);
    out.push(("fallbacks数".into(), 0xfe, (nf as u32).to_le_bytes().to_vec()));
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
        _ => None,
    }
}
/// 字段类：去掉方括号里的名字和数字（「第12项[常规三维.右手].positions」→「第项[].positions」）
fn class_of(label: &str) -> String {
    let mut out = String::new();
    let mut depth = 0;
    for ch in label.chars() {
        match ch {
            '[' => {
                depth += 1;
                out.push(ch)
            }
            ']' => {
                depth -= 1;
                out.push(ch)
            }
            _ if depth > 0 || ch.is_ascii_digit() => {}
            _ => out.push(ch),
        }
    }
    out
}
/// 一条流的摘要：结构哈希 + 每个字段类 [个数, 和, 加权和, 尺度]
struct Digest {
    h: u32,
    cls: BTreeMap<String, [f64; 4]>,
}
fn digest(items: &[Item]) -> Digest {
    let mut h = 0x811c9dc5u32;
    let mut cls: BTreeMap<String, [f64; 4]> = BTreeMap::new();
    for (label, t, p) in items {
        h = fnv(h, label.as_bytes());
        h = fnv(h, &[*t]);
        match floats(*t, p) {
            Some(v) => {
                h = fnv(h, &(v.len() as u32).to_le_bytes());
                let e = cls.entry(class_of(label)).or_default();
                for x in v {
                    if !x.is_finite() {
                        // NaN / 无穷：记进结构（两边都该是同一种）
                        h = fnv(h, if x.is_nan() { b"nan" } else if x > 0.0 { b"+inf" } else { b"-inf" });
                        continue;
                    }
                    let g = e[0] as u64;
                    let w = 0.5 + ((g.wrapping_mul(2654435761) >> 7) % 1024) as f64 / 1024.0;
                    e[0] += 1.0;
                    e[1] += x;
                    e[2] += x * w;
                    e[3] += x.abs().max(1.0);
                }
            }
            None => h = fnv(h, p),
        }
    }
    Digest { h, cls }
}
fn digest_json(d: &Digest) -> Value {
    let mut m = Map::new();
    for (k, v) in &d.cls {
        m.insert(k.clone(), json!(v));
    }
    json!({"h": d.h, "c": m})
}
/// 和标准摘要比；None = 相同，Some(说明) = 不同
fn digest_cmp(std: &Value, rs: &Digest) -> Option<String> {
    if std["h"].as_u64() != Some(rs.h as u64) {
        return Some(format!("结构不同（结构哈希 标准 {} / Rust {}）", std["h"], rs.h));
    }
    let sc = std["c"].as_object().unwrap();
    if sc.len() != rs.cls.len() {
        return Some(format!("字段类数不同 标准 {} / Rust {}", sc.len(), rs.cls.len()));
    }
    let mut worst: Option<(f64, String)> = None;
    for (k, v) in sc {
        let Some(r) = rs.cls.get(k) else { return Some(format!("少了字段类 {k}")) };
        let s: Vec<f64> = v.as_array().unwrap().iter().map(|x| x.as_f64().unwrap()).collect();
        if s[0] != r[0] {
            return Some(format!("{k} 个数不同 标准 {} / Rust {}", s[0], r[0]));
        }
        let lim = TOL * s[3].max(1.0);
        let d1 = (s[1] - r[1]).abs() / lim;
        let d2 = (s[2] - r[2]).abs() / (1.5 * lim);
        let d = d1.max(d2);
        if d > 1.0 && worst.as_ref().is_none_or(|w| d > w.0) {
            worst = Some((d, format!("{k}：和 标准 {:e} / Rust {:e}，加权和 标准 {:e} / Rust {:e}（容差 {lim:.3e}）", s[1], r[1], s[2], r[2])));
        }
    }
    worst.map(|w| format!("超容差 {:.1} 倍：{}", w.0, w.1))
}

fn opt(a: &[String], k: &str) -> Option<String> {
    a.iter().position(|x| x == k).and_then(|i| a.get(i + 1).cloned())
}
fn threads(a: &[String]) -> usize {
    opt(a, "--threads").map(|s| s.parse().unwrap()).unwrap_or_else(|| std::thread::available_parallelism().map(|n| n.get()).unwrap_or(4))
}
fn desc(task: &Value) -> String {
    let mut s = format!("{}", task["seg"]);
    if let Some(f) = task.get("face").filter(|f| f.as_object().is_some_and(|o| !o.is_empty())) {
        s += &format!(" face={f}");
    }
    if let Some(p) = task.get("params") {
        s += &format!(" params={p}");
    }
    if task.get("internal").is_some_and(|v| v.is_object()) {
        s += " （内部段）";
    }
    s
}

/// 一个任务在 Rust 这边逐帧跑：返回 (段长, 指纹们, 抽样帧的 (t, 姿态摘要, 绘制摘要))
fn run_task(ctx: &Ctx, task: &Value, c: &mut Canon) -> (f64, Vec<u32>, Vec<(f64, Digest, Digest)>) {
    let clip = task_clip(ctx, task);
    let face = frame_face(ctx, task);
    let ms = task_ms(ctx, task, clip.as_ref());
    let ts = times(ms);
    let pk = picks(ts.len());
    let name = task["seg"].as_str().unwrap();
    let mut fps = Vec::with_capacity(ts.len());
    let mut dg = vec![];
    for (k, &t) in ts.iter().enumerate() {
        let (p, d) = run_frame(ctx, name, clip.as_ref(), &face, t, c);
        fps.push(fingerprint(&p, &d));
        if pk.contains(&k) {
            dg.push((t, digest(&parse_pose(&p, &ctx.model)), digest(&parse_draw(&d))));
        }
    }
    (ms, fps, dg)
}

fn record(a: &[String]) {
    let (res, tasks_p, out) = (&a[2], &a[3], &a[4]);
    let js = opt(a, "--js");
    let n = threads(a);
    let started = Instant::now();
    let r: Value = serde_json::from_slice(&std::fs::read(tasks_p).unwrap()).unwrap();
    let input = r.get("tasks").or_else(|| r.get("任务")).and_then(Value::as_array)
        .expect("录制输入须有 tasks 或 任务数组");
    let tasks: Arc<Vec<Value>> = Arc::new(input.iter().map(|t| {
        // 标准结果里的任务带 ms / 帧数（上次录的）；去掉，按这次的重算
        let mut t = t.clone();
        if let Some(o) = t.as_object_mut() {
            o.remove("ms");
            o.remove("帧数");
        }
        t
    }).collect());
    let bytes = Arc::new(std::fs::read(res).expect("读资源失败"));
    // 每个任务：ms、指纹、抽样（t, 姿态摘要 JSON, 绘制摘要 JSON），JS 来源时另记 Rust 摘要和 JS 摘要的比较
    type Out = (usize, f64, Vec<u32>, Vec<(f64, Value, Value)>, Option<String>);
    let (tx, rx) = mpsc::channel::<Out>();
    let mut hs = vec![];
    for shard in 0..n {
        let (tx, tasks, bytes, js) = (tx.clone(), tasks.clone(), bytes.clone(), js.clone());
        let res = res.clone();
        hs.push(std::thread::spawn(move || {
            let ctx = load(&bytes);
            let mut c = Canon::default();
            match js {
                None => {
                    for i in (shard..tasks.len()).step_by(n) {
                        let (ms, fps, dg) = run_task(&ctx, &tasks[i], &mut c);
                        tx.send((i, ms, fps, dg.into_iter().map(|(t, p, d)| (t, digest_json(&p), digest_json(&d))).collect(), None)).unwrap();
                    }
                }
                Some(js) => {
                    // 同 check verify：node reference.js stream 分片 i % n == shard，逐帧 [idx u32][t f64][姿态长 u32][姿态][绘制长 u32][绘制]
                    let mut child = std::process::Command::new("node")
                        .args([&js, "stream", &res, &shard.to_string(), &n.to_string()])
                        .stdout(std::process::Stdio::piped())
                        .spawn()
                        .expect("node stream");
                    let mut rd = BufReader::with_capacity(1 << 22, child.stdout.take().unwrap());
                    let (mut head, mut len) = ([0u8; 12], [0u8; 4]);
                    let mut cur: Option<(usize, Option<InternalClip>, FaceConfig, Vec<f64>, Vec<u32>, Vec<(f64, Value, Value)>, Option<String>)> = None;
                    let flush = |cur: &mut Option<(usize, Option<InternalClip>, FaceConfig, Vec<f64>, Vec<u32>, Vec<(f64, Value, Value)>, Option<String>)>, ctx: &Ctx| {
                        if let Some((i, clip, _, ts, fps, dg, bad)) = cur.take() {
                            let ms = task_ms(ctx, &tasks[i], clip.as_ref());
                            let bad = if ts != times(ms) { Some(format!("JS 的帧时刻和 Rust 段长 {ms} 对不上")) } else { bad };
                            tx.send((i, ms, fps, dg, bad)).unwrap();
                        }
                    };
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
                        if cur.as_ref().map(|x| x.0) != Some(idx) {
                            flush(&mut cur, &ctx);
                            let task = &tasks[idx];
                            cur = Some((idx, task_clip(&ctx, task), frame_face(&ctx, task), vec![], vec![], vec![], None));
                        }
                        let x = cur.as_mut().unwrap();
                        let (rp, rdw) = run_frame(&ctx, tasks[idx]["seg"].as_str().unwrap(), x.1.as_ref(), &x.2, t, &mut c);
                        x.3.push(t);
                        x.4.push(fingerprint(&rp, &rdw));
                        // 抽样帧：第一、中间、最后那帧（段长先按 Rust 算，录完再核对 JS 的帧时刻一样）
                        let ms = task_ms(&ctx, &tasks[idx], x.1.as_ref());
                        let ts = times(ms);
                        if picks(ts.len()).iter().any(|&k| ts[k] == t) {
                            let (jpd, jdd) = (digest(&parse_pose(&jp, &ctx.model)), digest(&parse_draw(&jd)));
                            let (pj, dj) = (digest_json(&jpd), digest_json(&jdd));
                            let (rpd, rdd) = (digest(&parse_pose(&rp, &ctx.model)), digest(&parse_draw(&rdw)));
                            if x.6.is_none() {
                                x.6 = digest_cmp(&pj, &rpd).map(|s| format!("t={t} 姿态 {s}")).or(digest_cmp(&dj, &rdd).map(|s| format!("t={t} 绘制 {s}")));
                            }
                            x.5.push((t, pj, dj));
                        }
                    }
                    flush(&mut cur, &ctx);
                    child.wait().unwrap();
                }
            }
        }));
    }
    drop(tx);
    let mut got: Vec<Option<Out>> = (0..tasks.len()).map(|_| None).collect();
    for o in rx {
        let i = o.0;
        got[i] = Some(o);
    }
    for h in hs {
        h.join().unwrap();
    }
    let mut out_tasks = vec![];
    let mut fp = vec![];
    let mut samples = vec![];
    let mut bad = 0;
    let mut frames = 0;
    for (i, g) in got.into_iter().enumerate() {
        let (_, ms, fps, dg, b) = g.unwrap_or_else(|| panic!("任务 {i} 没有结果"));
        if let Some(b) = b {
            bad += 1;
            if bad <= 10 {
                println!("录的时候 Rust 摘要和 JS 不在容差内：任务{i} {}：{b}", desc(&tasks[i]));
            }
        }
        frames += fps.len();
        let mut t = tasks[i].clone();
        t.as_object_mut().unwrap().insert("ms".into(), json!(ms));
        t.as_object_mut().unwrap().insert("帧数".into(), json!(fps.len()));
        out_tasks.push(t);
        for x in fps {
            fp.extend_from_slice(&x.to_le_bytes());
        }
        for (t, p, d) in dg {
            samples.push(json!({"i": i, "t": t, "姿态": p, "绘制": d}));
        }
    }
    std::fs::create_dir_all(out).unwrap();
    let src = if js.is_some() { "JS 参考引擎（摘要）+ Rust（指纹，录时已和 JS 比过摘要）" } else { "Rust" };
    let meta = json!({"来源": src, "步长": STEP, "抽样": "每个任务的第一帧、中间那帧、最后一帧", "容差": TOL, "任务": out_tasks});
    std::fs::write(format!("{out}/任务.json"), serde_json::to_vec(&meta).unwrap()).unwrap();
    std::fs::write(format!("{out}/指纹.bin"), &fp).unwrap();
    std::fs::write(format!("{out}/抽样.json"), serde_json::to_vec(&json!({"帧": samples})).unwrap()).unwrap();
    println!("录 数值：{} 个任务、{frames} 帧的指纹，抽样 {} 帧的摘要（来源：{src}），用时 {:.0} 秒", tasks.len(), samples.len(), started.elapsed().as_secs_f64());
    if bad > 0 {
        println!("录的时候有 {bad} 个任务 Rust 和 JS 不在容差内，不能当标准");
        std::process::exit(1);
    }
}

fn compare(a: &[String]) {
    let (res, dir) = (&a[2], &a[3]);
    let n = threads(a);
    let list: usize = opt(a, "--list").map(|s| s.parse().unwrap()).unwrap_or(5);
    let started = Instant::now();
    let meta: Value = serde_json::from_slice(&std::fs::read(format!("{dir}/任务.json")).expect("读 任务.json")).unwrap();
    let tasks: Arc<Vec<Value>> = Arc::new(meta["任务"].as_array().unwrap().clone());
    let fp = std::fs::read(format!("{dir}/指纹.bin")).expect("读 指纹.bin");
    let samples: Value = serde_json::from_slice(&std::fs::read(format!("{dir}/抽样.json")).expect("读 抽样.json")).unwrap();
    let mut by_task: BTreeMap<usize, Vec<Value>> = BTreeMap::new();
    for s in samples["帧"].as_array().unwrap() {
        by_task.entry(s["i"].as_u64().unwrap() as usize).or_default().push(s.clone());
    }
    let by_task = Arc::new(by_task);
    // 每个任务在指纹文件里的起点
    let mut offs = vec![];
    let mut o = 0usize;
    for t in tasks.iter() {
        offs.push(o);
        o += t["帧数"].as_u64().unwrap() as usize;
    }
    assert_eq!(o * 4, fp.len(), "指纹.bin 长度和 任务.json 的帧数对不上");
    let std_fp: Arc<Vec<u32>> = Arc::new(fp.chunks_exact(4).map(|c| u32::from_le_bytes(c.try_into().unwrap())).collect());
    let offs = Arc::new(offs);
    let bytes = Arc::new(std::fs::read(res).expect("读资源失败"));
    // 每个任务：(i, 帧数, 逐位相同帧数, 第一处不同的说明, 抽样帧数, 抽样不同帧数, 第一处抽样不同的说明)
    type Out = (usize, usize, usize, Option<String>, usize, usize, Option<String>);
    let (tx, rx) = mpsc::channel::<Out>();
    let mut hs = vec![];
    for shard in 0..n {
        let (tx, tasks, bytes, std_fp, offs, by_task) = (tx.clone(), tasks.clone(), bytes.clone(), std_fp.clone(), offs.clone(), by_task.clone());
        hs.push(std::thread::spawn(move || {
            let ctx = load(&bytes);
            let mut c = Canon::default();
            for i in (shard..tasks.len()).step_by(n) {
                let task = &tasks[i];
                let want_n = task["帧数"].as_u64().unwrap() as usize;
                let (ms, fps, dg) = run_task(&ctx, task, &mut c);
                let mut first = None;
                if ms != task["ms"].as_f64().unwrap() || fps.len() != want_n {
                    first = Some(format!("段长不同：标准 {} 毫秒 {want_n} 帧 / Rust {ms} 毫秒 {} 帧", task["ms"], fps.len()));
                }
                let ts = times(ms);
                let mut same = 0;
                for k in 0..fps.len().min(want_n) {
                    if fps[k] == std_fp[offs[i] + k] {
                        same += 1;
                    } else if first.is_none() {
                        first = Some(format!("t={} 起帧指纹不同（姿态或绘制的字节变了）", ts[k]));
                    }
                }
                let std_s: &[Value] = by_task.get(&i).map(|v| v.as_slice()).unwrap_or(&[]);
                let (mut an_bad, mut an_first) = (0, None);
                for s in std_s {
                    let st = s["t"].as_f64().unwrap();
                    let r = match dg.iter().find(|x| x.0 == st) {
                        None => Some(format!("Rust 没有 t={st} 这帧")),
                        Some((t, p, d)) => digest_cmp(&s["姿态"], p).map(|x| format!("t={t} 姿态 {x}")).or(digest_cmp(&s["绘制"], d).map(|x| format!("t={t} 绘制 {x}"))),
                    };
                    if r.is_some() {
                        an_bad += 1;
                        if an_first.is_none() {
                            an_first = r;
                        }
                    }
                }
                tx.send((i, want_n, same, first, std_s.len(), an_bad, an_first)).unwrap();
            }
        }));
    }
    drop(tx);
    let mut rows: Vec<Out> = rx.into_iter().collect();
    for h in hs {
        h.join().unwrap();
    }
    rows.sort_by_key(|r| r.0);
    let (mut frames, mut same, mut bad_tasks) = (0, 0, 0);
    let (mut an, mut an_ok) = (0, 0);
    let mut shown = 0;
    for (i, nf, s, first, na, nb, afirst) in &rows {
        frames += nf;
        same += s;
        an += na;
        an_ok += na - nb;
        if first.is_some() || afirst.is_some() {
            bad_tasks += 1;
            if shown < list {
                shown += 1;
                let t = &tasks[*i];
                println!("不同：任务{i} {}：{}{}", desc(t), first.clone().unwrap_or_else(|| "指纹相同".into()),
                    afirst.as_ref().map(|x| format!("；抽样摘要 {x}")).unwrap_or_else(|| if *na > 0 { "；抽样摘要在容差内".into() } else { String::new() }));
            }
        }
    }
    if bad_tasks > shown {
        println!("另有 {} 个任务不同未列出", bad_tasks - shown);
    }
    println!("对照 数值：{} 个任务、{frames} 帧，指纹相同 {same} 帧、不同 {} 帧；抽样摘要 {an} 帧，容差内 {an_ok}、不同 {}；{} 路，用时 {:.0} 秒（标准来源：{}）",
        tasks.len(), frames - same, an - an_ok, n, started.elapsed().as_secs_f64(), meta["来源"].as_str().unwrap_or("?"));
    if bad_tasks > 0 {
        std::process::exit(1);
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    match a.get(1).map(String::as_str) {
        Some("record") if a.len() >= 5 => record(&a),
        Some("compare") if a.len() >= 4 => compare(&a),
        _ => {
            eprintln!("用法：regress_num record <资源.json> <任务.json> <输出目录> [--js reference.js] [--threads N]\n      regress_num compare <资源.json> <标准目录> [--threads N] [--list K]");
            std::process::exit(2);
        }
    }
}
