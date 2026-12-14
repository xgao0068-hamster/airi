//! 几何（每个附件的几何；形变材质格式见 hammerspoon/plugins/动作引擎/形变材质格式.md）：刚体四边形、网格 LBS + 形变、投影蒙皮、随骨裁面。
//!
//! 输出是渲染器友好的 [`DrawFrame`]（格式见 `compare-readme.md`「绘制数据」）：
//! - 不变的东西（uv、索引、图、遮挡索引、背面 uv、面材质、角点→顶点表）装包时放进 [`StaticGeometry`]，渲染器上传一次；
//! - 每帧只写顶点位置（f32 连续缓冲）、投影件的深度 / 亮度，以及裁面后的动态 uv / 索引；
//! - 缓冲都在 DrawFrame 里复用，预热后每帧零堆分配。
//! JS 形状的 drawables（每项一组数组）由 `Model::drawables` 从 DrawFrame 转出来，只给对照和调试用。
use crate::pack_keys as pk;
use crate::math::{self, M2};
use crate::pack::{AttachmentDef, AttachmentKind, Pack, Plane};
use crate::projected::ProjectedTemplate;
use crate::sampler::SlotState;
use crate::{Error, Result};
use std::rc::Rc;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DrawKind {
    Rigid,
    Mesh,
    ProjectedSkin,
}
impl DrawKind {
    pub fn js_name(self) -> &'static str {
        match self {
            DrawKind::Rigid => "rigid",
            DrawKind::Mesh => "mesh",
            DrawKind::ProjectedSkin => "projectedSkin",
        }
    }
}

/// 一个附件装包后不变的绘制数据
#[derive(Debug)]
pub struct StaticAttachment {
    pub slot: u16,
    /// 槽键表下标
    pub key: u32,
    pub kind: DrawKind,
    /// 图编号（`StaticGeometry::images`）
    pub image: u32,
    /// 形变件的第二张图
    pub image2: Option<u32>,
    /// 投影件的背面图
    pub back_image: Option<u32>,
    /// 每角点 2 个（投影件）或每顶点 2 个（刚体 / 网格）
    pub uv: Rc<[f32]>,
    pub uv2: Option<Rc<[f32]>>,
    pub back_uv: Option<Rc<[f32]>>,
    pub surface: Option<Rc<[f32]>>,
    pub indices: Rc<[u16]>,
    pub occlusion: Option<Rc<[u16]>>,
    /// 投影件：角点 → 三维顶点（每帧的位置 / 深度 / 亮度按顶点给）
    pub corner_vertex: Option<Rc<[u16]>>,
    /// 每帧写出的顶点数（未裁切时）
    pub vertex_count: u32,
    /// 有随骨裁面：每帧的顶点数、uv、索引可能变，按动态几何给出
    pub clipped: bool,
    pub has_shade: bool,
}

/// 装包时建好、渲染器上传一次的静态表
#[derive(Debug, Default)]
pub struct StaticGeometry {
    pub images: Vec<Rc<str>>,
    /// 全局附件编号 → 静态数据
    pub attachments: Vec<StaticAttachment>,
    /// 槽 → 该槽第一个真附件的全局编号（槽内按包里的次序）
    pub slot_base: Vec<u32>,
}
impl StaticGeometry {
    pub fn id(&self, slot: usize, key: u32) -> u32 {
        self.slot_base[slot] + key
    }
}

/// 裁面后的动态几何：属性在 DrawFrame 的 dyn_* 缓冲里和顶点同下标，索引在 dyn_indices 的一段
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct DynamicGeometry {
    pub index_start: u32,
    pub index_count: u32,
    pub occlusion_start: u32,
    pub occlusion_count: u32,
}

