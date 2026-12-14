//! 外壳的单元测试：合成的小配置（两个手臂姿势 + 一个只有关键帧的姿势），不装引擎。
//! 末尾 #182 网络未接通那两条例外：真外壳.json + 合成小包，装引擎，走 react / feedback 的生产路径。
//! 和宿主页的逐条对照见 compare/shell_compare.sh。
use crate::pack_keys as pk;
use super::*;
use std::cell::Cell;

fn cfg() -> ShellConfig {
    ShellConfig::from_json(&json!({
        "stateMachine": {
            "state": {
                "wait": {"name": "候命", "expression": "normal", "poses": "wait", "reply": "", "priority": 0},
                "listen": {"name": "听", "expression": "serious", "poses": "down", "reply": "……嗯，你说。", "priority": 80},
                "tray": {"name": "托盘", "expression": "happy", "poses": "tray", "reply": "", "priority": 0, "dwellMs": 500},
                "coffee": {"name": "咖啡待机", "expression": "happy", "poses": "tray", "reply": "午饭呢？咖啡不算。", "priority": 0, "dwellMs": 500},
                "speak": {"name": "说话", "expression": "normal", "poses": "down", "reply": "好。", "priority": 60, "speaking": true}
            },
            "events": {
                "listen_start": {"name": "收到新语音", "source": ["*"], "to": "listen", "receipt": false, "newTurn": true},
                "go_tray": {"name": "端托盘", "source": ["*"], "to": "tray", "receipt": false, "newTurn": false},
                "reply": {"name": "答复", "source": ["listen"], "to": "speak", "receipt": true, "newTurn": false},
                "cancel": {"name": "用户取消", "source": ["*"], "to": "wait", "receipt": false, "newTurn": true, "immediate": true}
            },
            "poseEdges": [
                {"from": "wait", "to": "down", "ms": 200},
                {"from": "down", "to": "wait", "ms": 200},
                {"from": "wait", "to": "tray", "ms": 300},
                {"from": "tray", "to": "wait", "ms": 300}
            ],
            "poseNames": {"wait": "端庄候命", "down": "轻提裙边", "tray": "咖啡托盘"},
            "handSwitch": {"reactionMs": 320}
        },
        "frontPoses": ["wait", "down", "tray"],
        "armPoses": [["wait", [[0, 0, 0, 0, 0], [10, 0, 0, 0, 0]]], ["down", [[0, 50, 0, 0, 0], [10, 50, 0, 0, 0]]]],
        "expression": ["normal", "serious", "happy", "smile"],
        "standingFrame": "front_wait", "facing": "front", "initialAnchorX": 58.0,
        "layout": {"frameWidth": 118, "frameHeight": 141, "bottomSafeMargin": 2, "topSafeMargin": 1, "offX": 8.3, "s": 0.0943, "armRootOrigin": 548, "bubbleGap": 8, "bubbleWidth": 340}
    }))
    .unwrap()
}

struct Env(Rc<Cell<f64>>);
impl ShellEnv for Env {
    fn now(&mut self) -> f64 {
        self.0.get()
    }
    fn wall(&mut self) -> f64 {
        1e12 + self.0.get()
    }
    fn local_hm(&mut self) -> (u32, u32) {
        (2, 11)
    }
    fn page_random(&mut self) -> f64 {
        0.99
    }
    fn engine_random(&mut self) -> f64 {
        0.5
    }
    fn measure_bubble(&mut self, text: &str) -> (f64, f64) {
        (340.0, 48.0 + 20.0 * text.lines().count().max(1) as f64)
    }
}

/// 跑到 t（毫秒），每 1/60 秒一帧
fn run_to(sh: &mut Shell, t: &Rc<Cell<f64>>, to: f64) {
    while t.get() + 1000.0 / 60.0 <= to + 1e-9 {
        t.set(t.get() + 1000.0 / 60.0);
        sh.frame();
    }
}
fn msgs(sh: &mut Shell) -> Vec<Value> {
    sh.drain().into_iter().filter_map(|o| if let ShellOut::Msg(m) = o { Some(m) } else { None }).collect()
}

#[test]
fn loaded_reports_pos_and_ready() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    let m = msgs(&mut sh);
    assert_eq!(m[0], json!({"type": "pos", "x": 0.0}));
    assert_eq!(m[1]["type"], "ready");
    assert_eq!(sh.snapshot()["state"], "wait");
}

#[test]
fn blink_half_closed_and_closed_passed_to_engine_match_page_image_names_separately() {
    use crate::play::host::Eye as EngineEye;
    let sh = Shell::new(cfg(), Box::new(Env(Rc::new(Cell::new(0.0)))));
    for (state, engine, page) in [
        (Eye::Open, None, Value::Null),
        (Eye::Half, Some(EngineEye::Half), json!("blink_half")),
        (Eye::Closed, Some(EngineEye::Closed), json!("blink_closed")),
    ] {
        sh.cx.page.borrow_mut().eye = state;
        assert_eq!(sh.cx.engine_snapshot().eye, engine);
        assert_eq!(sh.snapshot()["eye"], page);
    }
}

#[test]
fn native_double_click_needs_system_click_count_same_position_same_character_region_and_frame() {
    for (second_y, second_x, zoom_changed, clicks, want) in [
        (25.0, 90.0, false, 2, vec!["doubleTap"]),
        (105.0, 90.0, false, 2, vec!["tap", "tap"]),
        (25.0, 112.0, false, 2, vec!["tap", "tap"]),
        (25.0, 90.0, true, 2, vec!["tap", "tap"]),
        (25.0, 90.0, false, 1, vec!["tap", "tap"]),
    ] {
        let t = Rc::new(Cell::new(0.0));
        let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
        let click = |y, x, bounds, count| Input::ClickAt { y, sample: ClickSample { point: [x, y], bounds, count } };
        sh.input(click(25.0, 90.0, [60.0, 0.0, 118.0, 141.0], 1));
        run_to(&mut sh, &t, 100.0);
        let bounds = if zoom_changed { [60.0, 0.0, 128.0, 151.0] } else { [60.0, 0.0, 118.0, 141.0] };
        sh.input(click(second_y, second_x, bounds, clicks));
        run_to(&mut sh, &t, 1000.0);
        let got = msgs(&mut sh);
        assert_eq!(got.iter().filter_map(|m| m["type"].as_str().filter(|s| *s == "tap" || *s == "doubleTap")).collect::<Vec<_>>(), want);
    }
}

#[test]
fn after_settling_hand_tap_returns_touch_at_once_body_tap_keeps_single_click_and_original_screen_point() {
    use crate::play::tests::{seat_model, seat_set};
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: seat_model(true), action_set: seat_set(), enabled: json!({
        "actions":["坐沿碰手"], "poses":["坐窗口边沿","坐沿伸手左","坐沿伸手右"], "interactions":["扶边坐","碰手"]
    }), feedback: json!({}), local_time: Rc::new(|| (12, 0)) }).unwrap();
    sh.command("setScale", &json!({"k":2}));
    sh.command("sit", &json!({"on":true}));
    sh.command("sitGo", &json!({}));
    run_to(&mut sh, &t, 800.0);
    let x = sh.cx.cfg.root_offset() + 20.0;
    let y = sh.cx.cfg.layout.box_h - sh.cx.cfg.layout.safe_bottom;
    let pointer = json!({"x":x,"y":y});
    sh.command("seatPointer", &pointer);
    run_to(&mut sh, &t, 1200.0);
    sh.command("seatPointer", &pointer);
    run_to(&mut sh, &t, 1800.0);
    assert_eq!(sh.interface_status().unwrap()["poses"], "坐沿伸手右");
    let bounds = [-310.0, 42.0, 236.0, 282.0];
    let click = |x: f64, y: f64| Input::ClickAt { y: y * 2.0, sample: ClickSample {
        point: [bounds[0] + x * 2.0, bounds[1] + y * 2.0], bounds, count:1,
    }};
    sh.input(click(x, y));
    assert_eq!(sh.interface_status().unwrap()["actions"], "坐沿碰手");
    sh.input(click(x, y));
    run_to(&mut sh, &t, 2400.0);
    assert!(!msgs(&mut sh).iter().any(|m| m["type"] == "tap" || m["type"] == "doubleTap"));
    sh.input(click(x - 20.0, y - 20.0));
    run_to(&mut sh, &t, 3000.0);
    let taps: Vec<_> = msgs(&mut sh).into_iter().filter(|m| m["type"] == "tap").collect();
    assert_eq!(taps.len(), 1);
    assert_eq!(taps[0]["screen"], json!([bounds[0] + (x - 20.0) * 2.0, bounds[1] + (y - 20.0) * 2.0]));
    assert_eq!(sh.interface_status().unwrap()["poses"], "坐窗口边沿");
}

#[test]
fn wheel_accumulates_only_precise_delta_of_this_gesture_and_modifier_keys() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t)));
    let scroll = |sh: &mut Shell, at_ms, alt, delta_y, phase| sh.input(Input::Scroll { at_ms, alt, delta_y, phase, precise: true });
    let mut take = |sh: &mut Shell| msgs(sh).into_iter().filter(|m| m["type"] == "scale").count();
    let u = ScrollPhase::Unspecified;
    scroll(&mut sh, 0.0, true, 30.0, u);
    scroll(&mut sh, 250.0, true, 15.0, u);
    assert_eq!(take(&mut sh), 0);
    scroll(&mut sh, 260.0, true, 25.0, u);
    assert_eq!(take(&mut sh), 1);
    scroll(&mut sh, 280.0, true, 30.0, ScrollPhase::Began);
    scroll(&mut sh, 295.0, true, 0.0, ScrollPhase::Ended);
    scroll(&mut sh, 305.0, true, 20.0, ScrollPhase::Began);
    sh.input(Input::WheelReset);
    scroll(&mut sh, 310.0, false, 100.0, u);
    scroll(&mut sh, 315.0, true, 22.0, u);
    assert_eq!(take(&mut sh), 0);
    sh.input(Input::Scroll { at_ms: 330.0, alt: true, delta_y: -1.0, phase: u, precise: false });
    assert_eq!(take(&mut sh), 1);
}

#[test]
fn listen_reaction_half_beat_arm_transition_arrive_show_bubble() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    msgs(&mut sh);
    sh.command("turn", &json!({"event": "listen_start"}));
    let m = msgs(&mut sh);
    assert!(m.contains(&json!({"type": "line", "text": "……嗯，你说。"})));
    assert_eq!(sh.snapshot()["stage"], "反应半拍");
    assert_eq!(sh.snapshot()["sessionTurn"], 1);
    run_to(&mut sh, &t, 400.0);
    assert_eq!(sh.snapshot()["stage"], "姿势过渡");
    assert_eq!(sh.snapshot()["segment"], "手臂");
    assert_eq!(sh.snapshot()["expression"], "serious");
    // 手臂段至少 460 毫秒
    run_to(&mut sh, &t, 1400.0);
    let s = sh.snapshot();
    assert_eq!((s["state"].as_str(), s["stage"].as_str(), s["currentPose"].as_str()), (Some("listen"), Some("稳态"), Some("down")));
    assert!(sh.view().bubble.is_some());
    // 回执要带对轮次
    sh.command("turn", &json!({"event": "reply", "payload": {"turnId": 0}}));
    assert_eq!(sh.snapshot()["history"].as_array().unwrap().last().unwrap()["events"], "丢弃旧回执");
}

#[test]
fn keyframe_clip_by_edge_ms_back_to_standby_after_hold() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.command("turn", &json!({"event": "go_tray"}));
    // 页面时钟比墙上时间晚一帧（第一次 requestAnimationFrame 只记时刻）：反应半拍 320 毫秒在约 337 毫秒那帧做完
    run_to(&mut sh, &t, 360.0);
    assert_eq!(sh.snapshot()["segment"], "关键帧");
    run_to(&mut sh, &t, 700.0);
    let s = sh.snapshot();
    assert_eq!((s["state"].as_str(), s["currentPose"].as_str()), (Some("tray"), Some("tray")));
    // 停留 500 毫秒后自己回候命（立即：没有反应半拍）
    run_to(&mut sh, &t, 1300.0);
    assert_eq!(sh.snapshot()["target"], "wait");
}

#[test]
fn react_coffee_enters_coffee_idle_speech_covers_state_own_line() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    msgs(&mut sh);
    sh.command("react", &json!({"kind": "coffee", "text": "……泡好了。喝吧，不苦。"}));
    let m = msgs(&mut sh);
    assert!(m.contains(&json!({"type": "line", "text": "……泡好了。喝吧，不苦。"})));
    assert!(!m.contains(&json!({"type": "line", "text": "午饭呢？咖啡不算。"})));
    run_to(&mut sh, &t, 700.0);
    let s = sh.snapshot();
    assert_eq!((s["state"].as_str(), s["currentPose"].as_str(), s["expression"].as_str()), (Some("coffee"), Some("tray"), Some("happy")));
    // 不带话：说状态自带的那句
    sh.command("react", &json!({"kind": "cancel"}));
    msgs(&mut sh);
    sh.command("react", &json!({"kind": "coffee"}));
    assert!(msgs(&mut sh).contains(&json!({"type": "line", "text": "午饭呢？咖啡不算。"})));
}

#[test]
fn single_click_waits_double_click_interval_double_click_reports_no_single() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    msgs(&mut sh);
    sh.command("setDouble", &json!({"ms": 300}));
    sh.input(Input::Click { y: 70.5 });
    run_to(&mut sh, &t, 290.0);
    assert!(msgs(&mut sh).iter().all(|m| m["type"] != "tap"));
    run_to(&mut sh, &t, 320.0);
    assert!(msgs(&mut sh).contains(&json!({"type": "tap", "y": 0.5})));
    sh.input(Input::Click { y: 10.0 });
    run_to(&mut sh, &t, 400.0);
    sh.input(Input::Click { y: 10.0 });
    run_to(&mut sh, &t, 1000.0);
    let m = msgs(&mut sh);
    assert!(m.contains(&json!({"type": "doubleTap"})) && m.iter().all(|m| m["type"] != "tap"));
}

#[test]
fn finish_reading_then_collapse() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    msgs(&mut sh);
    sh.command("say", &json!({"text": "好了。", "hold": 500}));
    sh.command("holdBubble", &json!({"ms": 2000}));
    run_to(&mut sh, &t, 600.0);
    // say 到点要收：页面照报 0，但念完前气泡还在
    assert!(msgs(&mut sh).contains(&json!({"type": "bubble", "w": 0, "h": 0})));
    assert!(sh.view().bubble.is_some());
    run_to(&mut sh, &t, 2100.0);
    assert!(msgs(&mut sh).contains(&json!({"type": "bubble", "w": 0, "h": 0})));
    assert!(sh.view().bubble.is_none());
}

#[test]
fn after_long_sleep_page_clock_still_catches_up() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.frame();
    t.set(1000.0);
    sh.frame();
    // 补到 900，再按这一帧推进 100
    assert!((sh.snapshot()["time"].as_f64().unwrap() - 1000.0).abs() < 1e-9);
}

// ---------------------------------------------------------------- #182 网络未接通 → 网络恢复（生产路径，装引擎）
// 真外壳.json、真 enabled.json / feedback-table.json，合成小包（段名和时长照 0.3.16）。入口 natsume.debug.netCycle 发的就是这几条：
//   react failure 带 pose 网络未接通（同 mute 的唇前静音：状态机 reply_pose → 引擎 target_pose）→ 停住 →
//   feedback netUp（同 natsume-desktop「网好了」走的 N.feedback）→ react cancel（收掉 reply_pose）。
// 引擎停在姿势里时按动作集 从姿势 直接播 姿势.网络恢复.退出，不先播 姿势.网络断开.退出、不播普通 动作.网络恢复；之后回候命、不再回网络未接通
fn net_shell() -> (Rc<Cell<f64>>, Shell) {
    use crate::model::Model;
    use crate::pack::Pack;
    let real = |s: &str| serde_json::from_str::<Value>(s).unwrap();
    let cfg = ShellConfig::from_json(&real(include_str!("../../shell.json"))).unwrap();
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): {
            "姿势.候命.停住": clip(1000.0, true),
            "姿势.网络断开.进入": clip(2450.0, false),
            "姿势.网络断开.停住": clip(1000.0, true),
            "姿势.网络断开.退出": clip(1450.0, false),
            "姿势.网络恢复.退出": clip(3630.0, false),
            "动作.网络恢复": clip(4860.0, false),
            "动作.网络断开": clip(5060.0, false)
        }
    }))
    .unwrap();
    let set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {
            "网络断开": {(pk::SEGMENT): "动作.网络断开"},
            "网络恢复": {(pk::SEGMENT): "动作.网络恢复", (pk::FROM_POSE): {"网络未接通": "姿势.网络恢复.退出"}}
        },
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): "姿势.候命.停住"},
            "网络未接通": {(pk::POSE_ENTER): "姿势.网络断开.进入", (pk::POSE_STAY): "姿势.网络断开.停住", (pk::POSE_EXIT): "姿势.网络断开.退出"}
        },
        (pk::WALK): {}
    });
    let enabled = real(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json"));
    let feedback = real(include_str!("../../../../hammerspoon/plugins/natsume/feedback-table.json"));
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback, local_time: Rc::new(|| (12, 0)) }).unwrap();
    (t, sh)
}
/// 跑到 to，记下每一帧画的段名（连着相同的只记一次）
fn clips_to(sh: &mut Shell, t: &Rc<Cell<f64>>, to: f64, seen: &mut Vec<String>) {
    while t.get() + 1000.0 / 60.0 <= to + 1e-9 {
        t.set(t.get() + 1000.0 / 60.0);
        sh.frame();
        for o in sh.drain() {
            if let ShellOut::Frame(f) = o {
                if seen.last() != Some(&f.name) {
                    seen.push(f.name.clone());
                }
            }
        }
    }
}

/// netCycle 的前半：还原调试叠加层（试姿势 null），react failure 带 pose 网络未接通，停到 until
fn net_down(sh: &mut Shell, t: &Rc<Cell<f64>>, until: f64, seen: &mut Vec<String>) {
    sh.command("tryPose", &json!({"name": null}));
    sh.command("react", &json!({"kind": "failure", "text": "网断了。", "pose": "网络未接通"}));
    clips_to(sh, t, until, seen);
}

#[test]
fn network_recovery_during_not_connected_hold_plays_recover_exit_from_pose_then_back_to_standby() {
    let (t, mut sh) = net_shell();
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    net_down(&mut sh, &t, 5200.0, &mut seen);
    let st = sh.interface_status().unwrap();
    assert_eq!(st["poses"], "网络未接通", "{st}");
    assert_eq!(st["playing"], false, "进入段播完、停住了：{st}");
    assert!(seen.ends_with(&["姿势.网络断开.进入".into(), "姿势.网络断开.停住".into()]), "{seen:?}");
    let from = seen.len();
    assert_eq!(sh.command("feedback", &json!({"name": "netUp"})), json!(true));
    sh.command("react", &json!({"kind": "cancel"}));
    sh.command("say", &json!({"text": "网好了。", "hold": 2500}));
    // 恢复退出 3630 毫秒，之后再多跑 6 秒（气泡收起、状态机再发快照）看她不会回到网络未接通
    clips_to(&mut sh, &t, 5200.0 + 3630.0 + 6000.0, &mut seen);
    let after = &seen[from..];
    assert_eq!(after.first().map(String::as_str), Some("姿势.网络恢复.退出"), "{seen:?}");
    assert_eq!(after.last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
    for bad in ["动作.网络恢复", "姿势.网络断开.退出", "姿势.网络断开.进入", "姿势.网络断开.停住"] {
        assert!(!after.iter().any(|c| c == bad), "恢复后不该出现 {bad}：{seen:?}");
    }
    let st = sh.interface_status().unwrap();
    assert_eq!(st["poses"], "候命", "{st}");
    assert_eq!(sh.snapshot()["state"], "wait");
}

#[test]
fn network_not_connected_after_recovery_without_cancel_reenters_pose_entry_must_close() {
    // 带 pose 的 failure 不自己回候命、状态机一直停在 failure（reply_pose 还是网络未接通）：恢复退出播完后下一次快照又把她摆回网络未接通。
    // 所以 netCycle 在 feedback netUp 后紧跟 react cancel（不打断正在播的恢复退出，见上一条）
    let (t, mut sh) = net_shell();
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    net_down(&mut sh, &t, 5200.0, &mut seen);
    let from = seen.len();
    sh.command("feedback", &json!({"name": "netUp"}));
    sh.command("say", &json!({"text": "网好了。", "hold": 2500}));
    clips_to(&mut sh, &t, 5200.0 + 3630.0 + 6000.0, &mut seen);
    assert_eq!(seen[from..].first().map(String::as_str), Some("姿势.网络恢复.退出"), "{seen:?}");
    assert!(seen[from..].iter().any(|c| c == "姿势.网络断开.进入"), "{seen:?}");
    assert_eq!(sh.snapshot()["state"], "failure");
}

#[test]
fn network_not_connected_without_from_pose_uses_pose_exit_compare() {
    // 对照：状态机先回 wait（引擎先收姿势）时播的是 姿势.网络断开.退出，说明上一条确实走到了 从姿势 那条路
    let (t, mut sh) = net_shell();
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    net_down(&mut sh, &t, 5200.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "cancel"}));
    clips_to(&mut sh, &t, 5200.0 + 1450.0 + 2000.0, &mut seen);
    assert_eq!(seen[from..].first().map(String::as_str), Some("姿势.网络断开.退出"), "{seen:?}");
    assert!(!seen.iter().any(|c| c == "姿势.网络恢复.退出"), "{seen:?}");
}

