// dcs 通知: dev-container-setup の開発環境の窓で、Claude Code の会話が承認待ち・回答待ち・完了・エラーになったら知らせる
// （D58）。Windows の VS Code にだけ入れる（extensionKind: ui）。判断は core.js、PowerShell は powershell.js と
// toast-queue.js に任せ、ここでは VS Code とつなぐ。同期の API（*Sync・spawnSync）と readFile は使わない（その窓のリモートの入出力を止めるため）。
'use strict';
const vscode = require('vscode');
const path = require('path');
const core = require('./core');
const { runToastScript } = require('./powershell');
const { ToastQueue } = require('./toast-queue');

const EXT_ID = 'dcs-local.dcs-notify';
// コンテナごとのメモリ上のフォルダ（コンテナを止めると消える）。フック（image\dcs-notify-hook.sh）と同じ場所
const STATE_DIR = '/dev/shm/dcs-notify/state';
const OPEN_COMMAND = 'dcsNotify.openSession';
const LOG_COMMAND = 'dcsNotify.showLog';
const SCAN_DEBOUNCE_MS = 1000;
const FOCUS_SETTLE_MS = 1500;
const FOCUS_SCAN_MIN_MS = 30000;
const FALLBACK_SCAN_MS = 45000;
const STARTUP_RESCAN_MS = 5000;
const TERMINAL_PID_WAIT_MS = 1000;
const PS_TIMEOUT_MS = 10000;
const DEACTIVATE_TIMEOUT_MS = 4000;
const ACTIVE_KEY = 'dcsNotify.active';

let notifier = null;

const delay = (ms, value) => new Promise((resolve) => setTimeout(() => resolve(value), ms));
const message = (e) => String((e && e.message) || e);

// ターミナルの PID。返ってこないターミナルで止まらないよう、待つのは 1 秒まで
function terminalPid(t) {
  return Promise.race([Promise.resolve(t.processId).catch(() => undefined), delay(TERMINAL_PID_WAIT_MS, undefined)]);
}

class Notifier {
  constructor(env, authority, scheme, scriptPath, memento) {
    this.env = env;
    this.memento = memento;
    this.dirUri = vscode.Uri.from({ scheme, authority, path: STATE_DIR });
    this.scriptPath = scriptPath;
    this.states = new Map();
    this.disposables = [];
    this.timers = { scan: null, focus: null, fallback: null, startup: null };
    this.scanChain = Promise.resolve();
    this.settledFocus = vscode.window.state.focused;
    this.lastFocusScan = 0;
    this.warning = null; // { kind: 'setup' | 'powershell', reason }
    this.disposed = false;
    this.out = vscode.window.createOutputChannel('dcs 通知');
    this.status = vscode.window.createStatusBarItem('dcs-notify.status', vscode.StatusBarAlignment.Left, 100);
    this.status.name = 'dcs 通知';
    this.queue = new ToastQueue({ run: (input) => this.runPowerShell(input, PS_TIMEOUT_MS) });
    this.disposables.push(this.out, this.status);
  }

  log(text) { this.out.appendLine(`[${new Date().toLocaleTimeString('ja-JP', { hour12: false })}] ${text}`); }

  async start() {
    this.log(`開発環境 ${this.env} の窓で働きます。`);
    // 前の拡張が落ちていたら、前の窓が出したトーストが残っているかもしれないので、1 回消す（このあとの読み直しで出し直す）
    if (await core.markActive(this.memento, ACTIVE_KEY)) {
      this.log('前回は正しく終わらなかったので、この開発環境のトーストを消します。');
      this.queue.removeGroup(core.removeGroupLine(this.env));
    }
    try {
      await vscode.workspace.fs.createDirectory(this.dirUri);
      const watcher = vscode.workspace.createFileSystemWatcher(new vscode.RelativePattern(this.dirUri, '*'));
      this.disposables.push(watcher,
        watcher.onDidCreate(() => this.scheduleScan('event')),
        watcher.onDidChange(() => this.scheduleScan('event')),
        watcher.onDidDelete(() => this.scheduleScan('event')));
    } catch (e) {
      this.setWarning('setup', `状態のフォルダ（${STATE_DIR}）を見張れませんでした: ${message(e)}`);
      return;
    }
    this.log(`状態のフォルダ（${STATE_DIR}）の見張りを始めました。`);
    this.disposables.push(
      vscode.window.onDidChangeWindowState(() => this.onWindowState()),
      vscode.window.onDidOpenTerminal(() => this.refresh()),
      vscode.window.onDidCloseTerminal(() => this.refresh()),
    );
    this.scheduleScan('startup', 0);
    this.timers.startup = setTimeout(() => this.scheduleScan('startup+5s', 0), STARTUP_RESCAN_MS);
  }

