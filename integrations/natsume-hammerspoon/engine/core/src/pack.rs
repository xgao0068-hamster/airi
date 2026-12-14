//! 骨骼包（夏目骨骼包/1–1.4）解析成按下标的结构。只做解析需要的检查（格式见 hammerspoon/plugins/动作引擎/骨骼包格式.md；完整校验在美术工具的 wasm/toolkit/format.js）。
//! JSON 对象保持原键序（serde_json preserve_order），需要 JS 迭代序的地方用 [`js_keys`]（数组下标样的键排前面）。
use crate::pack_keys as pk;
use crate::math::{AttTrack, KeyBuf, Track, TrackStore, M2};
use crate::{Error, Result};
use serde_json::{Map, Value};
use std::collections::HashMap;
use std::rc::Rc;

pub const NONE: u32 = u32::MAX;

// ---------------- JSON 小工具 ----------------
/// 对象的（键, 原始 JSON 片段）列表，保持键序。片段借用原文，不复制。
/// 装包时按段解析：峰值内存只到最大的一段 JSON 树，不建整棵树（wasm 线性内存只增不减，峰值就是常驻）
pub(crate) struct Entries<'a>(pub Vec<(String, &'a serde_json::value::RawValue)>);
impl<'de: 'a, 'a> serde::Deserialize<'de> for Entries<'a> {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        struct V<'a>(std::marker::PhantomData<&'a ()>);
        impl<'de: 'a, 'a> serde::de::Visitor<'de> for V<'a> {
            type Value = Entries<'a>;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("JSON 对象")
            }
            fn visit_map<A: serde::de::MapAccess<'de>>(self, mut m: A) -> std::result::Result<Entries<'a>, A::Error> {
                let mut v = vec![];
                while let Some(e) = m.next_entry::<String, &'a serde_json::value::RawValue>()? {
                    v.push(e);
                }
                Ok(Entries(v))
            }
        }
        d.deserialize_map(V(std::marker::PhantomData))
    }
}
pub(crate) fn entries(json: &str) -> Result<Vec<(String, &serde_json::value::RawValue)>> {
    serde_json::from_str::<Entries>(json).map(|e| e.0).map_err(|e| Error::new(format!("JSON 解析失败：{e}")))
}
pub(crate) fn parse_value(json: &str) -> Result<Value> {
    serde_json::from_str(json).map_err(|e| Error::new(format!("JSON 解析失败：{e}")))
}
pub(crate) fn err<T>(m: impl Into<String>) -> Result<T> {
    Err(Error::new(m))
}
/// JS `v ?? d` 取数：缺省或 null 用 d；其他非数字给 NaN（和 JS 算术里 undefined 变 NaN 一样）
pub(crate) fn num_or(v: Option<&Value>, d: f64) -> f64 {
    match v {
        None | Some(Value::Null) => d,
        Some(Value::Number(n)) => n.as_f64().unwrap_or(f64::NAN),
        Some(Value::Bool(b)) => *b as u8 as f64,
        Some(x) => num_value(x).unwrap_or(f64::NAN),
    }
}
/// 数字值：普通数字，或内部段 JSON 写法里的非有限数 {$num: "NaN" | "Infinity" | "-Infinity"}；其他给 None
pub(crate) fn num_value(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => Some(n.as_f64().unwrap_or(f64::NAN)),
        Value::Object(m) if m.len() == 1 => match m.get("$num")?.as_str()? {
            "Infinity" => Some(f64::INFINITY),
            "-Infinity" => Some(f64::NEG_INFINITY),
            _ => Some(f64::NAN),
        },
        _ => None,
    }
}
pub(crate) fn num(v: &Value) -> f64 {
    num_or(Some(v), f64::NAN)
}
pub(crate) fn arr<'a>(v: Option<&'a Value>) -> &'a [Value] {
    match v {
        Some(Value::Array(a)) => a,
        _ => &[],
    }
}
pub(crate) fn obj<'a>(v: Option<&'a Value>) -> Option<&'a Map<String, Value>> {
    match v {
        Some(Value::Object(o)) => Some(o),
        _ => None,
    }
}
pub(crate) fn string(v: Option<&Value>) -> Option<&str> {
    match v {
        Some(Value::String(s)) => Some(s),
        _ => None,
    }
}
pub(crate) fn vec2(v: &Value) -> [f64; 2] {
    let a = arr(Some(v));
    [a.first().map(num).unwrap_or(f64::NAN), a.get(1).map(num).unwrap_or(f64::NAN)]
}
pub(crate) fn vecn<const N: usize>(v: Option<&Value>) -> Option<[f64; N]> {
    let a = match v {
        Some(Value::Array(a)) => a,
        _ => return None,
    };
    let mut o = [f64::NAN; N];
    for (i, x) in o.iter_mut().enumerate() {
        *x = a.get(i).map(num).unwrap_or(f64::NAN);
    }
    Some(o)
}
/// JS 规范的数组下标键（"0".."4294967294"，无前导零）
fn is_index_key(k: &str) -> Option<u32> {
    if k.is_empty() || (k.len() > 1 && k.starts_with('0')) || !k.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    k.parse::<u64>().ok().filter(|&n| n < 4294967295).map(|n| n as u32)
}
/// 按 JS Object.keys 的次序：数组下标样的键按数值升序在前，其余保持插入序
pub fn js_keys(m: &Map<String, Value>) -> Vec<&String> {
    let mut idx: Vec<(u32, &String)> = m.keys().filter_map(|k| is_index_key(k).map(|n| (n, k))).collect();
    idx.sort_by_key(|x| x.0);
    let mut out: Vec<&String> = idx.into_iter().map(|x| x.1).collect();
    out.extend(m.keys().filter(|k| is_index_key(k).is_none()));
    out
}