#[test]
fn earlier_try_pose_left_debug_overlay_entry_restores_first_then_runs_a_round() {
    // Mac 上验收先用过 debug.pose("网络未接通")（试姿势占着叠加层，之后 gesture 一律「姿势交互中」）：
    // 不还原的话恢复动作被挡；netCycle 先发 试姿势 null，之后照样按 从姿势 接
    let (t, mut sh) = net_shell();
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    assert_eq!(sh.command("tryPose", &json!({"name": "网络未接通"})), json!(true));
    clips_to(&mut sh, &t, 4000.0, &mut seen);
    assert_eq!(sh.interface_status().unwrap()["override"], "debug");
    net_down(&mut sh, &t, 9000.0, &mut seen);
    assert_eq!(sh.interface_status().unwrap()["override"], Value::Null);
    assert_eq!(sh.interface_status().unwrap()["poses"], "网络未接通");
    let from = seen.len();
    assert_eq!(sh.command("feedback", &json!({"name": "netUp"})), json!(true));
    sh.command("react", &json!({"kind": "cancel"}));
    clips_to(&mut sh, &t, 9000.0 + 3630.0 + 3000.0, &mut seen);
    assert_eq!(seen[from..].first().map(String::as_str), Some("姿势.网络恢复.退出"), "{seen:?}");
    assert_eq!(seen.last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
}


// ---------------------------------------------------------------- PRO-696 / PRO-667 听歌反应：点头、歪头、脚尖轻点轮换
// 同 Env，只是引擎挑候选的随机数由用例给（Env 固定 0.5，三个候选时永远挑不到第一个）
struct PickEnv(Env, Rc<Cell<f64>>);
impl ShellEnv for PickEnv {
    fn now(&mut self) -> f64 {
        self.0.now()
    }
    fn wall(&mut self) -> f64 {
        self.0.wall()
    }
    fn local_hm(&mut self) -> (u32, u32) {
        self.0.local_hm()
    }
    fn page_random(&mut self) -> f64 {
        self.0.page_random()
    }
    fn engine_random(&mut self) -> f64 {
        self.1.get()
    }
    fn measure_bubble(&mut self, text: &str) -> (f64, f64) {
        self.0.measure_bubble(text)
    }
}
// 真外壳.json、真 enabled.json / feedback-table.json，合成小包。with_tap = false 是没有脚尖轻点的旧包（0.3.24）
fn music_shell(with_tap: bool) -> (Rc<Cell<f64>>, Rc<Cell<f64>>, Shell) {
    use crate::model::Model;
    use crate::pack::Pack;
    let real = |s: &str| serde_json::from_str::<Value>(s).unwrap();
    let cfg = ShellConfig::from_json(&real(include_str!("../../shell.json"))).unwrap();
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let mut clips = json!({"姿势.候命.停住": clip(1000.0, true), "动作.点头": clip(900.0, false), "动作.歪头": clip(900.0, false)});
    let mut actions = json!({"点头": {(pk::SEGMENT): "动作.点头"}, "歪头": {(pk::SEGMENT): "动作.歪头"}});
    if with_tap {
        clips["动作.脚尖轻点"] = clip(1560.0, false);
        actions["脚尖轻点"] = json!({(pk::SEGMENT): "动作.脚尖轻点"});
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): clips
    }))
    .unwrap();
    let set = json!({(pk::FORMAT): "夏目动作集/1", (pk::ACTION): actions, (pk::POSE): {"候命": {(pk::POSE_STAY): "姿势.候命.停住"}}, (pk::WALK): {}});
    let enabled = real(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json"));
    let feedback = real(include_str!("../../../../hammerspoon/plugins/natsume/feedback-table.json"));
    let t = Rc::new(Cell::new(0.0));
    let random = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(PickEnv(Env(t.clone()), random.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback, local_time: Rc::new(|| (12, 0)) }).unwrap();
    (t, random, sh)
}
/// 每隔 12 秒（过了同一条反馈的 10 秒冷却）来一次听歌反应，picks 是每次给引擎的随机数，返回每次播的段
fn music_rounds(with_tap: bool, picks: &[f64]) -> Vec<String> {
    let (t, random, mut sh) = music_shell(with_tap);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    let mut played = vec![];
    for (i, pick) in picks.iter().enumerate() {
        random.set(*pick);
        let from = seen.len();
        assert_eq!(sh.command("feedback", &json!({"name": "music"})), json!(true), "第 {} 次", i + 1);
        let until = t.get() + 12000.0;
        clips_to(&mut sh, &t, until, &mut seen);
        let acts: Vec<String> = seen[from..].iter().filter(|c| c.starts_with("动作.")).cloned().collect();
        assert_eq!(acts.len(), 1, "第 {} 次：{seen:?}", i + 1);
        played.extend(acts);
        assert_eq!(seen.last().map(String::as_str), Some("姿势.候命.停住"), "做完回候命：{seen:?}");
    }
    played
}

#[test]
fn music_reaction_nod_tilt_toe_tap_all_can_be_picked() {
    // 每次从「上一个以外」的候选里按随机数挑
    assert_eq!(music_rounds(true, &[0.0, 0.0, 0.9, 0.0]), vec!["动作.点头", "动作.歪头", "动作.脚尖轻点", "动作.点头"]);
}

#[test]
fn music_reaction_does_not_pick_same_twice_in_a_row() {
    for pick in [0.0, 0.5, 0.99] {
        let got = music_rounds(true, &[pick; 4]);
        for pair in got.windows(2) {
            assert_ne!(pair[0], pair[1], "随机数 {pick}：{got:?}");
        }
    }
}

#[test]
fn music_reaction_old_pack_without_toe_tap_alternates_nod_and_tilt() {
    assert_eq!(music_rounds(false, &[0.0; 3]), vec!["动作.点头", "动作.歪头", "动作.点头"]);
}

// ---------------------------------------------------------------- PRO-696 黑盒 B3 第 4 趟：托腮时发起溜达，人没走、roam 等 11 秒超时
// 走路要先播托腮退出、走路排在后面；这段里任何一次状态刷新（眨眼也算）都会让引擎重摆状态机要的姿势，把排着的走路顶掉，
// 起步和停下都不报。真外壳.json、真 enabled.json / feedback-table.json，合成小包。exit_ms = 各姿势退出段多长
fn chin_walk_shell(exit_ms: f64) -> (Rc<Cell<f64>>, Shell) {
    use crate::model::Model;
    use crate::pack::Pack;
    let real = |s: &str| serde_json::from_str::<Value>(s).unwrap();
    let cfg = ShellConfig::from_json(&real(include_str!("../../shell.json"))).unwrap();
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let step = |ms: f64, dx: f64| json!({(pk::DURATION_MS): ms, (pk::POSITION): [[0.0, 0.0], [ms, dx]]});
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): {
            "姿势.候命.停住": clip(1000.0, true),
            "姿势.托腮.进入": clip(600.0, false),
            "姿势.托腮.停住": clip(1000.0, true),
            "姿势.托腮.退出": clip(exit_ms, false),
            "姿势.轻提裙边.进入": clip(600.0, false),
            "姿势.轻提裙边.停住": clip(1000.0, true),
            "姿势.轻提裙边.退出": clip(exit_ms, false),
            "姿势.咖啡托盘.进入": clip(600.0, false),
            "姿势.咖啡托盘.停住": clip(1000.0, true),
            "姿势.咖啡托盘.退出": clip(exit_ms, false),
            "走.左.转入": step(100.0, 0.0),
            "走.左.起步": step(200.0, 20.0),
            "走.左.循环": {(pk::DURATION_MS): 400, (pk::LOOP): true, (pk::POSITION): [[0, 0], [400, 40]], (pk::EVENTS): [[0, "入口"], [200, "入口"]]},
            "走.左.收步.0": step(100.0, 10.0),
            "走.左.收步.200": step(100.0, 10.0),
            "走.左.转出": step(100.0, 0.0)
        }
    }))
    .unwrap();
    let pose = |n: &str| json!({"进入": format!("姿势.{n}.进入"), "停住": format!("姿势.{n}.停住"), "退出": format!("姿势.{n}.退出")});
    let set = json!({
        (pk::FORMAT): "夏目动作集/1", (pk::ACTION): {},
        (pk::POSE): {"候命": {(pk::POSE_STAY): "姿势.候命.停住"}, "托腮": pose("托腮"), "轻提裙边": pose("轻提裙边"), "咖啡托盘": pose("咖啡托盘")},
        (pk::WALK): {(pk::LEFT): {}}
    });
    let enabled = real(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json"));
    let feedback = real(include_str!("../../../../hammerspoon/plugins/natsume/feedback-table.json"));
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback, local_time: Rc::new(|| (12, 0)) }).unwrap();
    (t, sh)
}
/// 先托腮停稳，再发走路指令
fn walk_from_chin(sh: &mut Shell, t: &Rc<Cell<f64>>) {
    run_to(sh, t, 200.0);
    sh.command("react", &json!({"kind": "idle"}));
    run_to(sh, t, 3000.0);
    assert_eq!(sh.interface_status().unwrap()["poses"], "托腮");
    sh.drain();
    sh.command("walk", &json!({"dir": "left"}));
}
fn walk_started(sh: &mut Shell) -> bool {
    msgs(sh).iter().any(|m| m["type"] == "walk" && m["state"] == "start")
}

#[test]
fn walk_during_chin_rest_blink_while_standing_up_walk_starts_normally() {
    // 退出段放到 8 秒，里面一定有一次眨眼（这个环境里约 6 秒眨一次）
    let (t, mut sh) = chin_walk_shell(8000.0);
    walk_from_chin(&mut sh, &t);
    run_to(&mut sh, &t, 3000.0 + 9000.0);
    assert!(walk_started(&mut sh), "走路被顶掉了：{}", sh.interface_status().unwrap());
}

#[test]
fn walk_during_chin_rest_state_back_to_standby_while_standing_up_walk_starts_normally() {
    // 黑盒录屏那一次的样子：放下手、回到候命，然后没走
    let (t, mut sh) = chin_walk_shell(2000.0);
    walk_from_chin(&mut sh, &t);
    run_to(&mut sh, &t, 3100.0);
    sh.command("react", &json!({"kind": "cancel"}));
    run_to(&mut sh, &t, 8000.0);
    assert!(walk_started(&mut sh), "走路被顶掉了：{}", sh.interface_status().unwrap());
}

#[test]
fn walk_during_chin_rest_wanted_while_raising_hand_starts_normally_after_state_refresh() {
    // 走路指令落在托腮进入段里：排着等这一段播完，这时的状态刷新同样不能顶掉它
    let (t, mut sh) = chin_walk_shell(8000.0);
    run_to(&mut sh, &t, 200.0);
    sh.command("react", &json!({"kind": "idle"}));
    // 一帧一帧走到进入段刚开始（状态机反应要等一会儿，不写死时刻）
    let mut at = 200.0;
    while sh.interface_status().unwrap()["poses"] != "托腮" {
        at += 20.0;
        assert!(at < 3000.0, "一直没抬手托腮");
        run_to(&mut sh, &t, at);
    }
    assert_eq!(sh.interface_status().unwrap()["playing"], true);
    sh.drain();
    // 带 ms：不带的话一直走，等不到停下
    sh.command("walk", &json!({"dir": "left", "ms": 800}));
    assert!(!walk_started(&mut sh), "进入段没播完，走路应该排着");
    sh.command("react", &json!({"kind": "cancel"}));
    run_to(&mut sh, &t, at + 100.0);
    assert!(state_is(&sh, "wait"), "状态没刷新：{:?}", sh.snapshot());
    assert!(!walk_started(&mut sh), "刷新到的时候走路应该还排着");
    run_to(&mut sh, &t, at + 20000.0);
    assert_walked(&mut sh);
}

/// 状态机现在是（或正在转去）这个状态
fn state_is(sh: &Shell, id: &str) -> bool {
    let s = sh.snapshot();
    ["state", "target"].iter().any(|k| s.get(*k).and_then(Value::as_str) == Some(id))
}
/// 起步和停下都报了
fn assert_walked(sh: &mut Shell) {
    let got = msgs(sh);
    for state in ["start", "stop"] {
        assert!(got.iter().any(|m| m["type"] == "walk" && m["state"] == state), "没报 {state}：{}", sh.interface_status().unwrap());
    }
}
/// 一帧帧走到引擎在 pose 上、段「在播」（playing = true，进入或退出）或停住（false）
fn run_until_pose(sh: &mut Shell, t: &Rc<Cell<f64>>, pose: &str, playing: bool) {
    let mut at = t.get();
    let end = at + 5000.0;
    loop {
        let s = sh.interface_status().unwrap();
        if s["poses"] == pose && s["playing"] == playing {
            return;
        }
        assert!(at < end, "没等到 {pose} 播放中={playing}：{s}");
        at += 20.0;
        run_to(sh, t, at);
    }
}
/// 先停在 kind 带出来的姿势里，cancel 让她开始收这个姿势，收到一半发走路，再来一次状态刷新（要的仍是候命或托腮）：
/// 走路照样起步、停下。不看正在收的是哪个姿势
fn walk_while_leaving(kind: &str, pose: &str, then: &str) {
    let (t, mut sh) = chin_walk_shell(8000.0);
    run_to(&mut sh, &t, 200.0);
    sh.command("react", &json!({"kind": kind}));
    run_until_pose(&mut sh, &t, pose, true);
    run_until_pose(&mut sh, &t, pose, false);
    sh.command("react", &json!({"kind": "cancel"}));
    run_until_pose(&mut sh, &t, pose, true);
    sh.drain();
    let at = t.get();
    sh.command("walk", &json!({"dir": "left", "ms": 800}));
    assert!(!walk_started(&mut sh), "退出段没播完，走路应该排着");
    sh.command("react", &json!({"kind": then}));
    run_to(&mut sh, &t, at + 1000.0);
    assert!(state_is(&sh, then), "状态没刷新：{:?}", sh.snapshot());
    assert!(!walk_started(&mut sh), "刷新到的时候走路应该还排着");
    run_to(&mut sh, &t, at + 20000.0);
    assert_walked(&mut sh);
}

#[test]
fn walk_queued_after_lift_skirt_exit_state_refresh_wants_chin_rest_starts_normally() {
    // 标准回归「外壳 随机-16」那一处：听完改成没听懂（托腮），裙边还没放下就要走
    walk_while_leaving("listen", "轻提裙边", "unclear");
}

#[test]
fn walk_queued_after_coffee_tray_exit_state_refresh_wants_standby_starts_normally() {
    // 标准回归「播放 随机-12」那一处的收托盘途中
    walk_while_leaving("coffee", "咖啡托盘", "success");
}

#[test]
fn walk_during_chin_rest_called_while_standing_up_does_not_walk_joins_listen_pose() {
    // 被叫时排着的走路照旧让给倾听，不能一边听一边走开
    let (t, mut sh) = chin_walk_shell(2000.0);
    walk_from_chin(&mut sh, &t);
    run_to(&mut sh, &t, 3100.0);
    sh.command("react", &json!({"kind": "listen"}));
    run_to(&mut sh, &t, 8000.0);
    assert!(!walk_started(&mut sh));
    assert_eq!(sh.interface_status().unwrap()["poses"], "轻提裙边");
}

// #200：Lua 拿到播放器报回的真实时长时 mouth 带 ms，嘴动到 ms 才停；mouth {stop} 只停这种按时长动的嘴
fn mouth_now(sh: &Shell) -> Option<Mouth> {
    sh.cx.page.borrow().mouth
}
/// 跑到 to，记下途中每帧的口型
fn mouths_to(sh: &mut Shell, t: &Rc<Cell<f64>>, to: f64) -> Vec<Option<Mouth>> {
    let mut v = vec![];
    while t.get() + 1000.0 / 60.0 <= to + 1e-9 {
        t.set(t.get() + 1000.0 / 60.0);
        sh.frame();
        v.push(mouth_now(sh));
    }
    v
}

#[test]
fn mouth_with_ms_short_sentence_long_sound_moves_until_ms() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.frame();
    // 两个字按字数只念 410 毫秒；声音 3 秒
    sh.command("mouth", &json!({"text": "好的", "ms": 3000}));
    mouths_to(&mut sh, &t, 2000.0);
    let tail = mouths_to(&mut sh, &t, 2900.0);
    assert!(tail.iter().all(|m| m.is_some()), "3 秒的声音，2–2.9 秒还在动嘴");
    assert!(tail.contains(&Some(Mouth::Open)) && tail.contains(&Some(Mouth::Closed)), "不是张着不动：照样一开一合");
    run_to(&mut sh, &t, 3100.0);
    assert_eq!(mouth_now(&sh), None, "到 ms 停");
    assert!(sh.cx.page.borrow().talk.is_empty());
}

#[test]
fn mouth_with_ms_long_sentence_short_sound_stops_at_ms() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.frame();
    let text = "这是一句很长很长的中文台词，按字数算要念好几秒才念得完，可是日语声音只有零点八秒。";
    sh.command("mouth", &json!({"text": text, "ms": 800}));
    run_to(&mut sh, &t, 600.0);
    assert!(mouth_now(&sh).is_some());
    run_to(&mut sh, &t, 900.0);
    assert_eq!(mouth_now(&sh), None, "声音 0.8 秒，嘴也 0.8 秒停");
    assert!(sh.cx.page.borrow().talk.is_empty());
}

#[test]
fn mouth_without_valid_ms_falls_back_to_char_count() {
    for ms in [None, Some(json!(0)), Some(json!(-5)), Some(json!(null)), Some(json!("abc"))] {
        let t = Rc::new(Cell::new(0.0));
        let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
        sh.frame();
        let mut arg = json!({"text": "好的"});
        if let Some(v) = &ms {
            arg["ms"] = v.clone();
        }
        sh.command("mouth", &arg);
        // 按字数：145 + 145 + 120 = 410 毫秒念完（页面时钟比墙上晚一帧）
        run_to(&mut sh, &t, 300.0);
        assert!(mouth_now(&sh).is_some(), "ms = {ms:?}：300 毫秒还在动");
        run_to(&mut sh, &t, 500.0);
        assert_eq!(mouth_now(&sh), None, "ms = {ms:?}：照旧约 410 毫秒停");
    }
}

#[test]
fn mouth_stop_stops_duration_driven_mouth_at_once() {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.frame();
    sh.command("mouth", &json!({"text": "好的", "ms": 3000}));
    run_to(&mut sh, &t, 1000.0);
    assert!(mouth_now(&sh).is_some());
    sh.command("mouth", &json!({"stop": true}));
    assert_eq!(mouth_now(&sh), None, "停声音时嘴马上停");
    assert!(sh.cx.page.borrow().talk.is_empty(), "后面排着的也撤了");
    let after = mouths_to(&mut sh, &t, 3200.0);
    assert!(after.iter().all(|m| m.is_none()), "停了不会再动");
}

#[test]
fn mouth_stop_does_not_stop_char_count_mouth_and_state_machine_own_speech() {
    // 按字数动的（静音、没有日语、按住说话时只动嘴）：stop 不管
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.frame();
    sh.command("mouth", &json!({"text": "好的好的好的"}));
    run_to(&mut sh, &t, 200.0);
    sh.command("mouth", &json!({"stop": true}));
    assert!(!sh.cx.page.borrow().talk.is_empty(), "按字数的嘴不被 stop 停掉");
    run_to(&mut sh, &t, 600.0);
    assert!(mouth_now(&sh).is_some(), "照常念");

    // 状态机进「说话」自己念回话（念完回候命）：stop 不能把「念完回候命」撤掉
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.command("turn", &json!({"event": "listen_start"}));
    run_to(&mut sh, &t, 1400.0);
    sh.command("turn", &json!({"event": "reply", "payload": {"turnId": 1}}));
    assert_eq!(sh.snapshot()["target"], "speak");
    while sh.snapshot()["state"] != "speak" && t.get() < 4000.0 {
        let to = t.get() + 1000.0 / 60.0;
        run_to(&mut sh, &t, to);
    }
    assert_eq!((sh.snapshot()["state"].as_str(), sh.cx.page.borrow().talk.is_empty()), (Some("speak"), false), "到了说话，正在念回话");
    sh.command("mouth", &json!({"stop": true}));
    assert!(!sh.cx.page.borrow().talk.is_empty(), "状态机自己的念不被 stop 撤掉");
    let to = t.get() + 3000.0;
    run_to(&mut sh, &t, to);
    assert_eq!(sh.snapshot()["target"], "wait", "回话念完照常回候命");
}

// #213 Mac 实测：短句嘴比声音早停（缓存短句 0.91 秒早 559 ms、唤醒应答 1.58 秒早 385 ms）。
// 原因：句尾标点闭嘴 260 ms 再乘节奏系数（短句夹到 1.6，约 416 ms），从头再来时最后一段又落在闭嘴上，
// 有时最后只张开二十来毫秒就到 ms（Mac 上约 37 ms 采一次，看不见这一下）。
/// 按 ms 动一句，逐帧记下嘴张着（Open / Half）的每一段 [开始, 结束)，毫秒；一直看到 ms 之后 100 毫秒
fn timed_open_runs(text: &str, ms: f64) -> Vec<(f64, f64)> {
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.frame();
    let t0 = t.get();
    sh.command("mouth", &json!({"text": text, "ms": ms}));
    let (mut runs, mut start) = (vec![], None);
    while t.get() - t0 <= ms + 100.0 {
        t.set(t.get() + 1000.0 / 60.0);
        sh.frame();
        let open = matches!(mouth_now(&sh), Some(Mouth::Open) | Some(Mouth::Half));
        let now = t.get() - t0;
        match (open, start) {
            (true, None) => start = Some(now),
            (false, Some(s)) => {
                runs.push((s, now));
                start = None;
            }
            _ => {}
        }
    }
    assert!(start.is_none(), "{text} / {ms}：ms 过了 100 毫秒嘴还张着");
    assert_eq!(mouth_now(&sh), None, "{text} / {ms}：到 ms 停");
    runs
}
/// 看得见的最后一次开口（张开约 50 毫秒以上，3 帧；留一点浮点余量）在什么时候合上
fn last_visible_open_end(runs: &[(f64, f64)]) -> f64 {
    runs.iter().filter(|(s, e)| e - s >= 45.0).map(|r| r.1).fold(f64::NAN, f64::max)
}

#[test]
fn mouth_with_ms_short_sentence_last_open_sticks_to_ms() {
    // Mac 上量到的两句：缓存短句约 0.91 秒；唤醒应答 1.58 秒（默认是「嗯？」，也试「在呢。」）
    for (text, ms) in [("好的。", 900.0), ("好的。", 910.0), ("在呢。", 1580.0), ("嗯？", 1580.0)] {
        let runs = timed_open_runs(text, ms);
        let end = last_visible_open_end(&runs);
        assert!(end >= ms - 200.0, "{text} / {ms}：最后一次开口 {end:.0} ms 合上，比声音早停 {:.0} ms；开口段 {runs:?}", ms - end);
        assert!(runs.len() >= 2, "{text} / {ms}：照样一开一合：{runs:?}");
    }
}

#[test]
fn mouth_with_ms_any_length_mouth_moves_until_sound_stops_no_flash() {
    let texts = ["好的。", "在呢。", "好的", "嗯？", "是。", "这是一句很长很长的中文台词，按字数算要念好几秒才念得完。"];
    for text in texts {
        let mut ms = 300.0;
        while ms <= 8000.0 {
            let runs = timed_open_runs(text, ms);
            let end = last_visible_open_end(&runs);
            assert!(end >= ms - 150.0, "{text} / {ms}：比声音早停 {:.0} ms：{runs:?}", ms - end);
            // 开口不会只闪一下（看不见），也不会一直张着不动
            for &(s, e) in &runs {
                assert!(e - s >= 40.0, "{text} / {ms}：{s:.0}–{e:.0} 只张开 {:.0} ms，看不见：{runs:?}", e - s);
                assert!(e - s <= 340.0, "{text} / {ms}：{s:.0}–{e:.0} 张着不动：{runs:?}");
            }
            // 句中闭嘴不拖太久：一个标点最多停 260 ms，加上前一个字合着的那点
            for w in runs.windows(2) {
                assert!(w[1].0 - w[0].1 <= 360.0, "{text} / {ms}：{:.0}–{:.0} 合着太久：{runs:?}", w[0].1, w[1].0);
            }
            if ms >= 1000.0 {
                assert!(runs.len() >= 2, "{text} / {ms}：一开一合：{runs:?}");
            }
            ms += 97.0;
        }
    }
}

#[test]
fn mouth_with_ms_all_punctuation_or_very_short_ms_no_error() {
    for (text, ms) in [("……", 900.0), ("？", 1580.0), ("。。。", 5000.0), ("好的。", 30.0), ("……好", 40.0), ("好", 1.0)] {
        let runs = timed_open_runs(text, ms);
        assert!(runs.iter().all(|r| r.1 <= ms + 40.0), "{text} / {ms}：ms 之后不再张嘴：{runs:?}");
    }
}

