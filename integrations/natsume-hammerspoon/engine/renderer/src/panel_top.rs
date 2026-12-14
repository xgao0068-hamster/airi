//! 跟手和扶边坐时，面板顶边最高能摆到哪（PRO-681）。纯算数，不碰 AppKit，白盒单独用 rustc 跑。
//! 坐标是 AppKit 的：y 向上，`y` 是面板下沿，`h` 是面板高。

/// 要摆的面板下沿 `y` 超过上限时压下来。上限是屏幕物理上沿 `screen_top`，不是菜单栏下沿：AppKit 默认把面板顶边压在
/// 菜单栏下沿（原生全屏里菜单栏收起了也照压），人物画在那条线以上的头饰会被面板顶边平切。
/// 面板层级在菜单栏之下，菜单栏显示着时照样盖在她上面。
pub(crate) fn pinned_y(y: f64, h: f64, screen_top: f64) -> f64 {
    y.min(screen_top - h)
}

/// 屏幕或面板的框：[x, y, 宽, 高]，y 是下沿
pub(crate) type Rect = [f64; 4];

/// AppKit 的限位回调（`constrainFrameRect:toScreen:`）里，面板下沿最后给多少。
/// `want` 是要摆的框，`system_y` 是系统限位后的下沿，`arg` 是回调带来的屏，`screens` 是现在接着的所有屏。
/// 系统调回调时常常不带屏（`arg` 为空），却照样把面板压到菜单栏下沿，这时自己认面板在哪块屏。
pub(crate) fn constrained_y(top_free: bool, want: Rect, system_y: f64, arg: Option<Rect>, screens: &[Rect]) -> f64 {
    if !top_free {
        return system_y;
    }
    let Some(screen) = arg.or_else(|| screen_of(want, screens)) else { return system_y };
    // 只比系统放得宽：系统本来摆得更高的照系统的
    pinned_y(want[1], want[3], screen[1] + screen[3]).max(system_y)
}

/// 面板大半所在的那块屏（相交面积最大的）；和哪块都不相交时没有
fn screen_of(want: Rect, screens: &[Rect]) -> Option<Rect> {
    let overlap = |s: &Rect| {
        let w = (want[0] + want[2]).min(s[0] + s[2]) - want[0].max(s[0]);
        let h = (want[1] + want[3]).min(s[1] + s[3]) - want[1].max(s[1]);
        w.max(0.0) * h.max(0.0)
    };
    screens.iter().copied().filter(|s| overlap(s) > 0.0).max_by(|a, b| overlap(a).total_cmp(&overlap(b)))
}

#[cfg(test)]
mod tests {
    use super::*;

    // MBPM1 的单屏：高 956，菜单栏占 30。AppKit 坐标里物理上沿 956。
    const SCREEN: f64 = 956.0;

    /// Hammerspoon 坐标（物理上沿 = 0，向下）的面板顶边 `top`，摆完以后在哪
    fn placed_top(top: f64, h: f64) -> f64 {
        SCREEN - (pinned_y(SCREEN - top - h, h, SCREEN) + h)
    }

    #[test]
    fn fullscreen_seat_board_return_expand_panel_top_edge_enters_menu_bar_strip_headwear_not_cut() {
        assert_eq!(placed_top(4.0, 358.0), 4.0);
    }

    #[test]
    fn drag_start_easing_middle_panel_top_edge_placed_as_is_not_pressed_to_visible_area_top() {
        for top in [26.5, 8.0, 0.0] {
            assert_eq!(placed_top(top, 282.0), top);
        }
    }

    #[test]
    fn higher_than_physical_top_only_pressed_to_physical_top_not_reaching_screen_above() {
        assert_eq!(placed_top(-55.4, 358.0), 0.0);
    }

    #[test]
    fn already_inside_visible_area_stays_put() {
        assert_eq!(placed_top(30.0, 282.0), 30.0);
        assert_eq!(placed_top(400.0, 282.0), 400.0);
    }

    // 下面的数是 MBPM1 上 CI 探针量到的：屏 1440×900、菜单栏 30，面板 236×358。
    // 要摆顶边离物理上沿 4 点（下沿 538），系统压成离上沿 30 点（下沿 512），而且回调里**不带屏**。
    const MAIN: Rect = [0.0, 0.0, 1440.0, 900.0];
    const WANT: Rect = [300.0, 538.0, 236.0, 358.0];

    #[test]
    fn system_callback_without_screen_top_edge_can_still_enter_menu_bar_strip() {
        assert_eq!(constrained_y(true, WANT, 512.0, None, &[MAIN]), 538.0);
    }

    #[test]
    fn system_callback_without_screen_higher_than_physical_top_only_pressed_to_physical_top() {
        let want = [300.0, 597.4, 236.0, 358.0];
        assert_eq!(constrained_y(true, want, 512.0, None, &[MAIN]), 542.0);
    }

    #[test]
    fn two_stacked_screens_top_edge_uses_screen_holding_most_of_panel() {
        let upper = [0.0, 900.0, 1440.0, 900.0];
        // 身子在下面那块，头顶探过了交界：压在下面那块的上沿
        let low = [300.0, 600.0, 236.0, 358.0];
        assert_eq!(constrained_y(true, low, 512.0, None, &[MAIN, upper]), 542.0);
        // 在上面那块的菜单栏那一条：按上面那块的上沿放行
        let high = [300.0, 1438.0, 236.0, 358.0];
        assert_eq!(constrained_y(true, high, 1412.0, None, &[MAIN, upper]), 1438.0);
    }

    #[test]
    fn system_callback_with_screen_uses_the_screen_it_carries() {
        assert_eq!(constrained_y(true, WANT, 512.0, Some(MAIN), &[MAIN]), 538.0);
    }

    #[test]
    fn when_not_released_or_no_screen_recognized_use_system_value() {
        assert_eq!(constrained_y(false, WANT, 512.0, Some(MAIN), &[MAIN]), 512.0);
        assert_eq!(constrained_y(false, WANT, 512.0, None, &[MAIN]), 512.0);
        assert_eq!(constrained_y(true, WANT, 512.0, None, &[]), 512.0);
        let off = [3000.0, 538.0, 236.0, 358.0];
        assert_eq!(constrained_y(true, off, 512.0, None, &[MAIN]), 512.0);
    }

    #[test]
    fn system_placed_higher_originally_uses_system_value() {
        assert_eq!(constrained_y(true, WANT, 560.0, Some(MAIN), &[MAIN]), 560.0);
    }
}
