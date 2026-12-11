#!/usr/bin/env bash
# =============================================================================
# dcs-notify-hook — Claude Code の会話の状態を、名前だけの空のファイルで知らせるフック（D58。DEV.md の 1.8）
#
# イメージの中の /usr/local/share/dcs/dcs-notify-hook.sh（root 所有）。~/.claude/settings.json の hooks から
#   bash /usr/local/share/dcs/dcs-notify-hook.sh <イベント名> > /dev/null 2>&1; exit 0
# の形で呼ばれる。標準入力は、フックの入力の JSON。
#   - /dev/shm/dcs-notify/state/<tag>.<state>.<shellpid> を置く（中身は空）。Windows 側の VS Code 拡張が、名前だけを読む。
#     /dev/shm はコンテナごとのメモリ上のフォルダで、コンテナを止めると消える（止まった会話のファイルを残さない。VERIFY.md の V23）。
#     tag は session_id の SHA-256 の先頭 12 桁。state は running・approval・question・done・error。
#     shellpid は、この会話を動かしているターミナルのシェル（claude のプロセスの親）の PID。
#   - 承認待ち・回答待ちのツール呼び出しは、見張るフォルダの外の /dev/shm/dcs-notify/run/<tag>.queue に「<種類> <照らし合わせの値>」で持つ。
#     AskUserQuestion・ExitPlanMode は、ツールが終わったときに tool_input が変わるので、名前で照らし合わせる（VERIFY.md の V21）。
#     ファイルのツール（Edit・MultiEdit・Write・NotebookEdit）は、差分の画面で直して承認できるので、ファイルのパスで照らし合わせる。
#   - どの入力でも、標準出力に何も出さず、終了コード 0 で終わる（Claude の判断に届かないように）。
#     会話の中身（プロンプトなど）は、ファイルの名前にも中身にも書かない。
# =============================================================================
set -Eeuo pipefail

readonly BASE_DIR=/dev/shm/dcs-notify
readonly STATE_DIR=$BASE_DIR/state
readonly RUN_DIR=$BASE_DIR/run
readonly NAME_RE='^[0-9a-f]{12}\.(running|approval|question|done|error)\.[1-9][0-9]{0,6}$'
tmp=''
# 途中で失敗しても、終了コードは 0 にし、作りかけの一時ファイルを残さない
trap '[[ -z $tmp ]] || rm -f -- "$tmp"; exit 0' EXIT
exec > /dev/null

event=${1:-}
case $event in
    UserPromptSubmit | PermissionRequest | PreToolUse | PostToolUse | PostToolUseFailure | Stop | StopFailure | SessionStart | SessionEnd) ;;
    *) exit 0 ;;
esac
input=$(cat)
field() { jq -r "$1" <<<"$input" 2> /dev/null; }

sid=$(field '.session_id // empty | strings')
[[ $sid =~ ^[A-Za-z0-9-]{1,64}$ ]] || exit 0
tag=$(printf '%s' "$sid" | sha256sum | cut -c1-12)
queue=$RUN_DIR/$tag.queue
# ツールが終わったイベント（ツールを使うたびに来る）は、この会話の待ち行列が空なら、承認待ちから戻るものが無い。
# 行が足されるのは、まだ動いていないツールの承認の画面が出たときだけなので、準備（フォルダ・ロック・シェルの探索）を省いてすぐ終わる
if [[ ($event == PostToolUse || $event == PostToolUseFailure) && ! -s $queue ]]; then exit 0; fi

mkdir -p -m 700 -- "$BASE_DIR"
mkdir -p -m 700 -- "$STATE_DIR" "$RUN_DIR"
for d in "$BASE_DIR" "$STATE_DIR" "$RUN_DIR"; do
    [[ -d $d && ! -L $d && -O $d ]] || exit 0
    chmod 700 -- "$d"
done
exec 9> "$RUN_DIR/$tag.lock"
flock -w 2 9 || exit 0