/// 这一项和上一帧相比变了什么（位标志）
pub mod changed {
    /// 顶点位置
    pub const POSITIONS: u8 = 1;
    /// 投影件的深度 / 亮度 / 深度范围
    pub const DEPTH_SHADE: u8 = 2;
    /// 透明度、混合
    pub const MATERIAL: u8 = 4;
    /// 动态 uv / 索引（裁面）
    pub const TOPOLOGY: u8 = 8;
    /// 新出现的项（上一帧同位置不是这个附件）
    pub const NEW: u8 = 16;
    /// 全变（新项 / invalidate 后）
    pub const ALL: u8 = NEW | POSITIONS | DEPTH_SHADE | MATERIAL | TOPOLOGY;
}

#[derive(Clone, Copy, Debug)]
pub struct DrawItem {
    pub slot: u16,
    /// 全局附件编号（`StaticGeometry::attachments`）
    pub attachment: u32,
    pub opacity: f64,
    /// 形变混合（形变件）
    pub blend: f64,
    /// 在 DrawFrame.positions（每顶点 2 个）/ depth / shade / dyn_*（每顶点 1 或 2 个）里的起点
    pub first_vertex: u32,
    pub vertex_count: u32,
    /// Some 时用 dyn_* 缓冲里的 uv 和 dyn_indices；None 时用静态表
    pub dynamic: Option<DynamicGeometry>,
    /// 投影件深度范围
    pub depth_range: [f64; 2],
    /// [`changed`] 位标志（帧引擎填；`Model::drawables` 不填）
    pub changed: u8,
}

/// 一帧的绘制数据（缓冲复用）
#[derive(Debug, Default)]
pub struct DrawFrame {
    pub items: Vec<DrawItem>,
    /// 每顶点 x, y（模型坐标，原图像素，y 向下，世界原点在脚底根）
    pub positions: Vec<f32>,
    /// 每顶点 1 个：投影件的深度（其他项的位置上是无效值）
    pub depth: Vec<f32>,
    /// 每顶点 1 个：有着色的投影件的亮度
    pub shade: Vec<f32>,
    /// 动态几何的 uv / uv2 / 背面 uv（每顶点 2 个）、面材质（每顶点 1 个）
    pub dyn_uv: Vec<f32>,
    pub dyn_uv2: Vec<f32>,
    pub dyn_back_uv: Vec<f32>,
    pub dyn_surface: Vec<f32>,
    pub dyn_indices: Vec<u16>,
    pub dyn_occlusion: Vec<u16>,
    /// 和上一帧相比画面有没有变（帧引擎填）；false 时调用方可以不重画
    pub redraw: bool,
}
impl DrawFrame {
    pub fn clear(&mut self) {
        self.items.clear();
        self.positions.clear();
        self.depth.clear();
        self.shade.clear();
        self.dyn_uv.clear();
        self.dyn_uv2.clear();
        self.dyn_back_uv.clear();
        self.dyn_surface.clear();
        self.dyn_indices.clear();
        self.dyn_occlusion.clear();
    }
    fn alloc(&mut self, n: usize) -> usize {
        let first = self.positions.len() / 2;
        self.positions.resize(self.positions.len() + n * 2, 0.0);
        self.depth.resize(first + n, 0.0);
        self.shade.resize(first + n, 0.0);
        first
    }
    fn alloc_dyn(&mut self, first: usize, n: usize, uv2: bool, back: bool) {
        // 动态属性和顶点同下标：先补齐到 first，再留 n 个
        self.dyn_uv.resize((first + n) * 2, 0.0);
        if uv2 {
            self.dyn_uv2.resize((first + n) * 2, 0.0);
        }
        if back {
            self.dyn_back_uv.resize((first + n) * 2, 0.0);
            self.dyn_surface.resize(first + n, 0.0);
        }
    }
}

enum Template {
    Rigid { vertices: [[f64; 2]; 4], x: f64, y: f64, rot: f64 },
    /// 网格权重打平：顶点 i 的影响在 [start[i], start[i+1])
    Mesh { start: Vec<u32>, bone: Vec<u32>, weight: Vec<f64>, point: Vec<[f64; 2]>, target: Option<Vec<[f64; 2]>> },
    Projected(Box<ProjectedTemplate>),
}

pub struct Geometry {
    pub statics: StaticGeometry,
    templates: Vec<Template>,
    /// 每个附件的随骨裁面（按全局附件编号）
    clips: Vec<Box<[Plane]>>,
    clip: std::cell::RefCell<Clipper>,
}

