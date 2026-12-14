//! 流式解析：不建 JSON 树，直接从文本（或 `serde_json::Value`）读进紧凑结构。
//!
//! 为什么（11-12）：装包时建 `Value` 树会产生几百万个小块，用完释放后 macOS 的 malloc 也不把小块区还给系统，
//! 进程 footprint 一直停在解析时的高水位（渲染器量到碎片约 34 MB，`malloc_zone_pressure_relief` 还不回去）。
//! 这里的访问器边读边写进复用的缓冲和整包的大数组，解析过程几乎不分配小块。
//!
//! 同一套访问器既能读文本（`serde_json::Deserializer`，装包），也能读 `&Value`（运行时内部段），
//! 所以取值规则只有一份，和原来按 `Value` 取值的规则（`pack::num` 等）逐条一致：
//! - 数：数字原样；布尔 0/1；null、字符串、数组、其他对象 → NaN（`Num` 里 null 单独给 None，调用方按 `??` 给缺省）；
//!   `{$num: "NaN"|"Infinity"|"-Infinity"}`（内部段 JSON 写法，美术包 wasm/appearance.js clipId 这样写）→ 对应的数；
//! - 缺的元素 → NaN；类型不对的容器（该是数组的不是数组等）→ 当空的。
use crate::pack_keys as pk;
use crate::math::{Curve, KeyBuf, Track, TrackStore};
use crate::pack::{BoneTracks, Slot, SlotTracks, NONE};
use std::collections::HashMap;
use std::rc::Rc;
use serde::de::{self, DeserializeSeed, Deserializer, IgnoredAny, MapAccess, SeqAccess, Visitor};
use std::borrow::Cow;
use std::fmt;

type R<T, E> = std::result::Result<T, E>;

/// 访问器里「其他类型」一律吃掉、给缺省值（`$d`）
macro_rules! other_types {
    ($t:ty, $d:expr) => {
        fn visit_bool<E: de::Error>(self, _: bool) -> R<$t, E> {
            Ok($d)
        }
        fn visit_i64<E: de::Error>(self, _: i64) -> R<$t, E> {
            Ok($d)
        }
        fn visit_u64<E: de::Error>(self, _: u64) -> R<$t, E> {
            Ok($d)
        }
        fn visit_f64<E: de::Error>(self, _: f64) -> R<$t, E> {
            Ok($d)
        }
        fn visit_str<E: de::Error>(self, _: &str) -> R<$t, E> {
            Ok($d)
        }
        fn visit_unit<E: de::Error>(self) -> R<$t, E> {
            Ok($d)
        }
        fn visit_none<E: de::Error>(self) -> R<$t, E> {
            Ok($d)
        }
    };
}
macro_rules! other_seq {
    ($t:ty, $d:expr) => {
        fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<$t, A::Error> {
            while s.next_element::<IgnoredAny>()?.is_some() {}
            Ok($d)
        }
    };
}
macro_rules! other_map {
    ($t:ty, $d:expr) => {
        fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<$t, A::Error> {
            while m.next_entry::<IgnoredAny, IgnoredAny>()?.is_some() {}
            Ok($d)
        }
    };
}

/// 对象的键：没有转义时借用原文，不分配
pub(crate) struct Key<'de>(pub Cow<'de, str>);
impl<'de> de::Deserialize<'de> for Key<'de> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Key<'de>;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("字符串键")
            }
            fn visit_borrowed_str<E: de::Error>(self, v: &'de str) -> R<Key<'de>, E> {
                Ok(Key(Cow::Borrowed(v)))
            }
            fn visit_str<E: de::Error>(self, v: &str) -> R<Key<'de>, E> {
                Ok(Key(Cow::Owned(v.to_string())))
            }
            fn visit_string<E: de::Error>(self, v: String) -> R<Key<'de>, E> {
                Ok(Key(Cow::Owned(v)))
            }
        }
        d.deserialize_str(V)
    }
}

/// 字符串值；不是字符串给 None
pub(crate) struct Text<'de>(pub Option<Cow<'de, str>>);
impl<'de> de::Deserialize<'de> for Text<'de> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Text<'de>;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("字符串")
            }
            fn visit_borrowed_str<E: de::Error>(self, v: &'de str) -> R<Text<'de>, E> {
                Ok(Text(Some(Cow::Borrowed(v))))
            }
            fn visit_str<E: de::Error>(self, v: &str) -> R<Text<'de>, E> {
                Ok(Text(Some(Cow::Owned(v.to_string()))))
            }
            fn visit_string<E: de::Error>(self, v: String) -> R<Text<'de>, E> {
                Ok(Text(Some(Cow::Owned(v))))
            }
            fn visit_bool<E: de::Error>(self, _: bool) -> R<Text<'de>, E> {
                Ok(Text(None))
            }
            fn visit_i64<E: de::Error>(self, _: i64) -> R<Text<'de>, E> {
                Ok(Text(None))
            }
            fn visit_u64<E: de::Error>(self, _: u64) -> R<Text<'de>, E> {
                Ok(Text(None))
            }
            fn visit_f64<E: de::Error>(self, _: f64) -> R<Text<'de>, E> {
                Ok(Text(None))
            }
            fn visit_unit<E: de::Error>(self) -> R<Text<'de>, E> {
                Ok(Text(None))
            }
            fn visit_none<E: de::Error>(self) -> R<Text<'de>, E> {
                Ok(Text(None))
            }
            other_seq!(Text<'de>, Text(None));
            other_map!(Text<'de>, Text(None));
        }
        d.deserialize_any(V)
    }
}

