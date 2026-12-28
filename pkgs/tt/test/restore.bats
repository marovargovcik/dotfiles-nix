#!/usr/bin/env bats
# tt restore: an archived task's worktree back at the same path, claude resuming its conversation.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    for branch in nux-12-login nux-34-signup; do
        "$tt" new "$branch" </dev/null
        conversation "$TT_WORKTREES/app/$branch" "id-$branch"
        "$tt" archive "$(window_of "$TT_WORKTREES/app/$branch")" 2>/dev/null
    done
}

teardown() {
    teardown_tt
}

@test "the task whose branch has the key comes back, resuming its conversation on the prompt" {
    run "$tt" restore -p 'carry on' NUX-12 </dev/null
    assert_success
    path=$TT_WORKTREES/app/nux-12-login
    assert_output "$(tmux display -p -t "$(window_of "$path")" '#{pane_id}')"
    assert_equal "$(git -C "$path" branch --show-current)" nux-12-login
    eventually claude_ran "$path" '--resume id-nux-12-login carry on'
    run cut -f3 "$XDG_STATE_HOME/tt/archive.tsv"
    assert_output nux-34-signup
}

@test "a task archived on codex comes back on codex, resuming its own conversation" {
    "$tt" new nux-56-codex </dev/null
    path=$TT_WORKTREES/app/nux-56-codex
    provider codex
    agent_in "$(pane_of "$path")"
    "$tt" switch codex "$(pane_of "$path")" >/dev/null
    agent_in "$(pane_of "$path")" "" codex
    sid=$(tag "$(pane_of "$path")" @agent_session_codex)
    "$tt" archive "$(window_of "$path")" 2>/dev/null
    run "$tt" restore -p 'carry on' NUX-56 </dev/null
    assert_success
    eventually codex_ran "$path" "resume $sid carry on"
}

@test "a task archived on codex before its first prompt comes back on a new conversation, its pickup still waiting" {
    "$tt" new nux-78-early </dev/null
    path=$TT_WORKTREES/app/nux-78-early
    conversation "$path" claudes
    provider codex
    agent_in "$(pane_of "$path")"
    "$tt" switch codex "$(pane_of "$path")" >/dev/null
    pickup=$(tag "$(pane_of "$path")" @agent_pickup)
    "$tt" archive "$(window_of "$path")" 2>/dev/null
    : >"$tmp/codex.log"
    "$tt" restore NUX-78 </dev/null
    eventually codex_ran "$path" ""
    assert_equal "$(tag "$(pane_of "$path")" @agent_pickup)" "$pickup"
    [ -n "$pickup" ]
}

@test "a key matches a whole segment of the branch only" {
    run "$tt" restore NUX-1 </dev/null
    assert_failure
    assert_output "tt: nothing archived matches NUX-1"
}

@test "with no key it refuses" {
    run "$tt" restore </dev/null
    assert_failure
    assert_output "tt: restore [-p prompt] <key>; tt ui's restore tab picks one"
}

@test "with nothing archived it refuses" {
    rm "$XDG_STATE_HOME/tt/archive.tsv"
    run "$tt" restore NUX-12 </dev/null
    assert_failure
    assert_output "tt: nothing archived"
}

@test "run from a claude pane while codex is active, claude resumes the task" {
    provider codex
    caller=$(agent_pane claude)
    TMUX_PANE=$caller run "$tt" restore -p 'carry on' NUX-12 </dev/null
    assert_success
    eventually claude_ran "$TT_WORKTREES/app/nux-12-login" '--resume id-nux-12-login carry on'
}

@test "run from a codex pane while claude is active, codex takes the task over" {
    caller=$(agent_pane codex)
    TMUX_PANE=$caller run "$tt" restore -p 'carry on' NUX-12 </dev/null
    assert_success
    eventually prompted codex "$TT_WORKTREES/app/nux-12-login" 'carry on'
}

@test "run outside an agent pane while codex is active, codex takes the task over" {
    provider codex
    run "$tt" restore -p 'carry on' NUX-12 </dev/null
    assert_success
    eventually prompted codex "$TT_WORKTREES/app/nux-12-login" 'carry on'
}