// ---------------- 结构 ----------------
#[derive(Clone, Debug)]
pub struct Bone {
    pub name: String,
    pub parent: Option<usize>, // 拓扑序下标
    pub x: f64,
    pub y: f64,
    pub rot: f64,
    pub scale: [f64; 2],
}

#[derive(Clone, Debug)]
pub struct Plane {
    pub bone: Option<usize>,
    pub bone_name: String,
    pub normal: [f64; 2],
    pub offset: f64,
}

#[derive(Clone, Debug)]
pub struct Morph {
    pub vertices: Vec<[f64; 2]>,
    pub uv: Vec<[f64; 2]>,
    pub image: Rc<str>,
}

#[derive(Clone, Debug)]
pub struct ProjectedJoint {
    pub name: String,
    pub parent: Option<String>,
    pub mov: [f64; 3],
    pub rot: [f64; 4],
}
#[derive(Clone, Debug)]
pub struct ProjectedPose {
    pub weight: f64,
    pub joints: HashMap<String, (Option<[f64; 3]>, Option<[f64; 4]>)>,
}
#[derive(Clone, Debug)]
pub struct ProjectedDef {
    pub vertices: Vec<[f64; 3]>,
    pub uv: Vec<[f64; 2]>,
    pub back_uv: Option<Vec<[f64; 2]>>,
    pub back_image: Option<Rc<str>>,
    pub tris: Vec<u32>,
    pub draw_tris: Option<Vec<u32>>,
    pub face_material: Option<Vec<f64>>,
    /// 蒙皮打平：顶点 i 的 (关节下标, 权重) 在 skin[skin_start[i]..skin_start[i+1]]；
    /// 关节下标指 `joints`，名字不存在为 u16::MAX（编译时报错）
    pub skin_start: Vec<u32>,
    pub skin: Vec<(u16, f64)>,
    pub inverse_bind: HashMap<String, [f64; 16]>,
    pub joints: Vec<ProjectedJoint>,
    pub poses: Vec<ProjectedPose>,
    pub origin: [f64; 2],
    pub axis_x: [f64; 3],
    pub axis_y: [f64; 3],
    pub axis_z: [f64; 3],
    /// 三维关节名 → (外部二维骨下标（None=包里没有）, 外部骨名, 绑定)
    pub external: HashMap<String, (Option<usize>, String, M2)>,
    pub normals: Option<Vec<[f64; 3]>>,
    pub shading: Option<(f64, f64, [f64; 3])>,
}

#[derive(Clone, Debug)]
pub enum AttachmentKind {
    Rigid { x: f64, y: f64, rot: f64, w: f64, h: f64 },
    Mesh { vertices: Vec<[f64; 2]>, uv: Vec<[f64; 2]>, tris: Vec<u16>, skin: Vec<Vec<(usize, f64, M2)>>, morph: Option<Morph> },
    Projected(Box<ProjectedDef>),
    /// 已编译进几何模板（`Model::new` 之后原始顶点数据释放，省内存）
    Compiled,
}
#[derive(Clone, Debug)]
pub struct AttachmentDef {
    pub key: String,
    pub image: Rc<str>,
    pub clip: Vec<Plane>,
    pub kind: AttachmentKind,
}

#[derive(Clone, Debug)]
pub struct Slot {
    pub name: String,
    pub bone: usize,
    /// setup 附件（槽键表下标）
    pub setup: Option<u32>,
    /// `混合 ?? 0`
    pub blend: f64,
    /// 槽键表：前 `attachments.len()` 个是真附件（包内次序），后面是轨道里出现但包里没有的键
    pub keys: Vec<String>,
    pub attachments: Vec<AttachmentDef>,
}
impl Slot {
    pub fn key_index(&self, k: &str) -> Option<u32> {
        self.keys.iter().position(|x| x == k).map(|i| i as u32)
    }
    /// Object.hasOwn(pack.附件[slot], k)
    pub fn has_real(&self, k: &str) -> Option<u32> {
        self.attachments.iter().position(|a| a.key == k).map(|i| i as u32)
    }
}

#[derive(Clone, Debug, Default)]
pub struct BoneTracks {
    pub mov: Track,
    pub rot: Track,
    pub scl: Track,
}
#[derive(Clone, Debug, Default)]
pub struct SlotTracks {
    pub att: AttTrack,
    pub opa: Track,
    pub bln: Track,
}

