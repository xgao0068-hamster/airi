//! 文字层（去网页第 2 步）：气泡的排版和画法，照宿主页 CSS（`设计规范/生成/zhimo.css` + 桌面宿主.html + natsume/bubble.js）。
//!
//! 分两半：
//! - 这里（平台无关）：气泡的尺寸规格、颜色，和断行算法——CSS `white-space: pre-wrap` + `word-break: normal` +
//!   `overflow-wrap: anywhere`：换行符硬断；平时只在断行机会处断（英文按词、汉字逐字，禁则由系统的 UAX#14 断行给出）；
//!   一段放不下又没有断行机会时才逐字拆；行尾空格「悬挂」，不算进宽度。
//! - 平台后端（`TextBackend`）：量宽度、给断行机会、把排好的行画进预乘 RGBA。Mac 用 Core Text（`mac.rs`），
//!   Windows 以后用 DirectWrite，实现同一个 trait。
//!
//! 气泡规格（点）：宽 340；外框 2 实线；页头「**夏目** · 02:11」12/16、上 12 左右 16；正文 14/20、上 4 右 16 下 12 左 56；
//! 高 = 48 + 20 × 行数；底色 bg 42% 不透明（背后另有毛玻璃）；字有 0 0 2px 的 bg 80% 光。

#[cfg(target_os = "macos")]
pub mod mac;

/// 颜色 0..1
pub type Rgba = [f64; 4];

fn hex(c: u32) -> Rgba {
    [((c >> 16) & 255) as f64 / 255.0, ((c >> 8) & 255) as f64 / 255.0, (c & 255) as f64 / 255.0, 1.0]
}

/// 纸墨主题（zhimo.css 的 --zm-*）
#[derive(Clone, Copy, Debug)]
pub struct Theme {
    pub bg: Rgba,
    pub fg: Rgba,
    pub muted: Rgba,
    pub rule: Rgba,
    pub accent_block: Rgba,
    pub on_accent: Rgba,
}

impl Theme {
    /// 深色（宿主页固定用这套）
    pub fn dark() -> Self {
        Theme { bg: hex(0x151917), fg: hex(0xefe6d2), muted: hex(0x8fa294), rule: hex(0xefe6d2), accent_block: hex(0x38604f), on_accent: hex(0xd9dfd3) }
    }
    /// 浅色（规范里有，现在不用）
    pub fn light() -> Self {
        Theme { bg: hex(0xf4ecdc), fg: hex(0x1f2e28), muted: hex(0x5a675d), rule: hex(0x1f2e28), accent_block: hex(0x2f5245), on_accent: hex(0xf7f1e3) }
    }
}

/// 气泡的尺寸规格（CSS 原值，点）
pub mod spec {
    pub const WIDTH: f64 = 340.0;
    pub const BORDER: f64 = 2.0;
    pub const HEAD_TOP: f64 = 12.0;
    pub const HEAD_X: f64 = 16.0;
    pub const HEAD_SIZE: f64 = 12.0;
    pub const HEAD_LINE: f64 = 16.0;
    pub const BODY_TOP: f64 = 4.0;
    pub const BODY_LEFT: f64 = 56.0;
    pub const BODY_RIGHT: f64 = 16.0;
    pub const BODY_BOTTOM: f64 = 12.0;
    pub const BODY_SIZE: f64 = 14.0;
    pub const BODY_LINE: f64 = 20.0;
    /// 可排字宽 = 340 − 2×2 − 56 − 16 = 264
    pub const BODY_WIDTH: f64 = WIDTH - 2.0 * BORDER - BODY_LEFT - BODY_RIGHT;
    /// 底色不透明度（natsume/bubble.js：color-mix bg 42%）
    pub const BG_ALPHA: f64 = 0.42;
    /// 字的光：text-shadow 0 0 2px，bg 80%
    pub const GLOW_BLUR: f64 = 2.0;
    pub const GLOW_ALPHA: f64 = 0.8;
    /// 高 = 2 + 12 + 16 + 4 + 20·行数 + 12 + 2
    pub fn height(lines: usize) -> f64 {
        2.0 * BORDER + HEAD_TOP + HEAD_LINE + BODY_TOP + BODY_LINE * lines as f64 + BODY_BOTTOM
    }
}

/// 一种字：字号 + 粗细（拉丁 Archivo，中文落到苹方；Windows 以后换雅黑）
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct FontSpec {
    pub size: f64,
    pub bold: bool,
}

/// 平台后端
pub trait TextBackend {
    /// 一段文字的排版宽度（点，不含行尾空格）
    fn width(&self, s: &str, font: FontSpec) -> f64;
    /// 断行机会（UTF-8 字节下标，不含 0 和末尾）：在这些位置之前可以换行（系统的 UAX#14 断行）
    fn break_points(&self, s: &str) -> Vec<usize>;
    /// 画一个排好的气泡，`scale` = 每点几个像素；返回 (宽像素, 高像素, 预乘 RGBA)
    fn render_bubble(&self, b: &BubbleLayout, head: &str, badge: Option<&str>, theme: &Theme, scale: f64) -> (u32, u32, Vec<u8>);
}

