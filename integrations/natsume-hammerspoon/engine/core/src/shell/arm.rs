//! 连续手臂（宿主页 语音助手/走路阶段/控制/连续手臂.js 的数学部分：plan / sample / nearest）和正面手势规划（身体.js 的 姿势路径 / 手部段）。
//! 旧甲不画了，这些只用来算状态机的过渡时长和「当前姿势」，所以照搬运算次序。
use super::config::{ArmPose, ShellConfig};

/// 一段手臂路径的采样表（每两个节点之间 80 份，按弧长累计）
#[derive(Clone, Debug)]
pub struct ArmPlan {
    samples: Vec<(ArmPose, f64)>,
    length: f64,
}

/// plan(values, targets)：起点 + 目标姿势序列 → Catmull-Rom 采样表
pub fn plan(start: &ArmPose, targets: &[ArmPose]) -> ArmPlan {
    let mut nodes = vec![*start];
    nodes.extend_from_slice(targets);
    let n_seg = nodes.len() - 1;
    if n_seg == 0 {
        return ArmPlan { samples: vec![(*start, 0.0)], length: 0.0 };
    }
    let mut samples = Vec::with_capacity(n_seg * 80 + 1);
    let mut distance = 0.0;
    let mut prev: Option<ArmPose> = None;
    for n in 0..=n_seg * 80 {
        let q = n as f64 / 80.0;
        let i = (n_seg - 1).min(q.floor() as usize);
        let t = q - i as f64;
        let mut v = [[0.0; 5]; 2];
        for s in 0..2 {
            for j in 0..5 {
                let p0 = nodes[i.saturating_sub(1)][s][j];
                let p1 = nodes[i][s][j];
                let p2 = nodes[i + 1][s][j];
                let p3 = nodes[n_seg.min(i + 2)][s][j];
                v[s][j] = 0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t * t + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t * t * t);
            }
        }
        if let Some(pv) = prev {
            let mut d2 = 0.0;
            for s in 0..2 {
                for j in 0..3 {
                    let x = (v[s][j] - pv[s][j]) * if j == 2 { 0.35 } else { 1.0 };
                    d2 += x * x;
                }
            }
            distance += f64::sqrt(d2);
        }
        samples.push((v, distance));
        prev = Some(v);
    }
    ArmPlan { samples, length: distance }
}

/// sample(plan, t)：t ∈ [0,1]，余弦缓动后按弧长取点
pub fn sample(plan: &ArmPlan, t: f64) -> ArmPose {
    let q = (0.5 - 0.5 * f64::cos(std::f64::consts::PI * crate::jsmath::max(0.0, crate::jsmath::min(1.0, t)))) * plan.length;
    let (mut a, mut b) = (0usize, plan.samples.len() - 1);
    while a < b {
        let k = (a + b) >> 1;
        if plan.samples[k].1 < q {
            a = k + 1
        } else {
            b = k
        }
    }
    let hi = &plan.samples[a];
    let lo = &plan.samples[a.saturating_sub(1)];
    let u = if hi.1 == lo.1 { 1.0 } else { (q - lo.1) / (hi.1 - lo.1) };
    let mut out = [[0.0; 5]; 2];
    for s in 0..2 {
        for j in 0..5 {
            out[s][j] = lo.0[s][j] + (hi.0[s][j] - lo.0[s][j]) * u;
        }
    }
    out
}

/// nearest(values)：只比两侧的前两个值（目标点 x、y），平手取清单里靠前的
pub fn nearest(cfg: &ShellConfig, v: &ArmPose) -> String {
    let mut best = String::new();
    let mut d = f64::INFINITY;
    for (k, a) in &cfg.arm {
        let mut q = 0.0;
        for s in 0..2 {
            for j in 0..2 {
                let x = a[s][j] - v[s][j];
                q += x * x;
            }
        }
        if q < d {
            d = q;
            best = k.clone();
        }
    }
    best
}

/// 规划出来的一段（只有正面的两种：连续手臂、关键帧）
#[derive(Clone, Debug)]
pub struct Seg {
    /// true = 手臂，false = 关键帧
    pub arm: bool,
    /// 姿势边下标（`ShellConfig::edges`）
    pub path: Vec<usize>,
    pub to: String,
    pub pending_art: bool,
}
impl Seg {
    pub fn kind(&self) -> &'static str {
        if self.arm { "手臂" } else { "关键帧" }
    }
}

/// 姿势路径(from, to)：沿姿势边按代价找路（照 身体.js 的写法：每轮按距离稳定排序待访问表，不记已访问）
pub fn pose_path(cfg: &ShellConfig, from: &str, to: &str) -> Option<Vec<usize>> {
    use std::collections::HashMap;
    if from == to {
        return Some(vec![]);
    }
    let mut dist: HashMap<String, f64> = HashMap::from([(from.to_string(), 0.0)]);
    let mut paths: HashMap<String, Vec<usize>> = HashMap::from([(from.to_string(), vec![])]);
    let mut todo = vec![from.to_string()];
    while !todo.is_empty() {
        todo.sort_by(|a, b| dist[a].partial_cmp(&dist[b]).unwrap_or(std::cmp::Ordering::Equal));
        let n = todo.remove(0);
        if n == to {
            return paths.get(&n).cloned();
        }
        for (ei, e) in cfg.edges.iter().enumerate() {
            if e.from != n {
                continue;
            }
            let d = dist[&n] + e.cost;
            if d < dist.get(&e.to).copied().unwrap_or(f64::INFINITY) {
                dist.insert(e.to.clone(), d);
                let mut p = paths[&n].clone();
                p.push(ei);
                paths.insert(e.to.clone(), p);
                if !todo.contains(&e.to) {
                    todo.push(e.to.clone());
                }
            }
        }
    }
    None
}

/// 手臂到位(B, p)
pub fn arm_at(cfg: &ShellConfig, arm: Option<&ArmPose>, p: &str) -> bool {
    let (Some(a), Some(v)) = (arm, cfg.arm_pose(p)) else { return false };
    (0..2).all(|s| (0..5).all(|j| (a[s][j] - v[s][j]).abs() < 1e-6))
}

/// 手部段(from, to, B)：路径按装配能力拆成连续手臂段和关键帧段；None = 没路
pub fn hand_segments(cfg: &ShellConfig, from: &str, to: &str, arm: Option<&ArmPose>) -> Option<Vec<Seg>> {
    let path = pose_path(cfg, from, to)?;
    let ok = |p: &str| cfg.arm_pose(p).is_some();
    if path.is_empty() {
        return Some(if ok(to) && !arm_at(cfg, arm, to) { vec![Seg { arm: true, path: vec![], to: to.to_string(), pending_art: false }] } else { vec![] });
    }
    let mut segs: Vec<Seg> = vec![];
    for &ei in &path {
        let e = &cfg.edges[ei];
        let kind = ok(&e.from) && ok(&e.to);
        match segs.last_mut() {
            Some(last) if last.arm == kind => last.path.push(ei),
            _ => segs.push(Seg { arm: kind, path: vec![ei], to: String::new(), pending_art: false }),
        }
    }
    for s in &mut segs {
        s.to = cfg.edges[*s.path.last().unwrap()].to.clone();
        s.pending_art = s.path.iter().any(|&i| cfg.edges[i].pending_art);
    }
    Some(segs)
}