/// 一段动画（包内段或运行时内部段的轨道部分）
#[derive(Clone, Debug)]
pub struct Animation {
    /// 进程内唯一编号（求姿态缓冲据此判断 setup 部分要不要重拷）
    pub uid: u64,
    /// 要逐帧求值的骨（有轨的骨及其后代，拓扑序）
    pub animated: Vec<u32>,
    pub ms: f64,
    pub looped: bool,
    pub bone_tracks: Vec<BoneTracks>,
    pub bone_map: Vec<u32>, // 拓扑序骨 → bone_tracks 下标 / NONE
    pub slot_tracks: Vec<SlotTracks>,
    pub slot_map: Vec<u32>, // 槽 → slot_tracks 下标 / NONE
    pub order: Vec<(f64, Rc<[usize]>)>,
    pub pos: Track,
    pub events: Vec<(f64, String)>,
    /// 这段的关键帧存在哪（包内段共用整包一份，内部段各自一份）
    pub tracks: Rc<TrackStore>,
}
impl Animation {
    /// 根位移轨在 t 处的值（`evaluate(位, t, 0, 1)`）
    #[inline]
    pub fn pos_at(&self, t: f64) -> f64 {
        self.pos.eval1(&self.tracks, t, 0.0)
    }
}

/// 五官配方的一项：Object.hasOwn(recipe, role) 与 list(recipe[role])
#[derive(Clone, Debug, Default)]
pub struct Recipe {
    pub roles: Vec<(String, Vec<String>)>,
}
impl Recipe {
    pub fn has(&self, role: &str) -> bool {
        self.roles.iter().any(|r| r.0 == role)
    }
    pub fn list(&self, role: &str) -> &[String] {
        self.roles.iter().find(|r| r.0 == role).map(|r| r.1.as_slice()).unwrap_or(&[])
    }
}
#[derive(Clone, Debug, Default)]
pub struct FaceSpec {
    pub expressions: Vec<(String, Recipe)>,
    pub blink: Vec<(String, Vec<String>)>,
    pub mouth: Vec<(String, Vec<String>)>,
}
pub(crate) fn list(v: Option<&Value>) -> Vec<String> {
    match v {
        Some(Value::String(s)) => vec![s.clone()],
        Some(Value::Array(a)) => a.iter().map(|x| x.as_str().map(String::from).unwrap_or_else(|| js_to_string(x))).collect(),
        _ => vec![],
    }
}
/// JS String(v) 的常见情形
pub fn js_to_string(v: &Value) -> String {
    match v {
        Value::Null => "null".into(),
        Value::Bool(b) => b.to_string(),
        Value::String(s) => s.clone(),
        Value::Number(n) => {
            let f = n.as_f64().unwrap_or(f64::NAN);
            if f.fract() == 0.0 && f.abs() < 1e21 { format!("{}", f as i64) } else { format!("{f}") }
        }
        Value::Array(a) => a.iter().map(|x| if x.is_null() { String::new() } else { js_to_string(x) }).collect::<Vec<_>>().join(","),
        Value::Object(_) => "[object Object]".into(),
    }
}

pub struct Pack {
    /// setup 姿态（装包时算好；没动的骨直接用）
    pub setup_world: Vec<M2>,
    pub setup_local: Vec<crate::sampler::Local>,
    pub format: String,
    pub version: String,
    pub density: f64,
    pub bones: Vec<Bone>, // 拓扑序
    pub bone_index: HashMap<String, usize>,
    pub slots: Vec<Slot>, // 包内次序
    pub slot_index: HashMap<String, usize>,
    pub animations: Vec<(String, Animation)>,
    pub anim_index: HashMap<String, usize>,
    pub face: FaceSpec,
    pub default_order: Rc<[usize]>,
    pub blend_format: bool,
    /// 装包时逐个附件编译好的几何（`Model::new` 拿走）。附件的原始顶点数据编译完就释放了
    pub geometry: Option<crate::geometry::Geometry>,
}

impl Pack {
    /// 从 JSON 值（测试、小包用）
    pub fn from_value(v: &Value) -> Result<Pack> {
        Pack::from_json(&v.to_string())
    }

    /// 从 JSON 文本装包：附件、动画按段解析，每段解析完就转成紧凑结构并释放（内部用 [`PackBuilder`]）
    pub fn from_json(json: &str) -> Result<Pack> {
        let top = entries(json)?;
        let mut header = Map::new();
        let (mut att_raw, mut anim_raw, mut bones) = (None, None, vec![]);
        for (k, raw) in top {
            match k.as_str() {
                pk::ATTACHMENTS => att_raw = Some(raw),
                pk::ANIMATIONS => anim_raw = Some(raw),
                pk::SKELETON => {
                    let mut d = serde_json::Deserializer::from_str(raw.get());
                    bones = crate::stream::bones(&mut d).map_err(crate::stream::de_err)?;
                }
                _ => {
                    header.insert(k, parse_value(raw.get())?);
                }
            }
        }
        let mut b = PackBuilder::with_bones(&header, bones)?;
        if let Some(r) = att_raw {
            let tables: HashMap<String, &serde_json::value::RawValue> = entries(r.get())?.into_iter().collect();
            // 按插槽次序加（和 JS 一样只认包里登记过的槽）
            let names: Vec<String> = b.pack.slots.iter().map(|s| s.name.clone()).collect();
            for n in names {
                if let Some(raw) = tables.get(&n) {
                    b.add_attachments_json(&n, raw.get())?;
                }
            }
        }
        if let Some(r) = anim_raw {
            for (k, raw) in entries(r.get())? {
                b.add_animation_json(&k, raw.get())?;
            }
        }
        b.finish()
    }

