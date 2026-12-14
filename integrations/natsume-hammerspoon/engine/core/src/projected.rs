//! 投影蒙皮（compile 编译模板，sample 每帧求；格式见 hammerspoon/plugins/动作引擎/投影蒙皮格式.md）：三维关节 → 四元数插值 / FK / LBS → 正交投影，含背图、着色、外部骨、遮挡索引。
//!
//! 输出改为「每个三维顶点一份」（JS 是每个三角角点一份，同一顶点重复约 5 次）：
//! 位置 / 深度 / 亮度按顶点写，角点 → 顶点的映射 `corner_vertex` 是静态表，渲染器或 [`expand_corners`] 用它展开。
//! 优化（各有一句为什么）：
//! - 着色只要法线方向：用 3×3 伴随矩阵代替逆矩阵（差一个正比例，归一化后相同，只保留行列式符号），省 9 次除法；
//! - 三维三角退化检查只在 `strict` 时做（资产校验用；正常资产不会触发，帧引擎默认关）；
//! - 输入（锚骨、外部骨世界矩阵、权重）和上次逐位相同就直接拷上次结果（[`Cache`]），关掉：`ProjectedTemplate::reuse = false`。
use crate::jsmath::{self, hypot};
use crate::math::{self, M2};
use crate::pack::ProjectedDef;
use crate::{Error, Result};
use std::cell::RefCell;
use std::rc::Rc;

pub type M4 = [f64; 16];
const ID4: M4 = [1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1.];

#[inline]
fn mul4(a: &M4, b: &M4) -> M4 {
    let mut o = [0.0; 16];
    for i in 0..16 {
        let (r, c) = (i % 4, i >> 2);
        let mut s = 0.0;
        for k in 0..4 {
            s += a[k * 4 + r] * b[c * 4 + k];
        }
        o[i] = s;
    }
    o
}
fn quat_matrix(t: &[f64; 3], q: &[f64; 4]) -> M4 {
    let [x, y, z, w] = *q;
    [
        1. - 2. * (y * y + z * z), 2. * (x * y + z * w), 2. * (x * z - y * w), 0.,
        2. * (x * y - z * w), 1. - 2. * (x * x + z * z), 2. * (y * z + x * w), 0.,
        2. * (x * z + y * w), 2. * (y * z - x * w), 1. - 2. * (x * x + y * y), 0.,
        t[0], t[1], t[2], 1.,
    ]
}
fn point4(m: &M4, v: &[f64; 3]) -> [f64; 3] {
    std::array::from_fn(|r| m[r] * v[0] + m[4 + r] * v[1] + m[8 + r] * v[2] + m[12 + r])
}
fn inverse4(m: &M4) -> Result<M4> {
    let (a, b, c, d, e, f, g, h, i) = (m[0], m[4], m[8], m[1], m[5], m[9], m[2], m[6], m[10]);
    let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
    if det.abs() < 1e-15 {
        return Err(Error::new("三维矩阵不可逆"));
    }
    let mut out = [
        (e * i - f * h) / det, (f * g - d * i) / det, (d * h - e * g) / det, 0.,
        (c * h - b * i) / det, (a * i - c * g) / det, (b * g - a * h) / det, 0.,
        (b * f - c * e) / det, (c * d - a * f) / det, (a * e - b * d) / det, 0.,
        0., 0., 0., 1.,
    ];
    let t = point4(&out, &[m[12], m[13], m[14]]);
    out[12] = -t[0];
    out[13] = -t[1];
    out[14] = -t[2];
    Ok(out)
}
pub fn quat_slerp(a: &[f64; 4], b: &[f64; 4], t: f64) -> [f64; 4] {
    let mut dot = 0.0;
    for i in 0..4 {
        dot += a[i] * b[i];
    }
    let mut to = *b;
    if dot < 0.0 {
        dot = -dot;
        to = b.map(|x| -x);
    }
    dot = jsmath::min(1.0, jsmath::max(-1.0, dot));
    let out: [f64; 4] = if dot > 0.9995 {
        std::array::from_fn(|i| a[i] + (to[i] - a[i]) * t)
    } else {
        let theta = jsmath::acos(dot);
        let sin = jsmath::sin(theta);
        let u = jsmath::sin((1.0 - t) * theta) / sin;
        let v = jsmath::sin(t * theta) / sin;
        std::array::from_fn(|i| a[i] * u + to[i] * v)
    };
    let len = hypot(out);
    out.map(|x| x / len)
}

