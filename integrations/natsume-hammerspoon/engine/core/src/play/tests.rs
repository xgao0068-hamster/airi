//! 播放调度的单元测试：用一个很小的合成包（两根骨、候命 / 动作 / 走路各段）验证时序。
//! 和 JS 的逐帧对照见 compare/play_compare.sh。
use crate::pack_keys as pk;
use super::player::{PlayerEvent, PlayerSink, Player, WalkOptions};
use super::player::PlayOptions;
use super::runtime::{Logical, Phase, ResetOptions, RtEvent, Runtime, RuntimeSink};
use crate::model::Model;
use crate::pack::Pack;
use serde_json::{json, Value};
use std::rc::Rc;

fn model() -> Rc<Model> {
    let seg = |ms: f64, pos: Value| json!({(pk::DURATION_MS): ms, (pk::POSITION): pos});
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): {
            "姿势.候命.停住": {(pk::DURATION_MS): 1000, (pk::LOOP): true},
            "动作.点头": {(pk::DURATION_MS): 500, (pk::EVENTS): [[250, "表情:smile"]]},
            "走.右.转入": seg(100.0, json!([[0, 0], [100, 0]])),
            "走.右.起步": seg(200.0, json!([[0, 0], [200, 20]])),
            "走.右.循环": {(pk::DURATION_MS): 400, (pk::LOOP): true, (pk::POSITION): [[0, 0], [400, 40]], (pk::EVENTS): [[0, "入口"], [200, "入口"]]},
            "走.右.收步.0": seg(100.0, json!([[0, 0], [100, 10]])),
            "走.右.收步.200": seg(100.0, json!([[0, 0], [100, 10]])),
            "走.右.转出": seg(100.0, json!([[0, 0], [100, 0]]))
        }
    }))
    .unwrap();
    Rc::new(Model::new(pack).unwrap())
}
fn set() -> Value {
    json!({(pk::FORMAT): "夏目动作集/1", (pk::ACTION): {"点头": {(pk::SEGMENT): "动作.点头"}}, (pk::POSE): {"候命": {(pk::POSE_STAY): "姿势.候命.停住"}}, (pk::WALK): {(pk::RIGHT): {}}})
}

#[derive(Default)]
struct Log(Vec<String>);
impl PlayerSink for Log {
    fn on_event(&mut self, _: &mut Player, e: PlayerEvent) {
        self.0.push(e.to_json()["type"].as_str().unwrap().to_string() + &e.to_json().get("state").and_then(|s| s.as_str()).map(|s| format!("/{s}")).unwrap_or_default());
    }
}
impl RuntimeSink for Log {
    fn on_event(&mut self, _: &mut Runtime, _: &mut Player, e: RtEvent) {
        if let RtEvent::Player(p) = e {
            let v = p.to_json();
            self.0.push(format!("{}{}", v["type"].as_str().unwrap(), v.get("name").and_then(|s| s.as_str()).map(|s| format!(":{s}")).unwrap_or_default()));
        }
    }
}

#[test]
fn walk_by_duration_stops_at_safe_entry() {
    let m = model();
    let mut p = Player::new(m, None, Value::Null).unwrap();
    let mut log = Log::default();
    let r = p.start_walk(&WalkOptions { duration: Some(500.0), ..Default::default() }, &mut log).unwrap();
    assert_eq!(r["ok"], json!(true));
    assert_eq!(p.state.name, "走.右.转入");
    for _ in 0..200 {
        p.advance_state(16.0, &mut log).unwrap();
        if !p.running {
            break;
        }
    }
    assert_eq!(log.0.first().unwrap(), "walk/start");
    assert_eq!(log.0.last().unwrap(), "walk/stop");
    assert_eq!(p.state.name, "走.右.转出");
    // 起步 20 + 循环到入口（200 毫秒处 20） + 收步 10 = 走了 50 原像素
    assert!((p.world_position() - 50.0).abs() < 1e-9, "{}", p.world_position());
}

#[test]
fn action_finishes_back_to_standby() {
    let m = model();
    let (mut rt, mut p) = Runtime::new(m, set(), Rc::new(|| (12, 0))).unwrap();
    let mut log = Log::default();
    rt.action(&mut p, "点头", None, &mut log).unwrap();
    assert_eq!(p.state.name, "动作.点头");
    assert_eq!(rt.logical(), &Logical::Action("点头".into()));
    for _ in 0..40 {
        rt.advance(&mut p, 16.0, &mut log).unwrap();
    }
    assert!(log.0.contains(&"cue:表情:smile".to_string()));
    assert!(log.0.contains(&"complete:动作.点头".to_string()));
    assert_eq!(p.state.name, "姿势.候命.停住");
    assert_eq!(rt.phase(), Phase::Stay);
}

#[test]
fn new_intent_during_action_queues_first() {
    let m = model();
    let (mut rt, mut p) = Runtime::new(m, set(), Rc::new(|| (12, 0))).unwrap();
    let mut log = Log::default();
    rt.action(&mut p, "点头", None, &mut log).unwrap();
    rt.advance(&mut p, 100.0, &mut log).unwrap();
    rt.pose(&mut p, "候命", &mut log).unwrap();
    assert!(rt.has_pending()); // 正在播非循环段：排队
    assert_eq!(p.state.name, "动作.点头");
    rt.advance(&mut p, 1000.0, &mut log).unwrap();
    assert!(!rt.has_pending());
    assert_eq!(p.state.name, "姿势.候命.停住");
}

#[test]
fn logical_clips_split_by_prefix_round_trip_with_original_string() {
    for x in ["姿势.候命", "动作.点头", "走.右", "走.右.起步", "退回", "内部.反向退回", "姿势.候命.停住", ""] {
        assert_eq!(Logical::parse(x).to_string(), x);
    }
    assert_eq!(Logical::parse("动作.点头").action_name(), Some("点头"));
    assert!(Logical::parse("姿势.候命.停住").is_pose());
    assert_eq!(serde_json::to_value(Logical::Retreat).unwrap(), json!("退回"));
    for p in [Phase::Stay, Phase::Enter, Phase::Exit, Phase::Action, Phase::Walk, Phase::Clip, Phase::Peek] {
        assert_eq!(Phase::parse(p.as_str()), Some(p));
        assert_eq!(serde_json::to_value(p).unwrap(), json!(p.as_str()));
    }
    assert_eq!(Phase::parse("停"), None);
}

#[test]
fn snapshot_json_converted_to_structure_by_host_page_values() {
    use super::host::{Eye, Mouth, Snapshot};
    let s = |v: Value| Snapshot::from_json(v.as_object().unwrap());
    let a = s(json!({"state": "listen", "stage": "稳态", "target": "idle", "expression": "", "eye": "half", "mouth": "closed", "still": 1, "expressionOverride": "smile"}));
    assert_eq!(a.pose_key(), Some("listen"));
    assert_eq!((a.expression, a.eye, a.mouth, a.quiet, a.expression_override), (None, Some(Eye::Half), Some(Mouth::Closed), true, true));
    let b = s(json!({"state": "listen", "stage": "反应半拍", "target": "idle", "eye": "blink_half", "mouth": "spread"}));
    assert_eq!(b.pose_key(), Some("idle"));
    assert_eq!((b.eye.unwrap().face_key(), b.mouth.unwrap().face_key()), ("blink_half", "spread"));
    let c = s(json!({"mouth": null, "stage": ""}));
    assert_eq!((&c.mouth, c.pose_key()), (&None, None));
    assert_eq!(Mouth::parse("half").face_key(), "半开");
}

