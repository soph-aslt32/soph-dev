#!/usr/bin/env bash
# dcs-notify-hook（承認待ち・完了の状態ファイルを置くフック）のテスト。dcs-image のコンテナの中で、dev として bash -s で動かす
# （tests\TestHelpers.ps1 の Invoke-ImageTest）。最後に PASS を表示する。
# 偽の claude（argv[0] が claude のプロセス）からフックを呼ぶ。偽の claude の親はこのテストの bash なので、shellpid は $$ になる。
set -Eeuo pipefail
trap 'echo "FAILED at line $LINENO" >&2' ERR
H=/usr/local/share/dcs/dcs-notify-hook.sh; P=/dev/shm/dcs-notify; D=$P/state; R=$P/run
cat > /tmp/fake-claude <<'EOF'
printf '%s' "$2" | bash /usr/local/share/dcs/dcs-notify-hook.sh "$1"
EOF
# 偽の claude からイベントを 1 つ送る。標準出力は /tmp/out、終了コードは $rc。どちらも空と 0 でなければ失敗
fire() { rc=0; bash -c 'exec -a claude bash /tmp/fake-claude "$@"' _ "$1" "$2" < /dev/null > /tmp/out 2> /tmp/err || rc=$?; [[ $rc == 0 && ! -s /tmp/out ]]; }
names() { ls -A "$D" 2> /dev/null | sort | tr '\n' ' '; }
sid=11111111-2222-3333-4444-555555555555; tag=$(printf '%s' "$sid" | sha256sum | cut -c1-12)
# イベントの JSON。2 つ目の引数（JSON のオブジェクト）を足す
ev() { jq -cn --arg s "$sid" --arg e "$1" --argjson x "${2:-null}" '{session_id: $s, hook_event_name: $e} + ($x // {})'; }

