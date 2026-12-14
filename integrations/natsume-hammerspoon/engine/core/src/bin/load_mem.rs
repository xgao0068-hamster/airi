//! 装包内存：装包前后进程 footprint（和「活动监视器」「footprint」命令同一个数）、malloc 在用 / 占着的字节和块数。
//!   load_mem <资源.json> [old|new]
//! old = 渲染器原来的接法（整个读进内存 → Resource::without_images → Model::new）；new = `Resource::open`（映射文件、流式解析）→ Model::new。
//! 两种都留着动作集（原生宿主 HostEngine 要用），和渲染器进程里一样。
//! 用系统分配器（不包计数），数和渲染器进程里一样。macOS 才有这些数。
#[cfg(target_os = "macos")]
mod mac {
    use std::ffi::c_void;
    #[repr(C)]
    #[derive(Default, Clone, Copy)]
    pub struct MallocStats {
        pub blocks_in_use: u32,
        pub size_in_use: usize,
        pub max_size_in_use: usize,
        pub size_allocated: usize,
    }
    unsafe extern "C" {
        fn malloc_zone_statistics(zone: *mut c_void, stats: *mut MallocStats);
        fn malloc_zone_pressure_relief(zone: *mut c_void, goal: usize) -> usize;
        fn proc_pid_rusage(pid: i32, flavor: i32, buffer: *mut c_void) -> i32;
        fn getpid() -> i32;
    }
    pub fn stats() -> MallocStats {
        let mut s = MallocStats::default();
        unsafe { malloc_zone_statistics(std::ptr::null_mut(), &mut s) };
        s
    }
    pub fn relief() -> usize {
        unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) }
    }
    /// rusage_info_v0.ri_phys_footprint（第 10 个 u64）
    pub fn footprint() -> u64 {
        let mut b = [0u64; 32];
        unsafe { proc_pid_rusage(getpid(), 0, b.as_mut_ptr() as *mut c_void) };
        b[9]
    }
}

#[cfg(target_os = "macos")]
fn main() {
    use mac::*;
    use natsume_core::{Clip, FrameEngine, Model, Resource};
    use std::rc::Rc;
    let a: Vec<String> = std::env::args().collect();
    let (res, mode) = (&a[1], a.get(2).map(|s| s.as_str()).unwrap_or("new"));
    let mb = |x: f64| x / 1048576.0;
    let show = |label: &str| {
        let s = stats();
        println!(
            "{label:<18} footprint {:7.1} MB   malloc 在用 {:6.1} MB / 占着 {:6.1} MB（碎片 {:5.1} MB）  块 {}",
            mb(footprint() as f64),
            mb(s.size_in_use as f64),
            mb(s.size_allocated as f64),
            mb(s.size_allocated as f64 - s.size_in_use as f64),
            s.blocks_in_use
        );
    };
    show("装包前");
    let f0 = footprint();
    let t0 = std::time::Instant::now();
    // 原生宿主（HostEngine）还要留着动作集
    let mut _set = None;
    let model = match mode {
        "old" => {
            let bytes = std::fs::read(res).expect("读资源");
            let r = Resource::without_images(&bytes).expect("资源");
            _set = Some(r.action_set);
            Rc::new(Model::new(r.pack).expect("模型"))
        }
        _ => {
            let r = Resource::open(std::path::Path::new(res)).expect("装包");
            _set = Some(r.action_set);
            Rc::new(Model::new(r.pack).expect("模型"))
        }
    };
    let ms = t0.elapsed().as_secs_f64() * 1e3;
    let anims = &model.pack.animations;
    let maps: usize = anims.iter().map(|(_, a)| (a.bone_map.len() + a.slot_map.len()) * 4 + a.animated.len() * 4 + a.bone_tracks.len() * std::mem::size_of::<natsume_core::pack::BoneTracks>() + a.slot_tracks.len() * std::mem::size_of::<natsume_core::pack::SlotTracks>()).sum();
    println!("关键帧存储 {:.1} MB；各段的表 {:.1} MB", mb(anims[0].1.tracks.bytes() as f64), mb(maps as f64));
    show("装包后");
    relief();
    show("还内存后");
    std::thread::sleep(std::time::Duration::from_secs(3));
    relief();
    show("3 秒后");
    let f1 = footprint();
    // 再跑一会儿帧引擎（投影件缓存等按需建的东西建起来）
    let mut eng = FrameEngine::new(model.clone()).unwrap();
    let idle = eng.clip_index("姿势.候命.停住").unwrap();
    for k in 0..60 {
        eng.frame(Clip::Pack(idle), k as f64 * 33.3).unwrap();
    }
    relief();
    show("待机 60 帧后");
    println!("模式 {mode}：装包 {ms:.0} 毫秒；装包后常驻增量（3 秒后）{:.1} MB", mb(f1 as f64 - f0 as f64));
}

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("只在 macOS 上量");
}