#[test]
fn reset_pose_with_options_also_clears_route_and_waiting_intent() {
    let m = model();
    let (mut rt, mut p) = Runtime::new(m, set(), Rc::new(|| (12, 0))).unwrap();
    let mut log = Log::default();
    // 先走一段，世界位置离开 0
    rt.walk(&mut p, &WalkOptions { duration: Some(500.0), ..Default::default() }, &mut log).unwrap();
    for _ in 0..200 {
        rt.advance(&mut p, 16.0, &mut log).unwrap();
    }
    let world = p.world_position();
    assert!(world > 1.0, "{world}");
    rt.action(&mut p, "点头", None, &mut log).unwrap();
    rt.advance(&mut p, 100.0, &mut log).unwrap();
    rt.pose(&mut p, "候命", &mut log).unwrap();
    assert!(rt.has_pending() && !rt.route().is_empty());
    rt.reset_pose(&mut p, "候命", ResetOptions { keep_world: true, rate: 2.0, paused: false }, &mut log).unwrap();
    assert!(!rt.has_pending() && rt.route().is_empty());
    assert_eq!((rt.phase(), rt.logical(), rt.pose_name()), (Phase::Stay, &Logical::pose("候命"), Some("候命")));
    assert_eq!(p.state.name, "姿势.候命.停住");
    assert_eq!(p.state.rate, 2.0);
    assert_eq!(p.world_position(), world);
    // 默认：不留世界位置、1 倍速
    rt.reset_pose(&mut p, "候命", ResetOptions::default(), &mut log).unwrap();
    assert_eq!((p.state.rate, p.world_position()), (1.0, 0.0));
}

#[test]
fn play_clip_and_seek_use_clip_state() {
    let m = model();
    let (mut rt, mut p) = Runtime::new(m, set(), Rc::new(|| (12, 0))).unwrap();
    let mut log = Log::default();
    assert!(rt.play_clip(&mut p, "不存在", PlayOptions::default(), &mut log).is_err());
    assert_eq!(rt.phase(), Phase::Stay);
    rt.action(&mut p, "点头", None, &mut log).unwrap();
    rt.play_clip(&mut p, "走.右.起步", PlayOptions::default(), &mut log).unwrap();
    assert_eq!((rt.phase(), rt.logical(), rt.pose_name()), (Phase::Clip, &Logical::Walk("右.起步".into()), None));
    assert!(!rt.has_pending() && rt.route().is_empty());
    assert_eq!(rt.intent().map(|i| (i.kind.as_str(), i.name.as_deref())), Some(("clip", Some("走.右.起步"))));
    let serial = rt.intent_serial();
    rt.seek(&mut p, 50.0, &mut log).unwrap();
    assert_eq!(p.state.t, 50.0);
    assert_eq!(rt.logical().to_string(), "走.右.起步");
    assert_eq!(rt.intent_serial(), serial + 1);
}

#[test]
fn auto_blink_timing() {
    let m = model();
    let p = Player::new(m, None, Value::Null).unwrap();
    assert_eq!(p.face_at(100.0)["blink"], json!("open"));
    assert_eq!(p.face_at(3620.0)["blink"], json!("half"));
    assert_eq!(p.face_at(3700.0)["blink"], json!("closed"));
    assert_eq!(p.face_at(4200.0 + 100.0)["blink"], json!("open"));
}

#[test]
fn inner_segments_accept_mount_syntax() {
    use crate::model::ClipRef;
    let m = model();
    // 内部段 JSON 写法：包内段 {$ref}、类型数组 {$typed, data}（NaN 经 JSON 成了 null）、非有限数 {$num}
    let typed = |d: Value| json!({"$typed": "Float64Array", "data": d});
    let c = m
        .internal_clip_from_json(&json!({
            (pk::DURATION_MS): 100,
            (pk::SOURCE_SAMPLE): {(pk::SOURCE_NAME): "动作.点头", (pk::SOURCE_SEGMENT): {"$ref": "动作.点头"}, (pk::START): 0, (pk::RATE): {"$num": "Infinity"}, (pk::DIRECTION): 1, (pk::INTERNAL_SOURCE): false},
            (pk::START_POSE): {
                "name": "x", "t": 0, "world": {"根": typed(json!([1, 0, 0, 1, 5, null]))},
                "local": {"根": {"x": 5, "y": 0, "rotation": 0, "scale": typed(json!([1, 1]))}},
                "slots": {"身": {"attachment": "a", "opacity": 1, "blend": null}}, "order": ["身"], "position": {"$num": "-Infinity"}
            },
            (pk::MAX_RATE): {"$num": "Infinity"},
            (pk::EVENTS): []
        }))
        .unwrap();
    let s = c.source.as_ref().unwrap();
    assert!(matches!(&s.clip, ClipRef::Pack(n) if n == "动作.点头"));
    assert_eq!(s.rate, f64::INFINITY);
    assert_eq!(c.max_rate, Some(f64::INFINITY));
    let p = c.start_pose.as_ref().unwrap();
    assert_eq!(p.world[0][4], 5.0);
    assert!(p.world[0][5].is_nan());
    assert_eq!(p.local[0].scale, [1.0, 1.0]);
    assert_eq!(p.position, f64::NEG_INFINITY);
    // 没有记号时和原来一样
    assert!(m.internal_clip_from_json(&json!({(pk::DURATION_MS): 100, (pk::MAX_RATE): 2})).unwrap().max_rate == Some(2.0));
}

/// 最小宿主：只记发出的消息
struct WarnHost(Rc<std::cell::RefCell<Vec<Value>>>, Rc<std::cell::Cell<(f64, f64)>>);
impl super::host::Host for WarnHost {
    fn send(&mut self, msg: Value) {
        self.0.borrow_mut().push(msg);
    }
    fn place_window(&mut self, _: f64) {}
    fn window_x(&self) -> f64 {
        0.0
    }
    fn place_person(&mut self, _: f64) {}
    fn root_x(&self) -> f64 {
        100.0
    }
    fn foot_root(&self) -> (f64, f64) {
        self.1.get()
    }
    fn frame_size(&self) -> (Option<f64>, Option<f64>) {
        (Some(118.0), Some(141.0))
    }
    fn snapshot(&self) -> super::host::Snapshot {
        super::host::Snapshot { state: Some("idle".into()), stage: Some("稳态".into()), ..Default::default() }
    }
    fn state_poses(&self, _: &str) -> super::host::StatePoses {
        Default::default()
    }
    fn reduced_motion(&self) -> bool {
        false
    }
    fn now(&mut self) -> f64 {
        0.0
    }
    fn random(&mut self) -> f64 {
        0.5
    }
    fn clock(&mut self) -> f64 {
        0.0
    }
}

#[test]
fn waiting_intent_error_only_recorded_and_warned_once() {
    use super::host::{EngineConfig, HostEngine};
    let sent = Rc::new(std::cell::RefCell::new(vec![]));
    let cfg = EngineConfig { model: model(), action_set: set(), enabled: json!({"actions": ["点头"], "poses": ["候命"], "interactions": []}), feedback: json!({}), local_time: Rc::new(|| (12, 0)) };
    let mut e = HostEngine::install(Box::new(WarnHost(sent.clone(), Rc::new(std::cell::Cell::new((50.0, 100.0))))), cfg).unwrap();
    let warns = |s: &Rc<std::cell::RefCell<Vec<Value>>>| s.borrow().iter().filter(|m| m["state"] == "warn").cloned().collect::<Vec<_>>();
    assert!(warns(&sent).is_empty());
    e.rt.last_error = Some("坏了".into());
    e.tick(16.0);
    e.tick(32.0);
    e.flush();
    assert_eq!(warns(&sent), vec![json!({"type": "engine", "state": "warn", "why": "坏了"})]);
    e.rt.last_error = Some("又坏了".into());
    e.tick(48.0);
    assert_eq!(warns(&sent).len(), 2);
    // 不让挂载失败
    assert!(!sent.borrow().iter().any(|m| m["state"] == "failed"));
}

#[test]
fn layout_changed_rereads_root_points_active() {
    use super::host::{Activity, EngineConfig, HostEngine};
    let sent = Rc::new(std::cell::RefCell::new(vec![]));
    // 宿主镜像还没到：装的时候根点是 (0, 0)
    let foot = Rc::new(std::cell::Cell::new((0.0, 0.0)));
    let cfg = EngineConfig { model: model(), action_set: set(), enabled: json!({"actions": ["点头"], "poses": ["候命"], "interactions": []}), feedback: json!({}), local_time: Rc::new(|| (12, 0)) };
    let mut e = HostEngine::install(Box::new(WarnHost(sent.clone(), foot.clone())), cfg).unwrap();
    assert_eq!(e.frame_desc().view["rootX"], json!(0.0));
    foot.set((59.0, 120.0));
    e.layout_changed();
    let v = e.frame_desc().view;
    assert_eq!((v["rootX"].as_f64(), v["rootY"].as_f64(), v["height"].as_f64()), (Some(59.0), Some(120.0), Some(141.0)));
    assert_eq!(e.busy(), Activity::Idle);
    let a = e.rt.action(&mut e.player, "点头", None, &mut super::runtime::NoRtSink);
    assert!(a.is_ok());
    assert_eq!(e.busy(), Activity::Gesture);
    assert_eq!(e.interface_status()["activity"], json!("gesture"));
}

