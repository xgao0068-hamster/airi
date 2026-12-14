//! 资源层：图从哪来、怎么解成可上传的像素。
//!
//! 省内存的做法：
//! - 单入口包（约 125 MB，图是 data URL）只扫一遍，记下每张图 base64 在文件里的位置，**不把图留在内存里**；
//!   画到某张图时再从文件读那一段、解码、预乘、上传，上传完 CPU 端像素就丢掉。
//!   包文件被美术替换（改名覆盖）不影响：我们一直拿着打开时的那个文件。
//! - 可选降采样（`downsample`）：图在屏幕上通常只显示约 1/3 大小，先 2×2 平均缩一半能省 3/4 显存。
//!   默认关（1）；开了画面会比网页略柔，要先肉眼对照再定。

use std::collections::HashMap;
use std::fs::File;
use std::io::{BufReader, Cursor, Read};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use base64::Engine as _;
use natsume_core::pack_keys as pk;
use serde_json::value::RawValue;

/// 解码后的图：预乘 alpha 的 RGBA8（sRGB 字节直接用，不线性化，同 WebGL UNPACK_PREMULTIPLY_ALPHA）。
pub struct Decoded {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

enum Source {
    /// 单入口包：图路径 → (base64 起点字节偏移, 长度)
    Pack { file: File, spans: HashMap<String, (u64, usize)> },
    /// 转储目录：图路径 → PNG 文件
    Files(HashMap<String, PathBuf>),
}

pub struct Images {
    source: Source,
    /// 降采样倍数（1 = 不降，2 = 每边一半）。
    pub downsample: u32,
}

const PREFIX: &str = "data:image/png;base64,";

/// 网页应用（Skia）把 PNG 解成预乘时的取整：round(c*a/255)。和 Chrome 对过，逐值相同。
#[inline]
pub fn premul(c: u8, a: u8) -> u8 {
    let p = c as u32 * a as u32 + 128;
    ((p + (p >> 8)) >> 8) as u8
}

impl Images {
    pub fn len(&self) -> usize {
        match &self.source {
            Source::Pack { spans, .. } => spans.len(),
            Source::Files(m) => m.len(),
        }
    }
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
    pub fn empty() -> Self {
        Images { source: Source::Files(HashMap::new()), downsample: 1 }
    }

    /// 扫单入口封装（`宿主入口.local.json`，格式 夏目引擎资源/1），只记 `图片` 表里每张图的位置。
    pub fn open_pack(path: &Path) -> Result<Self, String> {
        let file = File::open(path).map_err(|e| format!("读包失败 {}：{e}", path.display()))?;
        // serde_json 的流式读每次只要 1 个字节，套一层计数就知道每个字符串值读完时的文件位置
        let pos = Arc::new(AtomicU64::new(0));
        let reader = Counting { inner: BufReader::with_capacity(1 << 20, file.try_clone().map_err(|e| e.to_string())?), pos: pos.clone() };
        let mut de = serde_json::Deserializer::from_reader(reader);
        let entry = Entry::deserialize(&mut de, &pos).map_err(|e| format!("包不是合法 JSON 或图不合法：{e}"))?;
        if entry.0.as_deref() != Some(pk::RESOURCE_FORMAT) {
            return Err("包格式须为 夏目引擎资源/1（单入口封装）".into());
        }
        let images = Images { source: Source::Pack { file, spans: entry.1 }, downsample: 1 };
        // 抽查第一张：位置算对了才返回
        if let Source::Pack { spans, .. } = &images.source {
            if let Some(k) = spans.keys().next() {
                images.png_bytes(k)?;
            }
        }
        Ok(images)
    }

