//! Mac 文字后端：Core Text 量宽、`CFStringTokenizer`（行断单位，系统 ICU 的 UAX#14）给断行机会、Core Graphics 画进位图。
//! 字体照 CSS `Archivo, "PingFang SC", sans-serif`：拉丁用 Archivo（`~/Library/Fonts` 的可变字体），中文经级联列表落到苹方；
//! 粗体：Archivo 取 wght 700，苹方取 Semibold（苹方最粗只到 600，CSS 700 匹配到它）。

use std::collections::HashMap;
use std::ffi::c_void;
use std::ptr::NonNull;
use std::sync::Mutex;

use objc2_core_foundation::{CFAttributedString, CFDictionary, CFIndex, CFMutableAttributedString, CFRange, CFRetained, CFString, CFStringTokenizer, CFType, CGFloat, CGPoint, CGRect, CGSize, kCFStringTokenizerUnitLineBreak};
use objc2_core_graphics::{CGBitmapContextCreate, CGColor, CGColorSpace, CGContext, CGImageAlphaInfo, kCGColorSpaceSRGB};
use objc2_core_text::{CTFont, CTFontDescriptor, CTFontSymbolicTraits, CTLine, kCTFontAttributeName, kCTFontCascadeListAttribute, kCTFontNameAttribute, kCTForegroundColorAttributeName};

use super::{BubbleLayout, FontSpec, Rgba, TextBackend, Theme, spec};

pub struct CoreText {
    fonts: Mutex<HashMap<(u64, bool), CFRetained<CTFont>>>,
}

impl Default for CoreText {
    fn default() -> Self {
        CoreText { fonts: Mutex::new(HashMap::new()) }
    }
}

fn cfstr(s: &str) -> CFRetained<CFString> {
    CFString::from_str(s)
}

impl CoreText {
    /// Archivo（级联苹方），粗体时 Archivo 700 + 苹方 Semibold
    fn font(&self, f: FontSpec) -> CFRetained<CTFont> {
        let key = (f.size.to_bits(), f.bold);
        if let Some(x) = self.fonts.lock().unwrap().get(&key) {
            return x.clone();
        }
        let pingfang = if f.bold { "PingFangSC-Semibold" } else { "PingFangSC-Regular" };
        let name_key: &CFString = unsafe { kCTFontNameAttribute };
        let cascade_key: &CFString = unsafe { kCTFontCascadeListAttribute };
        let pf_attrs = CFDictionary::<CFString, CFType>::from_slices(&[name_key], &[cfstr(pingfang).as_ref()]);
        let pf = unsafe { CTFontDescriptor::with_attributes(pf_attrs.as_opaque()) };
        let list = objc2_core_foundation::CFArray::<CTFontDescriptor>::from_objects(&[&*pf]);
        let attrs = CFDictionary::<CFString, CFType>::from_slices(&[name_key, cascade_key], &[cfstr("Archivo").as_ref(), list.as_ref()]);
        let desc = unsafe { CTFontDescriptor::with_attributes(attrs.as_opaque()) };
        let mut font = unsafe { CTFont::with_font_descriptor(&desc, f.size as CGFloat, std::ptr::null()) };
        if f.bold {
            let bold = CTFontSymbolicTraits::TraitBold;
            if let Some(b) = unsafe { font.copy_with_symbolic_traits(0.0, std::ptr::null(), bold, bold) } {
                font = b;
            }
        }
        self.fonts.lock().unwrap().insert(key, font.clone());
        font
    }

    fn line(&self, s: &str, f: FontSpec, color: Option<&CGColor>) -> CFRetained<CTLine> {
        let font = self.font(f);
        let text = cfstr(s);
        let a = CFMutableAttributedString::new(None, 0).expect("CFMutableAttributedString");
        unsafe {
            CFMutableAttributedString::replace_string(Some(&a), CFRange { location: 0, length: 0 }, Some(&text));
            let len = text.length();
            CFMutableAttributedString::set_attribute(Some(&a), CFRange { location: 0, length: len }, Some(kCTFontAttributeName), Some(font.as_ref()));
            if let Some(c) = color {
                CFMutableAttributedString::set_attribute(Some(&a), CFRange { location: 0, length: len }, Some(kCTForegroundColorAttributeName), Some(c.as_ref()));
            }
        }
        let a: &CFAttributedString = &a;
        unsafe { CTLine::with_attributed_string(a) }
    }
}

/// UTF-16 下标 → UTF-8 字节下标
fn utf16_to_byte(s: &str) -> Vec<usize> {
    let mut map = Vec::with_capacity(s.len() + 1);
    for (b, ch) in s.char_indices() {
        for _ in 0..ch.len_utf16() {
            map.push(b);
        }
    }
    map.push(s.len());
    map
}

fn cgcolor(c: Rgba, alpha: f64) -> CFRetained<CGColor> {
    CGColor::new_srgb(c[0], c[1], c[2], c[3] * alpha)
}

impl TextBackend for CoreText {
    fn width(&self, s: &str, f: FontSpec) -> f64 {
        if s.is_empty() {
            return 0.0;
        }
        let line = self.line(s, f, None);
        let w = unsafe { line.typographic_bounds(std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut()) };
        // 行尾空格悬挂（pre-wrap）：不算进宽度
        w - unsafe { line.trailing_whitespace_width() }
    }

