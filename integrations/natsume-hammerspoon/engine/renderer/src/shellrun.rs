//! 去网页：外壳（`natsume_core::shell`）在渲染器进程里跑（`--shell` 模式）。
//!
//! 外壳 = 宿主页除画面以外的全部：页面状态机、口型眨眼、气泡逻辑和念完再收、输入判定、身体布局；里面装着动作引擎。
//! 这里是它要的宿主环境（`ShellEnv`）和驱动它的几样小东西；画、窗口、命中在 app.rs。
//!
//! 帧率：外壳的时间模型是 60 帧（`Shell::frame` = 网页的 requestAnimationFrame）。但大多数显示帧什么都不做：
//! 停住时引擎按 holdFrameMs 降帧（约 30 帧推进一次），页面时钟只有眨眼、口型这类定时器。所以按 `Shell::wake_at`
//! （下一次 frame 最早有事做的时刻）睡，醒来的时刻对齐到「上次调用 + 整数个 1/60 秒」的格子上——
//! 和每个显示帧都调的结果一样（跳过的那些调用本来就什么都不做），停住待机时每秒调用从 60 次降到约 30 次。
//! 指令、输入、Lua 消息来了照旧立刻调外壳（app.rs），之后重新按 wake_at 排。

use std::cell::Cell;
use std::rc::Rc;
use std::time::{Duration, Instant};

use natsume_core::shell::{Shell, ShellEnv};
use natsume_render::text::{self, TextBackend};

/// 外壳的帧间隔（60 帧/秒，同网页 requestAnimationFrame）
pub const FRAME: Duration = Duration::from_nanos(16_666_667);

/// 外壳的宿主环境
pub struct Env {
    /// 单调时钟的起点（`now` = 从这里起的毫秒）
    pub t0: Instant,
    /// 窗口倍率（换屏时 app 更新）
    pub dpr: Rc<Cell<f64>>,
    page: u64,
    engine: u64,
    /// 验收用（环境变量 NATSUME_SHELL_LCG=1）：随机数换成和对照参考端一样的两条 LCG（页面 777、引擎 12345），眨眼时刻才对得上
    lcg: bool,
    text: Box<dyn TextBackend>,
}

impl Env {
    pub fn new(t0: Instant, dpr: Rc<Cell<f64>>, text: Box<dyn TextBackend>) -> Self {
        // 两条随机数（页面眨眼、引擎挑反馈）各自一个种子；不要求可重现
        let seed = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(1) | 1;
        if std::env::var_os("NATSUME_SHELL_LCG").is_some() {
            return Env { t0, dpr, page: 777, engine: 12345, lcg: true, text };
        }
        Env { t0, dpr, page: seed, engine: seed.rotate_left(29) ^ 0x9e37_79b9_7f4a_7c15, lcg: false, text }
    }
}

/// 对照参考端的 LCG（u32：s = s·1664525 + 1013904223，取 s / 2³²）
fn lcg(s: &mut u64) -> f64 {
    *s = (*s as u32).wrapping_mul(1_664_525).wrapping_add(1_013_904_223) as u64;
    *s as f64 / 4_294_967_296.0
}

/// xorshift64* → [0, 1)
fn next(s: &mut u64) -> f64 {
    *s ^= *s >> 12;
    *s ^= *s << 25;
    *s ^= *s >> 27;
    (s.wrapping_mul(0x2545_f491_4f6c_dd1d) >> 11) as f64 / (1u64 << 53) as f64
}

impl ShellEnv for Env {
    fn now(&mut self) -> f64 {
        self.t0.elapsed().as_secs_f64() * 1000.0
    }
    fn wall(&mut self) -> f64 {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64() * 1000.0).unwrap_or(0.0)
    }
    fn local_hm(&mut self) -> (u32, u32) {
        local_time()
    }
    fn page_random(&mut self) -> f64 {
        if self.lcg { lcg(&mut self.page) } else { next(&mut self.page) }
    }
    fn engine_random(&mut self) -> f64 {
        if self.lcg { lcg(&mut self.engine) } else { next(&mut self.engine) }
    }
    /// 第 2 步的排版（和 WKWebView 断行一致、尺寸差 ≤ 1 点）
    fn measure_bubble(&mut self, s: &str) -> (f64, f64) {
        let l = text::layout_bubble(self.text.as_ref(), s);
        (l.width, l.height)
    }
    fn device_pixel_ratio(&self) -> f64 {
        self.dpr.get()
    }
    fn reduced_motion(&self) -> bool {
        crate::platform::reduce_motion()
    }
}

/// 跑着的外壳
pub struct ShellRun {
    pub sh: Shell,
    pub t0: Instant,
    pub dpr: Rc<Cell<f64>>,
    /// 下一次调 `frame` 的时刻、上一次调 `frame` 的时刻（排下一次时按它对齐 60 帧格子）
    pub next: Instant,
    pub last_frame: Option<Instant>,
    /// 上次画外壳用的 view（变了才动窗口、气泡）
    pub view: Option<natsume_core::shell::View>,
    /// 布局常数（人物框 118×141、泡距 8、泡宽 340）
    pub layout: natsume_core::shell::config::Layout,
    /// 扶边坐的下伸量：窗口里现在含着的那份、等 window 来了才换的那份（见 sit_ext.rs）
    pub(crate) sit: crate::sit_ext::SitExt,
}

impl ShellRun {
    /// 这一帧做完后（`now` = 这次调 frame 的时刻），下一次什么时候再调：按 `wake_at` 对齐到 60 帧格子，最多睡 1 秒
    pub fn schedule(&mut self, now: Instant) {
        self.last_frame = Some(now);
        // NATSUME_NO_WAKE=1：旧排法（引擎在播就每个显示帧都调，否则按 next_due 睡），量待机 CPU 对照用
        if std::env::var_os("NATSUME_NO_WAKE").is_some_and(|v| !v.is_empty()) {
            if self.sh.needs_frame() {
                self.next = (self.next + FRAME).max(now);
                return;
            }
            let (page, timeout) = self.sh.next_due();
            let mut t = now + Duration::from_secs(1);
            if let Some(ms) = page {
                t = t.min(now + Duration::from_secs_f64(ms.max(0.0) / 1000.0));
            }
            if let Some(due) = timeout {
                t = t.min(self.t0 + Duration::from_secs_f64(due.max(0.0) / 1000.0));
            }
            self.next = t.max(now + Duration::from_millis(1));
            return;
        }
        let base = now.duration_since(self.t0).as_secs_f64() * 1000.0;
        let frame_ms = FRAME.as_secs_f64() * 1000.0;
        let k = match self.sh.wake_at() {
            None => (1000.0 / frame_ms).ceil(),
            Some(w) => ((w - base) / frame_ms).ceil().clamp(1.0, (1000.0 / frame_ms).ceil()),
        };
        self.next = now + FRAME.mul_f64(k);
    }
}

/// 本机的时、分（气泡时间头、引擎的电子钟）
pub fn local_time() -> (u32, u32) {
    #[cfg(unix)]
    unsafe {
        let t = libc::time(std::ptr::null_mut());
        let mut tm: libc::tm = std::mem::zeroed();
        if !libc::localtime_r(&t, &mut tm).is_null() {
            return (tm.tm_hour as u32, tm.tm_min as u32);
        }
    }
    let s = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    (((s / 3600) % 24) as u32, ((s / 60) % 60) as u32)
}