/// 取数（同 `pack::num_or`）：None = null（调用方给缺省）
pub(crate) struct Num(pub Option<f64>);
impl Num {
    /// `num(v)`：null 也是 NaN
    pub fn nan(self) -> f64 {
        self.0.unwrap_or(f64::NAN)
    }
}
impl<'de> de::Deserialize<'de> for Num {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Num;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("数")
            }
            fn visit_bool<E: de::Error>(self, v: bool) -> R<Num, E> {
                Ok(Num(Some(v as u8 as f64)))
            }
            fn visit_i64<E: de::Error>(self, v: i64) -> R<Num, E> {
                Ok(Num(Some(v as f64)))
            }
            fn visit_u64<E: de::Error>(self, v: u64) -> R<Num, E> {
                Ok(Num(Some(v as f64)))
            }
            fn visit_f64<E: de::Error>(self, v: f64) -> R<Num, E> {
                Ok(Num(Some(v)))
            }
            fn visit_unit<E: de::Error>(self) -> R<Num, E> {
                Ok(Num(None))
            }
            fn visit_none<E: de::Error>(self) -> R<Num, E> {
                Ok(Num(None))
            }
            fn visit_str<E: de::Error>(self, _: &str) -> R<Num, E> {
                Ok(Num(Some(f64::NAN)))
            }
            other_seq!(Num, Num(Some(f64::NAN)));
            fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<Num, A::Error> {
                // 内部段 JSON 写法里的非有限数：恰好一个键 $num
                let (mut n, mut val) = (0, f64::NAN);
                while let Some(k) = m.next_key::<Key>()? {
                    n += 1;
                    if k.0 == "$num" {
                        val = match m.next_value::<Text>()?.0.as_deref() {
                            Some("Infinity") => f64::INFINITY,
                            Some("-Infinity") => f64::NEG_INFINITY,
                            _ => f64::NAN,
                        };
                    } else {
                        m.next_value::<IgnoredAny>()?;
                    }
                }
                Ok(Num(Some(if n == 1 { val } else { f64::NAN })))
            }
        }
        d.deserialize_any(V)
    }
}

/// JS `String(v)`（附件键）：null → None；字符串原样；其他按 `pack::js_to_string`
pub(crate) struct JsKey<'de>(pub Option<Cow<'de, str>>);
impl<'de> de::Deserialize<'de> for JsKey<'de> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        use crate::pack::js_to_string;
        use serde_json::Value;
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = JsKey<'de>;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("附件键")
            }
            fn visit_borrowed_str<E: de::Error>(self, v: &'de str) -> R<JsKey<'de>, E> {
                Ok(JsKey(Some(Cow::Borrowed(v))))
            }
            fn visit_str<E: de::Error>(self, v: &str) -> R<JsKey<'de>, E> {
                Ok(JsKey(Some(Cow::Owned(v.to_string()))))
            }
            fn visit_string<E: de::Error>(self, v: String) -> R<JsKey<'de>, E> {
                Ok(JsKey(Some(Cow::Owned(v))))
            }
            fn visit_unit<E: de::Error>(self) -> R<JsKey<'de>, E> {
                Ok(JsKey(None))
            }
            fn visit_none<E: de::Error>(self) -> R<JsKey<'de>, E> {
                Ok(JsKey(None))
            }
            fn visit_bool<E: de::Error>(self, v: bool) -> R<JsKey<'de>, E> {
                Ok(JsKey(Some(Cow::Owned(js_to_string(&Value::Bool(v))))))
            }
            fn visit_i64<E: de::Error>(self, v: i64) -> R<JsKey<'de>, E> {
                Ok(JsKey(Some(Cow::Owned(js_to_string(&Value::from(v))))))
            }
            fn visit_u64<E: de::Error>(self, v: u64) -> R<JsKey<'de>, E> {
                Ok(JsKey(Some(Cow::Owned(js_to_string(&Value::from(v))))))
            }
            fn visit_f64<E: de::Error>(self, v: f64) -> R<JsKey<'de>, E> {
                Ok(JsKey(Some(Cow::Owned(js_to_string(&Value::from(v))))))
            }
            fn visit_seq<A: SeqAccess<'de>>(self, s: A) -> R<JsKey<'de>, A::Error> {
                let v = <Value as de::Deserialize>::deserialize(de::value::SeqAccessDeserializer::new(s))?;
                Ok(JsKey(Some(Cow::Owned(js_to_string(&v)))))
            }
            other_map!(JsKey<'de>, JsKey(Some(Cow::Borrowed("[object Object]"))));
        }
        d.deserialize_any(V)
    }
}

