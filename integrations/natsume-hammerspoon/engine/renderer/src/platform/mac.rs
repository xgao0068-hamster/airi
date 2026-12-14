//! Mac：夏目的窗口是一个**不激活面板**（NSPanel + nonactivatingPanel，去网页第 3 步），不用 winit 的窗口——
//! winit 只会开普通 NSWindow，点了会激活本进程、抢走前台（11-12 panel_probe 验证过面板点了前台不变）。
//! winit 只留着跑事件循环（NSApplication、定时器、套接字消息）。
//!
//! 窗口里的视图（自下而上）：
//! - 根视图（contentView）
//!   - 毛玻璃 NSVisualEffectView（气泡矩形，用户 11-12 看图选的 (a) 公开做法：hudWindow 材质、behindWindow、深色外观）
//!   - 画面视图 `NatsumeView`（铺满，收鼠标）。它的根图层下挂一个**我们自己建、自己管的** CAMetalLayer，
//!     wgpu 直接画进这个图层（SurfaceTargetUnsafe::CoreAnimationLayer）。图层的倍率、drawable 尺寸、位置大小
//!     都只在这里设，取样和摆法见 natsume_render::backing。
//!
//! 命中和穿透（hit.rs）：面板平时 ignoresMouseEvents = true；全局 + 本进程的鼠标移动监听（加上每次出帧后 `rehit`）
//! 看光标在窗口里的位置，按命中图判是不是点在她不透明处或气泡上，是就切成 false，结果变了才切。按住鼠标期间不切（拖动途中窗口在挪）。
//! 省电：鼠标移动监听**只在光标进了窗口附近（四周 NEAR 点内）时才装**——全局监听装着时，光标在屏幕哪儿动都会叫醒本进程
//! （11-12 实测光标在远处每秒动 100 次，渲染器 CPU 0.4% → 2.5%）。光标在远处时由主循环每拍（≤ 100 毫秒）调 `track` 看一眼光标位置，
//! 进了附近再装；出了附近下一拍卸掉。
//!
//! 其余照旧：透明、无阴影、所有桌面空间、不进窗口循环、按 Hammerspoon 坐标摆窗、CAMetalLayer 标 sRGB。
//! 调试：`NATSUME_LOG_BACKING=1` 在摆窗、配 surface、换倍率、提交新尺寸纹理时各打一行几何（stderr）。

use std::cell::{Cell, RefCell};
use std::ptr::NonNull;

use block2::RcBlock;
use natsume_core::shell::ScrollPhase;
use natsume_render::backing::{self, Backing, Gravity};
use natsume_render::hit::{Hit, HitShape};
use natsume_render::input::pointer::{Button, Pointer};
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, ProtocolObject};
use objc2::{MainThreadMarker, MainThreadOnly, define_class, msg_send};
use objc2_app_kit::{
    NSAppearance, NSAppearanceCustomization, NSAppearanceNameDarkAqua, NSAutoresizingMaskOptions, NSBackingStoreType, NSColor, NSEvent, NSEventMask,
    NSEventModifierFlags, NSEventPhase, NSEventType, NSPanel, NSScreen, NSView, NSVisualEffectBlendingMode, NSVisualEffectMaterial, NSVisualEffectState, NSVisualEffectView,
    NSWindowCollectionBehavior, NSWindowDidChangeBackingPropertiesNotification, NSWindowDidChangeOcclusionStateNotification, NSWindowOcclusionState,
    NSWindowOrderingMode, NSWindowStyleMask, NSWorkspace, NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification,
};
use objc2_foundation::{NSDictionary, NSNotification, NSNotificationCenter, NSNull, NSObjectProtocol, NSPoint, NSRect, NSSize, ns_string};
use objc2_core_foundation::{CGPoint, CGRect, CGSize};
use objc2_quartz_core::{CAAction, CAMetalLayer};
use winit::event_loop::{EventLoopBuilder, EventLoopProxy};

use crate::panel_top;
use crate::transport::Ev;

/// 光标离窗口多远以内算「附近」（点）：进了这一圈才装鼠标移动监听、要命中图。
/// 光标在远处时主循环最慢 100 毫秒看一次，这一圈要够宽，快速甩过来时监听也来得及装上
const NEAR: f64 = 120.0;

