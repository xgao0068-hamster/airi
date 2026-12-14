//! 面板探针（去网页方案第 11 节第 6 条）：NSPanel（nonactivatingPanel）上接 wgpu surface，验证
//! 1 点它能收到 mouseDown（第一下就收到，acceptsFirstMouse）；2 点完前台应用不变、本进程不变成活动应用、面板不变成 key 窗口；
//! 3 wgpu 在面板的 view 上照常出图（每点一下换一个颜色，外面截图看颜色）。
//!
//! 不用 winit：winit 只会建 NSWindow（点了会激活本进程、抢走前台），所以这里直接用 objc2 建面板，
//! 自己的 NSView 子类收鼠标，把 view 当 AppKit 的 raw window handle 交给 wgpu。
//!
//! 跑法（短暂测试窗口，收到 2 下或 15 秒后自己退出）：tools/panel_probe.sh
//! 单独跑：cargo run --example panel_probe —— 起来后打印 `READY x y`（面板中心，Hammerspoon 坐标），
//! 每收到一下打印一行 `CLICK ...`，第 2 下后 0.8 秒退出。

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("只有 Mac 有 NSPanel");
}

#[cfg(target_os = "macos")]
fn main() {
    mac::main();
}

#[cfg(target_os = "macos")]
mod mac {
    use std::cell::RefCell;
    use std::ptr::NonNull;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::time::Duration;

    use objc2::rc::Retained;
    use objc2::{define_class, msg_send, MainThreadMarker, MainThreadOnly};
    use objc2_app_kit::{
        NSApplication, NSApplicationActivationPolicy, NSBackingStoreType, NSColor, NSEvent, NSPanel, NSScreen, NSView,
        NSWindowCollectionBehavior, NSWindowStyleMask, NSWorkspace,
    };
    use objc2_foundation::{NSPoint, NSRect, NSSize, NSTimer};
    use wgpu::rwh::{AppKitDisplayHandle, AppKitWindowHandle, RawDisplayHandle, RawWindowHandle};

    struct Gpu {
        device: wgpu::Device,
        queue: wgpu::Queue,
        surface: wgpu::Surface<'static>,
        /// 每种颜色一条管线（只画右半边：左半边留全透明，看透明像素上的点击会不会穿到下层）
        fills: Vec<wgpu::RenderPipeline>,
        size: (u32, u32),
    }