/// 每次 sample 的可复用状态
struct Cache {
    base_weight: f64,
    base: Vec<M4>,
    have_base: bool,
    controls: Vec<M4>,
    skin: Vec<M4>,
    /// 每组：X / Y / 深度三行（3×4），以及法线变换（伴随矩阵 × 行列式符号）
    rows: Vec<[f64; 12]>,
    adj: Vec<[f64; 9]>,
    /// 本次 / 上次的「外部骨相对锚骨」变换（每个 6 个数）
    rel: Vec<f64>,
    last_rel: Vec<f64>,
    last_weight: f64,
    /// 三维部分的结果：每顶点投影平面坐标 X、Y（锚骨局部）、深度、亮度
    xy: Vec<f64>,
    z: Vec<f64>,
    shade: Vec<f32>,
    range: [f64; 2],
    valid: bool,
}

/// 编译后的投影蒙皮模板
pub struct ProjectedTemplate {
    /// 各姿态的权重
    pose_weight: Vec<f64>,
    /// 各姿态 × 各关节（拓扑序）的移、转（姿态里没写的关节已换成关节自己的缺省值）。
    /// 内存优化（11-12）：原来每个姿态一张「关节名 → 移转」表，几十个手件共几千个小块
    pose_mr: Vec<([f64; 3], [f64; 4])>,
    order: Vec<usize>,
    parent: Vec<Option<usize>>,
    inv_bind: Vec<M4>,
    external: Vec<Option<(Option<usize>, String, M2)>>,
    origin: [f64; 2],
    axis: [[f64; 3]; 3],
    basis: M4,
    inv_proj: M4,
    /// 蒙皮按「影响组」存：同一组（关节 + 权重完全相同）的顶点共用一个混合矩阵。
    /// 顶点 i 属于 group_of[i]；组 g 的影响在 [gstart[g], gstart[g+1])
    group_of: Rc<[u32]>,
    gstart: Rc<[u32]>,
    gjoint: Rc<[u16]>,
    gweight: Rc<[f64]>,
    verts: Rc<[f64]>,
    normals: Option<Rc<[f64]>>,
    shading: Option<(f64, f64, [f64; 3])>,
    tri: Rc<[u32]>,
    /// 被三角引用到的顶点（深度范围只算这些，和 JS 按角点算一致）
    used: Rc<[u32]>,
    epsilon: f64,
    pub vertex_count: usize,
    pub corner_vertex: Rc<[u16]>,
    pub uv: Rc<[f32]>,
    pub back_uv: Option<Rc<[f32]>>,
    pub surface: Option<Rc<[f32]>>,
    pub indices: Rc<[u16]>,
    pub occlusion: Option<Rc<[u16]>>,
    pub has_shade: bool,
    /// 输入不变时复用上次结果（对照时可关）
    pub reuse: bool,
    /// 第一次 sample 时才分配（很多手件整包里只用到少数几个）
    cache: RefCell<Option<Box<Cache>>>,
}

