//! 帧引擎：每帧调用的快速路径。求姿态 → 五官 → 几何 → 和上一帧比，输出 [`DrawFrame`]。
//!
//! - 零堆分配（预热后）：姿态缓冲、两份 DrawFrame（本帧 / 上一帧）轮换复用；
//! - 五官配置只在 `set_face` 时编译一次；
//! - 每项给出「和上次真画的那帧相比变了什么」（`DrawItem::changed`），整帧没变时 `redraw = false`；
//! - 可选「肉眼无差」阈值（[`RedrawThreshold`]，默认关）：所有变化都在阈值内也给 `redraw = false`；
//! - 没有帧缓存：待机每帧约 0.009 毫秒，缓存只会多占内存；要加应该是 `frame` 外面独立的一层（见 compare-readme.md「优化」）。
use crate::pack_keys as pk;
use crate::face::{FaceConfig, FaceState};
use crate::geometry::{changed, DrawFrame};
use crate::model::{InternalClip, Model, Target};
use crate::sampler::{self, PoseBuf};
use crate::Result;
use std::rc::Rc;

/// 要播的段
#[derive(Clone, Copy)]
pub enum Clip<'a> {
    /// 包内段（`Pack::anim_index` 的下标）
    Pack(usize),
    Internal(&'a InternalClip),
}

/// 「肉眼无差」阈值：和上次真画的那帧（上次给出 `redraw = true` 的那帧）比，
/// 所有顶点（及投影件深度、深度范围）每个分量的差 < `position`，不透明度 / 形变混合 / 亮度的差 < `level`，
/// 项的列表和裁面拓扑（动态 uv、索引）逐值相同 → 算不用重画。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RedrawThreshold {
    /// 位移阈值，模型坐标单位（= 像素阈值 / 视图缩放；渲染器用 0.05 像素）
    pub position: f32,
    /// 颜色类阈值，0..1 的值（半级 = 0.5 / 255，见 [`RedrawThreshold::HALF_LEVEL`]）
    pub level: f32,
}
impl RedrawThreshold {
    pub const HALF_LEVEL: f32 = 0.5 / 255.0;
    /// 像素阈值 + 视图缩放（每模型单位多少像素）→ 阈值；颜色取半级
    pub fn pixels(pixels: f32, pixels_per_unit: f32) -> RedrawThreshold {
        RedrawThreshold { position: pixels / pixels_per_unit, level: Self::HALF_LEVEL }
    }
}

pub struct FrameEngine {
    pub model: Rc<Model>,
    pose: PoseBuf,
    face: FaceState,
    /// 两份缓冲：`frames[drawn]` 是上次真画的那帧（比较基准），新帧总算进另一份。
    /// 不开阈值时每帧都换（基准 = 上一帧；逐值相同的帧不换也一样）；开阈值时只有要重画才换。
    frames: [DrawFrame; 2],
    cur: usize,
    drawn: usize,
    /// 下一帧一定重画、所有项标成全变（`invalidate`）
    force: bool,
    /// 「肉眼无差」阈值；None（默认）= 只在逐值相同时才不重画
    pub threshold: Option<RedrawThreshold>,
    /// 投影件退化检查（资产校验用，默认关）
    pub strict: bool,
}

impl FrameEngine {
    pub fn new(model: Rc<Model>) -> Result<FrameEngine> {
        let face = FaceState::new(&model.pack, &FaceConfig::new())?;
        Ok(FrameEngine { pose: PoseBuf::new(&model.pack), face, frames: Default::default(), cur: 0, drawn: 0, force: true, threshold: None, strict: false, model })
    }

    /// 换五官配置（表情 / 眨眼 / 口型 / visible / slotOverrides）；编译一次，之后每帧复用
    /// 下一帧一定给出 `redraw = true`，所有项标成全变（调用方换了窗口 / 丢了画面时用）
    pub fn invalidate(&mut self) {
        self.force = true;
    }

    pub fn set_face(&mut self, config: &FaceConfig) -> Result<()> {
        self.face = FaceState::new(&self.model.pack, config)?;
        Ok(())
    }
    pub fn face(&self) -> &FaceState {
        &self.face
    }

    /// 按播放调度给的这一帧（段名、时刻、五官、内部段）算：五官配置和上次不同才重新编译。
    /// 原生宿主每帧：`let d = host_engine.frame_desc(); engine.frame_for(&d.name, d.t, &d.face, d.clip.as_ref().map(|c| &*c.1))`
    pub fn frame_for(&mut self, name: &str, t: f64, face: &FaceConfig, internal: Option<&InternalClip>) -> Result<&DrawFrame> {
        if &self.face.config != face {
            self.set_face(face)?;
        }
        match internal {
            Some(c) => self.frame(Clip::Internal(c), t),
            None => match self.clip_index(name) {
                Some(i) => self.frame(Clip::Pack(i), t),
                None => Err(crate::Error::new(format!("动作段不存在：{name}"))),
            },
        }
    }

