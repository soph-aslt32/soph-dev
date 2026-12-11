// src/toast-queue.js（PowerShell の起動の順番と上限）のテスト。偽の時計で動かす。
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { ToastQueue } = require('../src/toast-queue');

// 偽の時計と、呼ばれた input を記録する run。done() で走っている run を終わらせる
function fixture() {
  let t = 0; const timers = []; const calls = []; let finish = () => {};
  const q = new ToastQueue({
    run: (input) => { calls.push(input); return new Promise((r) => { finish = () => r(true); }); },
    now: () => t, setTimeout: (f, ms) => { const h = { f, at: t + ms }; timers.push(h); return h; }, clearTimeout: (h) => { if (h) h.f = null; },
  });
  const advance = async (ms) => { t += ms; for (const h of timers.filter((x) => x.f && x.at <= t)) { const f = h.f; h.f = null; f(); } await Promise.resolve(); };
  return { q, calls, advance, done: async () => { finish(); await new Promise(setImmediate); } };
}
const A = 'aaaaaaaaaaaa', B = 'bbbbbbbbbbbb', C = 'cccccccccccc';

test('runs the first command at once', () => {
  const { q, calls } = fixture();
  q.show(A, 'show A');
  assert.deepEqual(calls, ['show A']);
});
test('waits 2 seconds between launches', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A'); await done();
  q.show(B, 'show B'); await advance(1999); assert.equal(calls.length, 1);
  await advance(1); assert.deepEqual(calls, ['show A', 'show B']);
});
test('launches at most 10 times in 60 seconds', async () => {
  const { q, calls, advance, done } = fixture();
  for (let i = 0; i < 10; i++) { q.show(i.toString(16).repeat(12), `show ${i}`); await done(); await advance(2000); }
  assert.equal(calls.length, 10);
  q.show(B, 'show B'); await done();
  await advance(59999 - 20000); assert.equal(calls.length, 10);
  await advance(1); assert.equal(calls.length, 11);
});
test('never runs two at the same time', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A');
  await advance(3000); q.show(B, 'show B'); await advance(3000);
  assert.deepEqual(calls, ['show A']);
  await done();
  assert.deepEqual(calls, ['show A', 'show B']);
});
test('sends the pending commands in one launch, in order', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A'); await done();
  q.show(B, 'show B'); q.show(C, 'show C'); q.remove(A, 'remove A');
  await advance(2000);
  assert.deepEqual(calls, ['show A', 'show B\nshow C\nremove A']);
});
test('keeps only the last command of a tag', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A'); await done();
  q.show(B, 'show B1'); q.show(B, 'show B2');
  await advance(2000);
  assert.deepEqual(calls, ['show A', 'show B2']);
});
test('cancels a show that has not run when its remove comes', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A'); await done();
  q.show(B, 'show B'); q.remove(B, 'remove B'); await advance(5000);
  assert.deepEqual(calls, ['show A']);
});
test('does not send a remove for a toast that was never shown', async () => {
  const { q, calls, advance } = fixture();
  q.remove(A, 'remove A'); await advance(5000);
  assert.deepEqual(calls, []);
});
test('sends a remove for a toast that was shown', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A'); await done();
  q.remove(A, 'remove A'); await advance(2000);
  assert.deepEqual(calls, ['show A', 'remove A']);
});
test('removeGroup drops the pending commands and forgets the shown toasts', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A'); await done();
  assert.equal(q.hasShown(), true);
  q.show(B, 'show B'); q.removeGroup('removeGroup G');
  assert.equal(q.hasShown(), false);
  await advance(2000);
  assert.deepEqual(calls, ['show A', 'removeGroup G']);
});
test('counts a pending show as shown, so that the focus removes it', () => {
  const { q } = fixture();
  q.show(A, 'show A'); q.show(B, 'show B');
  assert.equal(q.hasShown(), true);
});
test('dispose drops the pending commands', async () => {
  const { q, calls, advance, done } = fixture();
  q.show(A, 'show A'); await done();
  q.show(B, 'show B'); q.dispose(); await advance(5000);
  assert.deepEqual(calls, ['show A']);
});