/// 是不是 `true`（`matches!(v, Some(Bool(true)))`）
pub(crate) struct IsTrue(pub bool);
impl<'de> de::Deserialize<'de> for IsTrue {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = IsTrue;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("布尔")
            }
            fn visit_bool<E: de::Error>(self, v: bool) -> R<IsTrue, E> {
                Ok(IsTrue(v))
            }
            fn visit_i64<E: de::Error>(self, _: i64) -> R<IsTrue, E> {
                Ok(IsTrue(false))
            }
            fn visit_u64<E: de::Error>(self, _: u64) -> R<IsTrue, E> {
                Ok(IsTrue(false))
            }
            fn visit_f64<E: de::Error>(self, _: f64) -> R<IsTrue, E> {
                Ok(IsTrue(false))
            }
            fn visit_str<E: de::Error>(self, _: &str) -> R<IsTrue, E> {
                Ok(IsTrue(false))
            }
            fn visit_unit<E: de::Error>(self) -> R<IsTrue, E> {
                Ok(IsTrue(false))
            }
            fn visit_none<E: de::Error>(self) -> R<IsTrue, E> {
                Ok(IsTrue(false))
            }
            other_seq!(IsTrue, IsTrue(false));
            other_map!(IsTrue, IsTrue(false));
        }
        d.deserialize_any(V)
    }
}

/// 曲线（关键帧的第 dims+1 个元素）：`阶跃` → 阶跃；数组 → 贝塞尔（取前 4 个数）；其他 → 线性
struct CurveVal(Curve);
impl<'de> de::Deserialize<'de> for CurveVal {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = CurveVal;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("曲线")
            }
            fn visit_bool<E: de::Error>(self, _: bool) -> R<CurveVal, E> {
                Ok(CurveVal(Curve::Linear))
            }
            fn visit_i64<E: de::Error>(self, _: i64) -> R<CurveVal, E> {
                Ok(CurveVal(Curve::Linear))
            }
            fn visit_u64<E: de::Error>(self, _: u64) -> R<CurveVal, E> {
                Ok(CurveVal(Curve::Linear))
            }
            fn visit_f64<E: de::Error>(self, _: f64) -> R<CurveVal, E> {
                Ok(CurveVal(Curve::Linear))
            }
            fn visit_unit<E: de::Error>(self) -> R<CurveVal, E> {
                Ok(CurveVal(Curve::Linear))
            }
            fn visit_none<E: de::Error>(self) -> R<CurveVal, E> {
                Ok(CurveVal(Curve::Linear))
            }
            fn visit_str<E: de::Error>(self, v: &str) -> R<CurveVal, E> {
                Ok(CurveVal(if v == "阶跃" { Curve::Step } else { Curve::Linear }))
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<CurveVal, A::Error> {
                let mut c = [f64::NAN; 4];
                for x in &mut c {
                    match s.next_element::<Num>()? {
                        Some(n) => *x = n.nan(),
                        None => break,
                    }
                }
                while s.next_element::<IgnoredAny>()?.is_some() {}
                Ok(CurveVal(Curve::Bezier(c)))
            }
            other_map!(CurveVal, CurveVal(Curve::Linear));
        }
        d.deserialize_any(V)
    }
}

// ---------------- 轨 ----------------

/// 一个关键帧 [t, v1, (v2), 曲线?] 追加进 KeyBuf；不是数组的帧按全 NaN、线性
struct KeySeed<'a> {
    buf: &'a mut KeyBuf,
    dims: usize,
}
impl<'de> DeserializeSeed<'de> for KeySeed<'_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        struct V<'a>(&'a mut KeyBuf, usize);
        impl V<'_> {
            fn push(self, k: [f64; 3], c: Curve) {
                self.0.t.push(k[0]);
                self.0.v.push(k[1]);
                if self.1 == 2 {
                    self.0.v.push(k[2]);
                }
                self.0.c.push(c);
            }
            fn nan(self) {
                self.push([f64::NAN; 3], Curve::Linear);
            }
        }
        impl<'de> Visitor<'de> for V<'_> {
            type Value = ();
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("关键帧")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
                let dims = self.1;
                let mut k = [f64::NAN; 3];
                let mut c = Curve::Linear;
                let mut done = false;
                for x in k.iter_mut().take(dims + 1) {
                    match s.next_element::<Num>()? {
                        Some(n) => *x = n.nan(),
                        None => {
                            done = true;
                            break;
                        }
                    }
                }
                if !done {
                    if let Some(cv) = s.next_element::<CurveVal>()? {
                        c = cv.0;
                        while s.next_element::<IgnoredAny>()?.is_some() {}
                    }
                }
                self.push(k, c);
                Ok(())
            }
            fn visit_bool<E: de::Error>(self, _: bool) -> R<(), E> {
                self.nan();
                Ok(())
            }
            fn visit_i64<E: de::Error>(self, _: i64) -> R<(), E> {
                self.nan();
                Ok(())
            }
            fn visit_u64<E: de::Error>(self, _: u64) -> R<(), E> {
                self.nan();
                Ok(())
            }
            fn visit_f64<E: de::Error>(self, _: f64) -> R<(), E> {
                self.nan();
                Ok(())
            }
            fn visit_str<E: de::Error>(self, _: &str) -> R<(), E> {
                self.nan();
                Ok(())
            }
            fn visit_unit<E: de::Error>(self) -> R<(), E> {
                self.nan();
                Ok(())
            }
            fn visit_none<E: de::Error>(self) -> R<(), E> {
                self.nan();
                Ok(())
            }
            fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<(), A::Error> {
                while m.next_entry::<IgnoredAny, IgnoredAny>()?.is_some() {}
                self.nan();
                Ok(())
            }
        }
        d.deserialize_any(V(self.buf, self.dims))
    }
}

