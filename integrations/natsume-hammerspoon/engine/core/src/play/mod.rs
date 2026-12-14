//! 播放调度：播放器、动作集调度、取消接续、宿主引擎（接口 1，见 hammerspoon/plugins/natsume/action-engine-command-interface.md）和挂载的帧循环 / 视图。
//!
//! 分层（每层只认下一层的数据类型）：
//! - [`player`]：播放器——当前段、时间推进、循环、事件、走路序列、世界位置、自动眨眼；
//! - [`runtime`]：动作集调度——动作 / 姿势路线、等待意图、取消、参数覆盖；
//! - [`cancel`]：取消接续规划——生成内部段；
//! - [`catalog`]：动作目录——查表、参数绑定选段、宿主能不能播；
//! - [`host`] + [`listen`]：宿主引擎——接口 1 的指令和回报、帧循环、视图、倾听预算；宿主抽象成 [`host::Host`] trait。
//!
//! 时间只由宿主每帧 `tick(now)` 推进，不读墙钟；随机数、时钟都从 Host 来，所以同一串输入结果确定。
pub mod cancel;
pub mod catalog;
pub mod host;
pub mod listen;
mod paste;
mod preview;
pub mod player;
pub mod runtime;

#[cfg(test)]
pub(crate) mod tests;
