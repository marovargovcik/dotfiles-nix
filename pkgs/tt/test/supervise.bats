#!/usr/bin/env bats
# tt supervise: what an orchestrator's tasks do, sent to it, and what holds in every repo, done by itself.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new one </dev/null
    "$tt" new two </dev/null
    one=$(pane_of "$TT_WORKTREES/app/one")
    two=$(pane_of "$TT_WORKTREES/app/two")
    orch=$(tmux display -p -t app:0 '#{pane_id}')
    agent_in "$orch"
    agent_in "$one" working
    agent_in "$two" working
    # The supervisor's pane, under the orchestrator's; each test runs its ticks by hand.
    sup=$(tmux split-window -d -P -F '#{pane_id}' -t app:0)
    export TT_SUPERVISE_FACTS=0
    # gh: the pull request in $tmp/pr.json, else none.
    # shellcheck disable=SC2016 # expanded by the stub
    stub gh '[ -f "'"$tmp"'/pr.json" ] || exit 1
jq -r "$(for a; do [ "$p" = --jq ] && echo "$a"; p=$a; done)" "'"$tmp"'/pr.json"'
}

teardown() {
    teardown_tt
}

# to <pane> <state> [said]: the pane's agent's hooks tell tt the state, having said that.
to() {
    jq -nc --arg s "claude-${1#%}" --arg m "${3:-}" '{session_id: $s, last_assistant_message: $m, tool_name: "Bash"}' |
        TMUX_PANE=$1 "$tt" state "$2"
}

# notified <n>: whether there were n notifications.
notified() { [ "$(wc -l <"$tmp/notified")" -eq "$1" ]; }

# tick: one pass of the supervisor.
tick() { TMUX_PANE=$sup "$tt" _supervise-tick >/dev/null; }

# commit_in <task>: a commit on the task's branch.
commit_in() { git -C "$TT_WORKTREES/app/$1" commit -q --allow-empty -m work; }

# pr <task> <checks json> [draft]: the task's pull request, #7, at its HEAD, with those checks.
pr() {
    jq -n --arg head "$(git -C "$TT_WORKTREES/app/$1" rev-parse HEAD)" --argjson checks "$2" \
        --argjson draft "${3:-true}" \
        '{number: 7, state: "OPEN", isDraft: $draft, headRefOid: $head, statusCheckRollup: $checks}' >"$tmp/pr.json"
}

failing='[{"name": "test", "status": "COMPLETED", "conclusion": "FAILURE", "detailsUrl": "https://ci/1"}]'

@test "a task asking goes to the orchestrator, with its question" {
    to "$one" "done" 'Two ways to do it.

Should the cache be per user?'
    tick
    eventually shows "$orch" "one ($one) asks: Should the cache be per user?"
}

@test "a task stopping goes to the orchestrator with its facts: commits ahead of its base, no PR" {
    commit_in one
    to "$one" "done"
    tick
    eventually shows "$orch" "one ($one) stopped: 1 commit ahead of main, no PR"
}

@test "a pull request without checks is checks: none" {
    commit_in two
    commit_in two
    pr two '[]'
    to "$two" "done"
    tick
    eventually shows "$orch" "two ($two) stopped: 2 commits ahead of main, draft PR #7, checks: none"
}

@test "what happened while it was down is picked up once, each pane's last change only" {
    to "$one" "done" 'Should I?'
    to "$one" working
    to "$one" "done"
    to "$two" "done" 'Which name?'
    tick
    eventually shows "$orch" "two ($two) asks: Which name?"
    run tmux capture-pane -p -J -t "$orch"
    assert_output --partial "one ($one) stopped"
    refute_output --partial "Should I?"
    tick
    sleep 1
    assert_equal "$(tmux capture-pane -p -J -t "$orch" | grep -c "asks: Which name?")" 1
}

@test "a task stopped with a failing check gets it; the third time running, the orchestrator is told" {
    pr one "$failing"
    to "$one" "done"
    tick
    eventually shows "$one" "Checks fail on PR #7: test https://ci/1"
    to "$one" working
    to "$one" "done"
    tick
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "one ($one)"
    to "$one" working
    to "$one" "done"
    tick
    eventually shows "$orch" "one ($one) stopped 3 times on the same failure: test https://ci/1"
}

