//! 窗口模式的主循环：winit 事件循环 + 协议消息 + 摆窗 + 什么时候画。
//! 平台专有的窗口设置在 platform/，传输在 transport.rs，画在 natsume_render::render。
//!
//! 正式路径只有一条（去网页，`--socket … [--shell]`；11-12 网页和 M4a / M4b 已删）：外壳（natsume_core::shell，shellrun.rs）
//! 在这个进程里跑，宿主页、状态机、气泡、输入判定都在里面；Lua 只发 load / install / natsume / window / show / hide。
//! - 整窗：`window` 就是夏目窗口（人物框 ∪ 气泡），层级直接用、可带 above；窗口是不激活面板（platform/mac.rs）；
//! - 按人物像素判命中：画过一帧、光标在窗口附近时要一张命中图（Renderer::request_hit_map），下一拍取回交给平台层；
//!   光标不在附近时什么都不做；
//! - 气泡：text/ 排版画成贴图，翻转拷贝通道里叠在人物上，同一次 present；毛玻璃是窗口里的 NSVisualEffectView；
//!   画面图层 frame 恒等于窗口；窗口改大小前把 gravity 设成贴人物那个底角（倍率对得上时），新纹理上屏前旧画面不缩放，
//!   提交画面时不改图层属性；新纹理、窗口大小、毛玻璃在同一 Core Animation 事务里提交（见 natsume_render::backing）；
//! - 外壳的时间模型是 60 帧，按 Shell::wake_at 睡（对齐 60 帧格子，见 shellrun.rs）；产出的 Msg / State 原样发给 Lua、Frame 交 FrameEngine 画；
//! - 画外壳：sh.view() → 人物框位置（side、缩放、躲边平移、扶边坐下伸）、气泡（含角标）、下雨、fade；
//! - 点到她（像素命中）交 sh.input（Down / Click / RightClick / Wheel），判定在外壳里。
//!
//! 测试用的 `播放` 模式：窗口里循环播 JS 转储（不经外壳），窗口只开画布那么大、一直穿透。
//!
//! 省电：帧变化判断（肉眼无差就不画、不 present）；隐藏或被完全遮挡时不画；present 用 Fifo；外壳按需唤醒。

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use natsume_render::assets::Images;
use natsume_render::change::ChangeGate;
use natsume_render::frame::{Item, View};
use natsume_render::input::core::{self as core_input, CoreSource};
use natsume_render::input::dump;
use natsume_render::input::protocol::{In, Out};
use natsume_render::{Gpu, RenderOptions, Renderer, Target};
use natsume_render::input::pointer::Pointer;
use natsume_render::render::Overlay;
use natsume_render::text::{self, BubbleLayout, TextBackend};
use winit::application::ApplicationHandler;
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy};
use winit::window::WindowId;

use std::rc::Rc;

use natsume_core::play::host::{EngineConfig, INTERFACE_VERSION};
use serde_json::{Value, json};

use crate::platform;
use crate::shellrun::{self, ShellRun};
use crate::transport::{self, Ev};
use natsume_core::shell::{ClickSample, Input as ShellInput, Shell, ShellConfig, ShellOut};
use std::cell::Cell;

pub enum Mode {
    /// 正式：只听协议消息，外壳在渲染器里（去网页）
    Protocol { socket: Option<PathBuf> },
    /// 测试：循环播 JS 转储（核心接上以前看窗口效果、量 CPU）；同时照样读标准输入的协议行。
    Play { dir: String, fps: f64, seconds: f64, x: f64, y: f64 },
}

struct Play {
    frames: Vec<dump::Frame>,
    period: Duration,
    deadline: Option<Instant>,
    index: usize,
}

struct Surface {
    // 先放 surface 再放窗口（surface 引用着窗口里的视图）
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    window: platform::NativeWindow,
}

impl Surface {
    fn present(&mut self, queue: &wgpu::Queue, frame: wgpu::SurfaceTexture) {
        // 记下图层上换成了哪份取样的纹理；几何对不上时报给 Lua（#143 的第一处偏离）
        if let Some(why) = self.window.will_present() {
            transport::send(&Out::Warn { why });
        }
        queue.present(frame);
    }

    /// 按窗口现在的取样重配 surface（尺寸、倍率都没变就什么都不做）
    fn reconfigure(&mut self, device: &wgpu::Device) {
        let b = self.window.backing();
        if b.is_empty() || b == self.window.configured() {
            return;
        }
        (self.config.width, self.config.height) = b.pixels();
        self.surface.configure(device, &self.config);
        self.window.surface_configured(b);
    }
}

/// 屏幕上的气泡（外壳 view 里的那句）
struct Bubble {
    text: String,
    head: String,
    badge: Option<String>,
    layout: BubbleLayout,
    left: bool,
    /// 窗口里的矩形（点，左上原点）
    rect: [f64; 4],
    /// 画成贴图时的倍率
    scale: f64,
    overlay: Overlay,
    /// 什么时候出的：窗口还没长到放得下气泡时先不显示，最多等 250 毫秒（Lua 收到 bubble 回报才改窗口大小）
    since: Instant,
    /// 毛玻璃显示着没有（和贴图一样等放得下）
    glass_on: bool,
}

/// 下雨（外壳 view.rain，照宿主页 下雨帧 / 雨布）：人物框那一块（宽高 = ⌈118·k⌉ × ⌈141·k⌉ 点，贴人物框底边、按 side 靠边），
/// 很淡的斜雨丝（--zm-muted、整块不透明度 0.22、线宽 1 点），雨丝数 = round(宽 × 高 / 9000)，最多 30 帧/秒。
/// 坐标、速度都是 1 倍点（宿主页的 canvas 是 CSS 像素大小），画的时候乘倍率。没下雨时这里是 None，什么都不做
struct Rain {
    /// [x, y, 速度, 长]
    drops: Vec<[f64; 4]>,
    clock: crate::rain_clock::RainClock,
    rng: u64,
    /// 本帧的线段（窗口像素）、裁剪框
    segments: Vec<[f32; 4]>,
    clip: [u32; 4],
}

impl Rain {
    fn new() -> Self {
        let seed = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(7) | 1;
        Rain { drops: Vec::new(), clock: Default::default(), rng: seed, segments: Vec::new(), clip: [0; 4] }
    }
    fn random(&mut self) -> f64 {
        let s = &mut self.rng;
        *s ^= *s >> 12;
        *s ^= *s << 25;
        *s ^= *s >> 27;
        (s.wrapping_mul(0x2545_f491_4f6c_dd1d) >> 11) as f64 / (1u64 << 53) as f64
    }
    /// 这一帧的雨丝怎么画：--zm-muted #8fa294，整块不透明度 0.22（预乘）。
    /// 宿主页是在 1 倍点大小的 canvas 上画 1 像素宽的抗锯齿线，再由合成器放大到屏幕倍率，所以雨丝是软的：
    /// 这里用三角形横截面，半宽 1.5 点，总量（横截面面积）和 1 点宽的线一样（不透明度 ÷ 1.5）
    fn lines(&self, scale: f64) -> natsume_render::render::Lines<'_> {
        const SOFT: f32 = 1.5;
        let a = 0.22f32 / SOFT;
        natsume_render::render::Lines { segments: &self.segments, color: [0x8f as f32 / 255.0 * a, 0xa2 as f32 / 255.0 * a, 0x94 as f32 / 255.0 * a, a], width: SOFT * scale as f32, clip: self.clip }
    }

    /// 宿主页 下雨帧 的一步：dt = min(0.1, 距上一帧秒数)，第一帧 0
    fn step(&mut self, now: Instant, w: f64, h: f64) {
        let dt = self.clock.advance(now);
        let n = (w * h / 9000.0).round() as usize;
        while self.drops.len() < n {
            let d = [self.random() * w, self.random() * h, 180.0 + self.random() * 120.0, 6.0 + self.random() * 8.0];
            self.drops.push(d);
        }
        self.drops.truncate(n.max(0));
        for i in 0..self.drops.len() {
            let [mut x, mut y, v, l] = self.drops[i];
            y += v * dt;
            x -= v * dt * 0.18;
            if y > h || x < 0.0 {
                y = -l;
                x = self.random() * w * 1.2;
            }
            self.drops[i] = [x, y, v, l];
        }
    }
}

