#!/usr/bin/env bats
# tt new: a worktree and a task window for the repo in $PWD, with claude started on the prompt.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
}

teardown() {
    teardown_tt
}

@test "a new branch gets a worktree, a task window in the repo's session and claude on the prompt" {
    stub_composer claude '❯ '
    local prompt=$'fix the login\nand its tests'
    run "$tt" new -p "$prompt" feat/login </dev/null
    assert_success
    path=$TT_WORKTREES/app/feat-login
    assert_output "$(tmux display -p -t "$(window_of "$path")" '#{pane_id}')"
    assert_equal "$(git -C "$path" branch --show-current)" feat/login
    assert_equal "$(tag "$(window_of "$path")" @task)" feat/login
    assert_equal "$(tag "$(window_of "$path")" window_name)" feat/login
    eventually test -f "$tmp/claude.input"
    assert_equal "$(cat "$tmp/claude.input")" "$prompt"
    grep -Fx "$path"$'\t' "$tmp/claude.args"
    saved=$(tag "$output" @tt_handoff)
    assert_equal "$(cat "$saved")" "$prompt"
    agent_in "$output" working
    eventually test ! -e "$saved"
}

@test "the repo's session comes first, tagged, with claude resuming in orch" {
    conversation "$tmp/app" 1111
    run "$tt" new feat/login </dev/null
    assert_success
    session=$(tmux list-sessions -F '#{session_name} #{@kind} #{@repo}' | grep -v '^keep')
    assert_equal "$session" "app agent $tmp/app"
    assert_equal "$(tmux list-windows -t app -F '#{window_name} #{@role}' | head -1)" "orch orchestrator"
    eventually claude_ran "$tmp/app" '--resume 1111'
    eventually claude_ran "$TT_WORKTREES/app/feat-login" ''
}

@test "with codex active, the task and a new repo session's orch start codex, orch resuming its newest" {
    provider codex
    stub_composer codex '› Ask Codex to do anything'
    mv "$tmp/bin/codex" "$tmp/codex-composer"
    # shellcheck disable=SC2016 # expanded by the stub
    stub codex 'while [ ! -f "$TT_WORKTREES/ready" ]; do sleep 0.1; done
exec "'"$tmp"'/codex-composer" "$@"'
    # tt new in a session of its own, which is killed once it returns, as the caller's execution environment reaps
    # its process group on exit. Its output goes to a file: what's left running would hold run's pipe open.
    # shellcheck disable=SC2016 # expanded by bash -c
    run timeout 5 setsid -f -w bash -c 'echo $$ >"$0"; exec "$@" </dev/null >"$0.out" 2>&1' \
        "$tmp/new.sid" "$tt" new -p 'fix the login' feat/login
    kill -KILL -- "-$(cat "$tmp/new.sid")" 2>/dev/null || true
    cat "$tmp/new.sid.out"
    assert_success
    touch "$TT_WORKTREES/ready"
    eventually test -f "$tmp/codex.input"
    assert_equal "$(cat "$tmp/codex.input")" 'fix the login'
    grep -F "$tmp/app"$'\tresume ' "$tmp/codex.args" | grep -F -- '--last'
    run -1 grep -F -- 'fix the login' "$tmp/codex.args"
    [ ! -e "$tmp/claude.log" ]
}

@test "an Enter the agent drops while it takes the paste in is sent again, until its hook confirms the prompt" {
    stub_composer claude '❯ ' 1
    hook_on_submit
    run "$tt" new -p 'fix the login' feat/login </dev/null
    assert_success
    saved=$(tag "$output" @tt_handoff)
    within 15 test -f "$tmp/claude.input"
    assert_equal "$(cat "$tmp/claude.input")" 'fix the login'
    eventually test ! -e "$saved"
    assert_equal "$(tag "$output" @tt_handoff)" ""
    assert_equal "$(tag "$output" @agent_state)" working
}

@test "a trust dialog keeps the hand-off pending" {
    provider codex
    stub_composer codex '› 1. Trust and continue'
    run "$tt" new -p 'fix the login' feat/login </dev/null
    assert_success
    eventually shows "$output" 'Trust and continue'
    sleep 2
    assert_equal "$(cat "$(tag "$output" @tt_handoff)")" 'fix the login'
    [ ! -e "$tmp/codex.input" ]
}

@test "a new branch starts from the given base, without tracking it" {
    git commit -q --allow-empty -m second
    git branch base HEAD~1
    run "$tt" new feat/x base </dev/null
    assert_success
    path=$TT_WORKTREES/app/feat-x
    assert_equal "$(git -C "$path" rev-parse HEAD)" "$(git rev-parse base)"
    run git -C "$path" rev-parse --abbrev-ref '@{upstream}'
    assert_failure
}

@test "the branch keeps its base by name: the one given, else the default branch" {
    git branch base
    "$tt" new feat/x base </dev/null
    "$tt" new feat/y </dev/null
    assert_equal "$(git config branch.feat/x.ttBase) $(git config branch.feat/y.ttBase)" "base main"
}

@test "an existing branch is checked out in the worktree" {
    git branch old
    run "$tt" new old </dev/null
    assert_success
    assert_equal "$(git -C "$TT_WORKTREES/app/old" branch --show-current)" old
    run git config branch.old.ttBase
    assert_failure
}

@test "a worktree that exists already is refused" {
    mkdir -p "$TT_WORKTREES/app/feat-x"
    run "$tt" new feat/x </dev/null
    assert_failure
    assert_output "tt: $TT_WORKTREES/app/feat-x already exists"
}

@test "outside a repo it refuses" {
    cd "$tmp"
    run "$tt" new feat/x </dev/null
    assert_failure
    assert_output "tt: not in a git repo"
}

@test "with no branch given or typed, nothing happens" {
    run "$tt" new <<<''
    assert_success
    assert_equal "$(tmux list-sessions -F '#{session_name}')" keep
}

@test "run from a claude pane while codex is active, the task starts claude" {
    provider codex
    caller=$(agent_pane claude)
    TMUX_PANE=$caller run "$tt" new feat/login </dev/null
    assert_success
    eventually claude_ran "$TT_WORKTREES/app/feat-login" ''
    run -1 grep -F "$TT_WORKTREES/app/feat-login" "$tmp/codex.log"
}

@test "run from a codex pane while claude is active, the task starts codex" {
    caller=$(agent_pane codex)
    TMUX_PANE=$caller run "$tt" new feat/login </dev/null
    assert_success
    eventually codex_ran "$TT_WORKTREES/app/feat-login" ''
    run -1 grep -F "$TT_WORKTREES/app/feat-login" "$tmp/claude.log"
}

@test "run from a pane that runs no agent, the task starts the active provider's" {
    provider codex
    caller=$(tmux display -p -t keep:0 '#{pane_id}')
    TMUX_PANE=$caller run "$tt" new feat/login </dev/null
    assert_success
    eventually codex_ran "$TT_WORKTREES/app/feat-login" ''
}
