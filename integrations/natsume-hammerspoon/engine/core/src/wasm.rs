//! 给美术工具用的 WASM 接口（11-12 迁移第 3 步：JS 参考引擎退役，美术的预览页 / 检查脚本改用 Rust 编的 WASM）。
//!
//! JS 外观层 `core/wasm/appearance.js` 调这里，对外仍是 JS 引擎的同名 API（Model / Player / Runtime）。
//! 这里只做参数转换和数据打包，逻辑全在 model / play 里：Runtime 的状态切换（resetPose / playClip / seek …）都调 Runtime 的方法，
//! 不直接写它的字段（#103：原来缺的几个入口在这里另拼了一份，美术预览和桌面可能走出两套逻辑）。缺入口就加到 play/runtime.rs。
//!
//! 约定：
//! - 入参：JS 先 `nmw_in(总长)` 拿到输入区，把各段字节连着写进去，再把各段的 (指针, 长度) 传给函数
//! - 出参：结果写进输出区，`nmw_out_ptr()` / `nmw_out_len()` 读；返回值 0 = 成功，-1 = 出错（输出区是中文错误文字）
//! - 姿态 / 绘制项用下面的二进制格式（8 字节对齐，JS 直接按类型数组读），其余用 JSON
#![allow(unexpected_cfgs)]
use crate::pack_keys as pk;
use crate::geometry::{DrawFrame, DrawKind};
use crate::model::{InternalClip, Model, Pose};
use crate::pack::PackBuilder;
use crate::play::player::{PlayOptions, Player, PlayerEvent, PlayerSink, WalkOptions};
use crate::play::host::{HostEngine, Snapshot, Up};
#[cfg(nmw_js_events)]
use crate::play::host::{EngineConfig, FrameDesc, Host, StatePoses};
use crate::play::runtime::{Logical, Phase, ResetOptions, RouteItem, RtEvent, Runtime, RuntimeSink};
use crate::sampler::{Local, SlotState};
use crate::{Error, Result};
use serde_json::{json, Map, Value};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;

thread_local! {
    static IN: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
    static OUT: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
    /// 最近一次交给 JS 的姿态（JS 没动过它就直接拿来求绘制项，省掉回传）：(编号, 模型地址, 姿态)
    static LAST: RefCell<Option<(f64, usize, Pose)>> = const { RefCell::new(None) };
    static SERIAL: Cell<f64> = const { Cell::new(0.0) };
}

// ---------------- 输入 / 输出区 ----------------

