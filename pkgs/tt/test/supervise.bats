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
    export TT_SUPERVISE_FACTS=0 TT_SUPERVISE_SETTLE=0
    # gh pr list: the pull request in $tmp/pr.json, else none; fails while $tmp/gh.fails is there. Its arguments go to
    # $tmp/gh.log.
    cat >"$tmp/bin/gh" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$tmp/gh.log"
[ ! -e "$tmp/gh.fails" ] || exit 1
for a; do [ "\$p" = --jq ] && q=\$a; p=\$a; done
{ jq -s . "$tmp/pr.json" 2>/dev/null || echo "[]"; } | jq -r "\$q"
EOF
    chmod +x "$tmp/bin/gh"
    # systemd-run: the unit's name and command to $tmp/units, the command run in the background, as the service.
    # shellcheck disable=SC2016 # expanded by the stub
    stub systemd-run 'echo "$*" >>"'"$tmp"'/units"
while [[ $1 == -* ]]; do [ "$1" != -E ] || shift; shift; done
setsid -f "$@" >>"'"$tmp"'/journal" 2>&1 </dev/null'
}

teardown() {
    local pid
    pid=$(cat "$XDG_RUNTIME_DIR/tt/supervise/app/pid" 2>/dev/null) && kill "$pid" 2>/dev/null || true
    teardown_tt
}

# to <pane> <state> [said]: the pane's agent's hooks tell tt the state, having said that.
to() {
    jq -nc --arg s "claude-${1#%}" --arg m "${3:-}" '{session_id: $s, last_assistant_message: $m, tool_name: "Bash"}' |
        TMUX_PANE=$1 "$tt" state "$2"
}

# notified <n>: whether there were n notifications.
notified() { [ "$(wc -l <"$tmp/notified")" -eq "$1" ]; }

# tick: one pass of the supervisor; each test runs its ticks by hand.
tick() { "$tt" _supervise-tick app >/dev/null; }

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