// ---------------------------------------------------------------- #171 专注陪伴：react study（生产路径，装引擎）
// 真外壳.json、真 enabled.json / feedback-table.json，合成小包（段名和时长照 0.3.17：专注陪伴 进入 1600 / 退出 1200；旧包的捧沙漏计时 3400 留着）。
// Lua（natsume.lua M.study）开始专注发 react study：包里有专注陪伴（0.3.17，进入段自己翻沙漏）时不带 feedback，直接进外壳.json 里
// study 的「回话姿势」专注陪伴，一直停住（study 没有停留毫秒）；旧包带 feedback hourglass，引擎先播完翻沙漏再进。
// 之后点她、叫她、cancel 能收掉；回到候命后 Lua 再发不带 feedback 的 react study 重新进。
// #236：shell.json 的回话姿势是 0.3.16 的捧沙漏、或 enabled.json 没有专注陪伴时，下面带「专注陪伴」的几条失败（停在候命）
fn study_shell(with_pose: bool) -> (Rc<Cell<f64>>, Shell) {
    study_shell_with(with_pose, false)
}
/// with_return：包里还有 0.3.18 的 姿势.专注陪伴.返场（1200 毫秒，#280）
fn study_shell_with(with_pose: bool, with_return: bool) -> (Rc<Cell<f64>>, Shell) {
    use crate::model::Model;
    use crate::pack::Pack;
    let real = |s: &str| serde_json::from_str::<Value>(s).unwrap();
    let cfg = ShellConfig::from_json(&real(include_str!("../../shell.json"))).unwrap();
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let mut anims = json!({
        "姿势.候命.停住": clip(1000.0, true),
        "动作.捧沙漏计时": clip(3400.0, false),
        "动作.点头": clip(900.0, false)
    });
    let mut poses = json!({"候命": {"停住": "姿势.候命.停住"}});
    if with_pose {
        anims["姿势.专注陪伴.进入"] = clip(1600.0, false);
        anims["姿势.专注陪伴.停住"] = clip(4000.0, true);
        anims["姿势.专注陪伴.退出"] = clip(1200.0, false);
        poses["专注陪伴"] = json!({"进入": "姿势.专注陪伴.进入", "停住": "姿势.专注陪伴.停住", "退出": "姿势.专注陪伴.退出"});
    }
    if with_return {
        // 0.3.18 只加了这一段，动作集「姿势」里专注陪伴照旧只登记进入 / 停住 / 退出（返场段由外壳.json「返场段」声明）
        anims["姿势.专注陪伴.返场"] = clip(1200.0, false);
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    let set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {"捧沙漏计时": {(pk::SEGMENT): "动作.捧沙漏计时"}, "点头": {(pk::SEGMENT): "动作.点头"}},
        (pk::POSE): poses,
        (pk::WALK): {}
    });
    let enabled = real(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json"));
    let feedback = real(include_str!("../../../../hammerspoon/plugins/natsume/feedback-table.json"));
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback, local_time: Rc::new(|| (12, 0)) }).unwrap();
    (t, sh)
}

#[test]
fn react_study_with_hourglass_flip_old_pack_path_plays_hold_hourglass_timer_then_enters_focus_companion_and_holds() {
    // Lua 只在包里没有专注陪伴时带 hourglass；这里守的是外壳 / 引擎照旧先播完翻沙漏再进回话姿势
    let (t, mut sh) = study_shell(true);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "study", "feedback": "hourglass"}));
    // 翻沙漏 3400 + 进入 1600，之后停 25 分钟里的头 60 秒
    clips_to(&mut sh, &t, 200.0 + 3400.0 + 1600.0 + 60000.0, &mut seen);
    let after = &seen[from..];
    assert_eq!(after, &["动作.捧沙漏计时".to_string(), "姿势.专注陪伴.进入".into(), "姿势.专注陪伴.停住".into()], "{seen:?}");
    assert_eq!(sh.snapshot()["state"], "study");
    let st = sh.interface_status().unwrap();
    assert_eq!(st["poses"], "专注陪伴", "{st}");
}

#[test]
fn react_study_without_hourglass_flip_enters_focus_companion_idle_chin_rest_cannot_enter() {
    // 0.3.17 的生产路径：Lua 不带 feedback、不带 pose，回话姿势从外壳.json 来
    let (t, mut sh) = study_shell(true);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "study"}));
    clips_to(&mut sh, &t, 200.0 + 1600.0 + 2000.0, &mut seen);
    assert_eq!(&seen[from..], &["姿势.专注陪伴.进入".to_string(), "姿势.专注陪伴.停住".into()], "{seen:?}");
    // 闲时托腮（自动待机）只从 idle / wait 来：专注中不接
    sh.command("react", &json!({"kind": "idle"}));
    clips_to(&mut sh, &t, 200.0 + 1600.0 + 2000.0 + 8000.0, &mut seen);
    assert_eq!(sh.snapshot()["state"], "study");
    assert_eq!(seen.last().map(String::as_str), Some("姿势.专注陪伴.停住"), "{seen:?}");
}

#[test]
fn react_cancel_ends_focus_companion_plays_exit_back_to_standby() {
    let (t, mut sh) = study_shell(true);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    sh.command("react", &json!({"kind": "study"}));
    clips_to(&mut sh, &t, 5000.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "cancel"}));
    clips_to(&mut sh, &t, 5000.0 + 1200.0 + 3000.0, &mut seen);
    assert_eq!(&seen[from..], &["姿势.专注陪伴.退出".to_string(), "姿势.候命.停住".into()], "{seen:?}");
    assert_eq!(sh.snapshot()["state"], "wait");
    assert_eq!(sh.interface_status().unwrap()["poses"], "候命");
}

#[test]
fn other_reaction_replaces_study_hold_expires_back_to_standby_not_back_to_focus_companion() {
    let (t, mut sh) = study_shell(true);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    sh.command("react", &json!({"kind": "study"}));
    clips_to(&mut sh, &t, 5000.0, &mut seen);
    let from = seen.len();
    // 办成了：shell.json 里 success 停留 1500 毫秒后回候命（点她的 touch 同理，停留 2600）
    sh.command("react", &json!({"kind": "success", "text": "好了。"}));
    clips_to(&mut sh, &t, 5000.0 + 1200.0 + 1500.0 + 4000.0, &mut seen);
    assert!(seen[from..].iter().any(|c| c == "姿势.专注陪伴.退出"), "{seen:?}");
    assert_eq!(sh.snapshot()["state"], "wait");
    assert_eq!(seen.last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
    assert!(!seen[from..].iter().any(|c| c == "姿势.专注陪伴.进入"), "回候命后要 Lua 再发 react study 才回去：{seen:?}");
}

#[test]
fn pack_without_focus_companion_react_study_only_flips_hourglass_stays_standby_no_error() {
    let (t, mut sh) = study_shell(false);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "study", "feedback": "hourglass"}));
    clips_to(&mut sh, &t, 200.0 + 3400.0 + 3000.0, &mut seen);
    assert_eq!(&seen[from..], &["动作.捧沙漏计时".to_string(), "姿势.候命.停住".into()], "{seen:?}");
    assert_eq!(sh.interface_status().unwrap()["poses"], "候命");
}

#[test]
fn study_hold_counts_as_settled_reports_settled_so_lua_returns_to_desktop_layer() {
    let (t, mut sh) = study_shell(true);
    run_to(&mut sh, &t, 200.0);
    sh.drain();
    sh.command("react", &json!({"kind": "study", "feedback": "hourglass"}));
    let mut settled = 0;
    while t.get() < 200.0 + 3400.0 + 1600.0 + 3000.0 {
        t.set(t.get() + 1000.0 / 60.0);
        sh.frame();
        settled += msgs(&mut sh).iter().filter(|m| m["type"] == "settled").count();
    }
    assert_eq!(sh.snapshot()["state"], "study");
    assert_eq!(settled, 1, "进 study 稳态以后报一次 settled");
}

/// 跑到 to：画过的段名（连着相同的记一次）、最新一条外壳 state 回报、发给 Lua 的其余消息
fn study_run(sh: &mut Shell, t: &Rc<Cell<f64>>, to: f64, seen: &mut Vec<String>, state: &mut Value, other: &mut Vec<Value>) {
    while t.get() + 1000.0 / 60.0 <= to + 1e-9 {
        t.set(t.get() + 1000.0 / 60.0);
        sh.frame();
        for o in sh.drain() {
            match o {
                ShellOut::Frame(f) => {
                    if seen.last() != Some(&f.name) {
                        seen.push(f.name.clone());
                    }
                }
                ShellOut::State(m) => *state = m,
                ShellOut::Msg(m) => other.push(m),
                ShellOut::Event(_) => {}
            }
        }
    }
}

// #254 第 4 步（MBP 在 6d6c3083 上的回报 issuecomment-7286203723）：0.3.16 包（只有捧沙漏、没有专注陪伴 / 专注翻页）+ 真外壳.json
// （「姿势内动作」声明了专注陪伴）。开始专注（react study 带翻沙漏，同一拍 say 开始那句、气泡留 6 秒）停到 姿势.捧沙漏.停住 后，
// 经「试动作」叫专注翻页：回「缺完整动作或转身包装：专注翻页」。被拒以后 3 秒里每 0.25 秒采一次，分量分开断言：
// 外壳 状态 / 目标 / 阶段一直是 study / study / 稳态；原生段一直是 姿势.捧沙漏.停住；翻沙漏（进 动作.捧沙漏计时）0 次；
// 没有别的段、没发动作类消息。气泡收起（气泡 true → false）、报 settled 不算离开，不断言。失败时贴全部采样。
// 守护用例：引擎拒在 cap_has 那一步、只写了末因，6d6c3083 上预计也通过（见 PR #254 评论）
// #279（切包 0.3.17）：shell.json study 的回话姿势换成了专注陪伴，study_shell 的小包也跟着换成专注陪伴的段。姿势名从真外壳.json
// 现读（#254 上是捧沙漏，#279 上是专注陪伴），守的意思不变。被拒的动作仍是专注翻页：study_shell 的动作集是 0.3.16 的形状
// （只有捧沙漏计时、点头），没有专注翻页，照样拒在 cap_has
#[test]
fn study_hold_hourglass_try_action_missing_clip_rejected_shell_and_native_clip_stay_still_for_3s_no_reflip() {
    let cfg = serde_json::from_str::<Value>(include_str!("../../shell.json")).unwrap();
    let pose = cfg["stateMachine"]["state"]["study"]["replyPose"].as_str().expect("shell.json 没有 study 的回话姿势").to_string();
    let stay = format!("姿势.{pose}.停住");
    let (t, mut sh) = study_shell(true);
    {
        let e = sh.cx.engine.borrow();
        let e = e.as_ref().unwrap();
        assert!(e.state.set[pk::ACTION].get("专注翻页").is_none(), "小包里要没有专注翻页，被拒才拒在缺段");
    }
    let (mut seen, mut state, mut other) = (vec![], Value::Null, vec![]);
    study_run(&mut sh, &t, 200.0, &mut seen, &mut state, &mut other);
    sh.command("react", &json!({"kind": "study", "feedback": "hourglass"}));
    sh.command("say", &json!({"text": "……开始了。我在旁边看书。", "hold": 6000}));
    let clip = |sh: &Shell| sh.cx.engine.borrow().as_ref().unwrap().player.state.name.clone();
    // 等原生帧进入 study 姿势的停住（翻沙漏 3400 + 进入 1600，最多等 8 秒）
    while clip(&sh) != stay && t.get() < 8200.0 {
        let to = t.get() + 1000.0 / 60.0;
        study_run(&mut sh, &t, to, &mut seen, &mut state, &mut other);
    }
    assert_eq!(clip(&sh), stay, "没停进 {pose}：{seen:?}");
    let triple = |s: &Value| (s["state"].clone(), s["target"].clone(), s["stage"].clone());
    assert_eq!(triple(&state), (json!("study"), json!("study"), json!("稳态")), "试动作之前就不在专注稳态：{state}");
    let flips_before = seen.iter().filter(|c| *c == "动作.捧沙漏计时").count();
    assert_eq!(flips_before, 1, "{seen:?}");
    let (from, other_from) = (seen.len(), other.len());

    let r = sh.command("tryAction", &json!({"name": "专注翻页"}));
    assert_eq!(r, json!("缺完整动作或转身包装：专注翻页"));
    let st = sh.interface_status().unwrap();
    assert_eq!((st["ready"].clone(), st["poses"].clone(), st["actions"].clone()), (json!(true), json!(pose), Value::Null), "{st}");

    let start = t.get();
    let mut samples = vec![];
    for i in 1..=12 {
        study_run(&mut sh, &t, start + 250.0 * i as f64, &mut seen, &mut state, &mut other);
        let flips = seen.iter().filter(|c| *c == "动作.捧沙漏计时").count() - flips_before;
        samples.push((t.get() - start, triple(&state), clip(&sh), flips, state["bubble"].clone()));
    }
    let dump = samples.iter().map(|s| format!("{:.0}ms {:?} 段={} 翻沙漏+{} 气泡={}", s.0, s.1, s.2, s.3, s.4)).collect::<Vec<_>>().join("\n");
    assert!(samples.iter().all(|s| s.1 .0 == "study"), "外壳 状态 离开了 study：\n{dump}");
    assert!(samples.iter().all(|s| s.1 .1 == "study"), "外壳 目标 离开了 study：\n{dump}");
    assert!(samples.iter().all(|s| s.1 .2 == "稳态"), "外壳 阶段 离开了 稳态：\n{dump}");
    assert!(samples.iter().all(|s| s.2 == stay), "原生段离开了 {stay}：\n{dump}");
    assert!(samples.iter().all(|s| s.3 == 0), "重翻了沙漏：\n{dump}");
    assert!(seen[from..].iter().all(|c| *c == stay), "被拒以后画过别的段：{:?}\n{dump}", &seen[from..]);
    let moves: Vec<_> = other[other_from..].iter().filter(|m| ["gesture", "walk", "lead", "sit"].iter().any(|k| m["type"] == *k)).collect();
    assert!(moves.is_empty(), "被拒以后发了动作类消息：{moves:?}");
}

// ---------------------------------------------------------------- #236 姿势内动作（shell.json「姿势内动作」）：专注陪伴里的翻页、换重心
// 真外壳.json（表从这里来，也测到接线）、合成小包：一根骨，两个槽「身」「道具」。道具在专注陪伴的进入 / 停住 / 翻页 / 换重心里挂着
// （附件 b、不透明），候命、倾听（轻提裙边）、被拎起里没有；专注退出、取消专用退出、专注完成在段里把道具淡掉、段尾摘掉。
// 「道具一帧收掉」= 相邻两帧道具看得见的程度（附件在 × 透明）掉了一半以上。段名照美术工作稿：翻页故意不用「动作.」开头。
// 只经 Shell 的 command / frame / snapshot 和引擎的 rt.frame 驱动、不引用新符号：把 src 换回旧版也能编、能数旧代码失败几条
const FOCUS_FLIP: &str = "姿势.专注陪伴.翻页";
const FOCUS_SHIFT: &str = "动作.专注换重心";
const FOCUS_STAY: &str = "姿势.专注陪伴.停住";
const FOCUS_EXIT: &str = "姿势.专注陪伴.退出";
const FOCUS_ENTER: &str = "姿势.专注陪伴.进入";
const FOCUS_RETURN: &str = "姿势.专注陪伴.返场";

/// policy：动作集登记取消接续（专注停住、翻页、换重心 → 播完原段再接 姿势.专注陪伴.取消退出）；declared：shell.json 留着「姿势内动作」
fn focus_shell(policy: bool, declared: bool) -> Focus {
    focus_build(policy, declared, false, true)
}
/// hand：翻页中段（100–500 毫秒）「身」换成另一张图（真包里手、袖在动作中途常和退出段不同）：从翻页中段接不上专注退出的任何一帧
/// clips：包里有翻页、换重心两段（false：名单上的段全缺，表不起作用）
fn focus_build(policy: bool, declared: bool, hand: bool, clips: bool) -> Focus {
    focus_make(policy, declared, hand, clips, false)
}
/// ret：包里有 0.3.18 的返场段（#280；道具同进入段淡入，policy 时登记取消接续「原轨反向」，同 0.3.18 真包）
fn focus_make(policy: bool, declared: bool, hand: bool, clips: bool, ret: bool) -> Focus {
    use crate::model::Model;
    use crate::pack::Pack;
    let mut raw = serde_json::from_str::<Value>(include_str!("../../shell.json")).unwrap();
    if !declared {
        raw.as_object_mut().unwrap().remove("poseActions");
    }
    let cfg = ShellConfig::from_json(&raw).unwrap();
    let held = || json!({"道具": {"附件": [[0, "b"]], "透明": [[0, 1]]}});
    let away = || json!({"道具": {"附件": [[0, null]], "透明": [[0, 0]]}});
    let fade_out = |ms: f64| json!({"道具": {"附件": [[0, "b"], [ms, null]], "透明": [[0, 1], [ms, 0]]}});
    let fade_in = |ms: f64| json!({"道具": {"附件": [[0, "b"]], "透明": [[0, 0], [ms, 1]]}});
    let sway = |ms: f64| json!({"根": {(pk::TRANSLATION): [[0, 0, 0], [ms / 2.0, 5, 0], [ms, 0, 0]]}});
    let clip = |ms: f64, looped: bool, slots: Value, bones: Value| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped, (pk::SLOTS): slots, (pk::BONE): bones});
    let none = || json!({});
    let flip_slots = if hand {
        json!({"道具": {"附件": [[0, "b"]], "透明": [[0, 1]]}, "身": {"附件": [[0, "a"], [100, "a2"], [500, "a"]]}})
    } else {
        held()
    };
    let mut anims = json!({
        "姿势.候命.停住": clip(1000.0, true, away(), none()),
        "姿势.专注陪伴.进入": clip(400.0, false, fade_in(400.0), none()),
        FOCUS_STAY: clip(1000.0, true, held(), none()),
        FOCUS_EXIT: clip(400.0, false, fade_out(400.0), none()),
        "姿势.专注陪伴.取消退出": clip(325.0, false, fade_out(325.0), none()),
        FOCUS_FLIP: clip(600.0, false, flip_slots, sway(600.0)),
        FOCUS_SHIFT: clip(600.0, false, held(), sway(600.0)),
        "动作.专注完成": clip(600.0, false, fade_out(600.0), none()),
        "姿势.轻提裙边.进入": clip(300.0, false, away(), none()),
        "姿势.轻提裙边.停住": clip(1000.0, true, away(), none()),
        "姿势.轻提裙边.退出": clip(300.0, false, away(), none()),
        "姿势.被拎起.进入": clip(200.0, false, away(), none()),
        "姿势.被拎起.停住": clip(1000.0, true, away(), none()),
        "姿势.被拎起.退出": clip(200.0, false, away(), none()),
        "动作.点头": clip(500.0, false, away(), none())
    });
    if !clips {
        let m = anims.as_object_mut().unwrap();
        m.remove(FOCUS_FLIP);
        m.remove(FOCUS_SHIFT);
    }
    if ret {
        anims[FOCUS_RETURN] = clip(300.0, false, fade_in(300.0), none());
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}, {(pk::NAME): "道具", (pk::BONE): "根", (pk::ATTACHMENTS): null}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}, "a2": {(pk::IMAGE): "a2.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}, "道具": {"b": {(pk::IMAGE): "b.png", (pk::WIDTH): 4, (pk::HEIGHT): 4}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    let at = json!({(pk::BONE): "根", "x": 0, "y": 0});
    let mut set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {
            "专注翻页": {(pk::SEGMENT): FOCUS_FLIP, (pk::FROM_POSE): {"专注陪伴": FOCUS_FLIP}},
            "专注换重心": {(pk::SEGMENT): FOCUS_SHIFT, (pk::FROM_POSE): {"专注陪伴": FOCUS_SHIFT}},
            "专注完成": {(pk::SEGMENT): "动作.专注完成", (pk::FROM_POSE): {"专注陪伴": "动作.专注完成"}},
            // shell.json 里没声明（不是姿势内动作）：在专注里照「从姿势」播完回候命
            "点头": {(pk::SEGMENT): "动作.点头"}
        },
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): "姿势.候命.停住"},
            "专注陪伴": {(pk::POSE_ENTER): "姿势.专注陪伴.进入", (pk::POSE_STAY): FOCUS_STAY, (pk::POSE_EXIT): FOCUS_EXIT},
            "轻提裙边": {(pk::POSE_ENTER): "姿势.轻提裙边.进入", (pk::POSE_STAY): "姿势.轻提裙边.停住", (pk::POSE_EXIT): "姿势.轻提裙边.退出"},
            "被拎起": {(pk::POSE_ENTER): "姿势.被拎起.进入", (pk::POSE_STAY): "姿势.被拎起.停住", (pk::POSE_EXIT): "姿势.被拎起.退出"}
        },
        (pk::ANCHORS): {"光标握点": at},
        (pk::WALK): {}
    });
    if policy {
        let back = json!({(pk::POLICY): "播完原段", (pk::SEGMENT): "姿势.专注陪伴.取消退出"});
        set[pk::CANCEL_POLICY] = json!({FOCUS_STAY: back, FOCUS_FLIP: back, FOCUS_SHIFT: back});
        if ret {
            set[pk::CANCEL_POLICY][FOCUS_RETURN] = json!({(pk::POLICY): "原轨反向"});
        }
    }
    let enabled = json!({"actions": ["专注翻页", "专注换重心", "专注完成", "点头"], "poses": ["候命", "专注陪伴", "轻提裙边", "被拎起"], "interactions": ["牵光标"]});
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback: json!({}), local_time: Rc::new(|| (12, 0)) }).unwrap();
    let mut f = Focus { t, sh, seen: vec![], last: 0.0, drop: 0.0 };
    f.run(200.0);
    // 开始专注（Lua M.study 发 react study；这里用 pose 指到专注陪伴，不跟着外壳.json study 的回话姿势变，
    // 这组只测姿势内动作。shell.json 回话姿势本身见上面 study_shell 那几条和下面「专注到点」那几条）
    f.cmd("react", json!({"kind": "study", "pose": "专注陪伴"}));
    f.run(2000.0);
    assert_eq!(f.sh.snapshot()["state"], "study");
    assert_eq!(f.clip(), FOCUS_STAY, "没停进专注陪伴：{:?}", f.seen);
    assert!(f.prop() > 0.99, "专注停住时道具挂着");
    f.clear();
    f
}