  scheduleScan(why, wait = SCAN_DEBOUNCE_MS) {
    if (this.disposed) return;
    clearTimeout(this.timers.scan);
    this.timers.scan = setTimeout(() => {
      this.scanChain = this.scanChain.then(() => this.scan(why)).catch((e) => this.log(`読み直しに失敗しました（${why}）: ${message(e)}`));
    }, wait);
  }

  async scan(why) {
    if (this.disposed) return;
    let entries;
    try { entries = await vscode.workspace.fs.readDirectory(this.dirUri); } catch (e) { this.log(`状態のフォルダを読めませんでした（${why}）: ${message(e)}`); return; }
    const names = entries.filter(([, type]) => type === vscode.FileType.File).map(([name]) => name);
    const next = core.nextStates(names, this.states, Date.now());
    const changes = core.diffStates(this.states, next);
    this.states = next;
    const views = await this.views();
    for (const ch of changes) {
      if (ch.change === 'enter') await this.notify(views.find((v) => v.tag === ch.tag), views);
      else this.queue.remove(ch.tag, core.removeLine(this.env, ch.tag));
    }
    this.render(views);
    this.armFallback();
  }

  // 会話ごとの表示用の値（ターミナルの番号とタイトル）
  async views() {
    const terms = vscode.window.terminals;
    const pids = await Promise.all(terms.map(terminalPid));
    const numbers = core.numberTerminals(pids);
    const byPid = new Map();
    terms.forEach((t, i) => { if (numbers.has(pids[i])) byPid.set(pids[i], t); });
    return [...this.states.values()].map((s) => ({ ...s, index: numbers.get(s.pid) || 0, title: byPid.has(s.pid) ? core.cleanTitle(byPid.get(s.pid).name) : '' }));
  }

  async notify(view, views) {
    if (!view) return;
    if (vscode.window.state.focused) {
      vscode.window.showInformationMessage(core.messageText(this.env, view, views), 'ターミナルを開く')
        .then((sel) => { if (sel) this.openSession(view.tag); });
      return;
    }
    let uri;
    try {
      uri = await vscode.env.asExternalUri(vscode.Uri.parse(`${vscode.env.uriScheme}://${EXT_ID}/open?tag=${view.tag}`));
    } catch (e) {
      this.setWarning('powershell', `トーストのリンクを作れませんでした: ${message(e)}`);
      return;
    }
    this.queue.show(view.tag, core.showLine(this.env, view, uri.toString(true)));
  }

  async runPowerShell(input, timeoutMs) {
    const r = await runToastScript(input, { systemRoot: process.env.SystemRoot || 'C:\\Windows', scriptPath: this.scriptPath, timeoutMs });
    const stderr = r.stderr.trim();
    const ok = r.code === 0 && !r.error && !stderr;
    // 命令（タイトルを含む）は書かない。終了コードと、toast.ps1 の標準エラー（命令の種類と理由だけ）を書く
    this.log(`PowerShell: 終了コード ${r.code}${r.error ? `、起動できませんでした: ${r.error}` : ''}${stderr ? `、標準エラー: ${stderr}` : ''}`);
    if (ok) this.clearWarning('powershell');
    else this.setWarning('powershell', r.error ? `PowerShell を起動できませんでした（${r.error}）。` : `PowerShell でトーストを出せませんでした（終了コード ${r.code}）。`);
    return ok;
  }

  setWarning(kind, reason) {
    this.warning = { kind, reason };
    this.log(`[停止] ${reason}`);
    this.refresh();
  }

  clearWarning(kind) {
    if (this.warning && this.warning.kind === kind) { this.warning = null; this.refresh(); }
  }

  async refresh() {
    if (this.disposed) return;
    this.render(await this.views());
  }

  render(views) {
    if (this.disposed) return;
    if (this.warning) {
      const md = new vscode.MarkdownString(`**dcs 通知が止まっています**\n\n${core.mdEscape(this.warning.reason)}\n\n[ログを開く](command:${LOG_COMMAND})`, true);
      md.isTrusted = { enabledCommands: [LOG_COMMAND] };
      this.status.text = '$(warning) 通知: 停止';
      this.status.tooltip = md;
      this.status.command = LOG_COMMAND;
      this.status.show();
      return;
    }
    const text = core.statusText(views);
    if (!text) { this.status.hide(); return; }
    const md = new vscode.MarkdownString(core.tooltipMarkdown(this.env, views, OPEN_COMMAND), true);
    md.isTrusted = { enabledCommands: [OPEN_COMMAND, LOG_COMMAND] };
    this.status.text = text;
    this.status.tooltip = md;
    this.status.command = 'dcsNotify.pickSession';
    this.status.show();
  }

