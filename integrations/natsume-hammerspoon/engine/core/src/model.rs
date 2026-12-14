//! 模型：包 + 编译好的几何 + 五官角色；sample / drawables 返回完整的姿态 / 绘制项（会分配，美术包、回归和调试用；每帧画面走 [`crate::engine::FrameEngine`]）。
//! 每帧跑的是帧引擎（`engine.rs`），两者共用同一套求姿态、五官、几何代码。
//! 内部段（取消接续 / 反向收步 / 仿射接续生成的段）的解析也在这里：[`Model::resolve`]。
use crate::pack_keys as pk;
use crate::face::{self, Fallback, FaceConfig, FaceState};
use crate::geometry::{DrawFrame, DrawKind, Geometry};
use crate::jsmath;
use crate::math::M2;
use crate::pack::{arr, js_to_string, num, num_or, obj, Animation, Pack};
use crate::sampler::{self, Local, PoseBuf, SlotState};
use crate::{Error, Result};
use serde_json::{json, Map, Value};
use std::cell::RefCell;
use std::rc::Rc;

/// 一帧完整姿态（同 JS Model.sample 的返回）
#[derive(Clone, Debug)]
pub struct Pose {
    pub name: String,
    pub t: f64,
    /// 按 `pack.bones`（拓扑序）
    pub world: Vec<M2>,
    pub local: Vec<Local>,
    /// 按 `pack.slots`
    pub slots: Vec<SlotState>,
    pub order: Rc<[usize]>,
    pub position: f64,
    pub face: FaceConfig,
    pub missing: Vec<String>,
    pub fallbacks: Vec<Fallback>,
}

/// 内部段引用的源段：包内段（按名）或另一个内部段
#[derive(Clone, Debug)]
pub enum ClipRef {
    Pack(String),
    Internal(Rc<InternalClip>),
}
#[derive(Clone, Debug)]
pub struct SourceSample {
    pub name: String,
    pub clip: ClipRef,
    pub start: f64,
    pub rate: f64,
    pub internal_source: bool,
    /// 方向（走左为 -1）：世界位移按它翻
    pub direction: f64,
}
#[derive(Clone, Debug)]
pub struct ReverseSample {
    pub name: String,
    pub clip: ClipRef,
    pub until: f64,
}
/// 运行时内部段
#[derive(Clone, Debug)]
pub struct InternalClip {
    pub anim: Animation,
    pub source: Option<SourceSample>,
    pub reverse: Option<ReverseSample>,
    pub start_pose: Option<Box<Pose>>,
    pub start_input_face: Option<FaceConfig>,
    pub inherit_expression: Option<String>,
    /// 运行约束（裁切等；取消接续生成的段自带）
    pub run_constraints: Option<Value>,
    /// 最大播放速率（取消源采样的速率上限）
    pub max_rate: Option<f64>,
}

/// 解析内部段后真正要采样的东西
pub enum Target<'a> {
    /// 直接返回起始姿态（name / t 换成外层的）
    StartPose(&'a Pose),
    /// 按段采样：段、时刻、继承表情（替换事件表）
    Sample { anim: &'a Animation, time: f64, inherit: Option<&'a str> },
}

/// 有没有内部段 JSON 的 {$typed, data} / {$ref} 写法
fn has_mount_marks(v: &Value) -> bool {
    match v {
        Value::Object(m) => m.contains_key("$typed") || m.contains_key("$ref") || m.values().any(has_mount_marks),
        Value::Array(a) => a.iter().any(has_mount_marks),
        _ => false,
    }
}
/// 内部段 JSON 写法（美术包 wasm/appearance.js clipId 写的）→ 核心的写法：{$ref: 名} → 名；{$typed, data} → data 数组。
/// 类型数组里的 NaN / ±Infinity 经 JSON.stringify 已成 null，换回 {$num:"NaN"}（类型数组里本不会有 null；±Infinity 已分不出来，只能当 NaN）。
/// {$num} 留着，取数的地方（`pack::num_value`）认。
fn normalize_mount(v: &Value) -> Value {
    match v {
        Value::Object(m) if m.get("$ref").is_some_and(|r| r.is_string()) => m["$ref"].clone(),
        Value::Object(m) if m.contains_key("$typed") => Value::Array(
            arr(m.get("data")).iter().map(|x| if x.is_null() { serde_json::json!({"$num": "NaN"}) } else { x.clone() }).collect(),
        ),
        Value::Object(m) => Value::Object(m.iter().map(|(k, x)| (k.clone(), normalize_mount(x))).collect()),
        Value::Array(a) => Value::Array(a.iter().map(normalize_mount).collect()),
        x => x.clone(),
    }
}

