/* 动态参数不参与骨骼时间：选择电子钟字形、电池动作的值由目录解析。 */
(function (root) {
  'use strict';
  const E = root.NatsumeMotion = root.NatsumeMotion || {};
  class ParameterState {
    constructor(set, dateProvider) {
      this.set = set;
      this.dateProvider = dateProvider || (() => new Date());
      this.values = {电子钟:null, 电量:'绿'};
    }
    update(parameters) {
      if (!parameters || typeof parameters !== 'object' || Array.isArray(parameters)) throw Error('参数须为对象');
      const next = {...this.values};
      for (const [key, value] of Object.entries(parameters)) {
        if (key === '电子钟') {
          if (value !== null && (typeof value !== 'string' || !/^([01]\d|2[0-3]):[0-5]\d$/.test(value))) throw Error('电子钟须为00:00至23:59，或null恢复本机时间');
        } else if (key === '电量') {
          if (!['红', '绿'].includes(value)) throw Error('电量只支持红或绿');
        } else throw Error('未知动作参数：' + key);
        next[key] = value;
      }
      this.values = next;
    }
    overrides(clip) {
      const out = {}, bindings = this.set.参数绑定 || {}, clock = bindings.电子钟;
      if (clock && (!clock.适用动作 || clock.适用动作.includes(clip))) {
        const now = this.dateProvider() || new Date();
        const text = this.values.电子钟 ?? String(now.getHours()).padStart(2, '0') + ':' + String(now.getMinutes()).padStart(2, '0');
        const digits = text.replace(':', '');
        clock.数字槽.forEach((slot, i) => { out[slot] = {attachment:clock.数字附件[digits[i]]}; });
      }
      const battery = bindings.电池;
      if (battery && (!battery.适用动作 || battery.适用动作.includes(clip))) {
        for (const [slot, keys] of Object.entries(battery.插槽 || {})) out[slot] = {attachment:keys[this.values.电量]};
      }
      return out;
    }
  }
  E.ParameterState = ParameterState;
  if (typeof module === 'object' && module.exports) module.exports = E;
})(globalThis);
