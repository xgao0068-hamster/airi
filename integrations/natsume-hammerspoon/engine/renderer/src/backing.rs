//! 画面图层的几何（平台无关的纯计算，Mac 平台层照着设 CAMetalLayer）。
//!
//! 约定：
//! 1. **一次取样定下所有尺寸**：窗口内容的点尺寸和屏幕倍率在 [`Backing`] 里一起取，drawable 像素尺寸、
//!    图层 `contentsScale`、命中图和气泡用的倍率都从同一份取样算，不再各自去读。图层是渲染器自己建的，
//!    `contentsScale` 只在重配 surface 时按这份取样设，没有第二个来源（以前 wgpu 建的子图层靠 KVO 抄根图层，#143）。
//! 2. **图层 frame 恒等于窗口**，只随 setFrame 改；**提交画面时不改任何图层属性**，不依赖图层属性和新 drawable
//!    同一刻上屏（11-22 实机：提交时才把图层改回整窗，12 次收起里有 2 次旧画面被压窄）。
//! 3. **尺寸过渡靠贴角 gravity**（[`gravity_before_resize`]）：窗口改大小、新纹理还没上屏时，旧纹理按
//!    像素 ÷ contentsScale 的原尺寸贴住人物所在的底角，只被裁掉或露出边，不缩放。新纹理什么时候上屏都对。
//!    贴角只在「图层上那张纹理的倍率 = contentsScale」时用，倍率错位时贴角会把 2× 画面按 1× 摊开（#143 的画面）。
//! 4. **倍率过渡用 Resize**（[`gravity_after_configure`]）：换倍率时窗口点尺寸不变，旧纹理拉伸到整窗 = 原样。
//!    contentsScale 和 gravity 在同一次重配里一起改（同一图层、同一事务）。
//!
//! 已知残留：同一次 setFrame 既改尺寸又换倍率（拖到另一块屏同时改大小）时，那次过渡旧纹理会被拉伸一下，不会裁切。

/// 一次取样：窗口内容的点尺寸和屏幕倍率（NSWindow.backingScaleFactor）。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Backing {
    pub points: [f64; 2],
    pub scale: f64,
}

impl Backing {
    pub fn new(points: [f64; 2], scale: f64) -> Self {
        Backing { points, scale }
    }

    /// drawable 的像素尺寸：surface 配置只从这里取
    pub fn pixels(&self) -> (u32, u32) {
        let px = |p: f64| (p * self.scale).round().max(0.0) as u32;
        (px(self.points[0]), px(self.points[1]))
    }

    pub fn is_empty(&self) -> bool {
        let (w, h) = self.pixels();
        w == 0 || h == 0
    }
}

/// 画面图层的 contentsGravity
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Gravity {
    /// 纹理拉伸到整个图层（Core Animation 默认）
    Resize,
    /// 纹理按原尺寸贴左下角
    BottomLeft,
    /// 纹理按原尺寸贴右下角
    BottomRight,
}

/// 窗口要改尺寸之前（setFrame 前）选 gravity。
///
/// `hold`：外壳模式保持旧画面原尺寸（`NATSUME_NO_SHRINKFIX` 对照、播放模式为 false）；
/// `shown_scale`：图层上那张纹理配置时的倍率（还没出过帧为 None）；`contents_scale`：图层现在的倍率；
/// `left`：人物贴窗口左边。
pub fn gravity_before_resize(hold: bool, shown_scale: Option<f64>, contents_scale: f64, left: bool) -> Gravity {
    let corner = if left { Gravity::BottomLeft } else { Gravity::BottomRight };
    match shown_scale {
        _ if !hold => Gravity::Resize,
        Some(s) if s != contents_scale => Gravity::Resize,
        _ => corner,
    }
}

/// 按新倍率重配 surface 时选 gravity：图层上还是别的倍率的纹理，就换成 Resize（窗口点尺寸没变，拉伸 = 原样）；
/// 否则不动（贴角留到下次改尺寸前再判）。
pub fn gravity_after_configure(current: Gravity, shown_scale: Option<f64>, new_scale: f64) -> Gravity {
    if shown_scale.is_some_and(|s| s != new_scale) { Gravity::Resize } else { current }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pixel_size_comes_from_same_sampling() {
        // #143 现场：1.25 倍待机人物，2× Retina
        assert_eq!(Backing::new([148.0, 177.0], 2.0).pixels(), (296, 354));
        assert_eq!(Backing::new([148.0, 177.0], 1.0).pixels(), (148, 177));
        assert_eq!(Backing::new([147.5, 176.25], 2.0).pixels(), (295, 353));
        assert!(Backing::new([0.0, 177.0], 2.0).is_empty());
    }

    #[test]
    fn before_bubble_collapse_stick_to_character_corner() {
        assert_eq!(gravity_before_resize(true, Some(2.0), 2.0, true), Gravity::BottomLeft);
        assert_eq!(gravity_before_resize(true, Some(2.0), 2.0, false), Gravity::BottomRight);
        // 还没出过帧：图层上没有内容，贴角无害
        assert_eq!(gravity_before_resize(true, None, 2.0, false), Gravity::BottomRight);
    }

    #[test]
    fn compare_and_playback_modes_no_corner_snap() {
        assert_eq!(gravity_before_resize(false, Some(2.0), 2.0, true), Gravity::Resize);
    }

    #[test]
    fn no_corner_snap_when_scale_misaligned() {
        // #143 的画面：图层上是 2× 纹理而 contentsScale 为 1，贴角会摊成四倍只剩左下角，宁可拉伸
        assert_eq!(gravity_before_resize(true, Some(2.0), 1.0, true), Gravity::Resize);
        assert_eq!(gravity_before_resize(true, Some(1.0), 2.0, false), Gravity::Resize);
    }

    #[test]
    fn on_scale_change_old_texture_stretched_to_whole_window() {
        assert_eq!(gravity_after_configure(Gravity::BottomLeft, Some(2.0), 1.0), Gravity::Resize);
        // 只改尺寸、倍率没变：保持贴角，等新纹理
        assert_eq!(gravity_after_configure(Gravity::BottomRight, Some(2.0), 2.0), Gravity::BottomRight);
        assert_eq!(gravity_after_configure(Gravity::BottomRight, None, 1.0), Gravity::BottomRight);
    }
}