/// 逐个附件编译几何。装包时附件一解析完就编译、原始顶点数据随即释放，原始数据不会全部同时活着（峰值和碎片都小）。
/// 附件可以按任意次序加，`finish` 时按（槽, 槽内序号）排好。
#[derive(Default)]
pub struct GeometryBuilder {
    images: Vec<Rc<str>>,
    image_id: std::collections::HashMap<Rc<str>, u32>,
    ix: crate::projected::Interner,
    parts: Vec<(u16, u32, StaticAttachment, Template, Box<[Plane]>)>,
}

impl GeometryBuilder {
    fn img(&mut self, p: &Rc<str>) -> u32 {
        if let Some(&i) = self.image_id.get(p) {
            return i;
        }
        self.images.push(p.clone());
        let i = (self.images.len() - 1) as u32;
        self.image_id.insert(p.clone(), i);
        i
    }

    /// 编译一个附件（槽 si 的第 ki 个真附件）
    pub fn add(&mut self, si: usize, ki: usize, slot_name: &str, a: &AttachmentDef) -> Result<()> {
        let image = self.img(&a.image);
        let clipped = !a.clip.is_empty();
        let (sa, t) = match &a.kind {
            AttachmentKind::Projected(p) => {
                let t = ProjectedTemplate::compile(p, &mut self.ix).map_err(|e| Error::new(format!("{}/{}：{}", slot_name, a.key, e.0)))?;
                let back_image = p.back_image.as_ref().map(|b| self.img(b));
                let sa = StaticAttachment {
                    slot: si as u16,
                    key: ki as u32,
                    kind: DrawKind::ProjectedSkin,
                    image,
                    image2: None,
                    back_image,
                    uv: t.uv.clone(),
                    uv2: None,
                    back_uv: t.back_uv.clone(),
                    surface: t.surface.clone(),
                    indices: t.indices.clone(),
                    occlusion: t.occlusion.clone(),
                    corner_vertex: Some(t.corner_vertex.clone()),
                    vertex_count: t.vertex_count as u32,
                    clipped,
                    has_shade: t.has_shade,
                };
                (sa, Template::Projected(Box::new(t)))
            }
            AttachmentKind::Mesh { vertices, uv, tris, skin, morph } => {
                let mut start = vec![];
                let (mut bone, mut weight, mut point, mut target) = (vec![], vec![], vec![], morph.as_ref().map(|_| vec![]));
                for (i, row) in skin.iter().enumerate() {
                    start.push(bone.len() as u32);
                    for (b, w, ib) in row {
                        let v = vertices.get(i).copied().unwrap_or([f64::NAN; 2]);
                        bone.push(*b as u32);
                        weight.push(*w);
                        point.push(math::point(ib, v[0], v[1]));
                        if let (Some(t), Some(m)) = (target.as_mut(), morph.as_ref()) {
                            let mv = m.vertices.get(i).copied().unwrap_or([f64::NAN; 2]);
                            t.push(math::point(ib, mv[0], mv[1]));
                        }
                    }
                }
                start.push(bone.len() as u32);
                let image2 = morph.as_ref().map(|m| self.img(&m.image));
                let sa = StaticAttachment {
                    slot: si as u16,
                    key: ki as u32,
                    kind: DrawKind::Mesh,
                    image,
                    image2,
                    back_image: None,
                    uv: uv.iter().flat_map(|u| [u[0] as f32, u[1] as f32]).collect(),
                    uv2: morph.as_ref().map(|m| m.uv.iter().flat_map(|u| [u[0] as f32, u[1] as f32]).collect()),
                    back_uv: None,
                    surface: None,
                    indices: Rc::from(tris.as_slice()),
                    occlusion: None,
                    corner_vertex: None,
                    vertex_count: skin.len() as u32,
                    clipped,
                    has_shade: false,
                };
                (sa, Template::Mesh { start, bone, weight, point, target })
            }
            AttachmentKind::Compiled => return Err(Error::new("附件已编译过，不能再建几何")),
            AttachmentKind::Rigid { x, y, rot, w, h } => (
                StaticAttachment {
                    slot: si as u16,
                    key: ki as u32,
                    kind: DrawKind::Rigid,
                    image,
                    image2: None,
                    back_image: None,
                    uv: Rc::from([0f32, 0., 1., 0., 1., 1., 0., 1.].as_slice()),
                    uv2: None,
                    back_uv: None,
                    surface: None,
                    indices: Rc::from([0u16, 1, 2, 0, 2, 3].as_slice()),
                    occlusion: None,
                    corner_vertex: None,
                    vertex_count: 4,
                    clipped,
                    has_shade: false,
                },
                Template::Rigid { vertices: [[-w / 2., -h / 2.], [w / 2., -h / 2.], [w / 2., h / 2.], [-w / 2., h / 2.]], x: *x, y: *y, rot: *rot },
            ),
        };
        self.parts.push((si as u16, ki as u32, sa, t, a.clip.clone().into_boxed_slice()));
        Ok(())
    }