/// 外壳的 fade：整窗不透明度从 from 到 to，ms 毫秒，CSS ease
struct Fade {
    from: f64,
    to: f64,
    start: Instant,
    ms: f64,
    /// 最后一下（到 to）设过了
    finished: bool,
}

impl Fade {
    fn value(&self, now: Instant) -> f64 {
        let t = if self.ms <= 0.0 { 1.0 } else { (now.duration_since(self.start).as_secs_f64() * 1000.0 / self.ms).clamp(0.0, 1.0) };
        self.from + (self.to - self.from) * css_ease(t)
    }
    fn done(&self, now: Instant) -> bool {
        now.duration_since(self.start).as_secs_f64() * 1000.0 >= self.ms
    }
}

/// CSS `ease` = cubic-bezier(0.25, 0.1, 0.25, 1)：先按 x 解出参数 u（牛顿 + 二分），再取 y
fn css_ease(x: f64) -> f64 {
    let (x1, y1, x2, y2) = (0.25, 0.1, 0.25, 1.0);
    let bx = |u: f64| 3.0 * (1.0 - u) * (1.0 - u) * u * x1 + 3.0 * (1.0 - u) * u * u * x2 + u * u * u;
    let by = |u: f64| 3.0 * (1.0 - u) * (1.0 - u) * u * y1 + 3.0 * (1.0 - u) * u * u * y2 + u * u * u;
    let (mut lo, mut hi) = (0.0f64, 1.0f64);
    let mut u = x;
    for _ in 0..30 {
        let v = bx(u);
        if (v - x).abs() < 1e-7 {
            break;
        }
        if v < x { lo = u } else { hi = u }
        u = (lo + hi) / 2.0;
    }
    by(u)
}

/// 摆位：夏目窗口框、层级（都是 Hammerspoon 点坐标）；播放模式下 canvas = 画布在窗口里的矩形。
#[derive(Clone, Copy, PartialEq)]
struct Placement {
    follow_pointer: bool,
    bubble_below: f64,
    /// 留在原桌面（#152 第二步）：窗口不加入所有桌面、全屏应用里不出现
    stay_desktop: bool,
    web: [f64; 4],
    level: Option<i64>,
    canvas: Option<[f64; 4]>,
    /// 去网页：排在这个系统窗口号的窗口正上方
    above: Option<i64>,
}

/// 一条待算的帧描述（外壳里的引擎交出来的，自带 view）。同一轮事件里来了好几条只算最新的。
#[derive(Clone)]
enum FrameDesc {
    Engine(natsume_core::play::host::FrameDesc),
}

struct App {
    play: Option<Play>,
    proxy: EventLoopProxy<Ev>,
    /// 人物框在渲染器窗口里的位置（点）
    cam: Option<[f64; 4]>,
    bubble: Option<Bubble>,
    text: Option<Box<dyn TextBackend>>,
    /// 画过新的一帧、还没拷成命中图
    hit_stale: bool,
    /// 去网页：是不是 `--shell` 模式、跑着的外壳（load 带外壳配置后才有）
    shell_mode: bool,
    watch_pointer: bool,
    shell: Option<ShellRun>,
    /// 左键是不是在她身上按下的（外壳的 Click = 按下抬起都在她身上）
    pressed_on_her: Option<[f64; 2]>,
    next_seat_pointer: Option<Instant>,
    fade: Option<Fade>,
    rain: Option<Rain>,
    /// 只要重新合成一次（雨丝动了，人物没变）
    recomposite: bool,
    /// 正在 compute_and_draw 里（防重入）
    drawing: bool,
    /// 这段 metrics 里调了外壳几次
    shell_frames: u64,
    timer_wakes: u64,
    rain_frames: u64,
    /// 核心（load 后才有）
    core: Option<CoreSource>,
    /// 待算的帧（about_to_wait 里算）、上一条帧描述（窗口挪了、重新显示时拿它重算）、上一个 view
    pending: Option<FrameDesc>,
    last_desc: Option<FrameDesc>,
    last_view: Option<View>,
    /// 核心那条路上次真画时用的 view
    drawn_view: Option<View>,
    /// 摆位、可见性变了：下一轮要按上一条帧描述重画（网页帧描述和上一帧相同就不发，不能等新帧）
    redraw_last: bool,
    computed: u64,
    core_ms: f64,
    unchanged: u64,
    /// 上次摆窗的结果（窗口大小、画布位置都没变时不用重画）
    last_layout: Option<([i64; 4], [i32; 2])>,
    renderer: Option<Renderer>,
    pending_images: Option<Images>,
    win: Option<Surface>,
    placement: Option<Placement>,
    /// 画布左上角在渲染器窗口里的像素位置
    origin: [i32; 2],
    /// 窗口大小是 0，或播放模式下画布整个在窗口外
    offscreen: bool,
    visible: bool,
    occluded: bool,
    reported_visible: Option<bool>,
    gate: ChangeGate,
    next: Instant,
    metric_from: Instant,
    frames: u64,
    render_ms: f64,
    ignored: u64,
    seen0: u64,
    drawn0: u64,
}

pub fn run(mode: Mode) -> Result<(), String> {
    let mut builder = EventLoop::<Ev>::with_user_event();
    platform::configure_event_loop(&mut builder);
    let event_loop = builder.build().map_err(|e| format!("建事件循环失败：{e}"))?;
    let mut app = App {
        play: None,
        proxy: event_loop.create_proxy(),
        cam: None,
        bubble: None,
        text: None,
        hit_stale: true,
        shell_mode: false,
        watch_pointer: false,
        shell: None,
        pressed_on_her: None,
        next_seat_pointer: None,
        fade: None,
        rain: None,
        recomposite: false,
        drawing: false,
        shell_frames: 0,
        timer_wakes: 0,
        rain_frames: 0,
        core: None,
        pending: None,
        last_desc: None,
        last_view: None,
        drawn_view: None,
        redraw_last: false,
        computed: 0,
        core_ms: 0.0,
        unchanged: 0,
        last_layout: None,
        renderer: None,
        pending_images: None,
        win: None,
        placement: None,
        origin: [0, 0],
        offscreen: false,
        visible: false,
        occluded: false,
        reported_visible: None,
        gate: ChangeGate::from_env(),
        next: Instant::now(),
        metric_from: Instant::now(),
        frames: 0,
        render_ms: 0.0,
        ignored: 0,
        seen0: 0,
        drawn0: 0,
    };
    match mode {
        Mode::Protocol { socket } => {
            // Lua 那边默认夏目是显示着的（只在藏起来时发 hide），所以一开始就算可见；有了 window 摆位才真的出来
            app.visible = true;
            // 去网页：整窗（收输入、按像素命中、气泡在同一窗口）
            app.shell_mode = true;
            transport::start(event_loop.create_proxy(), socket)?
        }
        Mode::Play { dir, fps, seconds, x, y } => {
            let d = dump::load(Path::new(&dir))?;
            let first = d.frames.first().ok_or("转储里没有帧")?.view.resolve()?;
            app.pending_images = Some(Images::from_dir(&d.dir, &d.images));
            app.play = Some(Play {
                frames: d.frames,
                period: Duration::from_secs_f64(1.0 / fps.max(1.0)),
                deadline: (seconds > 0.0).then(|| Instant::now() + Duration::from_secs_f64(seconds)),
                index: 0,
            });
            // 先按 2 倍屏估画布的点尺寸，窗口建好后按真实倍率重排
            app.placement = Some(Placement { web: [x, y, first.pixels[0] as f64 / 2.0, first.pixels[1] as f64 / 2.0], level: None, canvas: None, above: None, follow_pointer: false, bubble_below: 0.0, stay_desktop: false });
            app.visible = true;
            transport::start(event_loop.create_proxy(), None)?;
        }
    }
    let r = event_loop.run_app(&mut app).map_err(|e| format!("事件循环出错：{e}"));
    transport::cleanup();
    r
}

