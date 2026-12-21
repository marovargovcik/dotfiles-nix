# shellcheck shell=bash
# tt state, run by the agent's hooks, tags $TMUX_PANE with the agent's state; tt count sums the states up for the
# status line.
#
# The states: working; blocked, on a prompt of the agent's (a permission, a question); asking, done on a turn that
# ends in a question ("here's the ticket, should I go ahead?"), which waits on its person as much as blocked does but
# in no prompt the agent knows of; done. An agent out of sight that turns blocked, asking or done says so in a
# desktop notification (alert.sh). Each change also goes to its session's event log (events.sh), for tt supervise.

[ -z "${tt_lib_state:-}" ] || return 0
tt_lib_state=1

# shellcheck source=up.sh
source "${BASH_SOURCE[0]%/*}/up.sh"
# shellcheck source=pick.sh
source "${BASH_SOURCE[0]%/*}/pick.sh"
# shellcheck source=alert.sh
source "${BASH_SOURCE[0]%/*}/alert.sh"
# shellcheck source=pr.sh
source "${BASH_SOURCE[0]%/*}/pr.sh"
# shellcheck source=events.sh
source "${BASH_SOURCE[0]%/*}/events.sh"

# start_state <agent> <session> <transcript> <source> <pane's session>: a fresh start claims the pane only when no
# agent holds it, or it holds the terminal itself (tags a killed agent left behind): claude -p run from inside the
# agent starts a session too. /clear and /resume switch it. The session and transcript are also kept as that agent's,
# for tt switch to come back to after the other agent had the pane.
start_state() {
    local agent=$1 sid=$2 transcript=$3 source=$4 cur=$5 p=(-p -t "$TMUX_PANE")
    [ -z "$cur" ] || [ "$source" != startup ] || holds_terminal "$agent" || return 0
    tmux set "${p[@]}" @agent "$agent" \; set "${p[@]}" @agent_session "$sid" \; \
        set "${p[@]}" "@agent_session_$agent" "$sid" \; set "${p[@]}" "@agent_transcript_$agent" "$transcript" \; \
        set -u "${p[@]}" @agent_state \; set -u "${p[@]}" @agent_seen \; set -u "${p[@]}" @agent_since
    save
    notify
}

# change_state <agent> <state> <session> <pane's session> <pane's state> <visible> <said>: moves the pane's agent to
# a state, or clears its session's tags. Events from any other session in this pane are someone else's. The agent's
# own tag stays: Codex ends the old session after /new, and starts the new one only at its first prompt. It counts
# only while the agent runs in the pane. @agent_since holds when the state began, for how long it's been in it. The
# same state again changes nothing, and so notifies once.
change_state() {
    local agent=$1 new=$2 sid=$3 cur=$4 cur_state=$5 visible=$6 said=$7 p=(-p -t "$TMUX_PANE") seen
    [ -z "$cur" ] || [ -z "$sid" ] || [ "$cur" = "$sid" ] || return 0
    case $new in
    clear)
        tmux set -u "${p[@]}" @agent_session \; set -u "${p[@]}" @agent_state \; set -u "${p[@]}" @agent_seen \; \
            set -u "${p[@]}" @agent_since
        [ -z "$cur_state" ] || log_event "$agent" clear
        ;;
    working | done | asking | blocked)
        [ "$new" = "$cur_state" ] && return 0
        # Seen right away when someone is looking at the pane.
        if [ "$visible" = 1 ]; then seen=(set "${p[@]}" @agent_seen 1); else seen=(set -u "${p[@]}" @agent_seen); fi
        tmux set "${p[@]}" @agent "$agent" \; set "${p[@]}" @agent_state "$new" \; \
            set "${p[@]}" @agent_since "$(date +%s)" \; "${seen[@]}"
        save
        case $new in
        asking) log_event "$agent" "$new" "$(plain_line last <<<"$said")" ;;
        blocked) log_event "$agent" "$new" "$said" ;;
        *) log_event "$agent" "$new" ;;
        esac
        [ "$new" = working ] || [ "$visible" = 1 ] || alert "$new" "$said"
        ;;
    *) die "state is start, working, done, asking, blocked or clear" ;;
    esac
    notify
}

