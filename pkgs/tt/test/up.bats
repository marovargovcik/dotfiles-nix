#!/usr/bin/env bats
# tt up reopens the agent panes that save recorded, each resuming its conversation.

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
    assert_output "$(printf '%s\t' app agent "$tmp/app" orchestrator '' "$tmp/app" orch "$o" claude "$o" '' "$tmp/t/$o" '' '' "$(tag "$orch" @orch_id)")
$(printf '%s\t' app agent "$tmp/app" '' task "$TT_WORKTREES/app/task" task "$t" claude "$t" '' "$tmp/t/$t" '' '' '')"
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

@test "a record from before codex, the session alone, still resumes in claude" {
    mkdir -p "${open%/*}"
    printf '%s\t' app agent "$tmp/app" '' task "$TT_WORKTREES/app/task" task >"$open"
    echo old-session >>"$open"
    conversation "$TT_WORKTREES/app/task" old-session
    restart
    "$tt" up </dev/null
    eventually claude_ran "$TT_WORKTREES/app/task" "--resume old-session"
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

@test "up with nothing recorded starts tt ui's session alone" {
    rm -f "$open"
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
