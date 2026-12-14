//! 性能基准：帧引擎每帧耗时（中位数 / p99）、每帧堆分配次数、装包后常驻堆内存；参考接口（JS 形状）耗时。
//!   bench <资源.json> [秒数=20]
use natsume_core::{Clip, FrameEngine, Model, Resource};
use std::alloc::{GlobalAlloc, Layout, System};
use std::rc::Rc;
use std::sync::atomic::{AtomicIsize, AtomicUsize, Ordering::Relaxed};
use std::time::Instant;

/// 数堆分配次数和当前字节数（只在这个基准程序里用）
struct Counting;
static ALLOCS: AtomicUsize = AtomicUsize::new(0);
static BYTES: AtomicIsize = AtomicIsize::new(0);
static PEAK: AtomicIsize = AtomicIsize::new(0);
fn bump(n: isize) {
    let v = BYTES.fetch_add(n, Relaxed) + n;
    PEAK.fetch_max(v, Relaxed);
}
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        ALLOCS.fetch_add(1, Relaxed);
        bump(l.size() as isize);
        unsafe { System.alloc(l) }
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        BYTES.fetch_sub(l.size() as isize, Relaxed);
        unsafe { System.dealloc(p, l) }
    }
    unsafe fn realloc(&self, p: *mut u8, l: Layout, n: usize) -> *mut u8 {
        ALLOCS.fetch_add(1, Relaxed);
        bump(n as isize - l.size() as isize);
        unsafe { System.realloc(p, l, n) }
    }
}
#[global_allocator]
static A: Counting = Counting;