struct Focus {
    t: Rc<Cell<f64>>,
    sh: Shell,
    /// 画过的段名（连着相同的记一次）
    seen: Vec<String>,
    /// 上一帧道具看得见多少
    last: f64,
    /// 道具一帧里最多掉了多少
    drop: f64,
}
impl Focus {
    fn cmd(&mut self, name: &str, arg: Value) -> Value {
        self.sh.command(name, &arg)
    }
    fn run(&mut self, ms: f64) {
        let to = self.t.get() + ms;
        while self.t.get() + 1000.0 / 60.0 <= to + 1e-9 {
            self.t.set(self.t.get() + 1000.0 / 60.0);
            self.sh.frame();
            for o in self.sh.drain() {
                if let ShellOut::Frame(f) = o {
                    if self.seen.last() != Some(&f.name) {
                        self.seen.push(f.name.clone());
                    }
                }
            }
            let v = self.prop();
            self.drop = self.drop.max(self.last - v);
            self.last = v;
        }
    }
    /// 道具看得见多少：附件在 × 透明
    fn prop(&self) -> f64 {
        let e = self.sh.cx.engine.borrow();
        let e = e.as_ref().unwrap();
        let pose = e.rt.frame(&e.player).unwrap();
        let s = &pose.slots[1];
        if s.attachment.is_some() { s.opacity } else { 0.0 }
    }
    fn clip(&self) -> String {
        self.sh.cx.engine.borrow().as_ref().unwrap().player.state.name.clone()
    }
    fn status(&mut self) -> Value {
        self.sh.interface_status().unwrap()
    }
    fn clear(&mut self) {
        self.seen.clear();
        self.drop = 0.0;
        self.last = self.prop();
    }
    fn pos(&self, clip: &str) -> Option<usize> {
        self.seen.iter().position(|c| c == clip)
    }
    /// 道具没有一帧收掉
    fn smooth(&self) {
        assert!(self.drop < 0.5, "道具一帧里掉了 {:.2}：{:?}", self.drop, self.seen);
    }
}
/// Lua 被叫时带的（natsume.lua：blendMs 80、speed 8、poseSpeed）
fn called() -> Value {
    json!({"blendMs": 80, "speed": 8, "poseSpeed": 2})
}

#[test]
fn pose_action_flip_weight_shift_in_focus_plays_out_back_to_focus_hold_no_standby_prop_no_flash() {
    for (kind, clip) in [("专注翻页", FOCUS_FLIP), ("专注换重心", FOCUS_SHIFT)] {
        let mut f = focus_shell(false, true);
        assert_eq!(f.cmd("gesture", json!({"kind": kind})), json!(true), "{}", f.status());
        assert_eq!(f.clip(), clip);
        f.run(1500.0);
        assert_eq!(f.seen, vec![clip.to_string(), FOCUS_STAY.into()], "{kind}：播完回专注停住，不经候命、不重进专注");
        f.smooth();
        assert_eq!(f.sh.snapshot()["state"], "study");
        let st = f.status();
        assert_eq!((st["poses"].clone(), st["actions"].clone()), (json!("专注陪伴"), Value::Null), "{st}");
        // 回到专注停住后还能再做
        assert_eq!(f.cmd("gesture", json!({"kind": kind})), json!(true), "{}", f.status());
    }
}

#[test]
fn pose_action_again_while_playing_rejected_not_queued_plays_out_as_usual() {
    let mut f = focus_shell(false, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
    f.run(100.0);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注换重心"})), json!(false), "排在后面的话，播完从带道具的末帧起播、接候命");
    assert_eq!(f.status()["lastReason"], "姿势内动作进行中");
    f.run(1500.0);
    assert_eq!(f.seen, vec![FOCUS_FLIP.to_string(), FOCUS_STAY.into()]);
    f.smooth();
}

#[test]
fn pose_action_clip_file_missing_from_pack_still_rejected_without_stall() {
    // shell.json 声明了、动作集也登记了 从姿势.专注陪伴，包里缺段文件：旧代码会排一个播不起来的段，停在「进行中」
    let mut f = focus_shell(false, true);
    {
        let mut e = f.sh.cx.engine.borrow_mut();
        let e = e.as_mut().unwrap();
        e.state.set[pk::ACTION]["专注换重心"][pk::FROM_POSE]["专注陪伴"] = json!("姿势.专注陪伴.缺");
        e.rt.catalog.set[pk::ACTION]["专注换重心"][pk::FROM_POSE]["专注陪伴"] = json!("姿势.专注陪伴.缺");
    }
    assert_eq!(f.cmd("gesture", json!({"kind": "专注换重心"})), json!(false), "{}", f.status());
    assert!(f.status()["lastReason"].as_str().is_some_and(|w| w.contains("缺段")), "{}", f.status());
    f.run(300.0);
    assert_eq!(f.clip(), FOCUS_STAY);
    assert_eq!(f.status()["actions"], Value::Null);
    // 不卡：别的姿势内动作照样能做
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true), "{}", f.status());
    f.run(1500.0);
    assert_eq!(f.clip(), FOCUS_STAY);
}

#[test]
fn pose_action_state_machine_leaves_focus_during_play_finishes_then_focus_exit_back_to_standby() {
    // 专注结束（Lua 发 react cancel，不带 called）时正在翻页：翻页照常播完，回到专注停住，再播专注退出回候命
    let mut f = focus_shell(false, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
    f.run(150.0);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(3000.0);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    assert_eq!(f.clip(), "姿势.候命.停住", "{:?}", f.seen);
    let (flip, exit) = (f.pos(FOCUS_FLIP), f.pos(FOCUS_EXIT));
    assert!(flip.is_some() && exit.is_some() && flip < exit, "翻页之后走专注退出：{:?}", f.seen);
    f.smooth();
}

#[test]
fn pose_action_called_cancel_continuation_registered_cancel_exit_then_listen() {
    // 翻页中、换重心中、专注停住时被叫（react listen 带 called → 倾听预算 listen_begin；react cancel 带 called → interrupt_called）
    for (kind, at, listen) in [
        (Some("专注翻页"), 200.0, true),
        (Some("专注换重心"), 450.0, true),
        (None, 300.0, true),
        (Some("专注翻页"), 200.0, false),
    ] {
        let mut f = focus_shell(true, true);
        if let Some(k) = kind {
            assert_eq!(f.cmd("gesture", json!({"kind": k})), json!(true));
        }
        f.run(at);
        let (cmd, target) = if listen {
            (json!({"kind": "listen", "called": called()}), "姿势.轻提裙边.停住")
        } else {
            (json!({"kind": "cancel", "called": called()}), "姿势.候命.停住")
        };
        f.cmd("react", cmd);
        f.run(3000.0);
        let case = format!("{kind:?} {at} listen={listen}");
        assert_eq!(f.clip(), target, "{case}：{:?}", f.seen);
        assert!(f.pos("内部.取消附退出").is_some(), "{case}：走登记的取消接续（取消退出段）：{:?}", f.seen);
        assert!(f.pos("内部.过渡余段").is_none(), "{case}：不走快路：{:?}", f.seen);
        if listen {
            assert!(f.pos("内部.取消附退出") < f.pos("姿势.轻提裙边.进入"), "{case}：先收道具再进倾听：{:?}", f.seen);
        }
        f.smooth();
    }
}

#[test]
fn pose_action_called_no_cancel_continuation_registered_joins_focus_exit_back_to_standby_no_stall() {
    for kind in ["专注翻页", "专注换重心"] {
        let mut f = focus_shell(false, true);
        assert_eq!(f.cmd("gesture", json!({"kind": kind})), json!(true));
        f.run(250.0);
        f.cmd("react", json!({"kind": "listen", "called": called()}));
        f.run(3000.0);
        assert_eq!(f.clip(), "姿势.轻提裙边.停住", "{kind}：{:?}", f.seen);
        assert_eq!(f.sh.snapshot()["state"], "listen");
        // 快路接到专注退出段上（内部.过渡 → 余段），不播完翻页
        assert!(f.pos("内部.过渡").is_some() && f.pos("内部.过渡") < f.pos("姿势.轻提裙边.进入"), "{kind}：{:?}", f.seen);
        assert_eq!(f.seen.iter().filter(|c| *c == FOCUS_STAY).count(), 0, "{kind}：不回专注停住：{:?}", f.seen);
        f.smooth();
    }
}

#[test]
fn pose_action_called_no_cancel_continuation_registered_cannot_join_exit_clip_plays_out_back_to_hold_then_focus_exit() {
    // 翻页中段的「身」和专注退出的哪一帧都对不上（快路接不上）：让翻页播完回专注停住，再播专注退出去倾听 / 候命；
    // 不按默认退回收（带道具的段对不上候命，会被拒成 unsupported）
    for listen in [true, false] {
        let mut f = focus_build(false, true, true, true);
        assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
        f.run(250.0);
        let (cmd, target, state) = if listen {
            (json!({"kind": "listen", "called": called()}), "姿势.轻提裙边.停住", "listen")
        } else {
            (json!({"kind": "cancel", "called": called()}), "姿势.候命.停住", "wait")
        };
        f.cmd("react", cmd);
        assert_ne!(f.status()["lastReason"], "unsupported", "{}", f.status());
        f.run(3000.0);
        assert_eq!(f.sh.snapshot()["state"], state);
        assert_eq!(f.clip(), target, "listen={listen}：{:?}", f.seen);
        let (flip, exit) = (f.pos(FOCUS_FLIP), f.pos(FOCUS_EXIT));
        assert!(flip.is_some() && flip < exit, "listen={listen}：翻页播完再走专注退出：{:?}", f.seen);
        assert!(!f.status()["lastReason"].as_str().is_some_and(|w| w.contains("取消需要") || w.contains("unsupported")), "{}", f.status());
        f.smooth();
    }
}

#[test]
fn pose_action_voice_starts_during_flip_not_called_cancel_continuation_registered_ends_by_registered_route() {
    // turn listen_start 不带 called（倾听预算照旧在 listen_prepare 里取消正在做的动作）：登记了取消接续的照登记的路收
    let mut f = focus_shell(true, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
    f.run(200.0);
    f.cmd("turn", json!({"event": "listen_start"}));
    f.run(3000.0);
    assert!(f.pos("内部.取消附退出").is_some(), "{:?}", f.seen);
    assert_eq!(f.clip(), "姿势.轻提裙边.停住", "{:?}", f.seen);
    f.smooth();
}

#[test]
fn pose_action_called_during_focus_hold_no_cancel_continuation_registered_still_fast_path() {
    // 守护：停住时的快路本来就接到专注退出上（Runtime::quick_lead_in 取姿势的退出段），不变
    let mut f = focus_shell(false, true);
    f.cmd("react", json!({"kind": "listen", "called": called()}));
    f.run(3000.0);
    assert_eq!(f.clip(), "姿势.轻提裙边.停住", "{:?}", f.seen);
    assert!(f.pos("内部.过渡").is_some(), "{:?}", f.seen);
    f.smooth();
}

#[test]
fn pose_action_pick_up_during_flip_cancel_continuation_registered_cancel_exit_then_pick_up() {
    let mut f = focus_shell(true, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
    f.run(200.0);
    assert_eq!(f.cmd("lead", json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2})), json!(true), "{}", f.status());
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.被拎起.停住", "{:?}", f.seen);
    assert_eq!(f.status()["override"], "lead");
    let (back, lift) = (f.pos("内部.取消附退出"), f.pos("姿势.被拎起.进入"));
    assert!(back.is_some() && lift.is_some() && back < lift, "{:?}", f.seen);
    f.smooth();
}

#[test]
fn pose_action_pick_up_during_flip_no_cancel_continuation_registered_fast_path_joins_focus_exit() {
    {
        let lead = json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2});
        let mut f = focus_shell(false, true);
        assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
        f.run(200.0);
        assert_eq!(f.cmd("lead", lead.clone()), json!(true), "{lead}：{}", f.status());
        f.run(2500.0);
        assert_eq!(f.clip(), "姿势.被拎起.停住", "{lead}：{:?}", f.seen);
        // 快路接到专注退出段上，不播完翻页
        assert!(f.pos("内部.过渡").is_some() && f.pos(FOCUS_STAY).is_none(), "{:?}", f.seen);
        f.smooth();
    }
}

#[test]
fn pose_action_release_during_cancel_exit_no_stall() {
    let mut f = focus_shell(true, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
    f.run(200.0);
    assert_eq!(f.cmd("lead", json!({"on": true, "blendMs": 80})), json!(true), "{}", f.status());
    f.run(50.0);
    assert_eq!(f.cmd("lead", json!({"on": false})), json!(true), "{}", f.status());
    f.cmd("land", json!({}));
    f.run(4000.0);
    let st = f.status();
    assert_eq!(st["override"], Value::Null, "{st} {:?}", f.seen);
    assert_eq!(st["playing"], json!(false), "{st} {:?}", f.seen);
    f.smooth();
}

#[test]
fn pose_action_focus_done_plays_out_from_pose_back_to_standby() {
    // 守护：专注完成不在「姿势内动作」里，照动作集 从姿势 从专注停住直接播，播完接候命（状态机还在 study，宿主随即按状态重进专注：
    // 候命那一帧被同一拍的专注进入盖掉，画出来是 专注完成 → 专注进入；真机上 Lua 到点先发专注完成、紧跟 react cancel 收掉 study，见末尾「专注到点_」那几条）
    let mut f = focus_shell(false, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注完成"})), json!(true), "{}", f.status());
    f.run(800.0);
    assert_eq!(f.seen.get(..2), Some(&["动作.专注完成".to_string(), "姿势.专注陪伴.进入".into()][..]), "不回专注停住：{:?}", f.seen);
    f.smooth();
}

#[test]
fn pose_action_shell_not_declared_flip_still_plays_out_then_standby() {
    // 守护：shell.json 没有「姿势内动作」时和现在一样（从姿势段播完接候命）
    let mut f = focus_shell(false, false);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true), "{}", f.status());
    f.run(800.0);
    assert_eq!(f.seen.get(..2), Some(&[FOCUS_FLIP.to_string(), "姿势.候命.停住".into()][..]), "{:?}", f.seen);
}

// ---------------- 验收预核对（PR #254 7a673f3c）补的用例：只有包里有专注陪伴和翻页、换重心段时才走得到

#[test]
fn pose_action_replaced_by_other_intent_same_name_clip_plays_out_as_normal_action_no_wrong_return_to_focus() {
    // 翻页被引擎 reset 或 interrupt（照登记的取消接续收）换掉，两条都直接发给引擎（外壳不转发 interrupt；#279 Mac 回报以后
    // world / place 在专注里不再 reset，见下面「专注里 world」那几条，这里改成直接发 reset，守的意思不变）；
    // 之后在候命里用普通路播同名段，播完不该当成姿势内动作接回专注（和外壳没声明时一样）
    for cmd in ["reset", "interrupt"] {
        let mut f = focus_shell(true, true);
        assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
        f.run(200.0);
        let ok = f.sh.cx.engine.borrow_mut().as_mut().unwrap().command(cmd, &Map::new());
        if cmd == "interrupt" {
            assert_eq!(ok, json!(true));
        }
        f.run(2000.0);
        assert_eq!(f.clip(), "姿势.候命.停住", "{cmd}：{:?}", f.seen);
        f.clear();
        assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true), "{cmd}：{}", f.status());
        f.run(1500.0);
        assert_eq!(f.seen, vec![FOCUS_FLIP.to_string(), "姿势.候命.停住".into()], "{cmd}：普通路播完照旧接候命，不重进专注");
    }
}

#[test]
fn pose_action_queued_during_play_back_to_hold_then_focus_exit_then_do_not_swallowed() {
    let mut f = focus_shell(false, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
    f.run(100.0);
    assert_eq!(f.cmd("gesture", json!({"kind": "点头"})), json!(true), "不在名单上的动作照旧排在后面：{}", f.status());
    f.run(3000.0);
    let (flip, exit, nod) = (f.pos(FOCUS_FLIP), f.pos(FOCUS_EXIT), f.pos("动作.点头"));
    assert!(flip.is_some() && flip < exit && exit < nod, "翻页 → 专注退出 → 点头：{:?}", f.seen);
    f.smooth();
}

#[test]
fn pose_action_pick_up_during_flip_cannot_end_lead_returns_no_no_override_no_stall() {
    // 没登记取消接续、快路也接不上（翻页中段的「身」对不上专注退出；或者没带快路）、默认退回又被拒：不设 lead 覆盖，回 lead no
    for (hand, lead) in [(true, json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2})), (false, json!({"on": true}))] {
        let mut f = focus_build(false, true, hand, true);
        assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
        f.run(200.0);
        assert_eq!(f.cmd("lead", lead.clone()), json!(false), "{lead}：{}", f.status());
        assert_eq!(f.status()["override"], Value::Null, "{lead}");
        f.run(1500.0);
        assert_eq!(f.clip(), FOCUS_STAY, "{lead}：翻页照常播完回专注停住：{:?}", f.seen);
        assert_eq!(f.status()["override"], Value::Null);
        f.smooth();
    }
}

#[test]
fn pose_action_called_cannot_join_exit_clip_listen_budget_includes_focus_exit() {
    // 翻页余 450 毫秒 + 专注退出 400 + 倾听进入 300 > 1 秒：翻页余段要加速；少算退出的话只有 750，按 1 倍速
    let mut f = focus_build(false, true, true, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true));
    f.run(150.0);
    f.cmd("react", json!({"kind": "listen", "called": called()}));
    f.run(20.0);
    assert_eq!(f.clip(), FOCUS_FLIP);
    let rate = f.sh.cx.engine.borrow().as_ref().unwrap().player.state.rate;
    assert!(rate > 1.05, "翻页余段倍速 {rate}");
    f.run(3000.0);
    assert_eq!(f.clip(), "姿势.轻提裙边.停住", "{:?}", f.seen);
}

#[test]
fn pose_action_all_listed_clips_missing_from_pack_called_pick_up_uses_original_fast_path() {
    // shell.json 声明了、取消接续也登记了，但翻页、换重心段都不在包里：这张表不起作用，专注停住时被叫、拎起照原来的快路
    for lead in [false, true] {
        let mut f = focus_build(true, true, false, false);
        if lead {
            assert_eq!(f.cmd("lead", json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2})), json!(true), "{}", f.status());
        } else {
            f.cmd("react", json!({"kind": "listen", "called": called()}));
        }
        f.run(3000.0);
        assert!(f.pos("内部.过渡").is_some(), "lead={lead}：{:?}", f.seen);
        assert!(f.pos("内部.取消附退出").is_none(), "lead={lead}：不走取消接续：{:?}", f.seen);
        let want = if lead { "姿势.被拎起.停住" } else { "姿势.轻提裙边.停住" };
        assert_eq!(f.clip(), want, "{:?}", f.seen);
    }
}

// ---------------------------------------------------------------- #236 切包 0.3.17：专注到点（Lua M.study(false, {done=true})）
// Lua 在 状态、目标 都是 study 时先发 gesture 专注完成、紧跟 react cancel（不带 called）。专注完成不在「姿势内动作」里，
// 引擎照动作集「从姿势」从专注停住直接播、播完接候命；react cancel 把状态机收回 wait，动作播着时状态变化不抢，
// 所以画出来是 专注完成 → 候命停住：不走专注退出、不重进专注、道具不一帧收掉。翻页中、进入中到点同样（动作排到那一段播完，从专注停住接）

/// 专注到点：Lua 发的那两条
fn focus_done(f: &mut Focus) {
    assert_eq!(f.cmd("gesture", json!({"kind": "专注完成"})), json!(true), "{}", f.status());
    f.cmd("react", json!({"kind": "cancel"}));
}
fn focus_done_ends_idle(f: &mut Focus, what: &str) {
    f.run(3000.0);
    assert_eq!(f.sh.snapshot()["state"], "wait", "{what}");
    assert_eq!(f.clip(), "姿势.候命.停住", "{what}：{:?}", f.seen);
    let done = f.pos("动作.专注完成");
    assert!(done.is_some(), "{what}：没播专注完成：{:?}", f.seen);
    assert_eq!(f.seen.last().map(String::as_str), Some("姿势.候命.停住"), "{what}：{:?}", f.seen);
    assert_eq!(f.seen[done.unwrap()..], ["动作.专注完成".to_string(), "姿势.候命.停住".into()], "{what}：专注完成后直接候命：{:?}", f.seen);
    assert!(f.pos(FOCUS_EXIT).is_none(), "{what}：不再播专注退出：{:?}", f.seen);
    f.smooth();
}

#[test]
fn focus_due_during_hold_focus_done_then_cancel_back_to_standby_no_reenter_focus() {
    let mut f = focus_shell(true, true);
    focus_done(&mut f);
    assert_eq!(f.clip(), "动作.专注完成", "从专注停住直接播（从姿势段）：{:?}", f.seen);
    focus_done_ends_idle(&mut f, "停住里");
    assert!(f.pos("姿势.专注陪伴.进入").is_none(), "不重进专注：{:?}", f.seen);
}

#[test]
fn focus_due_during_page_flip_flip_finishes_then_focus_done_from_hold_back_to_standby() {
    let mut f = focus_shell(true, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true), "{}", f.status());
    f.run(200.0);
    focus_done(&mut f);
    focus_done_ends_idle(&mut f, "翻页中");
    let (flip, done) = (f.pos(FOCUS_FLIP), f.pos("动作.专注完成"));
    assert!(flip.is_some() && flip < done, "翻页播完再专注完成：{:?}", f.seen);
    assert!(f.pos("姿势.专注陪伴.进入").is_none(), "不重进专注：{:?}", f.seen);
}

#[test]
fn focus_due_during_enter_enter_finishes_then_focus_done_from_companion_back_to_standby() {
    // 回到候命后由 react study（生产路径：不带 pose，回话姿势照外壳.json）重进，进入段还在播时到点
    let mut f = focus_shell(true, true);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.候命.停住", "{:?}", f.seen);
    f.cmd("react", json!({"kind": "study"}));
    let mut n = 0;
    while f.clip() != "姿势.专注陪伴.进入" && n < 120 {
        f.run(1000.0 / 60.0);
        n += 1;
    }
    assert_eq!(f.clip(), "姿势.专注陪伴.进入", "shell.json study 的回话姿势要是专注陪伴：{:?}", f.seen);
    f.clear();
    focus_done(&mut f);
    focus_done_ends_idle(&mut f, "进入中");
}

// ---------------------------------------------------------------- #280 美术 0.3.18：专注陪伴返场（不重翻沙漏）
// 0.3.17 专注中被叫、被点、被拎起后回到候命，0.4 秒后返场只能再播一遍「姿势.专注陪伴.进入」，进入段里右手翻沙漏：每打断一次重翻一次。
// 0.3.18 加了「姿势.专注陪伴.返场」（从候命直接拿起写字板和在漏的沙漏，进专注停住，不翻；取消原轨反向）。shell.json「返场段」声明它，
// 引擎（play/runtime.rs set_return_target / next_enter_clip，play/host.rs sync_return）：状态机一直要专注陪伴的这段时间里第一次进走进入段、
// 之后再进（被拎起放下、动作播完接回）走返场段；Lua 返场发的 react study 带 again（被叫 / 点她后回来、重载后接着专注）时第一次就走返场段。
// 包里没有返场段（0.3.17）时一律走进入段，同以前。
// 只经 Shell 的 command / frame / snapshot 驱动、不引用新符号。在旧头 228f3006 上（src、shell.json 都是旧的，测试换成这份）：
// 带「走返场段」的 5 条失败（旧外壳不认 again、shell.json 没有返场段，照旧播进入段），两条守护照过

#[test]
fn return_first_entry_without_again_uses_entry_clip() {
    // 守护：这一轮专注第一次进（Lua 发的 react study 不带 again）照旧播进入段（翻沙漏）
    let (t, mut sh) = study_shell_with(true, true);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "study"}));
    clips_to(&mut sh, &t, 200.0 + 1600.0 + 2000.0, &mut seen);
    assert_eq!(&seen[from..], &[FOCUS_ENTER.to_string(), FOCUS_STAY.into()], "{seen:?}");
}