impl App {
    fn create_window(&mut self, el: &ActiveEventLoop) -> Result<(), String> {
        let window = platform::NativeWindow::new(el, self.proxy.clone())?;
        let instance = Gpu::instance();
        let surface = window.create_surface(&instance)?;
        let gpu = Gpu::new(instance, Some(&surface))?;
        let caps = surface.get_capabilities(&gpu.adapter);
        // 非 sRGB 格式：和 WebGL 默认帧缓冲一样，写进去的就是 sRGB 字节
        let format = [wgpu::TextureFormat::Bgra8Unorm, wgpu::TextureFormat::Rgba8Unorm].into_iter().find(|f| caps.formats.contains(f)).ok_or("surface 不支持 8 位非 sRGB 格式")?;
        // 输出是预乘的；Metal 上 PostMultiplied 只是把图层设成不透明=否，Core Animation 按预乘合成
        let alpha_mode = [wgpu::CompositeAlphaMode::PreMultiplied, wgpu::CompositeAlphaMode::PostMultiplied, wgpu::CompositeAlphaMode::Inherit].into_iter().find(|m| caps.alpha_modes.contains(m)).ok_or("surface 不支持透明合成")?;
        let backing = window.backing();
        let size = backing.pixels();
        let config = wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format,
            color_space: wgpu::SurfaceColorSpace::Auto,
            width: size.0.max(1),
            height: size.1.max(1),
            // 11-12 A/B（关掉变化判断、每帧都 present，各 3 轮 20 秒）：Fifo 5.4–6.2%、Immediate 5.8–6.2%、
            // 帧延迟 1 是 6.1–6.7%，都在噪声里。默认 Fifo（跟显示刷新、不撕裂）、帧延迟 2。
            present_mode: wgpu::PresentMode::Fifo,
            desired_maximum_frame_latency: 2,
            alpha_mode,
            view_formats: vec![],
        };
        surface.configure(&gpu.device, &config);
        let mut window = window;
        window.surface_configured(backing);
        let options = RenderOptions::from_env().fit(&gpu.adapter, &[format]);
        eprintln!("GPU：{}；surface {:?} {:?}；{:?}；变化阈值 {} 像素", gpu.adapter.get_info().name, format, alpha_mode, options, self.gate.threshold_px);
        self.renderer = Some(Renderer::new(gpu.device, gpu.queue, self.pending_images.take().unwrap_or_else(Images::empty), options));
        if self.shell_mode {
            window.set_input(true);
            window.watch_pointer(self.watch_pointer);
            // 新纹理上屏前旧画面贴角保持原尺寸；NATSUME_NO_SHRINKFIX=1 时一直 Resize、旧画面被拉伸（对照用，见 tools/collapse-bridge.cjs、shell_accept.sh 收起）
            window.set_hold_last_frame(std::env::var_os("NATSUME_NO_SHRINKFIX").is_none_or(|v| v.is_empty()));
            // NATSUME_NO_TXN=1：关掉同帧（对照用，见 tools/shell_accept.sh 同帧）
            window.set_present_with_transaction(std::env::var_os("NATSUME_NO_TXN").is_none_or(|v| v.is_empty()));
        }
        self.win = Some(Surface { window, surface, config });
        if let Some(s) = &self.shell {
            s.dpr.set(self.scale());
        }
        self.layout();
        self.apply_visibility();
        Ok(())
    }

    fn pins_canvas(&self, p: Placement) -> bool {
        p.follow_pointer || self.shell.as_ref().is_some_and(|s| s.sit.ext > 0.0)
    }

    /// 按摆位算渲染器窗口（外壳模式：整个夏目窗口；播放模式：画布 ∩ 给的窗口）和画布在里面的像素位置，摆窗、改层级、重配 surface。
    fn layout(&mut self) {
        let Some(p) = self.placement else { return };
        let shell_rects = self.shell_rects(p.web[2], p.web[3]);
        let side_left = self.shell.as_ref().and_then(|s| s.view.as_ref()).map(|v| v.side_left);
        let pinned = self.pins_canvas(p);
        // 跟手和扶边坐时面板顶边能进菜单栏那一条（panel_top.rs）。外壳刚报坐下、下伸还没换上的那几帧也算
        let top_free = pinned || self.shell.as_ref().and_then(|s| s.view.as_ref()).is_some_and(|v| v.sit_pinned);
        let panel = self.shell_mode;
        let Some(win) = &mut self.win else { return };
        // 空间行为在摆窗、显示之前定（只在变了时设）：窗口第一次上屏时绑在哪个桌面由它决定
        win.window.set_spaces(p.stay_desktop);
        let [x, y, w, h] = p.web;
        // 播放模式：画布按 canvas 摆（没给就是整个窗口）；外壳模式下下面按外壳的 view 算
        let c = p.canvas.unwrap_or([0.0, 0.0, w, h]);
        if panel {
            // 整窗：窗口就是 Lua 的夏目窗口，画布放在 canvas 处（可超出窗口，超出的部分本来就看不见）
            self.offscreen = w <= 0.0 || h <= 0.0;
            let fix = std::env::var_os("NATSUME_NO_SHRINKFIX").is_none_or(|v| v.is_empty());
            // 新纹理上屏前旧画面贴哪个底角。收起气泡后人物框几乎与窗口同宽，要沿用外壳的 side
            win.window.set_anchor(side_left.unwrap_or(c[0] <= 0.5));
            win.window.set_top_free(top_free);
            let actual = if self.offscreen { [x, y] } else { win.window.set_frame(x, y, w, h) };
            win.window.set_level(p.level, false);
            if let Some(n) = p.above {
                win.window.order_above(n);
            }
            // drawable 尺寸和倍率按 setFrame 之后的窗口取样（跨到别的屏时倍率可能刚变），下面的像素换算都用这份
            self.reconfigure();
            let scale = self.scale();
            let bounds = [(x * scale) as i64, (y * scale) as i64, (w * scale) as i64, (h * scale) as i64];
            // 外壳：人物框按 side / 缩放 / 钉住算，画布 = 人物框横移（躲边）；没有外壳时画布就是人物框
            let (mut cam, mut c) = shell_rects.unwrap_or((c, c));
            if pinned {
                // 面板还是可能被往下推（要摆的位置高过屏幕物理上沿）。画面和命中区仍要对准原来的按下点或座板。
                for rect in [&mut cam, &mut c] {
                    rect[0] += x - actual[0];
                    rect[1] += y - actual[1];
                }
            }
            if std::env::var_os("NATSUME_LOG_LAYOUT").is_some() {
                eprintln!("摆窗：窗口 {:?} 实际左上 {:?} 人物框 {:?} → 屏幕上人物框顶 {:.1}", p.web, actual, cam, actual[1] + cam[1]);
            }
            self.origin = [(c[0] * scale).round() as i32, (c[1] * scale).round() as i32];
            self.cam = Some(cam);
            let key = (bounds, self.origin);
            let same = self.last_layout.is_some_and(|(k, o)| k[2..] == key.0[2..] && o == key.1);
            let translated = self.last_layout.is_some_and(|(k, _)| k[..2] != key.0[..2]);
            self.last_layout = Some(key);
            if p.follow_pointer && translated && same && self.visible && !self.offscreen {
                // 窗口平移已经搬走整幅画。重复置前和重绘会抢占下一次鼠标移动，也会打断气泡的层级。
                self.sync_hit_shape();
                return;
            }
            self.place_bubble();
            self.sync_hit_shape();
            if !same {
                self.gate.invalidate();
                self.redraw_last = true;
            }
            self.apply_visibility();
            // 窗口大小变了：当场画一帧（和 setFrame 在同一个调用里、同一个事务），不等这一轮事件处理完
            if !same && fix {
                self.redraw_now();
            }
            return;
        }
        let (sx, sy) = (x + c[0], y + c[1]);
        // 播放模式：画布外框取整到整点（AppKit 窗口按整点对齐），再裁到给的窗口里
        let l = sx.floor().max(x);
        let t = sy.floor().max(y);
        let r = (sx + c[2]).ceil().min(x + w);
        let b = (sy + c[3]).ceil().min(y + h);
        self.offscreen = r <= l || b <= t;
        if !self.offscreen {
            win.window.set_frame(l, t, r - l, b - t);
        }
        win.window.set_level(p.level, true);
        self.reconfigure();
        let scale = self.scale();
        if std::env::var_os("NATSUME_LOG_LAYOUT").is_some() {
            eprintln!("摆窗（播放）：窗口 {:?} 画布 {:?} → 渲染器窗口 ({l}, {t}, {}, {}) 画布原点 {:?} 可见 {}", p.web, c, r - l, b - t, ((sx - l) * scale, (sy - t) * scale), !self.offscreen);
        }
        self.origin = [((sx - l) * scale).round() as i32, ((sy - t) * scale).round() as i32];
        self.cam = Some([sx - l, sy - t, c[2], c[3]]);
        // 只是挪了窗口（大小、画布位置都没变）：窗口里的画面照旧，不用重画
        let key = ([(l * scale) as i64, (t * scale) as i64, ((r - l) * scale) as i64, ((b - t) * scale) as i64], self.origin);
        let same_content = self.last_layout.is_some_and(|(k, o)| k[2..] == key.0[2..] && o == key.1);
        self.last_layout = Some(key);
        if !same_content {
            self.gate.invalidate();
            self.redraw_last = true;
        }
        self.apply_visibility();
    }

    /// 去网页：人物框和画布在窗口里的矩形（点）。去网页方案 第 3 节：人物框贴窗口底边、按 side 贴左右；
    /// 画布 = 人物框横移 canvas_dx·k（躲边）；扶边坐期间人物框底 = 窗口底 − ⌈下伸·k⌉（Lua 把窗口往下伸了这么多，
    /// 人物和气泡留在原处；下伸取窗口里现在含着的那份，见 sit_ext.rs）
    fn shell_rects(&self, w: f64, h: f64) -> Option<([f64; 4], [f64; 4])> {
        let s = self.shell.as_ref()?;
        let v = s.view.as_ref()?;
        let k = v.zoom;
        let (bw, bh) = (s.layout.box_w * k, s.layout.box_h * k);
        let x = if v.side_left { 0.0 } else { w - bw };
        let y = h - (s.sit.ext * k).ceil() - bh - self.placement.map_or(0.0, |p| p.bubble_below);
        Some(([x, y, bw, bh], [x + v.canvas_dx * k, y, bw, bh]))
    }

    fn reconfigure(&mut self) {
        if let (Some(win), Some(r)) = (&mut self.win, &self.renderer) {
            win.reconfigure(r.device());
        }
    }

    /// 点 → 像素的倍率：surface 当前配置所依据的那份取样（drawable、画布原点、命中图、气泡贴图一致）
    fn scale(&self) -> f64 {
        self.win.as_ref().map_or(2.0, |w| w.window.configured().scale)
    }

    fn apply_visibility(&mut self) {
        let Some(win) = &self.win else { return };
        let on = self.visible && !self.offscreen && self.placement.is_some();
        win.window.show(on);
        if on {
            self.gate.invalidate();
            self.redraw_last = true;
        }
        self.report_visibility();
    }

    /// 马上按最新的帧描述画一帧（摆窗改了大小时用）。正在画的时候（画的途中又摆窗）不重入，留给这一轮末尾
    fn redraw_now(&mut self) {
        if self.drawing {
            if let Some(w) = &self.win {
                w.window.trace("当场重画跳过（正在画）");
            }
            return;
        }
        let d = match self.pending.take() {
            Some(d) => Some(d),
            None => self.last_desc.clone(),
        };
        if let Some(d) = d {
            self.redraw_last = false;
            self.compute_and_draw(&d, true);
            self.last_desc = Some(d);
        }
    }

    /// 算一条帧描述并画。窗口不可画时不算（省 CPU），并让核心下次一定给出绘制项。
    fn compute_and_draw(&mut self, d: &FrameDesc, force: bool) {
        self.drawing = true;
        self.compute_and_draw_inner(d, force);
        self.drawing = false;
    }

    fn compute_and_draw_inner(&mut self, d: &FrameDesc, force: bool) {
        let view = match d {
            FrameDesc::Engine(e) => match serde_json::from_value::<View>(Value::Object(e.view.clone())) {
                Ok(v) => v,
                Err(err) => {
                    transport::send(&Out::Warn { why: format!("引擎给的 view 看不懂：{err}") });
                    return;
                }
            },
        };
        // view 尺寸变了 → 画布矩形变了 → 重新摆窗
        if self.last_view.as_ref().map(|v| (v.width, v.height)) != Some((view.width, view.height)) {
            self.last_view = Some(view.clone());
            self.layout();
        }
        self.last_view = Some(view.clone());
        let Some(mut core) = self.core.take() else { return };
        if !self.drawable() {
            core.invalidate();
        } else {
            if force {
                core.invalidate();
            }
            let t0 = Instant::now();
            // 像素阈值 → 模型坐标；view 变了（缩放、根点、裁切…）一定重画
            let limit = match view.resolve() {
                Ok(r) if self.gate.threshold_px > 0.0 && self.drawn_view.as_ref() == Some(&view) => (self.gate.threshold_px / r.scale) as f32,
                _ => {
                    core.invalidate();
                    0.0
                }
            };
            let r = match d {
                FrameDesc::Engine(e) => core.frame_desc(e, limit),
            };
            match r {
                Ok(f) => {
                    self.computed += 1;
                    self.core_ms += t0.elapsed().as_secs_f64() * 1000.0;
                    self.gate.note(!f.unchanged);
                    if f.unchanged {
                        // 和上次画的肉眼无差：不转绘制项、不画、不 present
                        self.unchanged += 1;
                    } else {
                        self.present(&f.items, &view);
                        self.drawn_view = Some(view);
                    }
                }
                Err(why) => transport::send(&Out::Warn { why }),
            }
        }
        self.core = Some(core);
    }

    fn occlusion(&mut self, o: bool) {
        self.occluded = o;
        self.report_visibility();
        if !o {
            self.gate.invalidate();
            self.redraw_last = true;
        }
    }

    fn drawable(&self) -> bool {
        self.visible && !self.occluded && !self.offscreen && self.win.is_some()
    }

    fn report_visibility(&mut self) {
        let on = self.drawable() && self.placement.is_some() && self.fade.as_ref().is_none_or(|f| f.value(Instant::now()) > 0.01);
        if self.shell_mode && self.reported_visible != Some(on) {
            self.reported_visible = Some(on);
            // 带上系统窗口号：Lua 用 hs.spaces.windowSpaces 查她在哪个桌面（#152 第二步，跟着她的小窗口绑在她的桌面）
            let window = self.win.as_ref().and_then(|w| w.window.window_number());
            transport::send_value(&json!({"type":"presentation","visible":on,"window":window}));
        }
    }

    /// 画一帧（变化判断说不用画就直接返回）。
    fn draw(&mut self, items: &[Item], view: &View) {
        if !self.drawable() || !self.gate.should_draw(items, view) {
            return;
        }
        self.present(items, view);
    }

    /// 不经变化判断直接画（核心那条路已经判过）。
    fn present(&mut self, items: &[Item], view: &View) {
        // 验收用：NATSUME_NO_PERSON=1 不画人物（只看雨丝、气泡）
        let items: &[Item] = if std::env::var_os("NATSUME_NO_PERSON").is_some_and(|v| !v.is_empty()) { &[] } else { items };
        let (Some(win), Some(r)) = (&mut self.win, &mut self.renderer) else { return };
        if std::env::var_os("NATSUME_LOG_LAYOUT").is_some() && self.frames % 30 == 0 {
            eprintln!("画：{} 项，view {:?}，surface {}×{}，原点 {:?}", items.len(), view, win.config.width, win.config.height, self.origin);
        }
        let frame = match win.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(f) | wgpu::CurrentSurfaceTexture::Suboptimal(f) => f,
            wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                win.window.trace("取纹理失败（Outdated / Lost），重配");
                win.surface.configure(r.device(), &win.config);
                let b = win.window.configured();
                win.window.surface_configured(b);
                self.gate.invalidate();
                self.redraw_last = true;
                return;
            }
            other => {
                win.window.trace(&format!("取纹理失败（{other:?}）"));
                self.gate.invalidate();
                self.redraw_last = true;
                return;
            }
        };
        let tv = frame.texture.create_view(&Default::default());
        let overlays: Vec<&Overlay> = self.bubble.as_ref().filter(|b| bubble_ready(b)).map(|b| &b.overlay).into_iter().collect();
        let lines = self.rain.as_ref().map(|rain| rain.lines(win.window.configured().scale));
        match r.render(items, view, &Target { view: &tv, width: win.config.width, height: win.config.height, format: win.config.format, origin: self.origin, overlays: &overlays, lines }) {
            Ok(s) => {
                self.frames += 1;
                self.render_ms += s.cpu_ms;
            }
            Err(e) => {
                transport::send(&Out::Error { why: e });
                return;
            }
        }
        win.present(r.queue(), frame);
        // 回收已完成提交的临时资源（上传纹理/缓冲用的暂存区）；不等 GPU
        let _ = r.device().poll(wgpu::PollType::Poll);
        // 命中图：画面变了；光标在附近才拷（不在附近什么都不做）
        self.hit_stale = true;
        if self.shell_mode && win.window.cursor_near() && r.request_hit_map() {
            self.hit_stale = false;
        }
    }

    // ---------------- 去网页第 3 步：命中、输入、气泡 ----------------

    /// 命中图拷好了就交给平台层（它按光标重判穿透）
    fn poll_hit_map(&mut self) {
        let (Some(win), Some(r)) = (&self.win, &mut self.renderer) else { return };
        if let Some(map) = r.take_hit_map() {
            win.window.set_hit_shape(|s| s.map = Some(map));
        }
    }

    /// 画布位置、人物框、气泡矩形交给平台层的命中形状
    fn sync_hit_shape(&self) {
        let Some(win) = &self.win else { return };
        let (origin, scale, cam, bubble) = (self.origin, win.window.configured().scale, self.cam, self.bubble.as_ref().map(|b| b.rect));
        win.window.set_hit_shape(|s| {
            s.origin_px = origin;
            s.scale = scale;
            s.cam = cam;
            s.bubble = bubble;
        });
    }

    fn pointer(&mut self, p: Pointer) {
        if !self.shell_mode {
            return;
        }
        match p {
            Pointer::Near => {
                // 光标刚进附近：命中图旧了（或还没有）就拷一张当前画面
                if let Some(r) = &mut self.renderer
                    && self.hit_stale
                    && r.request_hit_map()
                {
                    self.hit_stale = false;
                }
            }
            Pointer::Down { .. } | Pointer::Up { .. } | Pointer::Scroll { .. } => self.shell_input(p),
            Pointer::Motion { x, y } => {
                if self.watch_pointer {
                    transport::send_value(&json!({"type": "pointerMoved", "x": x, "y": y}));
                }
            }
            Pointer::Hover { on } => {
                transport::send_value(&json!({"type": "hover", "on": on}));
                if !on {
                    if let Some(s) = &mut self.shell { s.sh.input(ShellInput::WheelReset); }
                }
            }
            Pointer::ScrollReset => {
                if let Some(s) = &mut self.shell { s.sh.input(ShellInput::WheelReset); }
            }
        }
    }

    /// 气泡位置：去网页方案 第 3 节（人物框上方 8 点，side 左贴左边、否则贴右边）
    fn bubble_rect(&self, left: bool, h: f64) -> [f64; 4] {
        let w = text::spec::WIDTH;
        let ww = self.placement.map_or(w, |p| p.web[2]);
        let top = self.cam.map_or(0.0, |c| c[1]);
        let y = if self.placement.is_some_and(|p| p.bubble_below > 0.0) {
            let extra = self.shell.as_ref().and_then(|s| s.view.as_ref().map(|v| (s.sit.ext * v.zoom).ceil())).unwrap_or(0.0);
            top + self.cam.map_or(0.0, |c| c[3]) + extra + 8.0
        } else { top - 8.0 - h };
        [if left { 0.0 } else { ww - w }, y, w, h]
    }

    /// 摆位、倍率变了：气泡跟着挪（倍率变了要重画贴图）
    fn place_bubble(&mut self) {
        let Some(b) = &self.bubble else { return };
        let (left, h, scale0) = (b.left, b.layout.height, b.scale);
        let rect = self.bubble_rect(left, h);
        let scale = self.scale();
        if scale != scale0 {
            let b = self.bubble.take().expect("有");
            self.show_bubble(b.text, b.badge, b.left, b.head);
            return;
        }
        let (Some(r), Some(b)) = (&self.renderer, &mut self.bubble) else { return };
        b.rect = rect;
        b.overlay.place(r.queue(), [(rect[0] * scale).round() as i32, (rect[1] * scale).round() as i32]);
        let ready = bubble_ready(b);
        b.glass_on = ready;
        if let Some(win) = &mut self.win {
            win.window.set_glass(ready.then_some(rect));
        }
        self.sync_hit_shape();
        self.gate.invalidate();
        self.redraw_last = true;
    }

    /// 出一句（外壳 view 给的正文、时间头「夏目 · 时:分」、角标）；bubble 回报由外壳发
    fn show_bubble(&mut self, text: String, badge: Option<String>, left: bool, head: String) {
        let (Some(win), Some(r)) = (&self.win, &self.renderer) else {
            transport::send(&Out::Warn { why: "窗口还没建好，气泡没出".into() });
            return;
        };
        let be = self.text.get_or_insert_with(text_backend);
        let layout = text::layout_bubble(be.as_ref(), &text);
        let scale = win.window.configured().scale;
        let (pw, ph, px) = be.render_bubble(&layout, &head, badge.as_deref(), &text::Theme::dark(), scale);
        let rect = self.bubble_rect(left, layout.height);
        let overlay = r.make_overlay(pw, ph, &px, [(rect[0] * scale).round() as i32, (rect[1] * scale).round() as i32]);
        // 同一句重画（换位置、倍率、角标）不重新等窗口
        let since = self.bubble.as_ref().filter(|b| b.text == text).map_or_else(Instant::now, |b| b.since);
        let ready = rect[1] >= -0.5 || since.elapsed() >= BUBBLE_WAIT;
        let b = Bubble { text, head, badge, layout, left, rect, scale, overlay, since, glass_on: ready };
        self.bubble = Some(b);
        if let Some(win) = &mut self.win {
            win.window.set_glass(ready.then_some(rect));
        }
        self.sync_hit_shape();
        self.gate.invalidate();
        self.redraw_last = true;
    }

    fn hide_bubble(&mut self) {
        if self.bubble.take().is_some() {
            if let Some(win) = &mut self.win {
                win.window.set_glass(None);
            }
            self.sync_hit_shape();
            self.gate.invalidate();
            self.redraw_last = true;
        }
    }

    // ---------------- 去网页：外壳 ----------------

    /// load 带外壳配置：装外壳（报 pos、ready）
    fn start_shell(&mut self, path: &str) {
        let cfg = std::fs::read(path).map_err(|e| format!("读外壳配置 {path} 失败：{e}")).and_then(|b| serde_json::from_slice::<Value>(&b).map_err(|e| format!("外壳配置不是 JSON：{e}"))).and_then(|v| ShellConfig::from_json(&v).map_err(|e| format!("外壳配置看不懂：{}", e.0)));
        let cfg = match cfg {
            Ok(c) => c,
            Err(why) => return transport::send(&Out::Error { why }),
        };
        let t0 = Instant::now();
        let dpr = Rc::new(Cell::new(self.scale()));
        let layout = cfg.layout.clone();
        let env = shellrun::Env::new(t0, dpr.clone(), text_backend());
        let sh = Shell::new(cfg, Box::new(env));
        self.shell = Some(ShellRun { sh, t0, dpr, next: t0, last_frame: None, view: None, layout, sit: Default::default() });
        self.shell_after();
    }

    /// 调过外壳（指令、输入、帧）以后：产出发给 Lua / 交帧引擎，按新的 view 摆人物框、气泡、fade
    fn shell_after(&mut self) {
        let Some(s) = &mut self.shell else { return };
        for o in s.sh.drain() {
            match o {
                ShellOut::Msg(mut m) | ShellOut::State(mut m) => {
                    if m.get("type").and_then(Value::as_str) == Some("pasteCard")
                        && m.get("state").and_then(Value::as_str) == Some("ready")
                    {
                        use base64::Engine;
                        let images = self.renderer.as_ref().map(|r| &r.textures.images)
                            .or(self.pending_images.as_ref());
                        match images.zip(m.get("image").and_then(Value::as_str))
                            .and_then(|(images, image)| images.png_bytes(image).ok())
                        {
                            Some(bytes) => {
                                let data = base64::engine::general_purpose::STANDARD.encode(bytes);
                                m["png"] = serde_json::json!(format!("data:image/png;base64,{data}"));
                            }
                            None => m["state"] = serde_json::json!("rejected"),
                        }
                    }
                    // 扶边坐：Lua 收到这几条就改窗口大小；下伸等那条 window 到了再换（过渡段里的 sit out 和 lead bridged 见 sit_ext.rs）
                    if let Some(s) = &mut self.shell {
                        s.sit.on_message(
                            m.get("type").and_then(Value::as_str),
                            m.get("state").and_then(Value::as_str),
                            m.get("reachDown").and_then(Value::as_f64),
                            m.get("transition").and_then(Value::as_bool).unwrap_or(false),
                            Instant::now(),
                        );
                    }
                    transport::send_value(&m)
                }
                ShellOut::Frame(f) => self.pending = Some(FrameDesc::Engine(f)),
                ShellOut::Event(e) => {
                    if std::env::var_os("NATSUME_LOG_SHELL").is_some() {
                        eprintln!("外壳事件：{e}");
                    }
                }
            }
        }
        let Some(s) = &mut self.shell else { return };
        // 指令、输入可能让它开始要帧：尽快再来一帧
        s.next = s.next.min(Instant::now());
        let v = s.sh.view();
        let old = s.view.replace(v.clone());
        let moved = old.as_ref().is_none_or(|o| o.side_left != v.side_left || o.zoom != v.zoom || o.canvas_dx != v.canvas_dx || o.sit_pinned != v.sit_pinned);
        let fade_changed = old.as_ref().is_none_or(|o| o.fade != v.fade);
        if moved {
            if let Some(b) = &mut self.bubble {
                b.left = v.side_left;
            }
            self.layout();
        }
        // 气泡：正文、时间头、角标（只在悬停且气泡开着时显示）
        let want = v.bubble.as_ref().map(|b| (b.text.clone(), format!("夏目 · {}", b.time), if v.hover { v.badge.clone() } else { None }));
        let have = self.bubble.as_ref().map(|b| (b.text.clone(), b.head.clone(), b.badge.clone()));
        if want != have {
            match want {
                Some((text, head, badge)) => self.show_bubble(text, badge, v.side_left, head),
                None => self.hide_bubble(),
            }
        }
        // 下雨：开了就起一块雨；停了清空（再画一帧把雨丝擦掉）
        if v.rain != self.rain.is_some() {
            self.rain = v.rain.then(Rain::new);
            self.gate.invalidate();
            self.redraw_last = true;
        }
        if fade_changed {
            let now = Instant::now();
            let cur = self.fade.as_ref().map_or(1.0, |f| f.value(now));
            let (to, ms) = v.fade.unwrap_or((1.0, 0.0));
            self.fade = Some(Fade { from: cur, to, start: now, ms, finished: false });
            self.step_fade(now);
        }
    }

    fn rain_deadline(&mut self, now: Instant) -> Option<Instant> {
        let ready = self.drawable() && self.cam.is_some() && self.shell.as_ref().is_some_and(|s| s.view.is_some());
        self.rain.as_mut()?.clock.deadline(now, ready)
    }

    /// 下雨帧：到期才算线段，和事件循环预约唤醒共用同一个截止。
    fn rain_tick(&mut self, now: Instant) {
        if self.rain_deadline(now) != Some(now) {
            return;
        }
        let (Some(s), Some(cam), Some(win)) = (&self.shell, self.cam, &self.win) else { return };
        let Some(v) = &s.view else { return };
        let k = v.zoom;
        let (w, h) = ((s.layout.box_w * k).ceil(), (s.layout.box_h * k).ceil());
        let scale = win.window.configured().scale;
        // 雨布：贴人物框底边，side 左贴左、否则贴右
        let x0 = if v.side_left { cam[0] } else { cam[0] + cam[2] - w };
        let y0 = cam[1] + cam[3] - h;
        let Some(rain) = &mut self.rain else { return };
        rain.step(now, w, h);
        self.rain_frames += 1;
        rain.segments = rain.drops.iter().map(|&[x, y, _, l]| [((x0 + x) * scale) as f32, ((y0 + y) * scale) as f32, ((x0 + x + l * 0.18) * scale) as f32, ((y0 + y - l) * scale) as f32]).collect();
        rain.clip = [(x0 * scale).max(0.0).round() as u32, (y0 * scale).max(0.0).round() as u32, (w * scale).round() as u32, (h * scale).round() as u32];
        // 人物没变就不重画人物，只重新合成（about_to_wait 里，没有新帧时）
        self.recomposite = true;
    }

    /// 只重新合成（雨丝变了、人物没变）：画布留着上一帧，翻转拷贝 + 雨丝 + 气泡，present
    fn recomposite_now(&mut self) {
        self.recomposite = false;
        if !self.drawable() {
            return;
        }
        let (Some(win), Some(r)) = (&mut self.win, &mut self.renderer) else { return };
        let frame = match win.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(f) | wgpu::CurrentSurfaceTexture::Suboptimal(f) => f,
            _ => {
                self.redraw_last = true;
                return;
            }
        };
        let tv = frame.texture.create_view(&Default::default());
        let overlays: Vec<&Overlay> = self.bubble.as_ref().filter(|b| bubble_ready(b)).map(|b| &b.overlay).into_iter().collect();
        let lines = self.rain.as_ref().map(|rain| rain.lines(win.window.configured().scale));
        let target = Target { view: &tv, width: win.config.width, height: win.config.height, format: win.config.format, origin: self.origin, overlays: &overlays, lines };
        if r.recomposite(&target) {
            win.present(r.queue(), frame);
        } else {
            // 画布不能用（格式、位置变了）：整帧重画
            drop(frame);
            self.gate.invalidate();
            self.redraw_last = true;
        }
    }

    /// fade 动画走一步（整窗不透明度）
    fn step_fade(&mut self, now: Instant) {
        let (Some(f), Some(win)) = (&mut self.fade, &self.win) else { return };
        if f.finished {
            return;
        }
        win.window.set_alpha(f.value(now));
        f.finished = f.done(now);
        self.report_visibility();
    }

    /// 外壳到点了就调一帧
    fn shell_tick(&mut self, now: Instant) {
        let Some(s) = &mut self.shell else { return };
        if now < s.next {
            return;
        }
        s.sh.frame();
        self.shell_frames += 1;
        s.schedule(now);
        let next = s.next;
        self.shell_after();
        if let Some(s) = &mut self.shell {
            s.next = next;
        }
    }

    /// 去网页：点到她交给外壳（判定、双击、滚轮攒量都在外壳里）；y = 离人物框顶多少点
    fn shell_input(&mut self, p: Pointer) {
        use natsume_render::hit::Hit;
        use natsume_render::input::pointer::{Button, released_on_person};
        let Some(win) = &self.win else { return };
        let (x, y) = match p {
            Pointer::Down { x, y, .. } | Pointer::Up { x, y, .. } | Pointer::Scroll { x, y, .. } => (x, y),
            _ => return,
        };
        let (hit, in_cam, _) = win.window.hit_at(x, y);
        let on_her = matches!(hit, Hit::Person { .. });
        let top = self.cam.map_or(0.0, |c| c[1]);
        if std::env::var_os("NATSUME_LOG_INPUT").is_some() {
            eprintln!("输入：{p:?} → {hit:?}（人物框里 {in_cam}，离框顶 {:.1} 点）", y - top);
        }
        let ev = match p {
            Pointer::Down { button: Button::Right, screen, .. } | Pointer::Down { button: Button::Left, ctrl: true, screen, .. } => {
                self.pressed_on_her = None;
                on_her.then(|| match screen {
                    Some(screen) => ShellInput::RightClickAt {
                        y: y - top, screen, control_left: matches!(p, Pointer::Down { button: Button::Left, .. }),
                    },
                    None => ShellInput::RightClick { y: y - top },
                })
            }
            Pointer::Down { button: Button::Left, screen, .. } => {
                self.pressed_on_her = on_her.then_some(screen.unwrap_or([x, y]));
                on_her.then(|| match screen {
                    Some(screen) => {
                        // 贴顶坐席的画布在面板里面偏移过，重新拎起时要抓住画出来的那个点。
                        let offset = self.placement.filter(|p| self.pins_canvas(*p))
                            .map_or([x, y], |p| [screen[0] - p.web[0], screen[1] - p.web[1]]);
                        ShellInput::DownAt { screen, offset }
                    }
                    None => ShellInput::Down,
                })
            }
            Pointer::Up { button: Button::Left, screen, clicks, .. } => {
                let point = screen.unwrap_or([x, y]);
                let pressed = self.pressed_on_her.take();
                // 按在她身上的那一下松开了：不管松在哪都回报。Electron 宿主靠它收尾拖动（Lua 用自己的 eventtap，不看这条）。
                if pressed.is_some() {
                    transport::send_value(&json!({"type":"up","screen":point}));
                }
                released_on_person(pressed, point, hit).then(|| {
                    let cam = self.cam.unwrap_or([0.0; 4]);
                    let bounds = [point[0] - x + cam[0], point[1] - y + cam[1], cam[2], cam[3]];
                    ShellInput::ClickAt { y: y - top, sample: ClickSample { point, bounds, count: clicks } }
                })
            }
            // AppKit 往上滚为正；外壳的 delta_y 往下滚为正。
            Pointer::Scroll { dy, precise, alt, phase, at_ms, .. } => {
                Some(ShellInput::Scroll { alt: alt && on_her, delta_y: -dy, precise, phase, at_ms })
            }
            _ => None,
        };
        if let (Some(ev), Some(s)) = (ev, &mut self.shell) {
            s.sh.input(ev);
            self.shell_after();
        }
    }

    fn metrics(&mut self) {
        let secs = self.metric_from.elapsed().as_secs_f64();
        if secs < 10.0 {
            return;
        }
        let (tb, rt) = self.renderer.as_ref().map(|r| (r.textures.bytes, r.textures.resident_count())).unwrap_or((0, 0));
        let (seen, drawn) = (self.gate.seen - self.seen0, self.gate.drawn - self.drawn0);
        transport::send(&Out::Metrics {
            frames: self.frames,
            seconds: secs,
            render_ms: if self.frames > 0 { self.render_ms / self.frames as f64 } else { 0.0 },
            frames_ignored: self.ignored,
            frames_computed: self.computed,
            core_ms: if self.computed > 0 { self.core_ms / self.computed as f64 } else { 0.0 },
            frames_unchanged: self.unchanged,
            frames_seen: seen,
            frames_skipped: seen - drawn,
            texture_bytes: tb,
            resident_textures: rt,
            gpu_allocated: self.renderer.as_ref().and_then(|r| platform::gpu_allocated(r.device())),
            shell_frames: self.shell.as_ref().map(|_| self.shell_frames),
            timer_wakes: self.timer_wakes,
            rain_frames: self.rain_frames,
        });
        (self.metric_from, self.frames, self.render_ms, self.ignored, self.seen0, self.drawn0) = (Instant::now(), 0, 0.0, 0, self.gate.seen, self.gate.drawn);
        (self.computed, self.core_ms, self.unchanged, self.shell_frames) = (0, 0.0, 0, 0);
        self.timer_wakes = 0;
        self.rain_frames = 0;
    }

    fn handle(&mut self, el: &ActiveEventLoop, msg: In) {
        match msg {
            In::Load { pack, shell } => {
                let t = Instant::now();
                match core_input::open_pack(Path::new(&pack)) {
                    Ok((core, images)) => {
                        let n = images.len();
                        eprintln!("读包：核心装包 + {n} 张图（只记位置）{:.0} 毫秒", t.elapsed().as_secs_f64() * 1000.0);
                        match &mut self.renderer {
                            Some(r) => {
                                r.replace_images(images);
                                // 换了模型：按地址常驻的模板数组作废
                                r.forget_static();
                            }
                            None => self.pending_images = Some(images),
                        }
                        self.core = Some(core);
                        let freed = platform::release_free_memory();
                        eprintln!("读包后还给系统 {:.1} MB 空闲内存", freed as f64 / 1e6);
                        self.gate.invalidate();
                        transport::send(&Out::Ready { images: n });
                        // 去网页：装外壳（外壳的 ready 带 box、gap，和上面这条带 images 的分开）
                        match (self.shell_mode, shell) {
                            (true, Some(path)) => self.start_shell(&path),
                            (true, None) => transport::send(&Out::Error { why: "--shell 模式的 load 要带 shell（shell.json 路径）".into() }),
                            _ => {}
                        }
                    }
                    Err(why) => transport::send(&Out::Error { why }),
                }
            }
            In::Window { x, y, w, h, level, canvas, above, follow_pointer, bubble_below, stay_desktop } => {
                let canvas = if self.shell_mode { None } else { canvas.or(self.placement.and_then(|p| p.canvas)) };
                let p = Placement { web: [x, y, w, h], level, canvas, above, follow_pointer, bubble_below, stay_desktop };
                // 扶边坐：报过 sit 以后来的第一条 window 已经按新的下伸改了大小
                let sat = self.shell.as_mut().is_some_and(|s| s.sit.on_window());
                if self.placement != Some(p) || sat {
                    self.placement = Some(p);
                    self.layout();
                }
            }
            In::Install { enabled, feedback } => {
                let (Some(core), Some(s)) = (&self.core, &mut self.shell) else {
                    return transport::send(&Out::Error { why: "还没 load（带外壳配置）就收到 install".into() });
                };
                let cfg = EngineConfig { model: core.model(), action_set: core.action_set.clone(), enabled, feedback, local_time: Rc::new(shellrun::local_time) };
                if let Err(e) = s.sh.install_engine(cfg) {
                    transport::send_value(&json!({"type": "engine", "state": "failed", "why": e.0.clone()}));
                    transport::send(&Out::Error { why: format!("引擎装不上：{}", e.0) });
                }
                self.shell_after();
            }
            In::WatchPointer { on } => {
                self.watch_pointer = on;
                if let Some(win) = &self.win { win.window.watch_pointer(on); }
            }
            In::DragWindows { request } => {
                std::thread::spawn(move || {
                    let rows = platform::drag_windows();
                    transport::send_value(&json!({"type":"dragWindows","request":request,"rows":rows}));
                });
            }
            In::Status => {
                let status = self.shell.as_mut().and_then(|s| s.sh.interface_status()).unwrap_or(Value::Null);
                let frame = self.last_desc.as_ref().map(|FrameDesc::Engine(f)| json!({
                    "name": f.name, "seatFeedback": f.view.get("seatFeedback").and_then(|cue| cue.get("kind"))
                }));
                let panel = self.win.as_ref().map(|win| win.window.backing().points);
                let backing = self.win.as_ref().map(|win| win.window.backing_report());
                let window = self.win.as_ref().and_then(|win| win.window.window_number());
                transport::send_value(&json!({"type": "status", "interface": INTERFACE_VERSION, "pointerUp": true, "status": status, "frame":frame, "panel":panel, "window":window,
                    "backing":backing, "bubble":self.bubble.as_ref().map(|b| b.rect), "visible":self.reported_visible}));
            }
            In::Natsume { func, arg } => match &mut self.shell {
                Some(s) => {
                    // 坐着被拎起的过渡段播完：Lua 先 sitDone 再缩窗口，下伸等缩窗口那条 window 一起换（sit_ext.rs）
                    if func == "sitDone" {
                        s.sit.on_sit_done(Instant::now());
                    }
                    // Lua 的空表编码成 []：外壳把非对象当空对象
                    let r = s.sh.command(&func, &arg);
                    if std::env::var_os("NATSUME_LOG_SHELL").is_some() {
                        eprintln!("外壳指令 {func} → {r}");
                    }
                    self.shell_after();
                }
                None => transport::send(&Out::Warn { why: format!("外壳没装（要 --shell 起、load 带 shell），natsume.{func} 没做") }),
            },
            In::Test { input, y, alt, dy, reduced } => {
                let Some(s) = &mut self.shell else { return transport::send(&Out::Warn { why: "test 只在 --shell 模式下有用".into() }) };
                let h = s.layout.box_h * s.view.as_ref().map_or(1.0, |v| v.zoom);
                if let Some(v) = reduced {
                    s.sh.set_reduced_motion(v);
                }
                let ev = match input.as_deref() {
                    Some("click") => Some(ShellInput::Click { y: y * h }),
                    Some("rightClick") => Some(ShellInput::RightClick { y: y * h }),
                    Some("down") => Some(ShellInput::Down),
                    Some("wheel") => Some(ShellInput::Wheel { alt, delta_y: dy }),
                    _ => None,
                };
                if let Some(ev) = ev {
                    s.sh.input(ev);
                }
                self.shell_after();
            }
            In::Show => {
                self.visible = true;
                self.apply_visibility();
            }
            In::Hide => {
                self.visible = false;
                self.apply_visibility();
            }
            In::Quit => el.exit(),
        }
    }
}

