//! 规范化字节流与哈希（和 Node 参考导出同一份规格，见 `compare-readme.md`）。
use crate::model::Drawable;
use crate::model::{Model, Pose};
use serde_json::Value;

pub const T_ABSENT: u8 = 0;
pub const T_NULL: u8 = 1;
pub const T_STR: u8 = 2;
pub const T_F64: u8 = 3;
pub const T_F32A: u8 = 4;
pub const T_U16A: u8 = 5;
pub const T_BOOL: u8 = 6;
pub const T_F64A: u8 = 7;
pub const T_JSON: u8 = 8;
pub const T_ERR: u8 = 9;

/// drawables 每项的字段（固定次序）
pub const DRAW_FIELDS: [&str; 19] = [
    "slot", "key", "type", "image", "opacity", "positions", "uv", "indices", "uv2", "depth", "depthRange", "shade", "backImage", "backUV",
    "surface", "occlusionIndices", "dynamic", "image2", "blend",
];

#[derive(Default)]
pub struct Canon {
    pub buf: Vec<u8>,
}
impl Canon {
    pub fn clear(&mut self) {
        self.buf.clear()
    }
    pub fn u32(&mut self, n: usize) {
        self.buf.extend_from_slice(&(n as u32).to_le_bytes());
    }
    pub fn absent(&mut self) {
        self.buf.push(T_ABSENT)
    }
    pub fn null(&mut self) {
        self.buf.push(T_NULL)
    }
    pub fn str(&mut self, s: &str) {
        self.buf.push(T_STR);
        self.u32(s.len());
        self.buf.extend_from_slice(s.as_bytes());
    }
    pub fn f64(&mut self, x: f64) {
        self.buf.push(T_F64);
        self.buf.extend_from_slice(&x.to_le_bytes());
    }
    pub fn f64a(&mut self, v: &[f64]) {
        self.buf.push(T_F64A);
        self.u32(v.len());
        for x in v {
            self.buf.extend_from_slice(&x.to_le_bytes());
        }
    }
    pub fn f32a(&mut self, v: &[f32]) {
        self.buf.push(T_F32A);
        self.u32(v.len());
        for x in v {
            self.buf.extend_from_slice(&x.to_le_bytes());
        }
    }
    pub fn u16a(&mut self, v: &[u16]) {
        self.buf.push(T_U16A);
        self.u32(v.len());
        for x in v {
            self.buf.extend_from_slice(&x.to_le_bytes());
        }
    }
    pub fn bool(&mut self, b: bool) {
        self.buf.push(T_BOOL);
        self.buf.push(b as u8);
    }
    pub fn err(&mut self, m: &str) {
        self.buf.push(T_ERR);
        self.u32(m.len());
        self.buf.extend_from_slice(m.as_bytes());
    }
    pub fn opt_str(&mut self, s: Option<&str>) {
        match s {
            Some(s) => self.str(s),
            None => self.absent(),
        }
    }
    pub fn opt_f32a(&mut self, v: Option<&[f32]>) {
        match v {
            Some(v) => self.f32a(v),
            None => self.absent(),
        }
    }
    /// JSON 值（五官配置字段用）：字符串 / 数字 / 布尔 / null / 缺；对象数组写 JSON 文本
    pub fn value(&mut self, v: Option<&Value>) {
        match v {
            None => self.absent(),
            Some(Value::Null) => self.null(),
            Some(Value::Bool(b)) => self.bool(*b),
            Some(Value::Number(n)) => self.f64(n.as_f64().unwrap_or(f64::NAN)),
            Some(Value::String(s)) => self.str(s),
            Some(v) => {
                let s = serde_json::to_string(v).unwrap_or_default();
                self.buf.push(T_JSON);
                self.u32(s.len());
                self.buf.extend_from_slice(s.as_bytes());
            }
        }
    }

