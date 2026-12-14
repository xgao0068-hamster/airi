//! 动作目录：动作 / 姿势查表、参数绑定选段、宿主能不能播。
use crate::pack_keys as pk;
use crate::params::ParameterState;
use crate::{Error, Result};
use serde_json::Value;

pub struct Catalog {
    pub set: Value,
}

impl Catalog {
    pub fn new(set: Value) -> Catalog {
        Catalog { set }
    }
    /// action(name)
    pub fn action(&self, name: &str) -> Result<&Value> {
        self.set.get(pk::ACTION).and_then(|a| a.get(name)).ok_or_else(|| Error::new(format!("动作集没有动作：{name}")))
    }
    /// pose(name)
    pub fn pose(&self, name: &str) -> Result<&Value> {
        self.set.get(pk::POSE).and_then(|a| a.get(name)).ok_or_else(|| Error::new(format!("动作集没有姿势：{name}")))
    }
    /// 姿势的某一段（进入 / 停住 / 退出）
    pub fn pose_clip(&self, pose: &str, kind: &str) -> Option<String> {
        self.set.get(pk::POSE)?.get(pose)?.get(kind)?.as_str().map(String::from)
    }
    pub fn has_pose(&self, pose: &str) -> bool {
        self.pose_clip(pose, pk::POSE_STAY).is_some()
    }
    /// resolveAction(name, parameters, fromPose) → (段, 是否从姿势直达)
    pub fn resolve_action(&self, name: &str, params: &ParameterState, from_pose: Option<&str>) -> Result<(String, bool)> {
        let action = self.action(name)?;
        let direct = from_pose.and_then(|p| action.get(pk::FROM_POSE).and_then(|m| m.get(p)).and_then(|v| v.as_str()).filter(|s| !s.is_empty()));
        let mut clip = direct.map(String::from).or_else(|| action.get(pk::SEGMENT).and_then(|v| v.as_str()).map(String::from)).unwrap_or_default();
        if let Some(Value::Object(bindings)) = self.set.get(pk::PARAMETER_BINDINGS) {
            for (kind, binding) in bindings {
                let triggers: Vec<&str> = match binding.get(pk::TRIGGER_ACTIONS) {
                    Some(Value::Array(a)) => a.iter().filter_map(|x| x.as_str()).collect(),
                    _ if kind == "电池" => vec!["接上电源"],
                    _ => vec![],
                };
                if !triggers.contains(&name) {
                    continue;
                }
                let parameter = binding.get(pk::PARAMETER).and_then(|v| v.as_str()).unwrap_or(if kind == "电池" { "电量" } else { kind.as_str() });
                let value: Option<String> = match parameter {
                    "电量" => Some(params.battery.clone()),
                    "电子钟" => params.clock.clone(),
                    _ => None,
                };
                let key = value.clone().unwrap_or_else(|| "null".into());
                let table = binding.get(pk::PARAMETER_VALUES);
                let pick = table.and_then(|t| t.get(&key)).and_then(|v| v.as_str()).filter(|s| !s.is_empty()).map(String::from).or_else(|| {
                    if kind == "电池" {
                        let alt = if value.as_deref() == Some("红") { "red" } else { "green" };
                        table.and_then(|t| t.get(alt)).and_then(|v| v.as_str()).filter(|s| !s.is_empty()).map(String::from)
                    } else {
                        None
                    }
                });
                if let Some(c) = pick {
                    clip = c;
                }
            }
        }
        Ok((clip, direct.is_some()))
    }
    /// hostSupports(entry)
    pub fn host_supports(&self, entry: &Value, has_clip: impl Fn(&str) -> bool) -> bool {
        let deps_ok = match entry.get(pk::DEPENDENCIES) {
            Some(Value::Array(a)) => a.iter().all(|n| n.as_str().is_some_and(&has_clip)),
            _ => true,
        };
        // 11-12：宿主扩框要求（坐下）宿主已接（gesture ready / gestureGo / out / gestureDone），能播
        let takeover = crate::face::truthy(entry.get(pk::HOST_TAKEOVER));
        deps_ok && !takeover
    }
    /// 动作集 运行约束[段名]
    pub fn run_constraints(&self, clip: &str) -> Value {
        self.set.get(pk::CONSTRAINTS).and_then(|m| m.get(clip)).cloned().unwrap_or_else(|| Value::Object(Default::default()))
    }
}