impl ApplicationHandler<Ev> for App {
    fn resumed(&mut self, el: &ActiveEventLoop) {
        if self.win.is_some() {
            return;
        }
        if let Err(e) = self.create_window(el) {
            transport::send(&Out::Error { why: e });
            el.exit();
            return;
        }
        if let (Some(p), Some(win)) = (&mut self.placement, &self.win) {
            // 播放模式：画布的点尺寸按真实倍率重算
            if p.canvas.is_none() && self.play.is_some() {
                let s = win.window.configured().scale;
                p.web[2] *= 2.0 / s;
                p.web[3] *= 2.0 / s;
            }
        }
        self.layout();
        self.next = Instant::now();
        el.set_control_flow(ControlFlow::WaitUntil(self.next + Duration::from_secs(1)));
    }

    fn new_events(&mut self, el: &ActiveEventLoop, cause: StartCause) {
        match cause {
            StartCause::ResumeTimeReached { .. } => self.timer_wakes += 1,
            StartCause::Init => {}
            _ => return,
        }
        let now = Instant::now();
        if let Some(mut play) = self.play.take() {
            if play.deadline.is_some_and(|d| now >= d) {
                el.exit();
                return;
            }
            let i = play.index % play.frames.len();
            self.draw(&play.frames[i].items, &play.frames[i].view);
            play.index += 1;
            while self.next <= now {
                self.next += play.period;
            }
            self.play = Some(play);
            el.set_control_flow(ControlFlow::WaitUntil(self.next));
        } else {
            el.set_control_flow(ControlFlow::WaitUntil(now + Duration::from_secs(10)));
        }
        self.shell_tick(now);
        self.rain_tick(now);
        self.step_fade(now);
        // 光标在不在附近（进了附近平台层装鼠标移动监听）
        if self.shell_mode
            && let Some(w) = &self.win
        {
            let seat = self.shell.as_ref().and_then(|s| s.view.as_ref()).filter(|v| v.sit_pinned);
            let due = seat.is_some() && self.next_seat_pointer.is_none_or(|next| now >= next);
            let point = w.window.track(due && self.reported_visible == Some(true));
            if seat.is_none() {
                self.next_seat_pointer = None;
            } else if due && (point.is_some() || self.next_seat_pointer.is_some()) {
                // 远离时只送一次离开。近窗时沿用主循环的唤醒，不另起计时器。
                self.next_seat_pointer = point.map(|_| now + Duration::from_millis(50));
                if let (Some(cam), Some(view)) = (self.cam, seat) {
                    let arg = point.map_or_else(|| json!({}), |[x, y]| json!({
                        "x": (x - cam[0]) / view.zoom, "y": (y - cam[1]) / view.zoom
                    }));
                    if let Some(s) = &mut self.shell && s.sh.command("seatPointer", &arg) == json!(true) {
                        s.next = now;
                    }
                }
            }
        }
        self.metrics();
    }

