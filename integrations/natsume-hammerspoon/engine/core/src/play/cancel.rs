//! 取消接续（契约见 hammerspoon/plugins/动作引擎/取消接续契约.md）：显式策略（原轨反向 / 播完原段 / 退出片段）和默认「同实体连续退回」，生成内部段。
//! 端点比较照 JS 的 equal（数字差 ≤1e-7）。
use crate::pack_keys as pk;
use super::player::Player;
use super::runtime::Runtime;
use crate::face::FaceConfig;
use crate::model::{js_equal, ClipRef, InternalClip, Pose, SourceSample};
use crate::pack::Animation;
use crate::{Error, Result};
use serde_json::{json, Map, Value};
use std::rc::Rc;

/// 当前段的「来源」：沿源采样 / 反向采样找到包内段名（sourceOf）
pub fn source_of(name: &str, clip: Option<&InternalClip>) -> String {
    let mut name = name.to_string();
    let mut clip = clip;
    while let Some(c) = clip {
        let (n, r) = match (&c.source, &c.reverse) {
            (Some(q), _) => (&q.name, &q.clip),
            (None, Some(q)) => (&q.name, &q.clip),
            _ => break,
        };
        name = n.clone();
        clip = match r {
            ClipRef::Pack(_) => None,
            ClipRef::Internal(c) => Some(c),
        };
    }
    name
}

/// constraints(rt, name, clip)：内部段自带的运行约束，否则按来源段查动作集
pub fn constraints_of(rt: &Runtime, name: &str, clip: Option<&InternalClip>) -> Value {
    if let Some(c) = clip {
        if let Some(v) = &c.run_constraints {
            return v.clone();
        }
    }
    rt.catalog.run_constraints(&source_of(name, clip))
}

/// inputFace(rt, name, clip, t, elapsed)：播放器给的五官 + 参数覆盖
pub fn input_face(rt: &Runtime, p: &Player, name: &str, anim: &Animation, clip: Option<&InternalClip>, t: f64, elapsed: f64) -> FaceConfig {
    let face = p.face_at_clip(anim, clip, t, elapsed);
    let over = rt.overrides_for(&source_of(name, clip));
    crate::params::apply_overrides(&face, &over)
}

/// physical(rt, name, clip, t, elapsed)：按播放器规则算这一刻的完整姿态
pub fn physical(rt: &Runtime, p: &Player, name: &str, clip: Option<&InternalClip>, t: f64, elapsed: f64) -> Result<Pose> {
    let model = &p.model;
    let anim = match clip {
        Some(c) => &c.anim,
        None => model.pack.animation(name).ok_or_else(|| Error::new(format!("动作段不存在：{name}")))?,
    };
    let face = input_face(rt, p, name, anim, clip, t, elapsed);
    model.sample(name, t, &face, clip)
}

fn num_eq(a: f64, b: f64) -> bool {
    a.is_finite() && b.is_finite() && (a - b).abs() <= 1e-7
}
fn val_eq(a: Option<&Value>, b: Option<&Value>) -> bool {
    match (a, b) {
        (None, None) => true,
        (Some(x), Some(y)) => js_equal(x, y),
        _ => false,
    }
}