/// CancelTransition.equal：数字差 ≤1e-7 视为相等，对象键集合须一致
pub fn js_equal(a: &Value, b: &Value) -> bool {
    if let (Some(x), Some(y)) = (crate::pack::num_value(a), crate::pack::num_value(b)) {
        return x.is_finite() && y.is_finite() && (x - y).abs() <= 1e-7;
    }
    match (a, b) {
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(p, q)| js_equal(p, q)),
        (Value::Object(x), Value::Object(y)) => {
            let mut kx: Vec<&String> = x.keys().collect();
            let mut ky: Vec<&String> = y.keys().collect();
            kx.sort();
            ky.sort();
            kx == ky && kx.iter().all(|k| js_equal(&x[*k], &y[*k]))
        }
        _ => a == b,
    }
}

/// JS 形状的一项绘制数据（对照 / 调试用；每帧渲染请用 DrawFrame）
#[derive(Clone, Debug)]
pub struct Drawable {
    pub slot: usize,
    pub key: u32,
    pub kind: DrawKind,
    pub image: Rc<str>,
    pub opacity: f64,
    pub positions: Vec<f32>,
    pub uv: Vec<f32>,
    pub indices: Vec<u16>,
    pub uv2: Option<Vec<f32>>,
    pub image2: Option<Rc<str>>,
    pub blend: Option<f64>,
    pub dynamic: bool,
    pub depth: Option<Vec<f32>>,
    pub depth_range: Option<[f64; 2]>,
    pub shade: Option<Vec<f32>>,
    pub back_image: Option<Rc<str>>,
    pub back_uv: Option<Vec<f32>>,
    pub surface: Option<Vec<f32>>,
    pub occlusion: Option<Vec<u16>>,
}

pub struct Model {
    pub pack: Pack,
    pub roles: Vec<Option<u8>>,
    pub geometry: Geometry,
    scratch: RefCell<(PoseBuf, DrawFrame)>,
}

impl Model {
    pub fn new(mut pack: Pack) -> Result<Model> {
        // 装包时已逐个附件编译好（PackBuilder）；没有的话现编
        let geometry = match pack.geometry.take() {
            Some(g) => g,
            None => Geometry::new(&pack)?,
        };
        // 原始顶点 / 蒙皮数据已编译进几何模板，释放掉（投影蒙皮约占包体积一半）
        for s in &mut pack.slots {
            for a in &mut s.attachments {
                a.kind = crate::pack::AttachmentKind::Compiled;
                a.clip = vec![];
            }
        }
        let scratch = RefCell::new((PoseBuf::new(&pack), DrawFrame::default()));
        Ok(Model { roles: face::roles(&pack), pack, geometry, scratch })
    }

    /// 原生程序装包：单入口封装文件 → Model（不读图）
    pub fn open(path: &std::path::Path) -> Result<Model> {
        Model::new(crate::Resource::open(path)?.pack)
    }

    fn clip_ms(&self, c: &ClipRef) -> Result<f64> {
        match c {
            ClipRef::Pack(n) => self.pack.animation(n).map(|a| a.ms).ok_or_else(|| Error::new(format!("动作段不存在：{n}"))),
            ClipRef::Internal(c) => Ok(c.anim.ms),
        }
    }