    /// 这一轮事件处理完：只算最新的那条帧描述（中间积压的直接丢，比如读包那一秒里来的）
    fn about_to_wait(&mut self, el: &ActiveEventLoop) {
        self.poll_hit_map();
        // 命中图在飞：到点醒来
        let mut wake: Vec<Instant> = Vec::new();
        if self.renderer.as_ref().is_some_and(|r| r.hit_map_pending()) {
            wake.push(Instant::now() + Duration::from_millis(4));
        }
        // 整窗模式、显示着：最慢 100 毫秒看一次光标（光标在远处时没装鼠标移动监听，靠这个发现它过来了）
        if self.shell_mode && self.visible && self.win.is_some() {
            wake.push(Instant::now() + Duration::from_millis(100));
        }
        // 外壳的下一帧、fade 动画、等窗口放得下气泡
        // 扶边坐报了 sit、Lua 的 window 迟迟不来（Lua 卡住或没在改窗口）：1 秒后照外壳的换
        let now0 = Instant::now();
        if let Some(s) = &mut self.shell
            && s.sit.on_tick(now0)
        {
            self.layout();
        }
        if let Some(due) = self.shell.as_ref().and_then(|s| s.sit.deadline()) {
            wake.push(due);
        }
        if let Some(s) = &self.shell {
            wake.push(s.next);
        }
        let now = Instant::now();
        if self.fade.as_ref().is_some_and(|f| !f.finished) {
            wake.push(now + shellrun::FRAME);
        }
        if let Some(deadline) = self.rain_deadline(now) {
            wake.push(deadline);
        }
        if let Some(b) = &self.bubble
            && !bubble_ready(b)
        {
            wake.push(b.since + BUBBLE_WAIT);
        }
        // 窗口长到放得下了（或等够了）：毛玻璃和贴图现在显示
        if self.bubble.as_ref().is_some_and(|b| bubble_ready(b) && !b.glass_on) {
            self.place_bubble();
        }
        if let Some(t) = wake.into_iter().min() {
            let t = match el.control_flow() {
                ControlFlow::WaitUntil(c) if c < t => c,
                _ => t,
            };
            el.set_control_flow(ControlFlow::WaitUntil(t));
        }
        if let Some(d) = self.pending.take() {
            // 摆位、可见性刚变过：这一帧不管像不像都要画
            self.compute_and_draw(&d, self.redraw_last);
            self.last_desc = Some(d);
            self.redraw_last = false;
        } else if self.redraw_last {
            self.redraw_last = false;
            if let Some(d) = self.last_desc.clone() {
                self.compute_and_draw(&d, true);
            }
        } else if self.recomposite {
            self.recomposite_now();
        }
        self.recomposite = false;
    }