/// 拖动途中的一次后台快照，只传窗口几何和遮挡判定所需的字段，保留系统前后顺序。
pub fn drag_windows() -> Option<Vec<serde_json::Value>> {
    use objc2_core_foundation::{CFDictionary, CFNumber, CFString, CFType, CGRect};
    use objc2_core_graphics::{CGWindowListCopyWindowInfo, CGWindowListOption, CGRectMakeWithDictionaryRepresentation,
        kCGWindowAlpha, kCGWindowBounds, kCGWindowLayer, kCGWindowNumber, kCGWindowOwnerPID};
    let windows = CGWindowListCopyWindowInfo(CGWindowListOption::OptionOnScreenOnly | CGWindowListOption::ExcludeDesktopElements, 0)?;
    // Core Graphics 返回 CFDictionary 数组，每个字典的键为 CFString，值均为 CF 对象。
    let rows = unsafe { windows.cast_unchecked::<CFDictionary<CFString, CFType>>() };
    Some(rows.iter().filter_map(|row| {
        let num = |key| row.get(key)?.downcast_ref::<CFNumber>()?.as_i64();
        if num(unsafe { kCGWindowLayer })? != 0 { return None; }
        let id = num(unsafe { kCGWindowNumber })?;
        let pid = num(unsafe { kCGWindowOwnerPID })?;
        let alpha = row.get(unsafe { kCGWindowAlpha }).and_then(|v| v.downcast_ref::<CFNumber>()?.as_f64()).unwrap_or(1.0);
        let bounds = row.get(unsafe { kCGWindowBounds })?;
        let mut rect = CGRect::default();
        if !unsafe { CGRectMakeWithDictionaryRepresentation(Some(bounds.downcast_ref::<CFDictionary>()?), &mut rect) } { return None; }
        Some(serde_json::json!({"kCGWindowNumber":id,"kCGWindowOwnerPID":pid,"kCGWindowAlpha":alpha,
            "kCGWindowBounds":{"X":rect.origin.x,"Y":rect.origin.y,"Width":rect.size.width,"Height":rect.size.height}}))
    }).collect())
}

pub fn configure_event_loop<T: 'static>(b: &mut EventLoopBuilder<T>) {
    use winit::platform::macos::{ActivationPolicy, EventLoopBuilderExtMacOS};
    // 不出 Dock 图标、不进 ⌘Tab、不抢前台
    b.with_activation_policy(ActivationPolicy::Accessory).with_default_menu(false).with_activate_ignoring_other_apps(false);
}

/// 视图、鼠标监听共用的状态（都在主线程）
struct Shared {
    panel: Retained<NSPanel>,
    proxy: EventLoopProxy<Ev>,
    shape: HitShape,
    /// 收不收输入（第 3 步临时开关；关着时面板一直穿透，同以前网页薄壳下的样子）
    input: bool,
    /// 现在接不接鼠标、左键是不是按着（按着不切）、光标在不在她身上、在不在窗口附近
    accepting: bool,
    pressed: bool,
    hover: bool,
    near: bool,
    /// 装着的鼠标移动监听（全局 + 本进程）；只在附近时装
    monitors: Vec<Retained<AnyObject>>,
    watch_pointer: bool,
    last_pointer: Option<[f64; 2]>,
    primary_top: f64,
}

thread_local! {
    static SHARED: RefCell<Option<Shared>> = const { RefCell::new(None) };
}

fn with<R>(f: impl FnOnce(&mut Shared) -> R) -> Option<R> {
    SHARED.with(|s| s.borrow_mut().as_mut().map(f))
}

fn send(s: &Shared, p: Pointer) {
    let _ = s.proxy.send_event(Ev::Pointer(p));
}

/// 装上鼠标移动监听：别的应用收到的移动（我们穿透时，全局）+ 发给本进程的（我们接鼠标时）
fn install_monitors(s: &mut Shared) {
    if !s.monitors.is_empty() {
        return;
    }
    let mask = NSEventMask::MouseMoved | NSEventMask::LeftMouseDragged | NSEventMask::RightMouseDragged | NSEventMask::FlagsChanged;
    let handle = |e: NonNull<NSEvent>| {
        // AppKit 在监听回调期间持有对象。
        let event = unsafe { e.as_ref() };
        with(|s| {
            if event.r#type() == NSEventType::FlagsChanged {
                if !event.modifierFlags().contains(NSEventModifierFlags::Option) {
                    send(s, Pointer::ScrollReset);
                }
            } else {
                rehit_shared(s);
            }
        });
    };
    let global = RcBlock::new(move |e: NonNull<NSEvent>| {
        handle(e);
    });
    if let Some(m) = NSEvent::addGlobalMonitorForEventsMatchingMask_handler(mask, &global) {
        s.monitors.push(m);
    }
    let local = RcBlock::new(move |e: NonNull<NSEvent>| -> *mut NSEvent {
        handle(e);
        e.as_ptr()
    });
    if let Some(m) = unsafe { NSEvent::addLocalMonitorForEventsMatchingMask_handler(mask, &local) } {
        s.monitors.push(m);
    }
}

fn remove_monitors(s: &mut Shared) {
    for m in s.monitors.drain(..) {
        unsafe { NSEvent::removeMonitor(&m) };
    }
}