#[test]
fn return_with_again_uses_return_clip_not_entry_clip() {
    let (t, mut sh) = study_shell_with(true, true);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "study", "again": true}));
    clips_to(&mut sh, &t, 200.0 + 1200.0 + 2000.0, &mut seen);
    assert_eq!(&seen[from..], &[FOCUS_RETURN.to_string(), FOCUS_STAY.into()], "{seen:?}");
    assert_eq!(sh.snapshot()["state"], "study");
    assert_eq!(sh.interface_status().unwrap()["poses"], "专注陪伴");
}

#[test]
fn return_after_back_to_standby_lua_reenters_with_again_uses_return_clip() {
    // 点她开聊天卡（Lua react cancel）、被叫回到候命后，Lua 0.4 秒后返场：react study 带 again
    let (t, mut sh) = study_shell_with(true, true);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    sh.command("react", &json!({"kind": "study"}));
    clips_to(&mut sh, &t, 5000.0, &mut seen);
    sh.command("react", &json!({"kind": "cancel"}));
    clips_to(&mut sh, &t, 5000.0 + 1200.0 + 2000.0, &mut seen);
    assert_eq!(sh.snapshot()["state"], "wait");
    let from = seen.len();
    sh.command("react", &json!({"kind": "study", "again": true}));
    clips_to(&mut sh, &t, 8200.0 + 1200.0 + 2000.0, &mut seen);
    assert_eq!(&seen[from..], &[FOCUS_RETURN.to_string(), FOCUS_STAY.into()], "{seen:?}");
}

#[test]
fn return_pack_without_return_clip_with_again_still_uses_entry_clip() {
    // 守护（退路）：0.3.17 的包没有返场段，shell.json 声明了也不起作用，带 again 照旧播进入段，不停在候命
    let (t, mut sh) = study_shell_with(true, false);
    let mut seen = vec![];
    clips_to(&mut sh, &t, 200.0, &mut seen);
    let from = seen.len();
    sh.command("react", &json!({"kind": "study", "again": true}));
    clips_to(&mut sh, &t, 200.0 + 1600.0 + 2000.0, &mut seen);
    assert_eq!(&seen[from..], &[FOCUS_ENTER.to_string(), FOCUS_STAY.into()], "{seen:?}");
    assert_eq!(sh.interface_status().unwrap()["poses"], "专注陪伴");
}

#[test]
fn return_from_pick_up_and_put_down_in_focus_hold_engine_resumes_focus_companion_via_return_clip() {
    // 拎起不改状态机（还在 study），落地后由引擎自己接回专注陪伴（Lua 不再发 react study）：这一下也不能重翻沙漏
    let mut f = focus_make(true, true, false, true, true);
    assert_eq!(f.cmd("lead", json!({"on": true, "blendMs": 80})), json!(true), "{}", f.status());
    f.run(1500.0);
    assert_eq!(f.clip(), "姿势.被拎起.停住", "{:?}", f.seen);
    assert_eq!(f.cmd("lead", json!({"on": false})), json!(true), "{}", f.status());
    f.cmd("land", json!({}));
    f.run(4000.0);
    assert_eq!(f.sh.snapshot()["state"], "study");
    assert_eq!(f.clip(), FOCUS_STAY, "{:?}", f.seen);
    assert!(f.pos(FOCUS_RETURN).is_some(), "落地后走返场段接回：{:?}", f.seen);
    assert!(f.pos(FOCUS_ENTER).is_none(), "不重播进入段（翻沙漏）：{:?}", f.seen);
}

#[test]
fn return_due_during_return_clip_return_finishes_then_focus_done_back_to_standby() {
    let mut f = focus_make(true, true, false, true, true);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.候命.停住", "{:?}", f.seen);
    f.cmd("react", json!({"kind": "study", "again": true}));
    let mut n = 0;
    while f.clip() != FOCUS_RETURN && n < 120 {
        f.run(1000.0 / 60.0);
        n += 1;
    }
    assert_eq!(f.clip(), FOCUS_RETURN, "带 again 要走返场段：{:?}", f.seen);
    assert!(f.pos(FOCUS_ENTER).is_none(), "{:?}", f.seen);
    f.clear();
    focus_done(&mut f);
    focus_done_ends_idle(&mut f, "返场中");
}

#[test]
fn return_called_during_return_clip_pulled_back_then_listen_no_focus_exit() {
    let mut f = focus_make(true, true, false, true, true);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(2000.0);
    f.cmd("react", json!({"kind": "study", "again": true}));
    let mut n = 0;
    while f.clip() != FOCUS_RETURN && n < 120 {
        f.run(1000.0 / 60.0);
        n += 1;
    }
    assert_eq!(f.clip(), FOCUS_RETURN, "带 again 要走返场段：{:?}", f.seen);
    f.run(100.0);
    f.clear();
    f.cmd("react", json!({"kind": "listen", "called": called()}));
    f.run(3000.0);
    assert_eq!(f.clip(), "姿势.轻提裙边.停住", "{:?}", f.seen);
    assert!(f.pos(FOCUS_EXIT).is_none(), "返场中被叫：照返场段的取消接续回去，不先播完返场再播专注退出：{:?}", f.seen);
    assert!(f.pos(FOCUS_STAY).is_none(), "{:?}", f.seen);
}

// ---------------------------------------------------------------- #279 Mac 回报（issuecomment-7319024312）：专注里引擎自己跳回候命再返场
// 专注计时有效、没有 cancel，原生画面从 姿势.专注陪伴.停住 直接变成 姿势.候命.停住（没有退出段），紧跟着再进专注（0.3.17 重翻沙漏，
// 0.3.18 走返场段）。外壳一直在 study。来源是 Lua 的 world：点一下她附近的窗口松手（watch/window.lua stopPush → N.pushed → tellWorld，
// 不管挤没挤动她）、改大小、换屏、上下卡片都发；引擎的 world / place 以前一律 reset = 不播退出直接切回候命停住，状态机还要专注陪伴，
// 下一次状态变化（眨眼、气泡、place_at 挪了位置）又从候命进一遍。
// 在 0acda197 上：下面带 world 的四条失败（world 之后画出候命停住或重进专注），两条「守护_」照过

/// 生产路径进专注（react study 不带 pose，回话姿势照外壳.json）并停稳；返回画过的段（从 react 起）
fn study_settled(sh: &mut Shell, t: &Rc<Cell<f64>>) -> Vec<String> {
    let mut seen = vec![];
    clips_to(sh, t, 200.0, &mut seen);
    seen.clear();
    sh.command("react", &json!({"kind": "study"}));
    clips_to(sh, t, t.get() + 1600.0 + 800.0, &mut seen);
    assert_eq!(seen, ["姿势.专注陪伴.进入".to_string(), "姿势.专注陪伴.停住".into()], "没停进专注陪伴");
    seen
}

#[test]
fn focus_hold_world_no_standby_no_reenter_focus_same_for_same_or_moved_position() {
    // Mac 缩短间隔那一轮：进专注停住 0.8 秒后出现候命停住，80 毫秒后再进。world 不带 x（tellWorld 位置没变时外壳不挪）和带 x 挪了位置各来一次
    for arg in [json!({"w": 1400}), json!({"w": 1400, "x": 300})] {
        let (t, mut sh) = study_shell(true);
        study_settled(&mut sh, &t);
        let mut seen = vec![];
        sh.command("world", &arg);
        // 等过眨眼（3–6 秒一次，外壳报快照 → 引擎按状态机摆姿势）
        clips_to(&mut sh, &t, t.get() + 8000.0, &mut seen);
        assert!(seen.iter().all(|c| c == "姿势.专注陪伴.停住"), "{arg}：world 之后只该一直专注停住：{seen:?}");
        assert_eq!(sh.snapshot()["state"], "study", "{arg}");
        assert_eq!(sh.interface_status().unwrap()["poses"], "专注陪伴", "{arg}");
    }
}

#[test]
fn focus_world_during_flip_and_enter_plays_out_back_to_focus_hold() {
    // 翻页中（姿势内动作）点了窗口：不被切回候命，翻页播完回专注停住，道具不闪
    let mut f = focus_shell(true, true);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true), "{}", f.status());
    f.run(200.0);
    f.cmd("world", json!({"w": 1400}));
    f.run(3000.0);
    assert_eq!(f.seen, vec![FOCUS_FLIP.to_string(), FOCUS_STAY.into()], "翻页中 world：{:?}", f.seen);
    f.smooth();
    // 进入中（回到候命后 Lua 返场，进入段还在播）：进入照常播完，不从头再进
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.候命.停住", "{:?}", f.seen);
    f.cmd("react", json!({"kind": "study"}));
    let mut n = 0;
    while f.clip() != "姿势.专注陪伴.进入" && n < 120 {
        f.run(1000.0 / 60.0);
        n += 1;
    }
    assert_eq!(f.clip(), "姿势.专注陪伴.进入", "{:?}", f.seen);
    f.clear();
    f.cmd("place", json!({}));
    f.run(3000.0);
    assert_eq!(f.seen, vec!["姿势.专注陪伴.进入".to_string(), FOCUS_STAY.into()], "进入中 place：{:?}", f.seen);
}

#[test]
fn focus_follows_reported_timeline_shorter_flip_interval_weight_shift_world_in_between_never_standby() {
    // 缩短间隔（Lua studyMove = {8, 10}）的那一轮：停住后 0.8 秒、翻页前、翻页后、换重心中各来一次 world（点窗口松手）
    let mut f = focus_shell(true, true);
    f.run(800.0);
    f.cmd("world", json!({"w": 1400}));
    f.run(7000.0);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注翻页"})), json!(true), "{}", f.status());
    f.run(1500.0);
    f.cmd("world", json!({"w": 1400, "x": 200}));
    f.run(8000.0);
    assert_eq!(f.cmd("gesture", json!({"kind": "专注换重心"})), json!(true), "{}", f.status());
    f.run(300.0);
    f.cmd("world", json!({"w": 1400}));
    f.run(3000.0);
    assert!(f.pos("姿势.候命.停住").is_none() && f.pos("姿势.专注陪伴.进入").is_none(), "不回候命、不重进专注：{:?}", f.seen);
    assert_eq!(f.seen, vec![FOCUS_STAY.to_string(), FOCUS_FLIP.into(), FOCUS_STAY.into(), FOCUS_SHIFT.into(), FOCUS_STAY.into()], "{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "study");
    f.smooth();
}

#[test]
fn guard_not_in_focus_world_still_resets_normal_action_cuts_back_to_standby_at_once() {
    let mut f = focus_shell(true, true);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.候命.停住", "{:?}", f.seen);
    assert_eq!(f.cmd("gesture", json!({"kind": "点头"})), json!(true), "{}", f.status());
    f.run(100.0);
    assert_ne!(f.clip(), "姿势.候命.停住", "点头还在播：{:?}", f.seen);
    f.cmd("world", json!({"w": 1400}));
    assert_eq!(f.clip(), "姿势.候命.停住", "候命里的动作照旧被 world 收掉：{:?}", f.seen);
}

#[test]
fn guard_pick_up_in_focus_world_while_held_ignored_back_to_focus_hold_after_put_down() {
    // 拎着（覆盖 lead）时 world 本来就不 reset（接口 4.3）；放下后照旧接回状态机要的专注陪伴
    let mut f = focus_shell(true, true);
    assert_eq!(f.cmd("lead", json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2})), json!(true), "{}", f.status());
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.被拎起.停住", "{:?}", f.seen);
    f.cmd("world", json!({"w": 1400, "x": 300}));
    assert_eq!(f.status()["override"], "lead");
    assert_eq!(f.cmd("lead", json!({"on": false})), json!(true), "{}", f.status());
    f.cmd("land", json!({}));
    f.run(4000.0);
    assert_eq!(f.status()["override"], Value::Null, "{:?}", f.seen);
    assert_eq!(f.clip(), FOCUS_STAY, "放下后回专注停住：{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "study");
}

#[test]
fn focus_called_returns_to_standby_then_comes_back_world_after_settling_does_nothing() {
    // 被叫（快路回候命、进倾听）→ 这一轮收掉回候命 → Lua 0.4 秒后返场 react study → 停稳后点窗口：还在专注停住
    let mut f = focus_shell(true, true);
    f.cmd("react", json!({"kind": "listen", "called": called()}));
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.轻提裙边.停住", "被叫进倾听：{:?}", f.seen);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(2000.0);
    assert_eq!(f.clip(), "姿势.候命.停住", "{:?}", f.seen);
    f.cmd("react", json!({"kind": "study"}));
    f.run(2000.0);
    assert_eq!(f.clip(), FOCUS_STAY, "返场回专注：{:?}", f.seen);
    f.clear();
    f.cmd("world", json!({"w": 1400}));
    f.run(8000.0);
    assert_eq!(f.seen, vec![FOCUS_STAY.to_string()], "{:?}", f.seen);
}

// ---------------------------------------------------------------- PRO-671 动作预览（段表 / 试段 / 停段）
// 真外壳.json、真启用.json / feedback-table.json，合成小包：候命、托腮（进入 / 停住 / 退出）、三个动作（点头、歪头登记在动作集，
// 未登记 没登记）、一对走路段。Lua 的 natsume.preview（设置页「动作预览」也走它）发的就是这几条指令。
fn preview_shell() -> (Rc<Cell<f64>>, Shell) {
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let anims = json!({
        "姿势.候命.停住": clip(1000.0, true),
        "动作.点头": clip(1200.0, false),
        "动作.歪头": clip(1500.0, false),
        "动作.未登记": clip(800.0, false),
        "姿势.托腮.进入": clip(900.0, false),
        "姿势.托腮.停住": clip(1000.0, true),
        "姿势.托腮.退出": clip(700.0, false),
        "走.右.循环": clip(600.0, true)
    });
    let set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {"点头": {(pk::SEGMENT): "动作.点头"}, "歪头": {(pk::SEGMENT): "动作.歪头"}},
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): "姿势.候命.停住"},
            "托腮": {(pk::POSE_ENTER): "姿势.托腮.进入", (pk::POSE_STAY): "姿势.托腮.停住", (pk::POSE_EXIT): "姿势.托腮.退出"}
        },
        (pk::WALK): {}
    });
    preview_shell_with(anims, set)
}
/// 同 preview_shell，包里的段（`动画`）和动作集换成给的
fn preview_shell_with(anims: Value, set: Value) -> (Rc<Cell<f64>>, Shell) {
    use crate::model::Model;
    use crate::pack::Pack;
    let real = |s: &str| serde_json::from_str::<Value>(s).unwrap();
    let cfg = ShellConfig::from_json(&real(include_str!("../../shell.json"))).unwrap();
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    let enabled = real(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json"));
    let feedback = real(include_str!("../../../../hammerspoon/plugins/natsume/feedback-table.json"));
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback, local_time: Rc::new(|| (12, 0)) }).unwrap();
    (t, sh)
}
/// 跑到 to：记下每一帧画的段名（连着相同的只记一次）和预览回报（state 名）
fn preview_to(sh: &mut Shell, t: &Rc<Cell<f64>>, to: f64, seen: &mut Vec<String>, said: &mut Vec<Value>) {
    let take = |sh: &mut Shell, seen: &mut Vec<String>, said: &mut Vec<Value>| {
        for o in sh.drain() {
            match o {
                ShellOut::Frame(f) if seen.last() != Some(&f.name) => seen.push(f.name.clone()),
                ShellOut::Msg(m) if m["type"] == "preview" || m["type"] == "clips" || m["type"] == "sit" => said.push(m),
                _ => {}
            }
        }
    };
    take(sh, seen, said);
    while t.get() + 1000.0 / 60.0 <= to + 1e-9 {
        t.set(t.get() + 1000.0 / 60.0);
        sh.frame();
        take(sh, seen, said);
    }
}
fn states(said: &[Value]) -> Vec<String> {
    said.iter().filter(|m| m["type"] == "preview").map(|m| m["state"].as_str().unwrap_or("").to_string()).collect()
}

#[test]
fn clip_table_every_pack_clip_present_in_pack_order_with_duration_and_action_set_use() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 100.0, &mut seen, &mut said);
    assert_eq!(sh.command("segmentTable", &json!({})), json!(8));
    preview_to(&mut sh, &t, 120.0, &mut seen, &mut said);
    let table = said.iter().find(|m| m["type"] == "clips").expect("要回报段表");
    let rows = table["segment"].as_array().unwrap();
    let names: Vec<&str> = rows.iter().map(|r| r["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["姿势.候命.停住", "动作.点头", "动作.歪头", "动作.未登记", "姿势.托腮.进入", "姿势.托腮.停住", "姿势.托腮.退出", "走.右.循环"]);
    let row = |n: &str| rows.iter().find(|r| r["name"] == n).unwrap().clone();
    assert_eq!(row("动作.点头"), json!({"name": "动作.点头", "ms": 1200.0, "loop": false, "actions": ["点头"], "poses": [], "walk": false}));
    assert_eq!(row("姿势.托腮.退出")["poses"], json!(["托腮"]));
    assert_eq!(row("姿势.托腮.停住")["loop"], json!(true));
    assert_eq!(row("动作.未登记"), json!({"name": "动作.未登记", "ms": 800.0, "loop": false, "actions": [], "poses": [], "walk": false}));
    assert_eq!(row("走.右.循环")["walk"], json!(true));
}

// 返场段（#280，0.3.18 的 姿势.专注陪伴.返场）不在动作集里，由外壳.json「返场段」声明，引擎再进专注陪伴时播它。
// 段表以前只从动作集的「动作」「姿势」找，返场段归不到专注陪伴，设置页把它标成「未接入」（PRO-671 协调 12-10 定：本卡修，挡合并）。
// 真外壳.json 声明了 专注陪伴 → 姿势.专注陪伴.返场。先红在这一步，下一个提交修
#[test]
fn clip_table_shell_declared_return_clip_grouped_under_its_pose_not_marked_unconnected() {
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let anims = json!({
        "姿势.候命.停住": clip(1000.0, true),
        "动作.点头": clip(1200.0, false),
        "姿势.托腮.进入": clip(900.0, false),
        "姿势.托腮.停住": clip(1000.0, true),
        "姿势.托腮.退出": clip(700.0, false),
        "姿势.专注陪伴.进入": clip(1500.0, false),
        "姿势.专注陪伴.停住": clip(1000.0, true),
        "姿势.专注陪伴.退出": clip(900.0, false),
        "姿势.专注陪伴.返场": clip(1200.0, false),
        "姿势.专注陪伴.取消退出": clip(400.0, false)
    });
    // 同 0.3.18 真动作集：专注陪伴只登记进入 / 停住 / 退出，返场段只在取消接续里有一条（原轨反向，不带段）
    let set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {"点头": {(pk::SEGMENT): "动作.点头"}},
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): "姿势.候命.停住"},
            "托腮": {(pk::POSE_ENTER): "姿势.托腮.进入", (pk::POSE_STAY): "姿势.托腮.停住", (pk::POSE_EXIT): "姿势.托腮.退出"},
            "专注陪伴": {(pk::POSE_ENTER): "姿势.专注陪伴.进入", (pk::POSE_STAY): "姿势.专注陪伴.停住", (pk::POSE_EXIT): "姿势.专注陪伴.退出"}
        },
        (pk::WALK): {},
        (pk::CANCEL_POLICY): {
            "姿势.专注陪伴.停住": {(pk::POLICY): "播完原段", (pk::SEGMENT): "姿势.专注陪伴.取消退出"},
            "姿势.专注陪伴.返场": {(pk::POLICY): "原轨反向"}
        }
    });
    let (t, mut sh) = preview_shell_with(anims, set);
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 100.0, &mut seen, &mut said);
    assert_eq!(sh.command("segmentTable", &json!({})), json!(10));
    preview_to(&mut sh, &t, 120.0, &mut seen, &mut said);
    let table = said.iter().find(|m| m["type"] == "clips").expect("要回报段表");
    let rows = table["segment"].as_array().unwrap();
    let row = |n: &str| rows.iter().find(|r| r["name"] == n).unwrap().clone();
    assert_eq!(row("姿势.专注陪伴.返场")["poses"], json!(["专注陪伴"]), "返场段归到专注陪伴：{rows:?}");
    // 守护：别的段照旧（取消退出经停住的取消接续归到专注陪伴）
    assert_eq!(row("姿势.专注陪伴.取消退出")["poses"], json!(["专注陪伴"]));
    assert_eq!(row("姿势.专注陪伴.进入")["poses"], json!(["专注陪伴"]));
    assert_eq!(row("姿势.候命.停住")["poses"], json!(["候命"]));
}

// 直转段（PRO-564，0.3.21 的 姿势.侧耳听.转等字）也不在动作集的「姿势」里，由外壳.json「姿势直转」声明（侧耳听 → 等字），
// 动作集里只在取消接续下当键登记了一条。段表归不到任何姿势，设置页把它标成「未接入」，和返场段是同一类（PRO-671 验收要点 1）。
// 归到它的从姿势和到姿势。先红在这一步，下一个提交修
#[test]
fn clip_table_shell_declared_pose_direct_clip_grouped_under_from_and_to_pose_not_marked_unconnected() {
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let anims = json!({
        "姿势.候命.停住": clip(1000.0, true),
        "动作.点头": clip(1200.0, false),
        "姿势.侧耳听.进入": clip(360.0, false),
        "姿势.侧耳听.停住": clip(3600.0, true),
        "姿势.侧耳听.退出": clip(480.0, false),
        "姿势.等字.进入": clip(480.0, false),
        "姿势.等字.停住": clip(3400.0, true),
        "姿势.等字.退出": clip(480.0, false),
        "姿势.侧耳听.转等字": clip(480.0, false)
    });
    // 同 0.3.21 真动作集：侧耳听、等字只登记进入 / 停住 / 退出，直转段只在取消接续里当键（取消时播等字的退出）
    let set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {"点头": {(pk::SEGMENT): "动作.点头"}},
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): "姿势.候命.停住"},
            "侧耳听": {(pk::POSE_ENTER): "姿势.侧耳听.进入", (pk::POSE_STAY): "姿势.侧耳听.停住", (pk::POSE_EXIT): "姿势.侧耳听.退出"},
            "等字": {(pk::POSE_ENTER): "姿势.等字.进入", (pk::POSE_STAY): "姿势.等字.停住", (pk::POSE_EXIT): "姿势.等字.退出"}
        },
        (pk::WALK): {},
        (pk::CANCEL_POLICY): {
            "姿势.侧耳听.停住": {(pk::POLICY): "播完原段", (pk::SEGMENT): "姿势.侧耳听.退出"},
            "姿势.等字.停住": {(pk::POLICY): "播完原段", (pk::SEGMENT): "姿势.等字.退出"},
            "姿势.侧耳听.转等字": {(pk::POLICY): "播完原段", (pk::SEGMENT): "姿势.等字.退出"}
        }
    });
    let (t, mut sh) = preview_shell_with(anims, set);
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 100.0, &mut seen, &mut said);
    assert_eq!(sh.command("segmentTable", &json!({})), json!(9));
    preview_to(&mut sh, &t, 120.0, &mut seen, &mut said);
    let table = said.iter().find(|m| m["type"] == "clips").expect("要回报段表");
    let rows = table["segment"].as_array().unwrap();
    let row = |n: &str| rows.iter().find(|r| r["name"] == n).unwrap().clone();
    assert_eq!(row("姿势.侧耳听.转等字")["poses"], json!(["侧耳听", "等字"]), "直转段归到侧耳听和等字：{rows:?}");
    assert_eq!(row("姿势.侧耳听.转等字")["actions"], json!([]));
    // 守护：别的段照旧
    assert_eq!(row("姿势.侧耳听.进入")["poses"], json!(["侧耳听"]));
    assert_eq!(row("姿势.等字.进入")["poses"], json!(["等字"]));
    assert_eq!(row("姿势.侧耳听.退出")["poses"], json!(["侧耳听"]));
    assert!(row("姿势.等字.退出")["poses"].as_array().unwrap().contains(&json!("等字")));
    assert_eq!(row("姿势.候命.停住")["poses"], json!(["候命"]));
}

