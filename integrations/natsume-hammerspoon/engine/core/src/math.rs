//! 数学：二维仿射 [a,b,c,d,tx,ty]、关键帧求值、时间贝塞尔、骨拓扑。运算式和次序沿用移植时的 JS（数值指纹按此录，改次序会变末位）。
use crate::jsmath;
use crate::{Error, Result};

pub type M2 = [f64; 6];

#[inline]
pub fn identity() -> M2 {
    [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]
}
#[inline]
pub fn mul(a: &M2, b: &M2) -> M2 {
    [
        a[0] * b[0] + a[2] * b[1],
        a[1] * b[0] + a[3] * b[1],
        a[0] * b[2] + a[2] * b[3],
        a[1] * b[2] + a[3] * b[3],
        a[0] * b[4] + a[2] * b[5] + a[4],
        a[1] * b[4] + a[3] * b[5] + a[5],
    ]
}
#[inline]
pub fn point(m: &M2, x: f64, y: f64) -> [f64; 2] {
    [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]]
}
#[inline]
pub fn det(m: &M2) -> f64 {
    m[0] * m[3] - m[1] * m[2]
}
pub fn inverse(m: &M2) -> Result<M2> {
    let d = det(m);
    if !d.is_finite() || d.abs() < 1e-12 {
        return Err(Error::new("绑定矩阵不可逆"));
    }
    Ok([m[3] / d, -m[1] / d, -m[2] / d, m[0] / d, (m[2] * m[5] - m[3] * m[4]) / d, (m[1] * m[4] - m[0] * m[5]) / d])
}
/// matrix(x, y, angle, scale)
#[inline]
pub fn matrix(x: f64, y: f64, angle: f64, scale: [f64; 2]) -> M2 {
    let r = angle * std::f64::consts::PI / 180.0;
    let c = jsmath::cos(r);
    let s = jsmath::sin(r);
    [c * scale[0], s * scale[0], -s * scale[1], c * scale[1], x, y]
}

pub fn bezier(x: f64, c: &[f64; 4]) -> f64 {
    if x <= 0.0 {
        return 0.0;
    }
    if x >= 1.0 {
        return 1.0;
    }
    // JS: 3*(1-u)**2*u*a + 3*(1-u)*u*u*b + u*u*u；V8 的 x**2 与 x*x 逐位相同（已验）
    #[inline(always)]
    fn cubic(u: f64, a: f64, b: f64) -> f64 {
        let w = 1.0 - u;
        3.0 * (w * w) * u * a + 3.0 * (1.0 - u) * u * u * b + u * u * u
    }
    let (mut lo, mut hi) = (0.0f64, 1.0f64);
    for _ in 0..36 {
        let u = (lo + hi) / 2.0;
        if cubic(u, c[0], c[2]) < x {
            lo = u
        } else {
            hi = u
        }
    }
    cubic((lo + hi) / 2.0, c[1], c[3])
}

/// 关键帧曲线：缺省 / 其他字符串按线性；`阶跃`；四元数组为时间贝塞尔
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Curve {
    Linear,
    Step,
    Bezier([f64; 4]),
}

/// 解析一条轨时的临时缓冲（装包时整包复用一份）
#[derive(Default, Debug)]
pub struct KeyBuf {
    pub t: Vec<f64>,
    /// 每帧 dims 个
    pub v: Vec<f64>,
    pub c: Vec<Curve>,
}
impl KeyBuf {
    pub fn clear(&mut self) {
        self.t.clear();
        self.v.clear();
        self.c.clear();
    }
}

/// 一条连续轨（一维或二维）：在 [`TrackStore`] 各列里的位置。
#[derive(Clone, Copy, Debug, Default)]
pub struct Track {
    /// 时刻列起点（`n` 个）
    t: u32,
    /// 数值列起点（`n * dims` 个）
    v: u32,
    n: u32,
    /// 曲线码列起点；NONE = 整条轨都是线性（不占曲线列）
    c: u32,
    /// 贝塞尔控制点列起点（曲线码 2+i 指 bez[这里 + i]）
    bez: u32,
    dims: u8,
}

