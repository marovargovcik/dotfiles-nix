# shellcheck shell=bash
# tt switch: moves agent panes between Claude Code and Codex, for when one's usage limit runs out. The incoming
# agent resumes its own conversation in the pane, if it had one, and reads the other's for where things were left
# (the pickup, takeover.sh), but only once there's a turn to take: at once for an agent its usage limit stopped (its
# state limited, or the limit on its screen: Codex has no hook for it), or one blocked (its question asked again) or
# working (--force); at its person's next prompt for one that had finished. Each pane would otherwise run a turn on
# its whole conversation, uncached, right away. --now and --fresh override that per pane.

[ -z "${tt_lib_switch:-}" ] || return 0
tt_lib_switch=1

# shellcheck source=takeover.sh
source "${BASH_SOURCE[0]%/*}/takeover.sh"
# shellcheck source=send.sh
source "${BASH_SOURCE[0]%/*}/send.sh"
# save is up.sh's: bin/tt sources both.

# agent_panes: every pane an agent runs in: pane, agent, state, session:window, then its conversations ($convs).
agent_panes() {
    tmux list-panes -a -F "$(formats '#{pane_id}' "#{?$live,#{@agent},}" '#{@agent_state}' \
        '#{session_name}:#{window_name}' "$convs")" 2>/dev/null | awk -F'\t' '$2 != ""'
}

# stop_agent <pane> <agent>: ctrl-c until the agent quits (the first one may only end its turn or clear its prompt)
# and the pane is back at its shell's prompt; fails if it doesn't within ten seconds.
stop_agent() {
    local i cmd
    for ((i = 0; i < 20; i++)); do
        cmd=$(tmux display -p -t "$1" '#{pane_current_command}')
        is_shell "$cmd" && return 0
        [ "$cmd" != "$2" ] || tmux send-keys -t "$1" C-c
        sleep 0.5
    done
    return 1
}

# out_of_usage <pane>: whether the end of the pane's screen says the agent's usage limit ran out: Codex's "You've hit
# your usage limit", "Usage limit reached" or spend cap; Claude Code's "You've hit your limit".
out_of_usage() {
    # Not grep -q: under pipefail, tail's SIGPIPE would fail the pipe.
    read_pane "$1" 0 | tail -n 15 | grep -iE 'hit your (usage )?limit|usage limit reached|spend cap' >/dev/null
}

# switch_pane <pane> <agent> <from> <state> <how> <conversations>: stops the pane's agent and starts the other on the
# pane's conversations, picking up how given (run_agent). A blocked one's question goes along, from what its screen
# showed. The tags of the agent that quit go, as its SessionEnd hook would (which a killed one never gets to), so the
# incoming one's start claims the pane.
switch_pane() {
    local pane=$1 to=$2 from=$3 state=$4 how=$5 conv=$6 waiting='' p=(-p -t "$1") said
    [ "$state" != blocked ] || [ "$how" = fresh ] || waiting=$(read_pane "$pane" 0 | tail -n 20)
    stop_agent "$pane" "$from" || {
        echo "tt: $pane: $from didn't quit; left as it was" >&2
        return 1
    }
    tmux set -u "${p[@]}" @agent \; set -u "${p[@]}" @agent_session \; set -u "${p[@]}" @agent_state \; \
        set -u "${p[@]}" @agent_seen
    run_agent "$pane" "$to" '' "$waiting" "$conv" "$how"
    case $how in
    later) said='takes over at its next prompt' ;;
    fresh) said='on a new conversation' ;;
    *) said='takes over now' ;;
    esac
    echo "$pane: $from → $(on "$to"), $said"
}

# listed <word> <list...>: whether the word is one of the list.
listed() {
    local w=$1
    shift
    printf '%s\n' "$@" | grep -xF -- "$w" >/dev/null
}

