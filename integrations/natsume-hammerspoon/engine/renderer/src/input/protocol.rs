//! 输入层·协议消息：Lua → 渲染器、渲染器 → Lua，一行一个 JSON（走 Unix 域套接字，手测时走标准输入/输出）。
//! 字段说明见 `engine/render-protocol.md`。传输在 bin 的 transport.rs。

use serde::{Deserialize, Serialize};

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum In {
    /// 读单入口封装（宿主入口.local.json），取出全部图（压缩态），回 `ready`。
    Load {
        pack: String,
        /// 去网页（`--shell`）：外壳配置 shell.json 的路径
        #[serde(default)]
        shell: Option<String>,
    },
    /// 夏目窗口的屏幕框（Hammerspoon 屏幕坐标：主屏左上原点，单位点）和层级（直接用）。
    /// `canvas` 只给 播放 模式用：画布在窗口里的矩形 [x, y, w, h]（点），没带沿用上次。
    Window {
        x: f64,
        y: f64,
        w: f64,
        h: f64,
        #[serde(default)]
        level: Option<i64>,
        #[serde(default)]
        canvas: Option<[f64; 4]>,
        /// 去网页：排在这个系统窗口号的窗口正上方
        #[serde(default)]
        above: Option<i64>,
        #[serde(rename = "followPointer", default)]
        follow_pointer: bool,
        #[serde(rename = "bubbleBelow", default)]
        bubble_below: f64,
        /// 留在原桌面（#152 第二步）：true = 不加入所有桌面、全屏应用里不出现；没带 = false = 照旧加入所有桌面
        #[serde(rename = "stayDesktop", default)]
        stay_desktop: bool,
    },
    /// 装动作引擎（要先 load 带外壳配置）：启用名单、反馈表原文
    Install {
        #[serde(rename = "enabled", default)]
        enabled: serde_json::Value,
        #[serde(rename = "feedbackTable", default)]
        feedback: serde_json::Value,
    },
    /// 调试 / 检查用：回 {"type":"status","status": 接口状态()}
    Status,
    /// Lua 正在等探头或碰光标，复用平台的近窗移动监听。
    #[serde(rename = "watchPointer")]
    WatchPointer { on: bool },
    #[serde(rename = "dragWindows")]
    DragWindows { request: u64 },
    /// 测试用（验收的 Node 小桥，代替真鼠标和系统设置）：`input` = click / rightClick / down / wheel（y 是人物框高度比例，
    /// alt、dy 给滚轮），或 `reduced` = 减弱动态开关
    Test {
        #[serde(default)]
        input: Option<String>,
        #[serde(default)]
        y: f64,
        #[serde(default)]
        alt: bool,
        #[serde(default)]
        dy: f64,
        #[serde(default)]
        reduced: Option<bool>,
    },
    /// 网页 `window.natsume.<fn>(arg)` 的替身（去网页方案 9.1），交给外壳
    Natsume {
        #[serde(rename = "fn")]
        func: String,
        #[serde(default)]
        arg: serde_json::Value,
    },
    Show,
    Hide,
    Quit,
}

#[derive(Debug, Serialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum Out {
    Ready { images: usize },
    /// 致命：包装不上、GPU 不可用、窗口建不起来、宿主引擎装不上（Lua 退回网页）
    Error { why: String },
    /// 不致命：看不懂的行、未知内部段、算某一帧失败……（Lua 只记日志，照常画）
    Warn { why: String },
    Metrics {
        /// 这段时间画了几帧
        frames: u64,
        /// 秒
        seconds: f64,
        /// 每帧 CPU 端（组缓冲 + 编码 + 提交）平均毫秒
        render_ms: f64,
        /// 收到但没法画的 frame 消息数（还没 load、缺 view）
        frames_ignored: u64,
        /// 收到并交给核心算的帧数、核心每帧平均毫秒（含转成绘制项）
        frames_computed: u64,
        core_ms: f64,
        /// 核心说和上一帧完全一样、没交给渲染器的帧数
        frames_unchanged: u64,
        /// 判过的帧 / 其中因为肉眼无差而跳过的帧
        frames_seen: u64,
        frames_skipped: u64,
        texture_bytes: usize,
        resident_textures: usize,
        /// Metal 的 currentAllocatedSize（贴图、缓冲等明确分配的显存）；别的平台没有
        #[serde(skip_serializing_if = "Option::is_none")]
        gpu_allocated: Option<u64>,
        /// 去网页：这段时间调了外壳几次（Shell::frame；停住待机时按 wake_at 睡，约 30 次/秒）
        #[serde(skip_serializing_if = "Option::is_none")]
        shell_frames: Option<u64>,
        /// 本采样窗口内，事件循环因定时截止醒来的次数、实际推进雨丝的帧数。
        timer_wakes: u64,
        rain_frames: u64,
    },
}

impl Out {
    /// 一行 JSON（带换行）。
    pub fn line(&self) -> Vec<u8> {
        let mut v = serde_json::to_vec(self).unwrap_or_default();
        v.push(b'\n');
        v
    }
}
