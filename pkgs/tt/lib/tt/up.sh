# shellcheck shell=bash
# tt up: reopens every agent pane recorded in $open, each resuming its own conversation, then every worktree still
# without a window: one goes only when it's archived. save keeps that record.

[ -z "${tt_lib_up:-}" ] || return 0
tt_lib_up=1

# shellcheck source=project.sh
source "${BASH_SOURCE[0]%/*}/project.sh"
# shellcheck source=takeover.sh
source "${BASH_SOURCE[0]%/*}/takeover.sh"
# shellcheck source=ui.sh
source "${BASH_SOURCE[0]%/*}/ui.sh"
# shellcheck source=wait.sh
source "${BASH_SOURCE[0]%/*}/wait.sh"

# restoring: whether tt up holds its lock, taken under two minutes ago (an older one was left by a killed run).
restoring() { [ -d "$lock" ] && [ -z "$(find "$lock" -maxdepth 0 -mmin +2)" ]; }

# save: records every agent pane for tt up: session, its @kind and @repo, window @role, @task and name (one tmux
# names itself after its program is left out), directory, conversations ($convs), an orchestrator's id, the
# orchestrator a task reports to (wait.sh) and the pickup waiting ($pickup_field). An agent pane has a session, or an agent running without one yet (Codex
# starts its session at its first prompt), or one started within the last minute (@agent_started), which may not run
# yet. Not while tt up is restoring: the record would hold only what's back so far. A failed list (the server going
# down) leaves the record as it was.
save() {
    restoring && return 0
    local format
    format=$(formats "#{?#{@agent_session},1,$live}" '#{@agent_started}' '#{session_name}' '#{@kind}' \
        '#{@repo}' '#{@role}' '#{@task}' '#{pane_current_path}' '#{?automatic-rename,,#{window_name}}' "$convs" \
        '#{@orch_id}' '#{@orch}' "$pickup_field")
    mkdir -p "${open%/*}"
    tmux list-panes -a -F "$format" >"$open.$$" 2>/dev/null &&
        awk -F'\t' -v now="$(date +%s)" '$1 == 1 || now - $2 < 60' "$open.$$" | cut -f3- >"$open.$$.f" &&
        mv "$open.$$.f" "$open"
    rm -f "$open.$$"
}

# is_open <conversation> <task> <cwd>: whether a recorded pane is open already: a pane has its conversation (its
# agent's, or the one it was recorded with), or its task a window. A record with no conversation (an agent that never got
# a prompt) and no task has only its directory to go by: it's open when there are as many panes there with an agent
# and no session as such records so far ($up_blank).
is_open() {
    local id=$1 task=$2 cwd=$3 n
    if [ -n "$id" ]; then
        tmux list-panes -a -F "$(printf '%s\n' '#{@agent_session}' '#{@agent_session_claude}' \
            '#{@agent_session_codex}' '#{@agent_recorded}')" 2>/dev/null | grep -xF -- "$id" >/dev/null && return 0
    elif [ -z "$task" ]; then
        up_blank[$cwd]=$((${up_blank[$cwd]:-0} + 1))
        n=$(tmux list-panes -a -F "#{?#{@agent_session},,#{?#{@agent},#{pane_current_path},}}" 2>/dev/null |
            grep -cxF -- "$cwd") || true
        [ "${n:-0}" -ge "${up_blank[$cwd]}" ]
        return
    fi
    [ -n "$task" ] && task_open "$cwd"
}

# project_pane <repo> <role> <task> <cwd>: a new pane in the repo's project session for a recorded agent pane;
# prints it. A new session's own orch takes the first orchestrator; with none recorded, it resumes the newest
# conversation, as tt proj does.
project_pane() {
    local repo=$1 role=$2 task=$3 cwd=$4 s p cmd
    s=$(mux_project "$repo")
    if [ -z "$s" ]; then
        if [ "$role" != orchestrator ]; then
            cmd=$(agent_cmd "$repo" resume orchestrator "$(provider)") || return
        fi
        p=$(mux_create_project "$repo")
        if [ "$role" = orchestrator ]; then
            echo "$p"
            return
        fi
        mux_run "$p" "$cmd"
        s=$(mux_project "$repo")
    fi
    if [ "$role" = orchestrator ]; then
        mux_create_orch "$s" "$repo"
    elif [ -n "$task" ]; then
        mux_create_task "$s" "$cwd" "$task"
    else
        tmux new-window -d -P -F '#{pane_id}' -t "$s:" -c "$cwd"
    fi
}

# plain_pane <session name> <cwd>: a new pane for an agent that ran outside the project sessions, in its session of
# the same name; prints it.
plain_pane() {
    local sname=$1 cwd=$2
    if tmux has-session -t "=$sname" 2>/dev/null; then
        tmux new-window -d -P -F '#{pane_id}' -t "=$sname:" -c "$cwd"
    else
        mux_new_session -d -P -F '#{pane_id}' -s "$sname" -c "$cwd"
    fi
}