    /// 同 `open_pack`，但包已经整个映射进内存（`bytes` 是 `file` 的内容，比如 mmap，用完就放）。
    /// 图的值借用原字节解析（base64 没有转义），位置 = 字符串地址 − 起始地址。
    pub fn from_mapped(file: File, bytes: &[u8]) -> Result<Self, String> {
        let invalid = |e| format!("包不是合法 JSON 或图不合法：{e}");
        let top: HashMap<String, &RawValue> = serde_json::from_slice(bytes).map_err(invalid)?;
        let format: Option<String> = match top.get(pk::FORMAT) {
            Some(raw) => serde_json::from_str(raw.get()).map_err(invalid)?,
            None => None,
        };
        if format.as_deref() != Some(pk::RESOURCE_FORMAT) {
            return Err("包格式须为 夏目引擎资源/1（单入口封装）".into());
        }
        let images: HashMap<String, &str> = match top.get(pk::IMAGES) {
            Some(raw) => serde_json::from_str(raw.get()).map_err(invalid)?,
            None => HashMap::new(),
        };
        let base = bytes.as_ptr() as usize;
        let mut spans = HashMap::with_capacity(images.len());
        for (k, v) in images {
            if !v.starts_with(PREFIX) {
                return Err(format!("资源缺合法PNG字节：{k}"));
            }
            spans.insert(k, ((v.as_ptr() as usize - base) as u64, v.len()));
        }
        Ok(Images { source: Source::Pack { file, spans }, downsample: 1 })
    }

    /// 转储目录里的图（`帧.json` 的 `图` 表：包内路径 → 相对文件路径）。
    pub fn from_dir(dir: &Path, map: &HashMap<String, String>) -> Self {
        Images { source: Source::Files(map.iter().map(|(k, v)| (k.clone(), dir.join(v))).collect()), downsample: 1 }
    }

    pub fn png_bytes(&self, path: &str) -> Result<Vec<u8>, String> {
        match &self.source {
            Source::Pack { file, spans } => {
                let &(off, len) = spans.get(path).ok_or_else(|| format!("PNG尚未预载：{path}"))?;
                let mut text = vec![0u8; len];
                read_at(file, &mut text, off).map_err(|e| format!("读图失败 {path}：{e}"))?;
                let b64 = text.strip_prefix(PREFIX.as_bytes()).ok_or_else(|| format!("资源缺合法PNG字节：{path}"))?;
                base64::engine::general_purpose::STANDARD.decode(b64).map_err(|e| format!("资源缺合法PNG字节：{path}（{e}）"))
            }
            Source::Files(m) => {
                let p = m.get(path).ok_or_else(|| format!("PNG尚未预载：{path}"))?;
                std::fs::read(p).map_err(|e| format!("读图失败 {}：{e}", p.display()))
            }
        }
    }

    /// 取一张图：读 → PNG 解码 → 预乘 →（可选）降采样。
    pub fn decode(&self, path: &str) -> Result<Decoded, String> {
        let bytes = self.png_bytes(path)?;
        let img = decode_png(&bytes).map_err(|e| format!("PNG解码失败：{path} {e}"))?;
        Ok(if self.downsample > 1 { downsample(img, self.downsample) } else { img })
    }
}

#[cfg(unix)]
fn read_at(f: &File, buf: &mut [u8], off: u64) -> std::io::Result<()> {
    std::os::unix::fs::FileExt::read_exact_at(f, buf, off)
}
#[cfg(windows)]
fn read_at(f: &File, mut buf: &mut [u8], mut off: u64) -> std::io::Result<()> {
    while !buf.is_empty() {
        let n = std::os::windows::fs::FileExt::seek_read(f, buf, off)?;
        if n == 0 {
            return Err(std::io::ErrorKind::UnexpectedEof.into());
        }
        buf = &mut buf[n..];
        off += n as u64;
    }
    Ok(())
}

struct Counting<R> {
    inner: R,
    pos: Arc<AtomicU64>,
}
impl<R: Read> Read for Counting<R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.inner.read(buf)?;
        self.pos.fetch_add(n as u64, Ordering::Relaxed);
        Ok(n)
    }
}

/// 包顶层：只要 `格式` 和 `图片`，其余跳过。
struct Entry(Option<String>, HashMap<String, (u64, usize)>);