/// 一条离散附件轨：在 [`TrackStore`] 附件列里的位置
#[derive(Clone, Copy, Debug, Default)]
pub struct AttTrack {
    at: u32,
    n: u32,
}

const NONE: u32 = u32::MAX;

/// 关键帧存储：一个包（或一个运行时内部段）所有轨的关键帧按列放在几个大数组里。
///
/// 内存优化（11-12）：原来每条轨自己 4 个小块（0.3.8 包约 22 万块），装包解析留下大量小块，
/// macOS 的 malloc 不把这些小块区还给系统；现在整包只有几个大块。
/// 各列按内容去重：时刻列、数值列、曲线列分别查重，相同的一段只存一份（7.2 万条轨里只有 2.6 万条不同，时刻列重得更多）。
/// 求值和原来逐位相同（只是数换了地方放）。
#[derive(Debug, Default)]
pub struct TrackStore {
    t: Vec<f64>,
    v: Vec<f64>,
    /// 0 线性；1 阶跃；2+i 贝塞尔
    c: Vec<u16>,
    bez: Vec<[f64; 4]>,
    att_t: Vec<f64>,
    /// 槽键表下标；NONE = null（不显示）
    att_k: Vec<u32>,
    /// 装包时查重用（`seal` 后清掉）
    dedupe: Option<Box<Dedupe>>,
}

#[derive(Debug, Default)]
struct Dedupe {
    t: std::collections::HashMap<u64, u32>,
    v: std::collections::HashMap<u64, u32>,
    c: std::collections::HashMap<u64, u32>,
    bez: std::collections::HashMap<u64, u32>,
    codes: Vec<u16>,
    bezs: Vec<[f64; 4]>,
}

/// 查重用的哈希（FNV-1a 按 64 位字）
fn hash_words(words: impl Iterator<Item = u64>) -> u64 {
    let mut h = 0xcbf29ce484222325u64;
    for w in words {
        h = (h ^ w).wrapping_mul(0x100000001b3);
        h ^= h >> 29;
    }
    h
}

/// 把一段追加进列里：内容和已有的一段相同就返回那段的起点。比较按位（NaN、-0 都分得清）
fn intern_col<T: Copy>(col: &mut Vec<T>, map: Option<&mut std::collections::HashMap<u64, u32>>, items: &[T], bits: impl Fn(&T) -> u64, same: impl Fn(&T, &T) -> bool) -> u32 {
    if items.is_empty() {
        return col.len() as u32;
    }
    if let Some(map) = map {
        let h = hash_words(items.iter().map(&bits).chain(std::iter::once(items.len() as u64)));
        if let Some(&at) = map.get(&h) {
            let at_u = at as usize;
            if col.get(at_u..at_u + items.len()).is_some_and(|s| s.iter().zip(items).all(|(a, b)| same(a, b))) {
                return at;
            }
            // 哈希撞了内容不同：不查重，照常追加
            let at = col.len() as u32;
            col.extend_from_slice(items);
            return at;
        }
        let at = col.len() as u32;
        col.extend_from_slice(items);
        map.insert(h, at);
        return at;
    }
    let at = col.len() as u32;
    col.extend_from_slice(items);
    at
}

impl TrackStore {
    /// 要查重的存储（整包用）；运行时内部段用 `default()`（不查重）
    pub fn deduped() -> TrackStore {
        TrackStore { dedupe: Some(Box::default()), ..Default::default() }
    }

