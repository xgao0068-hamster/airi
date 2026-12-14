//! 输入层·核心：协议里的 frame / clip 消息 → natsume_core 算 → `frame::Item`。
//!
//! 和核心的约定（见 `core/compare-readme.md`「绘制数据」）在这里转换，渲染层不知道核心的数据格式：
//! - 静态表（模板 uv、索引、遮挡索引、背面 uv、面材质）在 Model 里一直不变 → `Cow::Borrowed`，渲染器只传一次；
//! - 每帧缓冲（positions / depth / shade / dyn_*）核心下一帧会复用 → 拷成 `Cow::Owned`；
//! - 投影件没裁切时位置 / 深度 / 亮度按三维顶点给，这里按「角点 → 顶点」表展开成按角点（render.js 的形状）；
//!   **一定要标成投影件**（`Item::projected`），按普通件画手会亮一截（核心对照时踩过）。
//! - 内部段（mount.js serializeClip 的 `$ref/$typed/$num` 写法）核心直接认；「肉眼无差不画」也由核心按阈值判（`RedrawThreshold`），
//!   判为不用画时连绘制项都不转。

use std::borrow::Cow;
use std::collections::HashMap;
use std::rc::Rc;

use natsume_core::engine::RedrawThreshold;
use natsume_core::geometry::DrawKind;
use natsume_core::{FaceConfig, FrameEngine, InternalClip, Model, Resource};
use serde_json::Value;

use crate::frame::{Back, Item, Mix, Projected};

pub struct CoreSource {
    model: Rc<Model>,
    /// 动作集（外壳装动作引擎时要）
    pub action_set: Value,
    engine: FrameEngine,
    seated_motion: bool,
    clips: HashMap<String, Rc<InternalClip>>,
}

/// 一帧的结果
pub struct CoreFrame<'a> {
    pub items: Vec<Item<'a>>,
    /// 核心说和上次真画的那帧肉眼无差（或逐值相同），可以不画
    pub unchanged: bool,
}

impl CoreFrame<'_> {
    pub fn seated_motion(&mut self, view: &serde_json::Map<String, Value>) {
        if let Some(sway) = view.get("seatToeSway") { self.sway_toes(sway); }
        if let Some(cue) = view.get("seatFeedback") { self.place_seated_prop(cue); }
    }

    fn place_seated_prop(&mut self, cue: &Value) {
        let Some(slot) = cue["slot"].as_str() else { return };
        let Some(i) = self.items.iter().position(|it| it.slot == slot) else { return };
        let (Some(x), Some(y), Some(density), Some(t)) =
            (cue["anchor"][0].as_f64(), cue["anchor"][1].as_f64(), cue["density"].as_f64(), cue["progress"].as_f64()) else { return };
        let mut prop = self.items.remove(i);
        let vertices = prop.positions.to_mut();
        if vertices.is_empty() { return; }
        let count = (vertices.len() / 2) as f64;
        let (cx, cy) = vertices.chunks_exact(2).fold((0.0, 0.0), |(x, y), v| (x + v[0] as f64, y + v[1] as f64));
        // 道具放在围裙前、扶着的双手之间。复制时双卡错开，粘贴卡向里收，保存纸轻轻落定。
        let ease = t * t * (3.0 - 2.0 * t);
        let (dx, dy) = match cue["kind"].as_str() {
            Some("pasted") => (12.0 * (1.0 - ease), -12.0 - 4.0 * (1.0 - ease)),
            Some("saved") => (0.0, -12.0 - 5.0 * (1.0 - ease)),
            _ => (2.0 * ease, -12.0 - 2.0 * ease),
        };
        for v in vertices.chunks_exact_mut(2) {
            v[0] += (x + dx * density - cx / count) as f32;
            v[1] += (y + dy * density - cy / count) as f32;
        }
        if cue["kind"] == "copied" {
            let mut second = prop.clone();
            for v in second.positions.to_mut().chunks_exact_mut(2) {
                v[0] -= (5.0 * density * ease) as f32;
                v[1] -= (3.0 * density * ease) as f32;
            }
            self.items.push(second);
        }
        self.items.push(prop);
    }

    fn sway_toes(&mut self, sway: &Value) {
        let phase = sway["progress"].as_f64().unwrap_or(1.0) as f32;
        for item in &mut self.items {
            let (knee, start, span, angle) = match item.slot.as_ref() {
                "互动批量.右完整白袜" | "互动批量.右固定脚鞋" => (&sway["right"], 0.04, 0.72, 0.233),
                "互动批量.左完整白袜" | "互动批量.左固定脚鞋" => (&sway["left"], 0.20, 0.79, -0.19),
                _ => continue,
            };
            if let (Some(x), Some(y)) = (knee[0].as_f64(), knee[1].as_f64()) {
                sway_foot(item.positions.to_mut(), x as f32, y as f32, (phase - start) / span, angle);
            }
        }
    }
}

