use std::time::{Duration, Instant};

/// 扶边坐：窗口里现在含着的下伸量（1 倍点）和还没生效的新下伸量。
///
/// 外壳报 sit ready（带 下伸）/ out / no，Lua 马上按它改窗口大小；渲染器等那条 window 来了才换（最多等 `WAIT`），
/// 人物框底 = 窗口底 − ⌈下伸·k⌉ 就一直和窗口对得上，不管外壳的 view 和 Lua 的 window 谁先到。
/// 坐着被拎起有过渡段时（sit out 带「过渡」），窗口要到过渡段播完才缩，下伸也要留到那一刻（PRO-563）：
/// 过渡段里 Lua 只按鼠标发水平跟手的 window（高度不变），它们不能换下伸；等引擎报 lead bridged、
/// Lua 先发 sitDone 再缩窗口，渲染器收到这条 sitDone，之后第一条 window（缩窗口那条）才把下伸和窗高一起换。
/// 放在 sitDone 而不放在 lead bridged：bridged 发出到 Lua 收到之间，Lua 还可能再发一条高度没变的跟手 window。
#[derive(Default)]
pub(crate) struct SitExt {
    /// 窗口里现在含着的下伸量（1 倍点）
    pub(crate) ext: f64,
    pending: Option<Pending>,
}

/// 等着换的下伸：`hold` 为真是在等 Lua 的 sitDone（过渡段里的 sit out），期间的 window 都不换；
/// 为假是在等下一条 window。`since` 是当前这一段等待的起点。
#[derive(Clone, Copy)]
struct Pending {
    ext: f64,
    since: Instant,
    hold: bool,
}

/// 等 Lua 的 window 最多多久：Lua 卡住或没在改窗口时，到点照外壳的换
pub(crate) const WAIT: Duration = Duration::from_millis(1000);

/// 过渡段里的 sit out 之后，最多等 sitDone 多久（过渡段约 0.4 秒，中途松手当场报）：到点按没等到处理，免得钉住的画面留着不放
pub(crate) const HOLD_MAX: Duration = Duration::from_millis(5000);

impl SitExt {
    /// 外壳发给 Lua 的一条消息（`kind` = type，`state`，sit ready 的 `下伸`，sit out 有没有带「过渡」）：按它定下伸什么时候换。
    pub(crate) fn on_message(&mut self, kind: Option<&str>, state: Option<&str>, ext: Option<f64>, transition: bool, now: Instant) {
        match (kind, state) {
            (Some("sit"), Some("ready")) => self.pending = Some(Pending { ext: ext.unwrap_or(0.0), since: now, hold: false }),
            (Some("sit"), Some("out")) => self.pending = Some(Pending { ext: 0.0, since: now, hold: transition }),
            (Some("sit"), Some("no")) => self.pending = Some(Pending { ext: 0.0, since: now, hold: false }),
            _ => {}
        }
    }

    /// Lua 发来 sitDone（缩窗口那条 window 紧跟在它后面）：在等 sitDone 的下伸，改成等下一条 window。
    pub(crate) fn on_sit_done(&mut self, now: Instant) {
        if let Some(p) = &mut self.pending {
            if p.hold {
                p.hold = false;
                p.since = now;
            }
        }
    }

    /// Lua 的一条 window 到了：等着 window 的下伸就换上，返回有没有换。还在等 sitDone 的不换。
    pub(crate) fn on_window(&mut self) -> bool {
        match self.pending {
            Some(p) if !p.hold => {
                self.pending = None;
                self.ext = p.ext;
                true
            }
            _ => false,
        }
    }

    /// 到点了：等 sitDone 超过 `HOLD_MAX` 的改成等 window（再等 `WAIT`）；等 window 超过 `WAIT` 的照外壳的换。返回有没有换。
    pub(crate) fn on_tick(&mut self, now: Instant) -> bool {
        let Some(p) = &mut self.pending else { return false };
        if p.hold {
            if now.duration_since(p.since) >= HOLD_MAX {
                p.hold = false;
                p.since = now;
            }
            return false;
        }
        if now.duration_since(p.since) >= WAIT {
            self.ext = p.ext;
            self.pending = None;
            return true;
        }
        false
    }