impl Entry {
    fn deserialize<'de, D: serde::Deserializer<'de>>(d: D, pos: &Arc<AtomicU64>) -> Result<Self, D::Error> {
        use serde::de::{DeserializeSeed, IgnoredAny, MapAccess, Visitor};
        struct Top<'a>(&'a Arc<AtomicU64>);
        impl<'de> Visitor<'de> for Top<'_> {
            type Value = Entry;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("单入口包")
            }
            fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> Result<Entry, A::Error> {
                let mut out = Entry(None, HashMap::new());
                while let Some(k) = m.next_key::<String>()? {
                    match k.as_str() {
                        pk::FORMAT => out.0 = Some(m.next_value()?),
                        pk::IMAGES => out.1 = m.next_value_seed(Table(self.0))?,
                        _ => {
                            m.next_value::<IgnoredAny>()?;
                        }
                    }
                }
                Ok(out)
            }
        }
        struct Table<'a>(&'a Arc<AtomicU64>);
        impl<'de> DeserializeSeed<'de> for Table<'_> {
            type Value = HashMap<String, (u64, usize)>;
            fn deserialize<D: serde::Deserializer<'de>>(self, d: D) -> Result<Self::Value, D::Error> {
                d.deserialize_map(self)
            }
        }
        impl<'de> Visitor<'de> for Table<'_> {
            type Value = HashMap<String, (u64, usize)>;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("图片表")
            }
            fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> Result<Self::Value, A::Error> {
                let mut out = HashMap::new();
                while let Some(k) = m.next_key::<String>()? {
                    let len = m.next_value_seed(Span)?;
                    // 读到这里时刚好吃完值的右引号：起点 = 当前位置 − 1 − 长度（base64 和前缀都没有转义字符）
                    let end = self.0.load(Ordering::Relaxed);
                    out.insert(k, (end - 1 - len as u64, len));
                }
                Ok(out)
            }
        }
        struct Span;
        impl<'de> DeserializeSeed<'de> for Span {
            type Value = usize;
            fn deserialize<D: serde::Deserializer<'de>>(self, d: D) -> Result<usize, D::Error> {
                d.deserialize_str(self)
            }
        }
        impl Visitor<'_> for Span {
            type Value = usize;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("PNG data URL")
            }
            fn visit_str<E: serde::de::Error>(self, v: &str) -> Result<usize, E> {
                if !v.starts_with(PREFIX) {
                    return Err(E::custom("资源缺合法PNG字节"));
                }
                Ok(v.len())
            }
        }
        d.deserialize_map(Top(pos))
    }
}

pub fn decode_png(bytes: &[u8]) -> Result<Decoded, String> {
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_transformations(png::Transformations::normalize_to_color8());
    let mut reader = decoder.read_info().map_err(|e| e.to_string())?;
    let size = reader.output_buffer_size().ok_or("PNG尺寸过大")?;
    let mut buf = vec![0u8; size];
    let info = reader.next_frame(&mut buf).map_err(|e| e.to_string())?;
    let (w, h) = (info.width, info.height);
    if w == 0 || h == 0 {
        return Err("PNG尺寸为零".into());
    }
    buf.truncate(info.buffer_size());
    let mut rgba = match info.color_type {
        png::ColorType::Rgba => buf,
        png::ColorType::Rgb => buf.chunks_exact(3).flat_map(|c| [c[0], c[1], c[2], 255]).collect(),
        png::ColorType::GrayscaleAlpha => buf.chunks_exact(2).flat_map(|c| [c[0], c[0], c[0], c[1]]).collect(),
        png::ColorType::Grayscale => buf.iter().flat_map(|&g| [g, g, g, 255]).collect(),
        png::ColorType::Indexed => return Err("调色板未展开".into()),
    };
    if rgba.len() != (w * h * 4) as usize {
        return Err("PNG像素数不符".into());
    }
    for p in rgba.chunks_exact_mut(4) {
        let a = p[3];
        if a != 255 {
            p[0] = premul(p[0], a);
            p[1] = premul(p[1], a);
            p[2] = premul(p[2], a);
        }
    }
    Ok(Decoded { width: w, height: h, rgba })
}

/// 预乘值上按 f×f 块平均（预乘空间平均是对的，边缘不会发黑）。UV 是归一化的，缩图不用改几何。
pub fn downsample(img: Decoded, f: u32) -> Decoded {
    let (w, h) = (img.width.div_ceil(f), img.height.div_ceil(f));
    let mut out = vec![0u8; (w * h * 4) as usize];
    for y in 0..h {
        for x in 0..w {
            let mut acc = [0u32; 4];
            let mut n = 0;
            for sy in y * f..((y + 1) * f).min(img.height) {
                for sx in x * f..((x + 1) * f).min(img.width) {
                    let i = ((sy * img.width + sx) * 4) as usize;
                    for c in 0..4 {
                        acc[c] += img.rgba[i + c] as u32;
                    }
                    n += 1;
                }
            }
            let o = ((y * w + x) * 4) as usize;
            for c in 0..4 {
                out[o + c] = ((acc[c] + n / 2) / n) as u8;
            }
        }
    }
    Decoded { width: w, height: h, rgba: out }
}