  // 窓の前面・背面は、落ち着いてから扱う。前面になったら、この窓のトーストをすべて消す。背面になったときは何もしない（トーストを通知センターに戻さない）
  onWindowState() {
    clearTimeout(this.timers.focus);
    this.timers.focus = setTimeout(() => {
      const focused = vscode.window.state.focused;
      if (focused === this.settledFocus) return;
      this.settledFocus = focused;
      if (focused) {
        if (this.queue.hasShown()) this.queue.removeGroup(core.removeGroupLine(this.env));
        if (Date.now() - this.lastFocusScan > FOCUS_SCAN_MIN_MS) { this.lastFocusScan = Date.now(); this.scheduleScan('focus', 0); }
      }
      this.armFallback();
    }, FOCUS_SETTLE_MS);
  }

  // 予備の読み直し: 窓が前面になく、作業中の会話がある間だけ
  armFallback() {
    clearTimeout(this.timers.fallback);
    this.timers.fallback = null;
    if (this.disposed || vscode.window.state.focused) return;
    if ([...this.states.values()].some((s) => s.state === 'running')) {
      this.timers.fallback = setTimeout(() => this.scheduleScan('fallback', 0), FALLBACK_SCAN_MS);
    }
  }

  async openSession(tag) {
    const s = this.states.get(tag);
    if (!s) return false;
    for (const t of vscode.window.terminals) {
      if ((await terminalPid(t)) === s.pid) { t.show(false); return true; }
    }
    return false;
  }

  async pickSession() {
    const views = core.sortSessions(await this.views());
    if (!views.length) { vscode.window.showInformationMessage('この窓には、Claude Code の会話がありません。'); return; }
    const items = views.map((v) => ({ label: `${core.ICON[v.state]} ${core.sessionName(v)}`, description: `${core.LABEL[v.state]}　ターミナル ${v.index || '?'}`, tag: v.tag }));
    const sel = await vscode.window.showQuickPick(items, { placeHolder: `${this.env} の Claude Code の会話（選ぶとそのターミナルへ）` });
    if (sel) await this.openSession(sel.tag);
  }

  // 止める。この窓のトーストを消す（VS Code は deactivate を最大 5 秒待つ）
  async dispose() {
    if (this.disposed) return;
    this.disposed = true;
    for (const t of Object.values(this.timers)) clearTimeout(t);
    this.queue.dispose();
    try { await this.runPowerShell(core.removeGroupLine(this.env), DEACTIVATE_TIMEOUT_MS); } catch { /* VS Code is closing */ }
    try { await core.markInactive(this.memento, ACTIVE_KEY); } catch { /* VS Code is closing */ }
    for (const d of this.disposables) { try { d.dispose(); } catch { /* already disposed */ } }
  }
}

function activate(context) {
  context.subscriptions.push(
    vscode.commands.registerCommand('dcsNotify.pickSession', () => {
      if (notifier) return notifier.pickSession();
      vscode.window.showInformationMessage('この窓は、dev-container-setup の開発環境の窓ではありません。');
      return undefined;
    }),
    vscode.commands.registerCommand(LOG_COMMAND, () => { if (notifier) notifier.out.show(true); }),
    vscode.commands.registerCommand(OPEN_COMMAND, (tag) => { if (notifier && core.TAG_RE.test(String(tag))) notifier.openSession(String(tag)); }),
    vscode.window.registerUriHandler({
      handleUri(uri) {
        const tag = new URLSearchParams(uri.query).get('tag') || '';
        if (notifier && core.TAG_RE.test(tag)) notifier.openSession(tag);
      },
    }),
  );
  // 働く窓の判定。dcs の開発環境の単一フォルダの窓でなければ、何も作らずに戻る
  const folders = vscode.workspace.workspaceFolders || [];
  if (vscode.env.remoteName !== 'dev-container' || vscode.workspace.workspaceFile !== undefined || folders.length !== 1) return;
  const env = core.parseEnvName(folders[0].uri.authority);
  if (!env) return;
  notifier = new Notifier(env, folders[0].uri.authority, folders[0].uri.scheme, path.join(__dirname, '..', 'toast.ps1'), context.workspaceState);
  context.subscriptions.push(vscode.workspace.onDidChangeWorkspaceFolders(() => {
    if (!notifier) return;
    notifier.log('作業フォルダが変わったので、止まります。');
    const n = notifier;
    notifier = null;
    n.dispose();
  }));
  notifier.start();
}

function deactivate() {
  if (!notifier) return undefined;
  const n = notifier;
  notifier = null;
  return n.dispose();
}

module.exports = { activate, deactivate };