// ---------------------------------------------------------------- #171 第 7 组：坐姿里的小动作、从坐姿拎起（#180 碰手的前置）
// 合成小包（照 shell/tests.rs #182 的写法）：候命、坐窗口边沿（进入 / 停住 / 退出）、被拎起（进入 / 停住 / 退出），
// 「换手」带 从姿势.坐窗口边沿（坐姿起止段），「点头」不带；bridge = 包里有没有 姿势.坐窗口边沿.拎起 过渡段。
// 只经 command / tick / interface_status / frame_desc / 宿主收到的消息驱动：Mac 上把 host.rs 换回 dev 版也能编、能看旧代码失败
const SEAT_GESTURE: &str = "姿势.坐窗口边沿.换手";
const SEAT_LIFT: &str = "姿势.坐窗口边沿.拎起";
const SEAT_MISSING: &str = "姿势.坐窗口边沿.换脚";

pub(crate) fn seat_model(bridge: bool) -> Rc<Model> {
    seat_model_extra(bridge, json!({}))
}
/// extra：再并进包里的段（段名 → {毫秒, 循环}）
fn seat_model_extra(bridge: bool, extra: Value) -> Rc<Model> {
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let mut anims = json!({
        "姿势.候命.停住": clip(1000.0, true),
        "姿势.坐窗口边沿.进入": clip(300.0, false),
        "姿势.坐窗口边沿.停住": clip(1000.0, true),
        "姿势.坐窗口边沿.退出": clip(300.0, false),
        "姿势.坐窗口边沿.换手": clip(400.0, false),
        "姿势.被拎起.进入": clip(200.0, false),
        "姿势.被拎起.停住": clip(1000.0, true),
        "姿势.被拎起.退出": clip(200.0, false),
        "动作.点头": clip(500.0, false),
        "动作.换手": clip(500.0, false)
    });
    for side in [pk::LEFT, pk::RIGHT] {
        for (phase, ms) in [("进入", 500.0), ("停住", 1000.0), ("退出", 500.0)] {
            anims[format!("姿势.坐沿伸手{side}.{phase}")] = clip(ms, phase == "停住");
        }
        anims[format!("动作.坐沿碰手{side}")] = clip(800.0, false);
    }
    if bridge {
        anims[SEAT_LIFT] = clip(250.0, false);
    }
    for (k, v) in extra.as_object().unwrap() {
        anims[k.as_str()] = v.clone();
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    Rc::new(Model::new(pack).unwrap())
}
pub(crate) fn seat_set() -> Value {
    let at = json!({(pk::BONE): "根", "x": 0, "y": 0});
    json!({
        (pk::FORMAT): "夏目动作集/1",
        (pk::ACTION): {
            "点头": {(pk::SEGMENT): "动作.点头"},
            "坐沿碰手": {(pk::SEGMENT):"动作.坐沿碰手左", (pk::FROM_POSE):{"坐沿伸手左":"动作.坐沿碰手左","坐沿伸手右":"动作.坐沿碰手右"}},
            "换手": {(pk::SEGMENT): "动作.换手", (pk::FROM_POSE): {"坐窗口边沿": SEAT_GESTURE}},
            // 坐姿段登记了、包里没有这个段文件（验收预核对第 4 条）
            "换脚": {(pk::SEGMENT): "动作.换手", (pk::FROM_POSE): {"坐窗口边沿": SEAT_MISSING}}
        },
        (pk::POSE): {
            "候命": {(pk::POSE_STAY): "姿势.候命.停住"},
            "坐沿伸手左": {(pk::POSE_ENTER):"姿势.坐沿伸手左.进入",(pk::POSE_STAY):"姿势.坐沿伸手左.停住",(pk::POSE_EXIT):"姿势.坐沿伸手左.退出"},
            "坐沿伸手右": {(pk::POSE_ENTER):"姿势.坐沿伸手右.进入",(pk::POSE_STAY):"姿势.坐沿伸手右.停住",(pk::POSE_EXIT):"姿势.坐沿伸手右.退出"},
            "坐窗口边沿": {(pk::POSE_ENTER): "姿势.坐窗口边沿.进入", (pk::POSE_STAY): "姿势.坐窗口边沿.停住", (pk::POSE_EXIT): "姿势.坐窗口边沿.退出"},
            "被拎起": {(pk::POSE_ENTER): "姿势.被拎起.进入", (pk::POSE_STAY): "姿势.被拎起.停住", (pk::POSE_EXIT): "姿势.被拎起.退出"}
        },
        (pk::ANCHORS): {"窗口座面": at, "光标握点": at, "左膝": at, "右膝": at,
            "左碰手掌心":{(pk::BONE):"根","x":-200,"y":0}, "右碰手掌心":{(pk::BONE):"根","x":200,"y":0}},
        (pk::WALK): {}
    })
}

/// 记消息和播完的段名的宿主
struct SeatHost {
    clock: Rc<std::cell::Cell<f64>>,
    /// host.now()：反馈过期按它算，默认恒为 0，要测过期的用例自己拨
    wall: Rc<std::cell::Cell<f64>>,
    sent: Rc<std::cell::RefCell<Vec<Value>>>,
    done: Rc<std::cell::RefCell<Vec<String>>>,
    /// 渲染器那边的「坐边钉画面」（sit_ext 跟着它走）：sit_pin_begin 到 sit_pin_end 之间为真
    pinned: Rc<std::cell::Cell<bool>>,
}
impl super::host::Host for SeatHost {
    /// PRO-565：拿纸声明了姿势内动作复制成功（只有 Seat::build 的 paper 用例里包里才有拿纸；别的用例里这个姿势不存在，不起作用）
    fn pose_actions(&self, pose: &str) -> Vec<String> {
        if pose == "拿纸" { vec!["复制成功".into()] } else { vec![] }
    }
    fn send(&mut self, msg: Value) {
        self.sent.borrow_mut().push(msg);
    }
    fn sit_pin_begin(&mut self) {
        self.pinned.set(true);
    }
    fn sit_pin_end(&mut self) {
        self.pinned.set(false);
    }
    fn place_window(&mut self, _: f64) {}
    fn window_x(&self) -> f64 {
        0.0
    }
    fn place_person(&mut self, _: f64) {}
    fn root_x(&self) -> f64 {
        100.0
    }
    fn foot_root(&self) -> (f64, f64) {
        (50.0, 100.0)
    }
    fn frame_size(&self) -> (Option<f64>, Option<f64>) {
        (Some(118.0), Some(141.0))
    }
    fn snapshot(&self) -> super::host::Snapshot {
        super::host::Snapshot { state: Some("idle".into()), stage: Some("稳态".into()), ..Default::default() }
    }
    fn state_poses(&self, _: &str) -> super::host::StatePoses {
        Default::default()
    }
    fn reduced_motion(&self) -> bool {
        false
    }
    fn now(&mut self) -> f64 {
        self.wall.get()
    }
    fn random(&mut self) -> f64 {
        0.5
    }
    fn clock(&mut self) -> f64 {
        self.clock.get()
    }
    fn on_event(&mut self, e: &Value) {
        if e["type"] == "complete" {
            if let Some(n) = e["name"].as_str() {
                self.done.borrow_mut().push(n.to_string());
            }
        }
    }
}

struct Seat {
    clock: Rc<std::cell::Cell<f64>>,
    wall: Rc<std::cell::Cell<f64>>,
    e: super::host::HostEngine,
    sent: Rc<std::cell::RefCell<Vec<Value>>>,
    done: Rc<std::cell::RefCell<Vec<String>>>,
    pinned: Rc<std::cell::Cell<bool>>,
    now: f64,
}
impl Seat {
    fn new(bridge: bool) -> Seat {
        Seat::with_feedback(bridge, json!({}))
    }
    fn with_feedback(bridge: bool, feedback: Value) -> Seat {
        Seat::build(bridge, feedback, false)
    }
    /// paper：包里和动作集里另有 0.3.22 的拿纸姿势和复制成功的「从拿纸」段、启用了、宿主声明了姿势内动作（PRO-565）
    fn build(bridge: bool, feedback: Value, paper: bool) -> Seat {
        use super::host::{EngineConfig, HostEngine};
        let wall = Rc::new(std::cell::Cell::new(0.0));
        let sent = Rc::new(std::cell::RefCell::new(vec![]));
        let done = Rc::new(std::cell::RefCell::new(vec![]));
        let clock = Rc::new(std::cell::Cell::new(0.0));
        let pinned = Rc::new(std::cell::Cell::new(false));
        let mut enabled = json!({"actions": ["点头", "换手", "换脚", "坐沿碰手"], "poses": ["候命", "坐窗口边沿", "被拎起", "坐沿伸手左", "坐沿伸手右"], "interactions": ["扶边坐", "牵光标", "碰手"]});
        let (mut model, mut set) = (seat_model(bridge), seat_set());
        if paper {
            let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
            model = seat_model_extra(bridge, json!({
                "姿势.拿纸.进入": clip(800.0, false), "姿势.拿纸.停住": clip(2600.0, true), "姿势.拿纸.退出": clip(800.0, false),
                "动作.复制成功": clip(3050.0, false), "动作.复制成功.从拿纸": clip(940.0, false)
            }));
            set[pk::ACTION]["复制成功"] = json!({(pk::SEGMENT): "动作.复制成功", (pk::FROM_POSE): {"拿纸": "动作.复制成功.从拿纸"}});
            set["poses"]["拿纸"] = json!({"进入": "姿势.拿纸.进入", "停住": "姿势.拿纸.停住", "退出": "姿势.拿纸.退出"});
            enabled["actions"].as_array_mut().unwrap().push(json!("复制成功"));
            enabled["poses"].as_array_mut().unwrap().push(json!("拿纸"));
        }
        let cfg = EngineConfig { model, action_set: set, enabled, feedback, local_time: Rc::new(|| (12, 0)) };
        let mut e = HostEngine::install(Box::new(SeatHost { clock: clock.clone(), wall: wall.clone(), sent: sent.clone(), done: done.clone(), pinned: pinned.clone() }), cfg).unwrap();
        e.mount.hold_frame_ms = 0.0;
        Seat { clock, wall, e, sent, done, pinned, now: 0.0 }
    }
    /// 拖到窗沿上松手坐下（同 Lua landInSeat：sit on fromDrag → sitGo），跑到坐稳
    fn seated(bridge: bool) -> Seat {
        Seat::seated_with(Seat::new(bridge))
    }
    fn seated_with(mut s: Seat) -> Seat {
        s.run(100.0);
        assert_eq!(s.cmd("sit", json!({"on": true, "fromDrag": true})), json!(true), "{}", s.status());
        assert_eq!(s.cmd("sitGo", json!({})), json!(true), "{}", s.status());
        s.run(500.0);
        let st = s.status();
        assert_eq!((st["override"].clone(), st["poses"].clone(), st["playing"].clone()), (json!("sit"), json!("坐窗口边沿"), json!(false)), "没坐稳：{st}");
        s.sent.borrow_mut().clear();
        s.done.borrow_mut().clear();
        s
    }
    fn cmd(&mut self, name: &str, arg: Value) -> Value {
        self.e.command(name, arg.as_object().unwrap())
    }
    fn status(&mut self) -> Value {
        self.e.interface_status()
    }
    fn run(&mut self, ms: f64) {
        let end = self.now + ms;
        while self.now + 1000.0 / 60.0 <= end + 1e-9 {
            self.now += 1000.0 / 60.0;
            self.clock.set(self.now);
            self.e.tick(self.now);
        }
    }
    fn clip(&self) -> String {
        self.e.player.state.name.clone()
    }
    fn done(&self) -> Vec<String> {
        self.done.borrow().clone()
    }
    fn sent(&self, ty: &str, state: &str) -> usize {
        self.sent.borrow().iter().filter(|m| m["type"] == ty && m["state"] == state).count()
    }
    /// sit out 排在拎起的第一段之前（宿主先收座板再跟手）
    fn sit_out_first(&self) -> bool {
        let s = self.sent.borrow();
        let out = s.iter().position(|m| m["type"] == "sit" && m["state"] == "out");
        let grip = s.iter().position(|m| m["type"] == "lead");
        out.is_some() && grip.is_none_or(|g| out < Some(g))
    }
}

#[test]
fn both_palms_invite_separately_repeat_hand_tap_only_returns_touch_once_body_tap_withdraws_hand_and_passes() {
    for (side, x) in [(pk::LEFT, 30), (pk::RIGHT, 70)] {
        let mut s = Seat::seated(true);
        let palm = json!({"x":x,"y":100});
        s.cmd("seatPointer", palm.clone());
        s.run(200.0);
        s.cmd("seatPointer", palm.clone());
        assert_eq!(s.clip(), "姿势.坐窗口边沿.停住");
        s.run(200.0);
        s.cmd("seatPointer", palm.clone());
        assert_eq!(s.clip(), format!("姿势.坐沿伸手{side}.进入"));
        s.run(550.0);
        for _ in 0..2 { assert_eq!(s.cmd("seatTap", palm.clone()), json!(true)); }
        assert_eq!(s.clip(), format!("动作.坐沿碰手{side}"));
        s.run(850.0);
        assert_eq!(s.clip(), format!("姿势.坐沿伸手{side}.停住"));
        let hit = format!("动作.坐沿碰手{side}");
        assert_eq!(s.done().iter().filter(|c| **c == hit).count(), 1);
        assert_eq!(s.cmd("seatTap", json!({"x":50,"y":90})), json!(false));
        s.run(150.0);
        assert_eq!(s.clip(), "姿势.坐窗口边沿.停住");
        assert_eq!(s.sent("sit","out"), 0);
    }
}

#[test]
fn leave_or_drag_away_midway_through_invite_rejoin_sit_or_pick_up_respectively() {
    for lift in [false, true] {
        let mut s = Seat::seated(true);
        let palm = json!({"x":30,"y":100});
        s.cmd("seatPointer", palm.clone());
        s.run(400.0);
        s.cmd("seatPointer", palm);
        s.run(200.0);
        assert_eq!(s.clip(), "姿势.坐沿伸手左.进入");
        if lift {
            assert_eq!(s.cmd("lead", json!({"on":true,"blendMs":80,"speed":2})), json!(true));
            s.run(100.0);
            assert_eq!(s.clip(), SEAT_LIFT);
            assert_eq!(s.e.player.state.rate, 1.0);
            s.run(500.0);
            assert_eq!(s.clip(), "姿势.被拎起.停住");
        } else {
            s.cmd("seatPointer", json!({}));
            s.run(150.0);
            assert_eq!(s.clip(), "姿势.坐窗口边沿.停住");
        }
    }
}

#[test]
fn after_settling_gesture_with_sit_clip_finishes_in_sit_back_to_sit_hold() {
    let mut s = Seat::seated(false);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(true), "旧代码在这里回「姿势交互中」：{}", s.status());
    assert_eq!(s.clip(), SEAT_GESTURE);
    let st = s.status();
    assert_eq!((st["override"].clone(), st["actions"].clone()), (json!("sit"), json!("换手")), "{st}");
    // 播的时候程序化晃脚让路
    assert!(s.e.frame_desc().view.get("seatToeSway").is_none());
    s.run(700.0);
    assert_eq!(s.done(), vec![SEAT_GESTURE.to_string()], "只播坐姿段：{:?}", s.done());
    assert_eq!(s.clip(), "姿势.坐窗口边沿.停住");
    let st = s.status();
    assert_eq!((st["override"].clone(), st["poses"].clone(), st["actions"].clone()), (json!("sit"), json!("坐窗口边沿"), Value::Null), "{st}");
    assert_eq!(s.sent("sit", "out"), 0, "覆盖不丢、不报起身");
    // 回到坐姿后还能再做一次
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(true), "{}", s.status());
}