    /// 解析一段动画的轨道（运行时内部段用）；附件键必须已在槽键表里。关键帧存进这段自己的存储
    pub fn parse_animation(&self, v: &Value) -> Result<Animation> {
        let mut store = TrackStore::default();
        let (mut buf, mut orders, mut att_t, mut att_k) = (KeyBuf::default(), HashMap::new(), vec![], vec![]);
        let mut cx = crate::stream::AnimCtx {
            bone_index: &self.bone_index,
            slot_index: &self.slot_index,
            slots: crate::stream::SlotKeys::Fixed(&self.slots),
            bones: self.bones.len(),
            store: &mut store,
            buf: &mut buf,
            orders: &mut orders,
            att_t: &mut att_t,
            att_k: &mut att_k,
        };
        let parts = crate::stream::animation(&mut cx, v).map_err(crate::stream::de_err)?;
        Ok(self.make_animation(parts, Rc::new(store)))
    }

    /// 解析结果 → Animation（补 uid、要逐帧求值的骨）
    fn make_animation(&self, p: crate::stream::AnimParts, tracks: Rc<TrackStore>) -> Animation {
        static UID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
        Animation {
            uid: UID.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            animated: crate::sampler::animated_bones(&self.bones, &p.bone_map),
            ms: p.ms,
            looped: p.looped,
            bone_tracks: p.bone_tracks,
            bone_map: p.bone_map,
            slot_tracks: p.slot_tracks,
            slot_map: p.slot_map,
            order: p.order,
            pos: p.pos,
            events: p.events,
            tracks,
        }
    }

    /// 没有任何轨的段（运行时内部段用：只有时长，姿态由源采样 / 反向采样给）
    pub fn empty_animation(&self, ms: f64) -> Animation {
        static UID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1 << 40);
        Animation {
            uid: UID.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            animated: vec![],
            ms,
            looped: false,
            bone_tracks: vec![],
            bone_map: vec![NONE; self.bones.len()],
            slot_tracks: vec![],
            slot_map: vec![NONE; self.slots.len()],
            order: vec![],
            pos: Default::default(),
            events: vec![],
            tracks: Rc::default(),
        }
    }

    pub fn animation(&self, name: &str) -> Option<&Animation> {
        self.anim_index.get(name).map(|&i| &self.animations[i].1)
    }
}

/// 分段装包：先给头（格式、版本、每点像素、骨骼、插槽、五官），再逐槽给附件表、逐段给动画，最后 finish。
/// 宿主可以把大 JSON 拆成小块一块块喂（wasm 线性内存只增不减，这样峰值只到最大的一块）。
pub struct PackBuilder {
    pub pack: Pack,
    setup_keys: Vec<Option<String>>,
    setup_done: bool,
    /// 整包的关键帧存储（查重），finish 时分给各段
    tracks: TrackStore,
    /// 解析用的复用缓冲
    buf: KeyBuf,
    orders: HashMap<Box<[usize]>, Rc<[usize]>>,
    att_t: Vec<f64>,
    att_k: Vec<Option<u32>>,
    /// 附件一加进来就编译
    geo: crate::geometry::GeometryBuilder,
}

impl PackBuilder {
    /// 头 = 骨骼包里除「附件」「动画」以外的部分
    pub fn new(o: &Map<String, Value>) -> Result<PackBuilder> {
        let raw = match o.get(pk::SKELETON) {
            Some(v) => crate::stream::bones(v).map_err(crate::stream::de_err)?,
            None => vec![],
        };
        PackBuilder::with_bones(o, raw)
    }

