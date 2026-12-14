//! 帧变化判断：和「上一次真正画出来的那帧」比，肉眼看不出差别就不画、不提交、不 present。
//!
//! 为什么：待机呼吸每帧顶点最多只挪 0.02 像素（11-11 用转储量的），30 帧里绝大多数帧和上一帧看起来一样；
//! 而每画一帧（wgpu 提交 + CAMetalLayer present）在本机约要 0.1% CPU（30 帧就是约 3%），省下的就是 CPU。
//! 和「上次画的」比而不是和上一帧比，所以慢慢累积的位移到阈值就会画一次，不会漂走。
//!
//! 判为「要画」的条件（任一）：
//! - 视图（画布尺寸、根点、缩放、裁切、整体不透明度、底色）变了；
//! - 项数、每项的槽/图/类型变了，或任一数组长度变了，或借来的数组换了地址，或自有的索引/uv 内容变了；
//! - 任一顶点位移 × 缩放 ≥ `threshold_px` 像素；
//! - 不透明度、形变权重、逐顶点亮度变化 ≥ 0.5/255（会让某个像素差 1 级）。
//!
//! 投影件的 depth 不比：它只决定同一件里谁挡谁，位置几乎没动时深度也几乎没动。
//! 关掉：`threshold_px = 0`（环境变量 NATSUME_SKIP_PX=0），每帧都画，用来对照。

use std::borrow::Cow;

use crate::frame::{Item, View};

const LEVEL: f64 = 0.5 / 255.0;

pub struct ChangeGate {
    /// 位移阈值（像素）。默认 0.05；0 = 每帧都画。
    pub threshold_px: f64,
    last: Option<Snapshot>,
    /// 统计：判过几帧、画了几帧
    pub seen: u64,
    pub drawn: u64,
}

struct Snapshot {
    view: View,
    items: Vec<ItemSnap>,
}

struct ItemSnap {
    slot: String,
    images: (String, Option<String>),
    kind: u8,
    opacity: f64,
    blend: f64,
    positions: Vec<f32>,
    shade: Option<Vec<f32>>,
    /// 其余数组：借来的记 (地址, 长度)，自有的记内容哈希
    shapes: Vec<(usize, usize)>,
}

fn sig_f(a: &Cow<[f32]>) -> (usize, usize) {
    match a {
        Cow::Borrowed(x) => (x.as_ptr() as usize, x.len()),
        Cow::Owned(x) => (hash(bytemuck::cast_slice(x)), x.len()),
    }
}
fn sig_i(a: &Cow<[u16]>) -> (usize, usize) {
    match a {
        Cow::Borrowed(x) => (x.as_ptr() as usize, x.len()),
        Cow::Owned(x) => (hash(bytemuck::cast_slice(x)), x.len()),
    }
}
fn hash(b: &[u8]) -> usize {
    // FNV-1a，够用：只用来发现「自有的 uv/索引换了内容」（裁面拓扑变化），撞上也只是少画一帧
    let mut h: u64 = 0xcbf29ce484222325;
    for &x in b {
        h = (h ^ x as u64).wrapping_mul(0x100000001b3);
    }
    h as usize
}

/// 两组数的最大差。按 256 个一块算（块内不提前退出，编译器能向量化），块之间超阈值就可以停，但这里一般要扫完（大多数帧没变）。
fn max_diff(a: &[f32], b: &[f32]) -> f32 {
    a.chunks(256).zip(b.chunks(256)).map(|(x, y)| x.iter().zip(y).fold(0.0f32, |m, (p, q)| m.max((p - q).abs()))).fold(0.0, f32::max)
}

fn kind(it: &Item) -> u8 {
    match (&it.mix, &it.projected) {
        (Some(_), _) => 1,
        (_, Some(p)) => 2 + p.back.is_some() as u8 * 2 + p.shade.is_some() as u8,
        _ => 0,
    }
}