#[test]
fn while_seated_action_without_from_pose_still_rejected() {
    let mut s = Seat::seated(false);
    assert_eq!(s.cmd("gesture", json!({"kind": "点头"})), json!(false));
    assert_eq!(s.status()["lastReason"], "姿势交互中");
    assert_eq!(s.clip(), "姿势.坐窗口边沿.停住");
    assert_eq!(s.status()["override"], "sit");
}

#[test]
fn sit_gesture_rejected_without_stall_while_sitting_down_during_gesture_or_standing_up() {
    let mut s = Seat::new(false);
    s.run(100.0);
    s.cmd("sit", json!({"on": true, "fromDrag": true}));
    s.cmd("sitGo", json!({}));
    s.run(50.0);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(false));
    assert_eq!(s.status()["lastReason"], "还没坐稳");
    s.run(500.0);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(true), "坐稳了就能播：{}", s.status());
    s.run(100.0);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(false));
    assert_eq!(s.status()["lastReason"], "坐姿小动作进行中");
    s.run(600.0);
    assert_eq!(s.cmd("sit", json!({"on": false})), json!(true));
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(false));
    assert_eq!(s.status()["lastReason"], "坐姿退出中");
    s.run(600.0);
    assert_eq!(s.sent("sit", "out"), 1);
    assert_eq!((s.status()["override"].clone(), s.status()["poses"].clone()), (Value::Null, json!("候命")));
}