    /// 骨骼表单独给（流式读好的）；`o` 里的「骨骼」不看
    pub(crate) fn with_bones(o: &Map<String, Value>, raw: Vec<crate::stream::RawBone>) -> Result<PackBuilder> {
        let format = string(o.get(pk::FORMAT)).unwrap_or("").to_string();
        let names: Vec<String> = raw.iter().map(|b| b.name.clone()).collect();
        let parents: Vec<Option<String>> = raw.iter().map(|b| b.parent.clone()).collect();
        let order = crate::math::topology(&names, &parents)?;
        let bone_index: HashMap<String, usize> = order.iter().enumerate().map(|(o, &i)| (names[i].clone(), o)).collect();
        let bones: Vec<Bone> = order
            .iter()
            .map(|&i| {
                let b = &raw[i];
                Bone { name: names[i].clone(), parent: parents[i].as_ref().map(|p| bone_index[p]), x: b.x, y: b.y, rot: b.rot, scale: b.scale }
            })
            .collect();
        drop((raw, names, parents));
        let mut slots = vec![];
        let mut slot_index = HashMap::new();
        let mut setup_keys = vec![];
        for (si, s) in arr(o.get(pk::SLOTS)).iter().enumerate() {
            let name = string(s.get(pk::NAME)).unwrap_or("").to_string();
            let bn = string(s.get(pk::BONE)).unwrap_or("");
            let Some(&bone) = bone_index.get(bn) else { return err(format!("插槽所属骨不存在：{name}")) };
            slot_index.insert(name.clone(), si);
            setup_keys.push(string(s.get(pk::ATTACHMENTS)).map(String::from));
            slots.push(Slot { name, bone, setup: None, blend: num_or(s.get(pk::MIX), 0.0), keys: vec![], attachments: vec![] });
        }
        let default_order: Rc<[usize]> = (0..slots.len()).collect();
        let blend_format = format == "夏目骨骼包/1.3" || format == "夏目骨骼包/1.4";
        let (setup_local, setup_world) = crate::sampler::setup_pose(&bones);
        let mut pack = Pack {
            setup_world,
            setup_local,
            format,
            version: string(o.get(pk::VERSION)).unwrap_or("").to_string(),
            density: num_or(o.get(pk::PIXEL_DENSITY), f64::NAN),
            bones,
            bone_index,
            slots,
            slot_index,
            animations: vec![],
            anim_index: HashMap::new(),
            face: FaceSpec::default(),
            default_order,
            blend_format,
            geometry: None,
        };
        if let Some(f) = obj(o.get(pk::FACES)) {
            if let Some(ex) = obj(f.get(pk::EXPRESSION)) {
                for k in js_keys(ex) {
                    let roles = match obj(ex.get(k)) {
                        Some(r) => js_keys(r).into_iter().map(|role| (role.clone(), list(r.get(role)))).collect(),
                        None => vec![],
                    };
                    pack.face.expressions.push((k.clone(), Recipe { roles }));
                }
            }
            match f.get(pk::BLINK) {
                Some(Value::Array(a)) => {
                    for x in a {
                        let s = x.as_str().map(String::from).unwrap_or_else(|| js_to_string(x));
                        pack.face.blink.push((s.clone(), vec![s]));
                    }
                }
                Some(Value::Object(m)) => {
                    for k in js_keys(m) {
                        pack.face.blink.push((k.clone(), list(m.get(k))));
                    }
                }
                _ => {}
            }
            if let Some(m) = obj(f.get(pk::MOUTH)) {
                for k in js_keys(m) {
                    pack.face.mouth.push((k.clone(), list(m.get(k))));
                }
            }
        }
        Ok(PackBuilder {
            pack,
            setup_keys,
            setup_done: false,
            tracks: TrackStore::deduped(),
            buf: KeyBuf::default(),
            orders: HashMap::new(),
            att_t: vec![],
            att_k: vec![],
            geo: Default::default(),
        })
    }

    /// 一个槽的附件表（{附件键: 附件}）；必须在加动画之前，每个槽只加一次
    pub fn add_attachments(&mut self, slot: &str, table: &Value) -> Result<()> {
        self.add_attachments_json(slot, &table.to_string())
    }

    /// 一个槽的附件表（JSON 文本）：按 JS 的键序逐个附件解析、编译
    pub fn add_attachments_json(&mut self, slot: &str, table: &str) -> Result<()> {
        let Some(&si) = self.pack.slot_index.get(slot) else { return Ok(()) };
        if !self.pack.slots[si].attachments.is_empty() {
            return err(format!("槽的附件表已经加过：{slot}"));
        }
        // 不是对象：没有附件（同原来）
        let items = entries(table).map(js_order).unwrap_or_default();
        for (k, raw) in items {
            self.add_attachment_json(slot, &k, raw.get())?;
        }
        Ok(())
    }

    /// 一个附件（更细的分段：大手件一件一件喂）；同一槽内按调用次序排
    pub fn add_attachment(&mut self, slot: &str, key: &str, v: &Value) -> Result<()> {
        self.add_attachment_json(slot, key, &v.to_string())
    }

    /// 一个附件（JSON 文本）：解析 → 马上编译进几何 → 原始数据释放，只留键和图名
    pub fn add_attachment_json(&mut self, slot: &str, key: &str, json: &str) -> Result<()> {
        if self.setup_done {
            return err("附件须在动画之前加");
        }
        let Some(&si) = self.pack.slot_index.get(slot) else { return Ok(()) };
        let mut a = parse_attachment_json(key, json, &self.pack.bone_index).map_err(|e| Error::new(format!("{slot}/{key}：{}", e.0)))?;
        let ki = self.pack.slots[si].attachments.len();
        self.geo.add(si, ki, slot, &a)?;
        a.kind = AttachmentKind::Compiled;
        a.clip = vec![];
        let s = &mut self.pack.slots[si];
        s.keys.push(a.key.clone());
        s.attachments.push(a);
        Ok(())
    }

    /// setup 附件键登记（真附件都加完后做一次，包里没有的键排在后面）
    fn setup(&mut self) {
        if self.setup_done {
            return;
        }
        self.setup_done = true;
        for (si, k) in self.setup_keys.iter().enumerate() {
            if let Some(k) = k {
                let i = intern(&mut self.pack.slots[si], k);
                self.pack.slots[si].setup = Some(i);
            }
        }
    }