# sent_take <pane> <prompt>: whether tt gave the pane's agent the prompt it submits (sent), which is then no longer
# waiting. Claude Code joins prompts queued while it works into one: every one in it goes.
sent_take() {
    local f=$sent_dir/${1#%} flat line hit=1 keep=''
    [ -s "$f" ] || return 1
    flat=$(printf '%s\n' "$2" | awk 'NF { $1 = $1; printf "%s ", $0 }')
    while IFS= read -r line; do
        if [[ $flat == *"$line"* ]]; then hit=0; else keep+=$line$'\n'; fi
    done <"$f"
    if [ -n "$keep" ]; then printf %s "$keep" >"$f"; else rm -f "$f"; fi
    return "$hit"
}

# harness_prompt <origin kind> <prompt>: whether the agent's harness submitted the prompt itself, not a person: Claude
# Code's notice that a background job finished, or a message from another session. The hook's input names the origin
# when it carries one; else the prompt's opening words tell.
harness_prompt() {
    case $1 in task-notification | peer) return 0 ;; esac
    case ${2#"${2%%[![:space:]]*}"} in
    "<task-notification>"* | "Another Claude session sent a message:"*) return 0 ;;
    esac
    return 1
}

# prompted <agent> <prompt> [origin kind]: a prompt submitted in $TMUX_PANE. One tt gave it hands the pane back to its
# orchestrator; one the harness gave it (harness_prompt) changes nothing; any other its person typed, and the pane is
# theirs (@attended) until tt next gives it one. Each change goes to the event log, for tt supervise to leave an
# attended pane alone.
prompted() {
    local attended
    ! harness_prompt "${3:-}" "$2" || return 0
    attended=$(tmux display -p -t "$TMUX_PANE" '#{@attended}')
    if sent_take "$TMUX_PANE" "$2"; then
        [ -z "$attended" ] || { tmux set -pu -t "$TMUX_PANE" @attended && log_event "$1" handed; }
    elif [ -z "$attended" ]; then
        tmux set -p -t "$TMUX_PANE" @attended 1
        log_event "$1" attended
    fi
}

# in_sight: whether someone looks at $TMUX_PANE: it's the active pane of its session's active window, on a client
# whose terminal has focus (tmux learns that from foot's focus events: focus-events on). A pane shown in a terminal
# behind the browser, or on another workspace, isn't.
in_sight() {
    local shown sid
    IFS=$us read -r shown sid < <(tmux display -p -t "$TMUX_PANE" \
        "#{&&:#{pane_active},#{&&:#{window_active},#{session_attached}}}$us#{session_id}")
    [ "$shown" = 1 ] || return 1
    # Not grep -q: it stops reading at the first match, and under pipefail tmux's SIGPIPE would fail the pipe.
    tmux list-clients -F "#{session_id} #{client_flags}" | grep "^$sid .*focused" >/dev/null
}

# state <start|working|done|asking|blocked|clear> [agent]: records the agent's state from its hook (JSON on stdin), and
# tags its tmux pane with it. done becomes asking when what the agent said last ends in a question.
state() {
    local new=${1:-} agent=${2:-claude} input sid transcript source cur cur_state visible=0 said=
    input=$(cat)
    IFS=$us read -r sid transcript source < <(jq -r \
        '[.session_id // "", .transcript_path // "", .source // ""] | join("\u001f")' <<<"$input" 2>/dev/null) || true
    case $new in
    done)
        said=$(last_said "$input")
        ! asks "$said" || new=asking
        ;;
    blocked) said=$(asked_for "$input") ;;
    esac
    case $new in
    start) record "$agent" idle "$sid" ;;
    working | done | asking | blocked | clear) record "$agent" "$new" "$sid" ;;
    esac
    # Run by the agent's hooks, which inherit $TMUX_PANE: outside tmux, nothing to tag.
    [ -n "${TMUX_PANE:-}" ] || return 0
    IFS=$us read -r cur cur_state < <(tmux display -p -t "$TMUX_PANE" "#{@agent_session}$us#{@agent_state}")
    if [ "$new" = start ]; then
        start_state "$agent" "$sid" "$transcript" "$source" "$cur"
    else
        ! in_sight || visible=1
        change_state "$agent" "$new" "$sid" "$cur" "$cur_state" "$visible" "$said"
        # A prompt submitted (UserPromptSubmit, not PostToolUse): tt's, or its person's.
        [ "$new" != working ] || [ "$(jq -r '.hook_event_name // ""' <<<"$input" 2>/dev/null)" != UserPromptSubmit ] ||
            prompted "$agent" "$(jq -r '.prompt // ""' <<<"$input")" "$(jq -r '.origin.kind? // ""' <<<"$input")"
    fi
}

# count: blocked agents, and asking and finished ones not looked at yet, as a status-line counter. The status line
# runs it every few seconds, so it also refreshes the pull requests, when they're over a minute old.
count() {
    prs_refresh_bg
    tmux list-panes -a -F "$live_state#{@agent_seen}" 2>/dev/null |
        awk '$0 ~ /^blocked/ { b++ } $0 == "asking" { a++ } $0 == "done" { d++ }
             END { if (b) printf "⚠%d ", b; if (a) printf "?%d ", a; if (d) printf "✓%d ", d }'
}
