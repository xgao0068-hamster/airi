//! 粘贴动作的接卡握手。只有准备好真实窗口的宿主可以选接管变体。
use crate::pack_keys as pk;
use super::host::{with_rt, Eng, Up};
use super::runtime::Phase;
use serde_json::{json, Map, Value};

const ACTION: &str = "粘贴成功_宿主接管";
const CUE: &str = "卡片接管";

#[derive(PartialEq)]
enum Stage { Prepared, Playing, Offered, Owned }

pub(crate) struct PasteCard {
    id: u64,
    segment: String,
    slot: String,
    key: String,
    stage: Stage,
}

impl Eng<'_> {
    pub(super) fn paste_card(&mut self, arg: &Map<String, Value>) -> bool {
        let Some(id) = arg.get("id").and_then(Value::as_u64).filter(|&id| id > 0) else {
            return self.no("接卡缺少请求编号");
        };
        let Some(op) = arg.get("op").and_then(Value::as_str) else {
            return self.no("接卡缺少操作");
        };
        if op == "prepare" {
            return self.prepare_paste_card(id);
        }
        let Some(card) = &mut self.st.paste_card else { return false };
        if card.id != id {
            return false;
        }
        match op {
            "start" if card.stage == Stage::Prepared => {
                if !self.paste_card_idle() {
                    self.end_paste_card("rejected");
                    return false;
                }
                self.st.paste_card.as_mut().unwrap().stage = Stage::Playing;
                if let Err(e) = with_rt!(self, |rt, p, up| rt.action_prep(p, ACTION, None, None, up)) {
                    self.end_paste_card("rejected");
                    return self.no(&e.0);
                }
                self.host.send(json!({"type":"pasteCard", "id":id, "state":"started"}));
                self.wake();
                true
            }
            "accept" if card.stage == Stage::Offered => {
                card.stage = Stage::Owned;
                self.wake();
                true
            }
            "placed" if card.stage == Stage::Owned => {
                self.end_paste_card("placed");
                true
            }
            "cancel" => {
                self.end_paste_card("cancelled");
                self.wake();
                true
            }
            _ => false,
        }
    }

    fn paste_card_idle(&self) -> bool {
        self.st.overlay.is_none() && self.st.ext_gesture.is_none() && self.p.sequence.is_none()
            && self.rt.pose_name() == Some("候命") && self.rt.phase() == Phase::Stay
            && !self.host.reduced_motion()
    }

    fn prepare_paste_card(&mut self, id: u64) -> bool {
        let card = (|| {
            let r = self.st.set.get(pk::PASTE_ASSET)?;
            let segment = r.get(pk::SEGMENT)?.as_str()?;
            let slot = r.get(pk::CARD_SLOT)?.as_str()?;
            let key = r.get(pk::CARD_ATTACHMENT)?.as_str()?;
            let clip = self.model.pack.animation(segment)?;
            let binding = self.st.set.get(pk::ACTION)?.get(ACTION)?.get(pk::SEGMENT)?.as_str()?;
            if binding != segment || !clip.events.iter().any(|(_, name)| name == CUE) {
                return None;
            }
            let s = &self.model.pack.slots[*self.model.pack.slot_index.get(slot)?];
            let image = s.attachments.get(s.has_real(key)? as usize)?.image.to_string();
            Some((PasteCard { id, segment: segment.into(), slot: slot.into(), key: key.into(), stage: Stage::Prepared }, image))
        })();
        if self.st.paste_card.is_none() && self.paste_card_idle() {
            if let Some((card, image)) = card {
                self.st.paste_card = Some(card);
                self.host.send(json!({"type":"pasteCard", "id":id, "state":"ready", "image":image}));
                return true;
            }
        }
        self.host.send(json!({"type":"pasteCard", "id":id, "state":"rejected"}));
        false
    }

    pub(super) fn paste_card_cue(&mut self, segment: &str, time: f64) {
        let Some(card) = self.st.paste_card.as_ref() else { return };
        if card.stage != Stage::Playing || card.segment != segment {
            return;
        }
        // 在资源切掉附件前读取四角；交出的仍是那张完整卡片。
        let geometry = (|| {
            let face = self.rt.frame_face(self.p);
            let before = self.model.sample(segment, (time - 0.0001).max(0.0), &face, None).ok()?;
            let mut items = self.model.drawables(&before, Some(&card.slot)).ok()?.into_iter();
            let item = items.next()?;
            if item.uv.as_slice() != [0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0] {
                return None;
            }
            let &[x0, y0, x1, y1, _, _, x3, y3] = item.positions.as_slice() else { return None };
            let view = self.view_of();
            let k = view["zoom"].as_f64()? / self.model.pack.density;
            let root_x = view["rootX"].as_f64()?;
            let root_y = view["rootY"].as_f64()?;
            let mut extent = [f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];
            for point in item.positions.chunks_exact(2) {
                let (x, y) = (f64::from(point[0]), f64::from(point[1]));
                extent[0] = extent[0].min(x);
                extent[1] = extent[1].min(y);
                extent[2] = extent[2].max(x);
                extent[3] = extent[3].max(y);
            }
            let [x, y, right, bottom] = extent;
            let (w, h) = (right - x, bottom - y);
            (w > 0.0 && h > 0.0).then(|| json!({
                "x": root_x + x*k, "y": root_y + y*k,
                "w": w*k, "h": h*k,
                "transform": {
                    "m11": f64::from(x1 - x0)/w, "m12": f64::from(y1 - y0)/w,
                    "m21": f64::from(x3 - x0)/h, "m22": f64::from(y3 - y0)/h,
                    "tX": (f64::from(x0) - x)*k, "tY": (f64::from(y0) - y)*k
                }
            }))
        })();
        let Some(frame) = geometry else {
            self.end_paste_card("cancelled");
            return;
        };
        let card = self.st.paste_card.as_mut().unwrap();
        card.stage = Stage::Offered;
        self.host.send(json!({"type":"pasteCard", "id":card.id, "state":"handoff", "frame":frame}));
    }

    pub(super) fn hold_paste_card(&self, face: &mut Map<String, Value>) {
        if let Some(card) = &self.st.paste_card {
            if card.stage == Stage::Offered && self.p.state.name == card.segment {
                let overrides = face.entry("slotOverrides").or_insert_with(|| json!({}));
                overrides[&card.slot] = json!({"attachment":card.key, "opacity":1.0});
            }
        }
    }

    pub(super) fn paste_card_finished(&mut self, name: &str) {
        if self.st.paste_card.as_ref().is_some_and(|card| card.segment == name && card.stage != Stage::Owned) {
            self.end_paste_card("cancelled");
        }
    }

    pub(super) fn end_paste_card(&mut self, state: &str) {
        if let Some(card) = self.st.paste_card.take() {
            self.host.send(json!({"type":"pasteCard", "id":card.id, "state":state}));
        }
    }
}