    /// 存一条连续轨（`k` 里 dims 维的关键帧）
    pub fn push(&mut self, k: &KeyBuf, dims: usize) -> Track {
        let n = k.t.len();
        if n == 0 {
            return Track { dims: dims as u8, c: NONE, ..Default::default() };
        }
        let mut d = self.dedupe.take();
        let (mut codes, mut bezs) = match d.as_mut() {
            Some(d) => (std::mem::take(&mut d.codes), std::mem::take(&mut d.bezs)),
            None => (vec![], vec![]),
        };
        codes.clear();
        bezs.clear();
        // 贝塞尔控制点在轨内去重（同原来）
        for c in &k.c {
            codes.push(match c {
                Curve::Linear => 0,
                Curve::Step => 1,
                Curve::Bezier(b) => {
                    let i = bezs.iter().position(|x: &[f64; 4]| x.iter().zip(b).all(|(p, q)| p.to_bits() == q.to_bits())).unwrap_or_else(|| {
                        bezs.push(*b);
                        bezs.len() - 1
                    });
                    (2 + i) as u16
                }
            });
        }
        let fbits = |x: &f64| x.to_bits();
        let fsame = |a: &f64, b: &f64| a.to_bits() == b.to_bits();
        let t = intern_col(&mut self.t, d.as_mut().map(|d| &mut d.t), &k.t, fbits, fsame);
        let v = intern_col(&mut self.v, d.as_mut().map(|d| &mut d.v), &k.v[..n * dims], fbits, fsame);
        let (c, bez) = if codes.iter().all(|&c| c == 0) {
            (NONE, 0)
        } else {
            let c = intern_col(&mut self.c, d.as_mut().map(|d| &mut d.c), &codes, |x| *x as u64, |a, b| a == b);
            let bz = intern_col(&mut self.bez, d.as_mut().map(|d| &mut d.bez), &bezs, |x| hash_words(x.iter().map(|f| f.to_bits())), |a, b| a.iter().zip(b).all(|(p, q)| p.to_bits() == q.to_bits()));
            (c, bz)
        };
        if let Some(d) = d.as_mut() {
            d.codes = codes;
            d.bezs = bezs;
        }
        self.dedupe = d;
        Track { t, v, n: n as u32, c, bez, dims: dims as u8 }
    }

    /// 存一条离散附件轨
    pub fn push_att(&mut self, t: &[f64], k: &[Option<u32>]) -> AttTrack {
        let at = self.att_t.len() as u32;
        self.att_t.extend_from_slice(t);
        self.att_k.extend(k.iter().map(|x| x.unwrap_or(NONE)));
        AttTrack { at, n: t.len() as u32 }
    }

    /// 装完：扔掉查重表，各列收紧到实际大小
    pub fn seal(&mut self) {
        self.dedupe = None;
        self.t.shrink_to_fit();
        self.v.shrink_to_fit();
        self.c.shrink_to_fit();
        self.bez.shrink_to_fit();
        self.att_t.shrink_to_fit();
        self.att_k.shrink_to_fit();
    }

    /// 各列字节数（统计用）
    pub fn bytes(&self) -> usize {
        (self.t.capacity() + self.v.capacity() + self.att_t.capacity()) * 8 + self.c.capacity() * 2 + self.bez.capacity() * 32 + self.att_k.capacity() * 4
    }

    pub(crate) fn export_keys(&self, track: &Track) -> Vec<serde_json::Value> {
        use serde_json::{json, Value};
        (0..track.n as usize).map(|i| {
            let n = track.dims as usize;
            let value_offset = track.v as usize + i * n;
            let mut key = vec![json!(self.t[track.t as usize + i])];
            key.extend(self.v[value_offset..value_offset + n].iter().map(|&v| {
                if v.is_finite() { json!(v) }
                else if v.is_nan() { json!({"$num": "NaN"}) }
                else { json!({"$num": if v.is_sign_negative() { "-Infinity" } else { "Infinity" }}) }
            }));
            if track.c != NONE {
                match self.c[track.c as usize + i] {
                    0 => {}
                    1 => key.push(json!("阶跃")),
                    k => key.push(json!(self.bez[track.bez as usize + (k - 2) as usize])),
                }
            }
            Value::Array(key)
        }).collect()
    }