    /// 结束：按槽、槽内序号排好，算各槽的起点
    pub fn finish(mut self, slots: usize) -> Geometry {
        self.parts.sort_by_key(|p| (p.0, p.1));
        let mut st = StaticGeometry { images: self.images, ..Default::default() };
        let (mut templates, mut clips) = (Vec::with_capacity(self.parts.len()), Vec::with_capacity(self.parts.len()));
        let mut next = 0;
        for si in 0..slots {
            st.slot_base.push(next);
            next += self.parts.iter().filter(|p| p.0 as usize == si).count() as u32;
        }
        for (_, _, sa, t, c) in self.parts {
            st.attachments.push(sa);
            templates.push(t);
            clips.push(c);
        }
        Geometry { statics: st, templates, clips, clip: Default::default() }
    }
}

impl Geometry {
    /// 从（还没编译过附件的）包建几何
    pub fn new(pack: &Pack) -> Result<Geometry> {
        let mut b = GeometryBuilder::default();
        for (si, s) in pack.slots.iter().enumerate() {
            for (ki, a) in s.attachments.iter().enumerate() {
                b.add(si, ki, &s.name, a)?;
            }
        }
        Ok(b.finish(pack.slots.len()))
    }

    /// 投影件复用开关（对照用：关掉后每帧都重算）
    pub fn set_projected_reuse(&mut self, on: bool) {
        for t in &mut self.templates {
            if let Template::Projected(p) = t {
                p.reuse = on;
            }
        }
    }