/// 读单入口包：核心用 `Resource::open`（只读映射、流式，常驻小）；图的位置扫描另映射一次，用完就放。
pub fn open_pack(path: &std::path::Path) -> Result<(CoreSource, crate::assets::Images), String> {
    let images = {
        let file = std::fs::File::open(path).map_err(|e| format!("读包失败 {}：{e}", path.display()))?;
        // SAFETY：只读映射，只在这个块里用。读的这一会儿文件被原地截短会出 SIGBUS；美术换包是整体替换文件，不会原地截短。
        let map = unsafe { memmap2::Mmap::map(&file) }.map_err(|e| format!("映射包失败：{e}"))?;
        crate::assets::Images::from_mapped(file.try_clone().map_err(|e| e.to_string())?, &map)?
    };
    let r = Resource::open(path).map_err(|e| format!("核心装包失败：{}", e.0))?;
    Ok((CoreSource::from_resource(r)?, images))
}

impl CoreSource {
    /// 用核心装包（单入口封装的字节，不读图）。对照工具用；窗口模式走 `open_pack`。
    pub fn load(bytes: &[u8]) -> Result<Self, String> {
        CoreSource::from_resource(Resource::without_images(bytes).map_err(|e| format!("核心装包失败：{}", e.0))?)
    }

    fn from_resource(r: Resource) -> Result<Self, String> {
        let model = Rc::new(Model::new(r.pack).map_err(|e| format!("核心建模失败：{}", e.0))?);
        let engine = FrameEngine::new(model.clone()).map_err(|e| format!("核心建帧引擎失败：{}", e.0))?;
        Ok(CoreSource { model, action_set: r.action_set, engine, seated_motion: false, clips: HashMap::new() })
    }

    /// 模型（外壳里的动作引擎和这里的帧引擎共用一个）
    pub fn model(&self) -> Rc<Model> {
        self.model.clone()
    }

    /// 下一帧一定给出绘制项（窗口、可见性变了，或对照时每帧独立）
    pub fn invalidate(&mut self) {
        self.engine.invalidate();
    }

    /// 包里的图路径（图编号 = 下标）
    pub fn image_paths(&self) -> impl Iterator<Item = &str> {
        self.model.geometry.statics.images.iter().map(|s| &**s)
    }

    /// `clip` 消息：运行时内部段，第一次用到时发来一次（mount.js serializeClip 的写法，核心直接认）
    pub fn define_clip(&mut self, id: &str, clip: &Value) -> Result<(), String> {
        let c = self.model.internal_clip_from_json(clip).map_err(|e| format!("内部段 {id} 解析失败：{}", e.0))?;
        self.clips.insert(id.to_string(), Rc::new(c));
        Ok(())
    }

    /// `frame` 消息：段名、时刻、内部段 id、五官配置（含 slotOverrides）→ 绘制项。
    /// `limit`：位移阈值（模型坐标单位，= 像素阈值 / view 的缩放）；0 = 只在逐值相同时才回 unchanged。
    pub fn frame(&mut self, name: &str, t: f64, clip: Option<&str>, face: &Value, limit: f32) -> Result<CoreFrame<'_>, String> {
        let internal = match clip {
            Some(id) => Some(self.clips.get(id).cloned().ok_or_else(|| format!("没有这个内部段：{id}"))?),
            None => None,
        };
        let empty = FaceConfig::new();
        let face = face.as_object().unwrap_or(&empty);
        self.frame_with(name, t, face, internal.as_deref(), limit, false)
    }

    /// 外壳里的动作引擎给的帧描述直接算，内部段是对象不是 id。
    pub fn frame_desc(&mut self, d: &natsume_core::play::host::FrameDesc, limit: f32) -> Result<CoreFrame<'_>, String> {
        let internal = d.clip.as_ref().map(|c| c.1.clone());
        let motion = d.view.contains_key("seatToeSway") || d.view.contains_key("seatFeedback");
        let force = self.seated_motion || motion;
        self.seated_motion = motion;
        let mut frame = self.frame_with(&d.name, d.t, &d.face, internal.as_deref(), limit, force)?;
        frame.seated_motion(&d.view);
        Ok(frame)
    }

    fn frame_with(&mut self, name: &str, t: f64, face: &FaceConfig, internal: Option<&InternalClip>, limit: f32, force: bool) -> Result<CoreFrame<'_>, String> {
        // 阈值和上次真画的那帧比（核心记着基准）；颜色类取半级
        self.engine.threshold = (limit > 0.0).then_some(RedrawThreshold { position: limit, level: RedrawThreshold::HALF_LEVEL });
        let f = self.engine.frame_for(name, t, face, internal).map_err(|e| format!("核心算帧失败（{name} @ {t}）：{}", e.0))?;
        if !f.redraw && !force {
            return Ok(CoreFrame { items: vec![], unchanged: true });
        }
        let model: &Model = &self.model;
        let f = self.engine.last();
        Ok(CoreFrame { items: items(model, f), unchanged: false })
    }
}

