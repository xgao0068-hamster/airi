//! 五官：按五官配置（表情、眨眼、口型、visible、slotOverrides、表情事件）给五官槽选图，编译成每帧直接套用的槽动作表。
//!
//! 优化：JS 每帧按字符串查配方、查附件表。这里把「表情 × 眨眼 × 口型 × visible」编译成一张
//! 「槽 → 动作」表（[`FaceTable`]），每帧只按表改附件下标；表在 [`FaceState`] 里按表情缓存，
//! 所以表情事件切换也不重新编译。missing / fallbacks 要看每帧的透明度和矩阵，在 apply 时按表算。
//! 对照：`Model::sample` 和帧引擎都走这一份逻辑，没有第二套实现。
use crate::pack_keys as pk;
use crate::math::{self, M2};
use crate::pack::{js_keys, js_to_string, Pack};
use crate::sampler::SlotState;
use crate::{Error, Result};
use serde_json::{Map, Value};

/// 五官配置：和 JS 一样是一个对象，只看 expression / followEvents / blink / mouth / visible / slotOverrides
pub type FaceConfig = Map<String, Value>;

pub const ROLES: [&str; 4] = ["眉", "眼", "嘴", "脸红"];

#[derive(Clone, Debug, PartialEq)]
pub struct Fallback {
    pub slot: String,
    pub expression: String,
    pub role: String,
    pub to: String,
}

/// 每个槽的五官角色：['眉','眼','嘴','脸红'].find(role => keys.some(key => /(^|-)role/.test(key)))
pub fn roles(pack: &Pack) -> Vec<Option<u8>> {
    pack.slots
        .iter()
        .map(|s| {
            ROLES
                .iter()
                .position(|role| s.attachments.iter().any(|a| a.key.starts_with(role) || a.key.contains(&format!("-{role}"))))
                .map(|r| r as u8)
        })
        .collect()
}

pub(crate) fn truthy(v: Option<&Value>) -> bool {
    match v {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_f64().is_some_and(|f| f != 0.0 && !f.is_nan()),
        Some(Value::String(s)) => !s.is_empty(),
        _ => true,
    }
}

#[derive(Clone, Copy, Debug)]
enum Action {
    /// 配方 / 眨眼 / 口型选到的键
    Set(u32),
    /// 回退到 normal 的键（槽有效时记 fallbacks）
    Fallback(u32),
    /// 清空；`report` 为真时槽有效就记 missing
    Clear { report: bool },
}

/// 一组（表情、眨眼、口型、visible）编译成的槽动作表
#[derive(Clone, Debug)]
pub struct FaceTable {
    /// 最终表情名（缺配方时已回到 normal）
    pub expression: String,
    /// 表 / 眨眼 / 口型缺失信息（和槽无关的部分，次序同 JS）
    pre_missing: Vec<String>,
    actions: Vec<(u16, Action)>,
}

/// 编译好的五官配置（不含随时间的表情事件）：同一配置在各帧复用
#[derive(Clone, Debug)]
pub struct FaceState {
    pub config: FaceConfig,
    base_expression: String,
    follow_events: bool,
    blink: String,
    blink_value: Value,
    mouth: Option<Value>,
    invisible: bool,
    overrides: Vec<SlotOverride>,
    tables: Vec<Cached>,
}

#[derive(Clone, Debug)]
struct SlotOverride {
    slot: u16,
    attachment: Option<Option<u32>>,
    opacity: Option<f64>,
    blend: Option<f64>,
}

