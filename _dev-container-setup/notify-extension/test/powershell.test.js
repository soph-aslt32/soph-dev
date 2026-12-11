// src/powershell.js（toast.ps1 を起動する）のテスト。本物の PowerShell は起動せず、偽の spawn を渡す。
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { runToastScript } = require('../src/powershell');

// 偽の spawn。behavior(child) で、子の出力と終わり方を決める
function fakeSpawn(behavior) {
  const calls = [];
  const spawn = (file, args, options) => {
    const child = new EventEmitter();
    child.stdout = new EventEmitter();
    child.stderr = new EventEmitter();
    child.stdin = { written: '', ended: false, end(s) { this.written += s || ''; this.ended = true; } };
    child.killed = false;
    child.kill = () => { child.killed = true; setImmediate(() => child.emit('close', null)); };
    calls.push({ file, args, options, child });
    setImmediate(() => behavior(child));
    return child;
  };
  return { spawn, calls };
}
const opts = (spawn, timeoutMs = 10000) => ({ systemRoot: 'C:\\Windows', scriptPath: 'C:\\ext\\toast.ps1', timeoutMs, spawn });

test('starts Windows PowerShell with the fixed arguments', async () => {
  const f = fakeSpawn((c) => { c.stdout.emit('data', 'ok show 0123456789ab'); c.emit('close', 0); });
  const r = await runToastScript('show x', opts(f.spawn));
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].file, 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe');
  assert.deepEqual(f.calls[0].args, ['-NoProfile', '-NonInteractive', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-File', 'C:\\ext\\toast.ps1']);
  assert.deepEqual(f.calls[0].options, { windowsHide: true, shell: false, detached: false, stdio: ['pipe', 'pipe', 'pipe'] });
  assert.equal(f.calls[0].child.stdin.written, 'show x\n');
  assert.equal(f.calls[0].child.stdin.ended, true);
  assert.deepEqual(r, { code: 0, stdout: 'ok show 0123456789ab', stderr: '', error: null });
});
test('kills it after the timeout', async () => {
  const f = fakeSpawn(() => {});
  const r = await runToastScript('show x', opts(f.spawn, 20));
  assert.equal(f.calls[0].child.killed, true);
  assert.equal(r.code, null);
});
test('cuts stdout and stderr at 4096 characters', async () => {
  const f = fakeSpawn((c) => { c.stdout.emit('data', 'a'.repeat(3000)); c.stdout.emit('data', 'a'.repeat(3000)); c.stderr.emit('data', 'e'.repeat(5000)); c.emit('close', 1); });
  const r = await runToastScript('show x', opts(f.spawn));
  assert.equal(r.stdout.length, 4096);
  assert.equal(r.stderr.length, 4096);
  assert.equal(r.code, 1);
});
test('reads stderr that is not UTF-8 as Shift_JIS (the code page of PowerShell on Japanese Windows)', async () => {
  // 「存在しません」の Shift_JIS のバイト列（PowerShell 自身が -File の誤りなどを書くときの文字コード）
  const sjis = Buffer.from([0x91, 0xb6, 0x8d, 0xdd, 0x82, 0xb5, 0x82, 0xdc, 0x82, 0xb9, 0x82, 0xf1]);
  const f = fakeSpawn((c) => { c.stderr.emit('data', Buffer.from('-File: ', 'ascii')); c.stderr.emit('data', sjis); c.emit('close', 1); });
  const r = await runToastScript('show x', opts(f.spawn));
  assert.equal(r.stderr, '-File: 存在しません');
});
test('keeps UTF-8 output as it is', async () => {
  const f = fakeSpawn((c) => { c.stdout.emit('data', Buffer.from('ok エラー', 'utf8')); c.emit('close', 0); });
  const r = await runToastScript('show x', opts(f.spawn));
  assert.equal(r.stdout, 'ok エラー');
});
test('reports a spawn error', async () => {
  const f = fakeSpawn((c) => c.emit('error', new Error('ENOENT')));
  const r = await runToastScript('show x', opts(f.spawn));
  assert.equal(r.code, null);
  assert.equal(r.error, 'ENOENT');
});