/// difference(a, b, ca, cb)
pub fn difference(a: &Pose, b: &Pose, ca: &Value, cb: &Value) -> Option<String> {
    if a.world.len() != b.world.len() || a.world.iter().zip(&b.world).any(|(x, y)| x.iter().zip(y).any(|(p, q)| !num_eq(*p, *q))) {
        return Some("world不一致".into());
    }
    if a.local.iter().zip(&b.local).any(|(x, y)| !num_eq(x.x, y.x) || !num_eq(x.y, y.y) || !num_eq(x.rotation, y.rotation) || !num_eq(x.scale[0], y.scale[0]) || !num_eq(x.scale[1], y.scale[1])) {
        return Some("local不一致".into());
    }
    let slot_eq = |x: &crate::sampler::SlotState, y: &crate::sampler::SlotState| {
        x.attachment == y.attachment
            && num_eq(x.opacity, y.opacity)
            && match (x.blend, y.blend) {
                (None, None) => true,
                (Some(p), Some(q)) => num_eq(p, q),
                _ => false,
            }
    };
    if a.slots.iter().zip(&b.slots).any(|(x, y)| !slot_eq(x, y)) {
        return Some("slots不一致".into());
    }
    if a.order[..] != b.order[..] {
        return Some("order不一致".into());
    }
    for k in ["expression", "blink", "mouth", "visible"] {
        if !val_eq(a.face.get(k), b.face.get(k)) {
            return Some(format!("face.{k}不一致"));
        }
    }
    if !js_equal(ca, cb) {
        return Some("运行约束不一致".into());
    }
    None
}

/// visibleDifference：只比可见绘制数据（作者声明「可见等价」的接缝用）
fn visible_difference(p: &Player, a: &Pose, b: &Pose, ca: &Value, cb: &Value) -> Option<String> {
    if !js_equal(ca, cb) {
        return Some("运行约束不一致".into());
    }
    for k in ["expression", "blink", "mouth", "visible"] {
        if !val_eq(a.face.get(k), b.face.get(k)) {
            return Some(format!("face.{k}不一致"));
        }
    }
    let (da, db) = match (p.model.drawables(a, None), p.model.drawables(b, None)) {
        (Ok(x), Ok(y)) => (x, y),
        (Err(e), _) | (_, Err(e)) => return Some(format!("可见端点求值失败：{}", e.0)),
    };
    let fe = |x: &[f32], y: &[f32]| x.len() == y.len() && x.iter().zip(y).all(|(p, q)| num_eq(*p as f64, *q as f64));
    let same = da.len() == db.len()
        && da.iter().zip(&db).all(|(x, y)| {
            x.image == y.image
                && num_eq(x.opacity, y.opacity)
                && fe(&x.positions, &y.positions)
                && fe(&x.uv, &y.uv)
                && x.indices == y.indices
                && x.image2 == y.image2
                && x.back_image == y.back_image
                && x.dynamic == y.dynamic
                && match (&x.depth, &y.depth) {
                    (Some(p), Some(q)) => fe(p, q),
                    (None, None) => true,
                    _ => false,
                }
                && match (&x.shade, &y.shade) {
                    (Some(p), Some(q)) => fe(p, q),
                    (None, None) => true,
                    _ => false,
                }
        });
    if same { None } else { Some("可见绘制几何、材质或次序不一致".into()) }
}

/// 规划结果
pub struct Plan {
    pub name: String,
    pub clip: InternalClip,
    pub after: Vec<super::runtime::RouteItem>,
    pub source: String,
    pub mode: String,
    pub completion_segment: String,
    pub source_speed: f64,
    pub limited: bool,
    pub logical_duration: f64,
    pub wall_duration: f64,
}