    /// 段名 → 下标
    pub fn clip_index(&self, name: &str) -> Option<usize> {
        self.model.pack.anim_index.get(name).copied()
    }

    /// 算一帧。返回的 DrawFrame 在下一次调用前有效。
    pub fn frame(&mut self, clip: Clip<'_>, t: f64) -> Result<&DrawFrame> {
        let model = self.model.clone();
        let pack = &model.pack;
        let (name, internal) = match clip {
            Clip::Pack(i) => (pack.animations[i].0.as_str(), None),
            Clip::Internal(c) => ("", Some(c)),
        };
        let next = 1 - self.drawn;
        let (target, _) = model.resolve(name, t, &self.face.config, internal)?;
        match target {
            Target::StartPose(p) => {
                self.pose.world.copy_from_slice(&p.world);
                self.pose.local.copy_from_slice(&p.local);
                self.pose.slots.copy_from_slice(&p.slots);
                self.pose.order = p.order.clone();
                self.pose.position = p.position;
                sampler::invalidate(&mut self.pose);
            }
            Target::Sample { anim, time, inherit } => {
                sampler::sample_into(pack, anim, time, &mut self.pose);
                let inherited;
                let events: &[(f64, String)] = match inherit {
                    // 继承表情：事件表换成 [[0, '表情:X']]（内部段才有，分配可接受）
                    Some(e) => {
                        inherited = [(0.0, format!("表情:{e}"))];
                        &inherited
                    }
                    None => &anim.events,
                };
                self.face.apply(pack, &model.roles, events, time, &mut self.pose.slots, &self.pose.world, None);
            }
        }
        let out = &mut self.frames[next];
        model.geometry.build(pack, &self.pose.world, &self.pose.slots, &self.pose.order, None, self.strict, out)?;
        let (a, b) = self.frames.split_at_mut(1);
        let (prev, cur) = if next == 1 { (&a[0], &mut b[0]) } else { (&b[0], &mut a[0]) };
        cur.redraw = if self.force {
            for it in &mut cur.items {
                it.changed = changed::ALL;
            }
            true
        } else {
            diff(prev, cur, self.threshold)
        };
        self.force = false;
        self.cur = next;
        if cur.redraw || self.threshold.is_none() {
            self.drawn = next;
        }
        Ok(&self.frames[self.cur])
    }

    /// 上一次 frame 的结果
    pub fn last(&self) -> &DrawFrame {
        &self.frames[self.cur]
    }
}