/// 装包时按内容去重的共享数组（同一网格的几十个手件姿态共用顶点、uv、蒙皮表）。
/// 只在编译期存在，编译完丢掉；关掉：每次都新建（`Interner::off`）。
/// 表里只存内容的哈希和共享数组本身（不再另存一份内容当键：原来装包期间所有数组都多一份拷贝）。
#[derive(Default)]
pub struct Interner {
    f32s: Pool<f32>,
    f64s: Pool<f64>,
    u16s: Pool<u16>,
    u32s: Pool<u32>,
    pub off: bool,
}
/// 哈希 → 内容相同的共享数组（哈希相同但内容不同的都留着）
struct Pool<T>(std::collections::HashMap<u64, Vec<Rc<[T]>>>);
impl<T> Default for Pool<T> {
    fn default() -> Self {
        Pool(Default::default())
    }
}
trait Bits: Copy {
    fn bits(self) -> u64;
}
impl Bits for f32 {
    fn bits(self) -> u64 {
        self.to_bits() as u64
    }
}
impl Bits for f64 {
    fn bits(self) -> u64 {
        self.to_bits()
    }
}
impl Bits for u16 {
    fn bits(self) -> u64 {
        self as u64
    }
}
impl Bits for u32 {
    fn bits(self) -> u64 {
        self as u64
    }
}
impl<T: Bits> Pool<T> {
    fn get(&mut self, v: Vec<T>, off: bool) -> Rc<[T]> {
        if off {
            return Rc::from(v);
        }
        let mut h = 0xcbf29ce484222325u64 ^ v.len() as u64;
        for x in &v {
            h = (h ^ x.bits()).wrapping_mul(0x100000001b3);
            h ^= h >> 29;
        }
        let same = |a: &[T]| a.len() == v.len() && a.iter().zip(&v).all(|(p, q)| p.bits() == q.bits());
        let list = self.0.entry(h).or_default();
        if let Some(r) = list.iter().find(|r| same(r)) {
            return r.clone();
        }
        let r: Rc<[T]> = Rc::from(v);
        list.push(r.clone());
        r
    }
}
impl Interner {
    pub fn f32s(&mut self, v: Vec<f32>) -> Rc<[f32]> {
        self.f32s.get(v, self.off)
    }
    pub fn f64s(&mut self, v: Vec<f64>) -> Rc<[f64]> {
        self.f64s.get(v, self.off)
    }
    pub fn u16s(&mut self, v: Vec<u16>) -> Rc<[u16]> {
        self.u16s.get(v, self.off)
    }
    pub fn u32s(&mut self, v: Vec<u32>) -> Rc<[u32]> {
        self.u32s.get(v, self.off)
    }
}