/// validatePolicies（单条）
fn validate_policy(name: &str, v: &Value, rt: &Runtime, p: &Player) -> Vec<String> {
    let mut errors = vec![];
    let at = format!("取消接续.{name}");
    let has = |n: &str| p.model.pack.anim_index.contains_key(n);
    if !has(name) {
        errors.push(format!("{at}源段不存在"));
    }
    let Some(o) = v.as_object() else {
        errors.push(format!("{at}必须是策略对象"));
        return errors;
    };
    let mode = o.get(pk::POLICY).and_then(|x| x.as_str()).unwrap_or("");
    if !["原轨反向", "播完原段", "退出片段"].contains(&mode) {
        errors.push(format!("{at}不支持的方式"));
    }
    for k in o.keys() {
        if ![pk::POLICY, pk::SEGMENT, pk::ROLLBACK_MS, pk::RATE_LIMIT, pk::ENDPOINT].contains(&k.as_str()) {
            errors.push(format!("{at}未知显式策略字段：{k}"));
        }
    }
    if let Some(e) = o.get(pk::ENDPOINT) {
        if !matches!(e.as_str(), Some("完整状态") | Some("可见等价")) {
            errors.push(format!("{at}.端点只支持完整状态或可见等价"));
        }
    }
    if mode == "退出片段" && !o.get(pk::SEGMENT).is_some_and(|x| x.is_string()) {
        errors.push(format!("{at}退出片段需要段名"));
    }
    if let Some(s) = o.get(pk::SEGMENT) {
        if !s.as_str().is_some_and(has) || mode == "原轨反向" {
            errors.push(format!("{at}退出段不存在或反向方式不接受段"));
        }
    }
    for k in [pk::ROLLBACK_MS, pk::RATE_LIMIT] {
        if let Some(x) = o.get(k) {
            if !x.as_f64().is_some_and(|f| f.is_finite() && f > 0.0) {
                errors.push(format!("{at}.{k}必须为有限正数"));
            }
        }
    }
    let _ = rt;
    errors
}

struct Seg {
    clip: InternalClip,
    duration: f64,
    source_speed: f64,
    limited: bool,
    wall: f64,
}

/// segment(rt, name, clip, start, end, policy, from)
#[allow(clippy::too_many_arguments)]
fn segment(rt: &Runtime, p: &Player, name: &str, clip: Option<&Rc<InternalClip>>, ms: f64, start: f64, end: f64, back_ms: Option<f64>, max_speed: Option<f64>, from: Option<&Pose>) -> Result<Seg> {
    let span = (end - start).abs();
    let rate = p.state.rate;
    let want = back_ms.unwrap_or_else(|| {
        let x = span / rate;
        if x == 0.0 || x.is_nan() { 1.0 } else { x }
    });
    let requested = if span == 0.0 { 0.0 } else { span / want };
    let speed = crate::jsmath::min(requested, max_speed.unwrap_or(f64::INFINITY));
    let wall = if span == 0.0 { want } else { span / speed };
    let duration = wall * rate;
    let multiplier = if span == 0.0 { 0.0 } else { speed / rate };
    let sign = if name.starts_with("走.左.") { -1.0 } else { 1.0 };
    if !duration.is_finite() || duration <= 0.0 || !multiplier.is_finite() {
        return Err(Error::new("取消时间映射超出有限数值范围"));
    }
    let mut anim = p.model.pack.empty_animation(duration);
    anim.ms = duration;
    let _ = ms;
    let clip_ref = match clip {
        Some(c) => ClipRef::Internal(c.clone()),
        None => ClipRef::Pack(name.to_string()),
    };
    let out = InternalClip {
        anim,
        source: Some(SourceSample {
            name: name.to_string(),
            clip: clip_ref,
            start,
            rate: if end < start { -1.0 } else { 1.0 } * multiplier,
            internal_source: clip.is_some(),
            direction: sign,
        }),
        reverse: None,
        start_pose: from.map(|f| Box::new(f.clone())),
        start_input_face: None,
        inherit_expression: None,
        run_constraints: Some(constraints_of(rt, name, clip.map(|c| &**c))),
        max_rate: match max_speed {
            Some(m) if multiplier > 0.0 => Some(m / multiplier),
            _ => None,
        },
    };
    Ok(Seg { clip: out, duration, source_speed: speed, limited: speed < requested, wall })
}