    /// drawables(pose, only)：按次序写进 out（先清空）。`strict` 打开投影件的退化检查。
    #[allow(clippy::too_many_arguments)]
    pub fn build(&self, pack: &Pack, world_all: &[M2], slots: &[SlotState], order: &[usize], only: Option<usize>, strict: bool, out: &mut DrawFrame) -> Result<()> {
        out.clear();
        for &si in order {
            if only.is_some_and(|o| o != si) {
                continue;
            }
            let slot = &pack.slots[si];
            let state = &slots[si];
            let world = &world_all[slot.bone];
            let Some(key) = state.attachment else { continue };
            if state.opacity <= 1e-10 || math::det(world).abs() < 1e-12 {
                continue;
            }
            if key as usize >= slot.attachments.len() {
                return Err(Error::new(format!("Cannot read properties of undefined (reading '类型')：{}/{}", slot.name, slot.keys[key as usize])));
            }
            let id = pack_id(&self.statics, si, key);
            let sa = &self.statics.attachments[id as usize];
            let n = sa.vertex_count as usize;
            let first = out.alloc(n);
            let mut item = DrawItem {
                slot: si as u16,
                attachment: id,
                opacity: state.opacity,
                blend: 0.0,
                first_vertex: first as u32,
                vertex_count: n as u32,
                dynamic: None,
                depth_range: [0.0, 0.0],
                changed: 0,
            };
            match &self.templates[id as usize] {
                Template::Projected(t) => {
                    let pos = &mut out.positions[first * 2..(first + n) * 2];
                    let depth = &mut out.depth[first..first + n];
                    let shade = &mut out.shade[first..first + n];
                    item.depth_range = t.sample(state.blend.unwrap_or(0.0), world_all, world, strict, pos, depth, shade)?;
                    if sa.clipped {
                        let keep = self.clip.borrow_mut().projected(sa, &self.clips[id as usize], world_all, &mut item, out)?;
                        if !keep {
                            truncate(out, first);
                            continue;
                        }
                    }
                }
                Template::Mesh { start, bone, weight, point, target } => {
                    let blend = if target.is_some() { state.blend.unwrap_or(0.0) } else { 0.0 };
                    if target.is_some() && !(blend.is_finite() && (0.0..=1.0).contains(&blend)) {
                        return Err(Error::new(format!("形变权重必须在0至1：{}", slot.name)));
                    }
                    let pos = &mut out.positions[first * 2..(first + n) * 2];
                    for i in 0..n {
                        let (mut x, mut y) = (0.0, 0.0);
                        for q in start[i] as usize..start[i + 1] as usize {
                            let m = &world_all[bone[q] as usize];
                            let p = point[q];
                            let v = match target {
                                Some(tg) => [p[0] + (tg[q][0] - p[0]) * blend, p[1] + (tg[q][1] - p[1]) * blend],
                                None => p,
                            };
                            let w = weight[q];
                            x += (m[0] * v[0] + m[2] * v[1] + m[4]) * w;
                            y += (m[1] * v[0] + m[3] * v[1] + m[5]) * w;
                        }
                        pos[i * 2] = x as f32;
                        pos[i * 2 + 1] = y as f32;
                    }
                    if !pos.iter().all(|x| x.is_finite()) {
                        return Err(Error::new(format!("变形顶点超出有限范围：{}", slot.name)));
                    }
                    item.blend = blend;
                }
                Template::Rigid { vertices, x, y, rot } => {
                    let m = math::mul(world, &math::matrix(*x, *y, *rot, [1.0, 1.0]));
                    let pos = &mut out.positions[first * 2..(first + 4) * 2];
                    for (i, v) in vertices.iter().enumerate() {
                        let p = math::point(&m, v[0], v[1]);
                        pos[i * 2] = p[0] as f32;
                        pos[i * 2 + 1] = p[1] as f32;
                    }
                    if !pos.iter().all(|x| x.is_finite()) {
                        return Err(Error::new(format!("变形顶点超出有限范围：{}", slot.name)));
                    }
                }
            }
            if sa.clipped && sa.kind != DrawKind::ProjectedSkin {
                let keep = self.clip.borrow_mut().flat(sa, &self.clips[id as usize], world_all, &mut item, out)?;
                if !keep {
                    truncate(out, first);
                    continue;
                }
            }
            out.items.push(item);
        }
        Ok(())
    }
}

fn pack_id(st: &StaticGeometry, slot: usize, key: u32) -> u32 {
    st.id(slot, key)
}
fn truncate(out: &mut DrawFrame, first: usize) {
    out.positions.truncate(first * 2);
    out.depth.truncate(first);
    out.shade.truncate(first);
}

fn half_planes(planes: &[Plane], world: &[M2], hp: &mut Vec<[f64; 3]>) -> Result<()> {
    hp.clear();
    for p in planes {
        let Some(b) = p.bone else { return Err(Error::new(format!("裁面所属骨不存在：{}", p.bone_name))) };
        let inv = math::inverse(&world[b])?;
        let [nx, ny] = p.normal;
        hp.push([nx * inv[0] + ny * inv[1], nx * inv[2] + ny * inv[3], nx * inv[4] + ny * inv[5] - p.offset]);
    }
    Ok(())
}

/// 裁面的临时缓冲（复用，零分配）
#[derive(Default)]
struct Clipper {
    hp: Vec<[f64; 3]>,
    poly: Vec<[f64; 9]>,
    next: Vec<[f64; 9]>,
    verts: Vec<[f64; 9]>,
    idx: Vec<u16>,
    occl: Vec<u16>,
}

