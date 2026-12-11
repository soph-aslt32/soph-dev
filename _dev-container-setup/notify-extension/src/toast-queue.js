// PowerShell（toast.ps1）を起動する順番と上限（D58。README の既知のリスクの R14）。窓ごとに 1 つ作る。
// - 同時に 1 つまで。起動の間隔は 2000 ms 以上。60 秒の間に 10 回まで。超えた分は捨てずに遅らせる。
// - 待っている命令は「removeGroup の行（1 つまで）」と「tag ごとの最後の命令」。起動するときに、まとめて 1 回で送る。
// - まだ送っていない show に、同じ tag の remove が来て、その tag のトーストが出ていなければ、両方を捨てる。
//   出ていないトーストへの remove も送らない（PowerShell を起動しない）。
'use strict';

const MIN_INTERVAL_MS = 2000;
const WINDOW_MS = 60000;
const MAX_PER_WINDOW = 10;

class ToastQueue {
  constructor({ run, now = Date.now, setTimeout: setT = setTimeout, clearTimeout: clearT = clearTimeout }) {
    this.run = run;
    this.now = now;
    this.setT = setT;
    this.clearT = clearT;
    this.pending = new Map(); // tag -> { kind: 'show' | 'remove', line }
    this.pendingGroup = null;
    this.shown = new Set();
    this.running = false;
    this.starts = [];
    this.lastStart = null;
    this.timer = null;
    this.disposed = false;
  }

  show(tag, line) {
    if (this.disposed) return;
    this.pending.delete(tag);
    this.pending.set(tag, { kind: 'show', line });
    this.schedule();
  }

  remove(tag, line) {
    if (this.disposed) return;
    const p = this.pending.get(tag);
    if (!this.shown.has(tag)) {
      if (p && p.kind === 'show') this.pending.delete(tag);
      return;
    }
    this.pending.delete(tag);
    this.pending.set(tag, { kind: 'remove', line });
    this.schedule();
  }

  removeGroup(line) {
    if (this.disposed) return;
    this.pending.clear();
    this.shown.clear();
    this.pendingGroup = line;
    this.schedule();
  }

  // トーストが出ている（か、出す命令を待っている）か
  hasShown() {
    if (this.shown.size > 0) return true;
    for (const p of this.pending.values()) if (p.kind === 'show') return true;
    return false;
  }

  dispose() {
    this.disposed = true;
    this.clearT(this.timer);
    this.timer = null;
    this.pending.clear();
    this.pendingGroup = null;
  }

  schedule() {
    if (this.disposed || this.running || (this.pending.size === 0 && this.pendingGroup === null)) return;
    const now = this.now();
    this.starts = this.starts.filter((t) => t > now - WINDOW_MS);
    let at = now;
    if (this.lastStart !== null) at = Math.max(at, this.lastStart + MIN_INTERVAL_MS);
    if (this.starts.length >= MAX_PER_WINDOW) at = Math.max(at, this.starts[this.starts.length - MAX_PER_WINDOW] + WINDOW_MS);
    this.clearT(this.timer);
    this.timer = null;
    if (at <= now) this.flush();
    else this.timer = this.setT(() => { this.timer = null; this.schedule(); }, at - now);
  }

  flush() {
    const lines = [];
    if (this.pendingGroup !== null) lines.push(this.pendingGroup);
    for (const [tag, p] of this.pending) {
      lines.push(p.line);
      if (p.kind === 'show') this.shown.add(tag); else this.shown.delete(tag);
    }
    this.pending.clear();
    this.pendingGroup = null;
    if (lines.length === 0) return;
    const now = this.now();
    this.running = true;
    this.lastStart = now;
    this.starts.push(now);
    let started;
    try { started = Promise.resolve(this.run(lines.join('\n'))); } catch { started = Promise.resolve(false); }
    started
      .catch(() => false)
      .then(() => { this.running = false; this.schedule(); });
  }
}

module.exports = { ToastQueue, MIN_INTERVAL_MS, WINDOW_MS, MAX_PER_WINDOW };
