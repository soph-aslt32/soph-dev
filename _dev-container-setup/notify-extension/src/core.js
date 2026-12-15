// 通知の拡張の判断の関数（VS Code の API を使わない部分）。D58。
'use strict';

const ORDER = ['approval', 'question', 'error', 'done', 'running'];
// ステータスバーの並び（左から。利用者の判断。2026-12-15）。ツールチップと選択の画面は ORDER の順
const STATUS_ORDER = ['done', 'approval', 'question', 'running', 'error'];
const LABEL = { approval: '承認待ち', question: '回答待ち', error: 'エラーで停止', done: '完了', running: '作業中' };
const ICON = { approval: '$(shield)', question: '$(question)', error: '$(error)', done: '$(check)', running: '$(loading~spin)' };
const TAG_RE = /^[0-9a-f]{12}$/;
const NAME_RE = /^([0-9a-f]{12})\.(running|approval|question|done|error)\.([1-9][0-9]{0,6})$/;
const ENV_RE = /^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$/;
const HOST_PATH_RE = /^\\\\wsl\.localhost\\dcs-base\\home\\dcs\\envs\\([^\\]+)\\config$/;

// 窓の authority（dev-container+<16 進の JSON>）から、dcs の開発環境の名前を取り出す。dcs の窓でなければ null
function parseEnvName(authority) {
  const m = /^dev-container\+([0-9a-f]+)$/i.exec(String(authority || ''));
  if (!m) return null;
  let info;
  try { info = JSON.parse(Buffer.from(m[1], 'hex').toString('utf8')); } catch { return null; }
  const h = HOST_PATH_RE.exec(info && typeof info.hostPath === 'string' ? info.hostPath : '');
  return h && ENV_RE.test(h[1]) ? h[1] : null;
}

// 状態ファイルの名前（<tag>.<state>.<shellpid>）を読む。規則に合わなければ null
function parseStateName(name) {
  const m = NAME_RE.exec(String(name));
  return m ? { tag: m[1], state: m[2], pid: Number(m[3]) } : null;
}

function isWaiting(state) { return state !== 'running' && ORDER.includes(state); }

// フォルダの名前の一覧から、会話の状態を作る。状態と PID が前と同じなら since を引き継ぐ。
// 同じ tag が 2 つあれば（mv の途中）、前の値があればそれを、無ければ名前の順で先のものを使う
function nextStates(names, prev, now) {
  const found = new Map();
  for (const name of [...names].sort()) {
    const s = parseStateName(name);
    if (!s) continue;
    if (!found.has(s.tag)) found.set(s.tag, []);
    found.get(s.tag).push(s);
  }
  const next = new Map();
  for (const [tag, list] of found) {
    const p = prev.get(tag);
    if (list.length > 1 && p) { next.set(tag, p); continue; }
    const s = list[0];
    next.set(tag, { tag, state: s.state, pid: s.pid, since: p && p.state === s.state && p.pid === s.pid ? p.since : now });
  }
  return next;
}

// 要対応になった（enter）・要対応から抜けた（leave）会話。並びは next の順、そのあとに next に無い prev の順
function diffStates(prev, next) {
  const out = [];
  for (const [tag, s] of next) {
    const p = prev.get(tag);
    if (isWaiting(s.state) && (!p || p.state !== s.state || p.pid !== s.pid)) out.push({ tag, change: 'enter' });
    else if (p && isWaiting(p.state) && s.state === 'running') out.push({ tag, change: 'leave' });
  }
  for (const [tag, p] of prev) if (!next.has(tag) && isWaiting(p.state)) out.push({ tag, change: 'leave' });
  return out;
}

// コンテナから来るタイトルを整える: 制御文字・方向制御・見えない文字・タグ文字を ? にし、コードポイントで 40 までにする
function cleanTitle(text) {
  const out = [];
  for (const ch of String(text || '')) {
    const c = ch.codePointAt(0);
    const bad = c <= 0x1f || (c >= 0x7f && c <= 0x9f) || (c >= 0x200b && c <= 0x200f) || (c >= 0x2028 && c <= 0x202e)
      || (c >= 0x2060 && c <= 0x2069) || c === 0xfeff || (c >= 0xe0000 && c <= 0xe007f) || (c >= 0xd800 && c <= 0xdfff);
    out.push(bad ? '?' : ch);
    if (out.length >= 40) break;
  }
  return out.join('');
}

// アイコンの書き方（$(名前) と $(名前~修飾)。VS Code の iconNameExpression・iconModifierExpression と同じ）の前に \ を付け、
// アイコンにさせない。前にすでに \ があっても付ける（VS Code は \ を 1 つ消すので、\$(gear) は \$(gear) と出る）。
// VS Code 自身の escapeIcons は \ 付きを飛ばすので、それに合わせると \$(gear) の \ が消える（合わせない）
function escapeIcons(text) { return String(text).replace(/\$\([A-Za-z0-9-]+(?:~[A-Za-z]+)?\)/g, '\\$&'); }

