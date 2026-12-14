/* 制作侧语义约束。只读姿态，不参与运行时求值，不修改/夹紧既有骨轨。 */
(function (root) {
  'use strict';
  const E = root.NatsumeMotion = root.NatsumeMotion || {};
  const finite = (v, label) => { if (!Number.isFinite(v)) throw Error(label + '须为有限数值'); return v; };
  const vec = (v, label) => { if (!Array.isArray(v) || v.length !== 2) throw Error(label + '须为二维数组'); return v.map(x => finite(x, label)); };
  const positive = (v, label, zero = false) => { finite(v, label); if (zero ? v < 0 : v <= 0) throw Error(label + '须为' + (zero ? '非负' : '正') + '数'); return v; };
  const source = (v, label) => { if (typeof v !== 'string' || !v.trim()) throw Error(label + '须给可读出处'); };
  const sub = (a, b) => [a[0] - b[0], a[1] - b[1]], norm = v => Math.hypot(...v);
  const dot = (a, b) => a[0] * b[0] + a[1] * b[1];
  const cross = (a, b) => a[0] * b[1] - a[1] * b[0];
  const point = (m, p) => [m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5]];
  const deg = r => r * 180 / Math.PI;
  const turn = (a, b, c) => { const u = sub(b, a), v = sub(c, b); return norm(u) < 1e-10 || norm(v) < 1e-10 ? null : deg(Math.atan2(cross(u, v), dot(u, v))); };
  const active = (r, name, t) => (!r.segments || r.segments.includes(name)) && (!r.interval || t >= r.interval[0] && t <= r.interval[1]);
  function visible(rule, pose) {
    if (!rule.visibleWhen) return true;
    for (const b of rule.visibleWhen.carrierBones || []) {
      const m = pose.world?.[b];
      if (!m) throw Error('缺少可见性载体骨：' + b);
      if (Math.abs(m[0] * m[3] - m[1] * m[2]) <= (rule.visibleWhen.determinantEpsilon ?? 1e-12)) return false;
    }
    const values = (rule.visibleWhen.slots || []).map(s => !!pose.slots?.[s]?.attachment && pose.slots[s].opacity > (rule.visibleWhen.opacity ?? 1e-6));
    return !values.length || (rule.visibleWhen.mode === 'all' ? values.every(Boolean) : values.some(Boolean));
  }
  function validateGate(r, pack, label) {
    if (r.segments && (!Array.isArray(r.segments) || !r.segments.length || r.segments.some(n => !pack.动画[n]))) throw Error(label + '引用未知动作段');
    if (r.interval) { vec(r.interval, label + '.interval'); if (r.interval[0] < 0 || r.interval[1] <= r.interval[0]) throw Error(label + '时段须递增且非负'); }
    if (r.visibleWhen) {
      const v = r.visibleWhen, names = new Set(pack.插槽.map(s => s.名));
      if (!v.slots?.length && !v.carrierBones?.length) throw Error(label + '须声明可见槽或隐藏载体骨');
      if (v.slots && (!Array.isArray(v.slots) || !v.slots.length || v.slots.some(s => !names.has(s)))) throw Error(label + '引用未知可见槽');
      if (v.carrierBones && (!Array.isArray(v.carrierBones) || !v.carrierBones.length || v.carrierBones.some(b => !pack.骨骼.some(x => x.名 === b)))) throw Error(label + '引用未知隐藏载体骨');
      if (v.mode !== undefined && !['any', 'all'].includes(v.mode)) throw Error(label + '可见模式须为any/all');
      if (v.opacity !== undefined) positive(v.opacity, label + '.opacity', true);
      if (v.determinantEpsilon !== undefined) positive(v.determinantEpsilon, label + '.determinantEpsilon', true);
    }
  }
  /** 纯二维固定骨长IK；不可达默认返回无解。closest只在调用方显式要求时投到可达环。 */
  function solveTwoBoneIK(options) {
    const H = vec(options.root, 'root'), T = vec(options.target, 'target'), L = vec(options.lengths, 'lengths');
    L.forEach(x => positive(x, '骨长'));
    if (![1, -1].includes(options.bendSign)) throw Error('bendSign须显式为1/-1');
    const policy = options.unreachable ?? 'reject';
    if (!['reject', 'closest'].includes(policy)) throw Error('unreachable须为reject/closest');
    const delta = sub(T, H), distance = norm(delta), range = [Math.abs(L[0] - L[1]), L[0] + L[1]];
    const epsilon = 1e-10 * Math.max(1, ...L), reachable = distance >= range[0] - epsilon && distance <= range[1] + epsilon;
    const status = reachable ? 'reachable' : distance > range[1] ? 'too-far' : 'too-near';
    const result = {reachable, status, policy, requestedTarget: T, distance, range, bendSign: options.bendSign, solution: null};
    if (!reachable && policy === 'reject') return result;
    const reference = vec(options.referenceDirection ?? [1, 0], 'referenceDirection');
    if (norm(reference) === 0) throw Error('referenceDirection不可为零');
    const direction = distance > epsilon ? delta.map(x => x / distance) : reference.map(x => x / norm(reference));
    const d = Math.max(range[0], Math.min(range[1], distance)), target = H.map((x, i) => x + direction[i] * d);
    let upper, lower, joint;
    if (d <= epsilon) { upper = Math.atan2(direction[1], direction[0]); joint = options.bendSign * Math.PI; lower = upper + joint; }
    else {
      // acos输入的截断只吸收浮点舍入；不可达行为已由上面的显式policy决定。
      joint = options.bendSign * Math.acos(Math.max(-1, Math.min(1, (d * d - L[0] * L[0] - L[1] * L[1]) / (2 * L[0] * L[1]))));
      upper = Math.atan2(direction[1], direction[0]) - Math.atan2(L[1] * Math.sin(joint), L[0] + L[1] * Math.cos(joint));
      lower = upper + joint;
    }
    const elbow = [H[0] + L[0] * Math.cos(upper), H[1] + L[0] * Math.sin(upper)];
    const end = [elbow[0] + L[1] * Math.cos(lower), elbow[1] + L[1] * Math.sin(lower)];
    result.solution = {root: H, joint: elbow, end, solvedTarget: target, upperDegrees: deg(upper), lowerDegrees: deg(lower), turnDegrees: deg(joint), targetError: norm(sub(end, T)), projected: !reachable, singular: d <= epsilon};
    return result;
  }
  class SemanticRig {
    constructor(pack, contract) {
      if (contract?.version !== 'motion-authoring/1') throw Error('制作契约须为motion-authoring/1');
      source(contract.source, '制作契约source');
      this.pack = pack; this.contract = contract;
      const names = new Set(pack.骨骼.map(b => b.名));
      if (!contract.points || !Object.keys(contract.points).length) throw Error('须显式声明语义点');
      for (const [bone, role] of Object.entries(contract.boneRoles || {})) {
        if (!names.has(bone) || !['limb', 'affine-helper', 'projection-helper', 'render-helper'].includes(role)) throw Error('未知骨或骨角色：' + bone);
      }
      for (const [id, p] of Object.entries(contract.points)) {
        if (!names.has(p.bone)) throw Error(id + '引用未知骨');
        vec(p.local, id + '.local'); source(p.source, id + '.source'); source(p.semantic, id + '.semantic');
        if (!['joint', 'contact', 'marker'].includes(p.kind)) throw Error(id + '.kind须显式声明joint/contact/marker');
        if (p.kind === 'joint' && contract.boneRoles?.[p.bone] !== 'limb') throw Error(id + '真人关节点须显式绑limb骨，不能把辅助骨当关节');
        validateGate(p, pack, id);
      }
    }
    points(pose, options = {}) {
      const host = vec(options.hostPosition ?? [0, 0], 'hostPosition');
      const worldPosition = options.worldPosition ?? pose.worldPosition;
      if (worldPosition !== undefined) finite(worldPosition, 'worldPosition');
      const out = Object.create(null);
      for (const [id, p] of Object.entries(this.contract.points)) {
        const m = pose.world?.[p.bone];
        if (!Array.isArray(m) || m.length !== 6 || !m.every(Number.isFinite)) throw Error(id + '缺少有限骨世界矩阵');
        const model = point(m, p.local);
        out[id] = {model, world: worldPosition === undefined ? null : [model[0] + worldPosition + host[0], model[1] + host[1]], visible: active(p, pose.name, pose.t) && visible(p, pose), bone: p.bone, semantic: p.semantic, source: p.source};
      }
      return out;
    }
  }
  // 不等间隔三点差分；端点用单侧割线。输入秒，输出位置/秒。
  function derivative(rows, i, read) {
    if (rows.length < 2) return null;
    if (i === 0 || i === rows.length - 1) {
      const a = rows[i === 0 ? 0 : i - 1], b = rows[i === 0 ? 1 : i], dt = (b.t - a.t) / 1000;
      return sub(read(b), read(a)).map(x => x / dt);
    }
    const a = rows[i - 1], b = rows[i], c = rows[i + 1], h = (b.t - a.t) / 1000, k = (c.t - b.t) / 1000;
    const center = read(b);
    return read(a).map((x, axis) => -k / (h * (h + k)) * (x - center[axis]) + h / (k * (h + k)) * (read(c)[axis] - center[axis]));
  }
  class AuthoringConstraints extends SemanticRig {
    constructor(pack, contract) {
      super(pack, contract);
      const ids = new Set();
      for (const type of ['lengths', 'joints', 'contacts']) for (const r of contract[type] || []) {
        if (!r.id || ids.has(r.id)) throw Error('约束id须非空且唯一'); ids.add(r.id); source(r.source, r.id + '.source'); validateGate(r, pack, r.id);
        const refs = type === 'lengths' ? [r.from, r.to] : type === 'joints' ? r.points : [r.point];
        if (!Array.isArray(refs) || refs.length !== (type === 'joints' ? 3 : type === 'lengths' ? 2 : 1) || refs.some(p => !contract.points[p])) throw Error(r.id + '引用未知语义点');
        if (type === 'lengths') { positive(r.length, r.id + '.length', true); positive(r.tolerance, r.id + '.tolerance', true); }
        if (type === 'joints') {
          if (refs.some(p => contract.points[p].kind !== 'joint')) throw Error(r.id + '关节限制只接受显式joint语义点');
          if (r.bendSign !== undefined && ![1, -1].includes(r.bendSign)) throw Error(r.id + '.bendSign须为1/-1');
          if (r.minDegrees !== undefined) finite(r.minDegrees, r.id + '.minDegrees');
          if (r.maxDegrees !== undefined) finite(r.maxDegrees, r.id + '.maxDegrees');
          if ((r.minDegrees ?? -180) > (r.maxDegrees ?? 180)) throw Error(r.id + '角度范围须递增');
          if (r.bendTolerance !== undefined) positive(r.bendTolerance, r.id + '.bendTolerance', true);
        }
        if (type === 'contacts') {
          if (!r.segments?.length || !r.interval) throw Error(r.id + '接触须显式给动作段和时段');
          vec(r.surface?.origin, r.id + '.surface.origin'); vec(r.surface?.normal, r.id + '.surface.normal');
          if (norm(r.surface.normal) === 0) throw Error(r.id + '接触面法向不可为零');
          if (r.target) vec(r.target, r.id + '.target');
          for (const key of ['normal', 'tangent', 'speed']) positive(r.tolerance?.[key], r.id + '.tolerance.' + key, true);
        }
      }
    }
    checkSamples(name, frames, options = {}) {
      if (!this.pack.动画[name]) throw Error('动作段不存在：' + name);
      if (!Array.isArray(frames) || !frames.length) throw Error('须提供至少一个姿态样本');
      const pp = positive(this.pack.每点像素, '每点像素'), rows = frames.map(f => {
        const pose = f.pose || f, t = finite(f.t ?? pose.t, '样本时间');
        if (t < 0 || t > this.pack.动画[name].毫秒) throw Error('样本时间超出动作段');
        const resolve = v => typeof v === 'function' ? v(pose, t, name) : v;
        return {t, pose, points: this.points({...pose, name, t}, {worldPosition: resolve(options.worldPosition), hostPosition: resolve(options.hostPosition)})};
      }).sort((a, b) => a.t - b.t);
      if (rows.some((r, i) => i && r.t === rows[i - 1].t)) throw Error('样本时间不可重复');
      const issues = [], lengths = [], joints = [], contacts = [], velocities = [];
      const issue = (code, rule, t, actual, expected, excess) => {
        let x = issues.find(x => x.code === code && x.rule === rule.id);
        const at = {segment: name, time: t, actual, expected, excess};
        if (!x) { x = {code, rule: rule.id, source: rule.source, count: 0, first: at, worst: at}; issues.push(x); }
        x.count++; if (excess > x.worst.excess) x.worst = at;
      };
      const selected = (rule, refs) => rows.filter(r => active(rule, name, r.t) && visible(rule, r.pose) && refs.every(p => r.points[p].visible));
      for (const r of this.contract.lengths || []) {
        const samples = selected(r, [r.from, r.to]), values = samples.map(x => norm(sub(x.points[r.to].model, x.points[r.from].model)));
        const errors = values.map(v => Math.abs(v - r.length));
        values.forEach((v, i) => { if (errors[i] > r.tolerance) issue('fixed-length', r, samples[i].t, v, {length: r.length, tolerance: r.tolerance}, errors[i] - r.tolerance); });
        lengths.push({id: r.id, source: r.source, checked: values.length, skipped: rows.length - values.length, expected: r.length, range: values.length ? [Math.min(...values), Math.max(...values)] : null, maximumError: errors.length ? Math.max(...errors) : null});
      }
      for (const r of this.contract.joints || []) {
        const samples = selected(r, r.points), values = [];
        for (const row of samples) {
          const angle = turn(...r.points.map(p => row.points[p].model));
          if (angle === null) { issue('degenerate-joint', r, row.t, null, '非零骨长', Infinity); continue; }
          values.push(angle);
          const min = r.minDegrees ?? -180, max = r.maxDegrees ?? 180;
          if (angle < min || angle > max) issue('joint-limit', r, row.t, angle, [min, max], Math.max(min - angle, angle - max));
          if (r.bendSign && angle * r.bendSign < -(r.bendTolerance ?? 1e-7)) issue('bend-direction', r, row.t, angle, r.bendSign, -angle * r.bendSign);
        }
        joints.push({id: r.id, source: r.source, checked: samples.length, skipped: rows.length - samples.length, degrees: values.length ? [Math.min(...values), Math.max(...values)] : null});
      }
      for (const [id, p] of Object.entries(this.contract.points)) {
        // 每个可见连续区间单独差分，避免跨隐藏时段制造速度。
        const groups = []; let group = [];
        for (const row of rows) { if (row.points[id].visible) group.push(row); else if (group.length) { groups.push(group); group = []; } }
        if (group.length) groups.push(group);
        let modelMax = null, worldMax = null;
        for (const g of groups) for (const space of ['model', 'world']) {
          if (!g.every(x => x.points[id][space])) continue;
          for (let i = 0; i < g.length; i++) {
          const v = derivative(g, i, x => x.points[id][space]); if (!v) continue;
          const peak = {time: g[i].t, vector: v, speed: norm(v), desktopPointsPerSecond: norm(v) / pp};
          if (space === 'model' && (!modelMax || peak.speed > modelMax.speed)) modelMax = peak;
          if (space === 'world' && (!worldMax || peak.speed > worldMax.speed)) worldMax = peak;
          }
        }
        velocities.push({point: id, semantic: p.semantic, source: p.source, modelMaximum: modelMax, worldMaximum: worldMax});
      }
      for (const r of this.contract.contacts || []) {
        const samples = selected(r, [r.point]), n = r.surface.normal.map(x => x / norm(r.surface.normal)), tangent = [-n[1], n[0]];
        if (!r.segments.includes(name)) { contacts.push({id: r.id, source: r.source, checked: 0, skipped: true, reason: 'other-segment'}); continue; }
        const intended = rows.filter(row => active(r, name, row.t));
        for (const row of intended) if (!visible(r, row.pose) || !row.points[r.point].visible) issue('contact-hidden', r, row.t, false, '声明支撑时段内语义接触点可见', 1);
        if (!samples.length) { issue('contact-coverage', r, r.interval[0], null, r.interval, 1); contacts.push({id: r.id, source: r.source, checked: 0, covered: false}); continue; }
        if (samples.some(x => !x.points[r.point].world)) throw Error(r.id + '接触检查必须提供worldPosition；不能用模型内坐标代替');
        const target = r.target || samples[0].points[r.point].world, ps = samples.map(x => x.points[r.point].world);
        let normalMax = 0, tangentMax = 0, speedMax = 0, path = 0;
        samples.forEach((row, i) => {
          const gap = Math.abs(dot(sub(ps[i], r.surface.origin), n)), slip = Math.abs(dot(sub(ps[i], target), tangent));
          normalMax = Math.max(normalMax, gap); tangentMax = Math.max(tangentMax, slip);
          if (i) path += Math.abs(dot(sub(ps[i], ps[i - 1]), tangent));
          const v = derivative(samples, i, x => x.points[r.point].world), speed = v ? Math.abs(dot(v, tangent)) : 0;
          speedMax = Math.max(speedMax, speed);
          if (gap > r.tolerance.normal) issue('contact-normal', r, row.t, gap, r.tolerance.normal, gap - r.tolerance.normal);
          if (slip > r.tolerance.tangent) issue('contact-slide', r, row.t, slip, r.tolerance.tangent, slip - r.tolerance.tangent);
          if (speed > r.tolerance.speed) issue('contact-speed', r, row.t, speed, r.tolerance.speed, speed - r.tolerance.speed);
        });
        const covered = samples[0].t === r.interval[0] && samples.at(-1).t === r.interval[1];
        if (!covered) issue('contact-coverage', r, samples[0].t, [samples[0].t, samples.at(-1).t], r.interval, 1);
        contacts.push({id: r.id, source: r.source, checked: samples.length, covered, worldTarget: target, maximumNormalGap: normalMax, maximumTangentDrift: tangentMax, tangentPath: path, maximumTangentSpeed: speedMax, desktop: {maximumNormalGap: normalMax / pp, maximumTangentDrift: tangentMax / pp, tangentPath: path / pp, maximumTangentSpeed: speedMax / pp}});
      }
      return {ok: !issues.length, segment: name, source: this.contract.source, scope: '制作侧CPU二维语义点检查；不修改轨道、不证明三维ROM/像素/GPU/宿主', order: ['final-pose', 'semantic-points', 'fixed-length', 'joint-limits', 'finite-difference', 'world-contact'], units: {position: 'model-pixel', time: 'ms', speed: 'model-pixel/second', desktop: 'point', pixelsPerPoint: pp}, sampling: {count: rows.length, times: rows.map(r => r.t), minimumStepMs: rows.length > 1 ? Math.min(...rows.slice(1).map((r, i) => r.t - rows[i].t)) : null, maximumStepMs: rows.length > 1 ? Math.max(...rows.slice(1).map((r, i) => r.t - rows[i].t)) : null, derivative: '不等间隔三点差分；端点单侧割线；离散跳变的结果是采样相关割线，不是瞬时物理速度'}, issues, lengths, joints, contacts, velocities};
    }
    checkClip(model, name, options = {}) {
      const clip = this.pack.动画[name]; if (!clip) throw Error('动作段不存在：' + name);
      const maxStep = positive(options.maxStepMs ?? 10, 'maxStepMs'), tolerance = positive(options.adaptiveTolerance ?? 0.25, 'adaptiveTolerance', true);
      const maxDepth = options.maxDepth ?? 6; if (!Number.isInteger(maxDepth) || maxDepth < 0 || maxDepth > 16) throw Error('maxDepth须为0到16整数');
      const minStep = positive(options.minStepMs ?? 0.01, 'minStepMs'), epsilon = positive(options.boundaryEpsilonMs ?? 0.001, 'boundaryEpsilonMs');
      let sample = options.sample;
      if (!sample) { if (!E.Player) throw Error('默认采样须先加载播放.js，或显式给sample'); const player = new E.Player(model, {initial: name, clock: () => 0}); player.play(name, {base: options.base ?? 0}); sample = t => player.seek(t); }
      const cache = new Map(), get = t => { if (!cache.has(t)) { const pose = sample(t, name); cache.set(t, {pose, t}); } return cache.get(t); };
      const times = new Set([0, clip.毫秒, ...(options.times || [])]);
      const keyTimes = new Set([0, clip.毫秒]);
      const addKeys = keys => { for (const row of keys || []) if (Array.isArray(row) && Number.isFinite(row[0])) keyTimes.add(row[0]); };
      addKeys(clip.位); addKeys(clip.次序); addKeys(clip.事件);
      for (const b of Object.values(clip.骨 || {})) for (const keys of Object.values(b)) addKeys(keys);
      for (const s of Object.values(clip.插槽 || {})) for (const keys of Object.values(s)) addKeys(keys);
      for (const r of [...(this.contract.lengths || []), ...(this.contract.joints || []), ...(this.contract.contacts || []), ...Object.values(this.contract.points)]) if ((!r.segments || r.segments.includes(name)) && r.interval) r.interval.forEach(t => keyTimes.add(t));
      for (const t of keyTimes) for (const q of [t - epsilon, t, t + epsilon]) if (q >= 0 && q <= clip.毫秒) times.add(q);
      for (let i = 1, count = Math.ceil(clip.毫秒 / maxStep); i < count; i++) times.add(clip.毫秒 * i / count);
      for (const t of times) if (!Number.isFinite(t) || t < 0 || t > clip.毫秒) throw Error('采样时间超出动作段');
      const resolve = (v, f) => typeof v === 'function' ? v(f.pose, f.t, name) : v;
      const mapped = new Map(), positions = t => { if (!mapped.has(t)) { const f = get(t); mapped.set(t, this.points({...f.pose, name, t}, {worldPosition: resolve(options.worldPosition, f), hostPosition: resolve(options.hostPosition, f)})); } return mapped.get(t); };
      let adaptiveSplits = 0;
      const refine = (a, b, depth) => {
        if (depth >= maxDepth || b - a <= minStep) return;
        const mid = (a + b) / 2, pa = positions(a), pb = positions(b), pm = positions(mid);
        const error = Math.max(0, ...Object.keys(pa).filter(id => pa[id].visible && pb[id].visible && pm[id].visible).map(id => {
          const space = pa[id].world && pb[id].world && pm[id].world ? 'world' : 'model';
          return norm(pm[id][space].map((v, i) => v - (pa[id][space][i] + pb[id][space][i]) / 2));
        }));
        if (error > tolerance) { times.add(mid); adaptiveSplits++; refine(a, mid, depth + 1); refine(mid, b, depth + 1); }
      };
      const sorted = () => [...times].sort((a, b) => a - b).filter((v, i, a) => !i || v - a[i - 1] > 1e-8);
      const initial = sorted(); for (let i = 1; i < initial.length; i++) refine(initial[i - 1], initial[i], 0);
      const report = this.checkSamples(name, sorted().map(get), options);
      report.sampling = {...report.sampling, maxStepMs: maxStep, boundaryEpsilonMs: epsilon, adaptiveTolerance: tolerance, maxDepth, adaptiveSplits, guarantee: '关键帧及两侧+有界步长+语义点中点偏差细分；有限采样，不是连续时间解析证明'};
      return report;
    }
  }
  E.SemanticRig = SemanticRig; E.AuthoringConstraints = AuthoringConstraints; E.solveTwoBoneIK = solveTwoBoneIK;
  if (typeof module === 'object' && module.exports) module.exports = E;
})(globalThis);