# reopen <record>: brings back one agent pane of $open, unless it's open already or its directory is gone (an
# archived worktree), on the active provider: a pane that was on the other one is taken over, and its pickup waiting,
# if any, replaced by one from the agent it was on. An orchestrator keeps
# its id, a task the orchestrator it reports to; an orchestrator whose tasks came back ($up_owed) starts on a prompt
# saying so (up_prompt).
reopen() {
    local sname kind repo role task cwd wname c1 c2 c3 c4 c5 c6 c7 oid orch kept conv p id prompt='' agent launch_model effort profile secret_ref gateway
    IFS=$us read -r sname kind repo role task cwd wname c1 c2 c3 c4 c5 c6 c7 oid orch kept <<<"$1"
    conv=$c1$us$c2$us$c3$us$c4$us$c5$us$c6$us$c7$us$kept
    # Without a session, the agent is known by either one's own conversation.
    id=${c1:-${c3:-$c4}}
    is_open "$id" "$task" "$cwd" && return 0
    [ -d "$cwd" ] || return 0
    [ -z "$task" ] || is_worktree "$cwd" || return 0
    [ -z "$role" ] && [ -n "$task" ] && role=implementer
    resolve_role "$role" "$(provider)"
    if [ "$kind" = agent ] && [ -d "$repo" ]; then
        p=$(project_pane "$repo" "$role" "$task" "$cwd") || return
    else
        p=$(plain_pane "$sname" "$cwd")
    fi
    [ -z "$wname" ] || tmux rename-window -t "$p" "$wname"
    # Tagged now, not when the agent's hook says so seconds later: another tt up meanwhile would open it twice. Its
    # session only when that's the agent's that starts: the other one's would be recorded as its own.
    [ -z "$id" ] || tmux set -p -t "$p" @agent_recorded "$id"
    [ -z "$c1" ] || [ "${c2:-claude}" != "$agent" ] || tmux set -p -t "$p" @agent_session "$c1"
    [ "$role" != orchestrator ] || [ -z "$oid" ] || tmux set -w -t "$p" @orch_id "$oid"
    [ -z "$orch" ] || tmux set -w -t "$p" @orch "$orch"
    [ "$role" != orchestrator ] || [ -z "$oid" ] || [ -z "${up_owed[$oid]:-}" ] ||
        prompt=$(up_prompt "${up_owed[$oid]%,}" "$agent")
    run_agent "$p" "$agent" "$prompt" '' "$conv" later "$launch_model" "$effort" "$profile" "$secret_ref" "$gateway"
}

# up_prompt <tasks> <agent>: what an orchestrator whose tasks came back is told first.
up_prompt() {
    printf '%s' "tt up: tmux came back (a restart, or its server ended), and with it your tasks, each resumed in its" \
        " conversation:$1. One that was working stopped there: tt places <branch> finds its pane, and tt send carries" \
        " it on. Then $(wait_how "$2")."
}

# worktree_repos <record...>: the main checkouts of the repos that can have worktrees: the ones recorded, and those of
# tt's own worktrees ($worktrees/<repo>/<branch>).
worktree_repos() {
    local r kind repo dir
    {
        for r; do
            IFS=$us read -r _ kind repo _ <<<"$r"
            [ "$kind" != agent ] || [ ! -d "$repo" ] || echo "$repo"
        done
        for dir in "$worktrees"/*/*/; do
            dir=${dir%/}
            ! is_worktree "$dir" || repo_root "$dir" || true
        done
    } | awk '!seen[$0]++'
}

# up: starts tt ui, then reopens every recorded agent pane, and opens a window for every worktree left without one
# (its window was closed, or its agent never recorded). One at a time: the first session this creates starts the
# server, whose config runs tt up as well (and so starts tt ui; without a server, nothing here does). A lock left by a
# killed run expires. Run from a terminal outside tmux, it attaches to what came back.
up() {
    ! tmux has-session 2>/dev/null || ui_start
    mkdir -p "${open%/*}"
    find "$lock" -maxdepth 0 -mmin +2 -exec rmdir {} \; 2>/dev/null || true
    mkdir "$lock" 2>/dev/null || return 0
    trap 'rmdir "$lock" 2>/dev/null' EXIT
    local records=() repos r task cwd orch first
    local -A up_owed=() up_blank=()
    [ ! -s "$open" ] || mapfile -t records < <(fields <"$open")
    # Each orchestrator's tasks that come back, for reopen to tell it.
    for r in "${records[@]}"; do
        IFS=$us read -r _ _ _ _ task cwd _ _ _ _ _ _ _ _ _ orch _ <<<"$r"
        [ -n "$task" ] && [ -n "$orch" ] && [ -d "$cwd" ] || continue
        up_owed[$orch]+=" $task,"
    done
    for r in "${records[@]}"; do
        reopen "$r"
    done
    mapfile -t repos < <(worktree_repos "${records[@]}")
    for r in "${repos[@]}"; do
        open_worktrees "$r"
    done
    if [ -z "${TMUX:-}" ] && [ -t 0 ] && first=$(session_order 2>/dev/null | head -1) && [ -n "$first" ]; then
        rmdir "$lock" && trap - EXIT
        exec tmux attach -t "=$first"
    fi
}
