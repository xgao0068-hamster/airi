//! 命中探针（去网页第 3 步「按人物像素判命中」的探路，用户 11-12 定：点到她身上不透明处才算，身边透明处穿透；气泡整块挡）。
//!
//! 场景：不激活的 NSPanel（200×120 点）上 wgpu 画一个软边圆（中心 alpha 0.85，半径 40–46 点之间渐隐到 0），
//! 画两份：一份上屏，一份留在离屏纹理（= 渲染器里常驻的「画布（GL 行序）」那张），命中时从这里读一个像素。
//! 底下垫一块灰的不激活面板（四周各大 20 点），穿下来的点击落在它上面——看得出穿没穿，又不会点到用户的窗口。
//!
//! 命中做法：面板平时 ignoresMouseEvents = true；光标一动，看它在面板里的位置，从离屏纹理读那个像素的 alpha，
//! alpha > 0.1 就切成 false（接点击），否则 true（穿透）。光标从哪知道：
//!   TRACK=poll     每 1/30 秒看一次 NSEvent.mouseLocation（同渲染器 30 帧的节拍，不多醒）
//!   TRACK=monitor  全局 + 本进程的 mouseMoved 监听，光标一动就判
//!   TRACK=both     两个都开（默认）
//! MAP=1：命中图——不在命中时同步读像素，改成每画一帧（且光标在窗口附近时）把整张画布拷进可映射缓冲、异步映射，
//!        下一拍取出 alpha 存在内存里；光标一动直接查内存（不碰 GPU、不等）。命中图比画面晚一拍（≤ 33 毫秒）。
//! ANIM=1：圆左右来回动（±30 点，30 帧/秒每拍都重画），模拟她在动：同步读像素那条路每帧都要重读。
//! HITTEST=1：对照组——不切 ignoresMouseEvents，改重写 view 的 hitTest:，透明处返回 nil，看点击是穿到下层还是被吞掉。
//!
//! 输出（一行一件事）：READY 中心x 中心y（Hammerspoon 坐标）、HIT（接不接点击变了）、CLICK（哪层收到）、
//! 结束时 STATS（读像素次数、每次用时、监听事件数）。DUR 秒后（默认 20）或 STOPFILE 指的文件出现时退出。
//! 跑法：tools/hit_probe.sh

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("只有 Mac");
}

#[cfg(target_os = "macos")]
fn main() {
    mac::main();
}

#[cfg(target_os = "macos")]
mod mac {
    use std::cell::RefCell;
    use std::ptr::NonNull;
    use std::time::{Duration, Instant};

    use block2::RcBlock;
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::{define_class, msg_send, MainThreadMarker, MainThreadOnly};
    use objc2_app_kit::{
        NSApplication, NSApplicationActivationPolicy, NSBackingStoreType, NSColor, NSEvent, NSEventMask, NSPanel, NSScreen, NSView,
        NSWindowCollectionBehavior, NSWindowStyleMask,
    };
    use objc2_foundation::{NSPoint, NSRect, NSSize, NSTimer};
    use wgpu::rwh::{AppKitDisplayHandle, AppKitWindowHandle, RawDisplayHandle, RawWindowHandle};

    const W: f64 = 200.0;
    const H: f64 = 120.0;
    /// 面板左上角（Hammerspoon 坐标）
    const HX: f64 = 120.0;
    const HY: f64 = 160.0;
    /// 软边圆：中心 (100, 60) 点，半径 40 内 alpha 0.85，40–46 线性降到 0
    const R0: f64 = 40.0;
    const R1: f64 = 46.0;
    const A: f64 = 0.85;
    const THRESHOLD: f64 = 0.1;
    const FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Bgra8Unorm;