/// 按光标现在的位置重判接不接鼠标（监听、出帧后、命中图更新后都调）
fn rehit_shared(s: &mut Shared) -> [f64; 2] {
    let f = s.panel.frame();
    let p = NSEvent::mouseLocation();
    let (x, y) = (p.x - f.origin.x, f.origin.y + f.size.height - p.y);
    let (w, h) = (f.size.width, f.size.height);
    let margin_x = if s.watch_pointer { NEAR.max(w / 2.0) } else { NEAR };
    let near = s.input && s.panel.isVisible() && s.panel.alphaValue() > 0.01
        && x >= -margin_x && y >= -NEAR && x <= w + margin_x && y <= h + NEAR;
    if s.watch_pointer {
        let point = [p.x, s.primary_top - p.y];
        // 同一点的重绘和 track 不重复发；离开附近时也通知一次，撤销停留。
        let current = near.then_some(point);
        if current != s.last_pointer {
            s.last_pointer = current;
            send(s, Pointer::Motion { x: point[0], y: point[1] });
        }
    }
    if near != s.near {
        s.near = near;
        if near {
            // 卸监听在主循环的 track 里做（这里可能正在监听的回调里）
            install_monitors(s);
            send(s, Pointer::Near);
        }
    }
    let hit = if near && x >= 0.0 && y >= 0.0 && x < w && y < h { s.shape.at(x, y) } else { Hit::None };
    let want = s.input && (s.pressed || hit != Hit::None);
    if want != s.accepting {
        s.accepting = want;
        s.panel.setIgnoresMouseEvents(!want);
    }
    let hover = matches!(hit, Hit::Person { .. });
    if hover != s.hover {
        s.hover = hover;
        send(s, Pointer::Hover { on: hover });
    }
    [x, y]
}

thread_local! {
    /// 面板顶边现在能不能进菜单栏那一条。单独放、不进 SHARED：AppKit 可能在 SHARED 借着的时候回调到面板
    static TOP_FREE: Cell<bool> = const { Cell::new(false) };
}

define_class!(
    /// 夏目的面板：只改一件事，放开时顶边能摆到屏幕物理上沿（PRO-681，见 panel_top.rs）
    #[unsafe(super(NSPanel))]
    #[thread_kind = MainThreadOnly]
    #[name = "NatsumePanel"]
    struct NatsumePanel;

    impl NatsumePanel {
        #[unsafe(method(constrainFrameRect:toScreen:))]
        fn constrain_frame_rect(&self, frame: NSRect, screen: Option<&NSScreen>) -> NSRect {
            let system: NSRect = unsafe { msg_send![super(self), constrainFrameRect: frame, toScreen: screen] };
            let screens: Vec<panel_top::Rect> = match MainThreadMarker::new() {
                Some(mtm) => NSScreen::screens(mtm).iter().map(|s| edges(s.frame())).collect(),
                None => Vec::new(),
            };
            let y = panel_top::constrained_y(TOP_FREE.get(), edges(frame), system.origin.y, screen.map(|s| edges(s.frame())), &screens);
            NSRect::new(NSPoint::new(system.origin.x, y), system.size)
        }
    }
);

/// NSRect → panel_top 用的 [x, y, 宽, 高]
fn edges(r: NSRect) -> panel_top::Rect {
    [r.origin.x, r.origin.y, r.size.width, r.size.height]
}

impl NatsumePanel {
    fn new(mtm: MainThreadMarker, rect: NSRect, style: NSWindowStyleMask) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(());
        unsafe { msg_send![super(this), initWithContentRect: rect, styleMask: style, backing: NSBackingStoreType::Buffered, defer: false] }
    }
}

define_class!(
    /// 画面 + 收鼠标的视图
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "NatsumeView"]
    struct NatsumeView;

    impl NatsumeView {
        /// 不在前台也第一下就收（不先拿来「激活窗口」）
        #[unsafe(method(acceptsFirstMouse:))]
        fn accepts_first_mouse(&self, _e: Option<&NSEvent>) -> bool {
            true
        }

        #[unsafe(method(mouseDown:))]
        fn mouse_down(&self, e: &NSEvent) {
            let ctrl = e.modifierFlags().contains(NSEventModifierFlags::Control);
            let screen = self.press_screen_point(e);
            self.pointer(e, |x, y| Pointer::Down { x, y, button: Button::Left, ctrl, screen }, Some(!ctrl));
        }

        #[unsafe(method(mouseUp:))]
        fn mouse_up(&self, e: &NSEvent) {
            let screen = self.press_screen_point(e);
            let clicks = e.clickCount();
            self.pointer(e, |x, y| Pointer::Up { x, y, button: Button::Left, screen, clicks }, Some(false));
        }

        #[unsafe(method(rightMouseDown:))]
        fn right_mouse_down(&self, e: &NSEvent) {
            let screen = self.press_screen_point(e);
            let control_left = e.modifierFlags().contains(NSEventModifierFlags::Control) && e.buttonNumber() == 0;
            let button = if control_left { Button::Left } else { Button::Right };
            self.pointer(e, |x, y| Pointer::Down { x, y, button, ctrl: control_left, screen }, None);
        }

        #[unsafe(method(rightMouseUp:))]
        fn right_mouse_up(&self, e: &NSEvent) {
            let screen = self.press_screen_point(e);
            self.pointer(e, |x, y| Pointer::Up { x, y, button: Button::Right, screen, clicks: e.clickCount() }, None);
        }

        #[unsafe(method(scrollWheel:))]
        fn scroll_wheel(&self, e: &NSEvent) {
            let raw = e.phase();
            let phase = if !e.momentumPhase().is_empty() || raw.contains(NSEventPhase::Cancelled) {
                ScrollPhase::Cancelled
            } else if raw.contains(NSEventPhase::Ended) {
                ScrollPhase::Ended
            } else if raw.intersects(NSEventPhase::Began | NSEventPhase::MayBegin) {
                ScrollPhase::Began
            } else if raw.is_empty() {
                ScrollPhase::Unspecified
            } else {
                ScrollPhase::Changed
            };
            let dy = e.scrollingDeltaY();
            let precise = e.hasPreciseScrollingDeltas();
            let alt = e.modifierFlags().contains(NSEventModifierFlags::Option);
            let at_ms = e.timestamp() * 1000.0;
            self.pointer(e, |x, y| Pointer::Scroll { x, y, dy, precise, alt, phase, at_ms }, None);
        }
    }
);