/// plan(rt, duration)：Err 里是拒绝原因（已带「取消需要正式退回资源：」前缀）
pub fn plan(rt: &Runtime, p: &Player, duration: f64) -> std::result::Result<Plan, (String, String)> {
    let name = p.state.name.clone();
    let reject = |reason: String| (format!("取消需要正式退回资源：{reason}"), name.clone());
    let from = rt.frame(p).map_err(|e| (format!("取消规划失败：{}", e.0), name.clone()))?;
    let cur_clip = p.state.internal.clone();
    let a_ms = p.animation().ms;
    let Some(idle_name) = rt.catalog.pose_clip("候命", pk::POSE_STAY) else { return Err(reject("未登记候命停住".into())) };
    if p.model.pack.animation(&idle_name).is_none() {
        return Err(reject("未登记候命停住".into()));
    }
    let now = p.face_elapsed;
    let source_constraints = rt.constraints(p);
    let err = |e: Error| (format!("取消规划失败：{}", e.0), name.clone());
    let policy = rt.catalog.set.get(pk::CANCEL_POLICY).and_then(|m| m.get(&name)).cloned();
    if let Some(policy) = policy {
        let errors = validate_policy(&name, &policy, rt, p);
        if !errors.is_empty() {
            return Err(reject(errors.join("；")));
        }
        let mode = policy[pk::POLICY].as_str().unwrap().to_string();
        let back = policy.get(pk::ROLLBACK_MS).and_then(|x| x.as_f64());
        let cap = policy.get(pk::RATE_LIMIT).and_then(|x| x.as_f64());
        let visible = policy.get(pk::ENDPOINT).and_then(|x| x.as_str()) == Some("可见等价");
        let endpoint = |a: &Pose, b: &Pose, ca: &Value, cb: &Value| if visible { visible_difference(p, a, b, ca, cb) } else { difference(a, b, ca, cb) };
        let (main, main_name, end_name, end_clip, end_time);
        if mode == "原轨反向" {
            main = segment(rt, p, &name, cur_clip.as_ref(), a_ms, p.elapsed(), 0.0, back, cap, Some(&from)).map_err(err)?;
            main_name = "内部.反向取消";
            end_name = name.clone();
            end_clip = cur_clip.clone();
            end_time = 0.0;
        } else if mode == "播完原段" {
            main = segment(rt, p, &name, cur_clip.as_ref(), a_ms, p.elapsed(), a_ms, back, cap, Some(&from)).map_err(err)?;
            main_name = "内部.取消余段";
            end_name = name.clone();
            end_clip = cur_clip.clone();
            end_time = a_ms;
        } else {
            let seg = policy[pk::SEGMENT].as_str().unwrap().to_string();
            let target_ms = p.model.pack.animation(&seg).unwrap().ms;
            let start = physical(rt, p, &seg, None, 0.0, now).map_err(err)?;
            if let Some(e) = endpoint(&from, &start, &source_constraints, &constraints_of(rt, &seg, None)) {
                return Err(reject(format!("退出片段首帧{e}")));
            }
            main = segment(rt, p, &seg, None, target_ms, 0.0, target_ms, back, cap, Some(&from)).map_err(err)?;
            main_name = "内部.取消退出";
            end_name = seg;
            end_clip = None;
            end_time = target_ms;
        }
        let mut wall = main.wall;
        let mut completion = main_name.to_string();
        let mut after = vec![];
        let (mut end_name, mut end_clip, mut end_time) = (end_name, end_clip, end_time);
        if mode == "播完原段" {
            if let Some(seg) = policy.get(pk::SEGMENT).and_then(|x| x.as_str()) {
                let exit_ms = p.model.pack.animation(seg).unwrap().ms;
                let at = now + wall;
                let left = physical(rt, p, &end_name, end_clip.as_deref(), end_time, at).map_err(err)?;
                let right = physical(rt, p, seg, None, 0.0, at).map_err(err)?;
                if let Some(e) = endpoint(&left, &right, &constraints_of(rt, &end_name, end_clip.as_deref()), &constraints_of(rt, seg, None)) {
                    return Err(reject(format!("原段末尾与退出片段{e}")));
                }
                let second = segment(rt, p, seg, None, exit_ms, 0.0, exit_ms, None, cap, None).map_err(err)?;
                after.push(super::runtime::RouteItem {
                    clip: "内部.取消附退出".into(),
                    internal: Some(Rc::new(second.clip)),
                    looped: None,
                    phase: Some(super::runtime::Phase::Exit),
                    logical: Some(super::runtime::Logical::Retreat),
                    rate: Some(p.state.rate),
                });
                completion = "内部.取消附退出".into();
                wall += second.wall;
                end_name = seg.to_string();
                end_clip = None;
                end_time = exit_ms;
            }
        }
        let at = now + wall;
        let left = physical(rt, p, &end_name, end_clip.as_deref(), end_time, at).map_err(err)?;
        let right = physical(rt, p, &idle_name, None, 0.0, at).map_err(err)?;
        if let Some(e) = endpoint(&left, &right, &constraints_of(rt, &end_name, end_clip.as_deref()), &constraints_of(rt, &idle_name, None)) {
            return Err(reject(format!("退回终点与候命{e}")));
        }
        return Ok(Plan {
            name: main_name.into(),
            clip: main.clip,
            after,
            source: name.clone(),
            mode,
            completion_segment: completion,
            source_speed: main.source_speed,
            limited: main.limited,
            logical_duration: main.duration,
            wall_duration: wall,
        });
    }
    // 默认：同实体连续退回（骨轨从当前值缓到候命首帧）
    let t_end = duration * p.state.rate;
    let clip = match blend(rt, p, &from, source_constraints, &idle_name, 0.0, now + duration, t_end, "候命", true) {
        Ok(c) => c,
        Err(BlendErr::Reject(r)) => return Err(reject(r)),
        Err(BlendErr::Fail(e)) => return Err(err(e)),
    };
    Ok(Plan {
        name: "内部.退回".into(),
        clip,
        after: vec![],
        source: name.clone(),
        mode: "同实体连续退回".into(),
        completion_segment: "内部.退回".into(),
        source_speed: 1.0,
        limited: false,
        logical_duration: t_end,
        wall_duration: duration,
    })
}