impl Clipper {
    /// clipGeometry（刚体 / 网格）：顶点改写为裁后的顶点，uv（uv2）进动态缓冲。返回是否还有三角
    fn flat(&mut self, sa: &StaticAttachment, planes: &[Plane], world: &[M2], item: &mut DrawItem, out: &mut DrawFrame) -> Result<bool> {
        half_planes(planes, world, &mut self.hp)?;
        let first = item.first_vertex as usize;
        let has2 = sa.uv2.is_some();
        let width = if has2 { 6 } else { 4 };
        let (uv, uv2, idx) = (&sa.uv, sa.uv2.as_ref(), &sa.indices);
        self.verts.clear();
        self.idx.clear();
        let pos = &out.positions[first * 2..];
        let mut i = 0;
        while i + 3 <= idx.len() {
            self.poly.clear();
            for k in 0..3 {
                let v = idx[i + k] as usize;
                let mut p = [pos[v * 2] as f64, pos[v * 2 + 1] as f64, uv[v * 2] as f64, uv[v * 2 + 1] as f64, 0., 0., 0., 0., 0.];
                if let Some(u2) = uv2 {
                    p[4] = u2[v * 2] as f64;
                    p[5] = u2[v * 2 + 1] as f64;
                }
                self.poly.push(p);
            }
            for &[a, b, c] in &self.hp {
                self.next.clear();
                let n = self.poly.len();
                for j in 0..n {
                    let (s, e) = (self.poly[j], self.poly[(j + 1) % n]);
                    let from = a * s[0] + b * s[1] + c;
                    let to = a * e[0] + b * e[1] + c;
                    let (is, ie) = (from >= -1e-7, to >= -1e-7);
                    if is {
                        self.next.push(s);
                    }
                    if is != ie {
                        let r = crate::jsmath::max(0.0, crate::jsmath::min(1.0, from / (from - to)));
                        let mut q = [0.0; 9];
                        for k in 0..width {
                            q[k] = s[k] + (e[k] - s[k]) * r;
                        }
                        self.next.push(q);
                    }
                }
                std::mem::swap(&mut self.poly, &mut self.next);
                if self.poly.len() < 3 {
                    break;
                }
            }
            if self.poly.len() >= 3 {
                for j in 1..self.poly.len() - 1 {
                    let (a, b, c) = (self.poly[0], self.poly[j], self.poly[j + 1]);
                    let area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
                    if area.abs() < 1e-8 {
                        continue;
                    }
                    if self.verts.len() + 3 > 65535 {
                        return Err(Error::new("裁切后顶点超过WebGL1索引范围"));
                    }
                    for v in [a, b, c] {
                        self.idx.push(self.verts.len() as u16);
                        self.verts.push(v);
                    }
                }
            }
            i += 3;
        }
        if self.idx.is_empty() {
            return Ok(false);
        }
        // 写回：顶点数改成裁后的，uv 进动态缓冲
        let n = self.verts.len();
        truncate(out, first);
        out.alloc(n);
        out.alloc_dyn(first, n, has2, false);
        for (k, v) in self.verts.iter().enumerate() {
            let g = first + k;
            out.positions[g * 2] = v[0] as f32;
            out.positions[g * 2 + 1] = v[1] as f32;
            out.dyn_uv[g * 2] = v[2] as f32;
            out.dyn_uv[g * 2 + 1] = v[3] as f32;
            if has2 {
                out.dyn_uv2[g * 2] = v[4] as f32;
                out.dyn_uv2[g * 2 + 1] = v[5] as f32;
            }
        }
        let start = out.dyn_indices.len();
        out.dyn_indices.extend_from_slice(&self.idx);
        item.vertex_count = n as u32;
        item.dynamic = Some(DynamicGeometry { index_start: start as u32, index_count: self.idx.len() as u32, occlusion_start: 0, occlusion_count: 0 });
        Ok(true)
    }