fn sway_foot(positions: &mut [f32], x: f32, y: f32, phase: f32, angle: f32) {
    let motion = (std::f32::consts::PI * phase.clamp(0.0, 1.0)).sin().powi(2);
    for v in positions.chunks_exact_mut(2) {
        let p = ((v[1] - y + 16.0) / 72.0).clamp(0.0, 1.0);
        let weight = p * p * (3.0 - 2.0 * p);
        let (sin, cos) = (angle * motion * weight).sin_cos();
        let (dx, dy) = (v[0] - x, v[1] - y);
        v[0] = x + dx * cos - dy * sin;
        v[1] = y + dx * sin + dy * cos - motion * 23.0 * weight;
    }
}

/// DrawFrame → Item（同 Model::to_js 的转换，只是静态数组借用、不拷）
fn items<'a>(model: &'a Model, f: &natsume_core::DrawFrame) -> Vec<Item<'a>> {
    let st = &model.geometry.statics;
    let img = |i: u32| Cow::Borrowed(&*st.images[i as usize]);
    f.items
        .iter()
        .map(|it| {
            let sa = &st.attachments[it.attachment as usize];
            let (a, n) = (it.first_vertex as usize, it.vertex_count as usize);
            let pos = &f.positions[a * 2..(a + n) * 2];
            let projected = sa.kind == DrawKind::ProjectedSkin;
            let dynamic = it.dynamic;
            // 位置（投影件没裁切时按角点展开）
            let corner = if projected && dynamic.is_none() { sa.corner_vertex.as_deref() } else { None };
            let expand = |per: usize, src: &[f32]| -> Vec<f32> {
                match corner {
                    Some(cv) => {
                        let mut v = Vec::new();
                        natsume_core::projected::expand_corners(cv, per, src, &mut v);
                        v
                    }
                    None => src.to_vec(),
                }
            };
            let positions = Cow::Owned(expand(2, pos));
            let (uv, indices): (Cow<[f32]>, Cow<[u16]>) = match dynamic {
                Some(d) => (Cow::Owned(f.dyn_uv[a * 2..(a + n) * 2].to_vec()), Cow::Owned(f.dyn_indices[d.index_start as usize..(d.index_start + d.index_count) as usize].to_vec())),
                None => (Cow::Borrowed(&sa.uv[..]), Cow::Borrowed(&sa.indices[..])),
            };
            let mix = sa.image2.map(|i2| Mix {
                image2: img(i2),
                uv2: match dynamic {
                    Some(_) => Cow::Owned(f.dyn_uv2[a * 2..(a + n) * 2].to_vec()),
                    None => Cow::Borrowed(&sa.uv2.as_deref().unwrap_or(&[])[..]),
                },
                blend: it.blend,
            });
            let projected = projected.then(|| Projected {
                depth: Cow::Owned(expand(1, &f.depth[a..a + n])),
                depth_range: it.depth_range,
                occlusion_indices: match (dynamic, &sa.occlusion) {
                    (Some(d), Some(_)) => Some(Cow::Owned(f.dyn_occlusion[d.occlusion_start as usize..(d.occlusion_start + d.occlusion_count) as usize].to_vec())),
                    (None, Some(o)) => Some(Cow::Borrowed(&o[..])),
                    _ => None,
                },
                back: sa.back_image.map(|bi| Back {
                    image: img(bi),
                    uv: match dynamic {
                        Some(_) => Cow::Owned(f.dyn_back_uv[a * 2..(a + n) * 2].to_vec()),
                        None => Cow::Borrowed(&sa.back_uv.as_deref().unwrap_or(&[])[..]),
                    },
                    surface: match dynamic {
                        Some(_) => Cow::Owned(f.dyn_surface[a..a + n].to_vec()),
                        None => Cow::Borrowed(&sa.surface.as_deref().unwrap_or(&[])[..]),
                    },
                }),
                shade: sa.has_shade.then(|| Cow::Owned(expand(1, &f.shade[a..a + n]))),
            });
            Item { slot: Cow::Borrowed(&model.pack.slots[sa.slot as usize].name), image: img(sa.image), opacity: it.opacity, positions, uv, indices, mix, projected }
        })
        .collect()
}