    pub(crate) fn export_attachments(&self, track: &AttTrack, names: &[String]) -> Vec<serde_json::Value> {
        (track.at as usize..(track.at + track.n) as usize).map(|i| {
            let key = names.get(self.att_k[i] as usize);
            serde_json::json!([self.att_t[i], key])
        }).collect()
    }

    /// evaluate(keys, t, setup, 1, true)：离散附件轨；None 表示用 setup，Some(None) 表示这一刻是 null
    #[inline]
    pub fn att_at(&self, tr: &AttTrack, time: f64) -> Option<Option<u32>> {
        let ts = &self.att_t[tr.at as usize..(tr.at + tr.n) as usize];
        if ts.is_empty() || time < ts[0] {
            return None;
        }
        let lo = upper(|i| ts[i], ts.len(), time);
        let k = self.att_k[tr.at as usize + lo - 1];
        Some((k != NONE).then_some(k))
    }
}

impl Track {
    pub fn is_empty(&self) -> bool {
        self.n == 0
    }
    /// 关键帧个数（统计用）
    pub fn len(&self) -> usize {
        self.n as usize
    }
    /// 找区间：返回 (a, b, u)；None 表示用 setup；b 为 None 表示在最后一帧之后
    #[inline]
    fn locate(&self, s: &TrackStore, time: f64) -> Option<(usize, Option<(usize, f64)>)> {
        let t = &s.t[self.t as usize..(self.t + self.n) as usize];
        if t.is_empty() || time < t[0] {
            return None;
        }
        let lo = upper(|i| t[i], t.len(), time);
        let a = lo - 1;
        if lo >= t.len() {
            return Some((a, None));
        }
        let u = (time - t[a]) / (t[lo] - t[a]);
        let u = if self.c == NONE {
            u
        } else {
            match s.c[self.c as usize + a] {
                0 => u,
                1 => 0.0,
                k => bezier(u, &s.bez[self.bez as usize + (k - 2) as usize]),
            }
        };
        Some((a, Some((lo, u))))
    }
    /// evaluate(keys, t, setup, 1)
    #[inline]
    pub fn eval1(&self, s: &TrackStore, time: f64, setup: f64) -> f64 {
        let v = &s.v[self.v as usize..];
        match self.locate(s, time) {
            None => setup,
            Some((a, None)) => v[a],
            Some((a, Some((b, u)))) => {
                let (p, q) = (v[a], v[b]);
                p + (q - p) * u
            }
        }
    }
    /// evaluate(keys, t, setup, 2)
    #[inline]
    pub fn eval2(&self, s: &TrackStore, time: f64, setup: [f64; 2]) -> [f64; 2] {
        debug_assert!(self.n == 0 || self.dims == 2);
        let v = &s.v[self.v as usize..];
        match self.locate(s, time) {
            None => setup,
            Some((a, None)) => [v[a * 2], v[a * 2 + 1]],
            Some((a, Some((b, u)))) => {
                let (p0, p1, q0, q1) = (v[a * 2], v[a * 2 + 1], v[b * 2], v[b * 2 + 1]);
                [p0 + (q0 - p0) * u, p1 + (q1 - p1) * u]
            }
        }
    }
}

#[inline]
fn upper(keys_t: impl Fn(usize) -> f64, len: usize, t: f64) -> usize {
    let (mut lo, mut hi) = (0usize, len);
    while lo < hi {
        let m = (lo + hi) >> 1;
        if keys_t(m) <= t {
            lo = m + 1
        } else {
            hi = m
        }
    }
    lo
}

