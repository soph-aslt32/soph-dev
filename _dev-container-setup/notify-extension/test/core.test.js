// src/core.js（通知の拡張の判断の関数）のテスト。node --test で動かす。
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  LABEL, ICON, ORDER, STATUS_ORDER, TAG_RE, parseEnvName, parseStateName, nextStates, diffStates, isWaiting, cleanTitle, mdEscape, escapeIcons,
  numberTerminals, sortSessions, sessionName, messageText, statusText, tooltipMarkdown, pickLabel, showLine, removeLine, removeGroupLine,
  markActive, markInactive,
} = require('../src/core');

const hex = (s) => Buffer.from(s, 'utf8').toString('hex');
const auth = (p) => 'dev-container+' + hex(JSON.stringify({ hostPath: p, localDocker: false }));
const S = (tag, state, pid = 1, since = 0) => ({ tag, state, pid, since });
const V = (tag, state, index, title = '', since = 0) => ({ tag, state, pid: index * 10, since, index, title });

test('the constants have the fixed values', () => {
  assert.deepEqual(ORDER, ['approval', 'question', 'error', 'done', 'running']);
  assert.deepEqual(STATUS_ORDER, ['done', 'approval', 'question', 'running', 'error']);
  assert.deepEqual(LABEL, { approval: '承認待ち', question: '回答待ち', error: 'エラーで停止', done: '完了', running: '作業中' });
  assert.deepEqual(ICON, { approval: '$(shield)', question: '$(question)', error: '$(error)', done: '$(check)', running: '$(loading~spin)' });
  assert.ok(TAG_RE.test('0123456789ab') && !TAG_RE.test('0123456789AB') && !TAG_RE.test('0123456789abc'));
});
test('parseEnvName takes the env name from a dcs window', () => {
  assert.equal(parseEnvName(auth('\\\\wsl.localhost\\dcs-base\\home\\dcs\\envs\\ntest\\config')), 'ntest');
  for (const a of [auth('\\\\wsl.localhost\\Ubuntu\\home\\dcs\\envs\\ntest\\config'), auth('\\\\wsl.localhost\\dcs-base\\home\\dcs\\envs\\Bad\\config'),
    auth('\\\\wsl.localhost\\dcs-base\\home\\dcs\\envs\\ntest\\config\\x'), 'wsl+dcs-base', 'dev-container+zz', 'dev-container+' + hex('not json')]) assert.equal(parseEnvName(a), null);
});
test('parseStateName rejects names outside the rule', () => {
  assert.deepEqual(parseStateName('0123456789ab.done.42'), { tag: '0123456789ab', state: 'done', pid: 42 });
  for (const n of ['0123456789AB.done.42', '0123456789ab.done.12345678', '0123456789ab.done.0', '0123456789ab.Done.42', '0123456789ab.done.42.x', '.tmp-0123456789ab', 'x']) assert.equal(parseStateName(n), null);
});
test('diffStates reports entering and leaving the waiting states', () => {
  const prev = new Map([['a', S('a', 'running')], ['b', S('b', 'approval')], ['c', S('c', 'done')], ['d', S('d', 'question')], ['e', S('e', 'running')]]);
  const next = new Map([['a', S('a', 'approval')], ['b', S('b', 'done')], ['c', S('c', 'running')], ['e', S('e', 'running')]]);
  assert.deepEqual(diffStates(prev, next), [{ tag: 'a', change: 'enter' }, { tag: 'b', change: 'enter' }, { tag: 'c', change: 'leave' }, { tag: 'd', change: 'leave' }]);
});
test('nextStates keeps since while the state stays', () => {
  const prev = new Map([['0123456789ab', S('0123456789ab', 'done', 42, 5)]]);
  assert.equal(nextStates(['0123456789ab.done.42'], prev, 9).get('0123456789ab').since, 5);
  assert.equal(nextStates(['0123456789ab.running.42'], prev, 9).get('0123456789ab').since, 9);
});
test('nextStates keeps the previous value when a tag appears twice (in the middle of a mv)', () => {
  const names = ['0123456789ab.running.42', '0123456789ab.done.42', 'x', '.tmp-0123456789ab'];
  assert.equal(nextStates(names, new Map([['0123456789ab', S('0123456789ab', 'done', 42, 5)]]), 9).get('0123456789ab').state, 'done');
  assert.equal(nextStates(names, new Map(), 9).get('0123456789ab').state, 'done');
  assert.equal(nextStates(names, new Map(), 9).size, 1);
});
test('isWaiting is true for the four waiting states only', () => {
  assert.deepEqual(['approval', 'question', 'error', 'done', 'running'].map(isWaiting), [true, true, true, true, false]);
});
test('cleanTitle counts code points', () => {
  assert.equal(cleanTitle('a' + String.fromCodePoint(0x1b, 0x202e, 0x200b, 0xfeff, 0xe0041) + 'b'), 'a?????b');
  assert.equal(cleanTitle('あ'.repeat(39) + String.fromCodePoint(0x1f600) + 'x'), 'あ'.repeat(39) + String.fromCodePoint(0x1f600));
});
test('mdEscape neutralizes links and HTML in a title', () => {
  const md = tooltipMarkdown('ntest', [V('0123456789ab', 'done', 1, '[x](command:dcsNotify.openSession?["ffffffffffff"])<img src=x>')], 'dcsNotify.openSession');
  assert.equal((md.match(/\]\(command:/g) || []).length, 1);
  assert.ok(md.includes('\\<img src=x\\>'));
  assert.equal(mdEscape('a_b*c'), 'a\\_b\\*c');
});
test('escapeIcons puts a backslash before each icon syntax, even an escaped one', () => {
  assert.equal(escapeIcons(String.raw`$(pwd) と $(loading~spin) と \$(gear) と $(a b) と $x`), String.raw`\$(pwd) と \$(loading~spin) と \\$(gear) と $(a b) と $x`);
});
test('mdEscape keeps icon syntax and entities in a title as text', () => {
  assert.equal(mdEscape('$(pwd)'), String.raw`\\$\(pwd\)`);
  assert.equal(mdEscape('a &lt; b'), String.raw`a \&lt; b`);
});
test('pickLabel shows the state icon and the title as text', () => {
  assert.equal(pickLabel(V('a', 'running', 1, String.raw`$(pwd) と \$(gear)`)), String.raw`$(loading~spin) \$(pwd) と \\$(gear)`);
  assert.equal(pickLabel(V('a', 'done', 3, '')), '$(check) ターミナル 3');
});
test('tooltipMarkdown lists the sessions in order, one line each, with a link to the terminal', () => {
  const md = tooltipMarkdown('ntest', [V('bbbbbbbbbbbb', 'running', 2, 'B'), V('aaaaaaaaaaaa', 'approval', 1, 'A')], 'dcsNotify.openSession');
  const args = encodeURIComponent(JSON.stringify(['aaaaaaaaaaaa']));
  assert.equal(md.split('  \n')[0], '**ntest** の Claude Code（押すとそのターミナルへ）');
  assert.equal(md.split('  \n')[1], `$(shield) 承認待ち　[A](command:dcsNotify.openSession?${args})　ターミナル 1`);
  assert.ok(md.split('  \n')[2].startsWith(String.raw`$(loading\~spin) 作業中　[B]`));
});
test('tooltipMarkdown has no bare ~ for any mix of states (marked turns a single ~ pair into strikethrough)', () => {
  let seqs = [[]];
  for (let n = 1; n <= 4; n++) {
    seqs = seqs.flatMap((s) => ORDER.map((st) => [...s, st]));
    for (const seq of seqs) {
      const views = seq.map((st, i) => V(String(i).padStart(12, 'a'), st, i + 1, `✳ 題${i + 1}`, i));
      const md = tooltipMarkdown('ntest', views, 'dcsNotify.openSession');
      assert.ok(!md.replace(/\\[\s\S]/g, '').includes('~'), seq.join(','));
      const lines = md.split('  \n');
      assert.equal(lines.length, seq.length + 1, seq.join(','));
      sortSessions(views).forEach((v, i) => assert.ok(lines[i + 1].startsWith(ICON[v.state].replace('~', String.raw`\~`) + ' '), seq.join(',')));
    }
  }
});
test('numberTerminals skips terminals without a process', () => assert.deepEqual([...numberTerminals([undefined, 10, -1, 20])], [[10, 1], [20, 2]]));
test('sortSessions orders by state, then by since', () => {
  const sorted = sortSessions([V('r', 'running', 1), V('d2', 'done', 2, '', 9), V('q', 'question', 3), V('d1', 'done', 4, '', 3), V('e', 'error', 5), V('a', 'approval', 6)]);
  assert.deepEqual(sorted.map((v) => v.tag), ['a', 'q', 'e', 'd1', 'd2', 'r']);
});
test('sessionName falls back to the terminal number', () => {
  assert.equal(sessionName(V('a', 'done', 3, '✳ 題')), '✳ 題');
  assert.equal(sessionName(V('a', 'done', 3, '')), 'ターミナル 3');
  assert.equal(sessionName({ ...V('a', 'done', 3, ''), index: 0 }), 'ターミナル ?');
});
test('messageText adds the terminal number only when the same title and state overlap', () => {
  const a = V('a', 'done', 1, '✳ 題'), b = V('b', 'done', 2, '✳ 題'), c = V('c', 'approval', 3, '✳ 題'), d = V('d', 'done', 4, '');
  assert.equal(messageText('ntest', a, [a, c]), 'ntest: 完了 — ✳ 題');
  assert.equal(messageText('ntest', b, [a, b, c]), 'ntest: 完了 — ✳ 題（ターミナル 2）');
  assert.equal(messageText('ntest', d, [d]), 'ntest: 完了 — ターミナル 4');
});
test('messageText breaks link syntax in a title (VS Code turns [x](command:…) in a notification into a link)', () => {
  const v = V('a', 'done', 1, '[詳細](command:workbench.action.quit)');
  assert.equal(messageText('ntest', v, [v]), 'ntest: 完了 — ［詳細］(command:workbench.action.quit)');
});
test('statusText shows the icon, the state and the count of each state: done, approval, question, running, error', () => {
  assert.equal(statusText([V('a', 'done', 1), V('b', 'approval', 2), V('c', 'done', 3), V('d', 'running', 4)]), '$(check) 完了 2 $(shield) 承認待ち 1 $(loading~spin) 作業中 1');
  assert.equal(statusText([V('a', 'done', 1)]), '$(check) 完了 1');
  assert.equal(statusText([V('a', 'running', 1), V('b', 'running', 2)]), '$(loading~spin) 作業中 2');
  assert.equal(statusText([V('a', 'approval', 1), V('b', 'question', 2), V('c', 'error', 3), V('d', 'done', 4), V('e', 'running', 5)]),
    '$(check) 完了 1 $(shield) 承認待ち 1 $(question) 回答待ち 1 $(loading~spin) 作業中 1 $(error) エラーで停止 1');
  assert.equal(statusText([]), null);
});
test('markActive reports that the previous run did not end cleanly (VS Code crashed)', async () => {
  const memento = { values: {}, get(k) { return this.values[k]; }, async update(k, v) { this.values[k] = v; } };
  assert.equal(await markActive(memento, 'k'), false);
  assert.equal(await markActive(memento, 'k'), true);
  await markInactive(memento, 'k');
  assert.equal(await markActive(memento, 'k'), false);
});
test('showLine encodes the title in Base64', () => {
  const uri = 'vscode://dcs-local.dcs-notify/open?tag=0123456789ab&windowId=2';
  assert.equal(showLine('ntest', V('0123456789ab', 'done', 2, '✳ 題'), uri), `show dcs-ntest 0123456789ab done 2 ${uri} ${Buffer.from('✳ 題', 'utf8').toString('base64')}`);
  assert.equal(showLine('ntest', V('0123456789ab', 'done', 2, ''), uri), `show dcs-ntest 0123456789ab done 2 ${uri}`);
  assert.equal(removeLine('ntest', '0123456789ab'), 'remove dcs-ntest 0123456789ab');
  assert.equal(removeGroupLine('ntest'), 'removeGroup dcs-ntest');
});