# この会話のターミナルのシェル: 親へたどって、argv[0] の最後の部分が claude のプロセスを探し、その親の PID
find_shell_pid() {
    local pid=$$ ppid st argv0 i
    for ((i = 0; i < 16; i++)); do
        argv0=''
        IFS= read -r -d '' argv0 < "/proc/$pid/cmdline" || true
        st=$(< "/proc/$pid/stat") || return 1
        st=${st##*) }
        read -r _ ppid _ <<<"$st"
        if [[ ${argv0##*/} == claude ]]; then printf '%s\n' "$ppid"; return 0; fi
        [[ $ppid =~ ^[0-9]+$ ]] && ((ppid > 1)) || return 1
        pid=$ppid
    done
    return 1
}

# 持ち主の Claude（その shellpid を親に持つ claude のプロセス）がいない状態ファイルを、待ち行列とともに消す
remove_stale() {
    local parents=' ' p argv0 st pp f name
    for p in /proc/[0-9]*; do
        argv0=''
        IFS= read -r -d '' argv0 < "$p/cmdline" || true
        [[ ${argv0##*/} == claude ]] || continue
        st=$(< "$p/stat") || continue
        st=${st##*) }
        read -r _ pp _ <<<"$st"
        parents+="$pp "
    done
    for f in "$STATE_DIR"/*; do
        name=${f##*/}
        [[ $name =~ $NAME_RE ]] || continue
        [[ $parents == *" ${name##*.} "* ]] && continue
        rm -f -- "$f" "$RUN_DIR/${name%%.*}.queue"
    done
}

# 待ち行列から、今の状態を決める
queue_state() {
    if grep -q '^question ' "$queue" 2> /dev/null; then echo question
    elif grep -q '^approval ' "$queue" 2> /dev/null; then echo approval
    else echo running; fi
}

# 状態ファイルを置き換える（同じなら何もしない）。規則に合わない一時的な名前で作ってから mv する。
# 同じターミナル（shellpid）の、ほかの会話のファイルは消す（1 つのターミナルで動く claude は 1 つだけ。落ちた会話の残り）
write_state() {
    local new=$tag.$1.$shell f name current=''
    for f in "$STATE_DIR/$tag".*; do [[ -e $f ]] && current=${f##*/}; done
    if [[ $current == "$new" ]]; then return 0; fi
    tmp=$STATE_DIR/.tmp-$tag
    : > "$tmp"
    mv -f -- "$tmp" "$STATE_DIR/$new"
    tmp=''
    for f in "$STATE_DIR/$tag".*; do [[ ${f##*/} == "$new" ]] || rm -f -- "$f"; done
    for f in "$STATE_DIR"/*."$shell"; do
        name=${f##*/}
        [[ $name =~ $NAME_RE && ${name%%.*} != "$tag" ]] || continue
        rm -f -- "$f" "$RUN_DIR/${name%%.*}.queue"
    done
}

case $event in
    SessionEnd)
        rm -f -- "$STATE_DIR/$tag".* "$queue"
        exit 0 ;;
    SessionStart)
        case $(field '.source // empty | strings') in startup | clear | resume) remove_stale ;; esac
        exit 0 ;;
esac

shell=$(find_shell_pid) || exit 0
[[ $shell =~ ^[1-9][0-9]{0,6}$ ]] || exit 0

tool=''
if [[ $event == PermissionRequest || $event == PreToolUse || $event == PostToolUse || $event == PostToolUseFailure ]]; then
    tool=$(field '.tool_name // empty | strings')
    [[ $tool =~ ^[A-Za-z0-9_.:-]{1,128}$ ]] || exit 0
    case $tool in
        AskUserQuestion | ExitPlanMode) match=name:$tool ;;
        Edit | MultiEdit | Write | NotebookEdit)
            path=$(field '.tool_input.file_path // .tool_input.notebook_path // empty | strings')
            if [[ -n $path ]]; then match=path:$tool:$(printf '%s' "$path" | sha256sum | cut -d' ' -f1)
            else match=key:$(jq -cS '[.tool_name, .tool_input]' <<<"$input" | sha256sum | cut -d' ' -f1); fi ;;
        *) match=key:$(jq -cS '[.tool_name, .tool_input]' <<<"$input" | sha256sum | cut -d' ' -f1) ;;
    esac
    if [[ $tool == AskUserQuestion ]]; then kind=question; else kind=approval; fi
fi

case $event in
    UserPromptSubmit)
        rm -f -- "$queue"
        write_state running ;;
    PermissionRequest | PreToolUse)
        if [[ $event == PreToolUse && $tool != AskUserQuestion && $tool != ExitPlanMode ]]; then exit 0; fi
        grep -qxF -- "$kind $match" "$queue" 2> /dev/null || printf '%s %s\n' "$kind" "$match" >> "$queue"
        write_state "$(queue_state)" ;;
    PostToolUse | PostToolUseFailure)
        awk -v m="$match" '$2 == m { found = 1 } END { exit !found }' "$queue" 2> /dev/null || exit 0
        awk -v m="$match" '!done && $2 == m { done = 1; next } { print }' "$queue" > "$queue.new"
        mv -f -- "$queue.new" "$queue"
        write_state "$(queue_state)" ;;
    Stop)
        rm -f -- "$queue"
        busy=$(field '[.background_tasks[]? | objects | select(.status == "running" and .type != "shell" and .type != "monitor")] | length')
        if [[ $busy =~ ^[1-9][0-9]*$ ]]; then write_state running; else write_state done; fi ;;
    StopFailure)
        rm -f -- "$queue"
        write_state error ;;
esac
exit 0