    /// clipProjected：没有实际裁切时原样保留（按顶点）；有裁切时展开成角点再裁，写成动态几何
    fn projected(&mut self, sa: &StaticAttachment, planes: &[Plane], world: &[M2], item: &mut DrawItem, out: &mut DrawFrame) -> Result<bool> {
        half_planes(planes, world, &mut self.hp)?;
        let first = item.first_vertex as usize;
        let cv = sa.corner_vertex.as_ref().unwrap();
        let active: &[u16] = sa.occlusion.as_deref().unwrap_or(&sa.indices);
        {
            let pos = &out.positions[first * 2..];
            let at = |corner: u16, h: &[f64; 3]| {
                let v = cv[corner as usize] as usize;
                h[0] * pos[v * 2] as f64 + h[1] * pos[v * 2 + 1] as f64 + h[2]
            };
            if self.hp.iter().all(|h| active.iter().all(|&i| at(i, h) >= 0.0)) {
                return Ok(true);
            }
        }
        let dual = sa.back_uv.is_some();
        let shaded = sa.has_shade;
        let width = 5 + if dual { 3 } else { 0 } + if shaded { 1 } else { 0 };
        // 被绘制的三角（按首角点）：投影件的角点编号是 3i, 3i+1, 3i+2，首角点能唯一标出三角
        let mut drawn = vec![false; cv.len()];
        for k in (0..sa.indices.len()).step_by(3) {
            drawn[sa.indices[k] as usize] = true;
        }
        self.verts.clear();
        self.idx.clear();
        self.occl.clear();
        let pos = &out.positions[first * 2..];
        let dep = &out.depth[first..];
        let sh = &out.shade[first..];
        let gather = |corner: usize| -> [f64; 9] {
            let v = cv[corner] as usize;
            let mut r = [0.0; 9];
            r[0] = pos[v * 2] as f64;
            r[1] = pos[v * 2 + 1] as f64;
            r[2] = sa.uv[corner * 2] as f64;
            r[3] = sa.uv[corner * 2 + 1] as f64;
            r[4] = dep[v] as f64;
            let mut o = 5;
            if dual {
                let b = sa.back_uv.as_ref().unwrap();
                r[5] = b[corner * 2] as f64;
                r[6] = b[corner * 2 + 1] as f64;
                r[7] = sa.surface.as_ref().unwrap()[corner] as f64;
                o = 8;
            }
            if shaded {
                r[o] = sh[v] as f64;
            }
            r
        };
        let mut k = 0;
        while k + 3 <= active.len() {
            let visible = drawn[active[k] as usize];
            self.poly.clear();
            for j in 0..3 {
                self.poly.push(gather(active[k + j] as usize));
            }
            for &[a, b, c] in &self.hp {
                self.next.clear();
                let n = self.poly.len();
                for j in 0..n {
                    let (p, q) = (self.poly[j], self.poly[(j + 1) % n]);
                    let u = a * p[0] + b * p[1] + c;
                    let v = a * q[0] + b * q[1] + c;
                    let (ins, oth) = (u >= 0.0, v >= 0.0);
                    if ins {
                        self.next.push(p);
                    }
                    if ins != oth {
                        let t = u / (u - v);
                        let mut r = [0.0; 9];
                        for x in 0..width {
                            r[x] = p[x] + (q[x] - p[x]) * t;
                        }
                        self.next.push(r);
                    }
                }
                std::mem::swap(&mut self.poly, &mut self.next);
                if self.poly.len() < 3 {
                    break;
                }
            }
            let mut j = 1;
            while j + 1 < self.poly.len() {
                let (a, b, c) = (self.poly[0], self.poly[j], self.poly[j + 1]);
                if ((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])).abs() >= 1e-12 {
                    if self.verts.len() + 3 > 65535 {
                        return Err(Error::new("投影裁面后超过WebGL1索引范围"));
                    }
                    for v in [a, b, c] {
                        let id = self.verts.len() as u16;
                        if sa.occlusion.is_some() {
                            self.occl.push(id);
                        }
                        if visible {
                            self.idx.push(id);
                        }
                        self.verts.push(v);
                    }
                }
                j += 1;
            }
            k += 3;
        }
        if self.idx.is_empty() {
            return Ok(false);
        }
        let n = self.verts.len();
        truncate(out, first);
        out.alloc(n);
        out.alloc_dyn(first, n, false, dual);
        for (i, v) in self.verts.iter().enumerate() {
            let g = first + i;
            out.positions[g * 2] = v[0] as f32;
            out.positions[g * 2 + 1] = v[1] as f32;
            out.dyn_uv[g * 2] = v[2] as f32;
            out.dyn_uv[g * 2 + 1] = v[3] as f32;
            out.depth[g] = v[4] as f32;
            if dual {
                out.dyn_back_uv[g * 2] = v[5] as f32;
                out.dyn_back_uv[g * 2 + 1] = v[6] as f32;
                out.dyn_surface[g] = v[7] as f32;
            }
            if shaded {
                out.shade[g] = v[if dual { 8 } else { 5 }] as f32;
            }
        }
        let is = out.dyn_indices.len();
        out.dyn_indices.extend_from_slice(&self.idx);
        let os = out.dyn_occlusion.len();
        out.dyn_occlusion.extend_from_slice(&self.occl);
        item.vertex_count = n as u32;
        item.dynamic = Some(DynamicGeometry {
            index_start: is as u32,
            index_count: self.idx.len() as u32,
            occlusion_start: os as u32,
            occlusion_count: self.occl.len() as u32,
        });
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn pack() -> Pack {
        Pack::from_value(&json!({
            (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 1,
            (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}, {(pk::NAME): "刀", (pk::PARENT): "根", "x": 0}],
            (pk::SLOTS): [{(pk::NAME): "块", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}, {(pk::NAME): "切", (pk::BONE): "根", (pk::ATTACHMENTS): "b"}],
            (pk::ATTACHMENTS): {
                "块": {"a": {(pk::IMAGE): "p.png", "x": 10, "y": 0, (pk::WIDTH): 4, (pk::HEIGHT): 2}},
                "切": {"b": {(pk::IMAGE): "q.png", (pk::WIDTH): 4, (pk::HEIGHT): 4, (pk::CUTOUT): [{(pk::BONE): "刀", (pk::NORMALS): [1, 0], (pk::OFFSET): 0}]}}
            },
            (pk::ANIMATIONS): {"静": {(pk::DURATION_MS): 10}}
        }))
        .unwrap()
    }
    #[test]
    fn rigid_body_four_corners() {
        let mut p = pack();
        let g = p.geometry.take().unwrap();
        let slots = vec![SlotState { attachment: Some(0), opacity: 1.0, blend: None }, SlotState { attachment: None, opacity: 1.0, blend: None }];
        let mut f = DrawFrame::default();
        g.build(&p, &p.setup_world, &slots, &p.default_order, None, true, &mut f).unwrap();
        assert_eq!(f.items.len(), 1);
        assert_eq!(&f.positions[..], &[8.0, -1.0, 12.0, -1.0, 12.0, 1.0, 8.0, 1.0]);
    }
    #[test]
    fn crop_cuts_left_half() {
        let mut p = pack();
        let g = p.geometry.take().unwrap();
        let slots = vec![SlotState { attachment: None, opacity: 1.0, blend: None }, SlotState { attachment: Some(0), opacity: 1.0, blend: None }];
        let mut f = DrawFrame::default();
        g.build(&p, &p.setup_world, &slots, &p.default_order, None, true, &mut f).unwrap();
        let it = f.items[0];
        let d = it.dynamic.unwrap();
        assert!(d.index_count > 0);
        let xs: Vec<f32> = (0..it.vertex_count as usize).map(|i| f.positions[(it.first_vertex as usize + i) * 2]).collect();
        assert!(xs.iter().all(|&x| x >= -1e-6), "{xs:?}");
        // uv 的 u 也被裁到 0.5 以上
        assert!((0..it.vertex_count as usize).all(|i| f.dyn_uv[(it.first_vertex as usize + i) * 2] >= 0.5 - 1e-6));
    }
}