impl ProjectedTemplate {
    pub fn compile(a: &ProjectedDef, ix: &mut Interner) -> Result<ProjectedTemplate> {
        let nj = a.joints.len();
        let find = |name: &str| a.joints.iter().position(|j| j.name == name);
        let mut st = vec![0u8; nj];
        let mut order = Vec::with_capacity(nj);
        fn visit(i: usize, a: &ProjectedDef, st: &mut [u8], order: &mut Vec<usize>) -> Result<()> {
            if st[i] == 2 {
                return Ok(());
            }
            if st[i] == 1 {
                return Err(Error::new("三维关节父链成环"));
            }
            st[i] = 1;
            if let Some(p) = &a.joints[i].parent {
                let Some(pi) = a.joints.iter().position(|j| &j.name == p) else { return Err(Error::new("三维父关节不存在")) };
                visit(pi, a, st, order)?;
            }
            st[i] = 2;
            order.push(i);
            Ok(())
        }
        for i in 0..nj {
            visit(i, a, &mut st, &mut order)?;
        }
        let mut pos_of = vec![0usize; nj];
        for (o, &i) in order.iter().enumerate() {
            pos_of[i] = o;
        }
        let parent = order.iter().map(|&i| a.joints[i].parent.as_ref().map(|p| pos_of[find(p).unwrap()])).collect();
        let (x, y, z) = (a.axis_x, a.axis_y, a.axis_z);
        let basis = [x[0], y[0], z[0], 0., x[1], y[1], z[1], 0., x[2], y[2], z[2], 0., 0., 0., 0., 1.];
        let count = a.tris.len();
        if count > 65535 {
            return Err(Error::new("逐面材质展开超过WebGL1索引范围；请分割附件"));
        }
        let n = a.vertices.len();
        if n > 65535 {
            return Err(Error::new("投影蒙皮顶点超过 65535"));
        }
        let mut uv = vec![0f32; count * 2];
        let mut back_uv = a.back_image.as_ref().map(|_| vec![0f32; count * 2]);
        let mut surface = vec![0f32; count];
        let mut used = vec![false; n];
        for k in 0..count {
            let v = a.tris[k] as usize;
            used[v] = true;
            uv[k * 2] = a.uv[v][0] as f32;
            uv[k * 2 + 1] = a.uv[v][1] as f32;
            if let Some(b) = back_uv.as_mut() {
                let src = a.back_uv.as_ref().unwrap_or(&a.uv);
                b[k * 2] = src[v][0] as f32;
                b[k * 2 + 1] = src[v][1] as f32;
            }
            surface[k] = a.face_material.as_ref().and_then(|f| f.get(k / 3).copied()).unwrap_or(0.0) as f32;
        }
        let all: Rc<[u16]> = ix.u16s((0..count as u32).map(|k| k as u16).collect());
        let (indices, occlusion) = match &a.draw_tris {
            Some(d) => (ix.u16s(d.iter().flat_map(|&i| [(3 * i) as u16, (3 * i + 1) as u16, (3 * i + 2) as u16]).collect()), Some(all)),
            None => (all, None),
        };
        let (mut lo, mut hi) = ([f64::INFINITY; 3], [f64::NEG_INFINITY; 3]);
        for p in &a.vertices {
            for k in 0..3 {
                lo[k] = jsmath::min(lo[k], p[k]);
                hi[k] = jsmath::max(hi[k], p[k]);
            }
        }
        let mut ext = 0.0;
        for i in 0..3 {
            let d = hi[i] - lo[i];
            ext += d * d;
        }
        let mut start = vec![0u32; n + 1];
        let mut joint = vec![];
        let mut weight = vec![];
        for i in 0..n {
            start[i] = joint.len() as u32;
            let row = match (a.skin_start.get(i), a.skin_start.get(i + 1)) {
                (Some(&b), Some(&e)) => &a.skin[b as usize..e as usize],
                _ => &[],
            };
            for (j, w) in row {
                let Some(&o) = pos_of.get(*j as usize) else { return Err(Error::new("蒙皮关节不存在")) };
                joint.push(o as u16);
                weight.push(*w);
            }
        }
        start[n] = joint.len() as u32;
        // 影响组：按（关节, 权重位）序列去重。表里只存哈希 → 组号（不为每个顶点建一个键数组）
        let mut gmap: std::collections::HashMap<u64, Vec<u32>> = std::collections::HashMap::new();
        let (mut group_of, mut gstart, mut gjoint, mut gweight): (Vec<u32>, Vec<u32>, Vec<u16>, Vec<f64>) = (Vec::with_capacity(n), vec![], vec![], vec![]);
        for i in 0..n {
            let r = start[i] as usize..start[i + 1] as usize;
            let mut h = 0xcbf29ce484222325u64 ^ r.len() as u64;
            for q in r.clone() {
                h = (h ^ joint[q] as u64).wrapping_mul(0x100000001b3);
                h = (h ^ weight[q].to_bits()).wrapping_mul(0x100000001b3);
            }
            let cands = gmap.entry(h).or_default();
            let same = |g: u32| {
                let gr = gstart[g as usize] as usize..gstart.get(g as usize + 1).map(|&e| e as usize).unwrap_or(gjoint.len());
                gr.len() == r.len() && gr.zip(r.clone()).all(|(a, b)| gjoint[a] == joint[b] && gweight[a].to_bits() == weight[b].to_bits())
            };
            let g = match cands.iter().copied().find(|&g| same(g)) {
                Some(g) => g,
                None => {
                    gstart.push(gjoint.len() as u32);
                    for q in r.clone() {
                        gjoint.push(joint[q]);
                        gweight.push(weight[q]);
                    }
                    let g = (gstart.len() - 1) as u32;
                    cands.push(g);
                    g
                }
            };
            group_of.push(g);
        }
        gstart.push(gjoint.len() as u32);
        let mut inv_bind = vec![];
        let mut external = vec![];
        for &i in &order {
            let name = &a.joints[i].name;
            inv_bind.push(*a.inverse_bind.get(name).ok_or_else(|| Error::new(format!("缺逆绑定：{name}")))?);
            external.push(a.external.get(name).cloned());
        }
        let has_shade = a.shading.is_some() && a.normals.is_some();
        let mut pose_weight = Vec::with_capacity(a.poses.len());
        let mut pose_mr = Vec::with_capacity(a.poses.len() * order.len());
        for p in &a.poses {
            pose_weight.push(p.weight);
            for &ji in &order {
                let j = &a.joints[ji];
                let e = p.joints.get(&j.name);
                pose_mr.push((e.and_then(|x| x.0).unwrap_or(j.mov), e.and_then(|x| x.1).unwrap_or(j.rot)));
            }
        }
        Ok(ProjectedTemplate {
            pose_weight,
            pose_mr,
            order,
            parent,
            inv_bind,
            external,
            origin: a.origin,
            axis: [x, y, z],
            inv_proj: inverse4(&basis)?,
            basis,
            group_of: ix.u32s(group_of),
            gstart: ix.u32s(gstart),
            gjoint: ix.u16s(gjoint),
            gweight: ix.f64s(gweight),
            verts: ix.f64s(a.vertices.iter().flat_map(|v| *v).collect()),
            normals: a.normals.as_ref().map(|ns| ix.f64s(ns.iter().flat_map(|v| *v).collect())),
            shading: a.shading,
            tri: ix.u32s(a.tris.clone()),
            used: ix.u32s((0..n as u32).filter(|&i| used[i as usize]).collect()),
            epsilon: jsmath::max(1e-24, ext * 1e-14),
            vertex_count: n,
            corner_vertex: ix.u16s(a.tris.iter().map(|&v| v as u16).collect()),
            uv: ix.f32s(uv),
            back_uv: back_uv.map(|b| ix.f32s(b)),
            surface: if a.back_image.is_some() { Some(ix.f32s(surface)) } else { None },
            indices,
            occlusion,
            has_shade,
            reuse: true,
            cache: RefCell::new(None),
        })
    }