impl NatsumeView {
    fn new(mtm: MainThreadMarker, frame: NSRect) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(());
        unsafe { msg_send![super(this), initWithFrame: frame] }
    }

    fn press_screen_point(&self, e: &NSEvent) -> Option<[f64; 2]> {
        if let Some(original) = e.CGEvent() {
            let p = objc2_core_graphics::CGEvent::location(Some(&original));
            return Some([p.x, p.y]);
        }
        let p = self.window()?.convertPointToScreen(e.locationInWindow());
        let screens = NSScreen::screens(MainThreadMarker::new()?);
        let top = screens.iter().next()?.frame().size.height;
        Some([p.x, top - p.y])
    }

    /// 窗口坐标（左下原点）→ 窗口里的点（左上原点），交给主循环；`press` = 左键按下 / 抬起（按着期间不切穿透）
    fn pointer(&self, e: &NSEvent, make: impl FnOnce(f64, f64) -> Pointer, press: Option<bool>) {
        let p = e.locationInWindow();
        let h = self.bounds().size.height;
        let ev = make(p.x, h - p.y);
        with(|s| {
            if let Some(on) = press {
                s.pressed = on;
            }
            send(s, ev);
            if press == Some(false) {
                rehit_shared(s);
            }
        });
    }
}

/// 空间行为：Stationary（调度中心里不跟着桌面滑走）、IgnoresCycle（不进 ⌘`）照旧；`stay` = false 时再加
/// CanJoinAllSpaces（每个桌面都出现）和 FullScreenAuxiliary（全屏应用里也出现），= true 时都不加（#152 第二步，
/// 两台 Mac 的 hs.canvas 实验：置顶 + 只设 stationary 的窗口留在所在桌面，hide / show 不挪到当前桌面）
fn spaces_behavior(stay: bool) -> NSWindowCollectionBehavior {
    let base = NSWindowCollectionBehavior::Stationary | NSWindowCollectionBehavior::IgnoresCycle;
    if stay {
        base
    } else {
        base | NSWindowCollectionBehavior::CanJoinAllSpaces | NSWindowCollectionBehavior::FullScreenAuxiliary
    }
}

/// 夏目的窗口（Mac：不激活面板）
pub struct NativeWindow {
    panel: Retained<NSPanel>,
    /// 画面视图（收鼠标；根图层下挂画面图层）
    _view: Retained<NatsumeView>,
    glass: Retained<NSVisualEffectView>,
    /// 气泡（毛玻璃）矩形，窗口里的点、左上原点
    glass_rect: Option<[f64; 4]>,
    /// 画面图层：NatsumeView 根图层的子图层，只有这里改它的几何和倍率（不靠 KVO 跟根图层）
    layer: Retained<CAMetalLayer>,
    /// surface 当前配置所依据的取样（drawable 像素尺寸和图层倍率都出自它）
    configured: Backing,
    /// 图层上那张纹理配置时的取样；还没出过帧时为 None
    shown: Option<Backing>,
    /// 图层现在的 contentsGravity（只在改尺寸前、重配 surface、几何不一致时改，提交画面时不动）
    gravity: Gravity,
    /// 人物贴窗口左边（旧纹理贴左下角）还是右边（贴右下角）
    anchor_left: bool,
    /// 窗口改大小、新纹理还没上屏时，旧纹理按原尺寸贴角。只在外壳模式打开；false（播放模式、NATSUME_NO_SHRINKFIX 对照）
    /// 时一直 Resize，旧画面被拉伸
    hold_last_frame: bool,
    /// CAMetalLayer.presentsWithTransaction：画面和窗口大小 / 毛玻璃位置在同一个 Core Animation 事务里生效
    transaction: bool,
    /// NATSUME_LOG_BACKING
    log: bool,
    /// 上次报过的几何不一致（同一条不重复报）
    warned: Option<String>,
    /// 现在设的空间行为：Some(true) = 留在原桌面；None = 还是建窗口时的（加入所有桌面）
    stay: Option<bool>,
    _observers: Vec<Retained<ProtocolObject<dyn NSObjectProtocol>>>,
    _ws_observers: Vec<Retained<ProtocolObject<dyn NSObjectProtocol>>>,
}

