//! 帧数据层：渲染器的输入类型，和数据从哪来无关（现在由 input::dump 从 JS 转储构造，以后由核心输出转换）。
//! `Item` 对应 JS 引擎 `model.drawables(pose)` 的每一项，`View` 对应 mount.js `viewOf()` 的结果。
//!
//! 数组用 `Cow`，约定：
//! - `Cow::Borrowed` = 在数据源整个生命期里**不变**的数组（模板 uv、indices 等）。渲染器按地址只上传一次、常驻显存。
//! - `Cow::Owned` = 这一帧新算的（positions、depth、shade、裁面后的几何），每帧上传。
//!   每帧复用的暂存区不能当 Borrowed 交出来，否则渲染器会以为没变。

use std::borrow::Cow;

use serde::Deserialize;

/// 一个绘制项（JS：`{slot,key,type,image,opacity,positions,uv,indices,...}`）。
#[derive(Clone, Debug)]
pub struct Item<'a> {
    /// 插槽名，只用于报错。
    pub slot: Cow<'a, str>,
    /// 包内图路径（`部件/xxx.png`）。
    pub image: Cow<'a, str>,
    /// 槽不透明度（JS `item.opacity`，乘 view.opacity 后进 uAlpha）。
    pub opacity: f64,
    /// 模型世界坐标，每顶点 2 个。
    pub positions: Cow<'a, [f32]>,
    /// 每顶点 2 个。
    pub uv: Cow<'a, [f32]>,
    /// 三角索引。
    pub indices: Cow<'a, [u16]>,
    /// 形变件（`image2` + `uv2` + `blend`），和投影件互斥。
    pub mix: Option<Mix<'a>>,
    /// 投影件（`projected: true`）。
    pub projected: Option<Projected<'a>>,
}

/// 形变件：`mix(texture(image,uv), texture(image2,uv2), blend)`。
#[derive(Clone, Debug)]
pub struct Mix<'a> {
    pub image2: Cow<'a, str>,
    pub uv2: Cow<'a, [f32]>,
    pub blend: f64,
}

/// 投影件：深度预通道 + stencil 颜色通道。
#[derive(Clone, Debug)]
pub struct Projected<'a> {
    /// 每顶点 1 个深度（越大越近：映射到 z 时取反）。
    pub depth: Cow<'a, [f32]>,
    /// `[lo, hi]`。
    pub depth_range: [f64; 2],
    /// 只用于深度预通道的完整网格索引（`绘制三角` 分层时有）。
    pub occlusion_indices: Option<Cow<'a, [u16]>>,
    /// 双面：`surface > 0.5` 的片元改用背图。
    pub back: Option<Back<'a>>,
    /// 逐顶点亮度 0–1，在线性光里乘。
    pub shade: Option<Cow<'a, [f32]>>,
}

#[derive(Clone, Debug)]
pub struct Back<'a> {
    pub image: Cow<'a, str>,
    pub uv: Cow<'a, [f32]>,
    pub surface: Cow<'a, [f32]>,
}