#[test]
fn try_clip_slow_motion_plays_whole_pass_at_speed_back_to_standby_reports_start_and_done() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.点头", "speed": 0.5})), json!(true));
    preview_to(&mut sh, &t, 220.0, &mut seen, &mut said);
    let start = said.iter().find(|m| m["state"] == "start").expect("要回报开始").clone();
    assert_eq!(start, json!({"type": "preview", "state": "start", "name": "动作.点头", "ms": 1200.0, "speed": 0.5, "loop": false}));
    assert_eq!(sh.interface_status().unwrap()["override"], "preview");
    // 0.5 倍：1200 毫秒的段要播 2400 毫秒。2000 时还在播
    preview_to(&mut sh, &t, 200.0 + 2000.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start"], "{said:?}");
    preview_to(&mut sh, &t, 200.0 + 2600.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start", "done"], "{said:?}");
    assert_eq!(said.last().unwrap()["name"], "动作.点头");
    preview_to(&mut sh, &t, 4000.0, &mut seen, &mut said);
    assert_eq!(seen.iter().filter(|c| *c == "动作.点头").count(), 1, "{seen:?}");
    assert_eq!(seen.last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (Value::Null, json!("候命")), "{st}");
}

#[test]
fn try_clip_unregistered_clip_can_also_play() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.未登记"})), json!(true));
    preview_to(&mut sh, &t, 2000.0, &mut seen, &mut said);
    assert!(seen.iter().any(|c| c == "动作.未登记"), "{seen:?}");
    assert_eq!(states(&said), ["start", "done"]);
}

#[test]
fn try_clip_pose_entry_clip_finishes_plays_that_pose_exit_then_standby_no_jump() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    let from = seen.len();
    assert_eq!(sh.command("trySegment", &json!({"name": "姿势.托腮.进入"})), json!(true));
    preview_to(&mut sh, &t, 200.0 + 900.0 + 700.0 + 500.0, &mut seen, &mut said);
    assert_eq!(&seen[from..], ["姿势.托腮.进入", "姿势.托腮.退出", "姿势.候命.停住"], "{seen:?}");
}

#[test]
fn try_clip_started_in_pose_ends_that_pose_first_same_name_exit_clip_not_counted_done_early() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    assert_eq!(sh.command("tryPose", &json!({"name": "托腮"})), json!(true));
    preview_to(&mut sh, &t, 1500.0, &mut seen, &mut said);
    assert_eq!(sh.interface_status().unwrap()["poses"], "托腮");
    let from = seen.len();
    // 在托腮里预览托腮的退出：先收（播一遍退出），再播预览的那遍退出；第一遍播完不算预览播完
    assert_eq!(sh.command("trySegment", &json!({"name": "姿势.托腮.退出"})), json!(true));
    preview_to(&mut sh, &t, 1500.0 + 700.0 + 300.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start"], "先收的那遍退出播完不算：{said:?}");
    preview_to(&mut sh, &t, 1500.0 + 1400.0 + 500.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start", "done"], "{said:?}");
    assert_eq!(seen[from..].last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
    assert_eq!(sh.interface_status().unwrap()["override"], Value::Null, "试姿势的调试叠加也一起收了");
}

#[test]
fn try_clip_loop_plays_until_stopped_back_to_standby_at_once_after_stop() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.歪头", "loop": true, "speed": 0.25})), json!(true));
    preview_to(&mut sh, &t, 200.0 + 1500.0 * 4.0 * 2.5, &mut seen, &mut said);
    assert_eq!(states(&said), ["start"], "循环不报播完：{said:?}");
    assert_eq!(said[0]["loop"], json!(true));
    assert_eq!(sh.interface_status().unwrap()["override"], "preview");
    let from = seen.len();
    assert_eq!(sh.command("stopSegment", &json!({})), json!(true));
    preview_to(&mut sh, &t, t.get() + 300.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start", "stopped"], "{said:?}");
    assert_eq!(seen[from..].last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
    assert_eq!(sh.command("stopSegment", &json!({})), json!(false), "没在预览时停段什么都不做");
}

#[test]
fn try_clip_click_other_clip_during_play_switches_directly_only_new_clip_finishes() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    sh.command("trySegment", &json!({"name": "动作.点头"}));
    preview_to(&mut sh, &t, 800.0, &mut seen, &mut said);
    let from = seen.len();
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.歪头"})), json!(true));
    preview_to(&mut sh, &t, 800.0 + 1500.0 + 500.0, &mut seen, &mut said);
    assert_eq!(&seen[from..], ["动作.歪头", "姿势.候命.停住"], "换段不先回候命、不叠两段：{seen:?}");
    assert_eq!(states(&said), ["start", "start", "done"], "{said:?}");
    assert_eq!(said.last().unwrap()["name"], "动作.歪头");
}

// PRO-671 独立审查（MBPM1 c4495061）：上一条只测了从「动作.*」换段。正循环播一个姿势的停住段时换段，要先播这个姿势的退出
// （Runtime::leave）再播新的一段，不从托腮的停住一下跳到点头；先播的退出段播完不算预览播完
#[test]
fn try_clip_click_other_clip_during_looping_pose_hold_plays_that_pose_exit_then_switches_no_jump() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    assert_eq!(sh.command("trySegment", &json!({"name": "姿势.托腮.停住", "loop": true})), json!(true));
    preview_to(&mut sh, &t, 1200.0, &mut seen, &mut said);
    assert_eq!(seen.last().map(String::as_str), Some("姿势.托腮.停住"), "{seen:?}");
    let from = seen.len();
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.点头"})), json!(true));
    preview_to(&mut sh, &t, 1200.0 + 700.0 + 300.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start", "start"], "退出段播完不算预览播完：{said:?}");
    preview_to(&mut sh, &t, 1200.0 + 700.0 + 1200.0 + 500.0, &mut seen, &mut said);
    assert_eq!(&seen[from..], ["姿势.托腮.退出", "动作.点头", "姿势.候命.停住"], "{seen:?}");
    assert_eq!(states(&said), ["start", "start", "done"], "{said:?}");
    assert_eq!(said.last().unwrap()["name"], "动作.点头");
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (Value::Null, json!("候命")), "{st}");
}

#[test]
fn try_clip_state_machine_changes_and_actions_do_not_cut_in_during_preview_placing_position_does_not_reset() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    sh.command("trySegment", &json!({"name": "动作.歪头"}));
    preview_to(&mut sh, &t, 500.0, &mut seen, &mut said);
    let from = seen.len();
    sh.command("react", &json!({"kind": "success"}));
    assert_eq!(sh.command("gesture", &json!({"kind": "点头"})), json!(false), "日常小动作被挡");
    sh.command("world", &json!({}));
    sh.command("place", &json!({}));
    preview_to(&mut sh, &t, 200.0 + 1400.0, &mut seen, &mut said);
    assert!(seen[from..].iter().all(|c| c == "动作.歪头"), "预览那段没被换掉：{seen:?}");
    assert_eq!(states(&said), ["start"]);
    preview_to(&mut sh, &t, 3000.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start", "done"]);
}

#[test]
fn try_clip_missing_clip_or_bad_speed_not_done_and_reason_reported() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.没有"})), json!(false));
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.点头", "speed": 0})), json!(false));
    preview_to(&mut sh, &t, 300.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["no", "no"]);
    assert_eq!(said[0]["why"], "包里没有这一段：动作.没有");
    assert_eq!(said[1]["why"], "倍速必须为有限正数");
    assert_eq!(sh.interface_status().unwrap()["override"], Value::Null);
}

#[test]
fn try_clip_debug_try_pose_during_preview_ends_preview_first_then_does() {
    let (t, mut sh) = preview_shell();
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 200.0, &mut seen, &mut said);
    sh.command("trySegment", &json!({"name": "动作.歪头", "loop": true}));
    preview_to(&mut sh, &t, 600.0, &mut seen, &mut said);
    assert_eq!(sh.command("tryPose", &json!({"name": "托腮"})), json!(true));
    preview_to(&mut sh, &t, 2500.0, &mut seen, &mut said);
    assert_eq!(states(&said), ["start", "stopped"]);
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (json!("debug"), json!("托腮")), "{st}");
}

#[test]
fn try_clip_while_sitting_on_window_edge_stands_up_plays_clip_sits_back_sit_override_kept() {
    use crate::play::tests::{seat_model, seat_set};
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: seat_model(true), action_set: seat_set(), enabled: json!({
        "actions":["点头"], "poses":["坐窗口边沿"], "interactions":["扶边坐"]
    }), feedback: json!({}), local_time: Rc::new(|| (12, 0)) }).unwrap();
    sh.command("sit", &json!({"on":true}));
    sh.command("sitGo", &json!({}));
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 800.0, &mut seen, &mut said);
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (json!("sit"), json!("坐窗口边沿")), "{st}");
    let from = seen.len();
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.点头"})), json!(true));
    preview_to(&mut sh, &t, 800.0 + 300.0 + 500.0 + 300.0 + 400.0, &mut seen, &mut said);
    assert_eq!(&seen[from..], ["姿势.坐窗口边沿.退出", "动作.点头", "姿势.坐窗口边沿.进入", "姿势.坐窗口边沿.停住"], "{seen:?}");
    assert_eq!(states(&said), ["start", "done"]);
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (json!("sit"), json!("坐窗口边沿")), "坐着回坐着：{st}");
    assert!(!said.iter().any(|m| m["type"] == "sit" && m["state"] == "out"), "预览不让 Lua 以为她站起来了：{said:?}");
}

/// 扶边坐（不是拖上去的：natsume-roam 闲着时、hs 的 natsume.sitDown()）坐稳在窗口边上的外壳，坐稳时 800 毫秒
fn seated_shell() -> (Rc<Cell<f64>>, Shell, Vec<String>, Vec<Value>) {
    use crate::play::tests::{seat_model, seat_set};
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg(), Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: seat_model(true), action_set: seat_set(), enabled: json!({
        "actions":["点头"], "poses":["坐窗口边沿"], "interactions":["扶边坐"]
    }), feedback: json!({}), local_time: Rc::new(|| (12, 0)) }).unwrap();
    sh.command("sit", &json!({"on":true}));
    sh.command("sitGo", &json!({}));
    let (mut seen, mut said) = (vec![], vec![]);
    preview_to(&mut sh, &t, 800.0, &mut seen, &mut said);
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (json!("sit"), json!("坐窗口边沿")), "{st}");
    (t, sh, seen, said)
}

// PRO-671 黑盒第 10 项（MBPM1 c4495061）：扶边坐坐稳后从设置页点「点头」，她一下跳成站着、点完头一直站着，Lua 的 sitting() 仍为 true。
// 点设置页那一下鼠标松开，natsume-desktop/watch/window.lua 照例调 windowMoved(f, true) → tellWorld → world（不管窗口挪没挪）；
// world 只放过拖上去坐的 sit，扶边坐的坐姿被 reset 成候命，也不报 sit out。试段来的时候已经没在坐着，播完就回了候命
#[test]
fn try_clip_click_settings_page_while_edge_sitting_world_after_release_does_not_reset_sit_pose_sits_back_after() {
    let (t, mut sh, mut seen, mut said) = seated_shell();
    let from = seen.len();
    sh.command("world", &json!({"w": 700, "x": 300}));
    preview_to(&mut sh, &t, 900.0, &mut seen, &mut said);
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (json!("sit"), json!("坐窗口边沿")), "world 不复位扶边坐：{st} {seen:?}");
    assert_eq!(sh.command("trySegment", &json!({"name": "动作.点头"})), json!(true));
    preview_to(&mut sh, &t, 900.0 + 300.0 + 500.0 + 300.0 + 400.0, &mut seen, &mut said);
    assert_eq!(&seen[from..], ["姿势.坐窗口边沿.退出", "动作.点头", "姿势.坐窗口边沿.进入", "姿势.坐窗口边沿.停住"], "{seen:?}");
    assert_eq!(states(&said), ["start", "done"]);
    let st = sh.interface_status().unwrap();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (json!("sit"), json!("坐窗口边沿")), "坐着回坐着：{st}");
}

// 同一个洞不只在预览里：扶边坐时 Lua 的 syncWorld（改大小、换屏）先发 sit off 再发 world。world 把正在播的起身 reset 掉，
// 不报 sit out，Lua 的 sitState 一直留着（sitting() 一直为 true、再也坐不下）。起身要照常播完、报 sit out
#[test]
fn edge_sit_world_arrives_while_standing_up_stand_up_plays_out_and_reports_sit_out() {
    let (t, mut sh, mut seen, mut said) = seated_shell();
    assert_eq!(sh.command("sit", &json!({"on": false})), json!(true));
    sh.command("world", &json!({"w": 700, "x": 300}));
    let from = seen.len();
    preview_to(&mut sh, &t, 800.0 + 300.0 + 300.0, &mut seen, &mut said);
    assert_eq!(&seen[from..], ["姿势.坐窗口边沿.退出", "姿势.候命.停住"], "{seen:?}");
    assert!(said.iter().any(|m| m["type"] == "sit" && m["state"] == "out"), "要报 sit out，Lua 才收 sitState：{said:?}");
    assert_eq!(sh.interface_status().unwrap()["override"], Value::Null);
}

// ---------------------------------------------------------------- PRO-564 美术 0.3.21：语音侧耳听、松手等字（shell.json「语音姿势」「姿势直转」）
// 真外壳.json、真 enabled.json，合成小包（段名和时长照 0.3.21：侧耳听 进入 360 / 停住 3600 / 退出 480，等字 进入 480 / 停住 3400 / 退出 480，直转 480）。
// 按住说话、麦克风真开始收音时 Lua 发 turn listen_start 带 ear：状态仍是 listen，摆侧耳听（不是轻提裙边）；
// 同一轮松手的 listen_end 状态仍是 think，摆等字，从侧耳听停住直转（姿势.侧耳听.转等字）、不经候命。
// 叫夏目、启动器呼出（react listen、turn listen_start 不带 ear）照旧轻提裙边；包里没有这两个姿势（0.3.20 及以前）照旧轻提裙边；
// 没有直转段时先播侧耳听退出、再播等字进入。取消、识别失败走各自姿势的退出回候命
const EAR_ENTER: &str = "姿势.侧耳听.进入";
const EAR_STAY: &str = "姿势.侧耳听.停住";
const EAR_EXIT: &str = "姿势.侧耳听.退出";
const EAR_LINK: &str = "姿势.侧耳听.转等字";
const TEXT_ENTER: &str = "姿势.等字.进入";
const TEXT_STAY: &str = "姿势.等字.停住";
const TEXT_EXIT: &str = "姿势.等字.退出";

/// ear_poses：包里有 0.3.21 的侧耳听、等字（姿势进入 / 停住 / 退出）；link：还有直转段；declared：shell.json 留着「语音姿势」「姿势直转」
fn voice_shell(ear_poses: bool, link: bool, declared: bool) -> (Rc<Cell<f64>>, Shell) {
    use crate::model::Model;
    use crate::pack::Pack;
    let real = |s: &str| serde_json::from_str::<Value>(s).unwrap();
    let mut raw = real(include_str!("../../shell.json"));
    if !declared {
        raw.as_object_mut().unwrap().remove("voicePose");
        raw.as_object_mut().unwrap().remove("poseDirect");
    }
    let cfg = ShellConfig::from_json(&raw).unwrap();
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let mut anims = json!({
        "姿势.候命.停住": clip(1000.0, true),
        "姿势.轻提裙边.进入": clip(300.0, false),
        "姿势.轻提裙边.停住": clip(1000.0, true),
        "姿势.轻提裙边.退出": clip(300.0, false)
    });
    let mut poses = json!({
        "候命": {"停住": "姿势.候命.停住"},
        "轻提裙边": {"进入": "姿势.轻提裙边.进入", "停住": "姿势.轻提裙边.停住", "退出": "姿势.轻提裙边.退出"}
    });
    if ear_poses {
        for (name, enter, stay, exit) in [("侧耳听", (EAR_ENTER, 360.0), (EAR_STAY, 3600.0), (EAR_EXIT, 480.0)), ("等字", (TEXT_ENTER, 480.0), (TEXT_STAY, 3400.0), (TEXT_EXIT, 480.0))] {
            anims[enter.0] = clip(enter.1, false);
            anims[stay.0] = clip(stay.1, true);
            anims[exit.0] = clip(exit.1, false);
            poses[name] = json!({"进入": enter.0, "停住": stay.0, "退出": exit.0});
        }
    }
    if link {
        anims[EAR_LINK] = clip(480.0, false);
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    let set = json!({(pk::FORMAT): "夏目动作集/1", (pk::ACTION): {}, (pk::POSE): poses, (pk::WALK): {}});
    let enabled = real(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json"));
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback: json!({}), local_time: Rc::new(|| (12, 0)) }).unwrap();
    (t, sh)
}

/// 再往后跑 `ms` 毫秒，返回这段时间画过的段名（连着相同的记一次）
fn voice_run(sh: &mut Shell, t: &Rc<Cell<f64>>, ms: f64) -> Vec<String> {
    let mut seen = vec![];
    clips_to(sh, t, t.get() + ms, &mut seen);
    seen
}
fn voice_turn(sh: &mut Shell, event: &str, ear: bool) {
    let turn = sh.snapshot()["sessionTurn"].clone();
    let payload = if event == "listen_start" && ear { json!({"ear": true}) } else { json!({"turnId": turn}) };
    sh.command("turn", &json!({"event": event, "payload": payload}));
}

