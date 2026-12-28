# shellcheck shell=bash
# The tmux backend: everything that talks to tmux about projects and tasks. Another multiplexer would replace these.

[ -z "${tt_lib_mux:-}" ] || return 0
tt_lib_mux=1

# shellcheck source=common.sh
source "${BASH_SOURCE[0]%/*}/common.sh"

# mux_project <root>: the project session of a repo (its main checkout), by tag; none when no server is running.
mux_project() {
    tmux list-sessions -F "#{session_id}$tab#{@repo}" 2>/dev/null |
        awk -F'\t' -v r="$1" '$2 == r { print $1; exit }' || true
}

# mux_reachable: returns when tmux answers, or has no server (nothing to find, not an error); otherwise prints
# tmux's error and exits 3. The lookups hide tmux's errors, so a server they can't reach (Claude Code's sandbox
# denies the socket) would look like one with nothing on it.
mux_reachable() {
    local err
    err=$(tmux list-sessions 2>&1 >/dev/null) && return 0
    case $err in
    *"no server running"* | *"(No such file or directory)"* | *"(Connection refused)"*) return 0 ;;
    esac
    echo "tt: can't reach tmux: $err" >&2
    exit 3
}

# mux_session_name <root>: a free session name for a repo. tmux names can't hold . or :, and must be unique.
mux_session_name() {
    local base=${1##*/} name n=1
    name=${base//[.:]/_}
    while tmux has-session -t "=$name" 2>/dev/null; do
        n=$((n + 1))
        name=$base-$n
        name=${name//[.:]/_}
    done
    echo "$name"
}

# mux_new_session <args...>: tmux new-session, run from $HOME. A server it starts keeps that directory, and once the
# directory is deleted every new pane starts in it, whatever -c says.
mux_new_session() { (cd ~ && tmux new-session "$@"); }

# mux_create_project <root>: a repo's project session with its orchestrator window; prints the orchestrator's pane.
mux_create_project() {
    local root=$1 out s w p
    out=$(mux_new_session -d -P -F "#{session_id}$us#{window_id}$us#{pane_id}" \
        -s "$(mux_session_name "$root")" -n orch -c "$root")
    IFS=$us read -r s w p <<<"$out"
    tmux set -t "$s" @kind agent \; set -t "$s" @repo "$root" \; set -w -t "$w" @role orchestrator \; \
        set -w -t "$w" @orch_id "$(mux_orch_id)"
    echo "$p"
}

# mux_orch_id: a new orchestrator's id (@orch_id on its window), which its tasks name in @orch. Not its pane: that
# changes when tt up brings it back, the id is saved with it.
mux_orch_id() { od -An -N6 -tx1 /dev/urandom | tr -d ' \n'; }

# mux_orchs <session>: its orchestrator windows, in window order.
mux_orchs() {
    tmux list-windows -t "$1" -F "#{window_id}$tab#{@role}" | awk -F'\t' '$2 == "orchestrator" { print $1 }'
}

# mux_create_orch <session> <root>: another orchestrator window, after the last one (-a), so they stay together
# before the tasks; prints its pane.
mux_create_orch() {
    local s=$1 root=$2 out w p
    out=$(tmux new-window -d -a -P -F "#{window_id}$us#{pane_id}" -t "$(mux_orchs "$s" | tail -1)" -n orch -c "$root")
    IFS=$us read -r w p <<<"$out"
    tmux set -w -t "$w" @role orchestrator \; set -w -t "$w" @orch_id "$(mux_orch_id)"
    echo "$p"
}

# mux_create_task <session> <path> <branch>: a task window in a project session; prints its pane.
mux_create_task() {
    local s=$1 path=$2 branch=$3 out w p
    out=$(tmux new-window -d -P -F "#{window_id}$us#{pane_id}" -t "$s:" -n "$branch" -c "$path") || return
    IFS=$us read -r w p <<<"$out"
    tmux set -w -t "$w" @task "$branch" \; set -w -t "$w" @task_path "$path"
    echo "$p"
}

# mux_run <pane> <command>: starts an agent at the shell prompt. It gets fresh role context even on resume.
mux_run() {
    tmux set -pu -t "$1" @tt_role_session \; send-keys -t "$1" -l "$2" \; send-keys -t "$1" Enter
}

# mux_undim: the lines of capture-pane -e without their dim runs (from SGR 2 to a reset, SGR 0 or 22, or the line's
# end) and without the escapes left: the text as typed.
mux_undim() {
    sed -E 's/\x1b\[(0|22)?m/\x01/g; s/\x1b\[2m[^\x01]*//g; s/\x1b\[[0-9;:?]*[A-Za-z]//g; s/\x01//g'
}

# Claude Code's composer, empty, once mux_undim has dropped its dim text: its marker, then nothing. Its placeholder
# (Try "...") and its suggested next prompt are dim, what its person types isn't; as plain text they look alike.
claude_empty='^❯[[:space:] ]*$'

# mux_send <pane> <text>: pastes the text into the pane's program and submits it. Bracketed paste (-p) keeps
# newlines from submitting early; Enter goes separately, after the TUI has taken the paste in. A working agent queues
# it and submits it later.
mux_send() {
    printf %s "$2" | tmux load-buffer -b tt-send -
    tmux paste-buffer -p -d -b tt-send -t "$1"
    sleep 0.3
    tmux send-keys -t "$1" Enter
}

# mux_draft <pane> <agent>: whether Claude Code's composer holds a draft (its person typing): the screen's last line
# starting with its marker has text on it that isn't dim (claude_empty). A paste would join the draft and submit it.
# Codex shows varying placeholders, as text alone: it's never known to have one.
mux_draft() {
    local paste line
    [ "$2" = claude ] || return 1
    paste=$(tmux display -p -t "$1" '#{bracket_paste_flag}') && [ "$paste" = 1 ] || return 1
    line=$(tmux capture-pane -p -e -J -t "$1" | mux_undim | grep '^❯' | tail -1) || return 1
    [[ ! $line =~ $claude_empty ]]
}

# mux_input_row <pane> <agent>: the row containing the cursor in the agent's bracketed-paste TUI; Claude's without
# its dim text (claude_empty).
mux_input_row() {
    local cmd paste row
    read -r cmd paste row < <(tmux display -p -t "$1" '#{pane_current_command} #{bracket_paste_flag} #{cursor_y}') &&
        [ "$cmd" = "$2" ] && [ "$paste" = 1 ] || return 1
    if [ "$2" = claude ]; then
        tmux capture-pane -p -e -t "$1" -S "$row" -E "$row" | mux_undim
    else
        tmux capture-pane -p -t "$1" -S "$row" -E "$row"
    fi
}

# mux_first_prompt <pane> <agent> <file>: wait for an empty composer, including when a trust dialog comes first.
# Paste once, give the TUI time to process it, then submit it (mux_submit_paste).
mux_first_prompt() {
    local pane=$1 agent=$2 file=$3 row i ready buffer=${3##*/}
    case $agent in
    claude) ready=$claude_empty ;;
    codex) ready='^› Ask Codex to do anything[[:space:]]*$' ;;
    esac
    local live_input="#{&&:#{==:#{pane_current_command},$agent},#{bracket_paste_flag}}"
    for ((i = 0; i < 120; i++)); do
        row=$(mux_input_row "$pane" "$agent") && [[ $row =~ $ready ]] && break
        tmux has-session -t "$pane" || return 1
        sleep 0.5
    done
    ((i < 120)) || return 1

    tmux load-buffer -b "$buffer" "$file" || return 1
    tmux if-shell -F -t "$pane" "$live_input" \
        "paste-buffer -r -p -d -b $buffer -t $pane" "delete-buffer -b $buffer" || return 1
    sleep 1
    row=$(mux_input_row "$pane" "$agent") && [[ ! $row =~ $ready ]] || return 1
    mux_shows_paste "$pane" "$agent" "$file" || return 1
    mux_submit_paste "$pane" "$agent" "$file" 30
}

# mux_shows_paste <pane> <agent> <file>: whether the agent's composer holds the file pasted: the text after the
# screen's last composer marker starts with Claude's [Pasted…] placeholder, or with the file's first line.
mux_shows_paste() {
    local marker screen draft first
    case $2 in
    claude) marker=❯ ;;
    codex) marker=› ;;
    *) return 1 ;;
    esac
    first=$(head -c 64 "$3") && [ -n "$first" ] || return 1
    first=${first%%$'\n'*}
    screen=$(tmux capture-pane -J -p -t "$1") || return 1
    draft=$'\n'$screen
    [[ $draft == *$'\n'"$marker"* ]] || return 1
    draft=${draft##*$'\n'"$marker"}
    draft=${draft#?} # The space (nonbreaking in Claude) after the composer marker.
    [[ $draft == '[Pasted'* || $draft == "$first"* ]]
}

# mux_submit_paste <pane> <agent> <file> <seconds>: submits the file pasted in the agent's composer with Enter, and
# waits that long for its hook to confirm a prompt taken. Every 3 seconds, while the composer still holds the paste,
# Enter again: a TUI still taking a long paste in, under load, drops the Enter.
mux_submit_paste() {
    local pane=$1 agent=$2 file=$3 i row
    local live_input="#{&&:#{==:#{pane_current_command},$agent},#{bracket_paste_flag}}"
    tmux if-shell -F -t "$pane" "$live_input" "send-keys -t $pane Enter" || return 1
    for ((i = 1; i <= $4; i++)); do
        sleep 1
        row=$(tmux display -p -t "$pane" '#{@agent}:#{@agent_state}') || return 1
        case $row in
        "$agent":working | "$agent":done | "$agent":asking | "$agent":blocked | "$agent":limited) return 0 ;;
        esac
        if ((i % 3 == 0)) && mux_shows_paste "$pane" "$agent" "$file"; then
            tmux if-shell -F -t "$pane" "$live_input" "send-keys -t $pane Enter" || return 1
        fi
    done
    return 1
}

