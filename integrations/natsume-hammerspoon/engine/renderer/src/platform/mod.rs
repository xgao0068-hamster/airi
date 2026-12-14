//! 平台窗口层：每个平台一个模块，提供同样的 `NativeWindow` 和几个函数。现在只有 Mac；Windows 以后加 `windows.rs` 并列，`other.rs` 是只靠 winit 的兜底。
//!
//! - `configure_event_loop`：程序类型（Mac：Accessory，无 Dock 图标、不抢前台）
//! - `NativeWindow`：夏目的窗口（Mac：不激活面板）——建 surface、按 Hammerspoon 坐标摆窗、层级、显示 / 隐藏、
//!   气泡毛玻璃、收输入、按命中形状切穿透（事件经 `transport::Ev` 交给主循环）
//! - `gpu_allocated(device)`：Metal 明确分配的显存字节（metrics 用）
//! - `release_free_memory()`：读包后把 malloc 留着的空闲页还给系统（Mac：malloc_zone_pressure_relief）

#[cfg(target_os = "macos")]
mod mac;
#[cfg(target_os = "macos")]
pub use mac::*;

#[cfg(not(target_os = "macos"))]
mod other;
#[cfg(not(target_os = "macos"))]
pub use other::*;