    fn pose_at(&self, weight: f64, base: &mut [M4]) {
        let keys = &self.pose_weight;
        let nj = self.order.len();
        let mut k = 0;
        while k + 1 < keys.len() && weight > keys[k + 1] {
            k += 1;
        }
        let to_i = (k + 1).min(keys.len() - 1);
        let t = if k == to_i { 0.0 } else { (weight - keys[k]) / (keys[to_i] - keys[k]) };
        for o in 0..nj {
            let (p, pr) = &self.pose_mr[k * nj + o];
            let (q, qr) = &self.pose_mr[to_i * nj + o];
            let mv: [f64; 3] = std::array::from_fn(|i| p[i] + (q[i] - p[i]) * t);
            let rot = quat_slerp(pr, qr, t);
            let m = quat_matrix(&mv, &rot);
            base[o] = match self.parent[o] {
                None => m,
                Some(p) => mul4(&base[p], &m),
            };
        }
    }

    /// 三维三角退化检查（sample 里的那段；资产校验用）
    fn check_degenerate(&self, skin: &[M4]) -> Result<()> {
        let n = self.vertex_count;
        let v = &*self.verts;
        let mut w = vec![0.0; n * 3];
        for i in 0..n {
            let g = self.group_of[i] as usize;
            for q in self.gstart[g] as usize..self.gstart[g + 1] as usize {
                let m = &skin[self.gjoint[q] as usize];
                let ww = self.gweight[q];
                let (v0, v1, v2) = (v[i * 3], v[i * 3 + 1], v[i * 3 + 2]);
                w[i * 3] += (m[0] * v0 + m[4] * v1 + m[8] * v2 + m[12]) * ww;
                w[i * 3 + 1] += (m[1] * v0 + m[5] * v1 + m[9] * v2 + m[13]) * ww;
                w[i * 3 + 2] += (m[2] * v0 + m[6] * v1 + m[10] * v2 + m[14]) * ww;
            }
        }
        let t = &self.tri;
        for k in (0..t.len()).step_by(3) {
            let (ia, ib, ic) = (t[k] as usize * 3, t[k + 1] as usize * 3, t[k + 2] as usize * 3);
            let (u0, u1, u2) = (w[ib] - w[ia], w[ib + 1] - w[ia + 1], w[ib + 2] - w[ia + 2]);
            let (w0, w1, w2) = (w[ic] - w[ia], w[ic + 1] - w[ia + 1], w[ic + 2] - w[ia + 2]);
            if hypot([u1 * w2 - u2 * w1, u2 * w0 - u0 * w2, u0 * w1 - u1 * w0]) <= self.epsilon {
                return Err(Error::new(format!("投影蒙皮真实三维三角退化：{}", k / 3)));
            }
        }
        Ok(())
    }