// Markdown の記号と実体参照（&lt; など）をエスケープする。VS Code はアイコンを Markdown のあとで置き換えるので、
// ( をエスケープしてもアイコンになる。先に escapeIcons をする（VS Code の MarkdownString.appendText と同じ順）
function mdEscape(text) { return escapeIcons(text).replace(/[\\`*_{}[\]()#+\-.!|<>~&]/g, '\\$&'); }

// 実際のプロセスがあるターミナルだけを、並び順に 1 から数える（pid -> 番号）
function numberTerminals(pids) {
  const m = new Map();
  let n = 0;
  for (const p of pids) if (Number.isInteger(p) && p > 0) m.set(p, ++n);
  return m;
}

function sortSessions(views) {
  return [...views].sort((a, b) => (ORDER.indexOf(a.state) - ORDER.indexOf(b.state)) || (a.since - b.since));
}

function sessionName(view) { return view.title || `ターミナル ${view.index || '?'}`; }

// 選択の画面（ステータスバーを押したとき）の項目の名前。名前の欄はアイコンを描くので、タイトルの $(…) は文字のままにする
function pickLabel(view) { return `${ICON[view.state]} ${escapeIcons(sessionName(view))}`; }

// 窓の中の右下の通知の文。同じタイトル・同じ状態の要対応の会話がほかにあるときだけ、ターミナルの番号を足す。
// VS Code は通知の文の [文字](command:… や https:…) をリンクにするので、タイトルの角かっこを全角にしてリンクにさせない
function messageText(envName, view, views) {
  const name = sessionName(view).replace(/\[/g, '［').replace(/\]/g, '］');
  const base = `${envName}: ${LABEL[view.state]} — ${name}`;
  const overlap = view.title && views.some((v) => v.tag !== view.tag && isWaiting(v.state) && v.state === view.state && v.title === view.title);
  return overlap ? `${base}（ターミナル ${view.index || '?'}）` : base;
}

function statusText(views) {
  if (!views.length) return null;
  const counts = {};
  for (const v of views) counts[v.state] = (counts[v.state] || 0) + 1;
  // 会話がある状態ごとに「アイコン 状態 件数」を並べる。要対応の有無で形を変えない（利用者の判断。2026-12-15）
  return STATUS_ORDER.filter((s) => counts[s]).map((s) => `${ICON[s]} ${LABEL[s]} ${counts[s]}`).join(' ');
}

// VS Code は Markdown を HTML にしてからアイコン（$(…)）を置き換え、marked は ~ が 1 つずつでも取り消し線にする。
// そのため、アイコンの ~（$(loading~spin)）は \~ にする（しないと、作業中が 2 件で 2 行にまたがる取り消し線になる）
function tooltipMarkdown(envName, views, openCommand) {
  const lines = [`**${mdEscape(envName)}** の Claude Code（押すとそのターミナルへ）`];
  for (const v of sortSessions(views)) {
    const args = encodeURIComponent(JSON.stringify([v.tag]));
    lines.push(`${ICON[v.state].replace(/~/g, '\\~')} ${LABEL[v.state]}　[${mdEscape(sessionName(v))}](command:${openCommand}?${args})　ターミナル ${v.index || '?'}`);
  }
  return lines.join('  \n');
}

// 前の拡張が deactivate まで行かずに終わったか（VS Code が落ちたなど）。印を立ててから、前の値を返す。
// true なら、前の窓が出したトーストが残っているかもしれないので、起動したときに 1 回消す
async function markActive(memento, key) {
  const was = memento.get(key) === true;
  await memento.update(key, true);
  return was;
}
async function markInactive(memento, key) { await memento.update(key, false); }

// toast.ps1 の命令（形は toast.ps1 の先頭のコメント）
function showLine(envName, view, uri) {
  const title = view.title ? ' ' + Buffer.from(view.title, 'utf8').toString('base64') : '';
  return `show dcs-${envName} ${view.tag} ${view.state} ${view.index || 0} ${uri}${title}`;
}
function removeLine(envName, tag) { return `remove dcs-${envName} ${tag}`; }
function removeGroupLine(envName) { return `removeGroup dcs-${envName}`; }

module.exports = {
  ORDER, STATUS_ORDER, LABEL, ICON, TAG_RE, parseEnvName, parseStateName, isWaiting, nextStates, diffStates, cleanTitle, mdEscape, escapeIcons,
  numberTerminals, sortSessions, sessionName, pickLabel, messageText, statusText, tooltipMarkdown, showLine, removeLine, removeGroupLine,
  markActive, markInactive,
};