    struct State {
        panel: Retained<NSPanel>,
        device: wgpu::Device,
        queue: wgpu::Queue,
        surface: wgpu::Surface<'static>,
        pipeline: wgpu::RenderPipeline,
        /// 离屏画布（RENDER_ATTACHMENT | COPY_SRC），命中从这里读
        canvas: wgpu::Texture,
        /// 读一个像素用的 256 字节缓冲（行要 256 对齐）
        readback: wgpu::Buffer,
        scale: f64,
        drawn: bool,
        hittest_mode: bool,
        map_mode: bool,
        anim: bool,
        t0: Instant,
        uniform: wgpu::Buffer,
        bind: wgpu::BindGroup,
        /// 命中图：整张画布的拷贝缓冲（行 256 对齐）、在飞的映射、取出来的 alpha（每像素 1 字节）
        map_buf: wgpu::Buffer,
        map_row: u32,
        map_flight: Option<std::sync::Arc<std::sync::atomic::AtomicBool>>,
        map_dirty: bool,
        cpu_map: Vec<u8>,
        map_copies: u32,
        map_us: Vec<f64>,
        frames: u32,
        /// 现在接不接点击
        accepting: bool,
        /// 上次读的像素和结果（画面没变、光标没换像素就不再读）
        last: Option<((u32, u32), f64)>,
        reads: u32,
        read_us: Vec<f64>,
        monitor_events: u32,
        polls: u32,
        clicks: u32,
    }

    thread_local! {
        static S: RefCell<Option<State>> = const { RefCell::new(None) };
    }

    fn with<R>(f: impl FnOnce(&mut State) -> R) -> Option<R> {
        S.with(|s| s.borrow_mut().as_mut().map(f))
    }