# mux_pending_handoff <pane> <agent>: the pane's hand-off file (@tt_handoff), while its agent's composer still holds
# it pasted, unsubmitted.
mux_pending_handoff() {
    local file
    file=$(tmux show -pqv -t "$1" @tt_handoff) && [ -f "$file" ] || return 1
    mux_shows_paste "$1" "$2" "$file" || return 1
    printf '%s\n' "$file"
}

# mux_handoff_taken <pane> <file>: the agent took its hand-off: the file and the tag go.
mux_handoff_taken() {
    rm -f "$2"
    tmux set -pu -t "$1" @tt_handoff
}

# mux_handoff <pane> <agent> <prompt>: gives a just-started agent its first prompt by pasting it in, in the background,
# instead of on its command line: Claude Code and Codex name a conversation (and so the terminal title,
# #{pane_title}) only from a prompt typed in. The prompt stays in a file, tagged on the pane, until the agent takes it.
mux_handoff() {
    local file command
    file=$(mktemp "${TMPDIR:-/tmp}/tt-handoff.XXXXXX")
    printf %s "$3" >"$file"
    tmux set -p -t "$1" @tt_handoff "$file"
    # A tool runner can reap the caller's children when tt exits. Let the tmux server own the delivery job.
    # shellcheck disable=SC2154 # src is the absolute path set by tt.
    printf -v command 'exec %q _handoff %q %q %q' "$src" "$1" "$2" "$file"
    tmux run-shell -b -t "$1" "$command"
}