/// blend 的两种失败：姿态对不上（原因）/ 求值出错
pub enum BlendErr {
    Reject(String),
    Fail(Error),
}

/// 能不能从 `from` 直接插值到 `target_name` 在 `target_t` 那一帧（按 `at` 时刻的五官采样）：附件、独立五官、骨镜像符号要一样，
/// 旋转差不超过 180°；`order`（严格，取消和姿势过渡用）时层序、同一附件的透明度也要一样——接入（拖动、被叫）不严格：
/// 层序在过渡完那一帧换，透明度由插值段缓过去（美术的转身是正侧两套交叉淡变，倒茶时侧脸透明一直在变）。能就返回那一帧
#[allow(clippy::too_many_arguments)]
pub fn blend_check(rt: &Runtime, p: &Player, from: &Pose, from_constraints: &Value, target_name: &str, target_t: f64, at: f64, who: &str, order: bool) -> std::result::Result<Pose, BlendErr> {
    let target = physical(rt, p, target_name, None, target_t, at).map_err(BlendErr::Fail)?;
    let reject = |r: String| Err(BlendErr::Reject(r));
    if order && from.order[..] != target.order[..] {
        return reject(format!("当前层序与{who}不同，未登记退出路线"));
    }
    if !js_equal(from_constraints, &constraints_of(rt, target_name, None)) {
        return reject("当前裁切或运行约束不同".into());
    }
    let pack = &p.model.pack;
    for (i, s) in pack.slots.iter().enumerate() {
        let (v, q) = (&from.slots[i], &target.slots[i]);
        if v.attachment != q.attachment {
            return reject(format!("附件不对应：{}", s.name));
        }
        if order && v.attachment.is_some() && v.opacity != q.opacity {
            return reject(format!("实体透明度不同：{}", s.name));
        }
    }
    for k in ["expression", "blink", "mouth", "visible"] {
        if !val_eq(from.face.get(k), target.face.get(k)) {
            return reject(format!("独立五官状态不同：{k}"));
        }
    }
    let sgn = |x: f64| if x > 0.0 { 1 } else if x < 0.0 { -1 } else { 0 };
    for (i, b) in pack.bones.iter().enumerate() {
        let (v, q) = (&from.local[i], &target.local[i]);
        if (0..2).any(|k| sgn(v.scale[k]) != sgn(q.scale[k])) {
            return reject(format!("骨可见性或镜像符号不同：{}", b.name));
        }
        if (q.rotation - v.rotation).abs() > 180.0 {
            return reject(format!("旋转含多圈或分解分支，未登记原轨退出：{}", b.name));
        }
    }
    Ok(target)
}

