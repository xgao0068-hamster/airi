//! 外壳配置（`夏目外壳.json`）：页面状态机（状态机2.json 全文）、正面姿势、连续手臂的姿势值、布局常数。
//! 由 `compare/shell-reference.js config` 从宿主页（桌面宿主.html 内联的 DATA）抽出来；以后由生成宿主页的脚本直接写。
use crate::{Error, Result};
use serde_json::{Map, Value};
use std::collections::HashSet;

/// 手臂姿势值：左右两侧各 5 个数（肩到腕的目标点 x、y、腕角、搭手阶段……，见 连续手臂.js）
pub type ArmPose = [[f64; 5]; 2];

/// 姿势边（只留两头都是正面姿势的，同 身体.js 构造时的过滤）
#[derive(Clone, Debug)]
pub struct Edge {
    pub from: String,
    pub to: String,
    pub ms: f64,
    /// `路径代价 ?? 毫秒`
    pub cost: f64,
    pub pending_art: bool,
}

/// 布局常数（1 倍点）
#[derive(Clone, Debug)]
pub struct Layout {
    /// 人物框宽（宿主页 框宽）
    pub box_w: f64,
    /// 人物框高，含上下安全边（宿主页 框高）
    pub box_h: f64,
    pub safe_bottom: f64,
    pub safe_top: f64,
    /// 旧甲画布（1075×1463）按 contain 放进显示框的偏移和缩放
    pub off_x: f64,
    pub s: f64,
    /// 旧甲画布里的脚底根 x（548）
    pub root_src: f64,
    /// 气泡底边离人物框顶多远
    pub gap: f64,
    /// 气泡宽
    pub bubble_w: f64,
}

#[derive(Clone, Debug)]
pub struct ShellConfig {
    /// 状态机2.json 全文（状态、事件、姿势名称、手部切换……）
    pub sm: Value,
    pub edges: Vec<Edge>,
    pub front: HashSet<String>,
    /// 按清单里的次序（`nearest` 平手时取前面的）
    pub arm: Vec<(String, ArmPose)>,
    pub expressions: HashSet<String>,
    /// 正面站立帧（快照的「帧」）、朝向、承重脚
    pub stand: String,
    pub facing: String,
    pub load_foot: Option<Value>,
    /// 人物框左边缘在 0 时的脚底锚点 x
    pub anchor0: f64,
    pub layout: Layout,
    /// 反应半拍（手部切换.反应毫秒 ?? 320）
    pub reaction_ms: f64,
    /// 姿势内动作（#236，`姿势内动作`：姿势名 → 动作名单）：引擎在这个姿势里播名单上的动作，播完回这个姿势的停住、不接候命。
    /// 由宿主声明、不放进美术的动作集（动作集格式校验不认新字段）；没有这一项 = 空表，行为同以前
    pub pose_actions: Vec<(String, Vec<String>)>,
    /// 保持姿势（PRO-635，`保持姿势`：姿势名数组）：状态机一直要的、没有姿势内动作的姿势（递茶）。world 摆位置时不 reset 回候命
    /// （keeps_held_pose）。没有这一项 = 空表，行为同以前
    pub pose_keeps: Vec<String>,
    /// 返场段（#280，`返场段`：姿势名 → 段名）：这个姿势进过一次以后再进（被叫、点她后 Lua 返场，被拎起放下、动作播完接回），
    /// 不播进入段、播这一段（从候命直接接回停住）。段不在包里时照旧走进入段。没有这一项 = 空表，行为同以前
    pub pose_returns: Vec<(String, String)>,
    /// 语音姿势（PRO-564，`语音姿势`：事件名 → 姿势名）：按住说话、麦克风真开始收音的那一轮（listen_start 的 payload 带 `ear`），
    /// listen_start 的回话姿势用 `listen_start` 那项（侧耳听），同一轮松手的 listen_end 用 `listen_end` 那项（等字）。
    /// 状态还是 listen / think（Lua 那边认状态名）。包里没有这个姿势或没启用时按状态原来的姿势摆。没有这一项 = 空表，行为同以前
    pub voice_poses: Vec<(String, String)>,
    /// 姿势直转（PRO-564，`姿势直转`：{从姿势: {到姿势: 段名}}）：停在「从姿势」时要换成「到姿势」，播这一段，
    /// 不经候命（不播从姿势的退出和到姿势的进入）。段不在包里时照旧先退出再进入。没有这一项 = 空表，行为同以前
    pub pose_links: Vec<(String, String, String)>,
}