// ---------------------------------------------------------------- PRO-563 黑盒：坐稳后等待位里留着的反馈一直挡住闲时轻动作
// 坐着时 feedback_drain 因 overlay 恒为 busy 不取也不清过期项，闲时动作闸只看「等待位非空」，41 秒后还被挡（MBPM1 99f17c49）
fn seat_wave_feedback() -> Value {
    json!({"feedback": {"greeting": {"actions": ["点头"], "trigger": {"feedback": "wave"}}}})
}

#[test]
fn after_settling_expired_feedback_in_wait_slot_idle_light_action_no_longer_blocked() {
    let mut s = Seat::seated_with(Seat::with_feedback(false, seat_wave_feedback()));
    s.wall.set(1000.0);
    // 坐着时不是复制 / 粘贴 / 保存的反馈只能排在等待位里
    assert_eq!(s.cmd("feedback", json!({"name": "wave"})), json!(true), "{}", s.status());
    assert_eq!(s.cmd("gesture", json!({"kind": "换手", "idle": true})), json!(false));
    assert_eq!(s.status()["lastReason"], "等待位有反馈动作，日常小动作让路", "没过期时照旧让路");
    s.wall.set(1000.0 + 5000.0 + 1.0);
    s.run(100.0);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手", "idle": true})), json!(true), "过期的反馈不该再挡住：{}", s.status());
    assert_eq!(s.clip(), SEAT_GESTURE);
}

#[test]
fn hold_pose_copy_while_seated_still_uses_sit_prop_feedback_no_take_paper() {
    // 守护（PRO-565）：反馈表写了持续姿势 拿纸，坐着（扶边坐叠加）时复制仍走 seat_feedback，不排等待位、不拿纸、不动坐姿
    let row = json!({"feedback": {"复制成功": {"actions": ["复制成功"], "continuationGroup": "纸张", "sustainedPose": "拿纸", "trigger": {"feedback": "copied"}}}});
    let mut s = Seat::seated_with(Seat::build(false, row, true));
    assert_eq!(s.cmd("feedback", json!({"name": "copied"})), json!(true), "{}", s.status());
    s.run(800.0);
    assert_eq!(s.clip(), "姿势.坐窗口边沿.停住", "{:?}", s.done());
    assert_eq!(s.status()["override"], "sit");
    assert!(s.e.state.hold.is_none(), "坐着不进持续姿势");
    assert!(s.e.state.fb_queue.is_empty());
    assert!(s.done().iter().all(|c| !c.contains("拿纸") && !c.starts_with("动作.复制成功")), "{:?}", s.done());
}

#[test]
fn after_settling_unexpired_feedback_in_wait_slot_idle_light_action_still_yields() {
    let mut s = Seat::seated_with(Seat::with_feedback(false, seat_wave_feedback()));
    s.wall.set(1000.0);
    assert_eq!(s.cmd("feedback", json!({"name": "wave"})), json!(true), "{}", s.status());
    s.wall.set(1000.0 + 4999.0);
    s.run(100.0);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手", "idle": true})), json!(false));
    assert_eq!(s.status()["lastReason"], "等待位有反馈动作，日常小动作让路");
}

#[test]
fn standing_up_during_sit_gesture_ends_gesture_first_then_plays_sit_exit() {
    let mut s = Seat::seated(false);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(true), "{}", s.status());
    s.run(150.0);
    assert_eq!(s.cmd("sit", json!({"on": false})), json!(true), "{}", s.status());
    s.run(800.0);
    assert_eq!(s.done().first().map(String::as_str), Some("姿势.坐窗口边沿.退出"), "小动作没播完就收、接坐姿退出：{:?}", s.done());
    assert_eq!(s.sent("sit", "out"), 1, "起身报 out，不卡在坐姿里");
    let st = s.status();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (Value::Null, json!("候命")), "{st}");
}

#[test]
fn pick_up_when_settled_without_transition_clip_reports_sit_out_then_sit_exit_into_pick_up() {
    let mut s = Seat::seated(false);
    assert_eq!(s.cmd("lead", json!({"on": true})), json!(true), "旧代码在这里回 lead no：{}", s.status());
    assert_eq!(s.sent("lead", "no"), 0);
    assert!(s.sit_out_first());
    assert_eq!(s.status()["override"], "lead");
    s.run(800.0);
    let done = s.done();
    let exit = done.iter().position(|c| c == "姿势.坐窗口边沿.退出");
    let lift = done.iter().position(|c| c == "姿势.被拎起.进入");
    assert!(exit.is_some() && lift.is_some() && exit < lift, "{done:?}");
    assert_eq!(s.clip(), "姿势.被拎起.停住");
    assert_eq!(s.sent("sit", "out"), 1);
}

#[test]
fn pick_up_when_settled_with_fast_path_param_works_without_transition_clip() {
    // Lua 拖动时带 speed / blendMs（natsume.lua M.drag）
    let mut s = Seat::seated(false);
    assert_eq!(s.cmd("lead", json!({"on": true, "blendMs": 80})), json!(true), "{}", s.status());
    assert!(s.sit_out_first());
    s.run(800.0);
    assert_eq!(s.clip(), "姿势.被拎起.停住", "{:?}", s.done());
    assert_eq!(s.status()["override"], "lead");
}

#[test]
fn pick_up_when_settled_with_transition_clip_plays_transition_then_picks_up_no_sit_exit() {
    let mut s = Seat::seated(true);
    assert_eq!(s.cmd("lead", json!({"on": true, "blendMs": 80})), json!(true), "{}", s.status());
    assert!(s.sit_out_first());
    assert_eq!(s.status()["override"], "lead");
    s.run(1000.0);
    let done = s.done();
    let bridge = done.iter().position(|c| c == SEAT_LIFT);
    let lift = done.iter().position(|c| c == "姿势.被拎起.进入");
    assert!(bridge.is_some() && lift.is_some() && bridge < lift, "{done:?}");
    assert!(!done.iter().any(|c| c == "姿势.坐窗口边沿.退出"), "有过渡段就不走坐姿退出：{done:?}");
    assert_eq!(s.clip(), "姿势.被拎起.停住");
    assert_eq!(s.sent("sit", "out"), 1);
}

#[test]
fn picked_up_during_sit_gesture_ends_gesture_first_then_picks_up() {
    for bridge in [true, false] {
        let mut s = Seat::seated(bridge);
        assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(true), "{}", s.status());
        s.run(150.0);
        assert_eq!(s.cmd("lead", json!({"on": true, "blendMs": 80})), json!(true), "bridge={bridge}：{}", s.status());
        assert!(s.sit_out_first());
        assert_eq!(s.status()["override"], "lead");
        s.run(1200.0);
        let done = s.done();
        assert!(!done.iter().any(|c| c == SEAT_GESTURE), "小动作当场收掉、不播完（bridge={bridge}）：{done:?}");
        if bridge {
            assert!(done.iter().any(|c| c == SEAT_LIFT), "{done:?}");
        }
        assert!(done.iter().any(|c| c == "姿势.被拎起.进入"), "{done:?}");
        assert_eq!(s.clip(), "姿势.被拎起.停住", "bridge={bridge}：{done:?}");
        assert_eq!(s.sent("sit", "out"), 1);
    }
}

