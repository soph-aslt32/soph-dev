// toast.ps1 を Windows PowerShell 5.1 で起動し、命令を標準入力で渡す（D58）。
// 引数は固定。-EncodedCommand・-WindowStyle Hidden・shell: true は使わない（windowsHide で窓を出さない）。
'use strict';
const path = require('path');

const MAX_OUTPUT = 4096;

// 出力のバイト列を文字にする。toast.ps1 が書くのは英数字だけだが、PowerShell 自身のエラー（-File の誤りなど）は
// コンソールの文字コード（日本語の Windows では Shift_JIS）で書かれる。UTF-8 として読めなければ Shift_JIS として読む
function decodeOutput(bytes) {
  try { return new TextDecoder('utf-8', { fatal: true }).decode(bytes); } catch { /* not UTF-8 */ }
  try { return new TextDecoder('shift_jis').decode(bytes); } catch { /* the runtime has no Shift_JIS decoder */ }
  return Buffer.from(bytes).toString('latin1');
}

function runToastScript(input, { systemRoot, scriptPath, timeoutMs, spawn = require('child_process').spawn }) {
  return new Promise((resolve) => {
    const file = path.win32.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
    const args = ['-NoProfile', '-NonInteractive', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-File', scriptPath];
    const out = { stdout: [], stderr: [] };
    const size = { stdout: 0, stderr: 0 };
    const collect = (name) => (d) => {
      const b = Buffer.isBuffer(d) ? d : Buffer.from(String(d), 'utf8');
      const room = MAX_OUTPUT - size[name];
      if (room <= 0) return;
      out[name].push(b.subarray(0, room));
      size[name] += Math.min(room, b.length);
    };
    let error = null;
    let finished = false;
    let timer = null;
    const finish = (code) => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      resolve({ code, stdout: decodeOutput(Buffer.concat(out.stdout)), stderr: decodeOutput(Buffer.concat(out.stderr)), error });
    };
    let child;
    try {
      child = spawn(file, args, { windowsHide: true, shell: false, detached: false, stdio: ['pipe', 'pipe', 'pipe'] });
    } catch (e) {
      error = String((e && e.message) || e);
      finish(null);
      return;
    }
    child.stdout.on('data', collect('stdout'));
    child.stderr.on('data', collect('stderr'));
    child.on('error', (e) => { error = String((e && e.message) || e); finish(null); });
    child.on('close', (code) => finish(code));
    timer = setTimeout(() => {
      try { child.kill(); } catch { /* already gone */ }
      finish(null);
    }, timeoutMs);
    if (typeof child.stdin.on === 'function') child.stdin.on('error', () => { /* the script ended early; its exit code tells */ });
    child.stdin.end(input + '\n');
  });
}

module.exports = { runToastScript };
