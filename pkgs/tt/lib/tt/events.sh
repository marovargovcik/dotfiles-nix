# shellcheck shell=bash
# The event log: every agent state change in a tmux session, appended by tt state to that session's own file, and
# what a task tells its orchestrator (tt report), for each orchestrator's tt wait to read from where it left off. A
# line per change, tab-separated: time (epoch seconds), pane, task branch (empty outside a task window), agent, state
# (working, done, asking, blocked, limited, clear, or report), and for asking and blocked what it asks, for limited
# what the limit said, for report its text. In $XDG_RUNTIME_DIR: it lasts as long as the tmux server's
# panes do.

[ -z "${tt_lib_events:-}" ] || return 0
tt_lib_events=1

# shellcheck source=common.sh
source "${BASH_SOURCE[0]%/*}/common.sh"

events_dir=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/tt/events

# event_log <session name>: the session's log.
event_log() { printf '%s/%s.log\n' "$events_dir" "${1//\//_}"; }

# log_event <agent> <state> [asked]: appends the change of $TMUX_PANE's agent to its session's log. One write per
# line (printf to an append), so lines from panes changing at once don't mix.
log_event() {
    local sname task asked=${3:-}
    IFS=$us read -r sname task < <(tmux display -p -t "$TMUX_PANE" "#{session_name}$us#{@task}") || return 0
    asked=$(printf %s "$asked" | tr '\t\n' '  ')
    mkdir -p "$events_dir"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$TMUX_PANE" "$task" "$1" "$2" "${asked:0:500}" \
        >>"$(event_log "$sname")"
}