# mux_deliver_handoff <pane> <agent> <file>: the background job started by tmux.
mux_deliver_handoff() {
    if mux_first_prompt "$1" "$2" "$3"; then
        mux_handoff_taken "$1" "$3"
    else
        tmux display-message -t "$1" "tt: delivery to $1 unconfirmed. Hand-off saved in $3"
    fi
}

# mux_tasks: every task window: window, path, agent state, repo, conversation title.
mux_tasks() {
    tmux list-windows -a -F "$(formats '#{window_id}' '#{@task_path}' "$live_state" '#{@repo}' "$title")" 2>/dev/null |
        awk -F'\t' '$2 != ""'
}

# mux_task_paths: the path of every task window.
mux_task_paths() { mux_tasks | cut -f2; }

# mux_panes: every pane in a project session: pane, agent state, agent, cwd, window role, task.
mux_panes() {
    local format
    format=$(formats '#{@kind}' '#{pane_id}' "$live_state" "#{?$live,#{@agent},}" '#{pane_current_path}' \
        '#{@role}' '#{@task}')
    tmux list-panes -a -F "$format" 2>/dev/null | awk -F'\t' '$1 == "agent"' | cut -f2-
}

# mux_focus <target>: shows a session, window or pane: switches the client inside tmux, attaches outside it.
mux_focus() {
    if [ -n "${TMUX:-}" ]; then
        tmux switch-client -t "$1" \; select-window -t "$1" \; select-pane -t "$1"
    else
        exec tmux attach -t "$1"
    fi
}

# mux_focus_new <pane>: shows a pane tt just opened, when a person started it from a terminal; an agent's hand-off
# stays in the background.
mux_focus_new() {
    if [ -t 0 ] && [ -n "${TMUX:-}" ]; then mux_focus "$1"; fi
}
