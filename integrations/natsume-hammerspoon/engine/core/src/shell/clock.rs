//! 页面时钟（宿主页 语音助手/走路阶段/控制/驱动.js 的 NatsumeClock）：状态机、旧驱动、口型、眨眼共用。由 requestAnimationFrame 推进（每次最多 100 毫秒），
//! 内部按 1/60 秒一小步：先跑到期的定时器（按到期时刻；跑的时候「基」= 它的到期时刻，链式定时器从这里起算，不累积迟到），
//! 再跑每帧监听。这里只放数据，跑的时候由 `Shell` 按任务分派（定时器和监听不是闭包，是 [`Task`] / 驱动编号）。
use super::Task;

pub(crate) struct Timer {
    pub id: u64,
    pub due: f64,
    pub task: Task,
    pub cancelled: bool,
}

pub(crate) struct Clock {
    pub t: f64,
    pub step: f64,
    pub timers: Vec<Timer>,
    /// 每帧监听（连续手臂驱动）：驱动编号，按登记次序
    pub listeners: Vec<u64>,
    /// 正在跑的定时器的到期时刻（之后() 从这里起算）
    pub base: Option<f64>,
    /// 上一次 requestAnimationFrame 的时刻
    pub last: Option<f64>,
    next: u64,
}

impl Clock {
    pub fn new() -> Clock {
        Clock { t: 0.0, step: 1000.0 / 60.0, timers: vec![], listeners: vec![], base: None, last: None, next: 0 }
    }
    /// 之后(ms, fn)
    pub fn after(&mut self, ms: f64, task: Task) -> u64 {
        self.next += 1;
        let due = self.base.unwrap_or(self.t) + ms;
        self.timers.push(Timer { id: self.next, due, task, cancelled: false });
        self.next
    }
    /// 取消（同 JS 的 x.取消 = true：已经取出来要跑的那一批里的照跑）
    pub fn cancel(&mut self, id: u64) {
        if let Some(t) = self.timers.iter_mut().find(|t| t.id == id) {
            t.cancelled = true;
        }
    }
    /// 一小步：时间往前 d，取出到期的一批（按到期时刻稳定排序），没到期、没取消的留下
    pub fn take_due(&mut self, d: f64) -> Vec<(f64, Task)> {
        self.t += d;
        let t = self.t;
        let mut due = vec![];
        let mut keep = vec![];
        for x in std::mem::take(&mut self.timers) {
            if x.cancelled {
                continue;
            }
            if x.due <= t + 1e-9 {
                due.push((x.due, x.task));
            } else {
                keep.push(x);
            }
        }
        self.timers = keep;
        due.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal));
        due
    }
    /// 下一个到期时刻（渲染器空闲时按它睡）
    pub fn next_due(&self) -> Option<f64> {
        self.timers.iter().filter(|t| !t.cancelled).map(|t| t.due).fold(None, |a, b| Some(a.map_or(b, |a: f64| a.min(b))))
    }
}
