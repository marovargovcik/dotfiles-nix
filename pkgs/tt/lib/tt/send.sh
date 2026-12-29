# shellcheck shell=bash
# tt send and tt read: hand work to another pane, and see what it shows.

[ -z "${tt_lib_send:-}" ] || return 0
tt_lib_send=1

# shellcheck source=mux.sh
source "${BASH_SOURCE[0]%/*}/mux.sh"
# shellcheck source=agent.sh
source "${BASH_SOURCE[0]%/*}/agent.sh"
# dispatched is wait.sh's: bin/tt sources both.

# send <pane> <hand-off>: prompts the pane's agent, or starts one on it at a shell's prompt (start_agent);
# refuses a pane waiting on its person in a prompt (blocked), or running anything else. One that asks a question in
# its text (asking) takes the hand-off as its answer, like a done one. A composer holding its person's draft gets
# nothing either, exit 4: the paste would join the draft and submit it. Sent again later, it goes through once they've
# submitted or cleared it. A composer holding the pane's own hand-off, pasted by tt and never submitted
# (mux_pending_handoff), isn't a draft: that's submitted first, then the hand-off given queued after it.
send() {
    local pane=${1:-} handoff=${2:-} info agent state cmd role file launch_model effort profile secret_ref gateway
    [ -n "$pane" ] && [ -n "$handoff" ] || die "send needs a pane and a hand-off"
    info=$(tmux display -p -t "$pane" "#{@agent}$us#{@agent_state}$us#{pane_current_command}$us$window_role" \
        2>/dev/null) || die "no pane $pane"
    IFS=$us read -r agent state cmd role <<<"$info"
    [ "$cmd" = "$agent" ] || agent=
    if [ -z "$agent" ] && [ "$cmd" = codex ]; then
        # Codex starts its session hook only at the first prompt. Wait for its composer just as tt new does.
        file=$(tmux show -pqv -t "$pane" @tt_handoff)
        if [ -n "$file" ] && [ -f "$file" ]; then
            echo "tt: $pane already has a hand-off awaiting delivery" >&2
            exit 4
        fi
        dispatched "$pane" "$handoff"
        mux_handoff "$pane" codex "$handoff"
        echo "$pane: sending first hand-off"
        return
    fi
    if [ -z "$agent" ]; then
        is_shell "$cmd" || die "$pane is running $cmd, not a shell; nothing sent"
        resolve_role "$role" "$(start_agent)"
        mux_run "$pane" "$(resume_cmd "$agent" '' '' "$launch_model" "$effort" "$profile" "$secret_ref" "$gateway")"
        dispatched "$pane" "$handoff"
        mux_handoff "$pane" "$agent" "$handoff"
        echo "$pane: started $agent"
        return
    fi
    [ "$state" != blocked ] || die "$pane is waiting on you; nothing sent"
    if file=$(mux_pending_handoff "$pane" "$agent"); then
        if ! mux_submit_paste "$pane" "$agent" "$file" 10; then
            echo "tt: $pane's hand-off sits unsent in its prompt and Enter didn't submit it; nothing sent, try again later" >&2
            exit 4
        fi
        mux_handoff_taken "$pane" "$file"
        echo "$pane: submitted the hand-off that sat unsent in its prompt"
        state=working
    fi
    if mux_draft "$pane" "$agent"; then
        echo "tt: $pane has a draft in its prompt (its person typing); nothing sent, try again later" >&2
        exit 4
    fi
    case $state in
    working)
        dispatched "$pane" "$handoff"
        mux_send "$pane" "$handoff"
        echo "$pane: queued (it's working)"
        ;;
    *)
        dispatched "$pane" "$handoff"
        mux_send "$pane" "$handoff"
        echo "$pane: sent"
        ;;
    esac
}

# read_pane <pane> [lines]: what the pane shows, plus that many lines of its scrollback, without the blank lines at
# the end. -J joins wrapped lines.
read_pane() {
    [ -n "${1:-}" ] || die "read needs a pane"
    tmux capture-pane -p -J -t "$1" -S "-${2:-200}" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'
}
