use std::time::{Duration, Instant};

const FRAME: Duration = Duration::from_millis(33);

#[derive(Default)]
pub(crate) struct RainClock {
    last: Option<Instant>,
}

impl RainClock {
    /// 无法画雨时撤掉截止；恢复的第一帧从当前时刻开始。
    pub(crate) fn deadline(&mut self, now: Instant, drawable: bool) -> Option<Instant> {
        if !drawable {
            self.last = None;
            return None;
        }
        Some(self.last.map_or(now, |last| (last + FRAME).max(now)))
    }

    /// 实际画出一帧时才推进雨丝，保留宿主页每步最多 0.1 秒的上限。
    pub(crate) fn advance(&mut self, now: Instant) -> f64 {
        self.last
            .replace(now)
            .map_or(0.0, |last| now.duration_since(last).as_secs_f64().min(0.1))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn occluded_rain_has_no_deadline_and_resumes_from_now() {
        let mut rain = RainClock::default();
        let start = Instant::now();
        assert_eq!(rain.deadline(start, false), None);
        assert_eq!(rain.deadline(start, true), Some(start));
        assert_eq!(rain.advance(start), 0.0);
        let next = start + FRAME;
        assert_eq!(rain.deadline(start, true), Some(next));
        assert_eq!(rain.advance(next), FRAME.as_secs_f64());

        let hidden = next + Duration::from_secs(1);
        assert_eq!(rain.deadline(hidden, false), None);
        let visible = hidden + Duration::from_secs(10);
        assert_eq!(rain.deadline(visible, false), None);
        assert_eq!(rain.deadline(visible, true), Some(visible));
        assert_eq!(rain.advance(visible), 0.0);
        assert_eq!(rain.deadline(visible, true), Some(visible + FRAME));
    }
}