@test "failing checks on an older commit than HEAD are only told, not sent" {
    pr one "$failing"
    commit_in one
    to "$one" "done"
    tick
    eventually shows "$orch" "checks: failing (on an older commit: HEAD isn't pushed)"
}

@test "a task blocked past the limit gets its person notified once, and the orchestrator told" {
    to "$two" blocked
    # tt state notifies first, when it turns blocked.
    eventually test -s "$tmp/notified"
    TT_SUPERVISE_BLOCKED=0 tick
    TT_SUPERVISE_BLOCKED=0 tick
    eventually notified 2
    sleep 1
    run cat "$tmp/notified"
    assert_line --index 1 --partial "two — ⚠ waiting on you|wants to use Bash"
    assert_equal "${#lines[@]}" 2
    eventually shows "$orch" "two ($two) has been blocked 0 min"
}

@test "a task blocked under the limit isn't told" {
    to "$two" blocked
    eventually test -s "$tmp/notified"
    : >"$tmp/notified"
    TT_SUPERVISE_BLOCKED=600 tick
    sleep 1
    run cat "$tmp/notified"
    assert_output ""
}

@test "checks changing on a stopped task's PR are told; a moved base too" {
    pr one '[{"name": "test", "status": "IN_PROGRESS", "conclusion": ""}]'
    to "$one" "done"
    tick
    eventually shows "$orch" "draft PR #7, checks: pending"
    pr one '[{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]'
    tick
    eventually shows "$orch" "one ($one) is done: 0 commits ahead of main, draft PR #7, checks: passing"
    git -C "$tmp/app" commit -q --allow-empty -m moved
    tick
    eventually shows "$orch" "its base main moved to"
}

@test "tt new records the task's base, which is what it's ahead of" {
    cd "$TT_WORKTREES/app/one"
    commit_in one
    "$tt" new three one </dev/null
    assert_equal "$(git config branch.three.ttBase) $(git config branch.one.ttBase)" "one main"
    three=$(pane_of "$TT_WORKTREES/app/three")
    agent_in "$three" working
    commit_in three
    to "$three" "done"
    tick
    eventually shows "$orch" "three ($three) stopped: 1 commit ahead of one, no PR"
}

@test "messages wait while the orchestrator is blocked" {
    tmux set -p -t "$orch" @agent_state blocked
    to "$one" "done" 'Which?'
    tick
    sleep 1
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "Which?"
    tmux set -p -t "$orch" @agent_state "done"
    tick
    eventually shows "$orch" "one ($one) asks: Which?"
}

@test "start opens it in a pane of the orch window once; tt up starts it again" {
    run "$tt" supervise start app
    assert_success
    pane=$output
    assert_equal "$(tag "$pane" window_id)" "$(tag "$orch" window_id)"
    eventually shows "$pane" "supervising app"
    run "$tt" supervise start app
    assert_output "a supervisor runs for app already"
    grep -qxF "$tmp/app" "$XDG_STATE_HOME/tt/supervised"
    tmux kill-pane -t "$pane"
    eventually test -z "$(tmux list-panes -a -F '#{pane_id}' | grep -xF "$pane")"
    "$tt" up
    eventually test "$(tmux list-panes -t "$(tag "$orch" window_id)" | wc -l)" -eq 3
}

@test "ctrl-c stops it for good" {
    pane=$("$tt" supervise start app)
    eventually shows "$pane" "supervising app"
    tmux send-keys -t "$pane" C-c
    eventually test ! -s "$XDG_STATE_HOME/tt/supervised"
}

@test "arguments it doesn't know, --help too, are a usage error, and start nothing" {
    for args in --help "start app extra" "start --help" "stop"; do
        # shellcheck disable=SC2086 # split on purpose
        TMUX_PANE=$sup run "$tt" supervise $args
        assert_failure 2
        assert_output "usage: tt supervise [start [session]]"
    done
    test ! -e "$XDG_RUNTIME_DIR/tt/supervise/app/pid"
}

@test "the loop refuses to run in an agent's pane" {
    TMUX_PANE=$orch run "$tt" supervise
    assert_failure
    assert_output "tt: supervise runs in a pane of its own: tt supervise start opens one"
    test ! -e "$XDG_RUNTIME_DIR/tt/supervise/app/pid"
}