impl FaceState {
    /// 编译五官配置；slotOverrides 的错误引用在这里报（JS 在每帧 resolve 时报，文字相同）
    pub fn new(pack: &Pack, config: &FaceConfig) -> Result<FaceState> {
        let base_expression = if truthy(config.get("expression")) { js_to_string(&config["expression"]) } else { "normal".into() };
        let blink_val = config.get("blink");
        let (blink, blink_value) = if truthy(blink_val) {
            (js_to_string(blink_val.unwrap()), blink_val.unwrap().clone())
        } else {
            ("open".to_string(), Value::String("open".into()))
        };
        let mut overrides = vec![];
        if let Some(ov) = config.get("slotOverrides") {
            match ov {
                Value::Object(ov) => {
                    for name in js_keys(ov) {
                        let Some(&si) = pack.slot_index.get(name) else { return Err(Error::new(format!("非法插槽覆盖：{name}"))) };
                        let o = match &ov[name] {
                            Value::Object(m) => m,
                            Value::Array(_) => continue,
                            _ => return Err(Error::new(format!("非法插槽覆盖：{name}"))),
                        };
                        let mut so = SlotOverride { slot: si as u16, attachment: None, opacity: None, blend: None };
                        if let Some(a) = o.get("attachment") {
                            so.attachment = Some(match a {
                                Value::Null => None,
                                v => {
                                    let k = js_to_string(v);
                                    match pack.slots[si].has_real(&k) {
                                        Some(i) if v.is_string() => Some(i),
                                        _ => return Err(Error::new(format!("插槽覆盖附件不存在：{name}/{k}"))),
                                    }
                                }
                            });
                        }
                        if let Some(v) = o.get("opacity") {
                            let Some(x) = v.as_f64().filter(|x| x.is_finite() && (0.0..=1.0).contains(x)) else {
                                return Err(Error::new(format!("插槽覆盖透明度须在0至1：{name}")));
                            };
                            so.opacity = Some(x);
                        }
                        if let Some(v) = o.get("blend") {
                            match v.as_f64().filter(|x| x.is_finite() && (0.0..=1.0).contains(x)) {
                                Some(x) if pack.blend_format => so.blend = Some(x),
                                _ => return Err(Error::new(format!("插槽覆盖混合须在/1.3或/1.4中为0至1：{name}"))),
                            }
                        }
                        overrides.push(so);
                    }
                }
                v if truthy(Some(v)) => return Err(Error::new("slotOverrides 须为对象")),
                _ => {}
            }
        }
        Ok(FaceState {
            config: config.clone(),
            base_expression,
            follow_events: !matches!(config.get("followEvents"), Some(Value::Bool(false))),
            blink,
            blink_value,
            mouth: config.get("mouth").cloned(),
            invisible: matches!(config.get("visible"), Some(Value::Bool(false))),
            overrides,
            tables: vec![],
        })
    }

    /// 这一刻生效的表情名（配置 + 表情事件）
    fn expression_at<'a>(&'a self, events: &'a [(f64, String)], time: f64) -> &'a str {
        let mut e: &str = &self.base_expression;
        if self.follow_events {
            for (at, cue) in events {
                if *at <= time {
                    if let Some(x) = cue.strip_prefix("表情:") {
                        e = x;
                    }
                }
            }
        }
        e
    }

    /// 这一刻表情对应的动作表下标；第一次见到的表情才编译（之后每帧零分配）
    fn table_index(&mut self, pack: &Pack, roles: &[Option<u8>], events: &[(f64, String)], time: f64) -> usize {
        let found = {
            let e = self.expression_at(events, time);
            self.tables.iter().position(|t| t.expression_in == e)
        };
        match found {
            Some(i) => i,
            None => {
                let e = self.expression_at(events, time).to_string();
                let t = compile(pack, roles, &e, &self.blink, self.mouth.as_ref(), self.invisible);
                self.tables.push(Cached { expression_in: e, table: t });
                self.tables.len() - 1
            }
        }
    }

    /// resolve：改 slots 的附件 / 透明 / 混合，返回动作表下标（[`FaceState::expression`] 取最终表情名）。
    /// `report` 为 None 时不收集 missing / fallbacks（帧引擎用，零分配）
    #[allow(clippy::too_many_arguments)]
    pub fn apply(&mut self, pack: &Pack, roles: &[Option<u8>], events: &[(f64, String)], time: f64, slots: &mut [SlotState], world: &[M2], report: Option<(&mut Vec<String>, &mut Vec<Fallback>)>) -> usize {
        let ti = self.table_index(pack, roles, events, time);
        let t = &self.tables[ti].table;
        match report {
            Some((missing, fallbacks)) => {
                missing.extend(t.pre_missing.iter().cloned());
                for &(si, a) in &t.actions {
                    let si = si as usize;
                    let st = &mut slots[si];
                    let active = st.opacity > 1e-10 && math::det(&world[pack.slots[si].bone]).abs() > 1e-12;
                    match a {
                        Action::Set(k) => st.attachment = Some(k),
                        Action::Fallback(k) => {
                            st.attachment = Some(k);
                            if active {
                                let role = roles[si].unwrap() as usize;
                                fallbacks.push(Fallback { slot: pack.slots[si].name.clone(), expression: t.expression.clone(), role: ROLES[role].into(), to: pack.slots[si].keys[k as usize].clone() });
                            }
                        }
                        Action::Clear { report } => {
                            st.attachment = None;
                            if report && active {
                                missing.push(pack.slots[si].name.clone());
                            }
                        }
                    }
                }
            }
            None => {
                for &(si, a) in &t.actions {
                    slots[si as usize].attachment = match a {
                        Action::Set(k) | Action::Fallback(k) => Some(k),
                        Action::Clear { .. } => None,
                    };
                }
            }
        }
        for o in &self.overrides {
            let st = &mut slots[o.slot as usize];
            if let Some(a) = o.attachment {
                st.attachment = a;
            }
            if let Some(x) = o.opacity {
                st.opacity = x;
            }
            if let Some(x) = o.blend {
                st.blend = Some(x);
            }
        }
        ti
    }

