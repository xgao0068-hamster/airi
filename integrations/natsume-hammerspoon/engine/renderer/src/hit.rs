//! 命中（去网页第 3 步，用户 11-12 定）：点到她身上不透明的地方才算点到她，身边透明处穿透到下面的窗口；气泡整块都挡。
//!
//! 透明度从「命中图」查：渲染器每画一帧、且光标在窗口附近时，把画布异步拷回内存（`Renderer::request_hit_map` /
//! `take_hit_map`），这里按点查 alpha。11-12 探路（examples/hit_probe.rs）：同步读一个像素每次约 0.5 毫秒、卡主线程；
//! 命中图每帧约 57 微秒、查表 0 微秒，晚一拍（≤ 33 毫秒）；CPU 上按几何算要把画序、遮挡、裁切再实现一遍，不用。
//! 平台层（Mac：platform/mac.rs）拿这里的结果切窗口的「接不接鼠标」。

/// alpha > 约 0.1 算她身上（8 位：> 25）；以后实测再调
pub const ALPHA_THRESHOLD: u8 = 25;

/// 画布的 alpha：每像素 1 字节，行从上到下（屏幕行序，已从 GL 行序翻过来）
#[derive(Clone, Debug, Default, PartialEq)]
pub struct HitMap {
    pub width: u32,
    pub height: u32,
    pub alpha: Vec<u8>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Hit {
    /// 透明处、窗口外：穿透
    None,
    /// 她身上；`y` = 点在人物框里的高度比例（0 = 头顶，1 = 脚底，不夹）
    Person { y: f64 },
    /// 气泡（整块挡，不做事）
    Bubble,
}

/// 窗口里能点的东西。坐标都是窗口里的点（左上原点）。
#[derive(Clone, Debug, Default)]
pub struct HitShape {
    /// 最近一张命中图（没有 = 还没拷过，当作透明）
    pub map: Option<HitMap>,
    /// 画布左上角在窗口里的像素位置（可为负）、每点几像素
    pub origin_px: [i32; 2],
    pub scale: f64,
    /// 人物框 [x, y, w, h]（算高度比例用；= 画布矩形，画布只是人物框横着平移）
    pub cam: Option<[f64; 4]>,
    /// 气泡 [x, y, w, h]（显示时）
    pub bubble: Option<[f64; 4]>,
}

fn inside(r: [f64; 4], x: f64, y: f64) -> bool {
    x >= r[0] && x < r[0] + r[2] && y >= r[1] && y < r[1] + r[3]
}

impl HitShape {
    pub fn at(&self, x: f64, y: f64) -> Hit {
        if self.bubble.is_some_and(|b| inside(b, x, y)) {
            return Hit::Bubble;
        }
        if self.alpha_at(x, y) > ALPHA_THRESHOLD {
            return Hit::Person { y: self.y_ratio(y) };
        }
        Hit::None
    }

    /// 这一点的画布 alpha（画布外、没有命中图时 0）
    pub fn alpha_at(&self, x: f64, y: f64) -> u8 {
        let Some(m) = &self.map else { return 0 };
        let px = (x * self.scale).floor() as i64 - self.origin_px[0] as i64;
        let py = (y * self.scale).floor() as i64 - self.origin_px[1] as i64;
        if px < 0 || py < 0 || px >= m.width as i64 || py >= m.height as i64 {
            return 0;
        }
        m.alpha.get((py * m.width as i64 + px) as usize).copied().unwrap_or(0)
    }

    /// 点在人物框里的高度比例（宿主页：(clientY − cam.top) / cam.height）
    pub fn y_ratio(&self, y: f64) -> f64 {
        match self.cam {
            Some(c) if c[3] > 0.0 => (y - c[1]) / c[3],
            _ => 0.0,
        }
    }

    /// 点在不在人物框里（tap 照网页 click 的规矩：按下抬起都在 #cam 上才算）
    pub fn in_cam(&self, x: f64, y: f64) -> bool {
        self.cam.is_some_and(|c| inside(c, x, y))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shape() -> HitShape {
        // 画布 4×4 像素，2 倍屏，左上角在窗口 (10, 20) 点 = (20, 40) 像素；只有 (1,1)、(2,1) 两个像素不透明
        let mut alpha = vec![0u8; 16];
        alpha[4 + 1] = 200;
        alpha[4 + 2] = 26;
        alpha[8 + 1] = 25;
        HitShape { map: Some(HitMap { width: 4, height: 4, alpha }), origin_px: [20, 40], scale: 2.0, cam: Some([10.0, 20.0, 2.0, 2.0]), bubble: Some([0.0, 0.0, 5.0, 5.0]) }
    }

    #[test]
    fn judged_by_pixel() {
        let s = shape();
        assert_eq!(s.at(10.5, 20.5), Hit::Person { y: 0.25 });
        assert_eq!(s.at(11.0, 20.5), Hit::Person { y: 0.25 }); // alpha 26 > 25
        assert_eq!(s.at(10.5, 21.0), Hit::None); // alpha 25 不算
        assert_eq!(s.at(10.0, 20.0), Hit::None); // 透明
        assert_eq!(s.at(30.0, 30.0), Hit::None); // 画布外
        assert_eq!(s.at(1.0, 1.0), Hit::Bubble);
    }

    #[test]
    fn no_hit_map_treated_as_transparent() {
        let s = HitShape { map: None, ..shape() };
        assert_eq!(s.at(10.5, 20.5), Hit::None);
    }
}
