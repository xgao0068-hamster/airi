//! 输入层：把外部数据转成 `frame::Item` / `frame::View`。渲染层只认这两个类型。
//! - `dump`：JS 引擎的转储（现在）。
//! - `pointer`：鼠标原始事件和临时判定（shell::input 接上前）。
//! - `protocol`：Lua 发来的消息。frame 消息由 `core` 经 natsume_core 算成绘制项。

pub mod core;
pub mod dump;
pub mod pointer;
pub mod protocol;