/// evaluate(keys, t, setup, 1, true)：离散轨；None 表示用 setup
#[inline]
pub fn evaluate_discrete<T>(keys: &[(f64, T)], t: f64) -> Option<&T> {
    if keys.is_empty() || t < keys[0].0 {
        return None;
    }
    let lo = upper(|i| keys[i].0, keys.len(), t);
    Some(&keys[lo - 1].1)
}

/// topology(bones)：按出现顺序递归先访问父；返回拓扑序（原下标）
pub fn topology(names: &[String], parents: &[Option<String>]) -> Result<Vec<usize>> {
    use std::collections::HashMap;
    let mut by: HashMap<&str, usize> = HashMap::new();
    for (i, n) in names.iter().enumerate() {
        if by.insert(n.as_str(), i).is_some() {
            return Err(Error::new(format!("骨骼重名：{n}")));
        }
    }
    let mut state = vec![0u8; names.len()]; // 0 未访问 1 访问中 2 完成
    let mut order = Vec::with_capacity(names.len());
    fn visit(i: usize, names: &[String], parents: &[Option<String>], by: &HashMap<&str, usize>, st: &mut [u8], order: &mut Vec<usize>) -> Result<()> {
        if st[i] == 2 {
            return Ok(());
        }
        if st[i] == 1 {
            return Err(Error::new(format!("骨父链成环：{}", names[i])));
        }
        st[i] = 1;
        if let Some(p) = &parents[i] {
            let Some(&pi) = by.get(p.as_str()) else { return Err(Error::new(format!("缺少父骨：{p}"))) };
            visit(pi, names, parents, by, st, order)?;
        }
        st[i] = 2;
        order.push(i);
        Ok(())
    }
    for i in 0..names.len() {
        visit(i, names, parents, &by, &mut state, &mut order)?;
    }
    Ok(order)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn track_evaluation() {
        let mut s = TrackStore::deduped();
        let k = KeyBuf { t: vec![0.0, 100.0, 200.0], v: vec![0.0, 10.0, 20.0], c: vec![Curve::Linear, Curve::Step, Curve::Linear] };
        let t = s.push(&k, 1);
        assert_eq!(t.eval1(&s, -1.0, 7.0), 7.0); // 第一帧之前用 setup
        assert_eq!(t.eval1(&s, 50.0, 7.0), 5.0);
        assert_eq!(t.eval1(&s, 150.0, 7.0), 10.0); // 阶跃
        assert_eq!(t.eval1(&s, 999.0, 7.0), 20.0); // 最后一帧之后
        // 同样的轨只存一份；只有时刻相同的轨共用时刻列
        let t2 = s.push(&k, 1);
        assert_eq!((t2.t, t2.v, t2.c), (t.t, t.v, t.c));
        let k3 = KeyBuf { t: k.t.clone(), v: vec![1.0, 2.0, 3.0], c: vec![Curve::Linear; 3] };
        let t3 = s.push(&k3, 1);
        assert_eq!(t3.t, t.t);
        assert_ne!(t3.v, t.v);
        assert_eq!(t3.c, NONE);
        assert_eq!(t3.eval1(&s, 50.0, 0.0), 1.5);
        s.seal();
        assert_eq!(t3.eval1(&s, 150.0, 0.0), 2.5);
    }
    #[test]
    fn bezier_endpoints() {
        let c = [0.25, 0.1, 0.25, 1.0];
        assert_eq!(bezier(0.0, &c), 0.0);
        assert_eq!(bezier(1.0, &c), 1.0);
        assert!(bezier(0.5, &c) > 0.5);
    }
    #[test]
    fn matrix_and_inverse() {
        let m = matrix(3.0, 4.0, 30.0, [2.0, 0.5]);
        let p = mul(&m, &inverse(&m).unwrap());
        for (x, y) in p.iter().zip(identity().iter()) {
            assert!((x - y).abs() < 1e-12);
        }
        assert!(topology(&["a".into(), "b".into()], &[Some("b".into()), Some("a".into())]).is_err());
    }
}