    /// 写每顶点的位置（2）/ 深度（1）/ 亮度（1，`has_shade` 时）。返回深度范围。
    ///
    /// 两段：先在「锚骨局部的投影平面」里算三维部分（X、Y、深度、亮度），再乘锚骨 2D 矩阵得屏幕位置。
    /// 三维部分只取决于权重和各外部骨相对锚骨的变换（anchor⁻¹·外部骨）；这些没变时（比如待机呼吸只是整只手跟着身体动）
    /// 直接复用上次的三维结果，只做最后一步 2D 变换。相对变换按 1e-9 相对容差判等（两条路算出的矩阵末位可能不同）。
    /// 关掉复用：`ProjectedTemplate::reuse = false`。
    #[allow(clippy::too_many_arguments)]
    pub fn sample(&self, weight: f64, world: &[M2], anchor: &M2, strict: bool, pos: &mut [f32], depth: &mut [f32], shade: &mut [f32]) -> Result<[f64; 2]> {
        if !(weight.is_finite() && (0.0..=1.0).contains(&weight)) {
            return Err(Error::new("投影蒙皮权重必须在0至1"));
        }
        let mut guard = self.cache.borrow_mut();
        let n = self.vertex_count;
        let nj = self.order.len();
        let ng = self.gstart.len() - 1;
        let c = &mut **guard.get_or_insert_with(|| {
            Box::new(Cache {
                base_weight: f64::NAN,
                base: vec![ID4; nj],
                have_base: false,
                controls: vec![ID4; nj],
                skin: vec![ID4; nj],
                rows: vec![[0.0; 12]; ng],
                adj: vec![[0.0; 9]; ng],
                rel: Vec::with_capacity(nj * 6),
                last_rel: vec![],
                last_weight: f64::NAN,
                xy: vec![0.0; n * 2],
                z: vec![0.0; n],
                shade: vec![0.0; n],
                range: [0.0; 2],
                valid: false,
            })
        });
        let anchor_inv = math::inverse(anchor)?;
        // 各外部骨相对锚骨的变换
        c.rel.clear();
        for e in self.external.iter().flatten() {
            let Some(b) = e.0 else { return Err(Error::new(format!("投影蒙皮缺外部骨：{}", e.1))) };
            c.rel.extend_from_slice(&math::mul(&anchor_inv, &world[b]));
        }
        let same = self.reuse
            && c.valid
            && c.last_weight.to_bits() == weight.to_bits()
            && c.rel.len() == c.last_rel.len()
            && c.rel.iter().zip(&c.last_rel).all(|(a, b)| (a - b).abs() <= 1e-9 * (1.0 + b.abs()));
        if !same {
            self.solve_3d(c, weight, strict)?;
            std::mem::swap(&mut c.rel, &mut c.last_rel);
            c.last_weight = weight;
            c.valid = true;
        }
        // 2D：锚骨矩阵
        for i in 0..n {
            let (x, y) = (c.xy[i * 2], c.xy[i * 2 + 1]);
            pos[i * 2] = (anchor[0] * x + anchor[2] * y + anchor[4]) as f32;
            pos[i * 2 + 1] = (anchor[1] * x + anchor[3] * y + anchor[5]) as f32;
            depth[i] = c.z[i] as f32;
        }
        if self.has_shade {
            shade.copy_from_slice(&c.shade[..n]);
        }
        if !pos.iter().all(|x| x.is_finite()) || !depth.iter().all(|x| x.is_finite()) {
            return Err(Error::new("投影蒙皮顶点超出有限范围"));
        }
        Ok(c.range)
    }