    /// 一段动画（JSON 值）：边读边登记附件轨里的新键、关键帧存进整包存储
    pub fn add_animation(&mut self, name: &str, v: &Value) -> Result<()> {
        self.add_animation_with(name, |cx| crate::stream::animation(cx, v))
    }

    /// 一段动画（JSON 文本，流式读，不建树）
    pub fn add_animation_json(&mut self, name: &str, json: &str) -> Result<()> {
        self.add_animation_with(name, |cx| {
            let mut d = serde_json::Deserializer::from_str(json);
            let p = crate::stream::animation(cx, &mut d)?;
            d.end()?;
            Ok(p)
        })
    }

    fn add_animation_with(&mut self, name: &str, f: impl FnOnce(&mut crate::stream::AnimCtx) -> std::result::Result<crate::stream::AnimParts, serde_json::Error>) -> Result<()> {
        self.setup();
        let p = &mut self.pack;
        let mut cx = crate::stream::AnimCtx {
            bone_index: &p.bone_index,
            slot_index: &p.slot_index,
            slots: crate::stream::SlotKeys::Intern(&mut p.slots),
            bones: p.bones.len(),
            store: &mut self.tracks,
            buf: &mut self.buf,
            orders: &mut self.orders,
            att_t: &mut self.att_t,
            att_k: &mut self.att_k,
        };
        let parts = f(&mut cx).map_err(|e| Error::new(format!("动画 {name}：{}", crate::stream::de_err(e).0)))?;
        // 存储在 finish 时才定下来，先挂一个空的
        let mut a = self.pack.make_animation(parts, Rc::default());
        if self.pack.version == "0.3.10" && name == "动作.抬头" && a.ms == 1960.0 {
            self.anchor_look_up_feet(&mut a);
        }
        self.pack.anim_index.insert(name.to_string(), self.pack.animations.len());
        self.pack.animations.push((name.to_string(), a));
        Ok(())
    }

    /// 已发布的 0.3.10 在 70 ms 换入批量腿鞋，直到动作结束才换回候命腿鞋。
    /// 这一站姿沿用候命的腿和鞋，保持脚底贴地，保留抬头、头发和其余部件的轨道。
    fn anchor_look_up_feet(&self, animation: &mut Animation) {
        let slots = [
            ("正面.右腿", true), ("正面.右鞋", true),
            ("正面.左腿", true), ("正面.左鞋", true),
            ("正面批量.右腿连续袜面", false), ("正面批量.右独立鞋", false),
            ("正面批量.左腿连续袜面", false), ("正面批量.左独立鞋", false),
        ];
        let original = slots.iter().map(|&(name, standing)| {
            let index = *self.pack.slot_index.get(name)?;
            let setup = self.pack.slots[index].setup;
            let track = &animation.slot_tracks.get(animation.slot_map[index] as usize)?.att;
            (setup.is_some() == standing
                && self.tracks.att_at(track, 0.0) == Some(setup)
                && self.tracks.att_at(track, 70.0).is_some_and(|value| value.is_some() != standing)
                && self.tracks.att_at(track, animation.ms) == Some(setup))
                .then_some(index)
        }).collect::<Option<Vec<_>>>();
        if let Some(indices) = original {
            for index in indices {
                animation.slot_map[index] = NONE;
            }
        }
    }

    pub fn finish(mut self) -> Result<Pack> {
        self.setup();
        self.pack.geometry = Some(std::mem::take(&mut self.geo).finish(self.pack.slots.len()));
        self.tracks.seal();
        let tracks = Rc::new(std::mem::take(&mut self.tracks));
        for (_, a) in &mut self.pack.animations {
            a.tracks = tracks.clone();
        }
        self.pack.animations.shrink_to_fit();
        Ok(self.pack)
    }
}

pub(crate) fn intern(slot: &mut Slot, k: &str) -> u32 {
    if let Some(i) = slot.key_index(k) {
        return i;
    }
    slot.keys.push(k.to_string());
    (slot.keys.len() - 1) as u32
}

/// 对象的项按 JS `Object.keys` 的次序排（数组下标样的键按数值在前）；重复的键留后一个值、前一个位置（同 JSON.parse）
fn js_order(items: Vec<(String, &serde_json::value::RawValue)>) -> Vec<(String, &serde_json::value::RawValue)> {
    let mut out: Vec<(String, &serde_json::value::RawValue)> = Vec::with_capacity(items.len());
    for (k, v) in items {
        match out.iter_mut().find(|x| x.0 == k) {
            Some(x) => x.1 = v,
            None => out.push((k, v)),
        }
    }
    let mut idx: Vec<(u32, (String, &serde_json::value::RawValue))> = vec![];
    let mut rest = vec![];
    for x in out {
        match is_index_key(&x.0) {
            Some(n) => idx.push((n, x)),
            None => rest.push(x),
        }
    }
    idx.sort_by_key(|x| x.0);
    idx.into_iter().map(|x| x.1).chain(rest).collect()
}

