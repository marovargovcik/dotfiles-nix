#!/usr/bin/env bats
# tt send and tt read: handing work to another pane, and seeing what it shows.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    pane=$(pane_of "$TT_WORKTREES/app/task")
}

teardown() {
    teardown_tt
}

@test "an idle agent gets the hand-off pasted and submitted" {
    agent_in "$pane"
    run "$tt" send "$pane" 'look at this'
    assert_success
    assert_output "$pane: sent"
    eventually shows "$pane" 'look at this'
}

@test "a working agent gets it queued" {
    agent_in "$pane" working
    run "$tt" send "$pane" 'and this'
    assert_output "$pane: queued (it's working)"
    eventually shows "$pane" 'and this'
}

# composer <pane> <line>: restarts the pane's claude as a TUI in bracketed-paste mode whose prompt shows the line;
# what's pasted in after it shows on lines of its own.
composer() {
    eventually runs "$1" claude
    tmux send-keys -t "$1" C-c
    eventually runs "$1" bash
    printf '%s' "$2" >"$tmp/composer"
    # shellcheck disable=SC2016 # expanded by the stub
    stub claude 'printf "\e[?2004h%s\n" "$(cat "'"$tmp"'/composer")"
exec -a claude bash -c "while IFS= read -r line; do printf \"%s\\n\" \"\$line\"; done"'
    tmux send-keys -t "$1" claude Enter
    agent_in "$1"
}

@test "a prompt holding its person's draft gets nothing, exit 4; once it's empty, or shows its placeholder, the hand-off" {
    composer "$pane" '❯ half a thought'
    run "$tt" send "$pane" 'look at this'
    assert_failure 4
    assert_output "tt: $pane has a draft in its prompt (its person typing); nothing sent, try again later"
    composer "$pane" $'\e[39m❯ \e[2mTry\e[0m \e[2m"write\e[0m \e[2ma\e[0m \e[2mtest"'
    run "$tt" send "$pane" 'look at this'
    assert_success
    eventually shows "$pane" 'look at this'
}

@test "a prompt showing a suggested next prompt, dim, gets the hand-off; typed text after the marker is a draft" {
    composer "$pane" $'\e[39m❯ \e[2mmerge #258'
    run "$tt" send "$pane" 'look at this'
    assert_success
    eventually shows "$pane" 'look at this'
    composer "$pane" $'\e[39m❯ merge #258'
    run "$tt" send "$pane" 'look at this'
    assert_failure 4
}

@test "a starting claude showing dim text in its prompt, a suggestion as when it resumes, gets the hand-off" {
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp/app")
    eventually runs "$shell" bash
    stub_composer claude $'❯ \e[2mmerge #258\e[0m'
    run "$tt" send "$shell" 'a long hand-off'
    assert_output "$shell: started claude"
    eventually test -f "$tmp/claude.input"
    assert_equal "$(cat "$tmp/claude.input")" 'a long hand-off'
}