# switch_cmd [--force] [--model <model>] [--now <pane>]... [--fresh <pane>]... [claude|codex] [pane...]: moves the
# panes given, or every agent pane (then also what new panes start), to the agent; panes on it already stay. A working
# agent stays too unless --force, or the person asks for it at a terminal, or its usage limit stopped it. Each takes
# over now or at its next prompt (switch_pane); --now panes take over now, --fresh ones start a new conversation, and
# both move along with the panes given. --model sets the model tt starts the agent on (default: back to tt's own), the
# agent new panes start when none is given; alone, it moves nothing. With neither: what new panes start, on what model.
switch_cmd() {
    local force='' model='' set_m='' name to pane agent state where conv how picked=() working=() self='' answer rc=0
    local pids=() i now=() fresh=() pass=()
    while [ $# -gt 0 ]; do
        case $1 in
        --force) force=1 ;;
        --model)
            [ $# -gt 1 ] || die "--model needs a model"
            model=$2 set_m=1
            shift
            ;;
        --now | --fresh)
            [ $# -gt 1 ] || die "$1 needs a pane"
            if [ "$1" = --now ]; then now+=("$2"); else fresh+=("$2"); fi
            shift
            ;;
        *) break ;;
        esac
        shift
    done
    to=${1:-}
    case $to in
    '')
        [ ${#now[@]} -eq 0 ] && [ ${#fresh[@]} -eq 0 ] || die "switch to claude or codex"
        [ -z "$set_m" ] || pick_model "$(provider)" "$model"
        on "$(provider)"
        return
        ;;
    claude | codex) shift ;;
    *) die "switch to claude or codex" ;;
    esac
    for pane in "${now[@]}"; do
        ! listed "$pane" "${fresh[@]}" || die "$pane: --now or --fresh, not both"
    done
    [ -z "$set_m" ] || pick_model "$to" "$model"
    [ $# -eq 0 ] || set -- "$@" "${now[@]}" "${fresh[@]}"
    for pane in "$@" "${now[@]}" "${fresh[@]}"; do
        agent=$(tmux display -p -t "$pane" "#{?$live,#{@agent},}" 2>/dev/null) || die "no pane $pane"
        [ -n "$agent" ] || die "$pane runs no agent"
    done
    for pane; do
        [ "$(tmux display -p -t "$pane" "#{?$live,#{@agent},}")" != "$to" ] || echo "$pane: on $to already"
    done | sort -u
    [ $# -gt 0 ] || set_provider "$to"
    while IFS=$us read -r pane agent state where conv; do
        [ "$agent" != "$to" ] || continue
        [ $# -eq 0 ] || listed "$pane" "$@" || continue
        # Its usage limit stopped it, though its hooks may still say working (Codex has no hook for that) or done.
        case $state in working | done | asking) ! out_of_usage "$pane" || state=limited ;; esac
        if listed "$pane" "${fresh[@]}"; then
            how=fresh
        elif [ "$state" = limited ]; then
            how=limited
        elif listed "$pane" "${now[@]}"; then
            how=now
        elif [ "$state" = blocked ] || [ "$state" = working ]; then
            how=now
        else
            how=later
        fi
        # The agent running this: it goes last, from tmux, once this has returned to it.
        if [ "$pane" = "${TMUX_PANE:-}" ]; then
            self=$pane
        elif [ "$state" = working ] && [ -z "$force" ]; then
            working+=("$pane $where")
        else
            picked+=("$pane$us$agent$us$state$us$how$us$conv")
        fi
    done < <(agent_panes | fields)
    if [ $# -eq 0 ]; then
        i=${#picked[@]}
        [ -z "$self" ] || i=$((i + 1))
        [ "$i" = 1 ] && name=agent || name=agents
        echo "$i $name, and new panes, start on $(on "$to")"
    fi
    if [ ${#working[@]} -gt 0 ]; then
        printf '%s is working\n' "${working[@]}" >&2
        answer=n
        [ ! -t 0 ] || read -rp "switch those too? [y/N] " answer
        if [ "$answer" = y ]; then
            for i in "${working[@]%% *}"; do
                ! listed "$i" "${now[@]}" || pass+=(--now "$i")
                ! listed "$i" "${fresh[@]}" || pass+=(--fresh "$i")
            done
            switch_cmd --force "${pass[@]}" "$to" "${working[@]%% *}" || rc=1
        else
            echo "tt: left as they are; --force switches them too" >&2
            rc=1
        fi
    fi
    # In parallel: each agent takes a moment to quit.
    for i in "${picked[@]}"; do
        IFS=$us read -r pane agent state how conv <<<"$i"
        switch_pane "$pane" "$to" "$agent" "$state" "$how" "$conv" &
        pids+=($!)
    done
    for i in "${pids[@]}"; do wait "$i" || rc=1; done
    # For tt up: Codex's own start hook, which would save, waits for its first prompt.
    [ ${#pids[@]} -eq 0 ] || save
    pass=()
    [ -z "$self" ] || ! listed "$self" "${fresh[@]}" || pass=(--fresh "$self")
    [ -z "$self" ] || tmux run-shell -b "TMUX_PANE= $(printf %q "$0") switch --force ${pass[*]} $to $self >/dev/null"
    return $rc
}

# pick_model <agent> <model>: sets the model tt starts the agent on, default for tt's own; a codex model has to be one
# in Codex's cache, when there is one.
pick_model() {
    local agent=$1 m=$2
    [ "$m" != default ] || m=''
    if [ "$agent" = codex ] && [ -n "$m" ] && [ -f "$codex_models_file" ] &&
        ! codex_models all | cut -f1 | grep -qxF -- "$m"; then
        die "codex has no model $m; it has: $(codex_models | cut -f1 | paste -sd ' ' -)"
    fi
    set_model "$agent" "$m"
}