/// 输入区：至少 len 字节，返回起点（下一次调用 nmw_in 前有效）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_in(len: usize) -> *mut u8 {
    IN.with(|b| {
        let mut b = b.borrow_mut();
        if b.len() < len {
            b.resize(len, 0);
        }
        b.as_mut_ptr()
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_out_ptr() -> *const u8 {
    OUT.with(|b| b.borrow().as_ptr())
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_out_len() -> u32 {
    OUT.with(|b| b.borrow().len() as u32)
}

fn put(bytes: &[u8]) {
    OUT.with(|b| {
        let mut b = b.borrow_mut();
        b.clear();
        b.extend_from_slice(bytes);
    })
}
fn put_json(v: &Value) {
    put(serde_json::to_string(v).unwrap_or_else(|_| "null".into()).as_bytes())
}
/// 结果 → 返回值：Ok 写输出区，Err 写错误文字
fn done<T>(r: Result<T>, ok: impl FnOnce(T)) -> i32 {
    match r {
        Ok(v) => {
            ok(v);
            0
        }
        Err(e) => {
            put(e.0.as_bytes());
            -1
        }
    }
}
fn bytes<'a>(p: *const u8, len: usize) -> &'a [u8] {
    if len == 0 || p.is_null() { &[] } else { unsafe { std::slice::from_raw_parts(p, len) } }
}
fn text<'a>(p: *const u8, len: usize) -> Result<&'a str> {
    std::str::from_utf8(bytes(p, len)).map_err(|_| Error::new("参数不是 UTF-8"))
}
fn json_in(p: *const u8, len: usize) -> Result<Value> {
    if len == 0 {
        return Ok(Value::Null);
    }
    serde_json::from_slice(bytes(p, len)).map_err(|e| Error::new(format!("参数 JSON 错误：{e}")))
}
/// JS 数字：数字照用；外观层把 NaN / ±Infinity 写成字符串；别的（null、字符串）当 NaN（照 JS 的 Number.isFinite 检查会拒）
fn num(v: &Value) -> f64 {
    match v {
        Value::Number(n) => n.as_f64().unwrap_or(f64::NAN),
        Value::String(s) if s == "Infinity" => f64::INFINITY,
        Value::String(s) if s == "-Infinity" => f64::NEG_INFINITY,
        _ => f64::NAN,
    }
}
/// 可选数字：没有这个键（JS 的 undefined）→ None
fn opt_num(o: &Value, k: &str) -> Option<f64> {
    o.get(k).map(num)
}
fn obj_of(v: &Value) -> Map<String, Value> {
    v.as_object().cloned().unwrap_or_default()
}
fn arg(a: &Value, i: usize) -> &Value {
    a.get(i).unwrap_or(&Value::Null)
}
fn str_arg(a: &Value, i: usize) -> String {
    match arg(a, i) {
        Value::String(s) => s.clone(),
        v => crate::pack::js_to_string(v),
    }
}

// ---------------- 内容哈希（同样内容的骨骼包共用一个模型，省内存和装包时间） ----------------

thread_local! {
    static HASH: Cell<(u64, u64)> = const { Cell::new((0x243F_6A88_85A3_08D3, 0x1319_8A2E_0370_7344)) };
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_hash_reset() {
    HASH.with(|h| h.set((0x243F_6A88_85A3_08D3, 0x1319_8A2E_0370_7344)));
}
/// 喂一块（块长也算进去）：两路 64 位乘法混合，非密码学，只用来认「同样内容」
#[unsafe(no_mangle)]
pub extern "C" fn nmw_hash_feed(p: *const u8, len: usize) {
    let b = bytes(p, len);
    HASH.with(|h| {
        let (mut a, mut c) = h.get();
        let mix = |x: u64, w: u64, k: u64| (x ^ w).wrapping_mul(k).rotate_left(29);
        a = mix(a, len as u64, 0x9E37_79B9_7F4A_7C15);
        c = mix(c, len as u64, 0xC2B2_AE3D_27D4_EB4F);
        let mut ch = b.chunks_exact(8);
        for w in &mut ch {
            let w = u64::from_le_bytes(w.try_into().unwrap());
            a = mix(a, w, 0x9E37_79B9_7F4A_7C15);
            c = mix(c, w.rotate_left(17), 0xC2B2_AE3D_27D4_EB4F);
        }
        let mut last = [0u8; 8];
        last[..ch.remainder().len()].copy_from_slice(ch.remainder());
        let w = u64::from_le_bytes(last);
        a = mix(a, w, 0x9E37_79B9_7F4A_7C15);
        c = mix(c, w.rotate_left(17), 0xC2B2_AE3D_27D4_EB4F);
        h.set((a, c));
    });
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_hash_out() {
    HASH.with(|h| {
        let (a, c) = h.get();
        put(format!("{a:016x}{c:016x}").as_bytes())
    })
}

// ---------------- 写二进制 ----------------

struct W(Vec<u8>);
impl W {
    fn pad(&mut self, n: usize) {
        while self.0.len() % n != 0 {
            self.0.push(0);
        }
    }
    fn u32(&mut self, x: u32) {
        self.0.extend_from_slice(&x.to_le_bytes());
    }
    fn f64(&mut self, x: f64) {
        self.0.extend_from_slice(&x.to_le_bytes());
    }
    /// 长度 + 数据，数据按 4 对齐开始、写完补到 8
    fn f32s(&mut self, v: &[f32]) {
        self.u32(v.len() as u32);
        for x in v {
            self.0.extend_from_slice(&x.to_le_bytes());
        }
        self.pad(8);
    }
    fn u16s(&mut self, v: &[u16]) {
        self.u32(v.len() as u32);
        for x in v {
            self.0.extend_from_slice(&x.to_le_bytes());
        }
        self.pad(8);
    }
    fn none(&mut self) {
        self.u32(u32::MAX);
        self.pad(8);
    }
    fn opt_f32s(&mut self, v: Option<&[f32]>) {
        match v {
            Some(v) => self.f32s(v),
            None => self.none(),
        }
    }
    fn opt_u16s(&mut self, v: Option<&[u16]>) {
        match v {
            Some(v) => self.u16s(v),
            None => self.none(),
        }
    }
}

// ---------------- 模型 ----------------

pub struct WModel {
    model: Rc<Model>,
    /// 内部段登记表（JS 那边一个内部段对象对应一个编号）
    clips: HashMap<u32, Rc<InternalClip>>,
    next_clip: u32,
    draw: DrawFrame,
}

/// 开始装包：骨骼包去掉「附件」「动画」两张大表后的 JSON
#[unsafe(no_mangle)]
pub extern "C" fn nmw_builder(head: *const u8, len: usize) -> *mut PackBuilder {
    let r = json_in(head, len).and_then(|v| PackBuilder::new(&obj_of(&v)));
    match r {
        Ok(b) => Box::into_raw(Box::new(b)),
        Err(e) => {
            put(e.0.as_bytes());
            std::ptr::null_mut()
        }
    }
}
/// 一个槽的附件表（JSON 文本，JS 键序）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_builder_slot(b: *mut PackBuilder, slot: *const u8, slot_len: usize, table: *const u8, len: usize) -> i32 {
    let b = unsafe { &mut *b };
    done(text(slot, slot_len).and_then(|s| b.add_attachments_json(s, text(table, len)?)), |_| put(&[]))
}
/// 一段动画（JSON 文本）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_builder_animation(b: *mut PackBuilder, name: *const u8, name_len: usize, json: *const u8, len: usize) -> i32 {
    let b = unsafe { &mut *b };
    done(text(name, name_len).and_then(|n| b.add_animation_json(n, text(json, len)?)), |_| put(&[]))
}
/// 装完：返回模型句柄（失败返回空，输出区是错误文字）。builder 在这里释放
#[unsafe(no_mangle)]
pub extern "C" fn nmw_builder_finish(b: *mut PackBuilder) -> *mut WModel {
    let b = unsafe { Box::from_raw(b) };
    match b.finish().and_then(Model::new) {
        Ok(m) => Box::into_raw(Box::new(WModel { model: Rc::new(m), clips: HashMap::new(), next_clip: 1, draw: DrawFrame::default() })),
        Err(e) => {
            put(e.0.as_bytes());
            std::ptr::null_mut()
        }
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_builder_drop(b: *mut PackBuilder) {
    if !b.is_null() {
        drop(unsafe { Box::from_raw(b) });
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_model_drop(m: *mut WModel) {
    if !m.is_null() {
        let addr = m as usize;
        LAST.with(|l| {
            if l.borrow().as_ref().is_some_and(|x| x.1 == addr) {
                *l.borrow_mut() = None;
            }
        });
        drop(unsafe { Box::from_raw(m) });
    }
}

/// 模型说明（JSON）：骨名（姿态里的次序）、槽名和槽键表、每点像素、附件静态表（种类、图名、有哪些可选数组）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_meta(m: *const WModel) -> i32 {
    let m = unsafe { &*m };
    let pack = &m.model.pack;
    let st = &m.model.geometry.statics;
    let img = |i: u32| Value::String(st.images[i as usize].to_string());
    let atts: Vec<Value> = st
        .attachments
        .iter()
        .map(|a| {
            json!([a.slot, a.key, a.kind as u32, img(a.image), a.image2.map(img), a.back_image.map(img), a.uv2.is_some(), a.back_uv.is_some(), a.occlusion.is_some(), a.has_shade, a.clipped])
        })
        .collect();
    put_json(&json!({
        "bones": pack.bones.iter().map(|b| b.name.as_str()).collect::<Vec<_>>(),
        "slots": pack.slots.iter().map(|s| json!([s.name, s.keys, st.slot_base.get(pack.slot_index[&s.name]).copied().unwrap_or(0), s.attachments.len()])).collect::<Vec<_>>(),
        "density": pack.density,
        "roles": m.model.roles.iter().map(|r| r.map(|i| crate::face::ROLES[i as usize])).collect::<Vec<_>>(),
        "attachments": atts,
    }));
    0
}

/// 一个附件的静态数组（JS 里多帧共用同一份）：uv、uv2?、backUV?、surface?、indices、occlusion?
#[unsafe(no_mangle)]
pub extern "C" fn nmw_static(m: *const WModel, k: u32) -> i32 {
    let m = unsafe { &*m };
    let Some(a) = m.model.geometry.statics.attachments.get(k as usize) else {
        put("附件编号越界".as_bytes());
        return -1;
    };
    let mut w = W(Vec::new());
    w.f32s(&a.uv);
    w.opt_f32s(a.uv2.as_deref());
    w.opt_f32s(a.back_uv.as_deref());
    w.opt_f32s(a.surface.as_deref());
    w.u16s(&a.indices);
    w.opt_u16s(a.occlusion.as_deref());
    put(&w.0);
    0
}

/// 登记内部段（JS 对象 → JSON，包内段写成 {$ref}）：返回编号（>0），出错返回 0
#[unsafe(no_mangle)]
pub extern "C" fn nmw_clip(m: *mut WModel, json: *const u8, len: usize) -> u32 {
    let m = unsafe { &mut *m };
    match json_in(json, len).and_then(|v| m.model.internal_clip_from_json(&v)) {
        Ok(c) => {
            let id = m.next_clip;
            m.next_clip += 1;
            m.clips.insert(id, Rc::new(c));
            put(&[]);
            id
        }
        Err(e) => {
            put(e.0.as_bytes());
            0
        }
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_clip_drop(m: *mut WModel, id: u32) {
    unsafe { &mut *m }.clips.remove(&id);
}
fn clip_of(m: &WModel, id: u32) -> Result<Option<Rc<InternalClip>>> {
    if id == 0 {
        return Ok(None);
    }
    m.clips.get(&id).cloned().map(Some).ok_or_else(|| Error::new("内部段已释放"))
}

/// 姿态 → 二进制（同时记成 LAST，JS 没改过就直接拿来求绘制项）
///
/// 布局：u32 骨数 nb、槽数 ns、次序长 no、尾长；f64 t、position、编号；f64 world[nb·6]、local[nb·5]（x y rotation sx sy）；
/// f64 透明度[ns]、混合[ns]；i32 附件键[ns]（-1 = null）；u8 有混合[ns]；u16 次序[no]；补到 8；尾：JSON {name, face, missing, fallbacks}
fn put_pose(model_addr: usize, model: &Model, p: Pose) {
    let id = SERIAL.with(|s| {
        s.set(s.get() + 1.0);
        s.get()
    });
    let (nb, ns, no) = (p.world.len(), p.slots.len(), p.order.len());
    let tail = serde_json::to_string(&json!({
        "name": p.name, "face": p.face, "missing": p.missing,
        "fallbacks": p.fallbacks.iter().map(|f| json!({"slot": f.slot, "expression": f.expression, "role": f.role, "to": f.to})).collect::<Vec<_>>(),
    }))
    .unwrap_or_default();
    let mut w = W(Vec::with_capacity(40 + nb * 88 + ns * 21 + no * 2 + tail.len() + 16));
    w.u32(nb as u32);
    w.u32(ns as u32);
    w.u32(no as u32);
    w.u32(tail.len() as u32);
    w.f64(p.t);
    w.f64(p.position);
    w.f64(id);
    for m in &p.world {
        for x in m {
            w.f64(*x);
        }
    }
    for l in &p.local {
        w.f64(l.x);
        w.f64(l.y);
        w.f64(l.rotation);
        w.f64(l.scale[0]);
        w.f64(l.scale[1]);
    }
    for s in &p.slots {
        w.f64(s.opacity);
    }
    for s in &p.slots {
        w.f64(s.blend.unwrap_or(0.0));
    }
    for s in &p.slots {
        w.0.extend_from_slice(&s.attachment.map(|k| k as i32).unwrap_or(-1).to_le_bytes());
    }
    for s in &p.slots {
        w.0.push(s.blend.is_some() as u8);
    }
    w.pad(2);
    for &o in p.order.iter() {
        w.0.extend_from_slice(&(o as u16).to_le_bytes());
    }
    w.pad(8);
    w.0.extend_from_slice(tail.as_bytes());
    put(&w.0);
    let _ = model;
    LAST.with(|l| *l.borrow_mut() = Some((id, model_addr, p)));
}

/// 从 JS 回传的二进制（put_pose 同一布局，尾可以空）读出求绘制项要的部分：world、槽状态、次序
fn read_pose(model: &Model, b: &[u8]) -> Result<Pose> {
    let bad = || Error::new("姿态数据损坏");
    let u = |i: usize| b.get(i..i + 4).map(|x| u32::from_le_bytes(x.try_into().unwrap()) as usize).ok_or_else(bad);
    let f = |i: usize| b.get(i..i + 8).map(|x| f64::from_le_bytes(x.try_into().unwrap())).ok_or_else(bad);
    let (nb, ns, no) = (u(0)?, u(4)?, u(8)?);
    if nb != model.pack.bones.len() || ns != model.pack.slots.len() {
        return Err(Error::new("姿态的骨 / 槽数和模型对不上"));
    }
    let tl = u(12)?;
    let mut at = 40;
    let mut world = Vec::with_capacity(nb);
    for _ in 0..nb {
        let mut m = [0.0; 6];
        for x in m.iter_mut() {
            *x = f(at)?;
            at += 8;
        }
        world.push(m);
    }
    let mut local = Vec::with_capacity(nb);
    for i in 0..nb {
        let k = at + i * 40;
        local.push(Local { x: f(k)?, y: f(k + 8)?, rotation: f(k + 16)?, scale: [f(k + 24)?, f(k + 32)?] });
    }
    at += nb * 40;
    let op = at;
    let bl = op + ns * 8;
    let ak = bl + ns * 8;
    let hb = ak + ns * 4;
    let mut slots = Vec::with_capacity(ns);
    for i in 0..ns {
        let k = b.get(ak + i * 4..ak + i * 4 + 4).map(|x| i32::from_le_bytes(x.try_into().unwrap())).ok_or_else(bad)?;
        let has = *b.get(hb + i).ok_or_else(bad)? != 0;
        slots.push(SlotState { attachment: (k >= 0).then_some(k as u32), opacity: f(op + i * 8)?, blend: if has { Some(f(bl + i * 8)?) } else { None } });
    }
    let mut oa = hb + ns;
    oa += oa % 2;
    let mut order = Vec::with_capacity(no);
    for i in 0..no {
        let o = b.get(oa + i * 2..oa + i * 2 + 2).map(|x| u16::from_le_bytes(x.try_into().unwrap()) as usize).ok_or_else(bad)?;
        if o >= ns {
            return Err(bad());
        }
        order.push(o);
    }
    // 尾：{name, face, …}（JS 改过再交回来的姿态也带上 name / face）
    let mut ta = oa + no * 2;
    ta += (8 - ta % 8) % 8;
    let tail: Value = if tl > 0 { b.get(ta..ta + tl).and_then(|x| serde_json::from_slice(x).ok()).unwrap_or(Value::Null) } else { Value::Null };
    Ok(Pose {
        name: tail.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        t: f(16)?,
        world,
        local,
        slots,
        order: Rc::from(order),
        position: f(24)?,
        face: obj_of(tail.get("face").unwrap_or(&Value::Null)),
        missing: vec![],
        fallbacks: vec![],
    })
}

/// Model.sample(name, time, face, internalClip)：face 是 JSON 对象；clip 是 nmw_clip 的编号（0 = 没有）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_sample(m: *const WModel, name: *const u8, name_len: usize, t: f64, face: *const u8, face_len: usize, clip: u32) -> i32 {
    let m = unsafe { &*m };
    let r = (|| {
        let face = obj_of(&json_in(face, face_len)?);
        let c = clip_of(m, clip)?;
        m.model.sample(text(name, name_len)?, t, &face, c.as_deref())
    })();
    done(r, |p| put_pose(m as *const _ as usize, &m.model, p))
}

/// Model.drawables(pose, only)：id 等于 LAST 的编号且 JS 没改过姿态（JS 传 id，否则传 0 并把姿态写进输入区）
///
/// 输出：u32 项数，补到 8；每项：u32 附件编号、u32 标志（1 动态），f64 透明度、混合、深度范围两端；
/// 然后数组：positions；投影件 depth、shade?；动态项 uv、uv2?、backUV?、surface?、indices、occlusion?（有没有看附件静态表）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_drawables(m: *mut WModel, id: f64, pose: *const u8, pose_len: usize, only: *const u8, only_len: usize) -> i32 {
    let m = unsafe { &mut *m };
    let addr = m as *const WModel as usize;
    let r = (|| -> Result<()> {
        let only = if only_len == 0 {
            None
        } else {
            match m.model.pack.slot_index.get(text(only, only_len)?) {
                Some(&i) => Some(i),
                None => {
                    put(&0u64.to_le_bytes());
                    return Ok(());
                }
            }
        };
        let own;
        let hit = LAST.with(|l| l.borrow().as_ref().is_some_and(|x| id > 0.0 && x.0 == id && x.1 == addr));
        let model = m.model.clone();
        let f = &mut m.draw;
        if hit {
            LAST.with(|l| {
                let l = l.borrow();
                let p = &l.as_ref().unwrap().2;
                model.geometry.build(&model.pack, &p.world, &p.slots, &p.order, only, true, f)
            })?;
        } else {
            own = read_pose(&model, bytes(pose, pose_len))?;
            model.geometry.build(&model.pack, &own.world, &own.slots, &own.order, only, true, f)?;
        }
        write_draw(&model, f);
        Ok(())
    })();
    done(r, |_| {})
}

/// DrawFrame → 输出区（照 Model::to_js 的取法，静态数组不重复写）
fn write_draw(model: &Model, f: &DrawFrame) {
    let st = &model.geometry.statics;
    let mut w = W(Vec::with_capacity(8 + f.items.len() * 48 + f.positions.len() * 4 * 2));
    w.u32(f.items.len() as u32);
    w.pad(8);
    let mut tmp = Vec::new();
    for it in &f.items {
        let sa = &st.attachments[it.attachment as usize];
        let (a, n) = (it.first_vertex as usize, it.vertex_count as usize);
        let pos = &f.positions[a * 2..(a + n) * 2];
        let dynamic = it.dynamic.is_some() || (sa.clipped && sa.kind != DrawKind::ProjectedSkin);
        w.u32(it.attachment);
        w.u32(dynamic as u32 | ((it.dynamic.is_some() as u32) << 1));
        w.f64(it.opacity);
        w.f64(it.blend);
        w.f64(it.depth_range[0]);
        w.f64(it.depth_range[1]);
        if sa.kind == DrawKind::ProjectedSkin {
            if it.dynamic.is_none() {
                let cv = sa.corner_vertex.as_ref().unwrap();
                crate::projected::expand_corners(cv, 2, pos, &mut tmp);
                w.f32s(&tmp);
                crate::projected::expand_corners(cv, 1, &f.depth[a..a + n], &mut tmp);
                w.f32s(&tmp);
                if sa.has_shade {
                    crate::projected::expand_corners(cv, 1, &f.shade[a..a + n], &mut tmp);
                    w.f32s(&tmp);
                }
            } else {
                w.f32s(pos);
                w.f32s(&f.depth[a..a + n]);
                if sa.has_shade {
                    w.f32s(&f.shade[a..a + n]);
                }
            }
        } else {
            w.f32s(pos);
        }
        if let Some(dg) = it.dynamic {
            w.f32s(&f.dyn_uv[a * 2..(a + n) * 2]);
            if sa.uv2.is_some() {
                w.f32s(&f.dyn_uv2[a * 2..(a + n) * 2]);
            }
            if sa.back_uv.is_some() {
                w.f32s(&f.dyn_back_uv[a * 2..(a + n) * 2]);
                w.f32s(&f.dyn_surface[a..a + n]);
            }
            w.u16s(&f.dyn_indices[dg.index_start as usize..(dg.index_start + dg.index_count) as usize]);
            if sa.occlusion.is_some() {
                w.u16s(&f.dyn_occlusion[dg.occlusion_start as usize..(dg.occlusion_start + dg.occlusion_count) as usize]);
            }
        }
    }
    put(&w.0);
}

// ---------------- 播放（Player / Runtime） ----------------

pub struct WSession {
    m: *mut WModel,
    rt: Option<Runtime>,
    /// 普通会话的播放器（宿主会话的 Runtime / 播放器在 host 里）
    p: Option<Player>,
    /// 宿主会话（installHost）：Rust HostEngine 拥有 Runtime / 播放器 / 挂载
    host: Option<Box<HostEngine>>,
    /// 事件队列（不带同步回调的构建用：调用返回后 JS 依次交给 options.onEvent）
    events: RefCell<Vec<Value>>,
    /// 本机时间（时·60+分），JS 每次调用前按 dateProvider 写进来
    hm: Rc<Cell<u32>>,
    /// quickLeadIn 给出的接入路线（JS 拿编号，poseAfter / leadInIdle 再交回来）
    leads: RefCell<HashMap<u32, Vec<RouteItem>>>,
    next_lead: Cell<u32>,
}

// 事件同步回调（构建时 RUSTFLAGS="--cfg nmw_js_events"，build.sh 默认开）：推进到一半发事件就调 JS 的 onEvent，
// 回调里可以再下指令（同 JS 引擎）。回调期间外层正借着 Runtime / Player，所以嵌套的调用改用回调交来的那一对（CB），
// 会话里的其他字段只按字段取（不整体借会话）。
#[cfg(nmw_js_events)]
#[link(wasm_import_module = "夏目")]
unsafe extern "C" {
    fn nmw_on_event(session: usize, ptr: *const u8, len: usize);
}
thread_local! {
    static CB: Cell<Option<(usize, *mut Runtime, *mut Player)>> = const { Cell::new(None) };
    /// 正在调 JS 宿主回调的宿主会话（回调里只许读，不许再改引擎：外层正借着它）
    static IN_HOST: Cell<usize> = const { Cell::new(0) };
}
/// 宿主会话的 HostEngine（没有 / 还没装好返回 None）
fn host_of(s: *mut WSession) -> Option<*mut HostEngine> {
    unsafe { (*std::ptr::addr_of_mut!((*s).host)).as_mut().map(|b| &mut **b as *mut HostEngine) }
}
/// 宿主回调里不许改引擎
fn no_reenter(s: *mut WSession) -> Result<()> {
    if IN_HOST.with(|c| c.get()) == s as usize {
        return Err(Error::new("宿主回调里不能再改引擎（只能读状态）"));
    }
    Ok(())
}
/// 会话的 Runtime / Player（回调里用回调交来的那一对；宿主会话用 HostEngine 里的）
unsafe fn parts<'a>(s: *mut WSession) -> Result<(Option<&'a mut Runtime>, &'a mut Player)> {
    if let Some((id, r, p)) = CB.with(|c| c.get()) {
        if id == s as usize {
            return Ok(unsafe { (r.as_mut(), &mut *p) });
        }
    }
    if let Some(h) = host_of(s) {
        return Ok(unsafe { (Some(&mut *std::ptr::addr_of_mut!((*h).rt)), &mut *std::ptr::addr_of_mut!((*h).player)) });
    }
    match unsafe { (*std::ptr::addr_of_mut!((*s).p)).as_mut() } {
        Some(p) => Ok((unsafe { (*std::ptr::addr_of_mut!((*s).rt)).as_mut() }, p)),
        None => Err(Error::new("引擎还没装好")),
    }
}
fn f_model(s: *mut WSession) -> *mut WModel {
    unsafe { *std::ptr::addr_of!((*s).m) }
}
fn f_events<'a>(s: *mut WSession) -> &'a RefCell<Vec<Value>> {
    unsafe { &*std::ptr::addr_of!((*s).events) }
}
fn f_leads<'a>(s: *mut WSession) -> &'a RefCell<HashMap<u32, Vec<RouteItem>>> {
    unsafe { &*std::ptr::addr_of!((*s).leads) }
}
fn f_next_lead<'a>(s: *mut WSession) -> &'a Cell<u32> {
    unsafe { &*std::ptr::addr_of!((*s).next_lead) }
}
fn emit(s: *mut WSession, rt: Option<&mut Runtime>, p: &mut Player, v: Value) {
    #[cfg(nmw_js_events)]
    {
        let rp = rt.map_or(std::ptr::null_mut(), |r| r as *mut Runtime);
        let prev = CB.with(|c| c.replace(Some((s as usize, rp, p as *mut Player))));
        let t = serde_json::to_string(&v).unwrap_or_default();
        unsafe { nmw_on_event(s as usize, t.as_ptr(), t.len()) };
        CB.with(|c| c.set(prev));
    }
    #[cfg(not(nmw_js_events))]
    {
        let _ = (rt, p);
        f_events(s).borrow_mut().push(v);
    }
}

/// 播放不读的大块（编排记录等）不留：每个 Runtime 省约 5 MB
fn strip_set(set: &mut Value) {
    if let Value::Object(m) = set {
        for k in crate::resource::UNUSED_SET_KEYS {
            m.shift_remove(*k);
        }
    }
}

struct Q(*mut WSession);
impl RuntimeSink for Q {
    fn on_event(&mut self, rt: &mut Runtime, p: &mut Player, e: RtEvent) {
        // 宿主会话：事件交给 Rust 宿主（同 JS 里挂载的 onEvent → engine.event）
        if let Some(h) = host_of(self.0) {
            let mut up = unsafe {
                Up {
                    host: &mut **std::ptr::addr_of_mut!((*h).host),
                    mount: &mut *std::ptr::addr_of_mut!((*h).mount),
                    st: &mut *std::ptr::addr_of_mut!((*h).state),
                    model: &*std::ptr::addr_of!((*h).model),
                }
            };
            up.on_event(rt, p, e);
            return;
        }
        let v = match e {
            RtEvent::Player(e) => e.to_json(),
            RtEvent::Cancel(c) => c.to_json(),
        };
        emit(self.0, Some(rt), p, v);
    }
}
impl PlayerSink for Q {
    fn on_event(&mut self, p: &mut Player, e: PlayerEvent) {
        emit(self.0, None, p, e.to_json());
    }
}
/// 有 Runtime 时播放器事件先交给 Runtime::event（接路线、跑等待意图），再记给 JS
struct Fwd<'a> {
    rt: &'a mut Runtime,
    up: Q,
}
impl PlayerSink for Fwd<'_> {
    fn on_event(&mut self, p: &mut Player, e: PlayerEvent) {
        self.rt.event(p, e, &mut self.up);
    }
}

/// new Runtime(model, set, options) / new Player(model, options)：set 为 null 时只有播放器。
/// opts：{initial, expressionBehavior, walkCancel:{maxDuration, maxRate}}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_session(m: *mut WModel, set: *const u8, set_len: usize, opts: *const u8, opts_len: usize) -> *mut WSession {
    let wm = unsafe { &*m };
    let r = (|| -> Result<WSession> {
        let mut set = json_in(set, set_len)?;
        strip_set(&mut set);
        let o = json_in(opts, opts_len)?;
        let hm = Rc::new(Cell::new(0u32));
        let h2 = hm.clone();
        let lt: Rc<dyn Fn() -> (u32, u32)> = Rc::new(move || (h2.get() / 60, h2.get() % 60));
        if set.is_null() {
            let behavior = o.get("expressionBehavior").cloned().unwrap_or(Value::Null);
            let p = Player::new(wm.model.clone(), o.get("initial").and_then(|v| v.as_str()), behavior)?;
            return Ok(WSession { m, rt: None, p: Some(p), host: None, events: RefCell::new(vec![]), hm, leads: RefCell::new(HashMap::new()), next_lead: Cell::new(1) });
        }
        let (mut rt, p) = Runtime::new(wm.model.clone(), set, lt)?;
        if let Some(w) = o.get("walkCancel") {
            rt.set_walk_cancel_budget(opt_num(w, "maxDuration"), opt_num(w, "maxRate"));
        }
        Ok(WSession { m, rt: Some(rt), p: Some(p), host: None, events: RefCell::new(vec![]), hm, leads: RefCell::new(HashMap::new()), next_lead: Cell::new(1) })
    })();
    match r {
        Ok(s) => Box::into_raw(Box::new(s)),
        Err(e) => {
            put(e.0.as_bytes());
            std::ptr::null_mut()
        }
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_session_drop(s: *mut WSession) {
    if !s.is_null() {
        drop(unsafe { Box::from_raw(s) });
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_set_hm(s: *mut WSession, hm: u32) {
    unsafe { &*s }.hm.set(hm);
}
/// 取走事件（JSON 数组）；返回条数
#[unsafe(no_mangle)]
pub extern "C" fn nmw_events(s: *mut WSession) -> u32 {
    let list = std::mem::take(&mut *f_events(s).borrow_mut());
    let n = list.len();
    if n > 0 {
        put_json(&Value::Array(list));
    }
    n as u32
}
/// 播放器世界位置（frame 后补 worldPosition 用）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_world(s: *mut WSession) -> f64 {
    unsafe { parts(s) }.map_or(f64::NAN, |x| x.1.world_position())
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_event_count(s: *mut WSession) -> u32 {
    f_events(s).borrow().len() as u32
}

/// 当前姿态：which 0 = Runtime.frame()（含参数覆盖），1 = Player.frame()
#[unsafe(no_mangle)]
pub extern "C" fn nmw_frame(s: *mut WSession, which: u32) -> i32 {
    let m = f_model(s);
    let r = unsafe { parts(s) }.and_then(|(rt, p)| frame_of(rt.as_deref(), p, which));
    done(r, |pose| put_pose(m as usize, unsafe { &(*m).model }, pose))
}
/// advance(ms) + 当前姿态（每帧走这条，不经 JSON）。which 同 nmw_frame；有 Runtime 时推进总是经 Runtime（同 JS）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_advance(s: *mut WSession, ms: f64, which: u32) -> i32 {
    let m = f_model(s);
    let r = no_reenter(s).and_then(|_| unsafe { parts(s) }).and_then(|(rt, p)| match rt {
        Some(rt) => rt.advance(p, ms, &mut Q(s)).and_then(|_| frame_of(Some(rt), p, which)),
        None => p.advance_state(ms, &mut Q(s)).and_then(|_| frame_of(None, p, which)),
    });
    host_microtasks(s);
    done(r, |pose| put_pose(m as usize, unsafe { &(*m).model }, pose))
}
fn frame_of(rt: Option<&Runtime>, p: &Player, which: u32) -> Result<Pose> {
    match (rt, which) {
        (Some(rt), 0) => rt.frame(p),
        _ => player_frame(p),
    }
}
fn player_frame(p: &Player) -> Result<Pose> {
    let t = crate::jsmath::min(p.state.t, p.animation().ms);
    p.model.sample(&p.state.name, t, &p.face_at(p.face_elapsed), p.state.internal.as_deref())
}
fn player_status(p: &Player) -> Result<Map<String, Value>> {
    let pose = player_frame(p)?;
    let w = p.world_position();
    let mut m = Map::new();
    m.insert("segment".into(), json!(pose.name));
    m.insert("time".into(), json!(pose.t));
    m.insert("playing".into(), json!(p.running));
    m.insert("worldPosition".into(), json!(w));
    m.insert("worldPoints".into(), json!(w / p.model.pack.density));
    m.insert("walk".into(), json!(p.sequence.is_some()));
    m.insert("missing".into(), json!(pose.missing));
    Ok(m)
}
fn params_json(rt: &Runtime) -> Value {
    json!({"电子钟": rt.params.clock, "电量": rt.params.battery})
}
fn cancel_json(c: &crate::play::runtime::CancelRec) -> Value {
    let mut v = c.to_json();
    if let Value::Object(m) = &mut v {
        m.shift_remove("type");
    }
    v
}
fn status(rt: Option<&Runtime>, p: &Player) -> Result<Value> {
    let mut m = player_status(p)?;
    if let Some(rt) = rt {
        m.insert("logical".into(), json!(rt.logical()));
        m.insert("phase".into(), json!(rt.phase()));
        m.insert("pose".into(), json!(rt.pose_name()));
        m.insert("pending".into(), json!(rt.has_pending()));
        m.insert("route".into(), json!(rt.route().iter().map(|x| x.clip.as_str()).collect::<Vec<_>>()));
        m.insert("parameters".into(), params_json(rt));
        m.insert("constraints".into(), rt.constraints(p));
        if let Some(c) = &rt.last_cancel {
            m.insert("cancelResult".into(), cancel_json(c));
        }
    }
    Ok(Value::Object(m))
}

fn clip_brief(c: &InternalClip) -> Value {
    let mut m = Map::new();
    m.insert(pk::DURATION_MS.into(), json!(c.anim.ms));
    if !c.anim.events.is_empty() {
        m.insert(pk::EVENTS.into(), json!(c.anim.events.iter().map(|(t, e)| json!([t, e])).collect::<Vec<_>>()));
    }
    if let Some(x) = c.max_rate {
        m.insert(pk::MAX_RATE.into(), json!(x));
    }
    if let Some(x) = &c.run_constraints {
        m.insert(pk::CONSTRAINTS.into(), x.clone());
    }
    if let Some(x) = &c.inherit_expression {
        m.insert(pk::INHERIT_EXPRESSION.into(), json!(x));
    }
    Value::Object(m)
}

/// 内部状态快照（JS 外观层的只读属性：player.state / sequence / running …，runtime.phase / route / pending …）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_state(s: *mut WSession) -> i32 {
    let wm = unsafe { &*f_model(s) };
    let (rt, p) = match unsafe { parts(s) } {
        Ok(x) => x,
        Err(e) => {
            put(e.0.as_bytes());
            return -1;
        }
    };
    let (rt, p) = (rt.as_deref(), &*p);
    let st = &p.state;
    // 内部段：登记过的给编号（JS 还回同一个对象），否则给个简表
    let internal = st.internal.as_ref().map(|c| match wm.clips.iter().find(|(_, x)| Rc::ptr_eq(x, c)) {
        Some((id, _)) => json!({"id": id}),
        None => json!({"brief": clip_brief(c), "ptr": Rc::as_ptr(c) as usize}),
    });
    let seq = p.sequence.as_ref().map(|q| {
        json!({"kind": "walk", "prefix": q.prefix, "sign": q.sign, "turn": q.turn, "entries": q.entries, "until": q.until, "target": q.target,
               "elapsed": q.elapsed, "pending": q.pending.is_some(), "returning": q.returning, "returnAfter": q.return_after,
               "stopPlan": q.stop_plan.as_ref().map(|x| x.to_json())})
    });
    let mut v = json!({
        "p": {
            "state": {"name": st.name, "t": st.t, "loop": st.looped, "rate": st.rate, "emitted": st.emitted, "completed": st.completed, "serial": st.serial, "internal": internal},
            "base": p.base, "running": p.running, "sequence": seq, "stopRequested": p.stop_requested, "faceElapsed": p.face_elapsed, "face": p.face,
        }
    });
    if let Some(rt) = rt {
        v["rt"] = json!({
            "phase": rt.phase(), "logical": rt.logical(), "poseName": rt.pose_name(),
            "pending": rt.pending_id(),
            "pendingOwner": rt.pending_owner().map(|(k, id)| json!({"type": k, "id": id})),
            "route": rt.route().iter().map(|x| json!({"clip": x.clip, "loop": x.looped, "phase": x.phase, "logical": x.logical, "rate": x.rate, "internal": x.internal.as_ref().map(|c| clip_brief(c))})).collect::<Vec<_>>(),
            "intent": rt.intent().map(|i| json!({"type": i.kind, "name": i.name, "serial": rt.intent_serial()})),
            "activeCancel": rt.active_cancel.as_ref().map(cancel_json),
            "lastCancel": rt.last_cancel.as_ref().map(cancel_json),
            "cancelSerial": rt.cancel_serial,
            "parameters": params_json(rt),
            "error": rt.last_error,
        });
    }
    put_json(&v);
    0
}

fn walk_options(o: &Value) -> WalkOptions {
    WalkOptions {
        direction: o.get("direction").map(|v| v.as_str().map(String::from).unwrap_or_else(|| crate::pack::js_to_string(v))),
        duration: opt_num(o, "duration"),
        distance: opt_num(o, "distance"),
        base: opt_num(o, "base"),
        rate: opt_num(o, "rate"),
        turn: o.get("turn").map(|v| v != &Value::Bool(false)),
    }
}
/// JS 给的阶段名（中文，同 Phase::as_str）→ 阶段；不认识的报错
fn phase_of(s: &str) -> Result<Phase> {
    Phase::parse(s).ok_or_else(|| Error::new(format!("未知阶段：{s}")))
}

fn play_options(o: &Value) -> PlayOptions {
    PlayOptions {
        time: opt_num(o, "time"),
        rate: opt_num(o, "rate"),
        base: o.get("base").filter(|v| !v.is_null()).map(num),
        keep_world: crate::face::truthy(o.get("keepWorld")),
        looped: o.get("loop").filter(|v| !v.is_null()).map(|v| crate::face::truthy(Some(v))),
        paused: o.get("paused") == Some(&Value::Bool(true)),
    }
}

/// 通用调用：method 见下面的 match，args 是 JSON 数组；输出区是 JSON 返回值
#[unsafe(no_mangle)]
pub extern "C" fn nmw_call(s: *mut WSession, method: *const u8, method_len: usize, args: *const u8, args_len: usize) -> i32 {
    let r = (|| -> Result<Value> {
        let method = text(method, method_len)?;
        let a = json_in(args, args_len)?;
        call(s, method, &a)
    })();
    done(r, |v| put_json(&v))
}

fn need_rt<'a>(rt: &'a mut Option<&mut Runtime>) -> Result<&'a mut Runtime> {
    rt.as_deref_mut().ok_or_else(|| Error::new("此播放器没有动作集"))
}

/// 只读的调用（宿主回调里也能用）
const READ_CALLS: [&str; 9] = ["status", "p.status", "constraints", "overrides", "overridesFor", "anchors",
    "p.worldPosition", "p.faceAt", "p.exportInternalClip"];

fn call(s: *mut WSession, method: &str, a: &Value) -> Result<Value> {
    if !READ_CALLS.contains(&method) {
        no_reenter(s)?;
    }
    let r = call_in(s, method, a);
    if !READ_CALLS.contains(&method) {
        host_microtasks(s);
    }
    r
}
/// 宿主会话：外面直接调了 Runtime / 播放器后跑完排着的微任务（同 JS 的 Promise 回合）
fn host_microtasks(s: *mut WSession) {
    if IN_HOST.with(|c| c.get()) == s as usize {
        return;
    }
    if let Some(h) = host_of(s) {
        unsafe { (*h).eng().run_microtasks() };
    }
}

fn call_in(s: *mut WSession, method: &str, a: &Value) -> Result<Value> {
    let wm = unsafe { &*f_model(s) };
    let (mut rt, p) = unsafe { parts(s) }?;
    if method == "status" {
        return status(rt.as_deref(), p);
    }
    let (leads, next_lead) = (f_leads(s), f_next_lead(s));
    let ok = || Ok(Value::Null);
    match method {
        "p.exportInternalClip" => Ok(p.state.internal.as_deref()
            .map(|clip| p.model.export_internal_clip(clip)).unwrap_or(Value::Null)),
        // ---- Runtime ----
        "action" | "pose" => {
            let r = need_rt(&mut rt)?;
            let o = arg(a, 1);
            let (name, rate, prep) = (str_arg(a, 0), opt_num(o, "rate"), opt_num(o, "prepRate"));
            if method == "action" {
                r.action_prep(p, &name, rate, prep, &mut Q(s))?;
            } else {
                r.pose_prep(p, &name, rate, prep, &mut Q(s))?;
            }
            ok()
        }
        "walk" => need_rt(&mut rt)?.walk(p, &walk_options(arg(a, 0)), &mut Q(s)),
        "stop" => need_rt(&mut rt)?.stop(p, &mut Q(s)).map(|_| Value::Null),
        "resetPose" => {
            let name = if arg(a, 0).is_null() { "候命".to_string() } else { str_arg(a, 0) };
            let o = arg(a, 1);
            let rate = match o.get("rate") {
                None | Some(Value::Null) => 1.0,
                Some(v) => num(v),
            };
            let opts = ResetOptions { paused: o.get("paused") == Some(&Value::Bool(true)), keep_world: crate::face::truthy(o.get("keepWorld")), rate };
            need_rt(&mut rt)?.reset_pose(p, &name, opts, &mut Q(s)).map(|_| Value::Null)
        }
        "playClip" => need_rt(&mut rt)?.play_clip(p, &str_arg(a, 0), play_options(arg(a, 1)), &mut Q(s)).map(|_| Value::Null),
        "seek" => need_rt(&mut rt)?.seek(p, num(arg(a, 0)), &mut Q(s)).map(|_| Value::Null),
        "blendPose" => need_rt(&mut rt)?.blend_pose(p, &str_arg(a, 0), num(arg(a, 1)), &mut Q(s)).map(Value::Bool),
        "quickLeadIn" => {
            let r = need_rt(&mut rt)?;
            let (phase, logical) = (phase_of(&str_arg(a, 2))?, Logical::parse(&str_arg(a, 3)));
            match r.quick_lead_in(p, num(arg(a, 0)), num(arg(a, 1)), phase, &logical) {
                Some(v) => {
                    let id = next_lead.get();
                    next_lead.set(id + 1);
                    leads.borrow_mut().insert(id, v);
                    Ok(json!(id))
                }
                None => Ok(Value::Null),
            }
        }
        "leadInIdle" => {
            let r = need_rt(&mut rt)?;
            let v = leads.borrow_mut().remove(&(num(arg(a, 0)) as u32)).ok_or_else(|| Error::new("接入路线已用过或不存在"))?;
            r.lead_in_idle(p, v, &mut Q(s));
            ok()
        }
        "poseAfter" => {
            let r = need_rt(&mut rt)?;
            let v = leads.borrow_mut().remove(&(num(arg(a, 1)) as u32)).ok_or_else(|| Error::new("接入路线已用过或不存在"))?;
            r.pose_after(p, &str_arg(a, 0), v, opt_num(arg(a, 2), "rate"), &mut Q(s))?;
            ok()
        }
        "setSet" => {
            // JS 那边改了动作集对象（JS 引擎是按引用读的）：换目录，表情行为一起换
            let r = need_rt(&mut rt)?;
            let mut set = arg(a, 0).clone();
            strip_set(&mut set);
            p.expression_behavior = set.get(pk::EXPRESSION_BEHAVIOR).cloned().unwrap_or(Value::Null);
            r.catalog = crate::play::catalog::Catalog::new(set);
            ok()
        }
        "start" => {
            // runtime.start(route)：JS 自己拼的路线（内部段先登记成编号）
            let r = need_rt(&mut rt)?;
            let mut route = vec![];
            for q in arg(a, 0).as_array().cloned().unwrap_or_default() {
                let internal = match q.get("internal") {
                    Some(v) if !v.is_null() => Some(clip_of(wm, num(v) as u32)?.ok_or_else(|| Error::new("非法内部接续"))?),
                    _ => None,
                };
                let s = |k: &str| q.get(k).and_then(|v| v.as_str()).map(String::from);
                route.push(RouteItem {
                    clip: s("clip").unwrap_or_default(),
                    internal,
                    looped: q.get("loop").filter(|v| !v.is_null()).map(|v| crate::face::truthy(Some(v))),
                    phase: s("phase").map(|x| phase_of(&x)).transpose()?,
                    logical: s("logical").map(|x| Logical::parse(&x)),
                    rate: q.get("rate").filter(|v| !v.is_null()).map(num),
                });
            }
            r.start(p, route, &mut Q(s));
            ok()
        }
        "supersedeCancel" => {
            need_rt(&mut rt)?.supersede_cancel(p, &mut Q(s));
            ok()
        }
        "reverseToIdle" => need_rt(&mut rt)?.reverse_to_idle(p, &mut Q(s)).map(|_| Value::Null),
        "cancel" => need_rt(&mut rt)?.cancel(p, num(arg(a, 0)), &mut Q(s)),
        "setParameters" => {
            let o = arg(a, 0);
            if !o.is_object() {
                return Err(Error::new("参数须为对象"));
            }
            need_rt(&mut rt)?.set_parameters(&obj_of(o)).map(|_| Value::Null)
        }
        "overrides" => Ok(Value::Object(need_rt(&mut rt)?.overrides(p))),
        "overridesFor" => Ok(Value::Object(need_rt(&mut rt)?.overrides_for(&str_arg(a, 0)))),
        "constraints" => Ok(need_rt(&mut rt)?.constraints(p)),
        "anchors" => need_rt(&mut rt)?.anchors(p).map(Value::Object),
        // ---- Player ----
        "p.status" => player_status(p).map(Value::Object),
        "p.play" => p.play(&str_arg(a, 0), play_options(arg(a, 1))).map(|_| Value::Null),
        "p.playInternal" => {
            let c = clip_of(wm, num(arg(a, 1)) as u32)?.ok_or_else(|| Error::new("非法内部接续"))?;
            p.play_internal(&str_arg(a, 0), c).map(|_| Value::Null)
        }
        "p.pause" => {
            p.pause();
            ok()
        }
        "p.resume" => {
            p.resume();
            ok()
        }
        "p.setRunning" => {
            p.running = crate::face::truthy(Some(arg(a, 0)));
            ok()
        }
        "p.seek" => p.seek(num(arg(a, 0))).map(|_| Value::Null),
        "p.setFace" => {
            // JS 里 {...face, mouth: undefined} 等于去掉这个键：外观层把 undefined 写成 {"$删": true}
            let o = obj_of(arg(a, 0));
            let (del, keep): (Vec<_>, Vec<_>) = o.into_iter().partition(|(_, v)| v.get("$删").is_some());
            p.set_face(&keep.into_iter().collect());
            for (k, _) in del {
                p.face.shift_remove(&k);
            }
            ok()
        }
        "p.setRate" => p.set_rate(num(arg(a, 0))).map(|_| Value::Null),
        "p.switchSegment" => {
            let t = match arg(a, 1) {
                Value::Null => 0.0,
                v => num(v),
            };
            p.switch_segment(&str_arg(a, 0), t).map(|_| Value::Null)
        }
        "p.startWalk" => {
            let o = walk_options(arg(a, 0));
            match rt {
                Some(r) => p.start_walk(&o, &mut Fwd { rt: r, up: Q(s) }),
                None => p.start_walk(&o, &mut Q(s)),
            }
        }
        "p.stopWalk" => {
            let o = arg(a, 0);
            p.stop_walk(o.get("reverseEntry") == Some(&Value::Bool(true)), opt_num(o, "maxDuration"), opt_num(o, "maxRate")).map(|_| Value::Null)
        }
        "p.advanceState" => {
            let ms = num(arg(a, 0));
            match rt {
                Some(r) => r.advance(p, ms, &mut Q(s)),
                None => p.advance_state(ms, &mut Q(s)),
            }
            .map(|_| Value::Null)
        }
        "p.setFaceElapsed" => {
            p.face_elapsed = num(arg(a, 0));
            ok()
        }
        "p.setBase" => {
            p.base = num(arg(a, 0));
            ok()
        }
        "p.worldPosition" => Ok(json!(p.world_position())),
        "p.faceAt" => {
            // faceAt(animation, time, elapsed, internal)：animation 是包内段（传名）或内部段（传编号）
            let t = num(arg(a, 2));
            let el = match arg(a, 3) {
                Value::Null => p.face_elapsed,
                v => num(v),
            };
            let c = clip_of(wm, num(arg(a, 1)) as u32)?;
            let face = match &c {
                Some(c) => p.face_at_clip(&c.anim, Some(c), t, el),
                None => {
                    let name = str_arg(a, 0);
                    let an = wm.model.pack.animation(&name).ok_or_else(|| Error::new(format!("动作段不存在：{name}")))?;
                    p.face_at_clip(an, None, t, el)
                }
            };
            Ok(Value::Object(face))
        }
        _ => Err(Error::new(format!("WASM 外观层不认识的调用：{method}"))),
    }
}


// ---------------- 宿主（installHost / HostEngine：宿主接口 1） ----------------
//
// Rust HostEngine（play/host.rs）接进来，JS 只做宿主适配（appearance.js 的 HostEngine）：宿主对象的方法、环境（时钟、随机数）、
// 画面（挂载在页面里时用 WebGLRenderer 画；外部渲染时照旧发 native 帧描述）都经导入函数 nmw_host_cb 回到 JS。
// 回调期间引擎正借着自己，回调里只能读（status / frame / state …），不能再下指令（no_reenter）。

thread_local! {
    /// JS 宿主回调的返回 JSON 写在这里（nmw_host_buf）
    static HOSTBUF: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}
#[unsafe(no_mangle)]
pub extern "C" fn nmw_host_buf(len: usize) -> *mut u8 {
    HOSTBUF.with(|b| {
        let mut b = b.borrow_mut();
        if b.len() < len {
            b.resize(len, 0);
        }
        b.as_mut_ptr()
    })
}

#[cfg(nmw_js_events)]
#[link(wasm_import_module = "夏目")]
unsafe extern "C" {
    /// 宿主回调：op 见 WasmHost；参数是 JSON；返回数（取数的回调）或写进 HOSTBUF 的 JSON 长度（取 JSON 的回调）
    fn nmw_host_cb(session: usize, op: u32, ptr: *const u8, len: usize) -> f64;
}

#[cfg(nmw_js_events)]
struct WasmHost {
    s: usize,
    wm: usize,
    model: Rc<Model>,
    external_clips: Option<std::collections::HashSet<String>>,
}
#[cfg(nmw_js_events)]
impl WasmHost {
    fn cb(&self, op: u32, arg: &Value) -> f64 {
        let t = serde_json::to_string(arg).unwrap_or_default();
        let prev = IN_HOST.with(|c| c.replace(self.s));
        let r = unsafe { nmw_host_cb(self.s, op, t.as_ptr(), t.len()) };
        IN_HOST.with(|c| c.set(prev));
        r
    }
    fn cb_json(&self, op: u32) -> Value {
        let n = self.cb(op, &Value::Null);
        if !(n > 0.0) {
            return Value::Null;
        }
        HOSTBUF.with(|b| serde_json::from_slice(&b.borrow()[..n as usize]).unwrap_or(Value::Null))
    }
}
#[cfg(nmw_js_events)]
impl Host for WasmHost {
    fn send(&mut self, msg: Value) {
        self.cb(0, &msg);
    }
    fn place_window(&mut self, x: f64) {
        self.cb(1, &json!(x));
    }
    fn window_x(&self) -> f64 {
        self.cb(2, &Value::Null)
    }
    fn place_person(&mut self, at: f64) {
        self.cb(3, &json!(at));
    }
    fn root_x(&self) -> f64 {
        self.cb(4, &Value::Null)
    }
    fn foot_root(&self) -> (f64, f64) {
        let v = self.cb_json(5);
        (v.get("x").map(num).unwrap_or(f64::NAN), v.get("y").map(num).unwrap_or(f64::NAN))
    }
    fn frame_size(&self) -> (Option<f64>, Option<f64>) {
        let v = self.cb_json(6);
        let g = |i: usize| v.get(i).filter(|x| x.is_number()).map(num);
        (g(0), g(1))
    }
    fn snapshot(&self) -> Snapshot {
        Snapshot::from_json(&obj_of(&self.cb_json(7)))
    }
    fn state_poses(&self, state: &str) -> StatePoses {
        StatePoses::from_json(&self.cb_json(8), state)
    }
    fn reduced_motion(&self) -> bool {
        self.cb(9, &Value::Null) != 0.0
    }
    fn breath_off(&mut self) {
        self.cb(10, &Value::Null);
    }
    fn zoom(&self) -> f64 {
        self.cb(11, &Value::Null)
    }
    fn display_dpr(&self) -> f64 {
        self.cb(12, &Value::Null)
    }
    fn now(&mut self) -> f64 {
        self.cb(13, &Value::Null)
    }
    fn random(&mut self) -> f64 {
        self.cb(14, &Value::Null)
    }
    fn clock(&mut self) -> f64 {
        self.cb(15, &Value::Null)
    }
    fn sit_pin_begin(&mut self) {
        self.cb(16, &Value::Null);
    }
    fn sit_pin_update(&mut self) {
        self.cb(17, &Value::Null);
    }
    fn sit_pin_end(&mut self) {
        self.cb(18, &Value::Null);
    }
    /// 画面变了：先把这一帧的姿态写进输出区（JS 直接拿去画，不用再回来要），再交帧描述
    fn on_frame(&mut self, d: &FrameDesc) {
        let mut v = d.to_json();
        if let Some(sent) = &mut self.external_clips {
            if let Some((id, clip)) = &d.clip {
                if sent.insert(id.clone()) {
                    v["clipData"] = self.model.export_internal_clip(clip);
                }
            }
        } else if let Ok(pose) = self.model.sample(&d.name, d.t, &d.face, d.clip.as_ref().map(|c| &*c.1)) {
            put_pose(self.wm, &self.model, pose);
            v["pose"] = json!(true);
        }
        self.cb(19, &v);
    }
    fn on_event(&mut self, e: &Value) {
        self.cb(20, e);
    }
}

/// installHost：cfg = {set, enabled, feedback, holdFrameMs?}。装好（Rust install 里已经报过 engine ready）返回会话
#[unsafe(no_mangle)]
pub extern "C" fn nmw_host_new(m: *mut WModel, cfg: *const u8, cfg_len: usize) -> *mut WSession {
    #[cfg(not(nmw_js_events))]
    {
        let _ = (m, cfg, cfg_len);
        put("这份 WASM 不带宿主回调（要用 build.sh 编的）".as_bytes());
        std::ptr::null_mut()
    }
    #[cfg(nmw_js_events)]
    {
        let wm = unsafe { &*m };
        let r = (|| -> Result<*mut WSession> {
            let c = json_in(cfg, cfg_len)?;
            let mut set = c.get("set").cloned().unwrap_or(Value::Null);
            strip_set(&mut set);
            let hm = Rc::new(Cell::new(0u32));
            let h2 = hm.clone();
            let lt: Rc<dyn Fn() -> (u32, u32)> = Rc::new(move || (h2.get() / 60, h2.get() % 60));
            let s = Box::into_raw(Box::new(WSession { m, rt: None, p: None, host: None, events: RefCell::new(vec![]), hm, leads: RefCell::new(HashMap::new()), next_lead: Cell::new(1) }));
            let host = WasmHost {
                s: s as usize, wm: m as usize, model: wm.model.clone(),
                external_clips: (c.get("external").and_then(Value::as_bool) == Some(true)).then(Default::default),
            };
            let ec = EngineConfig {
                model: wm.model.clone(),
                action_set: set,
                enabled: c.get("enabled").cloned().unwrap_or(Value::Null),
                feedback: c.get("feedback").cloned().unwrap_or(Value::Null),
                local_time: lt,
            };
            match HostEngine::install(Box::new(host), ec) {
                Ok(mut e) => {
                    if let Some(x) = c.get("holdFrameMs").filter(|v| v.is_number()) {
                        e.mount.hold_frame_ms = num(x);
                    }
                    unsafe { (*s).host = Some(Box::new(e)) };
                    Ok(s)
                }
                Err(e) => {
                    drop(unsafe { Box::from_raw(s) });
                    Err(e)
                }
            }
        })();
        match r {
            Ok(s) => s,
            Err(e) => {
                put(e.0.as_bytes());
                std::ptr::null_mut()
            }
        }
    }
}

fn need_host(s: *mut WSession) -> Result<*mut HostEngine> {
    no_reenter(s)?;
    host_of(s).ok_or_else(|| Error::new("不是宿主会话"))
}

/// 宿主指令（接口第 4 节）：name + JSON 对象参数；输出区是返回值 JSON
#[unsafe(no_mangle)]
pub extern "C" fn nmw_host_cmd(s: *mut WSession, name: *const u8, name_len: usize, arg: *const u8, arg_len: usize) -> i32 {
    let r = (|| -> Result<Value> {
        let h = need_host(s)?;
        let name = text(name, name_len)?;
        let a = obj_of(&json_in(arg, arg_len)?);
        let h = unsafe { &mut *h };
        Ok(match name {
            "stateChanged" => {
                h.state_change_deferred(&Snapshot::from_json(&a));
                Value::Null
            }
            "flush" => {
                h.flush();
                Value::Null
            }
            "interfaceState" => h.interface_status(),
            "listenBudgetState" => h.state.listen.summary(),
            _ => h.command_deferred(name, &a),
        })
    })();
    done(r, |v| put_json(&v))
}

/// 每帧（requestAnimationFrame）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_host_tick(s: *mut WSession, now: f64) -> i32 {
    done(need_host(s).map(|h| unsafe { (*h).tick(now) }), |_| put(&[]))
}
/// 要不要下一帧
#[unsafe(no_mangle)]
pub extern "C" fn nmw_host_wants(s: *mut WSession) -> u32 {
    host_of(s).is_some_and(|h| unsafe { (*h).mount.frame_requested }) as u32
}

/// 挂载（DebugMount 那几个对外方法）：draw / start / pause / redraw / layout / setView(obj，值 null 去掉) / setFace / step(ms) / advance(ms)
#[unsafe(no_mangle)]
pub extern "C" fn nmw_host_mount(s: *mut WSession, op: *const u8, op_len: usize, arg: *const u8, arg_len: usize) -> i32 {
    let r = (|| -> Result<()> {
        let h = unsafe { &mut *need_host(s)? };
        let op = text(op, op_len)?;
        let a = json_in(arg, arg_len)?;
        match op {
            "redraw" => h.redraw(),
            "layout" => h.layout_changed(),
            _ => {
                let mut g = h.eng();
                match op {
                    "draw" => g.draw(),
                    "start" => g.mount_start(),
                    "pause" => {
                        g.mount.want_playing = false;
                        g.mount.active = false;
                        g.mount.last_time = None;
                        g.mount.frame_requested = false;
                        g.p.pause();
                        g.draw();
                    }
                    "setView" => {
                        for (k, v) in obj_of(&a) {
                            if v.is_null() {
                                g.mount.view.shift_remove(&k);
                            } else {
                                g.mount.view.insert(k, v);
                            }
                        }
                        g.draw();
                    }
                    "setFace" => {
                        let o = obj_of(&a);
                        let (del, keep): (Vec<_>, Vec<_>) = o.into_iter().partition(|(_, v)| v.get("$删").is_some());
                        g.p.set_face(&keep.into_iter().collect());
                        for (k, _) in del {
                            g.p.face.shift_remove(&k);
                        }
                        g.draw();
                    }
                    "step" | "advance" => {
                        // step：DebugMount.step（推进完暂停）；advance：只推进再画（美术脚本自己的桩里这么用）
                        let ms = num(&a);
                        if op == "step" {
                            g.mount.active = false;
                            g.mount.last_time = None;
                            g.mount.frame_requested = false;
                            g.mount.want_playing = false;
                            g.p.running = true;
                        }
                        let up_s = s;
                        let (rt, p) = (&mut *g.rt, &mut *g.p);
                        let mut up = Up { host: &mut *g.host, mount: &mut *g.mount, st: &mut *g.st, model: g.model };
                        let _ = up_s;
                        rt.advance(p, ms, &mut up)?;
                        if op == "step" {
                            g.p.pause();
                        }
                        g.draw();
                    }
                    _ => return Err(Error::new(format!("不认识的挂载操作：{op}"))),
                }
                g.run_microtasks();
            }
        }
        Ok(())
    })();
    done(r, |_| put(&[]))
}

/// 宿主状态快照（JS 外观的只读属性：reason / overlay / ready / capabilities / 挂载 view …）
#[unsafe(no_mangle)]
pub extern "C" fn nmw_host_info(s: *mut WSession) -> i32 {
    let Some(h) = host_of(s) else {
        put("不是宿主会话".as_bytes());
        return -1;
    };
    let h = unsafe { &*h };
    let st = &h.state;
    put_json(&json!({
        "reason": st.reason, "overlay": st.overlay, "ready": st.ready, "destroyed": st.destroyed, "capabilities": st.capabilities,
        "enabled": st.enabled, "snapshot": st.snapshot.to_json(), "walking": st.walking, "walkBase": st.walk_base, "edgeSide": st.edge_side,
        "exitOverlay": st.exit_overlay.as_ref().map(|x| json!({"type": x.kind, "clip": x.clip})), "waitLand": st.wait_land, "peek": st.peek,
        "rootPoint": {"x": st.root_point.0, "y": st.root_point.1}, "sitExtension": h.sit_extension(),
        "mount": {"view": h.mount.view, "loaded": h.mount.loaded, "active": h.mount.active, "wantPlaying": h.mount.want_playing,
                  "failed": h.mount.failed, "destroyed": h.mount.destroyed, "holdFrameMs": h.mount.hold_frame_ms},
    }));
    0
}


// ---------------- 取消接续工具函数（CancelTransition.plan / blend / blendCheck / physical / inputFace / constraints） ----------------
// 走 play/cancel.rs（和 Runtime.cancel、桌面同一份）。内部段登记进模型（JS 拿编号 + 简表对象），姿态用二进制。

fn register_clip(s: *mut WSession, c: Rc<InternalClip>) -> u32 {
    let m = unsafe { &mut *f_model(s) };
    if let Some((id, _)) = m.clips.iter().find(|(_, x)| Rc::ptr_eq(x, &c)) {
        return *id;
    }
    let id = m.next_clip;
    m.next_clip += 1;
    m.clips.insert(id, c);
    id
}
fn clip_ref(id: u32, c: &InternalClip) -> Value {
    json!({"id": id, "brief": clip_brief(c)})
}

/// op：plan / constraints / inputFace / physical / blendCheck / blend。args 是 JSON 数组；blend 类的 from 姿态在 pose 里（readPose 同一布局）。
/// 返回 0 = 输出区是 JSON，2 = 输出区是姿态二进制，-1 = 错误
#[unsafe(no_mangle)]
pub extern "C" fn nmw_ct(s: *mut WSession, op: *const u8, op_len: usize, args: *const u8, args_len: usize, pose: *const u8, pose_len: usize) -> i32 {
    use crate::play::cancel;
    let r = (|| -> Result<(i32, Value)> {
        let op = text(op, op_len)?;
        let a = json_in(args, args_len)?;
        let wm = unsafe { &*f_model(s) };
        let model = wm.model.clone();
        let (rt, p) = unsafe { parts(s) }?;
        let rt = rt.ok_or_else(|| Error::new("此播放器没有动作集"))?;
        let (rt, p) = (&*rt, &*p);
        let clip_at = |i: usize| clip_of(wm, num(arg(&a, i)) as u32);
        match op {
            "plan" => match cancel::plan(rt, p, num(arg(&a, 0))) {
                Err((reason, source)) => Ok((0, json!({"ok": false, "reason": reason, "source": source}))),
                Ok(pl) => {
                    let c = Rc::new(pl.clip);
                    let id = register_clip(s, c.clone());
                    let after: Vec<Value> = pl
                        .after
                        .iter()
                        .map(|x| {
                            json!({"clip": x.clip, "internal": x.internal.as_ref().map(|c| clip_ref(register_clip(s, c.clone()), c)), "loop": x.looped,
                                   "phase": x.phase, "logical": x.logical, "rate": x.rate})
                        })
                        .collect();
                    Ok((0, json!({"ok": true, "name": pl.name, "clip": clip_ref(id, &c), "after": after, "source": pl.source, "mode": pl.mode,
                                  "completionSegment": pl.completion_segment, "logicalDuration": pl.logical_duration, "wallDuration": pl.wall_duration,
                                  "sourceSpeed": pl.source_speed, "limited": pl.limited})))
                }
            },
            "constraints" => {
                let c = clip_at(1)?;
                Ok((0, cancel::constraints_of(rt, &str_arg(&a, 0), c.as_deref())))
            }
            "inputFace" | "physical" => {
                let name = str_arg(&a, 0);
                let c = clip_at(1)?;
                let t = num(arg(&a, 2));
                let el = match arg(&a, 3) {
                    Value::Null => p.face_elapsed,
                    v => num(v),
                };
                if op == "physical" {
                    let pose = cancel::physical(rt, p, &name, c.as_deref(), t, el)?;
                    put_pose(f_model(s) as usize, &model, pose);
                    return Ok((2, Value::Null));
                }
                let anim = match &c {
                    Some(c) => &c.anim,
                    None => model.pack.animation(&name).ok_or_else(|| Error::new(format!("动作段不存在：{name}")))?,
                };
                Ok((0, Value::Object(cancel::input_face(rt, p, &name, anim, c.as_deref(), t, el))))
            }
            "blendCheck" | "blend" => {
                // args：[fromConstraints, targetName, targetT, at, T, who, order]
                let from = read_pose(&model, bytes(pose, pose_len))?;
                let fc = arg(&a, 0).clone();
                let (tn, tt, at, te, who, order) = (str_arg(&a, 1), num(arg(&a, 2)), num(arg(&a, 3)), num(arg(&a, 4)), str_arg(&a, 5), crate::face::truthy(Some(arg(&a, 6))));
                if op == "blendCheck" {
                    return match cancel::blend_check(rt, p, &from, &fc, &tn, tt, at, &who, order) {
                        Ok(target) => {
                            put_pose(f_model(s) as usize, &model, target);
                            Ok((2, Value::Null))
                        }
                        Err(cancel::BlendErr::Reject(r)) => Ok((0, json!({"reject": r}))),
                        Err(cancel::BlendErr::Fail(e)) => Err(e),
                    };
                }
                match cancel::blend(rt, p, &from, fc, &tn, tt, at, te, &who, order) {
                    Ok(c) => {
                        let c = Rc::new(c);
                        let id = register_clip(s, c.clone());
                        Ok((0, json!({"clip": clip_ref(id, &c)})))
                    }
                    Err(cancel::BlendErr::Reject(r)) => Ok((0, json!({"reject": r}))),
                    Err(cancel::BlendErr::Fail(e)) => Err(e),
                }
            }
            _ => Err(Error::new(format!("不认识的取消接续调用：{op}"))),
        }
    })();
    match r {
        Ok((2, _)) => 2,
        Ok((_, v)) => {
            put_json(&v);
            0
        }
        Err(e) => {
            put(e.0.as_bytes());
            -1
        }
    }
}