#[test]
fn voice_mic_starts_capturing_with_ear_poses_listen_aside_not_lift_skirt() {
    let (t, mut sh) = voice_shell(true, true, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", true);
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert!(seen.contains(&EAR_ENTER.to_string()) && seen.contains(&EAR_STAY.to_string()), "{seen:?}");
    assert!(!seen.iter().any(|c| c.contains("轻提裙边")), "不该摆轻提裙边：{seen:?}");
    assert_eq!(sh.snapshot()["state"], "listen", "状态仍是 listen，Lua 那边认状态名");
    assert_eq!(sh.interface_status().unwrap()["poses"], "侧耳听");
}

#[test]
fn voice_without_ear_calling_natsume_and_launcher_summon_still_lift_skirt_lightly() {
    for how in ["turn", "react"] {
        let (t, mut sh) = voice_shell(true, true, true);
        voice_run(&mut sh, &t, 200.0);
        if how == "turn" {
            voice_turn(&mut sh, "listen_start", false);
        } else {
            sh.command("react", &json!({"kind": "listen", "quiet": true}));
        }
        let seen = voice_run(&mut sh, &t, 3000.0);
        assert!(seen.contains(&"姿势.轻提裙边.停住".to_string()), "{how}：{seen:?}");
        assert!(!seen.iter().any(|c| c.contains("侧耳听")), "{how}：没带 ear 不侧耳听：{seen:?}");
    }
}

#[test]
fn voice_release_from_listen_aside_direct_to_wait_text_not_via_standby_state_is_think() {
    let (t, mut sh) = voice_shell(true, true, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", true);
    voice_run(&mut sh, &t, 3000.0);
    voice_turn(&mut sh, "listen_end", true);
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert_eq!(sh.snapshot()["state"], "think", "{seen:?}");
    let at = |c: &str| seen.iter().position(|x| x == c);
    assert!(at(EAR_LINK).is_some() && at(TEXT_STAY) > at(EAR_LINK), "先直转再停在等字：{seen:?}");
    for c in [EAR_EXIT, TEXT_ENTER, "姿势.候命.停住"] {
        assert!(at(c).is_none(), "直转不播 {c}：{seen:?}");
    }
    assert_eq!(sh.interface_status().unwrap()["poses"], "等字");
}

#[test]
fn voice_release_pack_without_direct_clip_exits_listen_aside_then_enters_wait_text() {
    let (t, mut sh) = voice_shell(true, false, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", true);
    voice_run(&mut sh, &t, 3000.0);
    voice_turn(&mut sh, "listen_end", true);
    let seen = voice_run(&mut sh, &t, 3000.0);
    let at = |c: &str| seen.iter().position(|x| x == c);
    assert!(at(EAR_EXIT).is_some() && at(TEXT_ENTER) > at(EAR_EXIT) && at(TEXT_STAY) > at(TEXT_ENTER), "{seen:?}");
}

#[test]
fn voice_cancel_listen_aside_and_wait_text_each_exit_back_to_standby() {
    // 侧耳听时取消（权限没开、录音断了）
    let (t, mut sh) = voice_shell(true, true, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", true);
    voice_run(&mut sh, &t, 3000.0);
    sh.command("react", &json!({"kind": "cancel"}));
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert!(seen.contains(&EAR_EXIT.to_string()), "{seen:?}");
    assert_eq!(seen.last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
    // 等字时取消（转写失败、交给聊天卡）
    let (t, mut sh) = voice_shell(true, true, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", true);
    voice_run(&mut sh, &t, 3000.0);
    voice_turn(&mut sh, "listen_end", true);
    voice_run(&mut sh, &t, 3000.0);
    sh.command("react", &json!({"kind": "cancel"}));
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert!(seen.contains(&TEXT_EXIT.to_string()), "{seen:?}");
    assert_eq!(seen.last().map(String::as_str), Some("姿势.候命.停住"), "{seen:?}");
}

#[test]
fn voice_ear_applies_to_this_round_only_next_round_without_ear_does_not_listen_aside() {
    let (t, mut sh) = voice_shell(true, true, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", true);
    voice_run(&mut sh, &t, 3000.0);
    voice_turn(&mut sh, "listen_end", true);
    voice_run(&mut sh, &t, 3000.0);
    sh.command("react", &json!({"kind": "cancel"}));
    voice_run(&mut sh, &t, 3000.0);
    voice_turn(&mut sh, "listen_start", false);
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert!(seen.contains(&"姿势.轻提裙边.停住".to_string()) && !seen.iter().any(|c| c.contains("侧耳听")), "{seen:?}");
    // 没带 ear 的这一轮松手也不摆等字
    voice_turn(&mut sh, "listen_end", true);
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert!(!seen.iter().any(|c| c.contains("等字")), "{seen:?}");
}

#[test]
fn voice_pack_without_listen_aside_wait_text_still_lifts_skirt_lightly_no_stall() {
    // 守护（退路）：0.3.20 及以前的包没有这两个姿势，shell.json 声明了也不起作用
    let (t, mut sh) = voice_shell(false, false, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", true);
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert!(seen.contains(&"姿势.轻提裙边.停住".to_string()), "{seen:?}");
    voice_turn(&mut sh, "listen_end", true);
    let seen = voice_run(&mut sh, &t, 3000.0);
    assert_eq!(sh.snapshot()["state"], "think", "{seen:?}");
}

#[test]
fn voice_mic_on_during_reading_called_fast_path_pulls_back_then_enters_listen_aside() {
    // 朗读中（speak，轻提裙边）用户主动开麦：listen_start 带 ear 和 called，从当前姿势转过来听，不先停在轻提裙边
    let (t, mut sh) = voice_shell(true, true, true);
    voice_run(&mut sh, &t, 200.0);
    voice_turn(&mut sh, "listen_start", false);
    voice_run(&mut sh, &t, 2000.0);
    voice_turn(&mut sh, "listen_end", false);
    voice_turn(&mut sh, "reply_ready", false);
    // 说话那一句念完状态机会自己回候命：只跑到她刚开口
    let said = voice_run(&mut sh, &t, 400.0);
    assert_eq!(sh.snapshot()["state"], "speak", "{said:?}");
    sh.command("turn", &json!({"event": "listen_start", "payload": {"ear": true}, "called": called()}));
    let seen = voice_run(&mut sh, &t, 4000.0);
    assert!(seen.contains(&EAR_STAY.to_string()), "{seen:?}");
    assert!(!seen.contains(&"姿势.轻提裙边.进入".to_string()), "不再进一遍轻提裙边：{seen:?}");
    assert_eq!(sh.snapshot()["state"], "listen");
}

// ---------------------------------------------------------------- PRO-565 持续姿势（反馈表「持续姿势」，美术 0.3.22 拿纸）
// shell.json（姿势内动作表在这里被测试改成「拿纸 → 复制成功、粘贴成功」，不依赖仓库里那份）+ 合成小包：一根骨，两个槽「身」「道具」。
// 拿纸的进入 / 停住 / 退出 / 取消退出、复制 / 粘贴 / 保存的「从拿纸」段都带道具（候命里没有），段长照 0.3.22 真包
// （进入 800、停住 2600、退出 800、取消退出 300、复制 940、粘贴 880、保存 1200）。复制成功 / 粘贴成功 / 保存完成 的原动作在包里、画的是另一个段名。
// 反馈表：三条同组「纸张」、都写 持续姿势 = 拿纸。只经 Shell 的 command / frame / snapshot 驱动，字面时间，不引用新符号：
// 只切包、引擎没改的头上这些用例编得过、断言失败（复制后画的是原动作，没有拿纸）
const PAPER_ENTER: &str = "姿势.拿纸.进入";
const PAPER_STAY: &str = "姿势.拿纸.停住";
const PAPER_EXIT: &str = "姿势.拿纸.退出";
const PAPER_CANCEL: &str = "姿势.拿纸.取消退出";
const PAPER_COPY: &str = "动作.复制成功.从拿纸";
const PAPER_PASTE: &str = "动作.粘贴成功.从拿纸";
const PAPER_SAVE: &str = "动作.保存完成.从拿纸";
const IDLE_STAY: &str = "姿势.候命.停住";

/// has：包里有拿纸姿势和三个「从拿纸」段、动作集登记了（false：只有原动作，同 0.3.21 的包）；
/// enabled：启用名单里有拿纸
fn paper_shell(has: bool, enabled: bool) -> Focus {
    use crate::model::Model;
    use crate::pack::Pack;
    let mut raw = serde_json::from_str::<Value>(include_str!("../../shell.json")).unwrap();
    raw["poseActions"]["拿纸"] = json!(["复制成功", "粘贴成功"]);
    let cfg = ShellConfig::from_json(&raw).unwrap();
    let held = || json!({"道具": {"附件": [[0, "b"]], "透明": [[0, 1]]}});
    let away = || json!({"道具": {"附件": [[0, null]], "透明": [[0, 0]]}});
    let fade_out = |ms: f64| json!({"道具": {"附件": [[0, "b"], [ms, null]], "透明": [[0, 1], [ms, 0]]}});
    let fade_in = |ms: f64| json!({"道具": {"附件": [[0, "b"]], "透明": [[0, 0], [ms, 1]]}});
    let in_out = |ms: f64| json!({"道具": {"附件": [[0, "b"], [ms, null]], "透明": [[0, 0], [300, 1], [ms - 300.0, 1], [ms, 0]]}});
    let clip = |ms: f64, looped: bool, slots: Value| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped, (pk::SLOTS): slots, (pk::BONE): {}});
    let mut anims = json!({
        IDLE_STAY: clip(1000.0, true, away()),
        "动作.复制成功": clip(3050.0, false, in_out(3050.0)),
        "动作.粘贴成功": clip(3400.0, false, in_out(3400.0)),
        "动作.保存完成": clip(3750.0, false, in_out(3750.0)),
        "姿势.轻提裙边.进入": clip(300.0, false, away()),
        "姿势.轻提裙边.停住": clip(1000.0, true, away()),
        "姿势.轻提裙边.退出": clip(300.0, false, away()),
        "姿势.被拎起.进入": clip(200.0, false, away()),
        "姿势.被拎起.停住": clip(1000.0, true, away()),
        "姿势.被拎起.退出": clip(200.0, false, away())
    });
    if has {
        anims[PAPER_ENTER] = clip(800.0, false, fade_in(800.0));
        anims[PAPER_STAY] = clip(2600.0, true, held());
        anims[PAPER_EXIT] = clip(800.0, false, fade_out(800.0));
        anims[PAPER_CANCEL] = clip(300.0, false, fade_out(300.0));
        anims[PAPER_COPY] = clip(940.0, false, held());
        anims[PAPER_PASTE] = clip(880.0, false, held());
        anims[PAPER_SAVE] = clip(1200.0, false, fade_out(1200.0));
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}, {(pk::NAME): "道具", (pk::BONE): "根", (pk::ATTACHMENTS): null}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}, "道具": {"b": {(pk::IMAGE): "b.png", (pk::WIDTH): 4, (pk::HEIGHT): 4}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    let at = json!({(pk::BONE): "根", "x": 0, "y": 0});
    let act = |n: &str| {
        let mut a = json!({(pk::SEGMENT): format!("动作.{n}")});
        if has {
            a[pk::FROM_POSE] = json!({"拿纸": format!("动作.{n}.从拿纸")});
        }
        a
    };
    let mut set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {"复制成功": act("复制成功"), "粘贴成功": act("粘贴成功"), "保存完成": act("保存完成")},
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): IDLE_STAY},
            "轻提裙边": {(pk::POSE_ENTER): "姿势.轻提裙边.进入", (pk::POSE_STAY): "姿势.轻提裙边.停住", (pk::POSE_EXIT): "姿势.轻提裙边.退出"},
            "被拎起": {(pk::POSE_ENTER): "姿势.被拎起.进入", (pk::POSE_STAY): "姿势.被拎起.停住", (pk::POSE_EXIT): "姿势.被拎起.退出"}
        },
        (pk::ANCHORS): {"光标握点": at},
        (pk::WALK): {}
    });
    if has {
        set[pk::POSE]["拿纸"] = json!({(pk::POSE_ENTER): PAPER_ENTER, (pk::POSE_STAY): PAPER_STAY, (pk::POSE_EXIT): PAPER_EXIT});
        let back = json!({(pk::POLICY): "播完原段", (pk::SEGMENT): PAPER_CANCEL});
        set[pk::CANCEL_POLICY] = json!({PAPER_STAY: back, PAPER_COPY: back, PAPER_PASTE: back});
    }
    let mut poses = vec!["候命", "轻提裙边", "被拎起"];
    if enabled {
        poses.push("拿纸");
    }
    let enabled = json!({"actions": ["复制成功", "粘贴成功", "保存完成"], "poses": poses, "interactions": ["牵光标"]});
    let row = |n: &str, key: &str| json!({"actions": [n], "continuationGroup": "纸张", "sustainedPose": "拿纸", "trigger": {"feedback": key}});
    let feedback = json!({"feedback": {"复制成功": row("复制成功", "copied"), "粘贴成功": row("粘贴成功", "pasted"), "保存完成": row("保存完成", "saved")}});
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback, local_time: Rc::new(|| (12, 0)) }).unwrap();
    let mut f = Focus { t, sh, seen: vec![], last: 0.0, drop: 0.0 };
    f.run(200.0);
    assert_eq!(f.clip(), IDLE_STAY, "没停在候命：{:?}", f.seen);
    f.clear();
    f
}
impl Focus {
    fn feedback(&mut self, key: &str) -> Value {
        self.cmd("feedback", json!({"name": key}))
    }
    fn count(&self, clip: &str) -> usize {
        self.seen.iter().filter(|c| *c == clip).count()
    }
}

#[test]
fn hold_pose_copy_paste_save_in_a_row_takes_paper_once_no_exit_in_between_back_to_standby_after_save() {
    let mut f = paper_shell(true, true);
    assert_eq!(f.feedback("copied"), json!(true), "{}", f.status());
    f.run(300.0);
    assert_eq!(f.feedback("pasted"), json!(true), "{}", f.status());
    f.run(300.0);
    assert_eq!(f.feedback("saved"), json!(true), "{}", f.status());
    f.run(9000.0);
    assert_eq!(f.seen.first(), Some(&PAPER_ENTER.to_string()), "先拿起纸：{:?}", f.seen);
    assert_eq!(f.count(PAPER_ENTER), 1, "只进一次：{:?}", f.seen);
    let (copy, paste, save) = (f.pos(PAPER_COPY), f.pos(PAPER_PASTE), f.pos(PAPER_SAVE));
    assert!(copy.is_some() && copy < paste && paste < save, "复制 → 粘贴 → 保存：{:?}", f.seen);
    assert!(f.pos(PAPER_EXIT).is_none() && f.pos(PAPER_CANCEL).is_none(), "中间不退出、不走取消：{:?}", f.seen);
    for original in ["动作.复制成功", "动作.粘贴成功", "动作.保存完成"] {
        assert!(f.pos(original).is_none(), "{original} 是原动作，不该播：{:?}", f.seen);
    }
    assert_eq!(f.seen.last(), Some(&IDLE_STAY.to_string()), "保存后回候命：{:?}", f.seen);
    assert_eq!(f.clip(), IDLE_STAY);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    f.smooth();
}

#[test]
fn hold_pose_single_copy_after_hold_time_limit_puts_paper_down_back_to_standby() {
    let mut f = paper_shell(true, true);
    assert_eq!(f.feedback("copied"), json!(true), "{}", f.status());
    // 进入 800 + 复制 940 = 1740；之后停住，没有后续
    f.run(1740.0 + 1500.0);
    assert_eq!(f.clip(), PAPER_STAY, "还在拿纸：{:?}", f.seen);
    assert!(f.pos(PAPER_EXIT).is_none(), "没到时限不退出：{:?}", f.seen);
    // 停住满 2600 毫秒（约 4340）开始退出、退出 800 毫秒
    f.run(1500.0);
    assert_eq!(f.clip(), PAPER_EXIT, "到时限放下纸：{:?}", f.seen);
    f.run(1500.0);
    assert_eq!(f.clip(), IDLE_STAY, "{:?}", f.seen);
    assert_eq!(f.seen, vec![PAPER_ENTER, PAPER_COPY, PAPER_STAY, PAPER_EXIT, IDLE_STAY], "{:?}", f.seen);
    // 回候命以后不会自己再拿起
    f.run(4000.0);
    assert_eq!(f.count(PAPER_ENTER), 1, "{:?}", f.seen);
    assert_eq!(f.clip(), IDLE_STAY);
    f.smooth();
}

#[test]
fn hold_pose_paste_alone_also_takes_paper_first_then_holds() {
    let mut f = paper_shell(true, true);
    assert_eq!(f.feedback("pasted"), json!(true), "{}", f.status());
    f.run(800.0 + 880.0 + 500.0);
    assert_eq!(f.clip(), PAPER_STAY, "{:?}", f.seen);
    assert!(f.pos(PAPER_ENTER) < f.pos(PAPER_PASTE), "{:?}", f.seen);
}

#[test]
fn hold_pose_save_alone_plays_original_action_no_take_paper_first() {
    // 保存没登记给拿纸：站着闲着时单独一次保存走原来的动作（从候命起手）
    let mut f = paper_shell(true, true);
    assert_eq!(f.feedback("saved"), json!(true), "{}", f.status());
    f.run(4500.0);
    assert_eq!(f.seen, vec!["动作.保存完成", IDLE_STAY], "{:?}", f.seen);
}

#[test]
fn hold_pose_state_push_during_paper_hold_does_not_exit() {
    // 状态机要的还是候命：眨眼、气泡这类推送不能把她从拿纸里退出来（拿纸不是状态机要的姿势）
    let mut f = paper_shell(true, true);
    assert_eq!(f.feedback("copied"), json!(true), "{}", f.status());
    f.run(1740.0 + 300.0);
    assert_eq!(f.clip(), PAPER_STAY, "{:?}", f.seen);
    let snap = crate::play::host::Snapshot { state: Some("wait".into()), stage: Some("稳态".into()), expression: Some("smile".into()), ..Default::default() };
    f.sh.cx.engine.borrow_mut().as_mut().unwrap().state_change(&snap);
    f.run(300.0);
    assert_eq!(f.clip(), PAPER_STAY, "状态推送把她退出来了：{:?}", f.seen);
    assert!(f.pos(PAPER_EXIT).is_none(), "{:?}", f.seen);
}

#[test]
fn hold_pose_called_during_paper_hold_and_copy_cancel_exit_then_listen() {
    // 停住时被叫、复制播着时被叫：都照动作集「取消接续」登记的路（拿纸取消退出），先收纸再进倾听，不走拿纸退出、不重新拿纸
    for at in [1740.0 + 300.0, 800.0 + 300.0] {
        let mut f = paper_shell(true, true);
        assert_eq!(f.feedback("copied"), json!(true), "{}", f.status());
        f.run(at);
        f.cmd("react", json!({"kind": "listen", "called": called()}));
        f.run(3000.0);
        assert_eq!(f.sh.snapshot()["state"], "listen", "{at}");
        assert_eq!(f.clip(), "姿势.轻提裙边.停住", "{at}：{:?}", f.seen);
        assert!(f.pos("内部.取消附退出").is_some(), "{at}：走登记的取消接续：{:?}", f.seen);
        assert!(f.pos("内部.取消附退出") < f.pos("姿势.轻提裙边.进入"), "{at}：先收纸再进倾听：{:?}", f.seen);
        assert!(f.pos(PAPER_EXIT).is_none(), "{at}：{:?}", f.seen);
        assert_eq!(f.count(PAPER_ENTER), 1, "{at}：不重新拿纸：{:?}", f.seen);
        f.smooth();
    }
}

#[test]
fn hold_pose_picked_up_during_paper_hold_cancel_exit_then_pick_up() {
    let mut f = paper_shell(true, true);
    assert_eq!(f.feedback("copied"), json!(true), "{}", f.status());
    f.run(1740.0 + 300.0);
    assert_eq!(f.clip(), PAPER_STAY, "{:?}", f.seen);
    assert_eq!(f.cmd("lead", json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2})), json!(true), "{}", f.status());
    // 取消路线「播完原段」：拿纸停住（2600 毫秒循环）已播约 300，余段约 2300 + 取消退出 300 + 被拎起进入 200，要等约 2800 毫秒
    f.run(4000.0);
    assert_eq!(f.clip(), "姿势.被拎起.停住", "{:?}", f.seen);
    assert_eq!(f.status()["override"], "lead");
    let (back, lift) = (f.pos("内部.取消附退出"), f.pos("姿势.被拎起.进入"));
    assert!(back.is_some() && lift.is_some() && back < lift, "{:?}", f.seen);
    assert!(f.pos(PAPER_EXIT).is_none(), "{:?}", f.seen);
    f.smooth();
}

#[test]
fn hold_pose_pack_without_take_paper_or_disabled_plays_original_action_no_error() {
    for (has, enabled) in [(false, true), (true, false)] {
        let mut f = paper_shell(has, enabled);
        assert_eq!(f.feedback("copied"), json!(true), "has={has} enabled={enabled}：{}", f.status());
        f.run(300.0);
        assert_eq!(f.feedback("pasted"), json!(true), "{}", f.status());
        f.run(9000.0);
        let acts: Vec<&String> = f.seen.iter().filter(|c| c.starts_with("动作.")).collect();
        assert_eq!(acts, vec!["动作.复制成功", "动作.粘贴成功"], "has={has} enabled={enabled}：{:?}", f.seen);
        assert!(f.seen.iter().all(|c| !c.contains("拿纸")), "has={has} enabled={enabled}：不进拿纸：{:?}", f.seen);
        assert_eq!(f.clip(), IDLE_STAY);
    }
}

#[test]
fn hold_pose_repo_config_declares_take_paper() {
    // shell.json「姿势内动作」登记拿纸 → 复制成功、粘贴成功；feedback-table.json 复制 / 粘贴 / 保存三条写了 持续姿势 = 拿纸、同组「纸张」
    let shell: Value = serde_json::from_str(include_str!("../../shell.json")).unwrap();
    assert_eq!(shell["poseActions"]["拿纸"], json!(["复制成功", "粘贴成功"]));
    let table: Value = serde_json::from_str(include_str!("../../../../hammerspoon/plugins/natsume/feedback-table.json")).unwrap();
    for n in ["copySucceeded", "pasteSucceeded", "saveFinished"] {
        assert_eq!(table["feedback"][n]["sustainedPose"], "拿纸", "{n}");
        assert_eq!(table["feedback"][n]["continuationGroup"], "纸张", "{n}");
    }
    let enabled: Value = serde_json::from_str(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json")).unwrap();
    assert!(enabled["poses"].as_array().unwrap().iter().any(|p| p == "拿纸"), "enabled.json 的「姿势」要有拿纸");
}

// ---------------------------------------------------------------- PRO-635 一起喝茶（外壳 tea 状态，美术 0.3.23 递茶和碰杯）
// 真外壳.json（tea 状态、保持姿势、专注陪伴的返场段都在里面，不改它）+ 合成小包：一根骨，两个槽「身」「道具」（杯子）。
// 递茶的进入 / 停住 / 退出 / 取消退出、碰杯都带道具（候命里没有），段长照 0.3.23 真包（进入 820、停住 2600 一圈、退出 820、取消退出 300、碰杯 1220）。
// 生产路径：Lua 的 M.tea 发 react tea 递茶；点碰杯 = gesture 碰杯 再 react cancel（同专注完成）；没点 = react cancel；
// 被叫 = react listen 带 called；被拖 = lead 再 react cancel；专注中发起 = react cancel 收专注、回到候命再 react tea，递完 react study again 返场。
// 只经 Shell 的 command / frame / snapshot 驱动，字面时间。只切包、引擎和外壳.json 没改的头上这些用例编得过（react tea 是未知反应，什么都不做）、断言失败
const TEA_ENTER: &str = "姿势.递茶.进入";
const TEA_STAY: &str = "姿势.递茶.停住";
const TEA_EXIT: &str = "姿势.递茶.退出";
const TEA_CANCEL: &str = "姿势.递茶.取消退出";
const TEA_TOAST: &str = "动作.碰杯";

/// has：包里有递茶姿势和碰杯（false：同 0.3.22 的包）；focus：包里有专注陪伴和返场段（专注中发起用）；
/// keep：shell.json 的「保持姿势」留着（false：去掉，守护用例看 world 会不会把她 reset）
fn tea_make(has: bool, focus: bool, keep: bool) -> Focus {
    use crate::model::Model;
    use crate::pack::Pack;
    let mut raw = serde_json::from_str::<Value>(include_str!("../../shell.json")).unwrap();
    if !keep {
        raw.as_object_mut().unwrap().remove("holdPoses");
    }
    let cfg = ShellConfig::from_json(&raw).unwrap();
    let held = || json!({"道具": {"附件": [[0, "b"]], "透明": [[0, 1]]}});
    let away = || json!({"道具": {"附件": [[0, null]], "透明": [[0, 0]]}});
    let fade_out = |ms: f64| json!({"道具": {"附件": [[0, "b"], [ms, null]], "透明": [[0, 1], [ms, 0]]}});
    let fade_in = |ms: f64| json!({"道具": {"附件": [[0, "b"]], "透明": [[0, 0], [ms, 1]]}});
    let clip = |ms: f64, looped: bool, slots: Value| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped, (pk::SLOTS): slots, (pk::BONE): {}});
    let mut anims = json!({
        IDLE_STAY: clip(1000.0, true, away()),
        "姿势.轻提裙边.进入": clip(300.0, false, away()),
        "姿势.轻提裙边.停住": clip(1000.0, true, away()),
        "姿势.轻提裙边.退出": clip(300.0, false, away()),
        "姿势.被拎起.进入": clip(200.0, false, away()),
        "姿势.被拎起.停住": clip(1000.0, true, away()),
        "姿势.被拎起.退出": clip(200.0, false, away())
    });
    if has {
        anims[TEA_ENTER] = clip(820.0, false, fade_in(820.0));
        anims[TEA_STAY] = clip(2600.0, true, held());
        anims[TEA_EXIT] = clip(820.0, false, fade_out(820.0));
        anims[TEA_CANCEL] = clip(300.0, false, fade_out(300.0));
        anims[TEA_TOAST] = clip(1220.0, false, fade_out(1220.0));
    }
    if focus {
        anims[FOCUS_ENTER] = clip(400.0, false, fade_in(400.0));
        anims[FOCUS_STAY] = clip(1000.0, true, held());
        anims[FOCUS_EXIT] = clip(400.0, false, fade_out(400.0));
        anims["姿势.专注陪伴.取消退出"] = clip(325.0, false, fade_out(325.0));
        anims[FOCUS_RETURN] = clip(300.0, false, fade_in(300.0));
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}, {(pk::NAME): "道具", (pk::BONE): "根", (pk::ATTACHMENTS): null}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}, "道具": {"b": {(pk::IMAGE): "b.png", (pk::WIDTH): 4, (pk::HEIGHT): 4}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    let at = json!({(pk::BONE): "根", "x": 0, "y": 0});
    let mut set = json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {},
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): IDLE_STAY},
            "轻提裙边": {(pk::POSE_ENTER): "姿势.轻提裙边.进入", (pk::POSE_STAY): "姿势.轻提裙边.停住", (pk::POSE_EXIT): "姿势.轻提裙边.退出"},
            "被拎起": {(pk::POSE_ENTER): "姿势.被拎起.进入", (pk::POSE_STAY): "姿势.被拎起.停住", (pk::POSE_EXIT): "姿势.被拎起.退出"}
        },
        (pk::CANCEL_POLICY): {},
        (pk::ANCHORS): {"光标握点": at},
        (pk::WALK): {}
    });
    let mut poses = vec!["候命", "轻提裙边", "被拎起"];
    let mut actions = vec![];
    if has {
        // 碰杯：从递茶停住起、自己回候命，不是姿势内动作（shell.json 的姿势内动作表里没有它）
        set[pk::ACTION]["碰杯"] = json!({(pk::SEGMENT): TEA_TOAST, (pk::FROM_POSE): {"递茶": TEA_TOAST}});
        set[pk::POSE]["递茶"] = json!({(pk::POSE_ENTER): TEA_ENTER, (pk::POSE_STAY): TEA_STAY, (pk::POSE_EXIT): TEA_EXIT});
        let back = json!({(pk::POLICY): "播完原段", (pk::SEGMENT): TEA_CANCEL});
        set[pk::CANCEL_POLICY][TEA_STAY] = back;
        set[pk::CANCEL_POLICY][TEA_ENTER] = json!({(pk::POLICY): "原轨反向"});
        set[pk::CANCEL_POLICY][TEA_EXIT] = json!({(pk::POLICY): "播完原段"});
        set[pk::CANCEL_POLICY][TEA_TOAST] = json!({(pk::POLICY): "播完原段"});
        set[pk::CANCEL_POLICY][TEA_CANCEL] = json!({(pk::POLICY): "播完原段"});
        poses.push("递茶");
        actions.push("碰杯");
    }
    if focus {
        set[pk::POSE]["专注陪伴"] = json!({(pk::POSE_ENTER): FOCUS_ENTER, (pk::POSE_STAY): FOCUS_STAY, (pk::POSE_EXIT): FOCUS_EXIT});
        set[pk::CANCEL_POLICY][FOCUS_STAY] = json!({(pk::POLICY): "播完原段", (pk::SEGMENT): "姿势.专注陪伴.取消退出"});
        set[pk::CANCEL_POLICY][FOCUS_RETURN] = json!({(pk::POLICY): "原轨反向"});
        poses.push("专注陪伴");
    }
    let enabled = json!({"actions": actions, "poses": poses, "interactions": ["牵光标"]});
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    sh.install_engine(EngineConfig { model: Rc::new(Model::new(pack).unwrap()), action_set: set, enabled, feedback: json!({}), local_time: Rc::new(|| (12, 0)) }).unwrap();
    let mut f = Focus { t, sh, seen: vec![], last: 0.0, drop: 0.0 };
    f.run(200.0);
    assert_eq!(f.clip(), IDLE_STAY, "没停在候命：{:?}", f.seen);
    f.clear();
    f
}
fn tea_shell() -> Focus {
    tea_make(true, false, true)
}
/// 画过的段名，去掉开头的候命停住（反应半拍里引擎还停在候命，帧可能还报一两次）
fn tea_seen(f: &Focus) -> Vec<String> {
    let skip = f.seen.iter().take_while(|c| *c == IDLE_STAY).count();
    f.seen[skip..].to_vec()
}
/// 递茶：react tea（Lua M.tea 发的），等进入播完、停住
fn tea_served(f: &mut Focus) {
    f.cmd("react", json!({"kind": "tea"}));
    f.run(820.0 + 600.0);
    assert_eq!(f.sh.snapshot()["state"], "tea", "{:?}", f.seen);
    assert_eq!(f.clip(), TEA_STAY, "没停进递茶：{:?}", f.seen);
    assert!(f.prop() > 0.99, "递茶停住时杯子挂着");
}