    fn user_event(&mut self, el: &ActiveEventLoop, ev: Ev) {
        match ev {
            Ev::Msg(m) => self.handle(el, m),
            Ev::Bad(why) => transport::send(&Out::Warn { why }),
            // 连接断了 = Lua 停了；播放模式的标准输入可能本来就是空的，不因此退出
            Ev::Closed => {
                if self.play.is_none() {
                    el.exit();
                }
            }
            Ev::Pointer(p) => self.pointer(p),
            Ev::Occluded(o) => self.occlusion(o),
            Ev::Rescaled => {
                // 先按新倍率重配 surface，外壳的 dpr 和摆窗都用这份取样
                if let Some(w) = &self.win {
                    w.window.trace("换倍率");
                }
                self.reconfigure();
                let scale = self.scale();
                if let Some(s) = &mut self.shell && s.dpr.replace(scale) != scale {
                    s.sh.viewport_changed();
                    self.shell_after();
                }
                self.last_layout = None;
                self.layout();
            }
            Ev::ReducedMotion(v) => {
                if let Some(s) = &mut self.shell {
                    s.sh.set_reduced_motion(v);
                    self.shell_after();
                }
            }
        }
    }

    fn window_event(&mut self, _el: &ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        match event {
            WindowEvent::Resized(_) => {
                self.reconfigure();
                self.gate.invalidate();
                self.redraw_last = true;
            }
            // 换到不同倍率的屏幕：画布像素位置要重算
            WindowEvent::ScaleFactorChanged { .. } => self.layout(),
            WindowEvent::Occluded(o) => self.occlusion(o),
            _ => {}
        }
    }
}

/// 气泡文字的平台后端（Mac：Core Text）
fn text_backend() -> Box<dyn TextBackend> {
    #[cfg(target_os = "macos")]
    {
        Box::new(text::mac::CoreText::default())
    }
    #[cfg(not(target_os = "macos"))]
    {
        unimplemented!("气泡文字：Windows 以后用 DirectWrite")
    }
}

/// 气泡出来以后最多等窗口长到放得下多久（Lua 收到 bubble 回报才改窗口大小）
const BUBBLE_WAIT: Duration = Duration::from_millis(250);

/// 气泡能不能显示：窗口已经放得下（气泡顶不在窗口上沿外），或者等够了
fn bubble_ready(b: &Bubble) -> bool {
    b.rect[1] >= -0.5 || b.since.elapsed() >= BUBBLE_WAIT
}
