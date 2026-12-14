//! 资源单文件 `夏目引擎资源/1` 解包（骨骼包 + 动作集 + 图片 data URL）、resolveImage、inferActionSet。
//! validateActionSet / ActionCatalog（含取消接续策略校验）未移植。
use crate::pack_keys as pk;
use crate::pack::{js_keys, obj, Pack};
use crate::{Error, Result};
use serde_json::{json, Map, Value};

pub struct Resource {
    pub pack: Pack,
    /// 动作集原样（`夏目动作集/1`）；参数绑定由 [`crate::params::ParameterState`] 读取
    pub action_set: Value,
    /// 图片路径 → `data:image/png;base64,...`
    pub images: Map<String, Value>,
}

impl Resource {
    /// 解包（含图片 data URL）
    pub fn from_slice(bytes: &[u8]) -> Result<Resource> {
        Resource::parse(bytes, true)
    }
    /// 解包但不读图片（渲染器自己从包目录读 PNG 时用；wasm 端用这个，省一份 base64 的内存）
    pub fn without_images(bytes: &[u8]) -> Result<Resource> {
        Resource::parse(bytes, false)
    }
    /// 原生程序装包（渲染器、原生宿主用这个）：映射文件、流式解析，不读图。
    /// 和 `without_images` 的结果一样，只是动作集里 Rust 侧不读的大块（[`UNUSED_SET_KEYS`]）不留。
    pub fn open(path: &std::path::Path) -> Result<Resource> {
        let map = crate::mapped::Mapped::open(path)?;
        Resource::parse_with(map.bytes(), false, UNUSED_SET_KEYS)
    }
    /// unpackHostConfig：`夏目引擎资源/1` 解出骨骼包、动作集、图片；否则把输入当骨骼包，动作集用 inferActionSet。
    /// 按段解析：骨骼包直接从原始 JSON 片段装，不建整棵树
    fn parse(bytes: &[u8], images: bool) -> Result<Resource> {
        Resource::parse_with(bytes, images, &[])
    }
    /// `skip`：动作集里不解析的键（不建它们的 JSON 树）
    fn parse_with(bytes: &[u8], images: bool, skip: &[&str]) -> Result<Resource> {
        let text = std::str::from_utf8(bytes).map_err(|_| Error::new("资源不是 UTF-8"))?;
        let top = crate::pack::entries(text)?;
        let is_resource = top.iter().any(|(k, v)| k == pk::FORMAT && crate::pack::parse_value(v.get()).ok().as_ref().and_then(Value::as_str) == Some(pk::RESOURCE_FORMAT));
        if !is_resource {
            let pack = Pack::from_json(text)?;
            let set = infer_action_set(&crate::pack::parse_value(text)?);
            return Ok(Resource { pack, action_set: set, images: Map::new() });
        }
        let (mut pack, mut set, mut imgs) = (None, None, Map::new());
        for (k, raw) in top {
            match k.as_str() {
                pk::SKELETON_PACK if raw.get() != "null" => pack = Some(Pack::from_json(raw.get())?),
                pk::ACTION_SET if raw.get() != "null" => {
                    set = Some(match crate::pack::entries(raw.get()) {
                        Ok(items) if !skip.is_empty() => {
                            let mut m = Map::new();
                            for (k, v) in items {
                                if !skip.contains(&k.as_str()) {
                                    m.insert(k, crate::pack::parse_value(v.get())?);
                                }
                            }
                            Value::Object(m)
                        }
                        _ => crate::pack::parse_value(raw.get())?,
                    })
                }
                pk::IMAGES if images => {
                    if let Value::Object(m) = crate::pack::parse_value(raw.get())? {
                        imgs = m;
                    }
                }
                _ => {}
            }
        }
        let (Some(pack), Some(set)) = (pack, set) else { return Err(Error::new("引擎资源缺骨骼包或动作集")) };
        Ok(Resource { pack, action_set: set, images: imgs })
    }
    /// resolveImage(path)：返回 data URL；不合法时报错
    pub fn resolve_image(&self, path: &str) -> Result<&str> {
        let bad = || Error::new(format!("资源缺合法PNG字节：{path}"));
        let s = self.images.get(path).and_then(|v| v.as_str()).ok_or_else(bad)?;
        let body = s.strip_prefix("data:image/png;base64,").ok_or_else(bad)?;
        let trimmed = body.trim_end_matches('=');
        if trimmed.is_empty() || !trimmed.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'+' || b == b'/') {
            return Err(bad());
        }
        Ok(s)
    }
}