fn shapes(it: &Item) -> Vec<(usize, usize)> {
    let mut v = vec![sig_f(&it.uv), sig_i(&it.indices)];
    if let Some(m) = &it.mix {
        v.push(sig_f(&m.uv2));
    }
    if let Some(p) = &it.projected {
        v.push((0, p.depth.len()));
        if let Some(o) = &p.occlusion_indices {
            v.push(sig_i(o));
        }
        if let Some(b) = &p.back {
            v.push(sig_f(&b.uv));
            v.push(sig_f(&b.surface));
        }
    }
    v
}

fn images<'a>(it: &'a Item) -> (&'a str, Option<&'a str>) {
    let mut i = it.images();
    (i.next().unwrap_or(""), i.next())
}

impl ChangeGate {
    pub fn new(threshold_px: f64) -> Self {
        ChangeGate { threshold_px, last: None, seen: 0, drawn: 0 }
    }

    pub fn from_env() -> Self {
        ChangeGate::new(std::env::var("NATSUME_SKIP_PX").ok().and_then(|v| v.parse().ok()).unwrap_or(0.05))
    }

    /// 别处已经判过（核心那条路由核心按 RedrawThreshold 判）：只记统计。
    pub fn note(&mut self, drawn: bool) {
        self.seen += 1;
        self.drawn += drawn as u64;
    }

    /// 窗口、画布位置、可见性变了时调用：下一帧一定画。
    pub fn invalidate(&mut self) {
        self.last = None;
    }

    /// 这一帧要不要画。返回 true 时记下这一帧作为新的比较基准（调用方必须真的去画）。
    pub fn should_draw(&mut self, items: &[Item], view: &View) -> bool {
        self.seen += 1;
        let changed = self.threshold_px <= 0.0 || self.last.as_ref().is_none_or(|s| self.differs(s, items, view));
        if changed {
            self.drawn += 1;
            self.last = Some(Snapshot {
                view: view.clone(),
                items: items
                    .iter()
                    .map(|it| {
                        let (a, b) = images(it);
                        ItemSnap {
                            slot: it.slot.to_string(),
                            images: (a.to_string(), b.map(str::to_string)),
                            kind: kind(it),
                            opacity: it.opacity,
                            blend: it.mix.as_ref().map_or(0.0, |m| m.blend),
                            positions: it.positions.to_vec(),
                            shade: it.projected.as_ref().and_then(|p| p.shade.as_ref().map(|s| s.to_vec())),
                            shapes: shapes(it),
                        }
                    })
                    .collect(),
            });
        }
        changed
    }

    fn differs(&self, s: &Snapshot, items: &[Item], view: &View) -> bool {
        if s.view != *view || s.items.len() != items.len() {
            return true;
        }
        let Ok(r) = view.resolve() else { return true };
        // 世界坐标 → 画布像素
        let limit = (self.threshold_px / r.scale) as f32;
        for (a, it) in s.items.iter().zip(items) {
            let (i1, i2) = images(it);
            if a.slot != it.slot || a.images.0 != i1 || a.images.1.as_deref() != i2 || a.kind != kind(it) {
                return true;
            }
            if (a.opacity - it.opacity).abs() * r.opacity >= LEVEL || (a.blend - it.mix.as_ref().map_or(0.0, |m| m.blend)).abs() >= LEVEL {
                return true;
            }
            if a.positions.len() != it.positions.len() || a.shapes != shapes(it) {
                return true;
            }
            if max_diff(&a.positions, &it.positions) >= limit {
                return true;
            }
            let shade = it.projected.as_ref().and_then(|p| p.shade.as_deref());
            match (&a.shade, shade) {
                (None, None) => {}
                (Some(x), Some(y)) if x.len() == y.len() => {
                    if x.iter().zip(y).any(|(p, q)| ((p - q).abs() as f64) >= LEVEL) {
                        return true;
                    }
                }
                _ => return true,
            }
        }
        false
    }
}
