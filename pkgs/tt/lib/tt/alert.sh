# shellcheck shell=bash
# Desktop notifications: an agent out of sight that waits on its person (blocked, asking), ran out of usage (limited)
# or is done says so in a notification (notify-send, which mako shows), and a click on it goes to its pane. Not
# `notify`: that one reloads the open pickers.
#
# notify-send waits for the click (-A, which mako's left click invokes), in the background, detached from the hook. A
# pane's notification replaces its earlier one (-r, by the id kept in $alerts_dir) instead of piling up, and goes once
# the pane is seen (mako keeps them until then).

[ -z "${tt_lib_alert:-}" ] || return 0
tt_lib_alert=1

# shellcheck source=common.sh
source "${BASH_SOURCE[0]%/*}/common.sh"

# Each pane's last notification id, a file per pane.
alerts_dir=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/tt-alerts

# last_said <hook json>: what the agent said last, from its Stop hook: last_assistant_message, which recent Claude
# Code and Codex pass; without it, the last text of an assistant entry at the end of Claude Code's transcript. Each
# transcript line is parsed on its own (fromjson?): the last one may still be being written.
last_said() {
    local said path
    said=$(jq -r '.last_assistant_message // ""' <<<"$1" 2>/dev/null) || said=
    if [ -z "$said" ]; then
        path=$(jq -r '.transcript_path // ""' <<<"$1" 2>/dev/null) || path=
        [ -f "$path" ] || return 0
        said=$(tail -n 200 "$path" | jq -Rr 'fromjson? | select(.type == "assistant")
            | [.message.content[]? | select(.type == "text") | .text] | join("\n") | select(. != "") | @json' |
            tail -1 | jq -r . 2>/dev/null) || said=
    fi
    printf '%s' "$said"
}

# asked_for <hook json>: what a blocked agent waits on: the Notification's message, AskUserQuestion's first question,
# or the tool a PermissionRequest is for.
asked_for() {
    jq -r '.message // .tool_input.questions[0].question //
        (if .tool_name then "wants to use \(.tool_name)" else "" end)' <<<"$1" 2>/dev/null || true
}

# plain_line <first|last>: stdin's first or last non-empty line, without the markdown around it (headings, quotes,
# list marks, bold, code), so it reads as a line of text.
plain_line() {
    awk -v which="$1" '{ t = $0; gsub(/[[:space:]]/, "", t) } t != "" { l = $0; if (which == "first") exit } END {
        sub(/^[[:space:]#>*-]+/, "", l); gsub(/\*\*|__|`/, "", l); sub(/[[:space:]]+$/, "", l); print l }'
}

# asks <text>: whether the text ends on a question: its last non-empty line ends in ?, after any markdown or closing
# bracket or quote. A heuristic: a turn that ends "…, should I go ahead?" waits on its person, though not in a
# prompt the agent knows of.
asks() {
    local last closing='[][:space:]*_`)"'\''>]$'
    last=$(printf '%s\n' "$1" | awk '{ t = $0; gsub(/[[:space:]]/, "", t) } t != "" { l = $0 } END { print l }')
    while [[ $last =~ $closing ]]; do last=${last%?}; done
    [[ $last == *\? ]]
}

# alert <state> <said>: the notification that the agent in $TMUX_PANE is in the state (blocked, limited, asking or
# done): its session and task (or window), and a line of what it said: the question it ends on when it asks, else the
# first. Waiting on its person, or out of usage, is critical, done normal. Silent without notify-send. In the
# background, so the hook doesn't wait on it.
alert() {
    command -v notify-send >/dev/null || return 0
    local state=$1 said=$2 sname where label line urgency=normal f id=
    IFS=$us read -r sname where < <(tmux display -p -t "$TMUX_PANE" \
        "#{session_name}$us#{?#{@task},#{@task},#{?#{==:#{@role},orchestrator},orch,#{window_name}}}")
    case $state in
    blocked) label='⚠ waiting on you' urgency=critical ;;
    limited) label='⊘ out of usage' urgency=critical ;;
    asking) label='? asks you' urgency=critical ;;
    *) label='✓ done' ;;
    esac
    if [ "$state" = asking ]; then line=$(plain_line last <<<"$said"); else line=$(plain_line first <<<"$said"); fi
    [ -n "$line" ] || line=$label
    mkdir -p "$alerts_dir"
    f=$alerts_dir/${TMUX_PANE#%}
    read -r id 2>/dev/null <"$f" || id=
    # Its own session (setsid): the agent may end the hook's process group, and the click comes much later.
    # notify-send writes the id on fd 3 at once, and prints the action clicked, if any, once the notification closes.
    # shellcheck disable=SC2154,SC2016 # src is the absolute path set by tt; the inner bash expands the rest.
    setsid -f bash -c '
        action=$(notify-send --id-fd=3 -a tt -u "$1" ${2:+-r "$2"} -A default=Go "$3" "$4" 3>"$5") || exit 0
        [ "$action" != default ] || exec "$6" _goto "$7"' \
        _ "$urgency" "$id" "$sname: $where — $label" "${line:0:200}" "$f" "$src" "$TMUX_PANE" \
        </dev/null >/dev/null 2>&1
}

# unalert <pane>: the pane's notification goes, once someone looks at the pane.
unalert() {
    local f=$alerts_dir/${1#%} id
    read -r id 2>/dev/null <"$f" || return 0
    rm -f "$f"
    makoctl dismiss -n "$id" >/dev/null 2>&1 || true
}

# goto <pane>: a notification's click: the client used last shows the pane, and its terminal comes forward. A
# client that was the ui's no longer is.
goto() {
    local client pid
    IFS=$tab read -r client pid < <(tmux list-clients -F "#{client_activity}$tab#{client_name}$tab#{client_pid}" |
        sort -rn | head -1 | cut -f2-)
    [ -n "$client" ] || return 0
    [ "$client" != "$(tmux show -qv -t "=$ui_session:" @tt_ui_client 2>/dev/null)" ] ||
        tmux set -u -t "=$ui_session:" @tt_ui_client
    tmux switch-client -c "$client" -t "$1" \; select-window -t "$1" \; select-pane -t "$1"
    focus_terminal "$pid"
}

# focus_terminal <pid>: sway focuses the window of the terminal the tmux client with that pid runs in, on whatever
# workspace it is: the nearest of the client's ancestors that is a window of sway's (foot, or the shell in it).
focus_terminal() {
    local pid=$1 wins
    command -v swaymsg >/dev/null || return 0
    wins=" $(swaymsg -t get_tree 2>/dev/null | jq -r '[.. | objects | .pid? // empty] | map(tostring) | join(" ")') "
    while [ "${pid:-0}" -gt 1 ]; do
        if [[ $wins == *" $pid "* ]]; then
            swaymsg "[pid=$pid] focus" >/dev/null 2>&1 || true
            return 0
        fi
        pid=$(ps -o ppid= -p "$pid" | tr -d ' ') || pid=
    done
}