fn pct(v: &mut [f64], p: f64) -> f64 {
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    v[((v.len() - 1) as f64 * p).round() as usize]
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let res = &a[1];
    let secs: f64 = a.get(2).map(|s| s.parse().unwrap()).unwrap_or(20.0);
    let t0 = Instant::now();
    let bytes = std::fs::read(res).expect("读资源");
    let base = BYTES.load(Relaxed);
    PEAK.store(base, Relaxed);
    let model = {
        let r = Resource::without_images(&bytes).expect("资源");
        if std::env::var("NATSUME_MEM").is_ok() {
            eprintln!("解析后（含资源字节 {:.1} MB）堆 {:.1} MB", bytes.len() as f64 / 1048576.0, BYTES.load(Relaxed) as f64 / 1048576.0);
        }
        let pack = r.pack;
        drop(r.images);
        drop(r.action_set);
        if std::env::var("NATSUME_MEM").is_ok() {
            eprintln!("只剩 Pack 时堆 {:.1} MB", BYTES.load(Relaxed) as f64 / 1048576.0);
        }
        Rc::new(Model::new(pack).expect("模型"))
    }; // Resource（动作集、图片 data URL）在这里释放
    drop(bytes);
    let load_ms = t0.elapsed().as_secs_f64() * 1e3;
    let heap_after_load = BYTES.load(Relaxed);
    let mut eng = FrameEngine::new(model.clone()).unwrap();
    let idle = eng.clip_index("姿势.候命.停住").unwrap();
    let ms = model.pack.animations[idle].1.ms;

    // 1) 待机 30 帧：连续播放 secs 秒（模拟真实时序：t 每帧 +1000/30，循环）
    let frames = (secs * 30.0) as usize;
    for k in 0..90 {
        eng.frame(Clip::Pack(idle), (k as f64 * 1000.0 / 30.0) % ms).unwrap();
    }
    let mut times = Vec::with_capacity(frames);
    let mut redraws = 0;
    let allocs0 = ALLOCS.load(Relaxed);
    for k in 0..frames {
        let t = (k as f64 * 1000.0 / 30.0) % ms;
        let s = Instant::now();
        let f = eng.frame(Clip::Pack(idle), t).unwrap();
        times.push(s.elapsed().as_secs_f64() * 1e3);
        redraws += f.redraw as usize;
    }
    let allocs = ALLOCS.load(Relaxed) - allocs0;
    let heap_engine = BYTES.load(Relaxed);
    let (med, p99) = (pct(&mut times.clone(), 0.5), pct(&mut times, 0.99));
    let mean = times.iter().sum::<f64>() / times.len() as f64;

    // 2) 140 段全部（17 毫秒步长，每段从头播到尾）
    let mut all = vec![];
    let allocs1 = ALLOCS.load(Relaxed);
    let mut nframes = 0;
    for i in 0..model.pack.animations.len() {
        let m = model.pack.animations[i].1.ms;
        let mut t = 0.0;
        while t <= m {
            let s = Instant::now();
            eng.frame(Clip::Pack(i), t).unwrap();
            all.push(s.elapsed().as_secs_f64() * 1e3);
            t += 17.0;
            nframes += 1;
        }
    }
    let allocs_all = ALLOCS.load(Relaxed) - allocs1;
    let mean_all = all.iter().sum::<f64>() / all.len() as f64;
    let (med_all, p99_all) = (pct(&mut all.clone(), 0.5), pct(&mut all, 0.99));

    // 3) 参考接口（JS 形状：Model.sample + Model.drawables，会分配）待机段
    let face = Default::default();
    let mut refs = vec![];
    for k in 0..300 {
        let t = (k as f64 * 1000.0 / 30.0) % ms;
        let s = Instant::now();
        let p = model.sample("姿势.候命.停住", t, &face, None).unwrap();
        std::hint::black_box(model.drawables(&p, None).unwrap());
        refs.push(s.elapsed().as_secs_f64() * 1e3);
    }
    let ref_med = pct(&mut refs, 0.5);

    // 4) 分项：求姿态 / 五官 / 几何（待机段）
    {
        use natsume_core::sampler::{sample_into, PoseBuf};
        let pack = &model.pack;
        let anim = &pack.animations[idle].1;
        let mut buf = PoseBuf::new(pack);
        let mut fs = natsume_core::face::FaceState::new(pack, &Default::default()).unwrap();
        let mut out = natsume_core::DrawFrame::default();
        let (mut ts, mut tf, mut tg) = (0.0, 0.0, 0.0);
        let n = 600;
        for k in 0..n {
            let t = (k as f64 * 1000.0 / 30.0) % ms;
            let a = Instant::now();
            sample_into(pack, anim, t, &mut buf);
            let b = Instant::now();
            fs.apply(pack, &model.roles, &anim.events, t, &mut buf.slots, &buf.world, None);
            let c = Instant::now();
            model.geometry.build(pack, &buf.world, &buf.slots, &buf.order, None, false, &mut out).unwrap();
            let d = Instant::now();
            ts += (b - a).as_secs_f64();
            tf += (c - b).as_secs_f64();
            tg += (d - c).as_secs_f64();
        }
        let per = |x: f64| x / n as f64 * 1e3;
        println!("分项（待机段平均）：求姿态 {:.4}  五官 {:.4}  几何 {:.4} 毫秒；animated 骨 {} 根", per(ts), per(tf), per(tg), anim.animated.len());
    }
    let mb = |b: isize| b as f64 / 1048576.0;
    println!("装包（读+解析+编译，不读图片）{load_ms:.0} 毫秒；装包峰值堆 {:.1} MB（含资源文件字节 {:.1} MB）；装包后常驻堆 {:.1} MB；帧引擎预热后堆 {:.1} MB", mb(PEAK.load(Relaxed)), mb(base), mb(heap_after_load), mb(heap_engine));
    println!("帧引擎 待机 30 帧 × {frames} 帧：中位 {med:.4} 毫秒  p99 {p99:.4}  平均 {mean:.4}；要重画 {redraws}/{frames} 帧；每帧堆分配 {:.2} 次", allocs as f64 / frames as f64);
    println!("帧引擎 140 段（17 毫秒步长，{nframes} 帧）：中位 {med_all:.4} 毫秒  p99 {p99_all:.4}  平均 {mean_all:.4}；共分配 {allocs_all} 次（含换段）");
    println!("参考接口（JS 形状 sample+drawables）待机：中位 {ref_med:.4} 毫秒");
}