impl NativeWindow {
    pub fn new(_el: &winit::event_loop::ActiveEventLoop, proxy: EventLoopProxy<Ev>) -> Result<Self, String> {
        let mtm = MainThreadMarker::new().ok_or("要在主线程开窗口")?;
        let rect = NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(200.0, 240.0));
        let panel: Retained<NSPanel> = Retained::into_super(NatsumePanel::new(mtm, rect, NSWindowStyleMask::Borderless | NSWindowStyleMask::NonactivatingPanel));
        unsafe { panel.setReleasedWhenClosed(false) };
        panel.setOpaque(false);
        panel.setBackgroundColor(Some(&NSColor::clearColor()));
        panel.setHasShadow(false);
        panel.setIgnoresMouseEvents(true);
        panel.setHidesOnDeactivate(false);
        panel.setBecomesKeyOnlyIfNeeded(true);
        panel.setAcceptsMouseMovedEvents(true);
        panel.setCollectionBehavior(spaces_behavior(false));
        let root = NSView::initWithFrame(NSView::alloc(mtm), rect);
        let glass = NSVisualEffectView::initWithFrame(NSVisualEffectView::alloc(mtm), NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(1.0, 1.0)));
        glass.setMaterial(NSVisualEffectMaterial::HUDWindow);
        glass.setBlendingMode(NSVisualEffectBlendingMode::BehindWindow);
        glass.setState(NSVisualEffectState::Active);
        glass.setAppearance(NSAppearance::appearanceNamed(unsafe { NSAppearanceNameDarkAqua }).as_deref());
        glass.setHidden(true);
        root.addSubview(&glass);
        let view = NatsumeView::new(mtm, rect);
        view.setAutoresizingMask(NSAutoresizingMaskOptions::ViewWidthSizable | NSAutoresizingMaskOptions::ViewHeightSizable);
        root.addSubview(&view);
        panel.setContentView(Some(&root));
        // 画面图层挂在 NatsumeView 的根图层下。不用 wgpu 从视图自动建的子图层：那个子图层靠 KVO 抄根图层的
        // contentsScale，和我们算 drawable 尺寸用的 backingScaleFactor 不是同一来源（#143）
        view.setWantsLayer(true);
        let host = view.layer().ok_or("画面视图没有图层")?;
        let layer = CAMetalLayer::new();
        // 关掉改 frame 的隐式动画。不用 CATransaction::begin/commit 包：那样在没有外层事务时（普通出帧）
        // frame 会先于 drawable 单独提交，差一个 vsync 就露出一帧被拉伸的旧画面
        let null = NSNull::null();
        let none: &ProtocolObject<dyn CAAction> = ProtocolObject::from_ref(&*null);
        layer.setActions(Some(&NSDictionary::from_slices(&[ns_string!("bounds"), ns_string!("position")], &[none, none])));
        host.addSublayer(&layer);
        let s = panel.frame().size;
        let configured = Backing::new([s.width, s.height], panel.backingScaleFactor());
        SHARED.with(|s| {
            *s.borrow_mut() = Some(Shared {
                panel: panel.clone(),
                proxy: proxy.clone(),
                shape: HitShape::default(),
                input: false,
                accepting: false,
                pressed: false,
                hover: false,
                near: false,
                monitors: Vec::new(),
                watch_pointer: false,
                last_pointer: None,
                primary_top: 0.0,
            })
        });

        // 遮挡、换倍率：交给主循环
        let center = NSNotificationCenter::defaultCenter();
        let mut observers = Vec::new();
        let p1 = proxy.clone();
        let pw = panel.clone();
        let occ = RcBlock::new(move |_n: NonNull<NSNotification>| {
            let _ = p1.send_event(Ev::Occluded(!pw.occlusionState().contains(NSWindowOcclusionState::Visible)));
        });
        let proxy_reduce = proxy.clone();
        let mut ws_observers = Vec::new();
        let p2 = proxy;
        let scale = RcBlock::new(move |_n: NonNull<NSNotification>| {
            let _ = p2.send_event(Ev::Rescaled);
        });
        let obj: &AnyObject = &panel;
        unsafe {
            observers.push(center.addObserverForName_object_queue_usingBlock(Some(NSWindowDidChangeOcclusionStateNotification), Some(obj), None, &occ));
            observers.push(center.addObserverForName_object_queue_usingBlock(Some(NSWindowDidChangeBackingPropertiesNotification), Some(obj), None, &scale));
        }
        // 系统「减弱动态效果」变了（外壳的 减弱动态）
        let p3 = proxy_reduce;
        let reduce = RcBlock::new(move |_n: NonNull<NSNotification>| {
            let _ = p3.send_event(Ev::ReducedMotion(reduce_motion()));
        });
        let ws_center = NSWorkspace::sharedWorkspace().notificationCenter();
        unsafe {
            ws_observers.push(ws_center.addObserverForName_object_queue_usingBlock(Some(NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification), None, None, &reduce));
        }
        let log = std::env::var_os("NATSUME_LOG_BACKING").is_some_and(|v| !v.is_empty());
        let this = NativeWindow {
            panel, _view: view, glass, glass_rect: None, layer, configured, shown: None, gravity: Gravity::Resize, anchor_left: true, hold_last_frame: false,
            transaction: false, log, warned: None, stay: None, _observers: observers, _ws_observers: ws_observers,
        };
        this.apply_layer_props();
        this.apply_gravity();
        this.place_layer();
        Ok(this)
    }

    /// wgpu 的 surface：直接用我们的 CAMetalLayer（它挂在窗口里，活得比 surface 久：App 里 surface 先放）
    pub fn create_surface(&self, instance: &wgpu::Instance) -> Result<wgpu::Surface<'static>, String> {
        let ptr = Retained::as_ptr(&self.layer) as *mut std::ffi::c_void;
        unsafe { instance.create_surface_unsafe(wgpu::SurfaceTargetUnsafe::CoreAnimationLayer(ptr)) }.map_err(|e| format!("建 surface 失败：{e}"))
    }

    /// 现在取一次样：窗口内容的点尺寸和屏幕倍率。surface 要按哪个尺寸配，只看这里
    pub fn backing(&self) -> Backing {
        let s = self.panel.frame().size;
        Backing::new([s.width, s.height], self.panel.backingScaleFactor())
    }

    /// surface 当前配置所依据的取样。App 里换算点和像素（画布原点、命中、气泡、雨丝、外壳 dpr）都用它的倍率
    pub fn configured(&self) -> Backing {
        self.configured
    }

    /// 层级：Hammerspoon 给的 level（`above` = 播放模式盖在给的窗口上时 +1）
    pub fn set_level(&self, level: Option<i64>, above: bool) {
        if let Some(l) = level {
            self.panel.setLevel((l + above as i64) as isize);
        }
    }

    /// 之后摆窗时面板顶边能不能进菜单栏那一条（跟手和扶边坐时开）。在 set_frame 之前调
    pub fn set_top_free(&self, on: bool) {
        TOP_FREE.set(on);
    }

    /// Hammerspoon 坐标（主屏 = NSScreen.screens[0] 左上原点，y 向下）→ AppKit（主屏左下原点，y 向上），一次 setFrame 同时改位置和大小。
    pub fn set_frame(&mut self, x: f64, y: f64, w: f64, h: f64) -> [f64; 2] {
        let Some(mtm) = MainThreadMarker::new() else { return [x, y] };
        let screens = NSScreen::screens(mtm);
        let Some(primary) = screens.iter().next() else { return [x, y] };
        let top = primary.frame().size.height;
        let old = self.panel.frame().size;
        if (old.width, old.height) != (w, h) {
            // 改尺寸前定 gravity：新纹理上屏前旧画面贴人物那一角（倍率对得上时），什么时候上屏都对
            self.set_gravity(backing::gravity_before_resize(self.hold_last_frame, self.shown.map(|b| b.scale), self.layer.contentsScale(), self.anchor_left));
        }
        self.panel.setFrame_display(NSRect::new(NSPoint::new(x, top - (y + h)), NSSize::new(w, h)), true);
        self.place_layer();
        self.place_glass();
        self.trace("摆窗");
        with(|s| { s.primary_top = top; rehit_shared(s); });
        let f = self.panel.frame();
        [f.origin.x, top - (f.origin.y + f.size.height)]
    }

    /// 空间行为（#152 第二步）：`stay` = 留在所在的桌面（不加入所有桌面、全屏应用里不出现），否则照旧加入所有桌面。
    /// Lua 每条 window 都带，只在变了时设
    pub fn set_spaces(&mut self, stay: bool) {
        if self.stay == Some(stay) || (self.stay.is_none() && !stay) {
            return;
        }
        self.stay = Some(stay);
        self.panel.setCollectionBehavior(spaces_behavior(stay));
    }

    /// 系统窗口号（Lua 拿去 hs.spaces.windowSpaces 查她在哪个桌面）
    pub fn window_number(&self) -> Option<i64> {
        Some(self.panel.windowNumber() as i64)
    }

    /// 排在系统窗口号 `n` 的窗口正上方（她坐在聊天卡上沿时，Lua 的 window 带 above）
    pub fn order_above(&self, n: i64) {
        self.panel.orderWindow_relativeTo(NSWindowOrderingMode::Above, n as isize);
    }

    /// 整窗不透明度（外壳的 fade）
    pub fn set_alpha(&self, a: f64) {
        self.panel.setAlphaValue(a.clamp(0.0, 1.0));
    }

    /// 显示用 orderFrontRegardless（不 makeKey，不抢焦点）；隐藏用 orderOut。
    pub fn show(&self, on: bool) {
        if on {
            self.panel.orderFrontRegardless();
        } else {
            self.panel.orderOut(None);
        }
    }

    /// surface 按 `b` 配好之后调（每次 configure 之后都要调：wgpu 的 configure 会把 colorspace 重设成 nil）。
    /// 图层倍率在这里和 drawable 尺寸出自同一份取样
    pub fn surface_configured(&mut self, b: Backing) {
        self.configured = b;
        // contentsScale 和 gravity 在同一次调用里改（同一图层、同一事务）：换了倍率时旧纹理拉伸到整窗 = 原样
        self.apply_layer_props();
        self.set_gravity(backing::gravity_after_configure(self.gravity, self.shown.map(|b| b.scale), b.scale));
        self.place_layer();
        self.trace("配置");
    }

    fn set_gravity(&mut self, g: Gravity) {
        if self.gravity != g {
            self.gravity = g;
            self.apply_gravity();
        }
    }

    fn apply_gravity(&self) {
        let g = unsafe {
            match self.gravity {
                Gravity::Resize => objc2_quartz_core::kCAGravityResize,
                Gravity::BottomLeft => objc2_quartz_core::kCAGravityBottomLeft,
                Gravity::BottomRight => objc2_quartz_core::kCAGravityBottomRight,
            }
        };
        self.layer.setContentsGravity(g);
    }

    /// wgpu 的 SurfaceColorSpace::Srgb 在 Metal 上把 colorspace 设成 nil（不做色彩管理，P3 屏上偏艳）；
    /// 网页画布是标了 sRGB 的，所以把 CAMetalLayer 标成 sRGB、不透明 = 否
    fn apply_layer_props(&self) {
        let srgb = objc2_core_graphics::CGColorSpace::with_name(Some(unsafe { objc2_core_graphics::kCGColorSpaceSRGB }));
        let m = &self.layer;
        m.setContentsScale(self.configured.scale);
        m.setColorspace(srgb.as_deref());
        m.setOpaque(false);
        m.setPresentsWithTransaction(self.transaction);
    }

    /// 图层 frame 恒等于窗口（窗口尺寸取现在的）。setFrame 里调，和窗口改尺寸同一事务（隐式动画在建图层时关了）
    fn place_layer(&self) {
        let s = self.panel.frame().size;
        self.layer.setFrame(CGRect::new(CGPoint::new(0.0, 0.0), CGSize::new(s.width, s.height)));
    }

    /// 人物贴左边还是右边（下次改尺寸前选贴哪个底角）
    pub fn set_anchor(&mut self, left: bool) {
        self.anchor_left = left;
    }

    /// 外壳模式打开（NATSUME_NO_SHRINKFIX 对照时不开）：新纹理上屏前旧画面按原尺寸贴人物那一角
    pub fn set_hold_last_frame(&mut self, on: bool) {
        self.hold_last_frame = on;
        if !on {
            self.set_gravity(Gravity::Resize);
        }
    }

    /// 按当前配置画好的纹理即将 present。这里不改任何图层属性（不依赖属性和新 drawable 同一刻上屏），
    /// 只记下图层上换成了哪份取样的纹理，并核对几何；不一致时退回 Resize（宁可拉伸也不裁切），
    /// 返回说明（同一条只报一次）交给 Lua 当警告
    pub fn will_present(&mut self) -> Option<String> {
        if self.shown != Some(self.configured) {
            self.shown = Some(self.configured);
            self.trace("提交");
        }
        let live = self.backing();
        let d = self.layer.drawableSize();
        let (pw, ph) = self.configured.pixels();
        let mut bad = Vec::new();
        if live != self.configured {
            bad.push(format!("窗口现在 {:?}@{}，surface 按 {:?}@{} 配", live.points, live.scale, self.configured.points, self.configured.scale));
        }
        if (d.width.round() as u32, d.height.round() as u32) != (pw, ph) {
            bad.push(format!("drawableSize {}×{}，应为 {pw}×{ph}", d.width, d.height));
        }
        if self.layer.contentsScale() != self.configured.scale {
            bad.push(format!("图层倍率 {}，应为 {}", self.layer.contentsScale(), self.configured.scale));
        }
        if bad.is_empty() {
            self.warned = None;
            return None;
        }
        self.set_gravity(Gravity::Resize);
        let why = format!("画面几何不一致：{}", bad.join("；"));
        if self.warned.as_deref() == Some(why.as_str()) {
            return None;
        }
        self.trace("不一致");
        self.warned = Some(why.clone());
        Some(why)
    }

    /// 实际几何（status 回报、验收断言用）
    pub fn backing_report(&self) -> serde_json::Value {
        let live = self.backing();
        let f = self.layer.frame();
        let d = self.layer.drawableSize();
        serde_json::json!({
            "window": live.points, "backingScale": live.scale,
            "configured": {"points": self.configured.points, "scale": self.configured.scale},
            "shown": self.shown.map(|b| b.points), "shownScale": self.shown.map(|b| b.scale),
            "layer": [f.origin.x, f.origin.y, f.size.width, f.size.height],
            "contentsScale": self.layer.contentsScale(),
            "drawable": [d.width, d.height],
            "gravity": self.layer.contentsGravity().to_string(),
        })
    }

    /// NATSUME_LOG_BACKING：按同一时间线打出几何（#143 要找第一处偏离）。带单调毫秒（首行起算）和 Unix 墙钟毫秒，
    /// 和录屏帧对齐用
    pub fn trace(&self, what: &str) {
        if self.log {
            static T0: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
            let ms = T0.get_or_init(std::time::Instant::now).elapsed().as_secs_f64() * 1000.0;
            let wall = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis());
            let screen = self.panel.screen().map(|s| s.localizedName().to_string());
            eprintln!("几何 {ms:.1}ms（墙钟 {wall}）{what}：屏幕 {screen:?} {}", self.backing_report());
        }
    }

    /// 整窗模式：present 跟着 Core Animation 事务走（wgpu 会等命令缓冲排上再在事务里 present）。
    /// 同一轮事件里 setFrame、挪毛玻璃、present，屏幕上一起变——窗口先变、内容晚一帧的闪就没了（去网页方案 第 6 节「原子性」）
    pub fn set_present_with_transaction(&mut self, on: bool) {
        self.transaction = on;
        self.layer.setPresentsWithTransaction(on);
    }

    /// 气泡的毛玻璃：窗口里的矩形（点，左上原点），None = 收起
    pub fn set_glass(&mut self, rect: Option<[f64; 4]>) {
        if self.glass_rect != rect {
            self.glass_rect = rect;
            self.place_glass();
        }
    }

    fn place_glass(&self) {
        match self.glass_rect {
            Some([x, y, w, h]) => {
                let wh = self.panel.frame().size.height;
                self.glass.setFrame(NSRect::new(NSPoint::new(x, wh - (y + h)), NSSize::new(w, h)));
                self.glass.setHidden(false);
            }
            None => self.glass.setHidden(true),
        }
    }

    pub fn watch_pointer(&self, on: bool) {
        with(|s| {
            s.watch_pointer = on;
            s.last_pointer = None;
            rehit_shared(s);
        });
    }

    /// 收不收输入（关：一直穿透、不装监听）
    pub fn set_input(&self, on: bool) {
        with(|s| {
            s.input = on;
            rehit_shared(s);
            if !on {
                remove_monitors(s);
            }
        });
    }

    /// 进出近窗范围时启停监听。坐姿要判掌心时，复用同一次命中采样的窗内点。
    pub fn track(&self, want_point: bool) -> Option<[f64; 2]> {
        with(|s| {
            let point = rehit_shared(s);
            if !s.near && !s.pressed {
                remove_monitors(s);
            }
            (want_point && s.near && s.panel.isOnActiveSpace()).then_some(point)
        }).flatten()
    }

    /// 换命中形状（新命中图、气泡、画布位置）并按光标重判
    pub fn set_hit_shape(&self, f: impl FnOnce(&mut HitShape)) {
        with(|s| {
            f(&mut s.shape);
            rehit_shared(s);
        });
    }

    /// 光标在不在窗口附近（要不要命中图）
    pub fn cursor_near(&self) -> bool {
        with(|s| s.input && s.near).unwrap_or(false)
    }

    /// 某一点命中了什么（主循环判输入事件用）
    pub fn hit_at(&self, x: f64, y: f64) -> (Hit, bool, f64) {
        with(|s| (s.shape.at(x, y), s.shape.in_cam(x, y), s.shape.y_ratio(y))).unwrap_or((Hit::None, false, 0.0))
    }
}

