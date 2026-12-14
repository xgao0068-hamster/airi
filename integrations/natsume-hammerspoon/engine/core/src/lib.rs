//! natsume_core：夏目动作引擎。行为的规格是 `compare/golden/`（`compare/regress.sh`），说明见 `compare-readme.md`。
//!
//! - 计算：资源解包（[`resource`]）、装包编译（[`pack`]）、求姿态（[`sampler`]）、五官（[`face`]）、参数绑定（[`params`]）、
//!   几何和投影蒙皮（[`geometry`]、[`projected`]）、内部段（[`model`]）、每帧快速路径（[`engine`]）；
//! - 播放调度（[`play`]）：播放器、动作集调度（Runtime）、取消接续、宿主引擎（接口 1）和帧循环；
//! - 宿主外壳（[`shell`]）：去网页后原来宿主页里的状态机、口型 / 眨眼、气泡、输入判定，装着宿主引擎；
//! - 给美术工具的 WASM 绑定（[`wasm`]，`nmw_*`）；原生渲染器按 Rust 库直接用上面这些。
//!
//! 不含：渲染（在 `renderer/`）、动作集 / 骨骼包的完整格式校验、制作侧的约束 / 诊断 / 可见性工具。
//! 不依赖 objc / Metal / 窗口；可编到 wasm32-unknown-unknown。
//!
//! ```ignore
//! let res = natsume_core::Resource::from_slice(&bytes)?;
//! let model = natsume_core::Model::new(res.pack)?;
//! let pose = model.sample("姿势.候命.停住", 1200.0, &Default::default(), None)?;
//! let items = model.drawables(&pose, None)?;
//! ```

pub mod canon;
pub mod engine;
pub mod face;
pub mod geometry;
pub mod jsmath;
pub mod mapped;
pub mod math;
pub mod model;
pub mod pack;
pub mod pack_keys;
pub mod params;
pub mod play;
pub mod projected;
pub mod resource;
pub mod sampler;
pub mod shell;
mod stream;
pub mod wasm;

pub use face::{FaceConfig, Fallback};
pub use engine::{Clip, FrameEngine, RedrawThreshold};
pub use geometry::{DrawFrame, DrawItem, DrawKind, StaticGeometry};
pub use model::{ClipRef, Drawable, InternalClip, Model, Pose, ReverseSample, SourceSample};
pub use pack::Pack;
pub use params::ParameterState;
pub use resource::Resource;

/// 引擎错误：文字与 JS 抛出的 Error.message 一致（能对上的地方）
#[derive(Clone, Debug, PartialEq)]
pub struct Error(pub String);
impl Error {
    pub fn new(m: impl Into<String>) -> Error {
        Error(m.into())
    }
}
impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for Error {}
pub type Result<T> = std::result::Result<T, Error>;
