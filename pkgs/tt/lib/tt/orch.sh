# shellcheck shell=bash
# tt orch: a project session's orchestrator windows, in the main checkout.

[ -z "${tt_lib_orch:-}" ] || return 0
tt_lib_orch=1

# shellcheck source=project.sh
source "${BASH_SOURCE[0]%/*}/project.sh"

# new_orch [dir [client]]: another orchestrator window in the repo's main checkout, the agent started fresh; prints
# its pane. From a key binding (run-shell) there is no tty: the client is named, and its person gets the active
# provider; an agent that runs it gets its own kind (start_agent).
new_orch() {
    local root s pane agent cmd
    root=$(repo_root "${1:-.}") || die "not in a git repo"
    if [ -n "${2:-}" ]; then agent=$(provider); else agent=$(start_agent); fi
    cmd=$(agent_cmd "$root" new orchestrator "$agent")
    s=$(project "$root")
    pane=$(mux_create_orch "$s" "$root")
    mux_run "$pane" "$cmd"
    if [ -n "${2:-}" ]; then
        tmux switch-client -c "$2" -t "$pane" \; select-window -t "$pane"
    else
        mux_focus_new "$pane"
    fi
    echo "$pane"
}

# next_orch [session [window]]: goes to the session's next orchestrator window after the window, wrapping around.
next_orch() {
    local orchs next i
    mapfile -t orchs < <(mux_orchs "${1:-}")
    [ ${#orchs[@]} -gt 0 ] || return 0
    next=${orchs[0]}
    for i in "${!orchs[@]}"; do
        [ "${orchs[$i]}" = "${2:-}" ] && [ $((i + 1)) -lt ${#orchs[@]} ] && next=${orchs[$((i + 1))]}
    done
    tmux select-window -t "$next"
}