    /// 三维部分：关节姿态 → 控制矩阵（外部骨 lift）→ 每影响组的混合矩阵 → 每顶点的投影平面坐标、深度、亮度
    fn solve_3d(&self, c: &mut Cache, weight: f64, strict: bool) -> Result<()> {
        let n = self.vertex_count;
        let ng = self.gstart.len() - 1;
        if c.base_weight.to_bits() != weight.to_bits() || !c.have_base {
            let mut base = std::mem::take(&mut c.base);
            self.pose_at(weight, &mut base);
            c.base = base;
            c.base_weight = weight;
            c.have_base = true;
        }
        let (ox, oy) = (self.origin[0], self.origin[1]);
        let mut ext_i = 0;
        for o in 0..self.order.len() {
            let mut control = match self.parent[o] {
                None => ID4,
                Some(p) => c.controls[p],
            };
            if let Some((_, _, bind)) = &self.external[o] {
                let rel: M2 = c.rel[ext_i * 6..ext_i * 6 + 6].try_into().unwrap();
                ext_i += 1;
                let d = math::mul(&rel, &math::inverse(bind)?);
                let lift = [
                    d[0], d[1], 0., 0., d[2], d[3], 0., 0., 0., 0., 1., 0.,
                    d[4] + d[0] * ox + d[2] * oy - ox, d[5] + d[1] * ox + d[3] * oy - oy, 0., 1.,
                ];
                control = mul4(&mul4(&self.inv_proj, &lift), &self.basis);
            }
            c.controls[o] = control;
            c.skin[o] = mul4(&mul4(&control, &c.base[o]), &self.inv_bind[o]);
        }
        // 每组算一次混合矩阵 B = Σ w·M（LBS 线性：Σ w·(M v) = (Σ w·M) v），并上投影轴，得 X / Y / 深度三行
        let [px, py, pz] = self.axis;
        let shading = if self.has_shade { self.shading } else { None };
        for g in 0..ng {
            let mut b = [0.0f64; 12]; // 列主序 3×4
            for q in self.gstart[g] as usize..self.gstart[g + 1] as usize {
                let m = &c.skin[self.gjoint[q] as usize];
                let w = self.gweight[q];
                b[0] += m[0] * w;
                b[1] += m[1] * w;
                b[2] += m[2] * w;
                b[3] += m[4] * w;
                b[4] += m[5] * w;
                b[5] += m[6] * w;
                b[6] += m[8] * w;
                b[7] += m[9] * w;
                b[8] += m[10] * w;
                b[9] += m[12] * w;
                b[10] += m[13] * w;
                b[11] += m[14] * w;
            }
            let r = &mut c.rows[g];
            for k in 0..4 {
                r[k] = px[0] * b[k * 3] + px[1] * b[k * 3 + 1] + px[2] * b[k * 3 + 2];
                r[4 + k] = py[0] * b[k * 3] + py[1] * b[k * 3 + 1] + py[2] * b[k * 3 + 2];
                r[8 + k] = pz[0] * b[k * 3] + pz[1] * b[k * 3 + 1] + pz[2] * b[k * 3 + 2];
            }
            r[3] += ox;
            r[7] += oy;
            if shading.is_some() {
                // 法线用 3×3 的逆转置；归一化后只差行列式符号，所以用伴随矩阵（省 9 次除法）
                let (a_, bb, cc, d, ee, f, gg, h, ii) = (b[0], b[3], b[6], b[1], b[4], b[7], b[2], b[5], b[8]);
                let (c00, c01, c02) = (ee * ii - f * h, f * gg - d * ii, d * h - ee * gg);
                let det = a_ * c00 + bb * c01 + cc * c02;
                if strict && det.abs() < 1e-15 {
                    return Err(Error::new("三维矩阵不可逆"));
                }
                let sg = if det < 0.0 { -1.0 } else { 1.0 };
                c.adj[g] = [
                    c00 * sg, c01 * sg, c02 * sg,
                    (cc * h - bb * ii) * sg, (a_ * ii - cc * gg) * sg, (bb * gg - a_ * h) * sg,
                    (bb * f - cc * ee) * sg, (cc * d - a_ * f) * sg, (a_ * ee - bb * d) * sg,
                ];
            }
        }
        let v = &*self.verts;
        for i in 0..n {
            let r = &c.rows[self.group_of[i] as usize];
            let (v0, v1, v2) = (v[i * 3], v[i * 3 + 1], v[i * 3 + 2]);
            c.xy[i * 2] = r[0] * v0 + r[1] * v1 + r[2] * v2 + r[3];
            c.xy[i * 2 + 1] = r[4] * v0 + r[5] * v1 + r[6] * v2 + r[7];
            c.z[i] = r[8] * v0 + r[9] * v1 + r[10] * v2 + r[11];
        }
        if let (Some((ambient, diffuse, l)), Some(nm)) = (shading, &self.normals) {
            for i in 0..n {
                let a = &c.adj[self.group_of[i] as usize];
                let (n0, n1, n2) = (nm[i * 3], nm[i * 3 + 1], nm[i * 3 + 2]);
                let x = a[0] * n0 + a[1] * n1 + a[2] * n2;
                let y = a[3] * n0 + a[4] * n1 + a[5] * n2;
                let z = a[6] * n0 + a[7] * n1 + a[8] * n2;
                let len = (x * x + y * y + z * z).sqrt();
                if strict && (!len.is_finite() || len < 1e-15) {
                    return Err(Error::new("投影着色法线退化"));
                }
                let lit = (x * l[0] + y * l[1] + z * l[2]) / len;
                c.shade[i] = jsmath::max(0.0, jsmath::min(1.0, ambient + diffuse * jsmath::max(0.0, lit))) as f32;
            }
        }
        if strict {
            self.check_degenerate(&c.skin)?;
        }
        // 深度范围按 JS：只算被三角引用的顶点
        let (mut lo, mut hi) = (f64::INFINITY, f64::NEG_INFINITY);
        for &i in self.used.iter() {
            let z = c.z[i as usize];
            lo = jsmath::min(lo, z);
            hi = jsmath::max(hi, z);
        }
        c.range = [lo, hi];
        Ok(())
    }
}

