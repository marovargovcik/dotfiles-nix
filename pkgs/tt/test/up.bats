#!/usr/bin/env bats
# tt up reopens the agent panes that save recorded, each resuming its conversation, then every other worktree.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    task=$(pane_of "$TT_WORKTREES/app/task")
    orch=$(tmux display -p -t app:0 '#{pane_id}')
    open=$XDG_STATE_HOME/tt/open.tsv
}

teardown() {
    teardown_tt
}

# restart: a server that starts empty, as after a reboot.
restart() {
    stop_tmux
    start_tmux
    : >"$tmp/claude.log"
}

@test "save records each agent pane: session, kind, repo, role, task, directory, window name, conversations, orchestrator" {
    agent_in "$orch"
    agent_in "$task"
    tmux new-window -d -t keep: -n notes
    o=claude-${orch#%} t=claude-${task#%}
    run cat "$open"
    assert_output "$(printf '%s\t' app agent "$tmp/app" orchestrator '' "$tmp/app" orch "$o" claude "$o" '' "$tmp/t/$o" '' '' "$(tag "$orch" @orch_id)" '')
$(printf '%s\t' app agent "$tmp/app" '' task "$TT_WORKTREES/app/task" task "$t" claude "$t" '' "$tmp/t/$t" '' '' '' '')"
}

@test "up brings back an orchestrator's id and the tasks reporting to it, and tells it which came back" {
    agent_in "$orch"
    agent_in "$task" working
    TMUX_PANE=$orch "$tt" send "$task" "go" >/dev/null 2>&1
    printf '{"session_id": "claude-%s"}' "${task#%}" | TMUX_PANE=$task "$tt" state "done"
    id=$(tag "$orch" @orch_id)
    restart
    "$tt" up </dev/null
    assert_equal "$(tmux display -p -t app:0 '#{@orch_id}')" "$id"
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @orch)" "$id"
    eventually prompted claude "$tmp/app" "tt up: tmux came back"
    prompted claude "$tmp/app" "conversation: task. One that was working stopped there"
    prompted claude "$tmp/app" "Then start tt wait as a background command"
    run grep -F "$TT_WORKTREES/app/task$(printf '\t')" "$tmp/claude.log"
    refute_output --partial "tt up:"
}

@test "up gives no prompt to an orchestrator no task reports to" {
    agent_in "$orch"
    agent_in "$task"
    restart
    "$tt" up </dev/null
    eventually claude_ran "$tmp/app" "--resume claude-${orch#%}"
}

@test "up brings back the project session, its orchestrator and its tasks, each resuming its conversation" {
    agent_in "$orch"
    agent_in "$task"
    restart
    run "$tt" up </dev/null
    assert_success
    assert_equal "$(tmux list-windows -t app -F '#{window_name}:#{@role}:#{@task}:#{@task_path}')" "orch:orchestrator::
task::task:$TT_WORKTREES/app/task"
    assert_equal "$(tag app @repo)" "$tmp/app"
    eventually claude_ran "$tmp/app" "--resume claude-${orch#%}"
    eventually claude_ran "$TT_WORKTREES/app/task" "--resume claude-${task#%}"
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @agent_session)" "claude-${task#%}"
}

@test "with codex active, a pane that was on claude comes back on codex, with Claude's conversation for its next prompt" {
    agent_in "$task"
    provider codex
    restart
    "$tt" up </dev/null
    eventually codex_ran "$TT_WORKTREES/app/task" ''
    pickup=$(tag "$(window_of "$TT_WORKTREES/app/task")" @agent_pickup)
    [[ $pickup == "tt switch moved this pane from Claude Code to you"*"$tmp/t/claude-${task#%}"* ]]
    assert [ -n "$(tag "$(window_of "$TT_WORKTREES/app/task")" @agent_switched)" ]
}

@test "a pickup not yet given comes back whole, and goes with the next prompt; the record stays a line per pane" {
    agent_in "$orch"
    agent_in "$task"
    "$tt" switch codex "$task"
    pane=$(pane_of "$TT_WORKTREES/app/task")
    tmux set -p -t "$pane" @agent_pickup "$(tag "$pane" @agent_pickup)"$'\n\ta tab, a \ and é'
    pickup=$(tag "$pane" @agent_pickup)
    provider codex
    agent_in "$orch" "done"
    assert_equal "$(wc -l <"$open")" 2
    restart
    "$tt" up </dev/null
    pane=$(pane_of "$TT_WORKTREES/app/task")
    assert_equal "$(tag "$pane" @agent_pickup)" "$pickup"
    [[ $pickup == *$'\n\n    jq -c'* ]]
    run env TMUX_PANE="$pane" "$tt" state working codex <<<'{"session_id": "x1", "hook_event_name": "UserPromptSubmit"}'
    assert_equal "$(jq -r .hookSpecificOutput.additionalContext <<<"$output")" $'Your tt role is implementer. Follow the corresponding behavior in the shared tt instructions.\n\n'"$pickup"
    assert_equal "$(tag "$pane" @agent_pickup)" ""
    run grep task "$open"
    refute_output --partial "tt switch moved"
}