/// 一条连续轨 [[t, v…, 曲线?], …] → 存进 TrackStore；不是数组 → 空轨
pub(crate) struct TrackSeed<'a> {
    pub buf: &'a mut KeyBuf,
    pub store: &'a mut TrackStore,
    pub dims: usize,
}
impl<'de> DeserializeSeed<'de> for TrackSeed<'_> {
    type Value = Track;
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<Track, D::Error> {
        struct V<'a>(&'a mut KeyBuf, usize);
        impl<'de> Visitor<'de> for V<'_> {
            type Value = ();
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("关键帧数组")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
                while s.next_element_seed(KeySeed { buf: self.0, dims: self.1 })?.is_some() {}
                Ok(())
            }
            other_types!((), ());
            other_map!((), ());
        }
        self.buf.clear();
        d.deserialize_any(V(self.buf, self.dims))?;
        Ok(self.store.push(self.buf, self.dims))
    }
}


// ---------------- 动画段 ----------------

/// 槽键表：装包时遇到新键就登记；运行时内部段只查（没有就报错）
pub(crate) enum SlotKeys<'a> {
    Fixed(&'a [Slot]),
    Intern(&'a mut [Slot]),
}
impl SlotKeys<'_> {
    fn resolve(&mut self, si: usize, key: &str) -> std::result::Result<u32, String> {
        match self {
            SlotKeys::Fixed(s) => s[si].key_index(key).ok_or_else(|| format!("附件键不在槽键表：{}/{key}", s[si].name)),
            SlotKeys::Intern(s) => Ok(crate::pack::intern(&mut s[si], key)),
        }
    }
}

/// 解析一段动画要用的上下文（装包时整包复用缓冲和存储）
pub(crate) struct AnimCtx<'a> {
    pub bone_index: &'a HashMap<String, usize>,
    pub slot_index: &'a HashMap<String, usize>,
    pub slots: SlotKeys<'a>,
    pub bones: usize,
    pub store: &'a mut TrackStore,
    pub buf: &'a mut KeyBuf,
    /// 次序表查重（同样的次序共用一份）
    pub orders: &'a mut HashMap<Box<[usize]>, Rc<[usize]>>,
    pub att_t: &'a mut Vec<f64>,
    pub att_k: &'a mut Vec<Option<u32>>,
}

/// 一段动画解析出来的部分（`Pack::parse_animation` 再补 uid、animated、存储）
#[derive(Default)]
pub(crate) struct AnimParts {
    pub ms: f64,
    pub looped: bool,
    pub bone_tracks: Vec<BoneTracks>,
    pub bone_map: Vec<u32>,
    pub slot_tracks: Vec<SlotTracks>,
    pub slot_map: Vec<u32>,
    pub order: Vec<(f64, Rc<[usize]>)>,
    pub pos: Track,
    pub events: Vec<(f64, String)>,
}

/// 读一段动画（文本或 `&Value`）
pub(crate) fn animation<'de, D: Deserializer<'de>>(cx: &mut AnimCtx<'_>, d: D) -> R<AnimParts, D::Error> {
    struct V<'c, 'a>(&'c mut AnimCtx<'a>);
    impl<'de> Visitor<'de> for V<'_, '_> {
        type Value = AnimParts;
        fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
            f.write_str("动画段必须是对象")
        }
        fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<AnimParts, A::Error> {
            let cx = self.0;
            let mut p = AnimParts { ms: f64::NAN, bone_map: vec![NONE; cx.bones], slot_map: vec![NONE; slot_count(&cx.slots)], ..Default::default() };
            while let Some(k) = m.next_key::<Key>()? {
                match &*k.0 {
                    pk::DURATION_MS => p.ms = m.next_value::<Num>()?.nan(),
                    pk::LOOP => p.looped = m.next_value::<IsTrue>()?.0,
                    pk::BONE => m.next_value_seed(Bones(cx, &mut p))?,
                    pk::SLOTS => m.next_value_seed(Slots(cx, &mut p))?,
                    pk::ORDER => m.next_value_seed(Orders(cx, &mut p))?,
                    pk::POSITION => p.pos = m.next_value_seed(TrackSeed { buf: cx.buf, store: cx.store, dims: 1 })?,
                    pk::EVENTS => m.next_value_seed(Events(&mut p))?,
                    _ => {
                        m.next_value::<IgnoredAny>()?;
                    }
                }
            }
            Ok(p)
        }
        // 不是对象：报错（同原来）
        fn visit_bool<E: de::Error>(self, _: bool) -> R<AnimParts, E> {
            Err(E::custom("动画段必须是对象"))
        }
        fn visit_i64<E: de::Error>(self, _: i64) -> R<AnimParts, E> {
            Err(E::custom("动画段必须是对象"))
        }
        fn visit_u64<E: de::Error>(self, _: u64) -> R<AnimParts, E> {
            Err(E::custom("动画段必须是对象"))
        }
        fn visit_f64<E: de::Error>(self, _: f64) -> R<AnimParts, E> {
            Err(E::custom("动画段必须是对象"))
        }
        fn visit_str<E: de::Error>(self, _: &str) -> R<AnimParts, E> {
            Err(E::custom("动画段必须是对象"))
        }
        fn visit_unit<E: de::Error>(self) -> R<AnimParts, E> {
            Err(E::custom("动画段必须是对象"))
        }
        fn visit_seq<A: SeqAccess<'de>>(self, _: A) -> R<AnimParts, A::Error> {
            Err(de::Error::custom("动画段必须是对象"))
        }
    }
    d.deserialize_any(V(cx))
}
fn slot_count(s: &SlotKeys) -> usize {
    match s {
        SlotKeys::Fixed(s) => s.len(),
        SlotKeys::Intern(s) => s.len(),
    }
}

