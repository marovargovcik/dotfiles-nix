# shellcheck shell=bash
# tt state, run by the agent's hooks, tags $TMUX_PANE with the agent's state; tt count sums the states up for the
# status line.
#
# The states: working; blocked, on a prompt of the agent's (a permission, a question); asking, done on a turn that
# ends in a question ("here's the ticket, should I go ahead?"), which waits on its person as much as blocked does but
# in no prompt the agent knows of; limited, its turn cut off by its usage limit (Claude Code's StopFailure, which
# tt state failed turns into limited, or into blocked on any other error); done. An agent out of sight that turns
# blocked, limited, asking or done says so in a desktop notification (alert.sh). Each change also goes to its
# session's event log (events.sh), for tt wait.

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
# shellcheck source=wait.sh
source "${BASH_SOURCE[0]%/*}/wait.sh"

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
    working | done | asking | blocked | limited)
        [ "$new" = "$cur_state" ] && return 0
        # Seen right away when someone is looking at the pane.
        if [ "$visible" = 1 ]; then seen=(set "${p[@]}" @agent_seen 1); else seen=(set -u "${p[@]}" @agent_seen); fi
        tmux set "${p[@]}" @agent "$agent" \; set "${p[@]}" @agent_state "$new" \; \
            set "${p[@]}" @agent_since "$(date +%s)" \; "${seen[@]}"
        save
        case $new in
        asking) log_event "$agent" "$new" "$(plain_line last <<<"$said")" ;;
        blocked | limited) log_event "$agent" "$new" "$said" ;;
        *) log_event "$agent" "$new" ;;
        esac
        [ "$new" = working ] || [ "$visible" = 1 ] || alert "$new" "$said"
        ;;
    *) die "state is start, working, done, asking, blocked, limited, failed or clear" ;;
    esac
    notify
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

# state <start|working|done|asking|blocked|limited|failed|clear> [agent]: records the agent's state from its hook (JSON
# on stdin), and tags its tmux pane with it. done becomes asking when what the agent said last ends in a question;
# failed (a turn an API error ended) becomes limited on a rate limit, else blocked on the error. A prompt submitted
# (working from UserPromptSubmit) gets the pane's role and any pickup (takeover.sh) as context on stdout.
# A prompt is told apart as the orchestrator's or its person's (orch_prompted); an orchestrator's turn doesn't
# end while tasks report to it and no tt wait runs (orch_stop).
state() {
    local new=${1:-} agent=${2:-claude} input sid transcript source event err active cur cur_state visible=0 said=
    input=$(cat)
    IFS=$us read -r sid transcript source event err active < <(jq -r '[.session_id // "", .transcript_path // "",
        .source // "", .hook_event_name // "", .error // "", (.stop_hook_active // false | tostring)]
        | join("\u001f")' <<<"$input" 2>/dev/null) || true
    case $new in
    done)
        said=$(last_said "$input")
        ! asks "$said" || new=asking
        ;;
    blocked) said=$(asked_for "$input") ;;
    failed)
        said=$(jq -r '.error_details // "" | if type == "string" then . else tojson end' <<<"$input" 2>/dev/null) ||
            said=
        if [ "$err" = rate_limit ]; then
            new=limited
            [ -n "$said" ] || said=$(last_said "$input")
            [ -n "$said" ] || said='usage limit reached'
        else
            new=blocked
            said="its turn failed: ${err:-unknown}${said:+: $said}"
        fi
        ;;
    limited) said=$(last_said "$input") ;;
    esac
    case $new in
    start) record "$agent" idle "$sid" ;;
    working | done | asking | blocked | limited | clear) record "$agent" "$new" "$sid" ;;
    esac
    # Run by the agent's hooks, which inherit $TMUX_PANE: outside tmux, nothing to tag.
    [ -n "${TMUX_PANE:-}" ] || return 0
    IFS=$us read -r cur cur_state < <(tmux display -p -t "$TMUX_PANE" "#{@agent_session}$us#{@agent_state}")
    if [ "$new" = start ]; then
        start_state "$agent" "$sid" "$transcript" "$source" "$cur"
    else
        ! in_sight || visible=1
        change_state "$agent" "$new" "$sid" "$cur" "$cur_state" "$visible" "$said"
        # Not for another session's prompt or stop: a claude -p the agent runs.
        if [ -z "$cur" ] || [ -z "$sid" ] || [ "$cur" = "$sid" ]; then
            case $new:$event in
            working:UserPromptSubmit) orch_prompted ;;
            done:* | asking:*) orch_stop "$agent" "$active" ;;
            esac
        fi
        [ "$new" != working ] || [ "$event" != UserPromptSubmit ] || give_prompt_context "$sid" "$cur"
    fi
}

# give_prompt_context <session> <pane's session>: one role reminder per launch or conversation, plus any
# pending pickup. Both providers use the same UserPromptSubmit output. A nested session gets neither.
give_prompt_context() {
    local sid=$1 current=$2 role delivered pickup context=
    [ -z "$current" ] || [ -z "$sid" ] || [ "$sid" = "$current" ] || return 0
    IFS=$us read -r role delivered < <(tmux display -p -t "$TMUX_PANE" "$window_role$us#{@tt_role_session}") || return 0
    if [ -n "$role" ] && [ -n "$sid" ] && [ "$sid" != "$delivered" ]; then
        context="Your tt role is $role. Follow the corresponding behavior in the shared tt instructions."
    fi
    pickup=$(tmux show -pqv -t "$TMUX_PANE" @agent_pickup)
    [ -n "$context$pickup" ] || return 0
    if [ -n "$context" ]; then
        tmux set -p -t "$TMUX_PANE" @tt_role_session "$sid"
    fi
    if [ -n "$pickup" ]; then
        tmux set -u -p -t "$TMUX_PANE" @agent_pickup
        save
    fi
    [ -z "$context" ] || [ -z "$pickup" ] || context+=$'\n\n'
    jq -n --arg c "$context$pickup" \
        '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}'
}

# count: blocked agents, ones out of usage, and asking and finished ones not looked at yet, as a status-line counter.
# The status line runs it every few seconds, so it also refreshes the pull requests, when they're over a minute old.
count() {
    prs_refresh_bg
    tmux list-panes -a -F "$live_state#{@agent_seen}" 2>/dev/null |
        awk '$0 ~ /^blocked/ { b++ } $0 ~ /^limited/ { l++ } $0 == "asking" { a++ } $0 == "done" { d++ }
             END { if (b) printf "⚠%d ", b; if (l) printf "⊘%d ", l; if (a) printf "?%d ", a; if (d) printf "✓%d ", d }'
}