/// 排好的气泡
#[derive(Clone, Debug, PartialEq)]
pub struct BubbleLayout {
    /// 每行的原文（含行尾空格；硬换行的 \n 不含）
    pub lines: Vec<String>,
    pub width: f64,
    pub height: f64,
}

/// 照 CSS pre-wrap + word-break normal + overflow-wrap anywhere 断行
pub fn layout_bubble(be: &dyn TextBackend, text: &str) -> BubbleLayout {
    let font = FontSpec { size: spec::BODY_SIZE, bold: false };
    let max = spec::BODY_WIDTH;
    let fits = |s: &str| be.width(s, font) <= max + 1e-3;
    let mut lines = Vec::new();
    // 硬换行：每段单独排；文末的一个换行不多出空行（CSS 里结尾的换行只结束最后一行）
    let body = text.strip_suffix('\n').unwrap_or(text);
    for para in body.split('\n') {
        if para.is_empty() {
            lines.push(String::new());
            continue;
        }
        let mut opps = webkit_ascii(para, be.break_points(para));
        opps.push(para.len());
        let mut start = 0;
        let mut last_ok: Option<usize> = None;
        let mut i = 0;
        while i < opps.len() {
            let o = opps[i];
            if o <= start {
                i += 1;
                continue;
            }
            if fits(&para[start..o]) {
                last_ok = Some(o);
                i += 1;
                continue;
            }
            match last_ok {
                // 放不下：在上一个机会处断，这个机会重新判
                Some(b) if b > start => {
                    lines.push(para[start..b].to_string());
                    start = b;
                    last_ok = None;
                }
                // 一个机会都放不下（长网址、长单词）：overflow-wrap anywhere，逐字拆到放得下为止
                _ => {
                    let seg = &para[start..o];
                    let mut cut = start;
                    for (k, ch) in seg.char_indices() {
                        let end = start + k + ch.len_utf8();
                        if fits(&para[start..end]) {
                            cut = end;
                        } else {
                            break;
                        }
                    }
                    if cut == start {
                        cut = start + seg.chars().next().map_or(1, char::len_utf8);
                    }
                    lines.push(para[start..cut].to_string());
                    start = cut;
                    last_ok = None;
                }
            }
        }
        if start < para.len() {
            lines.push(para[start..].to_string());
        }
    }
    if lines.is_empty() {
        lines.push(String::new());
    }
    let height = spec::height(lines.len());
    BubbleLayout { lines, width: spec::WIDTH, height }
}

/// WebKit 的 ASCII 断行表（WebKit 对两个都是可见 ASCII 的字符之间不走 ICU，查自己的表）。
/// 表是 11-12 用 tools/BubbleWK.swift --ascii 在本机 WKWebView 里逐对探出来的：前一个字符 → 后面跟哪些字符时可以断。
/// 例：路径里的「/」后面不断（ICU 会断），「-」后面几乎都能断，「?」后面跟字母数字能断。
const WEBKIT_ASCII_BREAKS: &[(u8, &[u8])] = &[
    (b'!', b"(<[{"),
    (b'"', b"(<[{"),
    (b'#', b"(<[{"),
    (b'%', b"(<[{"),
    (b'&', b"(<[{"),
    (b')', b"(<[{"),
    (b'*', b"(<[{"),
    (b'+', b"(<[{"),
    (b',', b"(<[{"),
    (b'-', b"!\"#$%&'()*+-/0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"),
    (b'.', b"(<[{"),
    (b':', b"(<[{"),
    (b';', b"(<[{"),
    (b'=', b"(<[{"),
    (b'>', b"(<[{"),
    (b'?', b"#$%&(*+-0123456789<=>@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\^_`abcdefghijklmnopqrstuvwxyz{|~"),
    (b'\\', b"(<[{"),
    (b']', b"(<[{"),
    (b'|', b"(<[{"),
    (b'}', b"(<[{"),
    (b'~', b"(<[{"),
];

/// 用 WebKit 的 ASCII 规则改系统给的断行机会：两边都是可见 ASCII 的位置，按上表定能不能断；
/// 另照 WebKit：「-」后面跟数字时，只有「-」前面是字母数字才能断（ABCD-1234 能断，-5 当负号不断）。
fn webkit_ascii(s: &str, mut opps: Vec<usize>) -> Vec<usize> {
    let b = s.as_bytes();
    let visible = |c: u8| (33..127).contains(&c);
    for i in 1..b.len() {
        let (p, n) = (b[i - 1], b[i]);
        if !(visible(p) && visible(n)) {
            continue;
        }
        let mut ok = WEBKIT_ASCII_BREAKS.iter().any(|(a, set)| *a == p && set.contains(&n));
        if p == b'-' && n.is_ascii_digit() {
            ok = i >= 2 && b[i - 2].is_ascii_alphanumeric();
        }
        match (ok, opps.binary_search(&i)) {
            (true, Err(k)) => opps.insert(k, i),
            (false, Ok(k)) => {
                opps.remove(k);
            }
            _ => {}
        }
    }
    opps
}

/// 页头文字：「夏目 · HH:MM」（「夏目」粗体由后端按前两个字画）
pub fn head_text(hour: u32, minute: u32) -> String {
    format!("夏目 · {hour:02}:{minute:02}")
}