/// 把每顶点的数据按角点展开（JS drawables 的形状）：`per` 是每顶点分量数
pub fn expand_corners(corner_vertex: &[u16], per: usize, src: &[f32], out: &mut Vec<f32>) {
    out.clear();
    out.reserve(corner_vertex.len() * per);
    for &v in corner_vertex {
        let v = v as usize;
        out.extend_from_slice(&src[v * per..v * per + per]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn slerp_endpoints_and_normalization() {
        let a = [0.0, 0.0, 0.0, 1.0];
        let b = [0.0, 0.0, (0.5f64).sin(), (0.5f64).cos()];
        let m = quat_slerp(&a, &b, 0.5);
        assert!((hypot(m) - 1.0).abs() < 1e-12);
        assert!((m[2] - (0.25f64).sin()).abs() < 1e-12);
        assert_eq!(quat_slerp(&a, &b, 0.0), a);
    }
    #[test]
    fn inverse_3d_matrix() {
        let m = mul4(&quat_matrix(&[1.0, 2.0, 3.0], &[0.0, 0.0, (0.3f64).sin(), (0.3f64).cos()]), &ID4);
        let p = mul4(&m, &inverse4(&m).unwrap());
        for i in 0..16 {
            assert!((p[i] - ID4[i]).abs() < 1e-12);
        }
    }
}