/// 同实体连续插值段：骨轨从 `from` 缓到 `target_name` 在 `target_t` 那一帧（按 `at` 时刻的五官采样），段长 `t_end`。
/// 取消的「同实体连续退回」（目标 = 候命首帧）、姿势的短过渡（Runtime::blend_pose，掉落开头进悬空）、拖动牵光标的接入
/// （Runtime::quick_lead_in）共用；对不上就拒绝（见 blend_check；`order` = 层序也要一样）
#[allow(clippy::too_many_arguments)]
pub fn blend(rt: &Runtime, p: &Player, from: &Pose, from_constraints: Value, target_name: &str, target_t: f64, at: f64, t_end: f64, who: &str, order: bool) -> std::result::Result<InternalClip, BlendErr> {
    let target = blend_check(rt, p, from, &from_constraints, target_name, target_t, at, who, order)?;
    let pack = &p.model.pack;
    // 轨道照 JS 的段对象拼成 JSON，再用装包同一套解析（只在取消 / 过渡开始时发生一次）
    let ease = json!([0.25, 0.1, 0.25, 1]);
    let mut bones = Map::new();
    for (i, b) in pack.bones.iter().enumerate() {
        let (v, q) = (&from.local[i], &target.local[i]);
        bones.insert(
            b.name.clone(),
            json!({(pk::TRANSLATION): [[0, v.x, v.y, ease], [t_end, q.x, q.y]], (pk::ROTATION): [[0, v.rotation, ease], [t_end, q.rotation]], (pk::SCALE): [[0, v.scale[0], v.scale[1], ease], [t_end, q.scale[0], q.scale[1]]]}),
        );
    }
    let mut slots = Map::new();
    for (i, s) in pack.slots.iter().enumerate() {
        let (v, q) = (&from.slots[i], &target.slots[i]);
        let att = v.attachment.map(|k| Value::String(s.keys[k as usize].clone())).unwrap_or(Value::Null);
        let mut m = json!({(pk::ATTACHMENTS): [[0, att]], (pk::OPACITY): [[0, v.opacity], [t_end, q.opacity]]});
        if pack.blend_format {
            m[pk::MIX] = json!([[0, v.blend.unwrap_or(0.0), ease], [t_end, q.blend.unwrap_or(0.0)]]);
        }
        slots.insert(s.name.clone(), m);
    }
    let order: Vec<&str> = from.order.iter().map(|&i| pack.slots[i].name.as_str()).collect();
    let v = json!({(pk::DURATION_MS): t_end, (pk::BONE): bones, (pk::SLOTS): slots, (pk::ORDER): [[0, order]], (pk::EVENTS): []});
    let anim = pack.parse_animation(&v).map_err(BlendErr::Fail)?;
    let expression = from.face.get("expression").map(crate::pack::js_to_string);
    Ok(InternalClip {
        anim,
        source: None,
        reverse: None,
        start_pose: Some(Box::new(from.clone())),
        start_input_face: None,
        inherit_expression: expression,
        run_constraints: Some(from_constraints),
        max_rate: None,
    })
}
