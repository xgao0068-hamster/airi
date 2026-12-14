//! 参数绑定：ParameterState —— 电子钟字形、电量；overrides(clip) 给出要并进 face.slotOverrides 的槽覆盖。
//! 每帧拼五官（Runtime::frame_face）：face = {...播放器五官, slotOverrides: {...(原 slotOverrides||{}), ...overrides}}，见 [`apply_overrides`]。
use crate::pack_keys as pk;
use crate::pack::js_keys;
use crate::{Error, Result};
use serde_json::{Map, Value};

#[derive(Clone, Debug)]
pub struct ParameterState {
    /// None = 跟本机时间
    pub clock: Option<String>,
    pub battery: String,
}
impl Default for ParameterState {
    fn default() -> Self {
        ParameterState { clock: None, battery: "绿".into() }
    }
}

fn valid_clock(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 5
        && b[2] == b':'
        && b[0].is_ascii_digit()
        && b[1].is_ascii_digit()
        && b[3].is_ascii_digit()
        && b[4].is_ascii_digit()
        && ((b[0] == b'0' || b[0] == b'1') || (b[0] == b'2' && b[1] <= b'3'))
        && b[3] <= b'5'
}

impl ParameterState {
    /// update(parameters)：{电子钟: "HH:MM"|null, 电量: "红"|"绿"}
    pub fn update(&mut self, p: &Map<String, Value>) -> Result<()> {
        let mut next = self.clone();
        for (k, v) in p {
            match k.as_str() {
                "电子钟" => match v {
                    Value::Null => next.clock = None,
                    Value::String(s) if valid_clock(s) => next.clock = Some(s.clone()),
                    _ => return Err(Error::new("电子钟须为00:00至23:59，或null恢复本机时间")),
                },
                "电量" => match v.as_str() {
                    Some(s @ ("红" | "绿")) => next.battery = s.into(),
                    _ => return Err(Error::new("电量只支持红或绿")),
                },
                _ => return Err(Error::new(format!("未知动作参数：{k}"))),
            }
        }
        *self = next;
        Ok(())
    }

    /// overrides(clip)；`now_hm` 只在电子钟跟本机时间时调用，返回 (时, 分)
    pub fn overrides(&self, action_set: &Value, clip: &str, now_hm: impl Fn() -> (u32, u32)) -> Map<String, Value> {
        let mut out = Map::new();
        let bindings = action_set.get(pk::PARAMETER_BINDINGS);
        let applies = |b: &Value| match b.get(pk::APPLICABLE_ACTIONS) {
            None | Some(Value::Null) => true,
            Some(Value::Array(a)) => a.iter().any(|x| x.as_str() == Some(clip)),
            Some(_) => false,
        };
        if let Some(clock) = bindings.and_then(|b| b.get("电子钟")).filter(|c| !c.is_null()) {
            if applies(clock) {
                let text = match &self.clock {
                    Some(t) => t.clone(),
                    None => {
                        let (h, m) = now_hm();
                        format!("{h:02}:{m:02}")
                    }
                };
                let digits: Vec<char> = text.replacen(':', "", 1).chars().collect();
                let table = clock.get(pk::DIGIT_ATTACHMENT);
                if let Some(Value::Array(slots)) = clock.get(pk::DIGIT_SLOT) {
                    for (i, s) in slots.iter().enumerate() {
                        let mut o = Map::new();
                        // 数字附件[digit] 缺就是 undefined：JSON 里只能不写这个键
                        if let Some(v) = digits.get(i).and_then(|d| table.and_then(|t| t.get(d.to_string()))) {
                            o.insert("attachment".into(), v.clone());
                        }
                        out.insert(s.as_str().unwrap_or("").to_string(), Value::Object(o));
                    }
                }
            }
        }
        if let Some(battery) = bindings.and_then(|b| b.get("电池")).filter(|c| !c.is_null()) {
            if applies(battery) {
                if let Some(Value::Object(slots)) = battery.get(pk::SLOTS) {
                    for s in js_keys(slots) {
                        let mut o = Map::new();
                        if let Some(v) = slots[s].get(&self.battery) {
                            o.insert("attachment".into(), v.clone());
                        }
                        out.insert(s.clone(), Value::Object(o));
                    }
                }
            }
        }
        out
    }
}

/// 每帧拼五官的拼法：overrides 非空时 face.slotOverrides = {...旧, ...overrides}
pub fn apply_overrides(face: &Map<String, Value>, over: &Map<String, Value>) -> Map<String, Value> {
    if over.is_empty() {
        return face.clone();
    }
    let mut f = face.clone();
    let mut so = match face.get("slotOverrides") {
        Some(Value::Object(m)) => m.clone(),
        _ => Map::new(),
    };
    for (k, v) in over {
        so.insert(k.clone(), v.clone());
    }
    f.insert("slotOverrides".into(), Value::Object(so));
    f
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn digital_clock_override() {
        let set = json!({(pk::PARAMETER_BINDINGS): {"电子钟": {(pk::DIGIT_SLOT): ["d0", "d1", "d2", "d3"], (pk::DIGIT_ATTACHMENT): {"0": "零", "1": "一", "2": "二", "3": "三", "4": "四"}, (pk::APPLICABLE_ACTIONS): ["捧钟"]}}});
        let mut ps = ParameterState::default();
        ps.update(json!({"电子钟": "12:34"}).as_object().unwrap()).unwrap();
        let o = ps.overrides(&set, "捧钟", || (0, 0));
        assert_eq!(o["d0"]["attachment"], "一");
        assert_eq!(o["d3"]["attachment"], "四");
        assert!(ps.overrides(&set, "别的段", || (0, 0)).is_empty());
        assert!(ps.update(json!({"电子钟": "24:00"}).as_object().unwrap()).is_err());
        let p2 = ParameterState::default();
        assert_eq!(p2.overrides(&set, "捧钟", || (3, 1))["d1"]["attachment"], "三"); // 跟本机时间 03:01
        let f = apply_overrides(json!({"expression": "smile"}).as_object().unwrap(), &o);
        assert_eq!(f["slotOverrides"]["d1"]["attachment"], "二");
        assert_eq!(f["expression"], "smile");
    }
}