impl Drop for NativeWindow {
    fn drop(&mut self) {
        with(remove_monitors);
        let center = NSNotificationCenter::defaultCenter();
        for o in self._observers.drain(..) {
            let obj: &AnyObject = o.as_ref();
            unsafe { center.removeObserver(obj) };
        }
        let ws_center = NSWorkspace::sharedWorkspace().notificationCenter();
        for o in self._ws_observers.drain(..) {
            let obj: &AnyObject = o.as_ref();
            unsafe { ws_center.removeObserver(obj) };
        }
        SHARED.with(|s| *s.borrow_mut() = None);
        self.panel.orderOut(None);
    }
}

/// 系统「减弱动态效果」开着没有
pub fn reduce_motion() -> bool {
    NSWorkspace::sharedWorkspace().accessibilityDisplayShouldReduceMotion()
}

unsafe extern "C" {
    fn malloc_zone_pressure_relief(zone: *mut std::ffi::c_void, goal: usize) -> usize;
}

/// 读包（核心装包 + 解析 125 MB JSON）后，malloc 手里留着大量已释放的页，仍算进进程内存。
/// 让所有 malloc 区把空闲页还给系统；返回还了多少字节。
pub fn release_free_memory() -> usize {
    unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) }
}

/// 这个进程经 Metal 明确分配的显存（贴图、缓冲、管线……；不含驱动自己的命令缓冲池等）
pub fn gpu_allocated(device: &wgpu::Device) -> Option<u64> {
    use objc2_metal::MTLDevice;
    let hal = unsafe { device.as_hal::<wgpu::hal::api::Metal>() }?;
    Some(hal.raw_device().currentAllocatedSize() as u64)
}
