//! 夏目原生渲染器：wgpu 照 动作引擎/render.js 画夏目（外壳、窗口、输入在 bin 里，见 app.rs）。
//!
//! 分层（上层只用下层的类型）：
//! - [`frame`]：帧数据类型 `Item` / `View`，和来源无关。
//! - [`input`]：输入层，JS 转储 / 协议消息 → `frame`。
//! - [`assets`]：资源层，图从包文件按需读、解码、预乘。
//! - [`render`]：渲染层（wgpu，平台无关），`Renderer::render(items, view, target)`。
//! - [`change`]：帧变化判断，肉眼无差就不画。
//! - [`text`]：气泡文字（排版、断行、画进位图；Mac 用 Core Text）。
//! - [`hit`]：按人物像素判命中（命中图查 alpha、气泡整块挡）。
//! - [`backing`]：画面图层的几何（窗口点尺寸、倍率、drawable 像素一次取样；图层大小跟正在显示的纹理走）。
//!
//! 平台窗口（Mac 专有）和传输（套接字 / 标准输入）在程序 `natsume-render` 里（src/app.rs、src/platform/、src/transport.rs）。

pub mod assets;
pub mod backing;
pub mod change;
pub mod frame;
pub mod hit;
pub mod input;
pub mod render;
pub mod text;

pub use frame::{Back, Clip, Item, Mix, Projected, View};
pub use render::{Gpu, RenderOptions, Renderer, Stats, Target};