    fn break_points(&self, s: &str) -> Vec<usize> {
        let text = cfstr(s);
        let len = text.length();
        let map = utf16_to_byte(s);
        let tok = unsafe { CFStringTokenizer::new(None, Some(&text), CFRange { location: 0, length: len }, kCFStringTokenizerUnitLineBreak, None) };
        let Some(tok) = tok else { return vec![] };
        let mut out = Vec::new();
        loop {
            let t = tok.advance_to_next_token();
            if t.0 == 0 {
                break;
            }
            let r = tok.current_token_range();
            let end = (r.location + r.length) as usize;
            if end > 0 && end < len as usize {
                out.push(map[end]);
            }
        }
        out.sort_unstable();
        out.dedup();
        out
    }

    fn render_bubble(&self, b: &BubbleLayout, head: &str, badge: Option<&str>, theme: &Theme, scale: f64) -> (u32, u32, Vec<u8>) {
        let (w, h) = ((b.width * scale).round() as usize, (b.height * scale).round() as usize);
        let mut px = vec![0u8; w * h * 4];
        let space = CGColorSpace::with_name(Some(unsafe { kCGColorSpaceSRGB })).expect("sRGB");
        let ctx = unsafe { CGBitmapContextCreate(px.as_mut_ptr() as *mut c_void, w, h, 8, w * 4, Some(&space), CGImageAlphaInfo::PremultipliedLast.0) }.expect("位图");
        let c = Some(&*ctx);
        // 坐标：点，原点左上（CG 是左下：先翻过来）
        CGContext::translate_ctm(c, 0.0, h as CGFloat);
        CGContext::scale_ctm(c, scale, -scale);
        let fill = |r: CGRect, col: Rgba, a: f64| {
            CGContext::set_fill_color_with_color(c, Some(&cgcolor(col, a)));
            CGContext::fill_rect(c, r);
        };
        let rect = |x: f64, y: f64, w: f64, h: f64| CGRect { origin: CGPoint { x, y }, size: CGSize { width: w, height: h } };
        // 底：bg 42%
        fill(rect(0.0, 0.0, b.width, b.height), theme.bg, spec::BG_ALPHA);
        // 外框 2 点（box-sizing: border-box，画在里面）
        let k = spec::BORDER;
        fill(rect(0.0, 0.0, b.width, k), theme.rule, 1.0);
        fill(rect(0.0, b.height - k, b.width, k), theme.rule, 1.0);
        fill(rect(0.0, k, k, b.height - 2.0 * k), theme.rule, 1.0);
        fill(rect(b.width - k, k, k, b.height - 2.0 * k), theme.rule, 1.0);
        // 字：基线 = 行框顶 + 半行距 + 主字体（Archivo）的 ascent（CSS 行框，和网页一样按第一个字体的度量）
        let draw = |s: &str, x: f64, top: f64, line_h: f64, f: FontSpec, col: Rgba, glow: bool| {
            if s.is_empty() {
                return 0.0;
            }
            let font = self.font(FontSpec { size: f.size, bold: false });
            let (asc, desc) = unsafe { (font.ascent(), font.descent()) };
            let base = top + (line_h - (asc + desc)) / 2.0 + asc;
            let color = cgcolor(col, 1.0);
            let line = self.line(s, f, Some(&color));
            CGContext::save_g_state(c);
            // 文字在翻过来的坐标里会倒：局部再翻回去
            CGContext::translate_ctm(c, x, base);
            CGContext::scale_ctm(c, 1.0, -1.0);
            if glow {
                // text-shadow: 0 0 2px bg 80%（CG 的 blur 以设备像素计）
                CGContext::set_shadow_with_color(c, CGSize { width: 0.0, height: 0.0 }, spec::GLOW_BLUR * scale, Some(&cgcolor(theme.bg, spec::GLOW_ALPHA)));
            }
            CGContext::set_text_position(c, 0.0, 0.0);
            unsafe { line.draw(&ctx) };
            CGContext::restore_g_state(c);
            unsafe { line.typographic_bounds(std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut()) }
        };
        // 页头：「夏目」粗体，其余常规，muted
        let head_font = FontSpec { size: spec::HEAD_SIZE, bold: false };
        let head_top = k + spec::HEAD_TOP;
        let split = head.char_indices().nth(2).map_or(head.len(), |x| x.0);
        let w1 = draw(&head[..split], k + spec::HEAD_X, head_top, spec::HEAD_LINE, FontSpec { bold: true, ..head_font }, theme.muted, true);
        draw(&head[split..], k + spec::HEAD_X + w1, head_top, spec::HEAD_LINE, head_font, theme.muted, true);
        // 角标：页头右边（上 12、右 16），左右内边距 4，accent-block 底、on-accent 字、12/16 粗体
        if let Some(n) = badge {
            let bf = FontSpec { size: spec::HEAD_SIZE, bold: true };
            let tw = self.width(n, bf);
            let bw = tw + 8.0;
            let x = b.width - k - spec::HEAD_X - bw;
            fill(rect(x, head_top, bw, spec::HEAD_LINE), theme.accent_block, 1.0);
            draw(n, x + 4.0, head_top, spec::HEAD_LINE, bf, theme.on_accent, false);
        }
        // 正文
        let body_font = FontSpec { size: spec::BODY_SIZE, bold: false };
        let mut top = head_top + spec::HEAD_LINE + spec::BODY_TOP;
        for l in &b.lines {
            draw(l, k + spec::BODY_LEFT, top, spec::BODY_LINE, body_font, theme.fg, true);
            top += spec::BODY_LINE;
        }
        drop(ctx);
        let _ = NonNull::<u8>::dangling();
        let _: CFIndex = 0;
        (w as u32, h as u32, px)
    }
}
