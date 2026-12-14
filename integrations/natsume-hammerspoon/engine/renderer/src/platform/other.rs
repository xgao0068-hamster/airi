//! 非 Mac 的兜底：只用 winit 能做到的（没测过；Windows 宿主时换成专门的模块：WS_EX_NOACTIVATE 窗口、
//! WS_EX_TRANSPARENT 切换穿透、气泡另开一个 acrylic 窗口，见 去网页方案 第 5、6 节）。
//! 这里不收输入、没有毛玻璃：接口和 mac.rs 一样，做不到的是空操作。

use std::sync::Arc;

use natsume_render::backing::Backing;
use natsume_render::hit::{Hit, HitShape};
use winit::dpi::{LogicalPosition, LogicalSize};
use winit::event_loop::{ActiveEventLoop, EventLoopBuilder, EventLoopProxy};
use winit::window::{Window, WindowLevel};

use crate::transport::Ev;

pub fn configure_event_loop<T: 'static>(_b: &mut EventLoopBuilder<T>) {}

pub struct NativeWindow {
    window: Arc<Window>,
    configured: Backing,
}

impl NativeWindow {
    pub fn new(el: &ActiveEventLoop, _proxy: EventLoopProxy<Ev>) -> Result<Self, String> {
        let attrs = Window::default_attributes()
            .with_title("夏目")
            .with_decorations(false)
            .with_transparent(true)
            .with_resizable(false)
            .with_active(false)
            .with_visible(false)
            .with_inner_size(LogicalSize::new(200.0, 240.0))
            .with_position(LogicalPosition::new(0.0, 0.0));
        let window = Arc::new(el.create_window(attrs).map_err(|e| format!("开窗口失败：{e}"))?);
        let _ = window.set_cursor_hittest(false);
        window.set_window_level(WindowLevel::AlwaysOnTop);
        let configured = Backing::new([200.0, 240.0], window.scale_factor());
        Ok(NativeWindow { window, configured })
    }

    pub fn create_surface(&self, instance: &wgpu::Instance) -> Result<wgpu::Surface<'static>, String> {
        instance.create_surface(self.window.clone()).map_err(|e| format!("建 surface 失败：{e}"))
    }

    pub fn backing(&self) -> Backing {
        let k = self.window.scale_factor();
        let s = self.window.inner_size();
        Backing::new([s.width as f64 / k, s.height as f64 / k], k)
    }

    pub fn configured(&self) -> Backing {
        self.configured
    }

    pub fn surface_configured(&mut self, b: Backing) {
        self.configured = b;
    }

    pub fn set_anchor(&mut self, _left: bool) {}

    pub fn set_hold_last_frame(&mut self, _on: bool) {}

    pub fn will_present(&mut self) -> Option<String> {
        self.window.pre_present_notify();
        None
    }

    pub fn backing_report(&self) -> serde_json::Value {
        let b = self.backing();
        serde_json::json!({"window": b.points, "backingScale": b.scale, "configured": {"points": self.configured.points, "scale": self.configured.scale}})
    }

    pub fn trace(&self, _what: &str) {}

    pub fn set_level(&self, _level: Option<i64>, _above: bool) {}

    /// 空间行为（Mac 才有桌面空间）：空操作
    pub fn set_spaces(&mut self, _stay: bool) {}

    pub fn window_number(&self) -> Option<i64> {
        None
    }

    /// 面板顶边能不能进菜单栏那一条（Mac 才有）：空操作
    pub fn set_top_free(&self, _on: bool) {}

    pub fn set_frame(&mut self, x: f64, y: f64, w: f64, h: f64) -> [f64; 2] {
        self.window.set_outer_position(LogicalPosition::new(x, y));
        let _ = self.window.request_inner_size(LogicalSize::new(w, h));
        [x, y]
    }

    pub fn show(&self, on: bool) {
        self.window.set_visible(on);
    }

    pub fn set_glass(&mut self, _rect: Option<[f64; 4]>) {}

    pub fn order_above(&self, _n: i64) {}

    pub fn set_present_with_transaction(&mut self, _on: bool) {}

    pub fn set_alpha(&self, _a: f64) {}

    pub fn watch_pointer(&self, _on: bool) {}
    pub fn set_input(&self, _on: bool) {}

    pub fn set_hit_shape(&self, _f: impl FnOnce(&mut HitShape)) {}

    pub fn cursor_near(&self) -> bool {
        false
    }

    pub fn track(&self, _want_point: bool) -> Option<[f64; 2]> {
        None
    }

    pub fn hit_at(&self, _x: f64, _y: f64) -> (Hit, bool, f64) {
        (Hit::None, false, 0.0)
    }
}

pub fn reduce_motion() -> bool {
    false
}

pub fn release_free_memory() -> usize {
    0
}

pub fn gpu_allocated(_device: &wgpu::Device) -> Option<u64> {
    None
}
pub fn drag_windows() -> Option<Vec<serde_json::Value>> { None }