    fn pipeline(device: &wgpu::Device) -> wgpu::RenderPipeline {
        let src = format!(
            "@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {{
                var p = array(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
                return vec4f(p[i], 0.0, 1.0);
            }}
            @group(0) @binding(0) var<uniform> off: vec4f;
            @fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {{
                // pos 是像素（左上原点）；换成点
                let p = pos.xy / {scale:.4};
                let d = distance(p, vec2f({cx:.1} + off.x, {cy:.1}));
                let a = {a:.3} * clamp(({r1:.1} - d) / ({r1:.1} - {r0:.1}), 0.0, 1.0);
                return vec4f(0.85, 0.45, 0.25, a);
            }}",
            scale = SCALE.with(|s| *s.borrow()),
            cx = W / 2.0,
            cy = H / 2.0,
            a = A,
            r0 = R0,
            r1 = R1,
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
                targets: &[Some(wgpu::ColorTargetState { format: FORMAT, blend: None, write_mask: wgpu::ColorWrites::ALL })],
            }),
            multiview_mask: None,
            cache: None,
        })
    }

    thread_local! {
        static SCALE: RefCell<f64> = const { RefCell::new(2.0) };
    }

    fn pass(enc: &mut wgpu::CommandEncoder, view: &wgpu::TextureView, pipeline: &wgpu::RenderPipeline, bind: &wgpu::BindGroup) {
        let mut p = enc.begin_render_pass(&wgpu::RenderPassDescriptor {
            label: None,
            color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                view,
                depth_slice: None,
                resolve_target: None,
                ops: wgpu::Operations { load: wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT), store: wgpu::StoreOp::Store },
            })],
            depth_stencil_attachment: None,
            timestamp_writes: None,
            occlusion_query_set: None,
            multiview_mask: None,
        });
        p.set_pipeline(pipeline);
        p.set_bind_group(0, bind, &[]);
        p.draw(0..3, 0..1);
    }

    /// 画一帧：离屏画布 + 上屏。刚 orderFront 时 surface 报 Occluded，返回 false 下次再试
    fn draw(s: &mut State) -> bool {
        let frame = match s.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(f) | wgpu::CurrentSurfaceTexture::Suboptimal(f) => f,
            _ => return false,
        };
        let x = if s.anim { 30.0 * (s.t0.elapsed().as_secs_f64() * 1.5).sin() } else { 0.0 };
        s.queue.write_buffer(&s.uniform, 0, bytemuck::cast_slice(&[x as f32, 0.0, 0.0, 0.0]));
        let mut enc = s.device.create_command_encoder(&Default::default());
        pass(&mut enc, &s.canvas.create_view(&Default::default()), &s.pipeline, &s.bind);
        pass(&mut enc, &frame.texture.create_view(&Default::default()), &s.pipeline, &s.bind);
        s.queue.submit([enc.finish()]);
        s.queue.present(frame);
        s.last = None;
        s.map_dirty = true;
        s.frames += 1;
        true
    }

    /// 光标在不在窗口附近（四周多 20 点）：不在就不做命中图
    fn cursor_near(s: &State) -> bool {
        let f = s.panel.frame();
        let p = NSEvent::mouseLocation();
        p.x >= f.origin.x - 20.0 && p.x <= f.origin.x + f.size.width + 20.0 && p.y >= f.origin.y - 20.0 && p.y <= f.origin.y + f.size.height + 20.0
    }

    /// 命中图：上一拍的映射好了就取出 alpha；画面变了、光标在附近、没有在飞的，就再拷一张。返回命中图是否更新了
    fn map_step(s: &mut State) -> bool {
        let mut fresh = false;
        let _ = s.device.poll(wgpu::PollType::Poll);
        if s.map_flight.as_ref().is_some_and(|f| f.load(std::sync::atomic::Ordering::SeqCst)) {
            let t = Instant::now();
            let (pw, ph) = ((W * s.scale) as usize, (H * s.scale) as usize);
            {
                let m = s.map_buf.slice(..).get_mapped_range().expect("映射");
                s.cpu_map.resize(pw * ph, 0);
                for y in 0..ph {
                    let row = &m[y * s.map_row as usize..];
                    for x in 0..pw {
                        s.cpu_map[y * pw + x] = row[x * 4 + 3];
                    }
                }
            }
            s.map_buf.unmap();
            s.map_flight = None;
            s.map_us.push(t.elapsed().as_secs_f64() * 1e6);
            fresh = true;
        }
        if s.map_flight.is_none() && s.map_dirty && cursor_near(s) {
            let t = Instant::now();
            let (pw, ph) = ((W * s.scale) as u32, (H * s.scale) as u32);
            let mut enc = s.device.create_command_encoder(&Default::default());
            enc.copy_texture_to_buffer(
                wgpu::TexelCopyTextureInfo { texture: &s.canvas, mip_level: 0, origin: wgpu::Origin3d::ZERO, aspect: wgpu::TextureAspect::All },
                wgpu::TexelCopyBufferInfo { buffer: &s.map_buf, layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(s.map_row), rows_per_image: Some(ph) } },
                wgpu::Extent3d { width: pw, height: ph, depth_or_array_layers: 1 },
            );
            s.queue.submit([enc.finish()]);
            let flag = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
            let f2 = flag.clone();
            s.map_buf.slice(..).map_async(wgpu::MapMode::Read, move |r| f2.store(r.is_ok(), std::sync::atomic::Ordering::SeqCst));
            s.map_flight = Some(flag);
            s.map_dirty = false;
            s.map_copies += 1;
            s.map_us.push(t.elapsed().as_secs_f64() * 1e6);
        }
        fresh
    }

    /// 从离屏画布读一个像素的 alpha（0..1）。同步：提交拷贝、等 GPU、映射
    fn read_alpha(s: &mut State, px: u32, py: u32) -> f64 {
        let t = Instant::now();
        let mut enc = s.device.create_command_encoder(&Default::default());
        enc.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo { texture: &s.canvas, mip_level: 0, origin: wgpu::Origin3d { x: px, y: py, z: 0 }, aspect: wgpu::TextureAspect::All },
            wgpu::TexelCopyBufferInfo { buffer: &s.readback, layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(256), rows_per_image: Some(1) } },
            wgpu::Extent3d { width: 1, height: 1, depth_or_array_layers: 1 },
        );
        s.queue.submit([enc.finish()]);
        let slice = s.readback.slice(..4);
        slice.map_async(wgpu::MapMode::Read, |_| {});
        let _ = s.device.poll(wgpu::PollType::wait_indefinitely());
        let a = slice.get_mapped_range().map_or(0.0, |m| m[3] as f64 / 255.0);
        s.readback.unmap();
        s.reads += 1;
        s.read_us.push(t.elapsed().as_secs_f64() * 1e6);
        a
    }

    /// 屏幕上的点（AppKit 全局坐标）在不在她身上：在面板里、alpha > 阈值
    fn hit_at_screen(s: &mut State, p: NSPoint) -> Option<(f64, bool)> {
        let f = s.panel.frame();
        let (lx, ly) = (p.x - f.origin.x, f.origin.y + f.size.height - p.y);
        if !(0.0..W).contains(&lx) || !(0.0..H).contains(&ly) {
            return None;
        }
        let px = ((lx * s.scale) as u32).min((W * s.scale) as u32 - 1);
        let py = ((ly * s.scale) as u32).min((H * s.scale) as u32 - 1);
        if s.map_mode {
            let pw = (W * s.scale) as u32;
            let a = s.cpu_map.get((py * pw + px) as usize).map_or(0.0, |&b| b as f64 / 255.0);
            return Some((a, a > THRESHOLD));
        }
        let a = match s.last {
            Some((k, a)) if k == (px, py) => a,
            _ => {
                let a = read_alpha(s, px, py);
                s.last = Some(((px, py), a));
                a
            }
        };
        Some((a, a > THRESHOLD))
    }

    /// 光标动了（来源 src）：重判接不接点击
    fn update(src: &str) {
        with(|s| {
            if s.hittest_mode || !s.drawn {
                return;
            }
            let p = NSEvent::mouseLocation();
            let (a, want) = match hit_at_screen(s, p) {
                Some((a, h)) => (Some(a), h),
                None => (None, false),
            };
            if want != s.accepting {
                s.accepting = want;
                s.panel.setIgnoresMouseEvents(!want);
                let us = s.read_us.last().copied().unwrap_or(0.0);
                println!("HIT {} 来源={src} alpha={} 读像素 {us:.0}μs", if want { "接" } else { "穿" }, a.map_or("面板外".into(), |a| format!("{a:.2}")));
            }
        });
    }

    define_class!(
        #[unsafe(super(NSView))]
        #[thread_kind = MainThreadOnly]
        #[name = "NatsumeHitProbeView"]
        struct ProbeView;

        impl ProbeView {
            #[unsafe(method(acceptsFirstMouse:))]
            fn accepts_first_mouse(&self, _e: Option<&NSEvent>) -> bool {
                true
            }

            /// HITTEST=1 时：透明处返回 nil
            #[unsafe(method(hitTest:))]
            fn hit_test(&self, point: NSPoint) -> *mut NSView {
                let me = self as *const Self as *mut NSView;
                let is_top = self.window().is_some_and(|w| w.level() == 1000);
                if !is_top {
                    return me;
                }
                let r = with(|s| {
                    if !s.hittest_mode {
                        return true;
                    }
                    // point 在父视图（contentView 的 superview = 窗口坐标）里；换成屏幕坐标再判
                    let f = s.panel.frame();
                    let sp = NSPoint::new(f.origin.x + point.x, f.origin.y + point.y);
                    hit_at_screen(s, sp).is_some_and(|(_, h)| h)
                });
                if r.unwrap_or(true) { me } else { std::ptr::null_mut() }
            }

            #[unsafe(method(mouseDown:))]
            fn mouse_down(&self, e: &NSEvent) {
                let p = e.locationInWindow();
                let top = self.window().is_some_and(|w| w.level() == 1000);
                let n = with(|s| {
                    s.clicks += 1;
                    s.clicks
                })
                .unwrap_or(0);
                println!("CLICK {n} 落在{} 窗口内 ({:.0},{:.0})", if top { "上层（她）" } else { "下层（穿过去了）" }, p.x, p.y);
            }

            #[unsafe(method(checkStop:))]
            fn check_stop(&self, _t: &NSTimer) {
                // DUR 到了，或 STOPFILE 指的文件出现了（测试脚本用它叫停，好打统计）
                let file = std::env::var("STOPFILE").is_ok_and(|f| std::path::Path::new(&f).exists());
                if file || STOP.load(std::sync::atomic::Ordering::SeqCst) {
                    stats_and_exit();
                }
            }

            #[unsafe(method(tick:))]
            fn tick(&self, _t: &NSTimer) {
                let first = with(|s| {
                    if s.drawn {
                        return false;
                    }
                    s.drawn = draw(s);
                    s.drawn
                })
                .unwrap_or(false);
                if first {
                    println!("READY {} {}", HX + W / 2.0, HY + H / 2.0);
                }
                let fresh = with(|s| {
                    if s.drawn && s.anim && !first {
                        draw(s);
                    }
                    s.map_mode && s.drawn && map_step(s)
                })
                .unwrap_or(false);
                // 她动了、光标没动：命中图一更新就重判一次
                if fresh {
                    update("frame");
                }
                if std::env::var("TRACK").map_or(true, |t| t != "monitor") {
                    with(|s| s.polls += 1);
                    update("poll");
                }
            }
        }
    );

    impl ProbeView {
        fn new(mtm: MainThreadMarker, frame: NSRect) -> Retained<Self> {
            let this = Self::alloc(mtm).set_ivars(());
            unsafe { msg_send![super(this), initWithFrame: frame] }
        }
    }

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
        panel.setAcceptsMouseMovedEvents(true);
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

    pub fn main() {
        let mtm = MainThreadMarker::new().expect("要在主线程");
        let app = NSApplication::sharedApplication(mtm);
        app.setActivationPolicy(NSApplicationActivationPolicy::Accessory);
        let track = std::env::var("TRACK").unwrap_or_else(|_| "both".into());
        let hittest_mode = std::env::var("HITTEST").is_ok_and(|v| v == "1");
        let dur: u64 = std::env::var("DUR").ok().and_then(|v| v.parse().ok()).unwrap_or(20);

        let top = NSScreen::screens(mtm).iter().next().expect("没有屏幕").frame().size.height;
        let rect = NSRect::new(NSPoint::new(HX, top - HY - H), NSSize::new(W, H));
        let (panel, view) = make_panel(mtm, rect, 1000, None);
        let (catcher, _cv) = make_panel(mtm, NSRect::new(NSPoint::new(HX - 20.0, top - HY - H - 20.0), NSSize::new(W + 40.0, H + 40.0)), 999, Some(NSColor::colorWithWhite_alpha(0.5, 1.0)));
        catcher.orderFrontRegardless();
        // 平时穿透；HITTEST 对照组一直接
        panel.setIgnoresMouseEvents(!hittest_mode);

        let scale = panel.backingScaleFactor();
        SCALE.with(|s| *s.borrow_mut() = scale);
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor { backends: wgpu::Backends::METAL, ..wgpu::InstanceDescriptor::new_without_display_handle() });
        let view_ptr = NonNull::from(&*view).cast::<std::ffi::c_void>();
        let surface = unsafe {
            instance.create_surface_unsafe(wgpu::SurfaceTargetUnsafe::RawHandle {
                raw_display_handle: Some(RawDisplayHandle::AppKit(AppKitDisplayHandle::new())),
                raw_window_handle: RawWindowHandle::AppKit(AppKitWindowHandle::new(view_ptr)),
            })
        }
        .expect("建不了 surface");
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions { compatible_surface: Some(&surface), ..Default::default() })).expect("没有适配器");
        let (device, queue) = pollster::block_on(adapter.request_device(&Default::default())).expect("没有设备");
        let (pw, ph) = ((W * scale) as u32, (H * scale) as u32);
        let caps = surface.get_capabilities(&adapter);
        let alpha_mode = if caps.alpha_modes.contains(&wgpu::CompositeAlphaMode::PostMultiplied) { wgpu::CompositeAlphaMode::PostMultiplied } else { caps.alpha_modes[0] };
        surface.configure(&device, &wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format: FORMAT,
            width: pw,
            height: ph,
            present_mode: wgpu::PresentMode::Fifo,
            desired_maximum_frame_latency: 2,
            alpha_mode,
            view_formats: vec![],
            color_space: wgpu::SurfaceColorSpace::Auto,
        });
        if let Some(l) = view.layer() {
            l.setOpaque(false);
        }
        let canvas = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("离屏画布"),
            size: wgpu::Extent3d { width: pw, height: ph, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: FORMAT,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let readback = device.create_buffer(&wgpu::BufferDescriptor { label: Some("读一个像素"), size: 256, usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ, mapped_at_creation: false });
        let pipeline = pipeline(&device);
        let uniform = device.create_buffer(&wgpu::BufferDescriptor { label: Some("偏移"), size: 16, usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        let bind = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &pipeline.get_bind_group_layout(0),
            entries: &[wgpu::BindGroupEntry { binding: 0, resource: uniform.as_entire_binding() }],
        });
        let map_row = (pw * 4).div_ceil(256) * 256;
        let map_buf = device.create_buffer(&wgpu::BufferDescriptor { label: Some("命中图"), size: (map_row * ph) as u64, usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ, mapped_at_creation: false });
        S.with(|s| {
            *s.borrow_mut() = Some(State {
                panel: panel.clone(),
                device,
                queue,
                surface,
                pipeline,
                canvas,
                readback,
                scale,
                drawn: false,
                hittest_mode,
                map_mode: std::env::var("MAP").is_ok_and(|v| v == "1"),
                anim: std::env::var("ANIM").is_ok_and(|v| v == "1"),
                t0: Instant::now(),
                uniform,
                bind,
                map_buf,
                map_row,
                map_flight: None,
                map_dirty: true,
                cpu_map: Vec::new(),
                map_copies: 0,
                map_us: Vec::new(),
                frames: 0,
                accepting: hittest_mode,
                last: None,
                reads: 0,
                read_us: Vec::new(),
                monitor_events: 0,
                polls: 0,
                clicks: 0,
            })
        });
        panel.orderFrontRegardless();

        // 光标监听：别的应用收到的 mouseMoved（全局，我们穿透时）+ 发给本进程的（我们接点击时）
        let mut _monitors: Vec<Retained<AnyObject>> = Vec::new();
        if track != "poll" {
            let mask = NSEventMask::MouseMoved | NSEventMask::LeftMouseDragged;
            let g = RcBlock::new(|_e: NonNull<NSEvent>| {
                with(|s| s.monitor_events += 1);
                update("全局监听");
            });
            if let Some(m) = NSEvent::addGlobalMonitorForEventsMatchingMask_handler(mask, &g) {
                _monitors.push(m);
            }
            let l = RcBlock::new(|e: NonNull<NSEvent>| -> *mut NSEvent {
                with(|s| s.monitor_events += 1);
                update("本进程监听");
                e.as_ptr()
            });
            if let Some(m) = unsafe { NSEvent::addLocalMonitorForEventsMatchingMask_handler(mask, &l) } {
                _monitors.push(m);
            }
        }
        unsafe {
            NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(1.0 / 30.0, &view, objc2::sel!(tick:), None, true);
        }
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_secs(dur));
            // 统计要在主线程打（State 在主线程的 thread_local 里）：这里只立旗，主线程 0.2 秒一查
            STOP.store(true, std::sync::atomic::Ordering::SeqCst);
        });
        unsafe {
            NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(0.2, &view, objc2::sel!(checkStop:), None, true);
        }
        app.run();
    }

    pub static STOP: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

    /// 结束时打印统计（主线程）
    pub fn stats_and_exit() -> ! {
        with(|s| {
            let mut v = s.read_us.clone();
            v.sort_by(|a, b| a.partial_cmp(b).unwrap());
            let pct = |q: f64| v.get(((v.len() as f64 - 1.0) * q).round() as usize).copied().unwrap_or(0.0);
            println!(
                "STATS 画了 {} 帧；命中图 拷 {} 次、拷+取共 {:.0}μs（每帧平均 {:.0}μs）；读像素 {} 次 中位 {:.0}μs p90 {:.0}μs 最大 {:.0}μs；监听事件 {} 个；轮询 {} 次；点击 {} 下",
                s.frames,
                s.map_copies,
                s.map_us.iter().sum::<f64>(),
                s.map_us.iter().sum::<f64>() / s.frames.max(1) as f64,
                s.reads,
                pct(0.5),
                pct(0.9),
                pct(1.0),
                s.monitor_events,
                s.polls,
                s.clicks
            );
        });
        std::process::exit(0)
    }
}