impl Item<'_> {
    /// 照 render.js render() 里的逐元素检查（长度、索引范围、有限值）。逐元素扫描较贵，所以由输入层在数据进来时调一次，
    /// 渲染器每帧只做 O(1) 的长度检查（见 `check_shape`）。
    pub fn validate(&self) -> Result<(), String> {
        let n = self.positions.len();
        let slot = &self.slot;
        if n % 2 != 0 || self.uv.len() != n {
            return Err(format!("绘制项顶点/UV 长度不符：{slot}"));
        }
        let verts = n / 2;
        if self.indices.len() % 3 != 0 || self.indices.iter().any(|&i| i as usize >= verts) {
            return Err(format!("绘制项三角索引无效：{slot}"));
        }
        if !self.positions.iter().all(|x| x.is_finite()) {
            return Err(format!("变形顶点超出有限范围：{slot}"));
        }
        if !(self.opacity.is_finite()) {
            return Err(format!("不透明度无效：{slot}"));
        }
        if let Some(m) = &self.mix {
            if self.projected.is_some() {
                return Err(format!("投影蒙皮缺合法深度：{slot}"));
            }
            if m.uv2.len() != n || !m.blend.is_finite() || m.blend < 0.0 || m.blend > 1.0 {
                return Err(format!("形变绘制缺目标UV或合法权重：{slot}"));
            }
        }
        if let Some(p) = &self.projected {
            let [lo, hi] = p.depth_range;
            if p.depth.len() != verts || !p.depth.iter().all(|x| x.is_finite()) || !lo.is_finite() || !hi.is_finite() || lo > hi {
                return Err(format!("投影蒙皮缺合法深度：{slot}"));
            }
            if let Some(b) = &p.back {
                if b.uv.len() != n || b.surface.len() != verts {
                    return Err(format!("投影蒙皮缺双面材质属性：{slot}"));
                }
            }
            if let Some(s) = &p.shade {
                if s.len() != verts || !s.iter().all(|x| x.is_finite() && *x >= 0.0 && *x <= 1.0) {
                    return Err(format!("投影着色缺合法逐顶点亮度：{slot}"));
                }
            }
            if let Some(o) = &p.occlusion_indices {
                if o.is_empty() || o.len() % 3 != 0 || o.iter().any(|&i| i as usize >= verts) {
                    return Err(format!("投影分层缺合法完整遮挡索引：{slot}"));
                }
            }
        }
        Ok(())
    }

    /// 每帧都做的便宜检查：各数组长度对得上（不扫元素）。
    pub fn check_shape(&self) -> Result<(), String> {
        let n = self.positions.len();
        let verts = n / 2;
        let bad = n % 2 != 0
            || self.uv.len() != n
            || self.indices.len() % 3 != 0
            || self.mix.as_ref().is_some_and(|m| m.uv2.len() != n || !(0.0..=1.0).contains(&m.blend))
            || self.projected.as_ref().is_some_and(|p| {
                p.depth.len() != verts
                    || p.back.as_ref().is_some_and(|b| b.uv.len() != n || b.surface.len() != verts)
                    || p.shade.as_ref().is_some_and(|s| s.len() != verts)
                    || p.occlusion_indices.as_ref().is_some_and(|o| o.is_empty() || o.len() % 3 != 0)
            });
        if bad { Err(format!("绘制项数组长度不符：{}", self.slot)) } else { Ok(()) }
    }

    /// 这一项要用的图（JS render() 的 active 集合）。
    pub fn images(&self) -> impl Iterator<Item = &str> {
        let second = self
            .projected
            .as_ref()
            .and_then(|p| p.back.as_ref().map(|b| b.image.as_ref()))
            .or(self.mix.as_ref().map(|m| m.image2.as_ref()));
        std::iter::once(self.image.as_ref()).chain(second)
    }
}

/// 世界坐标裁切（JS `view.clip`，缺的边取 ±10000）。
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq)]
pub struct Clip {
    pub left: Option<f64>,
    pub top: Option<f64>,
    pub right: Option<f64>,
    pub bottom: Option<f64>,
}

/// 视图（mount.js viewOf 的结果）。字段名和 JS 相同，缺的照 render.js 的默认值。
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct View {
    pub width: Option<f64>,
    pub height: Option<f64>,
    pub dpr: Option<f64>,
    /// 包的 每点像素；必须给。
    pub density: Option<f64>,
    pub zoom: Option<f64>,
    pub root_x: Option<f64>,
    pub root_y: Option<f64>,
    pub clip: Option<Clip>,
    pub opacity: Option<f64>,
    pub background: Option<[f64; 4]>,
}

/// 渲染时实际用的数（全部是 f64 先算好，进 uniform 时转 f32，和 WebGL setUniforms 一样）。
#[derive(Clone, Copy, Debug)]
pub struct Resolved {
    pub width: f64,
    pub height: f64,
    pub dpr: f64,
    /// 画布像素：`max(1, round(width*dpr))`。
    pub pixels: [u32; 2],
    pub root: [f64; 2],
    pub scale: f64,
    pub clip: [f64; 4],
    pub opacity: f64,
    pub background: [f64; 4],
}

impl View {
    pub fn resolve(&self) -> Result<Resolved, String> {
        let width = self.width.unwrap_or(110.0);
        let height = self.height.unwrap_or(138.0);
        let dpr = self.dpr.unwrap_or(1.0);
        let density = self.density.unwrap_or(f64::NAN);
        if ![width, height, dpr, density].iter().all(|x| x.is_finite() && *x > 0.0) {
            return Err("渲染尺寸、密度必须是正数".into());
        }
        let c = self.clip.unwrap_or_default();
        // JS Math.round：.5 往正无穷取整
        let round = |x: f64| (x + 0.5).floor();
        Ok(Resolved {
            width,
            height,
            dpr,
            pixels: [round(width * dpr).max(1.0) as u32, round(height * dpr).max(1.0) as u32],
            root: [self.root_x.unwrap_or(width / 2.0) * dpr, self.root_y.unwrap_or(height) * dpr],
            scale: self.zoom.unwrap_or(1.0) * dpr / density,
            clip: [
                c.left.unwrap_or(-10000.0),
                c.top.unwrap_or(-10000.0),
                c.right.unwrap_or(10000.0),
                c.bottom.unwrap_or(10000.0),
            ],
            opacity: self.opacity.unwrap_or(1.0),
            background: self.background.unwrap_or([0.0; 4]),
        })
    }
}