    /// sample 的分支：起始姿态 / 源采样 / 反向采样 / 继承表情 / 普通。`face` 只在起始姿态判等时用。
    pub fn resolve<'a>(&'a self, name: &str, time: f64, face: &FaceConfig, internal: Option<&'a InternalClip>) -> Result<(Target<'a>, f64)> {
        let animation: &Animation = match internal {
            Some(c) => &c.anim,
            None => self.pack.animation(name).ok_or_else(|| Error::new(format!("动作段不存在：{name}")))?,
        };
        if !time.is_finite() {
            return Err(Error::new("时间必须为有限毫秒"));
        }
        let time = jsmath::max(0.0, jsmath::min(time, animation.ms));
        if let Some(c) = internal {
            if let Some(sp) = &c.start_pose {
                if time == 0.0 {
                    let fv = Value::Object(face.clone());
                    if c.start_input_face.as_ref().is_some_and(|f| js_equal(&fv, &Value::Object(f.clone()))) || js_equal(&fv, &Value::Object(sp.face.clone())) {
                        return Ok((Target::StartPose(sp), time));
                    }
                }
            }
            // 源段等于 pack.动画[源名] 时按包内段采样（JS 传 null）
            let inner = |n: &str, r: &'a ClipRef| -> Result<Option<&'a InternalClip>> {
                match r {
                    ClipRef::Pack(p) if p == n => Ok(None),
                    ClipRef::Pack(p) => Err(Error::new(format!("源段不是 {n} 的包内段：{p}（未支持）"))),
                    ClipRef::Internal(c) => Ok(Some(c)),
                }
            };
            if let Some(s) = &c.source {
                let at = jsmath::max(0.0, jsmath::min(self.clip_ms(&s.clip)?, s.start + time * s.rate));
                let i = if s.internal_source { inner(&s.name, &s.clip)? } else { None };
                return Ok((self.resolve(&s.name, at, face, i)?.0, time));
            }
            if let Some(r) = &c.reverse {
                let i = inner(&r.name, &r.clip)?;
                return Ok((self.resolve(&r.name, r.until - time, face, i)?.0, time));
            }
            if let Some(e) = &c.inherit_expression {
                return Ok((Target::Sample { anim: animation, time, inherit: Some(e) }, time));
            }
        }
        Ok((Target::Sample { anim: animation, time, inherit: None }, time))
    }

    /// Model.sample(name, time, face, internalClip)
    pub fn sample(&self, name: &str, time: f64, face: &FaceConfig, internal: Option<&InternalClip>) -> Result<Pose> {
        let (target, outer_t) = self.resolve(name, time, face, internal)?;
        match target {
            Target::StartPose(p) => {
                let mut p = p.clone();
                p.name = name.to_string();
                p.t = outer_t; // JS：起始姿态层 t=0，外层（源采样）再换成外层时刻
                Ok(p)
            }
            Target::Sample { anim, time, inherit } => {
                let mut fs = FaceState::new(&self.pack, face)?;
                let mut sc = self.scratch.borrow_mut();
                let buf = &mut sc.0;
                sampler::sample_into(&self.pack, anim, time, buf);
                let ev_inherit;
                let events: &[(f64, String)] = match inherit {
                    Some(e) => {
                        ev_inherit = [(0.0, format!("表情:{e}"))];
                        &ev_inherit
                    }
                    None => &anim.events,
                };
                let (mut missing, mut fallbacks) = (vec![], vec![]);
                let ti = fs.apply(&self.pack, &self.roles, events, time, &mut buf.slots, &buf.world, Some((&mut missing, &mut fallbacks)));
                Ok(Pose {
                    name: name.to_string(),
                    t: outer_t,
                    world: buf.world.clone(),
                    local: buf.local.clone(),
                    slots: buf.slots.clone(),
                    order: buf.order.clone(),
                    position: buf.position,
                    face: fs.face_value(fs.expression(ti)),
                    missing,
                    fallbacks,
                })
            }
        }
    }

    /// Model.drawables(pose, only)：JS 形状（投影件按角点展开）
    pub fn drawables(&self, pose: &Pose, only: Option<&str>) -> Result<Vec<Drawable>> {
        let only = match only {
            None => None,
            Some(n) => match self.pack.slot_index.get(n) {
                Some(&i) => Some(i),
                None => return Ok(vec![]),
            },
        };
        let mut sc = self.scratch.borrow_mut();
        let f = &mut sc.1;
        self.geometry.build(&self.pack, &pose.world, &pose.slots, &pose.order, only, true, f)?;
        Ok(self.to_js(f))
    }

    /// DrawFrame → JS 形状
    pub fn to_js(&self, f: &DrawFrame) -> Vec<Drawable> {
        let st = &self.geometry.statics;
        f.items
            .iter()
            .map(|it| {
                let sa = &st.attachments[it.attachment as usize];
                let (a, n) = (it.first_vertex as usize, it.vertex_count as usize);
                let pos = &f.positions[a * 2..(a + n) * 2];
                let img = |i: u32| st.images[i as usize].clone();
                let mut d = Drawable {
                    slot: sa.slot as usize,
                    key: sa.key,
                    kind: sa.kind,
                    image: img(sa.image),
                    opacity: it.opacity,
                    positions: pos.to_vec(),
                    uv: sa.uv.to_vec(),
                    indices: sa.indices.to_vec(),
                    uv2: sa.uv2.as_ref().map(|u| u.to_vec()),
                    image2: sa.image2.map(img),
                    blend: sa.image2.map(|_| it.blend),
                    dynamic: sa.clipped && sa.kind != DrawKind::ProjectedSkin,
                    depth: None,
                    depth_range: None,
                    shade: None,
                    back_image: sa.back_image.map(img),
                    back_uv: sa.back_uv.as_ref().map(|u| u.to_vec()),
                    surface: sa.surface.as_ref().map(|u| u.to_vec()),
                    occlusion: sa.occlusion.as_ref().map(|u| u.to_vec()),
                };
                if sa.kind == DrawKind::ProjectedSkin {
                    d.depth_range = Some(it.depth_range);
                    if it.dynamic.is_none() {
                        let cv = sa.corner_vertex.as_ref().unwrap();
                        let mut v = vec![];
                        crate::projected::expand_corners(cv, 2, pos, &mut v);
                        d.positions = v;
                        let mut z = vec![];
                        crate::projected::expand_corners(cv, 1, &f.depth[a..a + n], &mut z);
                        d.depth = Some(z);
                        if sa.has_shade {
                            let mut s = vec![];
                            crate::projected::expand_corners(cv, 1, &f.shade[a..a + n], &mut s);
                            d.shade = Some(s);
                        }
                    } else {
                        d.depth = Some(f.depth[a..a + n].to_vec());
                        if sa.has_shade {
                            d.shade = Some(f.shade[a..a + n].to_vec());
                        }
                    }
                }
                if let Some(dg) = it.dynamic {
                    d.dynamic = true;
                    d.uv = f.dyn_uv[a * 2..(a + n) * 2].to_vec();
                    if sa.uv2.is_some() {
                        d.uv2 = Some(f.dyn_uv2[a * 2..(a + n) * 2].to_vec());
                    }
                    if sa.back_uv.is_some() {
                        d.back_uv = Some(f.dyn_back_uv[a * 2..(a + n) * 2].to_vec());
                        d.surface = Some(f.dyn_surface[a..a + n].to_vec());
                    }
                    d.indices = f.dyn_indices[dg.index_start as usize..(dg.index_start + dg.index_count) as usize].to_vec();
                    if sa.occlusion.is_some() {
                        d.occlusion = Some(f.dyn_occlusion[dg.occlusion_start as usize..(dg.occlusion_start + dg.occlusion_count) as usize].to_vec());
                    }
                }
                d
            })
            .collect()
    }

    /// 槽键表下标 → 附件键
    pub fn key_name(&self, slot: usize, key: u32) -> &str {
        &self.pack.slots[slot].keys[key as usize]
    }

    // ---------------- JSON 输入：内部段、姿态 ----------------
    /// 从 JSON 解析内部段。`源段` 写包内段名（字符串）或嵌套的内部段对象；其余字段同 JS。
    pub fn internal_clip_from_json(&self, v: &Value) -> Result<InternalClip> {
        // 直接认内部段 JSON 写法（{$ref}、{$typed, data}、{$num}）；没有这些记号时不拷
        if has_mount_marks(v) {
            return self.internal_clip_from_json(&normalize_mount(v));
        }
        let o = obj(Some(v)).ok_or_else(|| Error::new("内部段必须是对象"))?;
        let anim = self.pack.parse_animation(v)?;
        let clip_ref = |x: Option<&Value>| -> Result<ClipRef> {
            match x {
                Some(Value::String(s)) => Ok(ClipRef::Pack(s.clone())),
                Some(v @ Value::Object(_)) => Ok(ClipRef::Internal(Rc::new(self.internal_clip_from_json(v)?))),
                _ => Err(Error::new("源段须为段名或内部段对象")),
            }
        };
        let source = match obj(o.get(pk::SOURCE_SAMPLE)) {
            Some(s) => Some(SourceSample {
                name: s.get(pk::SOURCE_NAME).and_then(|x| x.as_str()).unwrap_or("").to_string(),
                clip: clip_ref(s.get(pk::SOURCE_SEGMENT))?,
                start: num_or(s.get(pk::START), f64::NAN),
                rate: num_or(s.get(pk::RATE), f64::NAN),
                internal_source: face::truthy(s.get(pk::INTERNAL_SOURCE)),
                direction: num_or(s.get(pk::DIRECTION), f64::NAN),
            }),
            None => None,
        };
        let reverse = match obj(o.get(pk::REVERSE_SAMPLE)) {
            Some(s) => Some(ReverseSample { name: s.get(pk::SOURCE_NAME).and_then(|x| x.as_str()).unwrap_or("").to_string(), clip: clip_ref(s.get(pk::SOURCE_SEGMENT))?, until: num_or(s.get(pk::UNTIL), f64::NAN) }),
            None => None,
        };
        let start_pose = match o.get(pk::START_POSE) {
            Some(p) if p.is_object() => Some(Box::new(self.pose_from_json(p)?)),
            _ => None,
        };
        Ok(InternalClip {
            anim,
            source,
            reverse,
            start_pose,
            start_input_face: obj(o.get(pk::START_FACE)).cloned(),
            inherit_expression: o.get(pk::INHERIT_EXPRESSION).map(|v| v.as_str().map(String::from).unwrap_or_else(|| js_to_string(v))),
            run_constraints: o.get(pk::CONSTRAINTS).cloned(),
            max_rate: o.get(pk::MAX_RATE).filter(|v| !v.is_null()).map(|v| num_or(Some(v), f64::NAN)),
        })
    }

    /// 将运行时内部段导出为原生绘制和内部段重放共用的 JSON。
    pub fn export_internal_clip(&self, clip: &InternalClip) -> Value {
        let a = &clip.anim;
        let mut value = json!({(pk::DURATION_MS): a.ms, (pk::LOOP): a.looped, (pk::EVENTS): a.events});
        let mut bones = Map::new();
        for (index, bone) in self.pack.bones.iter().enumerate() {
            if let Some(track) = a.bone_tracks.get(a.bone_map[index] as usize) {
                let mut fields = Map::new();
                for (name, keys) in [(pk::TRANSLATION, &track.mov), (pk::ROTATION, &track.rot), (pk::SCALE, &track.scl)] {
                    if !keys.is_empty() {
                        fields.insert(name.into(), Value::Array(a.tracks.export_keys(keys)));
                    }
                }
                bones.insert(bone.name.clone(), Value::Object(fields));
            }
        }
        let mut slots = Map::new();
        for (index, slot) in self.pack.slots.iter().enumerate() {
            if let Some(track) = a.slot_tracks.get(a.slot_map[index] as usize) {
                slots.insert(slot.name.clone(), json!({
                    (pk::ATTACHMENTS): a.tracks.export_attachments(&track.att, &slot.keys),
                    (pk::OPACITY): a.tracks.export_keys(&track.opa),
                    (pk::MIX): a.tracks.export_keys(&track.bln),
                }));
            }
        }
        value[pk::BONE] = Value::Object(bones);
        value[pk::SLOTS] = Value::Object(slots);
        value[pk::POSITION] = json!(a.tracks.export_keys(&a.pos));
        value[pk::ORDER] = json!(a.order.iter().map(|(t, order)| {
            let names = order.iter().map(|&i| &self.pack.slots[i].name).collect::<Vec<_>>();
            json!([t, names])
        }).collect::<Vec<_>>());
        let source = |r: &ClipRef| match r {
            ClipRef::Pack(name) => json!({"$ref": name}),
            ClipRef::Internal(clip) => self.export_internal_clip(clip),
        };
        if let Some(c) = &clip.source {
            value[pk::SOURCE_SAMPLE] = json!({
                (pk::SOURCE_NAME): c.name, (pk::SOURCE_SEGMENT): source(&c.clip), (pk::START): c.start, (pk::RATE): c.rate,
                (pk::INTERNAL_SOURCE): c.internal_source, (pk::DIRECTION): c.direction
            });
        }
        if let Some(c) = &clip.reverse {
            value[pk::REVERSE_SAMPLE] = json!({(pk::SOURCE_NAME): c.name, (pk::SOURCE_SEGMENT): source(&c.clip), (pk::UNTIL): c.until});
        }
        if let Some(pose) = &clip.start_pose {
            value[pk::START_POSE] = self.export_pose(pose);
        }
        for (name, field) in [
            (pk::START_FACE, clip.start_input_face.as_ref().map(|v| json!(v))),
            (pk::INHERIT_EXPRESSION, clip.inherit_expression.as_ref().map(|v| json!(v))),
            (pk::CONSTRAINTS, clip.run_constraints.clone()),
            (pk::MAX_RATE, clip.max_rate.map(|v| json!(v))),
        ] {
            if let Some(field) = field {
                value[name] = field;
            }
        }
        value
    }

    fn export_pose(&self, p: &Pose) -> Value {
        let mut world = Map::new();
        let mut local = Map::new();
        for (i, b) in self.pack.bones.iter().enumerate() {
            world.insert(b.name.clone(), json!(p.world[i]));
            let l = &p.local[i];
            local.insert(b.name.clone(), json!({"x": l.x, "y": l.y, "rotation": l.rotation, "scale": l.scale}));
        }
        let slots = self.pack.slots.iter().zip(&p.slots).map(|(s, v)| {
            let att = v.attachment.map(|i| &s.keys[i as usize]);
            let mut state = json!({"attachment": att, "opacity": v.opacity});
            if let Some(blend) = v.blend {
                state["blend"] = json!(blend);
            }
            (s.name.clone(), state)
        }).collect::<Map<String, Value>>();
        let order = p.order.iter().map(|&i| &self.pack.slots[i].name).collect::<Vec<_>>();
        let fallbacks = p.fallbacks.iter().map(|f| {
            json!({"slot": f.slot, "expression": f.expression, "role": f.role, "to": f.to})
        }).collect::<Vec<_>>();
        json!({"name": p.name, "t": p.t, "world": world, "local": local, "slots": slots,
            "order": order, "position": p.position, "face": p.face, "missing": p.missing, "fallbacks": fallbacks})
    }

    /// 从 JS 姿态对象（world/local/slots 以名字为键）解析
    pub fn pose_from_json(&self, v: &Value) -> Result<Pose> {
        let p = &self.pack;
        let bad = |m: &str| Error::new(format!("姿态JSON：{m}"));
        let world_o = obj(v.get("world")).ok_or_else(|| bad("缺 world"))?;
        let local_o = obj(v.get("local")).ok_or_else(|| bad("缺 local"))?;
        let slots_o = obj(v.get("slots")).ok_or_else(|| bad("缺 slots"))?;
        let mut world = vec![];
        let mut local = vec![];
        for b in &p.bones {
            world.push(crate::pack::vecn::<6>(world_o.get(&b.name)).ok_or_else(|| bad(&format!("缺骨 {}", b.name)))?);
            let l = local_o.get(&b.name).ok_or_else(|| bad(&format!("缺 local {}", b.name)))?;
            local.push(Local {
                x: num_or(l.get("x"), f64::NAN),
                y: num_or(l.get("y"), f64::NAN),
                rotation: num_or(l.get("rotation"), f64::NAN),
                scale: crate::pack::vecn::<2>(l.get("scale")).unwrap_or([f64::NAN; 2]),
            });
        }
        let mut slots = vec![];
        for s in &p.slots {
            let st = slots_o.get(&s.name).ok_or_else(|| bad(&format!("缺槽 {}", s.name)))?;
            let attachment = match st.get("attachment") {
                None | Some(Value::Null) => None,
                Some(k) => Some(s.key_index(&js_to_string(k)).ok_or_else(|| bad(&format!("附件键不存在 {}", s.name)))?),
            };
            slots.push(SlotState { attachment, opacity: num_or(st.get("opacity"), f64::NAN), blend: st.get("blend").map(num) });
        }
        let mut order = vec![];
        for n in crate::pack::arr(v.get("order")) {
            let n = n.as_str().unwrap_or("");
            order.push(*p.slot_index.get(n).ok_or_else(|| bad(&format!("次序槽不存在 {n}")))?);
        }
        let strs = |x: Option<&Value>| crate::pack::arr(x).iter().map(|s| s.as_str().map(String::from).unwrap_or_else(|| js_to_string(s))).collect();
        let fallbacks = crate::pack::arr(v.get("fallbacks"))
            .iter()
            .map(|f| {
                let g = |k: &str| f.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string();
                Fallback { slot: g("slot"), expression: g("expression"), role: g("role"), to: g("to") }
            })
            .collect();
        Ok(Pose {
            name: v.get("name").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            t: num_or(v.get("t"), f64::NAN),
            world,
            local,
            slots,
            order: Rc::from(order),
            position: num_or(v.get("position"), 0.0),
            face: obj(v.get("face")).cloned().unwrap_or_default(),
            missing: strs(v.get("missing")),
            fallbacks,
        })
    }
}