#[test]
fn release_midway_through_transition_clip_lands_as_usual_no_stall() {
    let mut s = Seat::seated(true);
    s.cmd("lead", json!({"on": true}));
    s.run(100.0);
    assert_eq!(s.cmd("lead", json!({"on": false})), json!(true), "{}", s.status());
    s.cmd("land", json!({}));
    s.run(1500.0);
    let st = s.status();
    assert_eq!((st["override"].clone(), st["poses"].clone()), (Value::Null, json!("候命")), "{st} {:?}", s.done());
    // 过渡段算进被拎起：播完过渡段接被拎起的退出（带等落地的那段），不走取消退回
    assert!(s.done().iter().any(|c| c == "姿势.被拎起.退出"), "{:?}", s.done());
    assert!(!s.done().iter().any(|c| c == "内部.退回"), "{:?}", s.done());
}

// ---------------- PRO-563：坐着被拎起，过渡段播完前不能先撤掉窗口的下伸
// 体验验收（5ef15c18）：拖起一进「内部.过渡 / 姿势.坐窗口边沿.拎起」，窗口立刻缩回、人物（腿、裙摆）还画在脚底根下面，腰以下被切掉约 300 毫秒；
// 原生全屏和贴顶座板上渲染器的 sit_ext 先掉到 0（人物框 y = 窗高 - sit_ext - 框高 往下掉一截），Lua 的窗口晚一拍才缩，人物先下跳再上跳。
// 约定：有过渡段时 sit out 照旧先报（带「过渡」），但渲染器钉画面（sit_ext）留到过渡段播完、进了被拎起，
// 引擎再报 lead bridged；Lua 缩窗口并发 sitDone，那一刻才放开钉住（窗高和 sit_ext 同步变，脚底根和镜头不跳）。
fn step(s: &mut Seat) {
    s.run(17.0);
}

fn last(s: &Seat, ty: &str, state: &str) -> Option<Value> {
    s.sent.borrow().iter().rev().find(|m| m["type"] == ty && m["state"] == state).cloned()
}

#[test]
fn pick_up_when_settled_with_transition_clip_reach_pinned_until_transition_ends_bridged_reported_only_once_picked_up() {
    let mut s = Seat::seated(true);
    assert!(s.pinned.get(), "坐稳时渲染器钉着画面");
    assert_eq!(s.cmd("lead", json!({"on": true, "blendMs": 80})), json!(true), "{}", s.status());
    assert!(s.sit_out_first(), "sit out 照旧排在拎起第一段之前");
    assert_eq!(last(&s, "sit", "out").unwrap()["transition"], json!(true), "sit out 要说明窗口的下伸还留着：{:?}", s.sent.borrow());
    assert!(s.pinned.get(), "lead on 一落地就不能放开钉住：腿还画在脚底根下面");
    let mut seen_bridge = false;
    let mut entered = false;
    for _ in 0..120 {
        step(&mut s);
        let c = s.clip();
        if c.starts_with("姿势.被拎起") {
            entered = true;
            break;
        }
        seen_bridge |= c == SEAT_LIFT;
        assert!(s.pinned.get(), "过渡中（{c}）渲染器钉画面要一直留着");
        assert_eq!(s.sent("lead", "bridged"), 0, "过渡没播完不能报 bridged（{c}）");
    }
    assert!(entered && seen_bridge, "{:?}", s.done());
    assert!(s.done().iter().any(|c| c == SEAT_LIFT), "过渡段播完了：{:?}", s.done());
    assert_eq!(s.sent("lead", "bridged"), 1, "进了被拎起这一帧就报，只报一次");
    assert!(s.pinned.get(), "放开要等 Lua 缩好窗口发 sitDone，不是引擎自己放");
    assert_eq!(s.cmd("sitDone", json!({})), json!(true));
    assert!(!s.pinned.get(), "sitDone 后放开");
    s.run(1000.0);
    assert_eq!(s.sent("lead", "bridged"), 1);
    assert_eq!(s.sent("sit", "out"), 1);
    assert_eq!(s.clip(), "姿势.被拎起.停住");
}

#[test]
fn pick_up_when_settled_without_transition_clip_still_releases_pin_at_once_no_transition_no_bridged() {
    let mut s = Seat::seated(false);
    assert_eq!(s.cmd("lead", json!({"on": true, "blendMs": 80})), json!(true), "{}", s.status());
    assert!(!s.pinned.get(), "没有过渡段：和以前一样当场放开");
    assert!(last(&s, "sit", "out").unwrap().get("transition").is_none());
    s.run(1000.0);
    assert_eq!(s.sent("lead", "bridged"), 0);
}

#[test]
fn release_midway_through_transition_clip_still_reports_bridged_once_releases_only_on_lua_sit_done() {
    let mut s = Seat::seated(true);
    s.cmd("lead", json!({"on": true}));
    s.run(120.0);
    assert!(s.pinned.get(), "还在过渡段里");
    assert_eq!(s.cmd("lead", json!({"on": false})), json!(true), "{}", s.status());
    s.cmd("land", json!({}));
    s.run(1500.0);
    assert_eq!(s.sent("lead", "bridged"), 1, "过渡被打断也要让 Lua 收下伸");
    assert!(s.pinned.get(), "Lua 没发 sitDone 之前引擎不自己放");
    assert_eq!(s.cmd("sitDone", json!({})), json!(true));
    assert!(!s.pinned.get());
}

// ---------------- 验收预核对（PR #245 a16b703e）补的用例：按今天 Lua 的生产顺序走，日用行为要和 dev 一样
/// Lua 拖动时 lead on 带的参数（natsume.lua M.lift：speed = liftSpeed、blendMs = liftBlend、prepSpeed = liftPrep）
fn lua_lead() -> Value {
    json!({"on": true, "speed": 1.6, "blendMs": 80, "prepSpeed": 2})
}

#[test]
fn production_order_drag_her_while_seated_relocate_hold_then_lead_same_as_dev_no_transition_clip() {
    // natsume.lua M.lift → setGround({kind="dock"})：ground.perch 在 → 先发 sit{off, relocate, hold}，再发 lead on
    let mut runs = vec![];
    for bridge in [false, true] {
        let mut s = Seat::seated(bridge);
        assert_eq!(s.cmd("sit", json!({"on": false, "relocate": true, "hold": true})), json!(true), "{}", s.status());
        assert_eq!(s.sent("sit", "out"), 1, "relocate 当场报 out");
        assert_eq!(s.status()["override"], Value::Null);
        assert_eq!(s.cmd("lead", lua_lead()), json!(true), "bridge={bridge}：{}", s.status());
        assert_eq!(s.sent("lead", "no"), 0);
        assert_eq!(s.status()["override"], "lead");
        s.run(1200.0);
        let done = s.done();
        assert!(!done.iter().any(|c| c == SEAT_LIFT), "今天的顺序走不到过渡段（bridge={bridge}）：{done:?}");
        assert_eq!(s.clip(), "姿势.被拎起.停住", "bridge={bridge}：{done:?}");
        assert_eq!(s.sent("sit", "out"), 1, "sit out 只报一次");
        runs.push(done);
    }
    assert_eq!(runs[0], runs[1], "包里有没有过渡段，今天的顺序播的段都一样");
}