@test "a task out of usage goes to the orchestrator at once, with what the limit said" {
    export TT_SUPERVISE_SETTLE=600
    jq -nc --arg s "claude-${one#%}" '{session_id: $s, error: "rate_limit", error_details: "resets 5pm"}' |
        TMUX_PANE=$one "$tt" state failed
    tick
    eventually shows "$orch" "one ($one) out of usage: resets 5pm"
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
    sleep 1
    run tmux capture-pane -p -J -t "$orch"
    assert_output --partial "one ($one) stopped"
    refute_output --partial "Should I?"
    # Nothing more: the next tick sends nothing.
    before=$output
    tick
    sleep 1
    assert_equal "$(tmux capture-pane -p -J -t "$orch")" "$before"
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
    eventually shows "$orch" "one ($one) PR changed, still stopped: 0 commits ahead of main, draft PR #7, checks: passing"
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
@test "arguments it doesn't know, --help too, are a usage error, and start nothing" {
    for args in "" --help "start app extra" "start --help" "status --help" stop; do
        # shellcheck disable=SC2086 # split on purpose
        run "$tt" supervise $args
        assert_failure 2
        assert_output "usage: tt supervise <start|status> [session]"
    done
    test ! -e "$tmp/units"
}

# not <command...>: whether the command fails.
not() { ! "$@"; }

# supervising: whether the session's supervisor runs.
supervising() { kill -0 "$(cat "$XDG_RUNTIME_DIR/tt/supervise/app/pid" 2>/dev/null)" 2>/dev/null; }

@test "start runs it as a service with no pane, once; status says so, and what each task reports to" {
    panes=$(tmux list-panes -a | wc -l)
    run "$tt" supervise start app
    assert_output "started tt-supervise-app"
    assert_equal "$(cat "$tmp/units")" "$(grep -o -- '--user --quiet --collect --unit=tt-supervise-app --slice=tt.slice' "$tmp/units")$(grep -o ' -E .*' "$tmp/units")"
    grep -qF -- " _supervise app" "$tmp/units"
    eventually supervising
    eventually grep -qxF "supervising app" "$tmp/journal"
    assert_equal "$(tmux list-panes -a | wc -l)" "$panes"
    run "$tt" supervise start app
    assert_output "tt-supervise-app runs already"
    assert_equal "$(wc -l <"$tmp/units")" 1
    run "$tt" supervise status app
    assert_success
    assert_line --index 0 --partial "tt-supervise-app: running (pid "
    assert_line --index 0 --partial "journalctl --user -u tt-supervise-app"
    assert_line "one ($one) working → $orch"
    assert_line "two ($two) working → $orch"
}

@test "status without one says how to start it, and fails" {
    run "$tt" supervise status app
    assert_failure
    assert_line --index 0 "tt-supervise-app: not running; tt supervise start starts it"
}

@test "it ends with its session" {
    "$tt" supervise start app
    eventually supervising
    tmux kill-session -t app
    eventually not supervising
}

@test "tt up starts it again for a session with tasks" {
    "$tt" up
    eventually supervising
    grep -qF "unit=tt-supervise-app" "$tmp/units"
}

@test "an orchestrator's tt new, restore or send starts it, quietly when it runs; others' don't" {
    "$tt" send "$one" "more" >/dev/null
    TMUX_PANE=$one "$tt" send "$two" "more" >/dev/null
    test ! -e "$tmp/units"
    TMUX_PANE=$orch run --separate-stderr "$tt" send "$one" "more"
    assert_output "$one: queued (it's working)"
    assert_equal "$stderr" "tt: started tt-supervise-app"
    eventually supervising
    TMUX_PANE=$orch run --separate-stderr "$tt" new three </dev/null
    assert_success
    assert_equal "$stderr" ""
    assert_equal "$(wc -l <"$tmp/units")" 1
}

@test "a task reports to the orchestrator that started it, of several; one gone, to the first" {
    orch2=$("$tt" orch new "$tmp/app" </dev/null)
    agent_in "$orch2"
    cd "$tmp/app"
    TMUX_PANE=$orch2 "$tt" new three </dev/null
    three=$(pane_of "$TT_WORKTREES/app/three")
    agent_in "$three" working
    assert_equal "$(tag "$three" @orch)" "$orch2"
    to "$three" "done" 'Which one?'
    to "$one" "done" 'And this?'
    tick
    eventually shows "$orch2" "three ($three) asks: Which one?"
    eventually shows "$orch" "one ($one) asks: And this?"
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "Which one?"
    tmux kill-pane -t "$orch2"
    to "$three" working
    to "$three" "done" 'Still?'
    tick
    eventually shows "$orch" "three ($three) asks: Still?"
}

@test "sending a task work from another orchestrator moves its reports there" {
    orch2=$("$tt" orch new "$tmp/app" </dev/null)
    agent_in "$orch2"
    TMUX_PANE=$orch2 "$tt" send "$one" "take this" >/dev/null
    to "$one" "done" 'Done how?'
    tick
    eventually shows "$orch2" "one ($one) asks: Done how?"
}

@test "a task an orchestrator restores reports to it" {
    "$tt" archive "$(window_of "$TT_WORKTREES/app/two")" 2>/dev/null
    TMUX_PANE=$orch "$tt" restore two </dev/null 2>/dev/null
    assert_equal "$(tag "$(pane_of "$TT_WORKTREES/app/two")" @orch)" "$orch"
    eventually supervising
}

@test "a task that stops and works on within the settle period never stopped; one that stays stopped is told" {
    commit_in one
    # Each background subagent that finishes: done, then working a second later.
    to "$one" "done"
    TT_SUPERVISE_SETTLE=60 tick
    to "$one" working
    TT_SUPERVISE_SETTLE=60 tick
    to "$one" "done"
    TT_SUPERVISE_SETTLE=60 tick
    to "$one" working
    TT_SUPERVISE_SETTLE=60 tick
    to "$one" "done"
    TT_SUPERVISE_SETTLE=60 tick
    sleep 1
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "one ($one)"
    TT_SUPERVISE_SETTLE=0 tick
    eventually shows "$orch" "one ($one) stopped: 1 commit ahead of main, no PR"
}

@test "a settled stop is told only while the task is still stopped" {
    to "$one" "done" 'Which way?'
    TT_SUPERVISE_SETTLE=60 tick
    # Working again, its event not read yet.
    tmux set -p -t "$one" @agent_state working
    TT_SUPERVISE_SETTLE=0 tick
    sleep 1
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "Which way?"
}

@test "the PR is looked up by its head branch in any state; gh failing is unknown, never no PR, and no change" {
    commit_in one
    pr one '[]'
    to "$one" "done"
    tick
    eventually shows "$orch" "one ($one) stopped: 1 commit ahead of main, draft PR #7, checks: none"
    grep -qF "pr list --head one --state all --limit 1" "$tmp/gh.log"
    touch "$tmp/gh.fails"
    tick
    tick
    sleep 1
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "no PR"
    refute_output --partial "is done"
    # Stopped again while gh fails: what was last known, marked so.
    to "$one" working
    to "$one" "done"
    tick
    eventually shows "$orch" "one ($one) stopped: 1 commit ahead of main, PR unknown (gh failed); last known: draft PR #7, checks: none"
    rm "$tmp/gh.fails"
    tick
    sleep 1
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "is done"
}

@test "a question is told once, in one wording, with the facts, however many polls follow" {
    commit_in one
    commit_in one
    pr one '[{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]'
    to "$one" "done" 'Should I go ahead with 1-3?'
    tick
    eventually shows "$orch" "one ($one) asks: Should I go ahead with 1-3? [2 commits ahead of main, draft PR #7, checks: passing]"
    sleep 1
    before=$(tmux capture-pane -p -J -t "$orch")
    tick
    # Checks failing meanwhile change nothing: the question stands.
    pr one "$failing"
    tick
    tick
    sleep 1
    assert_equal "$(tmux capture-pane -p -J -t "$orch")" "$before"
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

# submitted <pane> <prompt>: the pane's agent takes a prompt in: its UserPromptSubmit hook.
submitted() {
    jq -nc --arg s "claude-${1#%}" --arg p "$2" '{session_id: $s, hook_event_name: "UserPromptSubmit", prompt: $p}' |
        TMUX_PANE=$1 "$tt" state working
}

@test "a task its person types into is told of like any other: its questions, its stops, its failing checks" {
    to "$one" "done"
    submitted "$one" "Drop it: close the PR and cancel the tickets"
    to "$one" "done" 'Should I go ahead with 1-3?'
    tick
    eventually shows "$orch" "one ($one) asks: Should I go ahead with 1-3? [0 commits ahead of main, no PR]"
    run "$tt" supervise status app
    assert_line "one ($one) asking → $orch"
    submitted "$one" "I'll take it from here"
    commit_in one
    pr one "$failing"
    to "$one" "done"
    tick
    eventually shows "$one" "Checks fail on PR #7: test https://ci/1."
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "took"
}

@test "what goes to a task whose prompt holds its person's draft waits until the draft is gone" {
    composer "$one" '❯ half a thought'
    commit_in one
    pr one "$failing"
    to "$one" "done"
    tick
    tick
    sleep 1
    run tmux capture-pane -p -J -t "$one"
    refute_output --partial "Checks fail"
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "one ($one)"
    composer "$one" '❯ Try "fix lint errors"'
    tick
    eventually shows "$one" "Checks fail on PR #7: test https://ci/1."
}

@test "a draft's task that works again drops what waited: its next stop is told afresh" {
    composer "$one" '❯ half a thought'
    commit_in one
    pr one "$failing"
    to "$one" "done"
    tick
    test -f "$XDG_RUNTIME_DIR/tt/supervise/app/one.resend"
    to "$one" working
    tick
    run test -f "$XDG_RUNTIME_DIR/tt/supervise/app/one.resend"
    assert_failure
}

@test "messages wait while the orchestrator's prompt holds its person's draft" {
    composer "$orch" '❯ a thought of my own'
    to "$one" "done"
    tick
    sleep 1
    run tmux capture-pane -p -J -t "$orch"
    refute_output --partial "one ($one) stopped"
    composer "$orch" '❯ '
    tick
    eventually shows "$orch" "one ($one) stopped: 0 commits ahead of main, no PR"
}