/// "骨": {骨名: {移, 转, 缩}}；包里没有的骨跳过
struct Bones<'c, 'a, 'p>(&'c mut AnimCtx<'a>, &'p mut AnimParts);
impl<'de> DeserializeSeed<'de> for Bones<'_, '_, '_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        d.deserialize_any(self)
    }
}
struct Bone<'c, 'a>(&'c mut AnimCtx<'a>);
impl<'de> DeserializeSeed<'de> for Bone<'_, '_> {
    type Value = BoneTracks;
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<BoneTracks, D::Error> {
        d.deserialize_any(self)
    }
}

/// "插槽": {槽名: {附件, 透明, 混合}}；包里没有的槽跳过
struct Slots<'c, 'a, 'p>(&'c mut AnimCtx<'a>, &'p mut AnimParts);
impl<'de> DeserializeSeed<'de> for Slots<'_, '_, '_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        d.deserialize_any(self)
    }
}
struct SlotSeed<'c, 'a>(&'c mut AnimCtx<'a>, usize);
impl<'de> DeserializeSeed<'de> for SlotSeed<'_, '_> {
    type Value = SlotTracks;
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<SlotTracks, D::Error> {
        d.deserialize_any(self)
    }
}
/// 附件轨 [[t, 键], …]：键是 null → 不显示；其他按 String(键) 查槽键表
struct AttKeys<'c, 'a>(&'c mut AnimCtx<'a>, usize);
impl<'de> DeserializeSeed<'de> for AttKeys<'_, '_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        d.deserialize_any(self)
    }
}
/// [t, 键]
struct AttKey<'de>(f64, Option<Cow<'de, str>>);
impl<'de> de::Deserialize<'de> for AttKey<'de> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = AttKey<'de>;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("附件关键帧")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<AttKey<'de>, A::Error> {
                let Some(t) = s.next_element::<Num>()? else { return Ok(AttKey(f64::NAN, None)) };
                let k = s.next_element::<JsKey>()?.and_then(|k| k.0);
                while s.next_element::<IgnoredAny>()?.is_some() {}
                Ok(AttKey(t.nan(), k))
            }
            other_types!(AttKey<'de>, AttKey(f64::NAN, None));
            other_map!(AttKey<'de>, AttKey(f64::NAN, None));
        }
        d.deserialize_any(V)
    }
}

/// "次序": [[t, [槽名…]], …]
struct Orders<'c, 'a, 'p>(&'c mut AnimCtx<'a>, &'p mut AnimParts);
impl<'de> DeserializeSeed<'de> for Orders<'_, '_, '_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        d.deserialize_any(self)
    }
}
struct OrderKey<'c, 'a, 'v>(&'c mut AnimCtx<'a>, &'v mut Vec<usize>, &'v mut Vec<(f64, Rc<[usize]>)>);
impl<'de> DeserializeSeed<'de> for OrderKey<'_, '_, '_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        d.deserialize_any(self)
    }
}
impl OrderKey<'_, '_, '_> {
    /// 不是数组的次序帧：时刻 NaN、空次序
    fn nan(self) {
        self.2.push((f64::NAN, Rc::from(&[][..])));
    }
}
struct OrderNames<'c, 'a, 'v>(&'c mut AnimCtx<'a>, &'v mut Vec<usize>);
impl<'de> DeserializeSeed<'de> for OrderNames<'_, '_, '_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        d.deserialize_any(self)
    }
}

/// "事件": [[t, 名], …]
struct Events<'p>(&'p mut AnimParts);
impl<'de> DeserializeSeed<'de> for Events<'_> {
    type Value = ();
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
        d.deserialize_any(self)
    }
}
struct Event(f64, String);
impl<'de> de::Deserialize<'de> for Event {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Event;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str(pk::EVENTS)
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<Event, A::Error> {
                let t = s.next_element::<Num>()?.map(Num::nan).unwrap_or(f64::NAN);
                let n = s.next_element::<Text>()?.and_then(|x| x.0).map(String::from).unwrap_or_default();
                while s.next_element::<IgnoredAny>()?.is_some() {}
                Ok(Event(t, n))
            }
            other_types!(Event, Event(f64::NAN, String::new()));
            other_map!(Event, Event(f64::NAN, String::new()));
        }
        d.deserialize_any(V)
    }
}