#[test]
fn production_order_drag_her_while_edge_sitting_on_window_lead_still_returns_no_while_standing_up() {
    // roam 的扶边坐（M.sitDown：sit on 不带 fromDrag，ground 没有 perch）：拖动时 setGround 走 standUp，先发 sit off（不带 relocate），
    // 再发 lead on。引擎这时在播坐姿退出（覆盖还是 sit），dev 上回 lead no、Lua 照没牵光标拎（悬空）；这条路不能变
    for bridge in [false, true] {
        let mut s = Seat::new(bridge);
        s.run(100.0);
        assert_eq!(s.cmd("sit", json!({"on": true})), json!(true), "{}", s.status());
        assert_eq!(s.cmd("sitGo", json!({})), json!(true), "{}", s.status());
        s.run(600.0);
        assert_eq!((s.status()["override"].clone(), s.status()["poses"].clone()), (json!("sit"), json!("坐窗口边沿")), "{}", s.status());
        s.sent.borrow_mut().clear();
        s.done.borrow_mut().clear();
        assert_eq!(s.cmd("sit", json!({"on": false})), json!(true), "{}", s.status());
        assert_eq!(s.cmd("lead", lua_lead()), json!(false), "bridge={bridge}：{}", s.status());
        assert_eq!(s.sent("lead", "no"), 1);
        assert_eq!(s.sent("sit", "out"), 0, "坐姿退出播完才报 out");
        s.run(800.0);
        let done = s.done();
        assert_eq!(done.first().map(String::as_str), Some("姿势.坐窗口边沿.退出"), "bridge={bridge}：{done:?}");
        assert!(!done.iter().any(|c| c == SEAT_LIFT || c == "姿势.被拎起.进入"), "{done:?}");
        assert_eq!(s.sent("sit", "out"), 1);
        assert_eq!((s.status()["override"].clone(), s.status()["poses"].clone()), (Value::Null, json!("候命")), "{}", s.status());
    }
}

#[test]
fn sit_down_then_stand_up_during_normal_action_not_hard_cut_as_sit_gesture() {
    // 点头播着时 sit on / sitGo：坐姿排在点头后面，覆盖已经是 sit；这时 sit off 不能把点头硬切成坐姿停住（验收预核对第 3 条）
    let mut s = Seat::new(false);
    s.run(100.0);
    assert_eq!(s.cmd("gesture", json!({"kind": "点头"})), json!(true), "{}", s.status());
    s.run(50.0);
    assert_eq!(s.cmd("sit", json!({"on": true})), json!(true), "{}", s.status());
    assert_eq!(s.cmd("sitGo", json!({})), json!(true), "{}", s.status());
    assert_eq!(s.clip(), "动作.点头", "坐姿排在点头后面");
    s.run(50.0);
    s.cmd("sit", json!({"on": false}));
    assert!(!s.clip().starts_with("姿势.坐窗口边沿"), "点头被硬切成坐姿（{}）", s.clip());
    s.run(1500.0);
    let done = s.done();
    assert!(!done.iter().any(|c| c == "姿势.坐窗口边沿.退出"), "没坐下过，不该播起身：{done:?}");
    assert_eq!(s.status()["override"], Value::Null, "{} {done:?}", s.status());
}

#[test]
fn sit_clip_registered_but_pack_lacks_clip_file_still_rejected_without_stall() {
    let mut s = Seat::seated(false);
    assert_eq!(s.cmd("gesture", json!({"kind": "换脚"})), json!(false), "{}", s.status());
    assert_eq!(s.status()["lastReason"], "姿势交互中");
    assert_eq!(s.clip(), "姿势.坐窗口边沿.停住");
    let st = s.status();
    assert_eq!((st["override"].clone(), st["poses"].clone(), st["actions"].clone()), (json!("sit"), json!("坐窗口边沿"), Value::Null), "{st}");
    // 不卡：好的坐姿小动作照样能播，起身照常
    assert_eq!(s.cmd("gesture", json!({"kind": "换手"})), json!(true), "{}", s.status());
    s.run(700.0);
    assert_eq!(s.cmd("sit", json!({"on": false})), json!(true), "{}", s.status());
    s.run(600.0);
    assert_eq!(s.sent("sit", "out"), 1);
    assert_eq!(s.status()["override"], Value::Null);
}

#[test]
fn picked_up_during_sped_up_sit_gesture_transition_interpolation_does_not_inherit_gesture_speed() {
    // 验收预核对 #245 P2：插值段（内部.过渡）沿用当前倍速，2 倍速的小动作中拎起，80 毫秒的插值只剩 40 毫秒
    let mut s = Seat::seated(true);
    assert_eq!(s.cmd("gesture", json!({"kind": "换手", "speed": 2})), json!(true), "{}", s.status());
    s.run(50.0);
    assert_eq!(s.e.player.state.rate, 2.0);
    assert_eq!(s.cmd("lead", lua_lead()), json!(true), "{}", s.status());
    assert_eq!(s.clip(), crate::play::runtime::BLEND_CLIP);
    assert_eq!(s.e.player.state.rate, 1.0, "插值按 1 倍速播满 blendMs");
    s.run(1200.0);
    assert!(s.done().iter().any(|c| c == SEAT_LIFT), "{:?}", s.done());
    assert_eq!(s.clip(), "姿势.被拎起.停住");
}

// ---------------------------------------------------------------- #171 第 2 组（PR-7）：复制、粘贴、保存的反馈按顺序接
// 合成小包：候命、两个长动作（占着手）、复制成功 / 粘贴成功 / 保存完成（段长照真包 3050 / 3400 / 3750 毫秒）、
// 同组连按用的甲……己（各 500 毫秒）、不写接续组的挥手 / 背手。反馈表：复制、粘贴、保存同组「纸张」，k1..k6 同组「连按」。
// 只经 command / tick / state.reason / 宿主收到的 complete 驱动：Mac 上把 host.rs 换回 b1e8ec71 也能编、能看旧代码失败
const FB_PAPER: [(&str, &str, f64); 3] = [("copied", "复制成功", 3050.0), ("pasted", "粘贴成功", 3400.0), ("saved", "保存完成", 3750.0)];
const FB_BURST: [&str; 6] = ["甲", "乙", "丙", "丁", "戊", "己"];