    fn fill_pipelines(device: &wgpu::Device, format: wgpu::TextureFormat) -> Vec<wgpu::RenderPipeline> {
        COLORS
            .iter()
            .map(|[r, g, b]| {
                let src = format!(
                    "@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {{
                        var p = array(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
                        return vec4f(p[i], 0.0, 1.0);
                    }}
                    @fragment fn fs() -> @location(0) vec4f {{ return vec4f({r:.3}, {g:.3}, {b:.3}, 0.85); }}"
                );
                let module = device.create_shader_module(wgpu::ShaderModuleDescriptor { label: None, source: wgpu::ShaderSource::Wgsl(src.into()) });
                device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                    label: None,
                    layout: None,
                    vertex: wgpu::VertexState { module: &module, entry_point: Some("vs"), compilation_options: Default::default(), buffers: &[] },
                    primitive: wgpu::PrimitiveState::default(),
                    depth_stencil: None,
                    multisample: wgpu::MultisampleState::default(),
                    fragment: Some(wgpu::FragmentState {
                        module: &module,
                        entry_point: Some("fs"),
                        compilation_options: Default::default(),
                        targets: &[Some(wgpu::ColorTargetState { format, blend: None, write_mask: wgpu::ColorWrites::ALL })],
                    }),
                    multiview_mask: None,
                    cache: None,
                })
            })
            .collect()
    }

    thread_local! {
        static GPU: RefCell<Option<Gpu>> = const { RefCell::new(None) };
    }
    static CLICKS: AtomicUsize = AtomicUsize::new(0);
    /// 第一帧画上了没有（窗口刚 orderFront 时 wgpu 报 Occluded，要等窗口服务器把遮挡状态改成可见）
    static DRAWN: AtomicBool = AtomicBool::new(false);
    /// READY 一行的内容（第一帧画上后才打印：透明窗口没画东西的地方点击会穿过去）
    static READY: std::sync::Mutex<String> = std::sync::Mutex::new(String::new());

    /// 每下换的颜色（0.85 不透明，surface 是 PostMultiplied）：先绿，点一下红，再点蓝
    const COLORS: [[f64; 3]; 3] = [[0.2, 0.7, 0.3], [0.85, 0.2, 0.2], [0.2, 0.35, 0.9]];

    fn draw(i: usize) -> bool {
        GPU.with(|g| {
            let g = g.borrow();
            let Some(g) = g.as_ref() else { return false };
            let frame = match g.surface.get_current_texture() {
                wgpu::CurrentSurfaceTexture::Success(f) | wgpu::CurrentSurfaceTexture::Suboptimal(f) => f,
                other => {
                    println!("拿不到 surface 帧：{}", match other {
                        wgpu::CurrentSurfaceTexture::Timeout => "Timeout",
                        wgpu::CurrentSurfaceTexture::Occluded => "Occluded",
                        wgpu::CurrentSurfaceTexture::Outdated => "Outdated",
                        wgpu::CurrentSurfaceTexture::Lost => "Lost",
                        _ => "其他",
                    });
                    return false;
                }
            };
            let view = frame.texture.create_view(&Default::default());
            let mut enc = g.device.create_command_encoder(&Default::default());
            {
                let mut pass = enc.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: None,
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: &view,
                        depth_slice: None,
                        resolve_target: None,
                        ops: wgpu::Operations {
                            load: wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT),
                            store: wgpu::StoreOp::Store,
                        },
                    })],
                    depth_stencil_attachment: None,
                    timestamp_writes: None,
                    occlusion_query_set: None,
                    multiview_mask: None,
                });
                let (w, h) = g.size;
                pass.set_scissor_rect(w / 2, 0, w - w / 2, h);
                pass.set_pipeline(&g.fills[i % g.fills.len()]);
                pass.draw(0..3, 0..1);
            }
            g.queue.submit([enc.finish()]);
            g.queue.present(frame);
            true
        })
    }

    define_class!(
        #[unsafe(super(NSView))]
        #[thread_kind = MainThreadOnly]
        #[name = "NatsumePanelProbeView"]
        struct ProbeView;

        impl ProbeView {
            /// 不在前台也第一下就收（不先拿来「激活窗口」）
            #[unsafe(method(acceptsFirstMouse:))]
            fn accepts_first_mouse(&self, _e: Option<&NSEvent>) -> bool {
                true
            }

            /// 定时器：第一帧没画上就再试，画上了打印 READY
            #[unsafe(method(tick:))]
            fn tick(&self, t: &NSTimer) {
                if DRAWN.load(Ordering::SeqCst) {
                    return;
                }
                if draw(0) {
                    DRAWN.store(true, Ordering::SeqCst);
                    t.invalidate();
                    println!("{}", READY.lock().unwrap());
                }
            }

            #[unsafe(method(mouseDown:))]
            fn mouse_down(&self, e: &NSEvent) {
                let n = CLICKS.fetch_add(1, Ordering::SeqCst) + 1;
                let mtm = self.mtm();
                let p = e.locationInWindow();
                let app = NSApplication::sharedApplication(mtm);
                let win = self.window();
                let front = NSWorkspace::sharedWorkspace()
                    .frontmostApplication()
                    .and_then(|a| a.bundleIdentifier())
                    .map(|s| s.to_string())
                    .unwrap_or_default();
                println!(
                    "CLICK {n} 落在{} 窗口内 ({:.0},{:.0}) 本进程活动={} 窗口是key={} 前台应用={front}",
                    if win.as_ref().is_some_and(|w| w.level() == 1000) { "上层面板（wgpu）" } else { "下层接点击的面板" },
                    p.x,
                    p.y,
                    app.isActive(),
                    win.as_ref().is_some_and(|w| w.isKeyWindow()),
                );
                draw(n);
                if n >= 2 {
                    std::thread::spawn(|| {
                        std::thread::sleep(Duration::from_millis(800));
                        std::process::exit(0);
                    });
                }
            }
        }
    );

    /// 不激活的面板：borderless + nonactivatingPanel，透明（bg 给了就是不透明底色）、不进窗口循环、所有桌面空间都在
    fn make_panel(mtm: MainThreadMarker, rect: NSRect, level: isize, bg: Option<Retained<NSColor>>) -> (Retained<NSPanel>, Retained<ProbeView>) {
        let panel = NSPanel::initWithContentRect_styleMask_backing_defer(
            NSPanel::alloc(mtm),
            rect,
            NSWindowStyleMask::Borderless | NSWindowStyleMask::NonactivatingPanel,
            NSBackingStoreType::Buffered,
            false,
        );
        unsafe { panel.setReleasedWhenClosed(false) };
        panel.setOpaque(bg.is_some());
        panel.setBackgroundColor(Some(&bg.unwrap_or_else(NSColor::clearColor)));
        panel.setHasShadow(false);
        panel.setFloatingPanel(true);
        panel.setHidesOnDeactivate(false);
        panel.setBecomesKeyOnlyIfNeeded(true);
        panel.setLevel(level);
        panel.setCollectionBehavior(
            NSWindowCollectionBehavior::CanJoinAllSpaces
                | NSWindowCollectionBehavior::Stationary
                | NSWindowCollectionBehavior::IgnoresCycle
                | NSWindowCollectionBehavior::FullScreenAuxiliary,
        );
        let view = ProbeView::new(mtm, NSRect::new(NSPoint::new(0.0, 0.0), rect.size));
        panel.setContentView(Some(&view));
        (panel, view)
    }

    impl ProbeView {
        fn new(mtm: MainThreadMarker, frame: NSRect) -> Retained<Self> {
            let this = Self::alloc(mtm).set_ivars(());
            unsafe { msg_send![super(this), initWithFrame: frame] }
        }
    }

    pub fn main() {
        let mtm = MainThreadMarker::new().expect("要在主线程");
        let app = NSApplication::sharedApplication(mtm);
        // 和渲染器一样：不出 Dock、不进 ⌘Tab
        app.setActivationPolicy(NSApplicationActivationPolicy::Accessory);

        let (w, h) = (200.0, 120.0);
        let screens = NSScreen::screens(mtm);
        let top = screens.iter().next().expect("没有屏幕").frame().size.height;
        // Hammerspoon 坐标 (120, 160) 起
        let (hx, hy) = (120.0, 160.0);
        let rect = NSRect::new(NSPoint::new(hx, top - hy - h), NSSize::new(w, h));
        // 测试时盖在一切普通窗口上，保证点击落在面板上（真用时照 Hammerspoon 给的 level）
        let (panel, view) = make_panel(mtm, rect, 1000, None);
        // 下层接点击的面板（灰、不透明、四周各大 20 点）：上层透明处的点击要是穿下来，落在这里，不会点到用户的窗口
        let (catcher, _catcher_view) = make_panel(mtm, NSRect::new(NSPoint::new(rect.origin.x - 20.0, rect.origin.y - 20.0), NSSize::new(w + 40.0, h + 40.0)), 999, Some(NSColor::colorWithWhite_alpha(0.5, 1.0)));
        catcher.orderFrontRegardless();

        // wgpu：把面板的 view 当 AppKit 窗口句柄
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor { backends: wgpu::Backends::METAL, ..wgpu::InstanceDescriptor::new_without_display_handle() });
        let view_ptr = NonNull::from(&*view).cast::<std::ffi::c_void>();
        let surface = unsafe {
            instance.create_surface_unsafe(wgpu::SurfaceTargetUnsafe::RawHandle {
                raw_display_handle: Some(RawDisplayHandle::AppKit(AppKitDisplayHandle::new())),
                raw_window_handle: RawWindowHandle::AppKit(AppKitWindowHandle::new(view_ptr)),
            })
        }
        .expect("建不了 surface");
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            compatible_surface: Some(&surface),
            ..Default::default()
        }))
        .expect("没有适配器");
        let (device, queue) = pollster::block_on(adapter.request_device(&Default::default())).expect("没有设备");
        let caps = surface.get_capabilities(&adapter);
        let alpha = if caps.alpha_modes.contains(&wgpu::CompositeAlphaMode::PostMultiplied) {
            wgpu::CompositeAlphaMode::PostMultiplied
        } else {
            caps.alpha_modes[0]
        };
        let scale = panel.backingScaleFactor();
        surface.configure(&device, &wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format: wgpu::TextureFormat::Bgra8Unorm,
            width: (w * scale) as u32,
            height: (h * scale) as u32,
            present_mode: wgpu::PresentMode::Fifo,
            desired_maximum_frame_latency: 2,
            alpha_mode: alpha,
            view_formats: vec![],
            color_space: wgpu::SurfaceColorSpace::Auto,
        });
        // 透明：CAMetalLayer 默认不透明，改掉
        if let Some(l) = view.layer() {
            l.setOpaque(false);
        }
        let fills = fill_pipelines(&device, wgpu::TextureFormat::Bgra8Unorm);
        let size = ((w * scale) as u32, (h * scale) as u32);
        GPU.with(|g| *g.borrow_mut() = Some(Gpu { device, queue, surface, fills, size }));

        panel.orderFrontRegardless();
        *READY.lock().unwrap() = format!("READY {} {} 本进程活动={} alpha={alpha:?}", hx + w / 2.0, hy + h / 2.0, app.isActive());
        unsafe {
            NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(0.05, &view, objc2::sel!(tick:), None, true);
        }
        std::thread::spawn(|| {
            std::thread::sleep(Duration::from_secs(15));
            println!("TIMEOUT 15 秒只收到 {} 下", CLICKS.load(Ordering::SeqCst));
            std::process::exit(1);
        });
        app.run();
    }
}