    /// 还在等时，到点要醒的时刻
    pub(crate) fn deadline(&self) -> Option<Instant> {
        self.pending.map(|p| p.since + if p.hold { HOLD_MAX } else { WAIT })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sit(s: &mut SitExt, state: &str, ext: Option<f64>, transition: bool, t: Instant) {
        s.on_message(Some("sit"), Some(state), ext, transition, t);
    }

    fn lead(s: &mut SitExt, state: &str, t: Instant) {
        s.on_message(Some("lead"), Some(state), None, false, t);
    }

    /// 坐稳：窗口里已经含着 76 点下伸
    fn seated() -> (SitExt, Instant) {
        let t = Instant::now();
        let mut s = SitExt::default();
        sit(&mut s, "ready", Some(76.0), false, t);
        assert!(s.on_window());
        assert_eq!(s.ext, 76.0);
        (s, t)
    }

    #[test]
    fn after_settling_seated_reach_swaps_only_when_window_arrives() {
        let t = Instant::now();
        let mut s = SitExt::default();
        sit(&mut s, "ready", Some(76.0), false, t);
        assert_eq!(s.ext, 0.0, "window 没到，窗口里还没有这份下伸");
        assert!(s.on_window());
        assert_eq!(s.ext, 76.0);
        assert!(!s.on_window(), "换过了就没有等着的了");
    }

    #[test]
    fn stand_up_sit_out_without_transition_releases_reach_at_next_window() {
        let (mut s, t) = seated();
        sit(&mut s, "out", None, false, t);
        assert!(s.on_window());
        assert_eq!(s.ext, 0.0);
    }

    // PRO-563 黑盒 6b70d4bb：坐着拖起，sit out 带「过渡」，窗口高度要保持 358 到缩窗口那一刻。
    // 过渡期间 Lua 只按鼠标水平跟手发 window（高度不变）：这几条 window 不能把下伸放掉，否则人物框 y = 窗高 − 0 − 框高
    // 先往下跳一个下伸（约 76 点），缩窗口时再往上跳回来。
    #[test]
    fn sit_out_during_transition_does_not_release_reach_horizontal_follow_window_does_not_swap_reach() {
        let (mut s, t) = seated();
        sit(&mut s, "out", None, true, t);
        for _ in 0..3 {
            assert!(!s.on_window(), "过渡段里的 window 只是水平跟手，高度没变");
            assert_eq!(s.ext, 76.0, "下伸要留到缩窗口");
        }
        assert!(!s.on_tick(t + WAIT * 2), "过渡段播多久都不能被 1 秒的兜底放掉");
        assert_eq!(s.ext, 76.0);
        assert_eq!(s.deadline(), Some(t + HOLD_MAX), "只有 sitDone 的兜底");
    }

    // bridged 发出到 Lua 收到之间，Lua 还会发高度没变的跟手 window：bridged 本身不放下伸，只有 sitDone 之后那条 window 放
    #[test]
    fn lead_bridged_keeps_down_reach_then_first_window_after_sit_done_swaps_reach_and_window_height() {
        let (mut s, t) = seated();
        sit(&mut s, "out", None, true, t);
        lead(&mut s, "bridged", t);
        assert!(!s.on_window(), "bridged 之后、Lua 还没收到前的跟手 window，高度仍是 358");
        assert_eq!(s.ext, 76.0);
        s.on_sit_done(t);
        assert_eq!(s.ext, 76.0, "sitDone 本身也没改窗口");
        assert!(s.on_window(), "紧跟 sitDone 的缩窗口那条");
        assert_eq!(s.ext, 0.0);
        assert!(!s.on_window());
    }

    #[test]
    fn sit_done_never_comes_releases_as_fallback() {
        let (mut s, t) = seated();
        sit(&mut s, "out", None, true, t);
        assert!(!s.on_tick(t + HOLD_MAX / 2));
        assert_eq!(s.ext, 76.0);
        assert!(!s.on_tick(t + HOLD_MAX), "到点只是改成「下一条 window 就放」，再等 WAIT");
        assert_eq!(s.deadline(), Some(t + HOLD_MAX + WAIT));
        assert!(s.on_tick(t + HOLD_MAX + WAIT));
        assert_eq!(s.ext, 0.0);
    }

    #[test]
    fn sit_done_then_lua_window_never_comes_releases_as_fallback_after_1s() {
        let (mut s, t) = seated();
        sit(&mut s, "out", None, true, t);
        s.on_sit_done(t);
        assert!(!s.on_tick(t + WAIT / 2));
        assert_eq!(s.deadline(), Some(t + WAIT));
        assert!(s.on_tick(t + WAIT));
        assert_eq!(s.ext, 0.0);
    }

    #[test]
    fn sit_done_and_lead_bridged_while_not_waiting_leave_reach_alone() {
        let (mut s, t) = seated();
        s.on_sit_done(t);
        lead(&mut s, "bridged", t);
        assert!(!s.on_window());
        assert_eq!(s.ext, 76.0);
        let mut s = SitExt::default();
        s.on_sit_done(t);
        lead(&mut s, "bridged", t);
        assert!(!s.on_window());
        assert_eq!(s.ext, 0.0);
    }

    #[test]
    fn repeated_sit_done_swaps_only_once() {
        let (mut s, t) = seated();
        sit(&mut s, "out", None, true, t);
        s.on_sit_done(t);
        s.on_sit_done(t);
        assert!(s.on_window());
        assert!(!s.on_window());
        assert_eq!(s.ext, 0.0);
    }

    #[test]
    fn sit_again_during_transition_new_ready_overrides_reach_waiting_to_release() {
        let (mut s, t) = seated();
        sit(&mut s, "out", None, true, t);
        sit(&mut s, "ready", Some(60.0), false, t);
        s.on_sit_done(t);
        assert!(s.on_window());
        assert_eq!(s.ext, 60.0, "已经是新一轮的下伸，旧的 sitDone 不能把它放掉");
    }
}