impl ShellConfig {
    pub fn from_json(v: &Value) -> Result<ShellConfig> {
        let bad = |m: &str| Error::new(format!("外壳配置：{m}"));
        let sm = v.get("stateMachine").cloned().ok_or_else(|| bad("缺 状态机"))?;
        let front: HashSet<String> = v.get("frontPoses").and_then(|x| x.as_array()).ok_or_else(|| bad("缺 正面姿势"))?.iter().filter_map(|x| x.as_str().map(String::from)).collect();
        let edges = sm
            .get("poseEdges")
            .and_then(|x| x.as_array())
            .map(|a| a.as_slice())
            .unwrap_or(&[])
            .iter()
            .filter_map(|e| {
                let (f, t) = (e.get("from")?.as_str()?, e.get("to")?.as_str()?);
                if !(front.contains(f) && front.contains(t)) {
                    return None;
                }
                let ms = e.get("ms").and_then(|x| x.as_f64()).unwrap_or(f64::NAN);
                let cost = match e.get("pathCost") {
                    None | Some(Value::Null) => ms,
                    Some(x) => x.as_f64().unwrap_or(f64::NAN),
                };
                Some(Edge { from: f.into(), to: t.into(), ms, cost, pending_art: crate::face::truthy(e.get("artPending")) })
            })
            .collect();
        let mut arm = vec![];
        for p in v.get("armPoses").and_then(|x| x.as_array()).ok_or_else(|| bad("缺 手臂姿势"))? {
            let name = p.get(0).and_then(|x| x.as_str()).ok_or_else(|| bad("手臂姿势名"))?;
            let mut q = [[0.0; 5]; 2];
            for (s, side) in q.iter_mut().enumerate() {
                for (j, x) in side.iter_mut().enumerate() {
                    *x = p.get(1).and_then(|a| a.get(s)).and_then(|a| a.get(j)).and_then(|x| x.as_f64()).ok_or_else(|| bad("手臂姿势值"))?;
                }
            }
            arm.push((name.to_string(), q));
        }
        let l = v.get("layout").ok_or_else(|| bad("缺 布局"))?;
        let n = |k: &str| l.get(k).and_then(|x| x.as_f64()).ok_or_else(|| bad(&format!("布局.{k}")));
        let layout = Layout {
            box_w: n("frameWidth")?,
            box_h: n("frameHeight")?,
            safe_bottom: n("bottomSafeMargin")?,
            safe_top: n("topSafeMargin")?,
            off_x: n("offX")?,
            s: n("s")?,
            root_src: n("armRootOrigin")?,
            gap: n("bubbleGap")?,
            bubble_w: n("bubbleWidth")?,
        };
        let reaction_ms = sm.get("handSwitch").and_then(|h| h.get("reactionMs")).and_then(|x| x.as_f64()).unwrap_or(320.0);
        let mut pose_actions = vec![];
        if let Some(m) = v.get("poseActions") {
            let m = m.as_object().ok_or_else(|| bad("姿势内动作必须是 {姿势: [动作…]}"))?;
            for (pose, list) in m {
                let names = list.as_array().filter(|a| a.iter().all(Value::is_string)).ok_or_else(|| bad(&format!("姿势内动作.{pose} 必须是动作名数组")))?;
                pose_actions.push((pose.clone(), names.iter().filter_map(|x| x.as_str().map(String::from)).collect()));
            }
        }
        let mut pose_keeps = vec![];
        if let Some(m) = v.get("holdPoses") {
            let m = m.as_array().filter(|a| a.iter().all(Value::is_string)).ok_or_else(|| bad("保持姿势必须是姿势名数组"))?;
            pose_keeps.extend(m.iter().filter_map(|x| x.as_str().map(String::from)));
        }
        let mut pose_returns = vec![];
        if let Some(m) = v.get("returnSegments") {
            let m = m.as_object().ok_or_else(|| bad("返场段必须是 {姿势: 段名}"))?;
            for (pose, clip) in m {
                let clip = clip.as_str().ok_or_else(|| bad(&format!("返场段.{pose} 必须是段名")))?;
                pose_returns.push((pose.clone(), clip.to_string()));
            }
        }
        let mut voice_poses = vec![];
        if let Some(m) = v.get("voicePose") {
            let m = m.as_object().ok_or_else(|| bad("语音姿势必须是 {事件: 姿势名}"))?;
            for (event, pose) in m {
                let pose = pose.as_str().ok_or_else(|| bad(&format!("语音姿势.{event} 必须是姿势名")))?;
                voice_poses.push((event.clone(), pose.to_string()));
            }
        }
        let mut pose_links = vec![];
        if let Some(m) = v.get("poseDirect") {
            let m = m.as_object().ok_or_else(|| bad("姿势直转必须是 {从姿势: {到姿势: 段名}}"))?;
            for (from, tos) in m {
                let tos = tos.as_object().ok_or_else(|| bad(&format!("姿势直转.{from} 必须是 {{到姿势: 段名}}")))?;
                for (to, clip) in tos {
                    let clip = clip.as_str().ok_or_else(|| bad(&format!("姿势直转.{from}.{to} 必须是段名")))?;
                    pose_links.push((from.clone(), to.clone(), clip.to_string()));
                }
            }
        }
        Ok(ShellConfig {
            edges,
            front,
            arm,
            expressions: v.get("expression").and_then(|x| x.as_array()).map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect()).unwrap_or_default(),
            stand: v.get("standingFrame").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            facing: v.get("facing").and_then(|x| x.as_str()).unwrap_or("front").to_string(),
            load_foot: v.get("supportFoot").cloned(),
            anchor0: v.get("initialAnchorX").and_then(|x| x.as_f64()).ok_or_else(|| bad("缺 初始锚点x"))?,
            layout,
            reaction_ms,
            pose_actions,
            pose_keeps,
            pose_returns,
            voice_poses,
            pose_links,
            sm,
        })
    }

    pub fn state(&self, id: &str) -> Option<&Map<String, Value>> {
        self.sm.get("state").and_then(|s| s.get(id)).and_then(|s| s.as_object())
    }
    pub fn event(&self, id: &str) -> Option<&Map<String, Value>> {
        self.sm.get("events").and_then(|s| s.get(id)).and_then(|s| s.as_object())
    }
    pub fn pose_name<'a>(&'a self, p: &'a str) -> &'a str {
        self.sm.get("poseNames").and_then(|m| m.get(p)).and_then(|x| x.as_str()).filter(|x| !x.is_empty()).unwrap_or(p)
    }
    /// 能在姿势 `pose` 里播、播完回它停住的动作（shell.json 姿势内动作；没声明给空）
    pub fn pose_actions(&self, pose: &str) -> &[String] {
        self.pose_actions.iter().find(|x| x.0 == pose).map(|x| x.1.as_slice()).unwrap_or(&[])
    }
    /// 姿势 `pose` 是不是保持姿势（shell.json 保持姿势；没声明给 false）
    pub fn pose_kept(&self, pose: &str) -> bool {
        self.pose_keeps.iter().any(|x| x == pose)
    }
    /// 姿势 `pose` 的返场段（shell.json 返场段；没声明给 None）
    pub fn pose_return(&self, pose: &str) -> Option<&str> {
        self.pose_returns.iter().find(|x| x.0 == pose).map(|x| x.1.as_str())
    }
    /// 语音这一轮（带 ear）事件 `event` 的回话姿势（shell.json 语音姿势；没声明给 None）
    pub fn voice_pose(&self, event: &str) -> Option<&str> {
        self.voice_poses.iter().find(|x| x.0 == event).map(|x| x.1.as_str())
    }
    /// 从姿势 `from` 直转到姿势 `to` 的段（shell.json 姿势直转；没声明给 None）
    pub fn pose_link(&self, from: &str, to: &str) -> Option<&str> {
        self.pose_links.iter().find(|x| x.0 == from && x.1 == to).map(|x| x.2.as_str())
    }
    pub fn arm_pose(&self, p: &str) -> Option<ArmPose> {
        self.arm.iter().find(|x| x.0 == p).map(|x| x.1)
    }
    /// 屏幕x(x, 不镜像, 左)：`左 + offX + x·s`（同 身体.js，运算次序也一样）
    pub fn screen_x(&self, x: f64, left: f64) -> f64 {
        left + self.layout.off_x + x * self.layout.s
    }
    /// 脚底根在人物框里的 x（`屏幕x(548, false, 0)`）
    pub fn root_offset(&self) -> f64 {
        self.screen_x(self.layout.root_src, 0.0)
    }
}