/// 逐项和基准帧（上次真画的那帧）比，填 changed；返回整帧是否要重画。
/// changed 总是逐值比的结果（要重画时调用方据此更新的就是这帧的全部真实数据，不会越攒越偏）；
/// 阈值只决定整帧要不要重画。
fn diff(prev: &DrawFrame, cur: &mut DrawFrame, tol: Option<RedrawThreshold>) -> bool {
    // 阈值内的差：没开阈值时任何差都算看得见
    let (dp, dl) = match tol {
        Some(t) => (t.position, t.level),
        None => (0.0, 0.0),
    };
    let near = |x: &[f32], y: &[f32], e: f32| e > 0.0 && x.len() == y.len() && x.iter().zip(y).all(|(p, q)| (p - q).abs() < e);
    let near1 = |x: f64, y: f64, e: f32| e > 0.0 && (x - y).abs() < e as f64;
    let mut redraw = prev.items.len() != cur.items.len();
    for (i, it) in cur.items.iter_mut().enumerate() {
        let Some(p) = prev.items.get(i).filter(|p| p.attachment == it.attachment) else {
            it.changed = changed::ALL;
            redraw = true;
            continue;
        };
        let mut c = 0;
        let mut seen = false;
        let (a, n, pa, pn) = (it.first_vertex as usize, it.vertex_count as usize, p.first_vertex as usize, p.vertex_count as usize);
        if n != pn {
            c |= changed::POSITIONS | changed::DEPTH_SHADE;
            seen = true;
        } else {
            let (x, y) = (&cur.positions[a * 2..(a + n) * 2], &prev.positions[pa * 2..(pa + n) * 2]);
            if x != y {
                c |= changed::POSITIONS;
                seen |= !near(x, y, dp);
            }
            let (dx, dy, sx, sy) = (&cur.depth[a..a + n], &prev.depth[pa..pa + n], &cur.shade[a..a + n], &prev.shade[pa..pa + n]);
            if it.depth_range != p.depth_range || dx != dy || sx != sy {
                c |= changed::DEPTH_SHADE;
                seen |= !(near1(it.depth_range[0], p.depth_range[0], dp) || it.depth_range[0] == p.depth_range[0])
                    || !(near1(it.depth_range[1], p.depth_range[1], dp) || it.depth_range[1] == p.depth_range[1])
                    || (dx != dy && !near(dx, dy, dp))
                    || (sx != sy && !near(sx, sy, dl));
            }
        }
        if it.opacity != p.opacity || it.blend != p.blend {
            c |= changed::MATERIAL;
            seen |= !near1(it.opacity, p.opacity, dl) && it.opacity != p.opacity || !near1(it.blend, p.blend, dl) && it.blend != p.blend;
        }
        if it.dynamic.is_some() || p.dynamic.is_some() {
            // 裁面项：uv / 索引按值比（拓扑变了一定重画）
            let same = match (it.dynamic, p.dynamic) {
                (Some(d), Some(e)) => {
                    n == pn
                        && cur.dyn_uv[a * 2..(a + n) * 2] == prev.dyn_uv[pa * 2..(pa + n) * 2]
                        && cur.dyn_indices[d.index_start as usize..(d.index_start + d.index_count) as usize]
                            == prev.dyn_indices[e.index_start as usize..(e.index_start + e.index_count) as usize]
                }
                _ => false,
            };
            if !same {
                c |= changed::TOPOLOGY;
                seen = true;
            }
        }
        redraw |= seen;
        it.changed = c;
    }
    redraw
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pack::Pack;
    use serde_json::json;

    fn engine() -> FrameEngine {
        let p = Pack::from_value(&json!({
            (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 1,
            (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}, {(pk::NAME): "臂", (pk::PARENT): "根"}],
            (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}, {(pk::NAME): "手", (pk::BONE): "臂", (pk::ATTACHMENTS): "b"}],
            (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 4, (pk::HEIGHT): 4}}, "手": {"b": {(pk::IMAGE): "b.png", (pk::WIDTH): 2, (pk::HEIGHT): 2}}},
            (pk::ANIMATIONS): {
                "挥": {(pk::DURATION_MS): 100, (pk::BONE): {"臂": {(pk::ROTATION): [[0, 0], [50, 90], [100, 90]]}}},
                "藏": {(pk::DURATION_MS): 100, (pk::SLOTS): {"手": {(pk::OPACITY): [[0, 1], [100, 0]]}}}
            }
        }))
        .unwrap();
        FrameEngine::new(Rc::new(Model::new(p).unwrap())).unwrap()
    }

    #[test]
    fn change_flag_and_no_redraw_needed() {
        let mut e = engine();
        let wave = e.clip_index("挥").unwrap();
        assert!(e.frame(Clip::Pack(wave), 0.0).unwrap().redraw); // 第一帧
        let f = e.frame(Clip::Pack(wave), 25.0).unwrap();
        assert!(f.redraw);
        assert_eq!(f.items[0].changed, 0); // 身体没动
        assert_ne!(f.items[1].changed & changed::POSITIONS, 0); // 手转了
        e.frame(Clip::Pack(wave), 60.0).unwrap();
        let f = e.frame(Clip::Pack(wave), 80.0).unwrap(); // 50 之后停在 90°
        assert!(!f.redraw);
    }
    #[test]
    fn imperceptible_difference_threshold_compared_with_last_really_drawn_frame() {
        let mut e = engine();
        let wave = e.clip_index("挥").unwrap();
        // 0..50 毫秒转 90°，附件 2×2 绕骨原点转：每毫秒角点挪约 0.045
        e.threshold = Some(RedrawThreshold { position: 0.2, level: RedrawThreshold::HALF_LEVEL });
        assert!(e.frame(Clip::Pack(wave), 10.0).unwrap().redraw); // 第一帧一定画
        let f = e.frame(Clip::Pack(wave), 10.5).unwrap(); // 挪得很少
        assert!(!f.redraw);
        assert_ne!(f.items[1].changed & changed::POSITIONS, 0); // 逐值还是变了
        // 一点点攒：和上次真画的（10 毫秒）比，攒够了就要画
        let mut t = 10.5;
        let mut drew = false;
        while t < 20.0 && !drew {
            t += 0.5;
            drew = e.frame(Clip::Pack(wave), t).unwrap().redraw;
        }
        assert!(drew && t < 20.0, "{t}");
        // 不开阈值：任何差都画
        e.threshold = None;
        assert!(e.frame(Clip::Pack(wave), t + 0.1).unwrap().redraw);
        // invalidate：一样的帧也画，全标成变了
        e.frame(Clip::Pack(wave), 80.0).unwrap();
        assert!(!e.frame(Clip::Pack(wave), 80.0).unwrap().redraw);
        e.invalidate();
        let f = e.frame(Clip::Pack(wave), 80.0).unwrap();
        assert!(f.redraw && f.items.iter().all(|i| i.changed == changed::ALL));
    }
    #[test]
    fn not_drawn_when_transparent_down_to_zero() {
        let mut e = engine();
        let hide = e.clip_index("藏").unwrap();
        assert_eq!(e.frame(Clip::Pack(hide), 0.0).unwrap().items.len(), 2);
        let f = e.frame(Clip::Pack(hide), 100.0).unwrap();
        assert_eq!(f.items.len(), 1);
        assert!(f.redraw);
    }
}
