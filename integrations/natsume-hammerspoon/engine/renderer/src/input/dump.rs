//! 输入层·JS 转储：读 `tools/dump.cjs` 写出的转储目录（JS 引擎算好的绘制项），转成 `frame::Item`。
//! 用于画面对照和窗口播放；核心接入后由 input 里另一个模块把核心输出转成 `Item`，渲染层不用动。
//! 逐元素检查（Item::validate）在这里读进来时做一次。

use std::borrow::Cow;
use std::collections::HashMap;
use std::path::{Path, PathBuf};

use serde::Deserialize;

use crate::frame::{Back, Item, Mix, Projected, View};

#[derive(Deserialize)]
struct Manifest {
    #[serde(rename = "image")]
    images: HashMap<String, String>,
    #[serde(rename = "frame")]
    frames: Vec<FrameMeta>,
    /// 帧描述用到的内部段（mount.js serializeClip 的写法）
    #[serde(rename = "innerSegments", default)]
    clips: Vec<ClipMeta>,
}

#[derive(Deserialize)]
struct ClipMeta {
    id: String,
    clip: serde_json::Value,
}

#[derive(Deserialize)]
struct FrameMeta {
    #[serde(rename = "name")]
    name: String,
    view: View,
    bin: String,
    items: Vec<ItemMeta>,
    #[serde(rename = "description", default)]
    desc: Option<serde_json::Value>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ItemMeta {
    slot: String,
    #[serde(default)]
    key: String,
    #[serde(default)]
    dynamic: bool,
    image: String,
    opacity: f64,
    image2: Option<String>,
    blend: Option<f64>,
    back_image: Option<String>,
    #[serde(default)]
    projected: bool,
    depth_range: Option<[f64; 2]>,
    #[serde(rename = "array")]
    arrays: HashMap<String, (String, usize, usize)>,
}

pub struct Frame {
    pub name: String,
    pub view: View,
    pub items: Vec<Item<'static>>,
    /// 帧描述（name、t、clip、face），同协议 frame 消息；给核心重算用
    pub desc: Option<serde_json::Value>,
}

pub struct Dump {
    pub dir: PathBuf,
    pub images: HashMap<String, String>,
    pub frames: Vec<Frame>,
    /// (内部段 id, 段)
    pub clips: Vec<(String, serde_json::Value)>,
}

/// 不随帧变的数组（非裁面件的 uv / uv2 / 背 uv / 面材质 / 索引）按内容去重后借出（`Cow::Borrowed`），
/// 模拟核心交出模板数组的样子，让渲染器的静态缓冲生效。只用于测试工具，泄漏的内存随进程结束。
#[derive(Default)]
struct Shared {
    f: HashMap<(String, String, &'static str), Vec<&'static [f32]>>,
    i: HashMap<(String, String, &'static str), Vec<&'static [u16]>>,
}

fn share<T: PartialEq + Clone>(pool: &mut Vec<&'static [T]>, v: Vec<T>) -> &'static [T] {
    if let Some(x) = pool.iter().find(|x| ***x == v[..]) {
        return x;
    }
    let leaked: &'static [T] = Box::leak(v.into_boxed_slice());
    pool.push(leaked);
    leaked
}

pub fn load(dir: &Path) -> Result<Dump, String> {
    let mut shared = Shared::default();
    let text = std::fs::read(dir.join("帧.json")).map_err(|e| format!("读 帧.json 失败：{e}"))?;
    let m: Manifest = serde_json::from_slice(&text).map_err(|e| format!("帧.json 格式不对：{e}"))?;
    let mut frames = Vec::with_capacity(m.frames.len());
    for f in m.frames {
        let bin = std::fs::read(dir.join(&f.bin)).map_err(|e| format!("读 {} 失败：{e}", f.bin))?;
        let mut items = Vec::with_capacity(f.items.len());
        for it in f.items {
            let get_f = |k: &str| -> Result<Option<Cow<'static, [f32]>>, String> {
                let Some((ty, off, n)) = it.arrays.get(k) else { return Ok(None) };
                if ty != "f32" {
                    return Err(format!("{}.{k} 应是 f32", it.slot));
                }
                let b = bin.get(*off..off + n * 4).ok_or("转储数组越界")?;
                Ok(Some(Cow::Owned(b.chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect())))
            };
            let get_i = |k: &str| -> Result<Option<Cow<'static, [u16]>>, String> {
                let Some((ty, off, n)) = it.arrays.get(k) else { return Ok(None) };
                if ty != "u16" {
                    return Err(format!("{}.{k} 应是 u16", it.slot));
                }
                let b = bin.get(*off..off + n * 2).ok_or("转储数组越界")?;
                Ok(Some(Cow::Owned(b.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect())))
            };
            let need = |x: Option<Cow<'static, [f32]>>, k: &str| x.ok_or_else(|| format!("{} 缺 {k}", it.slot));
            let dynamic = it.dynamic;
            let id = (it.slot.clone(), it.key.clone());
            let mut sf = |x: Option<Cow<'static, [f32]>>, k: &'static str| -> Option<Cow<'static, [f32]>> {
                x.map(|c| if dynamic { c } else { Cow::Borrowed(share(shared.f.entry((id.0.clone(), id.1.clone(), k)).or_default(), c.into_owned())) })
            };
            let positions = need(get_f("positions")?, "positions")?;
            let uv = need(sf(get_f("uv")?, "uv"), "uv")?;
            let uv2 = sf(get_f("uv2")?, "uv2");
            let back_uv = sf(get_f("backUV")?, "backUV");
            let surface = sf(get_f("surface")?, "surface");
            let mut si = |x: Option<Cow<'static, [u16]>>, k: &'static str| -> Option<Cow<'static, [u16]>> {
                x.map(|c| if dynamic { c } else { Cow::Borrowed(share(shared.i.entry((id.0.clone(), id.1.clone(), k)).or_default(), c.into_owned())) })
            };
            let indices = si(get_i("indices")?, "indices").ok_or_else(|| format!("{} 缺 indices", it.slot))?;
            let occlusion = si(get_i("occlusionIndices")?, "occlusionIndices");
            let mix = match (&it.image2, uv2) {
                (Some(img), Some(uv2)) => Some(Mix { image2: Cow::Owned(img.clone()), uv2, blend: it.blend.unwrap_or(f64::NAN) }),
                (None, None) => None,
                _ => return Err(format!("{} 形变字段不全", it.slot)),
            };
            let projected = if it.projected {
                let back = match &it.back_image {
                    Some(img) => Some(Back { image: Cow::Owned(img.clone()), uv: need(back_uv, "backUV")?, surface: need(surface, "surface")? }),
                    None => None,
                };
                Some(Projected {
                    depth: need(get_f("depth")?, "depth")?,
                    depth_range: it.depth_range.unwrap_or([f64::NAN; 2]),
                    occlusion_indices: occlusion,
                    back,
                    shade: get_f("shade")?,
                })
            } else {
                None
            };
            let item = Item { slot: Cow::Owned(it.slot), image: Cow::Owned(it.image), opacity: it.opacity, positions, uv, indices, mix, projected };
            item.validate()?;
            items.push(item);
        }
        frames.push(Frame { name: f.name, view: f.view, items, desc: f.desc });
    }
    Ok(Dump { dir: dir.to_path_buf(), images: m.images, frames, clips: m.clips.into_iter().map(|c| (c.id, c.clip)).collect() })
}
