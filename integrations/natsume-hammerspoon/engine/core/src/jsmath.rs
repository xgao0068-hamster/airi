//! 数学函数：三角函数用 Rust 标准库（不模仿 V8 的逐位结果，对照按容差，见 `compare-readme.md`）。
//! 只保留 JS Math.max / Math.min 的语义（NaN 传染、±0 次序），因为它们决定钳制和深度范围的取值，代价很小。

/// JS Math.max(a, b)
#[inline]
pub fn max(a: f64, b: f64) -> f64 {
    if a.is_nan() || b.is_nan() {
        return f64::NAN;
    }
    if a == b {
        if a == 0.0 {
            return if a.is_sign_negative() && b.is_sign_negative() { -0.0 } else { 0.0 };
        }
        return a;
    }
    if a > b { a } else { b }
}
/// JS Math.min(a, b)
#[inline]
pub fn min(a: f64, b: f64) -> f64 {
    if a.is_nan() || b.is_nan() {
        return f64::NAN;
    }
    if a == b {
        if a == 0.0 {
            return if a.is_sign_negative() || b.is_sign_negative() { -0.0 } else { 0.0 };
        }
        return a;
    }
    if a < b { a } else { b }
}
/// Math.max(0, Math.min(1, x))
#[inline]
pub fn clamp01(x: f64) -> f64 {
    max(0.0, min(1.0, x))
}
/// Math.hypot(...v)：平方和开方（不做 V8 的缩放 / 补偿求和）
#[inline]
pub fn hypot<const N: usize>(v: [f64; N]) -> f64 {
    let mut s = 0.0;
    for x in v {
        s += x * x;
    }
    s.sqrt()
}
#[inline]
pub fn sin(x: f64) -> f64 {
    x.sin()
}
#[inline]
pub fn cos(x: f64) -> f64 {
    x.cos()
}
#[inline]
pub fn acos(x: f64) -> f64 {
    x.acos()
}