/// 投影件里按类型流式读的大数组字段（其余字段照常建 JSON 值）
const HEAVY: &[&str] = &[pk::VERTICES, "UV", pk::BACK_UV, pk::TRIANGLES, pk::DRAW_TRIANGLES, pk::SURFACE_MATERIAL, pk::SKIN, pk::NORMALS];

/// 一个附件（JSON 文本）。投影件的大数组不建 JSON 树（一个手件的树有几 MB、几万个小块），直接读成紧凑数组
fn parse_attachment_json(key: &str, json: &str, bones: &HashMap<String, usize>) -> Result<AttachmentDef> {
    let plane = |p: &Value| -> Plane {
        let bn = string(p.get(pk::BONE)).unwrap_or("").to_string();
        Plane { bone: bones.get(&bn).copied(), bone_name: bn, normal: vec2(p.get(pk::NORMALS).unwrap_or(&Value::Null)), offset: num_or(p.get(pk::OFFSET), f64::NAN) }
    };
    let fields = entries(json).unwrap_or_default();
    let projected = fields.iter().rev().find(|(k, _)| k == pk::KIND).is_some_and(|(_, r)| r.get() == "\"投影蒙皮\"");
    if !projected {
        return parse_attachment(key, &parse_value(json)?, bones, &plane);
    }
    let mut light = Map::new();
    let mut heavy: HashMap<&str, &serde_json::value::RawValue> = HashMap::new();
    for (k, r) in &fields {
        match HEAVY.iter().find(|h| **h == k.as_str()) {
            Some(h) => {
                heavy.insert(h, r);
            }
            None => {
                light.insert(k.clone(), parse_value(r.get())?);
            }
        }
    }
    let a = Value::Object(light);
    let image: Rc<str> = Rc::from(string(a.get(pk::IMAGE)).unwrap_or(""));
    let clip = arr(a.get(pk::CUTOUT)).iter().map(plane).collect();
    let kind = AttachmentKind::Projected(Box::new(parse_projected(&a, &heavy, bones)?));
    Ok(AttachmentDef { key: key.to_string(), image, clip, kind })
}

fn parse_attachment(key: &str, a: &Value, bones: &HashMap<String, usize>, plane: &dyn Fn(&Value) -> Plane) -> Result<AttachmentDef> {
    let image: Rc<str> = Rc::from(string(a.get(pk::IMAGE)).unwrap_or(""));
    let clip = arr(a.get(pk::CUTOUT)).iter().map(plane).collect();
    let kind = match string(a.get(pk::KIND)) {
        Some(pk::PROJECTED_SKIN) => return parse_attachment_json(key, &a.to_string(), bones),
        Some(pk::MESH) => {
            let vertices: Vec<[f64; 2]> = arr(a.get(pk::VERTICES)).iter().map(vec2).collect();
            let uv = arr(a.get("UV")).iter().map(vec2).collect();
            let tris = arr(a.get(pk::TRIANGLES)).iter().map(|x| num(x) as i64 as u16).collect();
            let inv = obj(a.get(pk::INVERSE_BIND));
            let mut skin = vec![];
            for row in arr(a.get(pk::SKIN)) {
                let mut r = vec![];
                for q in arr(Some(row)) {
                    let q = arr(Some(q));
                    let bn = q.first().and_then(|x| x.as_str()).unwrap_or("");
                    let Some(&bi) = bones.get(bn) else { return err(format!("网格蒙皮骨不存在：{bn}")) };
                    let Some(ib) = inv.and_then(|m| vecn::<6>(m.get(bn))) else { return err(format!("网格缺逆绑定：{bn}")) };
                    r.push((bi, q.get(1).map(num).unwrap_or(f64::NAN), ib));
                }
                skin.push(r);
            }
            let morph = obj(a.get(pk::DEFORM)).map(|m| Morph {
                vertices: arr(m.get(pk::VERTICES)).iter().map(vec2).collect(),
                uv: arr(m.get("UV")).iter().map(vec2).collect(),
                image: Rc::from(string(m.get(pk::IMAGE)).unwrap_or("")),
            });
            AttachmentKind::Mesh { vertices, uv, tris, skin, morph }
        }
        _ => AttachmentKind::Rigid {
            x: num_or(a.get("x"), 0.0),
            y: num_or(a.get("y"), 0.0),
            rot: num_or(a.get(pk::ROTATION), 0.0),
            w: num_or(a.get(pk::WIDTH), f64::NAN),
            h: num_or(a.get(pk::HEIGHT), f64::NAN),
        },
    };
    Ok(AttachmentDef { key: key.to_string(), image, clip, kind })
}

/// 读一个大数组字段（文本流式）；字段缺 → None
fn heavy_field<T>(h: &HashMap<&str, &serde_json::value::RawValue>, k: &str, f: impl FnOnce(&mut serde_json::Deserializer<serde_json::de::StrRead>) -> std::result::Result<T, serde_json::Error>) -> Result<Option<T>> {
    match h.get(k) {
        None => Ok(None),
        Some(r) => {
            let mut d = serde_json::Deserializer::from_str(r.get());
            f(&mut d).map(Some).map_err(crate::stream::de_err)
        }
    }
}