impl<'de> Visitor<'de> for Bones<'_, '_, '_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("骨轨对象")
    }
    fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<(), A::Error> {
        let (cx, p) = (self.0, self.1);
        while let Some(k) = m.next_key::<Key>()? {
            let Some(&bi) = cx.bone_index.get(&*k.0) else {
                m.next_value::<IgnoredAny>()?;
                continue;
            };
            let tr = m.next_value_seed(Bone(cx))?;
            // 同名骨出现两次：后一个算（JSON.parse 也是），位置用前一个
            match p.bone_map[bi] {
                NONE => {
                    p.bone_map[bi] = p.bone_tracks.len() as u32;
                    p.bone_tracks.push(tr);
                }
                i => p.bone_tracks[i as usize] = tr,
            }
        }
        Ok(())
    }
    other_types!((), ());
    other_seq!((), ());
}

impl<'de> Visitor<'de> for Bone<'_, '_> {
    type Value = BoneTracks;
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("骨轨")
    }
    fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<BoneTracks, A::Error> {
        let cx = self.0;
        let mut t = BoneTracks::default();
        while let Some(k) = m.next_key::<Key>()? {
            let (slot, dims) = match &*k.0 {
                pk::TRANSLATION => (&mut t.mov, 2),
                pk::ROTATION => (&mut t.rot, 1),
                pk::SCALE => (&mut t.scl, 2),
                _ => {
                    m.next_value::<IgnoredAny>()?;
                    continue;
                }
            };
            *slot = m.next_value_seed(TrackSeed { buf: cx.buf, store: cx.store, dims })?;
        }
        Ok(t)
    }
    other_types!(BoneTracks, BoneTracks::default());
    other_seq!(BoneTracks, BoneTracks::default());
}

impl<'de> Visitor<'de> for Slots<'_, '_, '_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("槽轨对象")
    }
    fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<(), A::Error> {
        let (cx, p) = (self.0, self.1);
        while let Some(k) = m.next_key::<Key>()? {
            let Some(&si) = cx.slot_index.get(&*k.0) else {
                m.next_value::<IgnoredAny>()?;
                continue;
            };
            let tr = m.next_value_seed(SlotSeed(cx, si))?;
            match p.slot_map[si] {
                NONE => {
                    p.slot_map[si] = p.slot_tracks.len() as u32;
                    p.slot_tracks.push(tr);
                }
                i => p.slot_tracks[i as usize] = tr,
            }
        }
        Ok(())
    }
    other_types!((), ());
    other_seq!((), ());
}

impl<'de> Visitor<'de> for SlotSeed<'_, '_> {
    type Value = SlotTracks;
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("槽轨")
    }
    fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<SlotTracks, A::Error> {
        let (cx, si) = (self.0, self.1);
        let mut t = SlotTracks::default();
        while let Some(k) = m.next_key::<Key>()? {
            match &*k.0 {
                pk::ATTACHMENTS => {
                    cx.att_t.clear();
                    cx.att_k.clear();
                    m.next_value_seed(AttKeys(cx, si))?;
                    t.att = cx.store.push_att(cx.att_t, cx.att_k);
                }
                pk::OPACITY => t.opa = m.next_value_seed(TrackSeed { buf: cx.buf, store: cx.store, dims: 1 })?,
                pk::MIX => t.bln = m.next_value_seed(TrackSeed { buf: cx.buf, store: cx.store, dims: 1 })?,
                _ => {
                    m.next_value::<IgnoredAny>()?;
                }
            }
        }
        Ok(t)
    }
    other_types!(SlotTracks, SlotTracks::default());
    other_seq!(SlotTracks, SlotTracks::default());
}

impl<'de> Visitor<'de> for AttKeys<'_, '_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("附件轨")
    }
    fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
        let (cx, si) = (self.0, self.1);
        while let Some(k) = s.next_element::<AttKey>()? {
            let v = match k.1 {
                Some(key) => Some(cx.slots.resolve(si, &key).map_err(de::Error::custom)?),
                None => None,
            };
            cx.att_t.push(k.0);
            cx.att_k.push(v);
        }
        Ok(())
    }
    other_types!((), ());
    other_map!((), ());
}

impl<'de> Visitor<'de> for Orders<'_, '_, '_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str(pk::ORDER)
    }
    fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
        let (cx, p) = (self.0, self.1);
        let mut idx = vec![];
        while s.next_element_seed(OrderKey(cx, &mut idx, &mut p.order))?.is_some() {}
        Ok(())
    }
    other_types!((), ());
    other_map!((), ());
}

impl<'de> Visitor<'de> for OrderKey<'_, '_, '_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("次序关键帧")
    }
    fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
        let (cx, idx, out) = (self.0, self.1, self.2);
        idx.clear();
        let t = s.next_element::<Num>()?.map(Num::nan).unwrap_or(f64::NAN);
        s.next_element_seed(OrderNames(cx, idx))?;
        while s.next_element::<IgnoredAny>()?.is_some() {}
        let rc = match cx.orders.get(idx.as_slice()) {
            Some(r) => r.clone(),
            None => {
                let r: Rc<[usize]> = Rc::from(idx.as_slice());
                cx.orders.insert(idx.as_slice().into(), r.clone());
                r
            }
        };
        out.push((t, rc));
        Ok(())
    }
    fn visit_bool<E: de::Error>(self, _: bool) -> R<(), E> {
        Ok(self.nan())
    }
    fn visit_i64<E: de::Error>(self, _: i64) -> R<(), E> {
        Ok(self.nan())
    }
    fn visit_u64<E: de::Error>(self, _: u64) -> R<(), E> {
        Ok(self.nan())
    }
    fn visit_f64<E: de::Error>(self, _: f64) -> R<(), E> {
        Ok(self.nan())
    }
    fn visit_str<E: de::Error>(self, _: &str) -> R<(), E> {
        Ok(self.nan())
    }
    fn visit_unit<E: de::Error>(self) -> R<(), E> {
        Ok(self.nan())
    }
    fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<(), A::Error> {
        while m.next_entry::<IgnoredAny, IgnoredAny>()?.is_some() {}
        Ok(self.nan())
    }
}

