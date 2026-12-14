//! 求姿态：父局部绝对轨、槽轨（附件 / 透明 / 混合）、次序、位。
//!
//! 优化：装包时为每段算出「要逐帧求值的骨」（有轨的骨及其全部后代，按拓扑序，`Animation::animated`），
//! 其余骨的世界矩阵就是 setup 世界矩阵（`Pack::setup_world`，同式算出，结果和逐帧算的一样）。
//! [`PoseBuf`] 在换段时整体拷一次 setup，之后每帧只重算 animated 那部分，零堆分配。
//! 对照：把 `Animation::animated` 换成全部骨即退回逐骨全算。
use crate::pack_keys as pk;
use crate::jsmath;
use crate::math::{self, M2};
use crate::pack::{Animation, Pack, NONE};
use std::rc::Rc;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Local {
    pub x: f64,
    pub y: f64,
    pub rotation: f64,
    pub scale: [f64; 2],
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SlotState {
    /// 槽键表下标（`Slot::keys`）；None 即 JS 的 null
    pub attachment: Option<u32>,
    pub opacity: f64,
    /// 只有 /1.3、/1.4 包才有（JS 里其他格式没有这个字段）
    pub blend: Option<f64>,
}

/// 可复用的姿态缓冲（无五官）
#[derive(Clone, Debug)]
pub struct PoseBuf {
    /// 按 `pack.bones`（拓扑序）
    pub world: Vec<M2>,
    pub local: Vec<Local>,
    /// 按 `pack.slots`
    pub slots: Vec<SlotState>,
    pub order: Rc<[usize]>,
    pub position: f64,
    /// 当前 world/local 里的 setup 部分是为哪一段拷的（`Animation::uid`）
    static_for: u64,
}

impl PoseBuf {
    pub fn new(pack: &Pack) -> PoseBuf {
        PoseBuf {
            world: pack.setup_world.clone(),
            local: pack.setup_local.clone(),
            slots: pack.slots.iter().map(|s| SlotState { attachment: s.setup, opacity: 1.0, blend: None }).collect(),
            order: pack.default_order.clone(),
            position: 0.0,
            static_for: u64::MAX,
        }
    }
}

/// 姿态缓冲被外部整体改写后（如起始姿态），下次求值要重拷 setup 部分
pub fn invalidate(buf: &mut PoseBuf) {
    buf.static_for = u64::MAX;
}

/// 每骨的 setup 局部与世界矩阵（装包时算一次）
pub fn setup_pose(pack_bones: &[crate::pack::Bone]) -> (Vec<Local>, Vec<M2>) {
    let mut world: Vec<M2> = Vec::with_capacity(pack_bones.len());
    let mut local = Vec::with_capacity(pack_bones.len());
    for b in pack_bones {
        let m = math::matrix(b.x, b.y, b.rot, b.scale);
        world.push(match b.parent {
            None => math::mul(&math::identity(), &m),
            Some(p) => math::mul(&world[p], &m),
        });
        local.push(Local { x: b.x, y: b.y, rotation: b.rot, scale: b.scale });
    }
    (local, world)
}

/// 一段里要逐帧求值的骨：自己有轨或祖先要求值（拓扑序保证父先于子）
pub fn animated_bones(pack_bones: &[crate::pack::Bone], bone_map: &[u32]) -> Vec<u32> {
    let mut mark = vec![false; pack_bones.len()];
    let mut out = vec![];
    for (i, b) in pack_bones.iter().enumerate() {
        if bone_map[i] != NONE || b.parent.is_some_and(|p| mark[p]) {
            mark[i] = true;
            out.push(i as u32);
        }
    }
    out
}

/// PoseSampler.sample：写进 buf，零堆分配
pub fn sample_into(pack: &Pack, a: &Animation, time: f64, buf: &mut PoseBuf) {
    if buf.static_for != a.uid {
        buf.world.copy_from_slice(&pack.setup_world);
        buf.local.copy_from_slice(&pack.setup_local);
        buf.static_for = a.uid;
    }
    for &bi in &a.animated {
        let bi = bi as usize;
        let b = &pack.bones[bi];
        let ti = a.bone_map[bi];
        let (xy, rot, scale) = if ti == NONE {
            ([b.x, b.y], b.rot, b.scale)
        } else {
            let tr = &a.bone_tracks[ti as usize];
            (tr.mov.eval2(&a.tracks, time, [b.x, b.y]), tr.rot.eval1(&a.tracks, time, b.rot), tr.scl.eval2(&a.tracks, time, b.scale))
        };
        let m = math::matrix(xy[0], xy[1], rot, scale);
        buf.world[bi] = match b.parent {
            None => math::mul(&math::identity(), &m),
            Some(p) => math::mul(&buf.world[p], &m),
        };
        buf.local[bi] = Local { x: xy[0], y: xy[1], rotation: rot, scale };
    }
    for (si, s) in pack.slots.iter().enumerate() {
        let ti = a.slot_map[si];
        buf.slots[si] = if ti == NONE {
            SlotState { attachment: s.setup, opacity: jsmath::clamp01(1.0), blend: pack.blend_format.then(|| jsmath::clamp01(s.blend)) }
        } else {
            let tr = &a.slot_tracks[ti as usize];
            SlotState {
                attachment: match a.tracks.att_at(&tr.att, time) {
                    None => s.setup,
                    Some(v) => v,
                },
                opacity: jsmath::clamp01(tr.opa.eval1(&a.tracks, time, 1.0)),
                blend: pack.blend_format.then(|| jsmath::clamp01(tr.bln.eval1(&a.tracks, time, s.blend))),
            }
        };
    }
    buf.order = match math::evaluate_discrete(&a.order, time) {
        Some(o) => o.clone(),
        None => pack.default_order.clone(),
    };
    buf.position = a.pos_at(time);
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_bones_with_tracks_and_descendants_counted() {
        let p = Pack::from_value(&json!({
            (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 1,
            (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}, {(pk::NAME): "臂", (pk::PARENT): "根", "x": 10}, {(pk::NAME): "手", (pk::PARENT): "臂", "x": 5}, {(pk::NAME): "腿", (pk::PARENT): "根", "y": 3}],
            (pk::SLOTS): [{(pk::NAME): "s", (pk::BONE): "手", (pk::ATTACHMENTS): null}],
            (pk::ATTACHMENTS): {},
            (pk::ANIMATIONS): {"挥": {(pk::DURATION_MS): 100, (pk::BONE): {"臂": {(pk::ROTATION): [[0, 0], [100, 90]]}}, (pk::SLOTS): {"s": {(pk::OPACITY): [[0, 1], [100, 0]]}}}}
        }))
        .unwrap();
        let a = p.animation("挥").unwrap();
        assert_eq!(a.animated.len(), 2); // 臂、手
        let mut buf = PoseBuf::new(&p);
        sample_into(&p, a, 50.0, &mut buf);
        let hand = p.bone_index["手"];
        // 臂转 45°，手在臂局部 (5,0) → 世界 (10+5cos45, 5sin45)
        assert!((buf.world[hand][4] - (10.0 + 5.0 * (45f64).to_radians().cos())).abs() < 1e-12);
        assert!((buf.slots[0].opacity - 0.5).abs() < 1e-12);
        assert_eq!(buf.world[p.bone_index["腿"]], p.setup_world[p.bone_index["腿"]]);
    }
}