    pub fn drawables(&mut self, model: &Model, ds: &[Drawable]) {
        self.u32(ds.len());
        for d in ds {
            self.str(&model.pack.slots[d.slot].name);
            self.str(model.key_name(d.slot, d.key));
            self.str(d.kind.js_name());
            self.str(&d.image);
            self.f64(d.opacity);
            self.f32a(&d.positions);
            self.f32a(&d.uv);
            self.u16a(&d.indices);
            self.opt_f32a(d.uv2.as_deref());
            self.opt_f32a(d.depth.as_deref());
            match &d.depth_range {
                Some(r) => self.f64a(r),
                None => self.absent(),
            }
            self.opt_f32a(d.shade.as_deref());
            self.opt_str(d.back_image.as_deref());
            self.opt_f32a(d.back_uv.as_deref());
            self.opt_f32a(d.surface.as_deref());
            match &d.occlusion {
                Some(o) => self.u16a(o),
                None => self.absent(),
            }
            if d.dynamic {
                self.bool(true)
            } else {
                self.absent()
            }
            self.opt_str(d.image2.as_deref());
            match d.blend {
                Some(b) => self.f64(b),
                None => self.absent(),
            }
        }
    }

    pub fn pose(&mut self, model: &Model, p: &Pose) {
        let pack = &model.pack;
        self.str(&p.name);
        self.f64(p.t);
        self.u32(pack.bones.len());
        for i in 0..pack.bones.len() {
            self.f64a(&p.world[i]);
            let l = &p.local[i];
            self.f64(l.x);
            self.f64(l.y);
            self.f64(l.rotation);
            self.f64a(&l.scale);
        }
        self.u32(pack.slots.len());
        for (i, s) in p.slots.iter().enumerate() {
            match s.attachment {
                Some(k) => self.str(model.key_name(i, k)),
                None => self.null(),
            }
            self.f64(s.opacity);
            match s.blend {
                Some(b) => self.f64(b),
                None => self.absent(),
            }
        }
        self.u32(p.order.len());
        for &o in p.order.iter() {
            self.str(&pack.slots[o].name);
        }
        self.f64(p.position);
        for k in ["expression", "blink", "mouth"] {
            self.value(p.face.get(k));
        }
        self.u32(p.missing.len());
        for m in &p.missing {
            self.str(m);
        }
        self.u32(p.fallbacks.len());
        for f in &p.fallbacks {
            self.str(&f.slot);
            self.str(&f.expression);
            self.str(&f.role);
            self.str(&f.to);
        }
    }

    /// 两路 FNV-1a 32（基数 0x811c9dc5 与 0x050c5d1f，素数 0x01000193）+ 字节长度
    pub fn hash(&self) -> String {
        let (mut a, mut b) = (0x811c9dc5u32, 0x050c5d1fu32);
        for &x in &self.buf {
            a = (a ^ x as u32).wrapping_mul(0x01000193);
            b = (b ^ x as u32).wrapping_mul(0x01000193);
        }
        format!("{a:08x}{b:08x}:{}", self.buf.len())
    }
}

/// 读一个带标签的值：返回 (标签, 负载, 下一个位置)
pub fn read_value(buf: &[u8], i: usize) -> Option<(u8, &[u8], usize)> {
    let t = *buf.get(i)?;
    let rd = |i: usize| buf.get(i..i + 4).map(|b| u32::from_le_bytes(b.try_into().unwrap()) as usize);
    let (len, hdr) = match t {
        T_ABSENT | T_NULL => (0, 1),
        T_STR | T_JSON | T_ERR => (rd(i + 1)?, 5),
        T_F64 => (8, 1),
        T_F32A => (rd(i + 1)? * 4, 5),
        T_U16A => (rd(i + 1)? * 2, 5),
        T_BOOL => (1, 1),
        T_F64A => (rd(i + 1)? * 8, 5),
        _ => return None,
    };
    Some((t, buf.get(i + hdr..i + hdr + len)?, i + hdr + len))
}
/// 读裸 u32 计数
pub fn read_count(buf: &[u8], i: usize) -> Option<(usize, usize)> {
    buf.get(i..i + 4).map(|b| (u32::from_le_bytes(b.try_into().unwrap()) as usize, i + 4))
}