/// 动作集里 Rust 侧（播放调度、参数、取消接续）不读的键：美术的编排记录等，0.3.8 里约 0.8 MB JSON。
/// `Resource::open` 不留它们（建成 JSON 树要几万个小块）
pub const UNUSED_SET_KEYS: &[&str] = &[pk::EDITOR_LAYOUT, pk::BRANCH_ORIGIN, pk::REVISION_BASIS];

/// inferActionSet(pack)
pub fn infer_action_set(pack: &Value) -> Value {
    let mut actions = Map::new();
    let mut poses: Map<String, Value> = Map::new();
    let mut walk = Map::new();
    if let Some(anims) = obj(pack.get(pk::ANIMATIONS)) {
        for name in js_keys(anims) {
            if let Some(rest) = name.strip_prefix("动作.") {
                actions.insert(rest.to_string(), json!({(pk::SEGMENT): name}));
            }
            if let Some(rest) = name.strip_prefix("姿势.") {
                for kind in [pk::POSE_ENTER, pk::POSE_STAY, pk::POSE_EXIT] {
                    if let Some(p) = rest.strip_suffix(&format!(".{kind}")) {
                        if !p.is_empty() {
                            let e = poses.entry(p.to_string()).or_insert_with(|| json!({}));
                            e.as_object_mut().unwrap().insert(kind.into(), Value::String(name.clone()));
                        }
                    }
                }
            }
        }
        for d in [pk::RIGHT, pk::LEFT] {
            if anims.contains_key(&format!("走.{d}.循环")) {
                walk.insert(d.into(), json!({}));
            }
        }
    }
    poses.retain(|_, v| v.get(pk::POSE_STAY).is_some());
    json!({(pk::FORMAT): "夏目动作集/1", (pk::VERSION): pack.get(pk::VERSION).cloned().unwrap_or(Value::Null), (pk::ACTION): actions, (pk::POSE): poses, (pk::WALK): walk})
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn single_entry_unpack() {
        let j = r#"{"格式":"夏目引擎资源/1","骨骼包":{"格式":"夏目骨骼包/1.4","版本":"v","每点像素":2,"骨骼":[{"名":"根","父":null}],"插槽":[],"附件":{},"动画":{"姿势.站.停住":{"毫秒":10}}},"动作集":{"格式":"夏目动作集/1"},"图片":{"a.png":"data:image/png;base64,AAAA"}}"#;
        let r = Resource::from_slice(j.as_bytes()).unwrap();
        assert_eq!(r.pack.density, 2.0);
        assert!(r.resolve_image("a.png").is_ok());
        assert!(r.resolve_image("b.png").is_err());
        assert!(Resource::without_images(j.as_bytes()).unwrap().images.is_empty());
        // 普通骨骼包：推断动作集
        let p = r#"{"格式":"夏目骨骼包/1.4","版本":"v","每点像素":1,"骨骼":[{"名":"根","父":null}],"插槽":[],"附件":{},"动画":{"姿势.站.停住":{"毫秒":10},"动作.挥手":{"毫秒":5}}}"#;
        let r = Resource::from_slice(p.as_bytes()).unwrap();
        assert_eq!(r.action_set[pk::POSE]["站"][pk::POSE_STAY], "姿势.站.停住");
        assert_eq!(r.action_set[pk::ACTION]["挥手"][pk::SEGMENT], "动作.挥手");
    }
}