@test "when up moves the pane to the other agent, the pickup is from the agent it was on, not the one waiting" {
    agent_in "$task"
    "$tt" switch codex "$task"
    agent_in "$task" "" codex
    tmux set -p -t "$task" @agent_pickup "tt switch moved this pane from Claude Code to you, still waiting"
    agent_in "$orch"
    restart
    "$tt" up </dev/null
    eventually claude_ran "$TT_WORKTREES/app/task" "--resume claude-${task#%}"
    pickup=$(tag "$(window_of "$TT_WORKTREES/app/task")" @agent_pickup)
    [[ $pickup == "tt switch moved this pane from Codex to you"*"$tmp/t/codex-${task#%}"* ]]
    refute grep -q "still waiting" <<<"$pickup"
}

@test "a record from before codex, the session alone, still resumes in claude" {
    mkdir -p "${open%/*}"
    printf '%s\t' app agent "$tmp/app" '' task "$TT_WORKTREES/app/task" task >"$open"
    echo old-session >>"$open"
    conversation "$TT_WORKTREES/app/task" old-session
    restart
    "$tt" up </dev/null
    eventually claude_ran "$TT_WORKTREES/app/task" "--resume old-session"
}

@test "a record from before pickups still comes back, with its orchestrator" {
    agent_in "$orch"
    agent_in "$task"
    tmux set -w -t "$task" @orch "$(tag "$orch" @orch_id)"
    agent_in "$task" "done"
    cut -f1-16 "$open" >"$open.old" && mv "$open.old" "$open"
    restart
    "$tt" up </dev/null
    eventually claude_ran "$TT_WORKTREES/app/task" "--resume claude-${task#%}"
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @orch)" "$(tag "$(tmux display -p -t app:0 '#{pane_id}')" @orch_id)"
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @agent_pickup)" ""
}

@test "with no orchestrator recorded, the new session's orch resumes its newest conversation" {
    agent_in "$task"
    conversation "$tmp/app" newest
    restart
    "$tt" up </dev/null
    eventually claude_ran "$tmp/app" "--resume newest"
    eventually claude_ran "$TT_WORKTREES/app/task" "--resume claude-${task#%}"
}

@test "an agent outside the project sessions comes back in a session of the same name" {
    plain=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -n notes -c "$tmp" claude)
    agent_in "$plain"
    restart
    "$tt" up </dev/null
    assert_equal "$(tmux list-windows -t keep -F '#{window_name}' | tail -1)" notes
    eventually claude_ran "$tmp" "--resume claude-${plain#%}"
}

@test "a worktree whose window was closed comes back, whether its repo has a record or not" {
    git worktree add -q -b outside "$tmp/elsewhere/outside"
    git_repo lib
    "$tt" new fix </dev/null
    conversation "$TT_WORKTREES/lib/fix" newest
    agent_in "$orch"
    agent_in "$task"
    tmux kill-window -t "$(window_of "$TT_WORKTREES/app/task")"
    tmux kill-session -t lib
    agent_in "$orch" working
    run cat "$open"
    refute_output --partial /task
    refute_output --partial /lib
    restart
    run "$tt" up </dev/null
    assert_success
    assert_output ""
    assert_equal "$(tmux list-windows -t app -F '#{window_name}:#{@task_path}')" "orch:
outside:$tmp/elsewhere/outside
task:$TT_WORKTREES/app/task"
    assert_equal "$(tmux list-windows -t lib -F '#{window_name}:#{@task_path}')" "orch:
fix:$TT_WORKTREES/lib/fix"
    eventually claude_ran "$TT_WORKTREES/lib/fix" "--resume newest"
    # Again, as when tmux's config is read again: nothing opens twice.
    "$tt" up </dev/null
    assert_equal "$(tmux list-windows -a -F '#{@task_path}' | grep -c .)" 3
}

@test "with nothing recorded, the worktrees still come back" {
    rm -f "$open"
    restart
    "$tt" up </dev/null
    eventually claude_ran "$TT_WORKTREES/app/task" ''
    assert_equal "$(tmux list-windows -t app | wc -l)" 2
}

@test "what's left of a worktree no longer one gets no window, recorded or not" {
    agent_in "$task"
    git worktree remove "$TT_WORKTREES/app/task"
    mkdir -p "$TT_WORKTREES/app/task/build" "$TT_WORKTREES/gone/old"
    restart
    "$tt" up </dev/null
    assert_equal "$(window_of "$TT_WORKTREES/app/task")" ""
}