impl<'de> Visitor<'de> for OrderNames<'_, '_, '_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("槽名数组")
    }
    fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
        let (cx, idx) = (self.0, self.1);
        while let Some(n) = s.next_element::<Text>()? {
            let n = n.0.unwrap_or(Cow::Borrowed(""));
            let Some(&si) = cx.slot_index.get(&*n) else { return Err(de::Error::custom(format!("次序里的插槽不存在：{n}"))) };
            idx.push(si);
        }
        Ok(())
    }
    other_types!((), ());
    other_map!((), ());
}

impl<'de> Visitor<'de> for Events<'_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str(pk::EVENTS)
    }
    fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
        while let Some(e) = s.next_element::<Event>()? {
            self.0.events.push((e.0, e.1));
        }
        Ok(())
    }
    other_types!((), ());
    other_map!((), ());
}

// ---------------- 附件里的大数组（投影件的顶点、uv、三角、蒙皮…）----------------

/// [[x, y, (z)], …] → 每个元素取前 N 个数（缺的 NaN，元素不是数组 → 全 NaN）；不是数组 → 空
pub(crate) fn vecs<'de, const N: usize, D: Deserializer<'de>>(d: D) -> R<Vec<[f64; N]>, D::Error> {
    struct V<const N: usize>;
    impl<'de, const N: usize> Visitor<'de> for V<N> {
        type Value = Vec<[f64; N]>;
        fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
            f.write_str("向量数组")
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<Vec<[f64; N]>, A::Error> {
            let mut out = Vec::with_capacity(s.size_hint().unwrap_or(0));
            while let Some(v) = s.next_element::<Vector<N>>()? {
                out.push(v.0);
            }
            Ok(out)
        }
        other_types!(Vec<[f64; N]>, vec![]);
        other_map!(Vec<[f64; N]>, vec![]);
    }
    d.deserialize_any(V::<N>)
}
/// 一个向量 [x, y, …]（同 `pack::vecn(..).unwrap_or(NaN)`）
pub(crate) struct Vector<const N: usize>(pub [f64; N]);
impl<'de, const N: usize> de::Deserialize<'de> for Vector<N> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V<const N: usize>;
        impl<'de, const N: usize> Visitor<'de> for V<N> {
            type Value = Vector<N>;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("向量")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<Vector<N>, A::Error> {
                let mut o = [f64::NAN; N];
                for x in &mut o {
                    match s.next_element::<Num>()? {
                        Some(n) => *x = n.nan(),
                        None => return Ok(Vector(o)),
                    }
                }
                while s.next_element::<IgnoredAny>()?.is_some() {}
                Ok(Vector(o))
            }
            other_types!(Vector<N>, Vector([f64::NAN; N]));
            other_map!(Vector<N>, Vector([f64::NAN; N]));
        }
        d.deserialize_any(V::<N>)
    }
}

/// [数, …] → 每个按 `num_or(x, 缺省)`；不是数组 → 空
pub(crate) fn nums<'de, D: Deserializer<'de>>(d: D, null: f64) -> R<Vec<f64>, D::Error> {
    struct V(f64);
    impl<'de> Visitor<'de> for V {
        type Value = Vec<f64>;
        fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
            f.write_str("数组")
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<Vec<f64>, A::Error> {
            let mut out = Vec::with_capacity(s.size_hint().unwrap_or(0));
            while let Some(n) = s.next_element::<Num>()? {
                out.push(n.0.unwrap_or(self.0));
            }
            Ok(out)
        }
        other_types!(Vec<f64>, vec![]);
        other_map!(Vec<f64>, vec![]);
    }
    d.deserialize_any(V(null))
}