#[test]
fn tea_together_hold_after_serve_enter_does_not_exit_by_itself_holds_until_lua_collects() {
    let mut f = tea_shell();
    tea_served(&mut f);
    f.run(40_000.0);                                          // 比选项小卡 30 秒的过期还久
    assert_eq!(tea_seen(&f), vec![TEA_ENTER, TEA_STAY], "{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "tea");
    assert_eq!(f.status()["poses"], "递茶");
    f.smooth();
}

#[test]
fn tea_together_no_clink_react_cancel_plays_serve_tea_exit_back_to_standby_not_cancel_exit() {
    let mut f = tea_shell();
    tea_served(&mut f);
    f.run(1500.0);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(3000.0);
    assert_eq!(tea_seen(&f), vec![TEA_ENTER, TEA_STAY, TEA_EXIT, IDLE_STAY], "{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    assert!(f.pos("内部.取消附退出").is_none() && f.pos(TEA_CANCEL).is_none(), "正常收不走取消退出：{:?}", f.seen);
    // 回候命以后不会自己再递
    f.run(6000.0);
    assert_eq!(f.count(TEA_ENTER), 1, "{:?}", f.seen);
    assert_eq!(f.clip(), IDLE_STAY);
    f.smooth();
}

#[test]
fn tea_together_clink_gesture_then_cancel_raises_cup_from_serve_hold_back_to_standby_no_exit_no_reserve() {
    let mut f = tea_shell();
    tea_served(&mut f);
    f.run(1000.0);
    assert_eq!(f.cmd("gesture", json!({"kind": "碰杯"})), json!(true), "{}", f.status());
    f.cmd("react", json!({"kind": "cancel"}));
    assert_eq!(f.clip(), TEA_TOAST, "从递茶停住直接播（从姿势段）：{:?}", f.seen);
    f.run(3000.0);
    assert_eq!(tea_seen(&f), vec![TEA_ENTER, TEA_STAY, TEA_TOAST, IDLE_STAY], "{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    assert!(f.pos(TEA_EXIT).is_none(), "碰杯后不再播递茶退出：{:?}", f.seen);
    f.run(8000.0);                                            // 状态机不再要递茶：不会重新递
    assert_eq!(f.count(TEA_ENTER), 1, "{:?}", f.seen);
    assert_eq!(f.clip(), IDLE_STAY);
    f.smooth();
}

#[test]
fn tea_together_clink_during_serve_enter_enter_finishes_then_clink_back_to_standby() {
    let mut f = tea_shell();
    f.cmd("react", json!({"kind": "tea"}));
    let mut n = 0;                                            // react tea 先过 320 毫秒反应半拍才进递茶：等到进入段开始播
    while f.clip() != TEA_ENTER && n < 120 {
        f.run(1000.0 / 60.0);
        n += 1;
    }
    assert_eq!(f.clip(), TEA_ENTER, "{:?}", f.seen);
    f.run(300.0);
    assert_eq!(f.clip(), TEA_ENTER, "进入段 820 毫秒，300 毫秒时还在播：{:?}", f.seen);
    assert_eq!(f.cmd("gesture", json!({"kind": "碰杯"})), json!(true), "{}", f.status());
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(4000.0);
    let (enter, toast) = (f.pos(TEA_ENTER), f.pos(TEA_TOAST));
    assert!(enter.is_some() && toast.is_some() && enter < toast, "进入播完再碰杯：{:?}", f.seen);
    assert_eq!(f.seen[toast.unwrap()..], [TEA_TOAST.to_string(), IDLE_STAY.into()], "碰杯后直接候命：{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    f.smooth();
}

#[test]
fn tea_together_called_during_serve_hold_cancel_exit_then_listen_not_serve_exit() {
    let mut f = tea_shell();
    tea_served(&mut f);
    f.run(500.0);
    f.cmd("react", json!({"kind": "listen", "called": called()}));
    f.run(3000.0);
    assert_eq!(f.sh.snapshot()["state"], "listen");
    assert_eq!(f.clip(), "姿势.轻提裙边.停住", "{:?}", f.seen);
    assert!(f.pos("内部.取消附退出").is_some(), "走登记的取消接续：{:?}", f.seen);
    assert!(f.pos("内部.取消附退出") < f.pos("姿势.轻提裙边.进入"), "先收杯再进倾听：{:?}", f.seen);
    assert!(f.pos(TEA_EXIT).is_none(), "{:?}", f.seen);
    assert_eq!(f.count(TEA_ENTER), 1, "不重新递：{:?}", f.seen);
    f.smooth();
}

#[test]
fn tea_together_dragged_during_serve_hold_lead_plus_cancel_cancel_exit_then_pick_up_no_reserve_after_release() {
    // Lua M.lift：先发 lead，再 teaCut 发 react cancel 收状态机（拎起覆盖里状态变化不抢）
    let mut f = tea_shell();
    tea_served(&mut f);
    f.run(500.0);
    assert_eq!(f.cmd("lead", json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2})), json!(true), "{}", f.status());
    f.cmd("react", json!({"kind": "cancel"}));
    // 取消路线「播完原段」：递茶停住（2600 毫秒循环）余段 + 取消退出 300 + 被拎起进入 200
    f.run(4000.0);
    assert_eq!(f.clip(), "姿势.被拎起.停住", "{:?}", f.seen);
    assert_eq!(f.status()["override"], "lead");
    let (back, lift) = (f.pos("内部.取消附退出"), f.pos("姿势.被拎起.进入"));
    assert!(back.is_some() && lift.is_some() && back < lift, "{:?}", f.seen);
    assert!(f.pos(TEA_EXIT).is_none(), "{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    assert_eq!(f.cmd("lead", json!({"on": false})), json!(true), "{}", f.status());
    f.cmd("land", json!({}));
    f.run(5000.0);
    assert_eq!(f.count(TEA_ENTER), 1, "松手后不再递：{:?}", f.seen);
    assert_eq!(f.clip(), IDLE_STAY, "{:?}", f.seen);
    f.smooth();
}

#[test]
fn tea_together_world_during_serve_hold_no_standby_no_reenter_same_for_same_or_moved_position() {
    // Lua 发 world 的地方很多（挪窗口、改大小、换屏）：递着茶不能被 reset 回候命、状态机还在 tea 又从候命重进（shell.json「保持姿势」）
    for arg in [json!({"w": 1400}), json!({"w": 1400, "x": 300})] {
        let mut f = tea_shell();
        tea_served(&mut f);
        f.clear();
        f.cmd("world", arg.clone());
        f.run(8000.0);                                        // 等过眨眼（3–6 秒一次，外壳报快照 → 引擎按状态机摆姿势）
        assert!(f.seen.iter().all(|c| c == TEA_STAY), "{arg}：world 之后只该一直递茶停住：{:?}", f.seen);
        assert_eq!(f.sh.snapshot()["state"], "tea", "{arg}");
        assert_eq!(f.status()["poses"], "递茶", "{arg}");
    }
}

#[test]
fn guard_shell_without_hold_pose_declared_world_still_resets_serve_tea_back_to_standby() {
    // 红的那一步：没有「保持姿势」，递着的茶一次 world 就收了（状态机还在 tea）——上一条用例靠外壳.json 这一项才过
    let mut f = tea_make(true, false, false);
    tea_served(&mut f);
    f.clear();
    f.cmd("world", json!({"w": 1400}));
    f.run(1000.0);                                            // reset 回候命后状态机还在 tea，下一次状态变化会再从候命重进（Mac 回报约 80 毫秒后）
    assert!(f.pos(IDLE_STAY).is_some(), "没有 保持姿势 时 world 应把递茶 reset 回候命：{:?}", f.seen);
}

#[test]
fn tea_together_tea_hold_counts_as_settled_reports_settled_so_lua_returns_to_desktop_layer() {
    let mut f = tea_shell();
    f.sh.drain();
    f.cmd("react", json!({"kind": "tea"}));
    let mut settled = 0;
    let to = f.t.get() + 820.0 + 3000.0;
    while f.t.get() + 1000.0 / 60.0 <= to {
        f.t.set(f.t.get() + 1000.0 / 60.0);
        f.sh.frame();
        settled += msgs(&mut f.sh).iter().filter(|m| m["type"] == "settled").count();
    }
    assert_eq!(f.sh.snapshot()["state"], "tea");
    assert_eq!(settled, 1, "进 tea 稳态以后报一次 settled");
}

#[test]
fn tea_together_started_during_focus_cancel_ends_focus_back_to_standby_then_serves_tea_return_to_focus_without_reflip() {
    let mut f = tea_make(true, true, true);
    f.cmd("react", json!({"kind": "study"}));
    f.run(3000.0);
    assert_eq!(f.sh.snapshot()["state"], "study");
    assert_eq!(f.clip(), FOCUS_STAY, "{:?}", f.seen);
    f.clear();
    // Lua M.tea：专注里先 react cancel，外壳回到候命稳态（立即）后再 react tea
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(50.0);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    f.cmd("react", json!({"kind": "tea"}));
    f.run(4000.0);
    assert_eq!(f.sh.snapshot()["state"], "tea");
    assert_eq!(f.clip(), TEA_STAY, "{:?}", f.seen);
    let (leave, enter) = (f.pos(FOCUS_EXIT).or(f.pos("内部.取消附退出")), f.pos(TEA_ENTER));
    assert!(leave.is_some() && enter.is_some() && leave < enter, "先收专注姿势再递茶：{:?}", f.seen);
    // 没点碰杯、过期：递茶退出回候命；Lua 0.4 秒后 react study 带 again 返场
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(3000.0);
    assert_eq!(f.clip(), IDLE_STAY, "{:?}", f.seen);
    f.clear();
    f.cmd("react", json!({"kind": "study", "again": true}));
    f.run(3000.0);
    assert_eq!(tea_seen(&f), vec![FOCUS_RETURN, FOCUS_STAY], "返场不重翻沙漏：{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "study");
}

#[test]
fn tea_together_started_during_focus_clink_plays_back_to_standby_lua_returns_during_clink_then_resumes_focus() {
    let mut f = tea_make(true, true, true);
    f.cmd("react", json!({"kind": "study"}));
    f.run(3000.0);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(50.0);
    f.cmd("react", json!({"kind": "tea"}));
    f.run(4000.0);
    assert_eq!(f.clip(), TEA_STAY, "{:?}", f.seen);
    f.clear();
    assert_eq!(f.cmd("gesture", json!({"kind": "碰杯"})), json!(true), "{}", f.status());
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(400.0);
    // 外壳回报回到候命，Lua 的 studyLater 排 0.4 秒后返场：这时碰杯还在播（1220 毫秒）
    f.cmd("react", json!({"kind": "study", "again": true}));
    f.run(5000.0);
    let (toast, ret) = (f.pos(TEA_TOAST), f.pos(FOCUS_RETURN));
    assert!(toast.is_some() && ret.is_some() && toast < ret, "碰杯播完再返场：{:?}", f.seen);
    assert!(f.pos(TEA_EXIT).is_none(), "{:?}", f.seen);
    assert_eq!(f.clip(), FOCUS_STAY, "{:?}", f.seen);
    assert_eq!(f.sh.snapshot()["state"], "study");
}

#[test]
fn tea_together_pack_without_serve_tea_react_tea_stays_standby_no_error_no_stall() {
    // 退路：旧包（0.3.22）没有递茶姿势。Lua 先看包里有没有再发，这里是万一发了：按 tea 状态的「姿势」（候命）摆，cancel 回候命
    let mut f = tea_make(false, false, true);
    f.cmd("react", json!({"kind": "tea"}));
    f.run(3000.0);
    assert_eq!(f.clip(), IDLE_STAY, "{:?}", f.seen);
    assert!(f.seen.iter().all(|c| c == IDLE_STAY), "{:?}", f.seen);
    f.cmd("react", json!({"kind": "cancel"}));
    f.run(1500.0);
    assert_eq!(f.sh.snapshot()["state"], "wait");
    assert_eq!(f.clip(), IDLE_STAY);
}

#[test]
fn tea_together_repo_config_declares_tea_state_keeps_pose_and_enabled() {
    let shell: Value = serde_json::from_str(include_str!("../../shell.json")).unwrap();
    let tea = &shell["stateMachine"]["state"]["tea"];
    assert_eq!(tea["replyPose"], "递茶");
    assert!(tea.get("dwellMs").is_none(), "tea 没有停留毫秒：停到 Lua 说收");
    assert_eq!(shell["holdPoses"], json!(["递茶"]));
    assert!(shell["poseActions"].get("递茶").is_none(), "碰杯不是姿势内动作：它自己回候命");
    let enabled: Value = serde_json::from_str(include_str!("../../../../hammerspoon/plugins/natsume/enabled.json")).unwrap();
    assert!(enabled["poses"].as_array().unwrap().iter().any(|p| p == "递茶"), "enabled.json 的「姿势」要有递茶");
    assert!(enabled["actions"].as_array().unwrap().iter().any(|p| p == "碰杯"), "enabled.json 的「动作」要有碰杯");
}

// ---------------------------------------------------------------- PRO-684 识别失败后回候命
// 真外壳.json，不装引擎，走 natsume-listen 发的那条 react
fn real_shell() -> (Rc<Cell<f64>>, Shell) {
    let cfg = ShellConfig::from_json(&serde_json::from_str::<Value>(include_str!("../../shell.json")).unwrap()).unwrap();
    let t = Rc::new(Cell::new(0.0));
    let mut sh = Shell::new(cfg, Box::new(Env(t.clone())));
    run_to(&mut sh, &t, 200.0);
    (t, sh)
}

#[test]
fn not_understood_and_cannot_do_returns_to_standby_by_itself_after_a_while() {
    for (kind, text) in [("unclear", "太短了，没听到。"), ("failure", "没听成，再试一次。")] {
        let (t, mut sh) = real_shell();
        sh.command("react", &json!({"kind": kind, "text": text}));
        run_to(&mut sh, &t, 2000.0);
        assert_eq!(sh.snapshot()["state"], kind, "先摆出来");
        assert_eq!(sh.page_state()["bubble"], true, "{kind}：气泡先留着给人看");
        run_to(&mut sh, &t, 10000.0);
        assert_eq!(sh.snapshot()["state"], "wait", "{kind}：过一会儿自己回候命");
        assert_eq!(sh.page_state()["bubble"], false, "{kind}：气泡收起了");
    }
}

/// 一帧一帧跑到她到了 `kind`（稳态），返回那一刻
fn run_until_arrived(sh: &mut Shell, t: &Rc<Cell<f64>>, kind: &str) -> f64 {
    for _ in 0..600 {
        let s = sh.snapshot();
        if s["state"] == kind && s["stage"] == "稳态" {
            return t.get();
        }
        let next = t.get() + 1000.0 / 60.0;
        run_to(sh, t, next);
    }
    panic!("没到 {kind}：{:?}", sh.snapshot());
}
/// 发一条 react，跑到她到了
fn react_and_arrive(kind: &str, text: &str) -> (Rc<Cell<f64>>, Shell, f64) {
    let (t, mut sh) = real_shell();
    sh.command("react", &json!({"kind": kind, "text": text}));
    let a = run_until_arrived(&mut sh, &t, kind);
    (t, sh, a)
}
fn bubble_and_target(sh: &Shell) -> (bool, String) {
    (sh.page_state()["bubble"] == true, sh.snapshot()["target"].as_str().unwrap_or("").to_string())
}

#[test]
fn not_understood_and_cannot_do_bubble_collapses_by_char_count_standby_half_second_after_collapse() {
    // (话, 气泡停多久)：10 个字以内 2.5 秒；15 个字多 5 个字 = 3.5 秒；再长最多 8 秒
    let long = "字".repeat(60);
    for (text, ms) in [("太短了，没听到。", 2500.0), ("麦克风没有声音，检查一下权限。", 3500.0), (long.as_str(), 8000.0)] {
        for kind in ["unclear", "failure"] {
            let (t, mut sh, a) = react_and_arrive(kind, text);
            run_to(&mut sh, &t, a + ms - 200.0);
            assert_eq!(bubble_and_target(&sh), (true, kind.to_string()), "{kind} {text}：还没到点");
            run_to(&mut sh, &t, a + ms + 200.0);
            assert_eq!(bubble_and_target(&sh), (false, kind.to_string()), "{kind} {text}：气泡先收，姿势再停半秒");
            run_to(&mut sh, &t, a + ms + 700.0);
            assert_eq!(bubble_and_target(&sh), (false, "wait".to_string()), "{kind} {text}：回候命");
        }
    }
}

#[test]
fn not_understood_and_cannot_do_no_bubble_holds_three_seconds() {
    for kind in ["unclear", "failure"] {
        let (t, mut sh) = real_shell();
        sh.command("react", &json!({"kind": kind}));
        sh.command("clearBubble", &json!({})); // 还没摆到位就被收掉了
        let a = run_until_arrived(&mut sh, &t, kind);
        run_to(&mut sh, &t, a + 2800.0);
        assert_eq!(bubble_and_target(&sh), (false, kind.to_string()), "{kind}：不到 3 秒");
        run_to(&mut sh, &t, a + 3200.0);
        assert_eq!(bubble_and_target(&sh), (false, "wait".to_string()), "{kind}：3 秒回候命");
    }
}

#[test]
fn not_understood_bubble_collapsed_early_back_to_standby_after_half_second() {
    let (t, mut sh, a) = react_and_arrive("unclear", "太短了，没听到。");
    run_to(&mut sh, &t, a + 1000.0);
    sh.command("clearBubble", &json!({}));
    run_to(&mut sh, &t, a + 1300.0);
    assert_eq!(bubble_and_target(&sh), (false, "unclear".to_string()));
    run_to(&mut sh, &t, a + 1700.0);
    assert_eq!(bubble_and_target(&sh), (false, "wait".to_string()));
}

#[test]
fn cannot_do_bubble_held_by_sound_no_standby_returns_half_second_after_release() {
    // 念出声（holdBubble）：到时间也先留着，念完那一刻收
    let (t, mut sh, a) = react_and_arrive("failure", "没听成，再试一次。");
    sh.command("holdBubble", &json!({"ms": 6000}));
    run_to(&mut sh, &t, a + 5800.0);
    assert_eq!(bubble_and_target(&sh), (true, "failure".to_string()), "还在念");
    run_to(&mut sh, &t, a + 6200.0);
    assert_eq!(bubble_and_target(&sh), (false, "failure".to_string()), "念完收气泡");
    run_to(&mut sh, &t, a + 6700.0);
    assert_eq!(bubble_and_target(&sh), (false, "wait".to_string()));
    // 提前放开（选项小卡收掉、静音）
    let (t, mut sh, a) = react_and_arrive("unclear", "……这个我还不会。要我学一下吗？");
    sh.command("holdBubble", &json!({"ms": 60000}));
    run_to(&mut sh, &t, a + 10000.0);
    assert_eq!(bubble_and_target(&sh), (true, "unclear".to_string()), "小卡开着");
    sh.command("releaseBubble", &json!({}));
    run_to(&mut sh, &t, a + 10700.0);
    assert_eq!(bubble_and_target(&sh), (false, "wait".to_string()));
}

#[test]
fn not_understood_press_and_talk_again_during_hold_not_pulled_back_to_standby() {
    // 1 秒时气泡还开着；2.7 秒时气泡刚收、还没起身
    for at in [1000.0, 2700.0] {
        let (t, mut sh, a) = react_and_arrive("unclear", "太短了，没听到。");
        run_to(&mut sh, &t, a + at);
        sh.command("turn", &json!({"event": "listen_start"}));
        run_to(&mut sh, &t, a + at + 12000.0);
        assert_eq!(bubble_and_target(&sh), (true, "listen".to_string()), "{at}");
    }
}

#[test]
fn not_understood_again_right_after_bubble_collapsed_second_time_still_back_to_standby() {
    // 第一次的气泡 2.5 秒收，第二次在 2.6 秒来、不到 3 秒就摆到了（姿势没换，只有反应半拍）
    let (t, mut sh, a) = react_and_arrive("unclear", "太短了，没听到。");
    run_to(&mut sh, &t, a + 2600.0);
    sh.command("react", &json!({"kind": "unclear", "text": "……再说一遍。"}));
    run_to(&mut sh, &t, a + 4000.0);
    assert_eq!(bubble_and_target(&sh), (true, "unclear".to_string()), "第二句还在");
    run_to(&mut sh, &t, a + 8000.0);
    assert_eq!(bubble_and_target(&sh), (false, "wait".to_string()));
}

#[test]
fn voice_round_recognition_failure_and_execution_failure_also_return_to_standby_by_themselves() {
    for (events, kind) in [(vec!["recognition_failed"], "unclear"), (vec!["listen_end", "task_failed"], "failure")] {
        let (t, mut sh) = real_shell();
        sh.command("turn", &json!({"event": "listen_start"}));
        let turn = sh.snapshot()["sessionTurn"].clone();
        for e in &events {
            sh.command("turn", &json!({"event": e, "payload": {"turnId": turn}}));
        }
        let a = run_until_arrived(&mut sh, &t, kind);
        run_to(&mut sh, &t, a + 4000.0);
        assert_eq!(bubble_and_target(&sh), (false, "wait".to_string()), "{kind}");
    }
}