fn fb_model() -> Rc<Model> {
    let clip = |ms: f64, looped: bool| json!({(pk::DURATION_MS): ms, (pk::LOOP): looped});
    let mut anims = json!({
        "姿势.候命.停住": clip(1000.0, true),
        "动作.长动作": clip(2000.0, false),
        "动作.很长": clip(7000.0, false),
        "动作.挥手": clip(600.0, false),
        "动作.背手": clip(600.0, false)
    });
    for (_, n, ms) in FB_PAPER {
        anims[format!("动作.{n}")] = clip(ms, false);
    }
    for n in FB_BURST {
        anims[format!("动作.{n}")] = clip(500.0, false);
    }
    let pack = Pack::from_value(&json!({
        (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 10,
        (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
        (pk::SLOTS): [{(pk::NAME): "身", (pk::BONE): "根", (pk::ATTACHMENTS): "a"}],
        (pk::ATTACHMENTS): {"身": {"a": {(pk::IMAGE): "a.png", (pk::WIDTH): 10, (pk::HEIGHT): 10}}},
        (pk::ANIMATIONS): anims
    }))
    .unwrap();
    Rc::new(Model::new(pack).unwrap())
}
fn fb_names() -> Vec<String> {
    let mut v: Vec<String> = ["长动作", "很长", "挥手", "背手"].iter().map(|s| s.to_string()).collect();
    v.extend(FB_PAPER.iter().map(|x| x.1.to_string()));
    v.extend(FB_BURST.iter().map(|s| s.to_string()));
    v
}
fn fb_set() -> Value {
    let mut acts = serde_json::Map::new();
    for n in fb_names() {
        acts.insert(n.clone(), json!({(pk::SEGMENT): format!("动作.{n}")}));
    }
    json!({(pk::FORMAT): "夏目动作集/1", (pk::ACTION): acts, (pk::POSE): {"候命": {(pk::POSE_STAY): "姿势.候命.停住"}}, (pk::WALK): {}})
}
fn fb_table() -> Value {
    let mut rows = serde_json::Map::new();
    for (k, n, _) in FB_PAPER {
        rows.insert(n.into(), json!({"actions": [n], "continuationGroup": "纸张", "trigger": {"feedback": k}}));
    }
    for (i, n) in FB_BURST.iter().enumerate() {
        rows.insert(format!("连按{}", i + 1), json!({"actions": [n], "continuationGroup": "连按", "trigger": {"feedback": format!("k{}", i + 1)}}));
    }
    rows.insert("greeting".into(), json!({"actions": ["挥手"], "trigger": {"feedback": "wave"}}));
    rows.insert("backToDesktop".into(), json!({"actions": ["背手"], "trigger": {"feedback": "desktop"}}));
    json!({"feedback": rows})
}

/// 时钟可控、记播完的段名的宿主（反馈的过期按 host.now() 算，WarnHost / SeatHost 的 now 恒为 0 测不了）
struct FbHost {
    now: Rc<std::cell::Cell<f64>>,
    done: Rc<std::cell::RefCell<Vec<String>>>,
}
impl super::host::Host for FbHost {
    fn send(&mut self, _: Value) {}
    fn place_window(&mut self, _: f64) {}
    fn window_x(&self) -> f64 {
        0.0
    }
    fn place_person(&mut self, _: f64) {}
    fn root_x(&self) -> f64 {
        100.0
    }
    fn foot_root(&self) -> (f64, f64) {
        (50.0, 100.0)
    }
    fn frame_size(&self) -> (Option<f64>, Option<f64>) {
        (Some(118.0), Some(141.0))
    }
    fn snapshot(&self) -> super::host::Snapshot {
        super::host::Snapshot { state: Some("idle".into()), stage: Some("稳态".into()), ..Default::default() }
    }
    fn state_poses(&self, _: &str) -> super::host::StatePoses {
        Default::default()
    }
    fn reduced_motion(&self) -> bool {
        false
    }
    fn now(&mut self) -> f64 {
        self.now.get()
    }
    fn random(&mut self) -> f64 {
        0.5
    }
    fn clock(&mut self) -> f64 {
        self.now.get()
    }
    fn on_event(&mut self, e: &Value) {
        if e["type"] == "complete" {
            if let Some(n) = e["name"].as_str() {
                self.done.borrow_mut().push(n.to_string());
            }
        }
    }
}

struct Fb {
    e: super::host::HostEngine,
    now: Rc<std::cell::Cell<f64>>,
    done: Rc<std::cell::RefCell<Vec<String>>>,
}
impl Fb {
    fn new() -> Fb {
        use super::host::{EngineConfig, HostEngine};
        let now = Rc::new(std::cell::Cell::new(0.0));
        let done = Rc::new(std::cell::RefCell::new(vec![]));
        let enabled = json!({"actions": fb_names(), "poses": ["候命"], "interactions": []});
        let cfg = EngineConfig { model: fb_model(), action_set: fb_set(), enabled, feedback: fb_table(), local_time: Rc::new(|| (12, 0)) };
        let mut e = HostEngine::install(Box::new(FbHost { now: now.clone(), done: done.clone() }), cfg).unwrap();
        e.mount.hold_frame_ms = 0.0;
        let mut f = Fb { e, now, done };
        f.run(100.0);
        f
    }
    fn cmd(&mut self, name: &str, arg: Value) -> Value {
        self.e.command(name, arg.as_object().unwrap())
    }
    fn feedback(&mut self, key: &str) -> Value {
        self.cmd("feedback", json!({"name": key}))
    }
    fn run(&mut self, ms: f64) {
        let end = self.now.get() + ms;
        while self.now.get() + 1000.0 / 60.0 <= end + 1e-9 {
            self.now.set(self.now.get() + 1000.0 / 60.0);
            let t = self.now.get();
            self.e.tick(t);
        }
    }
    /// 播完的动作段（按播完的先后）
    fn actions(&self) -> Vec<String> {
        self.done.borrow().iter().filter(|n| n.starts_with("动作.")).cloned().collect()
    }
    fn reason(&self) -> Option<String> {
        self.e.state.reason.clone()
    }
}

#[test]
fn copy_paste_save_within_one_second_all_play_in_arrival_order_not_bumped_by_later() {
    let mut f = Fb::new();
    assert_eq!(f.feedback("copied"), json!(true), "{:?}", f.reason());
    f.run(50.0);
    assert_eq!(f.e.player.state.name, "动作.复制成功", "闲着来的照旧马上播");
    f.run(250.0);
    assert_eq!(f.feedback("pasted"), json!(true), "{:?}", f.reason());
    f.run(300.0);
    assert_eq!(f.feedback("saved"), json!(true), "{:?}", f.reason());
    assert_ne!(f.reason().as_deref(), Some("反馈被新的顶掉：粘贴成功"), "粘贴被保存顶掉了");
    // 复制 3050 + 粘贴 3400 播完，保存才轮到：它到达后约 5.85 秒，不能按 5 秒过期丢
    f.run(12000.0);
    assert_eq!(f.actions(), vec!["动作.复制成功", "动作.粘贴成功", "动作.保存完成"], "{:?}", f.reason());
}

#[test]
fn same_group_pressed_six_times_wait_slot_keeps_latest_two_in_order() {
    let mut f = Fb::new();
    assert_eq!(f.cmd("gesture", json!({"kind": "长动作"})), json!(true), "{:?}", f.reason());
    f.run(50.0); // 动作真的播起来再发反馈
    for i in 1..=6 {
        f.run(150.0);
        assert_eq!(f.feedback(&format!("k{i}")), json!(true), "k{i}：{:?}", f.reason());
    }
    // 排满 2 条再来的顶掉最早的：最后一次（己）进来时顶掉的是丁（等待位里是 丁、戊）
    assert_eq!(f.reason().as_deref(), Some("反馈被新的顶掉：丁"));
    f.run(5000.0);
    assert_eq!(f.actions(), vec!["动作.长动作", "动作.戊", "动作.己"], "最多接 2 条、按到达顺序：{:?}", f.reason());
}

#[test]
fn press_same_key_six_times_cooldown_blocks_only_one_queued() {
    let mut f = Fb::new();
    assert_eq!(f.cmd("gesture", json!({"kind": "长动作"})), json!(true));
    f.run(50.0); // 动作真的播起来再发反馈
    assert_eq!(f.feedback("copied"), json!(true));
    for _ in 0..5 {
        f.run(150.0);
        assert_eq!(f.feedback("copied"), json!(false));
        assert_eq!(f.reason().as_deref(), Some("反馈冷却中"));
    }
    f.run(8000.0);
    assert_eq!(f.actions(), vec!["动作.长动作", "动作.复制成功"]);
}

#[test]
fn each_queued_in_group_expires_when_due_dropped_if_past_at_its_turn() {
    let mut f = Fb::new();
    // 很长（7 秒）占着手：复制、粘贴都排着。7.1 秒时复制轮到（到达 6.9 秒，没过 8 秒，播）；
    // 复制播完约 10.15 秒，粘贴到达已 9.85 秒，过期丢
    assert_eq!(f.cmd("gesture", json!({"kind": "很长"})), json!(true));
    f.run(50.0); // 动作真的播起来再发反馈
    f.run(100.0);
    assert_eq!(f.feedback("copied"), json!(true));
    f.run(100.0);
    assert_eq!(f.feedback("pasted"), json!(true));
    f.run(16000.0);
    assert_eq!(f.actions(), vec!["动作.很长", "动作.复制成功"], "{:?}", f.reason());
}

#[test]
fn feedback_without_continuation_group_still_keeps_only_latest() {
    let mut f = Fb::new();
    assert_eq!(f.cmd("gesture", json!({"kind": "长动作"})), json!(true));
    f.run(50.0); // 动作真的播起来再发反馈
    assert_eq!(f.feedback("wave"), json!(true));
    f.run(100.0);
    assert_eq!(f.feedback("desktop"), json!(true));
    assert_eq!(f.reason().as_deref(), Some("反馈被新的顶掉：挥手"));
    f.run(4000.0);
    assert_eq!(f.actions(), vec!["动作.长动作", "动作.背手"]);
    // 同组排着时来了不同组的：照旧清掉等待位、只留它
    assert_eq!(f.cmd("gesture", json!({"kind": "长动作"})), json!(true));
    f.run(50.0); // 动作真的播起来再发反馈
    f.run(100.0);
    assert_eq!(f.feedback("k1"), json!(true));
    f.run(100.0);
    assert_eq!(f.feedback("k2"), json!(true));
    f.run(11000.0); // 等打招呼的冷却过去
    let before = f.actions().len();
    assert_eq!(f.cmd("gesture", json!({"kind": "长动作"})), json!(true));
    f.run(50.0); // 动作真的播起来再发反馈
    assert_eq!(f.feedback("k3"), json!(true));
    f.run(100.0);
    assert_eq!(f.feedback("k4"), json!(true));
    f.run(100.0);
    assert_eq!(f.feedback("wave"), json!(true));
    assert_eq!(f.reason().as_deref(), Some("反馈被新的顶掉：丁"));
    f.run(4000.0);
    assert_eq!(f.actions()[before..].to_vec(), vec!["动作.长动作", "动作.挥手"]);
}