@test "panes switched to codex and never prompted are recorded, and come back with their conversations" {
    agent_in "$orch"
    agent_in "$task"
    "$tt" switch codex </dev/null
    eventually runs "$orch" codex
    eventually runs "$task" codex
    # Past the first minute, the agent running there keeps it in the record.
    tmux set -p -t "$orch" @agent_started 1 \; set -p -t "$task" @agent_started 1
    other=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp" claude)
    agent_in "$other"
    assert_equal "$(cut -f4,5,8,9,10 "$open")" "$(printf 'orchestrator\t\t\tcodex\tclaude-%s\n' "${orch#%}")
$(printf '\ttask\t\tcodex\tclaude-%s\n' "${task#%}")
$(printf '\t\tclaude-%s\tclaude\tclaude-%s\n' "${other#%}" "${other#%}")"
    restart
    "$tt" up </dev/null
    assert_equal "$(tmux list-windows -t app -F '#{window_name}:#{@agent}:#{@agent_session_claude}')" "orch:codex:claude-${orch#%}
task:codex:claude-${task#%}"
    "$tt" up </dev/null
    assert_equal "$(tmux list-panes -a -f '#{@agent}' | wc -l)" 3
    # And back on claude, on its own conversation.
    provider claude
    "$tt" switch claude "$(pane_of "$TT_WORKTREES/app/task")"
    eventually claude_ran "$TT_WORKTREES/app/task" "--resume claude-${task#%}"
}

@test "agents with no conversation at all each come back, once" {
    for _ in 1 2; do
        p=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp" codex)
        eventually runs "$p" codex
        tmux set -p -t "$p" @agent codex
    done
    provider codex
    agent_in "$orch"
    restart
    "$tt" up </dev/null
    "$tt" up </dev/null
    assert_equal "$(tmux list-panes -s -t keep -f '#{@agent}' | wc -l)" 2
}

@test "a shell its agent quit isn't recorded" {
    agent_in "$orch"
    printf '{"session_id": "claude-%s"}' "${orch#%}" | TMUX_PANE=$orch "$tt" state clear
    tmux send-keys -t "$orch" C-c
    eventually runs "$orch" bash
    agent_in "$task"
    assert_equal "$(cut -f5 "$open")" task
}

@test "a pane up moved to the other agent keeps the first one's conversation as that one's only" {
    agent_in "$orch"
    agent_in "$task"
    provider codex
    restart
    "$tt" up </dev/null
    pane=$(pane_of "$TT_WORKTREES/app/task")
    assert_equal "$(tag "$pane" @agent_session):$(tag "$pane" @agent_session_claude)" ":claude-${task#%}"
    "$tt" up </dev/null
    assert_equal "$(tmux list-windows -t app | wc -l)" 2
    agent_in "$(tmux display -p -t app:0 '#{pane_id}')" "" codex
    restart
    "$tt" up </dev/null
    eventually codex_ran "$TT_WORKTREES/app/task" ''
    run codex_ran "$TT_WORKTREES/app/task" "resume claude-${task#%}"
    assert_failure
}

@test "what's open already, and a worktree that's gone, stay as they are" {
    agent_in "$orch"
    agent_in "$task"
    tmux kill-window -t "$(window_of "$TT_WORKTREES/app/task")"
    git worktree remove "$TT_WORKTREES/app/task"
    "$tt" up </dev/null
    assert_equal "$(tmux list-windows -t app | wc -l)" 1
}

@test "a second up while one runs does nothing, and save leaves the record alone meanwhile" {
    agent_in "$orch"
    record=$(cat "$open")
    mkdir "$open.lock"
    agent_in "$task"
    assert_equal "$(cat "$open")" "$record"
    restart
    "$tt" up </dev/null
    assert_equal "$(tmux list-sessions -F '#{session_name}' | grep -vx tt-ui)" keep
}

@test "a lock left by a killed up expires after two minutes" {
    agent_in "$orch"
    restart
    mkdir "$open.lock"
    touch -d '3 minutes ago' "$open.lock"
    "$tt" up </dev/null
    eventually claude_ran "$tmp/app" "--resume claude-${orch#%}"
    assert [ ! -e "$open.lock" ]
}

@test "up with nothing recorded and no worktree starts tt ui's session alone" {
    rm -f "$open"
    git worktree remove "$TT_WORKTREES/app/task"
    restart
    run "$tt" up </dev/null
    assert_success
    assert_equal "$(tmux list-sessions -F '#{session_name}' | tr '\n' ' ')" "keep tt-ui "
}

@test "a server up starts with a project session runs from home: run from a directory deleted later, new panes still start" {
    agent_in "$orch"
    stop_tmux
    mkdir "$tmp/gone"
    (cd "$tmp/gone" && "$tt" up </dev/null)
    rm -rf "$tmp/gone"
    starts_in "$tmp/app"
}

@test "so does one up starts with a session for an agent outside the project sessions" {
    plain=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -n notes -c "$tmp" claude)
    agent_in "$plain"
    stop_tmux
    mkdir "$tmp/gone"
    (cd "$tmp/gone" && "$tt" up </dev/null)
    rm -rf "$tmp/gone"
    starts_in "$tmp/app"
}