/// 投影件蒙皮 [[[关节名, 权重], …], …] → 打平：行 i 的影响在 [start[i], start[i+1])。
/// 关节名换成 `names` 里的下标（没有的给 u16::MAX，编译时报错）；影响不是数组 → (MAX, NaN)
pub(crate) fn skin<'de, D: Deserializer<'de>>(d: D, names: &HashMap<&str, u16>) -> R<(Vec<u32>, Vec<(u16, f64)>), D::Error> {
    struct Rows<'n>(&'n HashMap<&'n str, u16>);
    impl<'de> Visitor<'de> for Rows<'_> {
        type Value = (Vec<u32>, Vec<(u16, f64)>);
        fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
            f.write_str(pk::SKIN)
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<Self::Value, A::Error> {
            let (mut start, mut out) = (vec![0u32], vec![]);
            while s.next_element_seed(Row(self.0, &mut out))?.is_some() {
                start.push(out.len() as u32);
            }
            Ok((start, out))
        }
        other_types!((Vec<u32>, Vec<(u16, f64)>), (vec![0], vec![]));
        other_map!((Vec<u32>, Vec<(u16, f64)>), (vec![0], vec![]));
    }
    struct Row<'n, 'o>(&'n HashMap<&'n str, u16>, &'o mut Vec<(u16, f64)>);
    impl<'de> DeserializeSeed<'de> for Row<'_, '_> {
        type Value = ();
        fn deserialize<D: Deserializer<'de>>(self, d: D) -> R<(), D::Error> {
            d.deserialize_any(self)
        }
    }
    impl<'de> Visitor<'de> for Row<'_, '_> {
        type Value = ();
        fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
            f.write_str("蒙皮行")
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<(), A::Error> {
            while let Some(q) = s.next_element::<Influence>()? {
                let j = q.0.and_then(|n| self.0.get(&*n).copied()).unwrap_or(u16::MAX);
                self.1.push((j, q.1));
            }
            Ok(())
        }
        other_types!((), ());
        other_map!((), ());
    }
    d.deserialize_any(Rows(names))
}
/// [关节名, 权重]
struct Influence<'de>(Option<Cow<'de, str>>, f64);
impl<'de> de::Deserialize<'de> for Influence<'de> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Influence<'de>;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("蒙皮影响")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<Influence<'de>, A::Error> {
                let Some(n) = s.next_element::<Text>()? else { return Ok(Influence(None, f64::NAN)) };
                let w = s.next_element::<Num>()?.map(Num::nan).unwrap_or(f64::NAN);
                while s.next_element::<IgnoredAny>()?.is_some() {}
                Ok(Influence(n.0, w))
            }
            other_types!(Influence<'de>, Influence(None, f64::NAN));
            other_map!(Influence<'de>, Influence(None, f64::NAN));
        }
        d.deserialize_any(V)
    }
}

// ---------------- 骨骼表 ----------------

/// 骨骼表里的一根骨（还没排拓扑序）
pub(crate) struct RawBone {
    pub name: String,
    pub parent: Option<String>,
    pub x: f64,
    pub y: f64,
    pub rot: f64,
    pub scale: [f64; 2],
}
impl Default for RawBone {
    fn default() -> Self {
        RawBone { name: String::new(), parent: None, x: 0.0, y: 0.0, rot: 0.0, scale: [1.0, 1.0] }
    }
}

/// "骨骼": [{名, 父, x, y, 转, 缩}, …]（几千根骨，不建 JSON 树）；不是数组 → 空
pub(crate) fn bones<'de, D: Deserializer<'de>>(d: D) -> R<Vec<RawBone>, D::Error> {
    struct V;
    impl<'de> Visitor<'de> for V {
        type Value = Vec<RawBone>;
        fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
            f.write_str("骨骼数组")
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut s: A) -> R<Vec<RawBone>, A::Error> {
            let mut out = Vec::with_capacity(s.size_hint().unwrap_or(0));
            while let Some(b) = s.next_element::<RawBone>()? {
                out.push(b);
            }
            Ok(out)
        }
        other_types!(Vec<RawBone>, vec![]);
        other_map!(Vec<RawBone>, vec![]);
    }
    d.deserialize_any(V)
}
impl<'de> de::Deserialize<'de> for RawBone {
    fn deserialize<D: Deserializer<'de>>(d: D) -> R<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = RawBone;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str(pk::BONE)
            }
            fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> R<RawBone, A::Error> {
                let mut b = RawBone::default();
                while let Some(k) = m.next_key::<Key>()? {
                    match &*k.0 {
                        // string(b.get("名")).unwrap_or("")
                        pk::NAME => b.name = m.next_value::<Text>()?.0.map(String::from).unwrap_or_default(),
                        // null → 无父；其他按 String(父)
                        pk::PARENT => b.parent = m.next_value::<JsKey>()?.0.map(String::from),
                        // num_or(.., 0)
                        "x" => b.x = m.next_value::<Num>()?.0.unwrap_or(0.0),
                        "y" => b.y = m.next_value::<Num>()?.0.unwrap_or(0.0),
                        pk::ROTATION => b.rot = m.next_value::<Num>()?.0.unwrap_or(0.0),
                        // null → [1, 1]；其他按 vec2
                        pk::SCALE => {
                            b.scale = match m.next_value::<Option<Vector<2>>>()? {
                                None => [1.0, 1.0],
                                Some(v) => v.0,
                            }
                        }
                        _ => {
                            m.next_value::<IgnoredAny>()?;
                        }
                    }
                }
                Ok(b)
            }
            other_types!(RawBone, RawBone::default());
            other_seq!(RawBone, RawBone::default());
        }
        d.deserialize_any(V)
    }
}

/// serde_json 的错误 → 引擎错误（去掉文本位置，和按 Value 解析时的报错一样）
pub(crate) fn de_err(e: serde_json::Error) -> crate::Error {
    let s = e.to_string();
    let s = match s.rfind(" at line ") {
        Some(i) if e.line() > 0 => s[..i].to_string(),
        _ => s,
    };
    crate::Error::new(s)
}