fire UserPromptSubmit "$(ev UserPromptSubmit '{"prompt": "SECRET ../x"}')"
[[ $(names) == "$tag.running.$$ " ]]                                                  # 1. 作業中。名前は規則どおり
[[ $(names) != *SECRET* ]]                                                             #    プロンプトは名前に入らない
i=$(stat -c %i "$D/$tag.running.$$"); fire UserPromptSubmit "$(ev UserPromptSubmit)"
[[ $(stat -c %i "$D/$tag.running.$$") == "$i" ]]                                       # 2. 同じ状態なら書き直さない
fire PermissionRequest "$(ev PermissionRequest '{"tool_name": "Bash", "tool_input": {"command": "rm a"}}')"
fire PermissionRequest "$(ev PermissionRequest '{"tool_name": "Bash", "tool_input": {"command": "rm b"}}')"
[[ $(names) == "$tag.approval.$$ " ]]                                                  # 3. 承認待ち
fire PostToolUse "$(ev PostToolUse '{"tool_name": "Read", "tool_input": {"file_path": "/x"}}')"
fire PostToolUse "$(ev PostToolUse '{"tool_name": "Bash", "tool_input": {"command": "rm a"}}')"
[[ $(names) == "$tag.approval.$$ " ]]                                                  # 4. 関係の無いものと 1 つ目では戻らない
fire PostToolUseFailure "$(ev PostToolUseFailure '{"tool_name": "Bash", "tool_input": {"command": "rm b"}}')"
[[ $(names) == "$tag.running.$$ " ]]                                                   # 5. 待ちが無くなったら作業中
fire PermissionRequest "$(ev PermissionRequest '{"tool_name": "Edit", "tool_input": {"file_path": "/w/a.py", "old_string": "x", "new_string": "y"}}')"
[[ $(names) == "$tag.approval.$$ " ]]
fire PostToolUse "$(ev PostToolUse '{"tool_name": "Edit", "tool_input": {"file_path": "/w/a.py", "old_string": "x", "new_string": "y2"}}')"
[[ $(names) == "$tag.running.$$ " ]]                                                   # 5b. ファイルのツールは、パスで照らす（差分の画面で直して承認しても戻る）
fire PreToolUse "$(ev PreToolUse '{"tool_name": "AskUserQuestion", "tool_input": {"questions": [1]}}')"
fire PermissionRequest "$(ev PermissionRequest '{"tool_name": "AskUserQuestion", "tool_input": {"questions": [1]}}')"
[[ $(names) == "$tag.question.$$ " ]]                                                  # 6. 回答待ち（承認待ちにしない）
fire PostToolUse "$(ev PostToolUse '{"tool_name": "AskUserQuestion", "tool_input": {"questions": [1], "answers": {"a": 1}}}')"
[[ $(names) == "$tag.running.$$ " ]]                                                   # 7. 答えが足されても戻る（名前で照らす。VERIFY.md の V21）
fire PreToolUse "$(ev PreToolUse '{"tool_name": "ExitPlanMode", "tool_input": {"plan": "p"}}')"
[[ $(names) == "$tag.approval.$$ " ]]                                                  # 8. 計画の承認は承認待ち
fire Stop "$(ev Stop '{"background_tasks": [{"type": "shell", "status": "running"}]}')"
[[ $(names) == "$tag.done.$$ " ]]                                                      # 9. shell だけなら完了（待ち行列も空）
fire Stop "$(ev Stop '{"background_tasks": [{"type": "subagent", "status": "running"}]}')"
[[ $(names) == "$tag.running.$$ " ]]                                                   # 10. サブエージェントが動いていれば作業中（type は V21 の値）
fire StopFailure "$(ev StopFailure)"; [[ $(names) == "$tag.error.$$ " ]]               # 11. エラー
fire UserPromptSubmit '{"session_id":"../x","hook_event_name":"UserPromptSubmit"}'
fire UserPromptSubmit '{"hook_event_name":"UserPromptSubmit","unknown":1}'
fire UserPromptSubmit 'not json'; fire NoSuchEvent "$(ev NoSuchEvent)"
[[ $(names) == "$tag.error.$$ " ]]                                                     # 12. 不正な入力では何も書かない（終了コード 0・出力なし）
printf '%s' "$(ev UserPromptSubmit)" | bash "$H" UserPromptSubmit
[[ $(names) == "$tag.error.$$ " ]]                                                     # 13. claude の外から呼んでも何も書かない
: > "$D/cccccccccccc.done.9999999"
fire SessionStart "$(ev SessionStart '{"source": "startup"}')"
[[ $(names) == "$tag.error.$$ " ]]                                                     # 14. 持ち主の Claude のいないものを片付ける
: > "$D/dddddddddddd.done.$$"
fire UserPromptSubmit "$(ev UserPromptSubmit)"
[[ $(names) == "$tag.running.$$ " ]]                                                   # 14b. 同じターミナルの古い会話のファイルは、書くときに消す
: > "$D/cccccccccccc.done.9999998"
fire SessionStart "$(ev SessionStart '{"source": "resume"}')"
[[ $(names) == "$tag.running.$$ " ]]                                                   # 14c. --resume でも片付ける
fire SessionEnd "$(ev SessionEnd '{"reason": "other"}')"
[[ -z $(names) && ! -e $R/$tag.queue ]]                                                # 15. 終わったら消す
[[ $(stat -c %a "$P") == 700 && $(stat -c %a "$D") == 700 && $(stat -c %a "$R") == 700 ]]  # 16. フォルダは 700（/dev/shm はコンテナを止めると消える）
rm -rf -- "$P"
fire PostToolUse "$(ev PostToolUse '{"tool_name": "Bash", "tool_input": {"command": "ls"}}')"
fire PostToolUseFailure "$(ev PostToolUseFailure '{"tool_name": "Edit", "tool_input": {"file_path": "/w/a.py"}}')"
[[ ! -e $P ]]                                                                          # 17. 待ち行列が無ければ、ツールが終わったイベントは準備をせずに終わる（フォルダもロックも作らない）
echo PASS
