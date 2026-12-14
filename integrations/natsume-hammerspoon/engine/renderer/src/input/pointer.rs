//! 鼠标输入（去网页）：平台层交来的原始事件。命中（hit.rs）以后交给外壳的输入判定（natsume_core::shell::Input：
//! 单击等双击间隔、双击、右键 y、⌥ 滚轮攒量都在外壳里），见 app.rs `shell_input`。
use natsume_core::shell::ScrollPhase;
use crate::hit::Hit;

pub fn released_on_person(pressed: Option<[f64; 2]>, release: [f64; 2], hit: Hit) -> bool {
    matches!(hit, Hit::Person { .. })
        && pressed.is_some_and(|p| (p[0] - release[0]).hypot(p[1] - release[1]) < 8.0)
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Button {
    Left,
    Right,
}

/// 平台层交来的事件。坐标是窗口里的点（左上原点）。
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Pointer {
    /// 按下（`ctrl`：按着 control，Mac 上 control+左键 = 右键）
    Down { x: f64, y: f64, button: Button, ctrl: bool, screen: Option<[f64; 2]> },
    Up { x: f64, y: f64, button: Button, screen: Option<[f64; 2]>, clicks: isize },
    /// 滚轮：`dy` 是系统的竖直滚动量（Mac scrollingDeltaY，往上滚为正）；`precise` = 触控板这类按像素的；`alt` = 按着 ⌥
    Scroll { x: f64, y: f64, dy: f64, precise: bool, alt: bool, phase: ScrollPhase, at_ms: f64 },
    ScrollReset,
    /// 近窗移动，坐标为 Hammerspoon 屏幕点。
    Motion { x: f64, y: f64 },
    /// 光标进出她身上（不透明处）
    Hover { on: bool },
    /// 光标进入窗口附近：要一张新命中图
    Near,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hit::{HitMap, HitShape};

    #[test]
    fn click_release_and_hover_use_same_opaque_hit_bubble_occludes_separately() {
        let mut shape = HitShape {
            map: Some(HitMap { width: 3, height: 1, alpha: vec![255, 0, 255] }),
            scale: 1.0, cam: Some([0.0, 0.0, 3.0, 1.0]), ..HitShape::default()
        };
        let start = Some([0.2, 0.2]);
        let click = |s: &HitShape, x| released_on_person(start, [x, 0.2], s.at(x, 0.2));
        assert!(click(&shape, 0.2));
        assert!(shape.in_cam(1.2, 0.2));
        assert_eq!(shape.at(1.2, 0.2), Hit::None);
        assert!(!click(&shape, 1.2));
        assert!(matches!(shape.at(2.2, 0.2), Hit::Person { .. }));
        shape.bubble = Some([2.0, 0.0, 1.0, 1.0]);
        assert_eq!(shape.at(2.2, 0.2), Hit::Bubble);
        assert!(!click(&shape, 2.2));
        assert!(!released_on_person(Some([-10.0, 0.2]), [0.2, 0.2], shape.at(0.2, 0.2)));
    }
}