fn parse_projected(a: &Value, heavy: &HashMap<&str, &serde_json::value::RawValue>, bones: &HashMap<String, usize>) -> Result<ProjectedDef> {
    use crate::stream::{nums, skin, vecs};
    // `a.get(k).filter(非 null)` 那种可选字段
    let present = |k: &str| heavy.get(k).is_some_and(|r| r.get() != "null");
    let v3 = |v: &Value| vecn::<3>(Some(v)).unwrap_or([f64::NAN; 3]);
    let joints: Vec<ProjectedJoint> = arr(a.get(pk::JOINTS))
        .iter()
        .map(|j| ProjectedJoint {
            name: string(j.get(pk::NAME)).unwrap_or("").to_string(),
            parent: string(j.get(pk::PARENT)).map(String::from),
            mov: vecn::<3>(j.get(pk::TRANSLATION)).unwrap_or([f64::NAN; 3]),
            rot: vecn::<4>(j.get(pk::ROTATION)).unwrap_or([f64::NAN; 4]),
        })
        .collect();
    let poses = arr(a.get(pk::POSE_DATA))
        .iter()
        .map(|p| ProjectedPose {
            weight: num_or(p.get(pk::WEIGHT), f64::NAN),
            joints: obj(p.get(pk::JOINTS))
                .map(|m| m.iter().map(|(k, v)| (k.clone(), (vecn::<3>(v.get(pk::TRANSLATION)).filter(|_| !v.get(pk::TRANSLATION).is_some_and(|x| x.is_null())), vecn::<4>(v.get(pk::ROTATION))))).collect())
                .unwrap_or_default(),
        })
        .collect();
    let p = obj(a.get(pk::PROJECTION));
    let pv = |k: &str, d: [f64; 3]| -> [f64; 3] {
        match p.and_then(|p| p.get(k)) {
            None | Some(Value::Null) => d,
            Some(v) => v3(v),
        }
    };
    let mut external = HashMap::new();
    if let Some(m) = obj(a.get(pk::EXTERNAL_BONE)) {
        for (k, v) in m {
            let bn = string(v.get(pk::BONE)).unwrap_or("").to_string();
            external.insert(k.clone(), (bones.get(&bn).copied(), bn, vecn::<6>(v.get(pk::BINDING)).unwrap_or([f64::NAN; 6])));
        }
    }
    let shading = obj(a.get(pk::SHADING)).map(|s| (num_or(s.get(pk::AMBIENT), f64::NAN), num_or(s.get(pk::DIFFUSE), f64::NAN), vecn::<3>(s.get(pk::LIGHT_DIRECTION)).unwrap_or([f64::NAN; 3])));
    let to_u32 = |v: Vec<f64>| v.into_iter().map(|x| x as u32).collect::<Vec<u32>>();
    // 关节名换成下标：每个影响省一个字符串（几十个手件 × 4000 个影响）
    let names: HashMap<&str, u16> = arr(a.get(pk::JOINTS)).iter().enumerate().filter_map(|(i, j)| string(j.get(pk::NAME)).map(|n| (n, i as u16))).collect();
    let (skin_start, skin) = heavy_field(heavy, pk::SKIN, |d| skin(d, &names))?.unwrap_or((vec![0], vec![]));
    Ok(ProjectedDef {
        vertices: heavy_field(heavy, pk::VERTICES, |d| vecs::<3, _>(d))?.unwrap_or_default(),
        uv: heavy_field(heavy, "UV", |d| vecs::<2, _>(d))?.unwrap_or_default(),
        back_uv: if present(pk::BACK_UV) { heavy_field(heavy, pk::BACK_UV, |d| vecs::<2, _>(d))? } else { None },
        back_image: string(a.get(pk::BACK_IMAGE)).map(Rc::from),
        tris: to_u32(heavy_field(heavy, pk::TRIANGLES, |d| nums(d, f64::NAN))?.unwrap_or_default()),
        draw_tris: if present(pk::DRAW_TRIANGLES) { heavy_field(heavy, pk::DRAW_TRIANGLES, |d| nums(d, f64::NAN))?.map(to_u32) } else { None },
        face_material: if present(pk::SURFACE_MATERIAL) { heavy_field(heavy, pk::SURFACE_MATERIAL, |d| nums(d, 0.0))? } else { None },
        skin_start,
        skin,
        inverse_bind: obj(a.get(pk::INVERSE_BIND)).map(|m| m.iter().map(|(k, v)| (k.clone(), vecn::<16>(Some(v)).unwrap_or([f64::NAN; 16]))).collect()).unwrap_or_default(),
        joints,
        poses,
        origin: match p.and_then(|p| p.get(pk::ORIGIN)) {
            None | Some(Value::Null) => [0.0, 0.0],
            Some(v) => vec2(v),
        },
        axis_x: pv("X", [1.0, 0.0, 0.0]),
        axis_y: pv("Y", [0.0, 1.0, 0.0]),
        axis_z: pv(pk::DEPTH, [0.0, 0.0, 1.0]),
        external,
        normals: if present(pk::NORMALS) { heavy_field(heavy, pk::NORMALS, |d| vecs::<3, _>(d))? } else { None },
        shading,
    })
}