    /// 动作表下标 → 最终表情名
    pub fn expression(&self, table: usize) -> &str {
        &self.tables[table].table.expression
    }

    /// Pose.face：{...config, expression, blink, mouth}
    pub fn face_value(&self, expression: &str) -> FaceConfig {
        let mut face = self.config.clone();
        face.insert("expression".into(), Value::String(expression.to_string()));
        face.insert("blink".into(), self.blink_value.clone());
        match &self.mouth {
            Some(v) => {
                face.insert("mouth".into(), v.clone());
            }
            None => {
                face.shift_remove("mouth");
            }
        }
        face
    }

    /// 有没有 slotOverrides（帧缓存据此判断能不能缓存）
    pub fn has_overrides(&self) -> bool {
        !self.overrides.is_empty()
    }
}

#[derive(Clone, Debug)]
struct Cached {
    expression_in: String,
    table: FaceTable,
}

/// 编译一张动作表（给每个五官槽选图）
fn compile(pack: &Pack, roles: &[Option<u8>], expression_in: &str, blink: &str, mouth: Option<&Value>, invisible: bool) -> FaceTable {
    let recipes = &pack.face.expressions;
    let mut expression = expression_in.to_string();
    let mut pre_missing = vec![];
    if !recipes.iter().any(|r| r.0 == expression) && !recipes.is_empty() {
        pre_missing.push(format!("表情:{expression}"));
        expression = "normal".into();
    }
    let empty = crate::pack::Recipe::default();
    let recipe = recipes.iter().find(|r| r.0 == expression).map(|r| &r.1).unwrap_or(&empty);
    let mut choices: [Vec<String>; 4] = std::array::from_fn(|i| recipe.list(ROLES[i]).to_vec());
    let blink_map = &pack.face.blink;
    if blink != "open" {
        let mut key = blink_map.iter().find(|b| b.0 == blink).map(|b| b.0.clone());
        if key.is_none() && (blink == "half" || blink == "closed") {
            let prefix = if blink == "closed" { "blink_closed-" } else { "blink_half-" };
            key = blink_map.iter().find(|b| b.1.iter().any(|v| v.starts_with(prefix))).map(|b| b.0.clone());
        }
        match key {
            Some(k) => choices[1] = blink_map.iter().find(|b| b.0 == k).unwrap().1.clone(),
            None => {
                choices[1] = vec![];
                pre_missing.push(format!("眨眼:{blink}"));
            }
        }
    }
    // Object.hasOwn(口型, mouth) 按 JS 属性键（undefined → "undefined"）
    let mouth_key = match mouth {
        None => "undefined".to_string(),
        Some(v) => js_to_string(v),
    };
    let mouth_present = matches!(mouth, Some(v) if !v.is_null());
    if let Some(m) = pack.face.mouth.iter().find(|m| m.0 == mouth_key) {
        choices[2] = m.1.clone();
    } else if mouth_present {
        choices[2] = vec![];
        pre_missing.push(format!("口型:{mouth_key}"));
    }
    let normal = recipes.iter().find(|r| r.0 == "normal").map(|r| &r.1);
    let mut actions = vec![];
    for (si, role) in roles.iter().enumerate() {
        let Some(role) = role.map(|r| r as usize) else { continue };
        let slot = &pack.slots[si];
        if invisible {
            actions.push((si as u16, Action::Clear { report: false }));
            continue;
        }
        if let Some(i) = choices[role].iter().find_map(|k| slot.has_real(k)) {
            actions.push((si as u16, Action::Set(i)));
        } else if recipe.has(ROLES[role]) || (role == 2 && mouth_present) || (role == 1 && blink != "open") {
            let nk = normal.map(|r| r.list(ROLES[role])).unwrap_or(&[]).iter().find_map(|k| slot.has_real(k));
            match (nk, role != 3) {
                (Some(i), true) => actions.push((si as u16, Action::Fallback(i))),
                _ => actions.push((si as u16, Action::Clear { report: !(role == 3 && choices[role].is_empty()) })),
            }
        }
    }
    FaceTable { expression, pre_missing, actions }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pack::Pack;
    use serde_json::json;

    fn pack() -> Pack {
        Pack::from_value(&json!({
            (pk::FORMAT): "夏目骨骼包/1.4", (pk::VERSION): "t", (pk::PIXEL_DENSITY): 1,
            (pk::SKELETON): [{(pk::NAME): "根", (pk::PARENT): null}],
            (pk::SLOTS): [{(pk::NAME): "眼", (pk::BONE): "根", (pk::ATTACHMENTS): "normal-眼"}, {(pk::NAME): "嘴", (pk::BONE): "根", (pk::ATTACHMENTS): "normal-嘴"}, {(pk::NAME): "脸红", (pk::BONE): "根", (pk::ATTACHMENTS): null}],
            (pk::ATTACHMENTS): {
                "眼": {"normal-眼": {(pk::IMAGE): "a", (pk::WIDTH): 2, (pk::HEIGHT): 2}, "smile-眼": {(pk::IMAGE): "b", (pk::WIDTH): 2, (pk::HEIGHT): 2}, "blink_closed-眼": {(pk::IMAGE): "c", (pk::WIDTH): 2, (pk::HEIGHT): 2}},
                "嘴": {"normal-嘴": {(pk::IMAGE): "d", (pk::WIDTH): 2, (pk::HEIGHT): 2}, "mouth_open-嘴": {(pk::IMAGE): "e", (pk::WIDTH): 2, (pk::HEIGHT): 2}},
                "脸红": {"脸红-1": {(pk::IMAGE): "f", (pk::WIDTH): 2, (pk::HEIGHT): 2}}
            },
            (pk::ANIMATIONS): {(pk::SEGMENT): {(pk::DURATION_MS): 100, (pk::EVENTS): [[50, "表情:smile"]]}},
            (pk::FACES): {(pk::EXPRESSION): {"normal": {"眼": "normal-眼", "嘴": "normal-嘴", "脸红": null}, "smile": {"眼": "smile-眼", "嘴": "缺的嘴"}},
                     (pk::BLINK): ["blink_closed-眼"], (pk::MOUTH): {"张开": "mouth_open-嘴"}}
        }))
        .unwrap()
    }

    fn run(cfg: Value, t: f64) -> (Vec<Option<u32>>, Vec<String>, Vec<Fallback>, String) {
        let p = pack();
        let roles = roles(&p);
        let mut fs = FaceState::new(&p, cfg.as_object().unwrap()).unwrap();
        let mut slots: Vec<SlotState> = p.slots.iter().map(|s| SlotState { attachment: s.setup, opacity: 1.0, blend: Some(0.0) }).collect();
        let world = vec![math::identity()];
        let (mut m, mut f) = (vec![], vec![]);
        let events = &p.animation("段").unwrap().events;
        let ti = fs.apply(&p, &roles, events, t, &mut slots, &world, Some((&mut m, &mut f)));
        (slots.iter().map(|s| s.attachment).collect(), m, f, fs.expression(ti).to_string())
    }

    #[test]
    fn event_switches_expression_and_reverts() {
        let (a, m, f, e) = run(json!({}), 60.0);
        assert_eq!(e, "smile");
        assert_eq!(a[0], Some(1)); // smile-眼
        assert_eq!(a[1], Some(0)); // 缺的嘴 → 回退 normal-嘴
        assert_eq!(f.len(), 1);
        assert!(m.is_empty());
    }
    #[test]
    fn blink_and_mouth() {
        let (a, m, _, e) = run(json!({"blink": "closed", "mouth": "张开", "followEvents": false}), 60.0);
        assert_eq!(e, "normal");
        assert_eq!(a[0], Some(2));
        assert_eq!(a[1], Some(1));
        assert!(m.is_empty());
    }
    #[test]
    fn missing_expression_recorded_as_missing() {
        let (_, m, _, e) = run(json!({"expression": "没有", "followEvents": false}), 0.0);
        assert_eq!(e, "normal");
        assert_eq!(m, vec!["表情:没有".to_string()]);
    }
    #[test]
    fn invisible_clears_face_parts() {
        let (a, _, _, _) = run(json!({"visible": false}), 0.0);
        assert_eq!(a, vec![None, None, None]);
    }
    #[test]
    fn slot_override_error() {
        let p = pack();
        assert!(FaceState::new(&p, json!({"slotOverrides": {"眼": {"attachment": "无"}}}).as_object().unwrap()).is_err());
        assert!(FaceState::new(&p, json!({"slotOverrides": {"无槽": {}}}).as_object().unwrap()).is_err());
    }
}