@test "a prompt holding the pane's own hand-off, never submitted, gets it submitted, then the hand-off given" {
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp/app")
    eventually runs "$shell" bash
    stub_composer claude '❯ ' 1
    hook_on_submit
    tmux send-keys -t "$shell" claude Enter
    agent_in "$shell"
    # Its prompt drawn, once it takes pastes in.
    eventually shows "$shell" '❯'
    printf 'fix the login\nand its tests' >"$tmp/handoff"
    tmux set -p -t "$shell" @tt_handoff "$tmp/handoff"
    tmux load-buffer -b h "$tmp/handoff" \; paste-buffer -r -p -d -b h -t "$shell"
    eventually shows "$shell" '❯ fix the login'
    run "$tt" send "$shell" 'look at this'
    assert_success
    assert_output "$shell: submitted the hand-off that sat unsent in its prompt
$shell: queued (it's working)"
    assert_equal "$(cat "$tmp/claude.input")" $'fix the login\nand its tests'
    eventually test -f "$tmp/claude.input.2"
    assert_equal "$(cat "$tmp/claude.input.2")" 'look at this'
    assert_equal "$(tag "$shell" @tt_handoff)" ''
    [ ! -e "$tmp/handoff" ]
}

@test "a blocked agent gets nothing" {
    agent_in "$pane" blocked
    run "$tt" send "$pane" 'and this'
    assert_failure
    assert_output "tt: $pane is waiting on you; nothing sent"
}

@test "a shell starts claude on the hand-off, in its directory" {
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp/app")
    eventually runs "$shell" bash
    stub_composer claude '❯ '
    run "$tt" send "$shell" 'a long hand-off'
    assert_output "$shell: started claude"
    eventually test -f "$tmp/claude.input"
    assert_equal "$(cat "$tmp/claude.input")" 'a long hand-off'
}

@test "with codex active, a shell starts codex" {
    provider codex
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp/app")
    eventually runs "$shell" bash
    stub_composer codex '› Ask Codex to do anything'
    run "$tt" send "$shell" 'a hand-off'
    assert_output "$shell: started codex"
    eventually test -f "$tmp/codex.input"
    assert_equal "$(cat "$tmp/codex.input")" 'a hand-off'
}

@test "a codex pane gets the hand-off pasted and submitted" {
    # Once claude runs: before bash has set itself up, ctrl-c kills it, and the pane goes.
    eventually runs "$pane" claude
    tmux send-keys -t "$pane" C-c
    eventually runs "$pane" bash
    tmux send-keys -t "$pane" codex Enter
    agent_in "$pane" "" codex
    run "$tt" send "$pane" 'look at this'
    assert_output "$pane: sent"
    eventually shows "$pane" 'look at this'
}

@test "a pane running anything else gets nothing" {
    other=$(tmux new-window -d -P -F '#{pane_id}' -t keep: 'sleep 30')
    eventually runs "$other" sleep
    run "$tt" send "$other" 'hello'
    assert_failure
    assert_output "tt: $other is running sleep, not a shell; nothing sent"
}

@test "an agent that was killed leaves a shell, which starts claude" {
    agent_in "$pane" working
    tmux send-keys -t "$pane" C-d
    eventually runs "$pane" bash
    run "$tt" send "$pane" 'start over'
    assert_output "$pane: started claude"
}

@test "send refuses a missing pane or hand-off" {
    run "$tt" send %999 hello
    assert_failure
    run "$tt" send "$pane"
    assert_failure
    assert_output "tt: send needs a pane and a hand-off"
}

@test "read shows the pane without the blank lines after its output" {
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep:)
    # Typed before bash's prompt, the keys would echo above it and the output land after it.
    eventually shows "$shell" '$ '
    tmux send-keys -t "$shell" 'echo some output' Enter
    eventually shows "$shell" 'some output'
    run --keep-empty-lines "$tt" read "$shell"
    assert_success
    assert_equal "${lines[-2]}" 'some output'
    assert_regex "${lines[-1]}" '\$ $'
}

@test "run from a claude pane while codex is active, a shell starts claude" {
    provider codex
    agent_in "$pane"
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp/app")
    eventually runs "$shell" bash
    stub_composer claude '❯ '
    TMUX_PANE=$pane run "$tt" send "$shell" 'a hand-off'
    assert_output "$shell: started claude"
    eventually test -f "$tmp/claude.input"
    assert_equal "$(cat "$tmp/claude.input")" 'a hand-off'
}

@test "run from a codex pane while claude is active, a shell starts codex" {
    caller=$(agent_pane codex)
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$tmp/app")
    eventually runs "$shell" bash
    stub_composer codex '› Ask Codex to do anything'
    TMUX_PANE=$caller run "$tt" send "$shell" 'a hand-off'
    assert_output "$shell: started codex"
    eventually test -f "$tmp/codex.input"
    assert_equal "$(cat "$tmp/codex.input")" 'a hand-off'
}
