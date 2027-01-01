#!/usr/bin/env bats
# tt wait and tt report: what an orchestrator's tasks do, for it to read when it waits.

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
    export TT_WAIT_FACTS=0 TT_WAIT_SETTLE=0 TT_WAIT_TICK=0.1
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
    # The orchestrator sent both their work, and has looked once: what came before isn't news.
    TMUX_PANE=$orch "$tt" send "$one" "go" >/dev/null 2>&1
    TMUX_PANE=$orch "$tt" send "$two" "go" >/dev/null 2>&1
    tick >/dev/null
}

teardown() {
    local pid
    pid=$(cut -d"$(printf '\037')" -f1 "$(wdir)/pid" 2>/dev/null) && kill "$pid" 2>/dev/null || true
    teardown_tt
}

# to <pane> <state> [said]: the pane's agent's hooks tell tt the state, having said that.
to() {
    jq -nc --arg s "claude-${1#%}" --arg m "${3:-}" '{session_id: $s, last_assistant_message: $m, tool_name: "Bash"}' |
        TMUX_PANE=$1 "$tt" state "$2"
}

# wdir: what the orchestrator's ($orch) tt wait keeps.
wdir() { echo "$XDG_RUNTIME_DIR/tt/wait/app/$(tag "$orch" @orch_id)"; }

# submitted <pane> <prompt>: the pane's agent takes a prompt in: its UserPromptSubmit hook.
submitted() {
    jq -nc --arg s "claude-${1#%}" --arg p "$2" '{session_id: $s, hook_event_name: "UserPromptSubmit", prompt: $p}' |
        TMUX_PANE=$1 "$tt" state working
}

# stop_hook <pane> [stop_hook_active] [agent]: the pane's agent ends its turn: its Stop hook, with what it prints.
stop_hook() {
    jq -nc --arg s "claude-${1#%}" --argjson a "${2:-false}" '{session_id: $s, stop_hook_active: $a}' |
        TMUX_PANE=$1 "$tt" state "done" "${3:-claude}"
}

# tick [orchestrator]: one pass of tt wait for the orchestrator ($orch); prints what it tells.
tick() { TMUX_PANE=${1:-$orch} "$tt" _wait-once; }

# notified <n>: whether there were n notifications.
notified() { [ "$(wc -l <"$tmp/notified")" -eq "$1" ]; }

# commit_in <task>: a commit on the task's branch.
commit_in() { git -C "$TT_WORKTREES/app/$1" commit -q --allow-empty -m work; }

# pr <task> <checks json> [draft] [mergeable]: the task's pull request, #7, at its HEAD, into main, with those checks.
pr() {
    jq -n --arg head "$(git -C "$TT_WORKTREES/app/$1" rev-parse HEAD)" --argjson checks "$2" \
        --argjson draft "${3:-true}" --arg mergeable "${4:-MERGEABLE}" \
        '{number: 7, state: "OPEN", isDraft: $draft, headRefOid: $head, statusCheckRollup: $checks,
            mergeable: $mergeable, baseRefName: "main"}' >"$tmp/pr.json"
}

failing='[{"name": "test", "status": "COMPLETED", "conclusion": "FAILURE", "detailsUrl": "https://ci/1"}]'

@test "a task asking is told, with its question and facts" {
    to "$one" "done" 'Two ways to do it.

Should the cache be per user?'
    run tick
    assert_output "one ($one) asks: Should the cache be per user? [0 commits ahead of main, no PR]"
}

@test "a task out of usage is told at once, with what the limit said" {
    jq -nc --arg s "claude-${one#%}" '{session_id: $s, error: "rate_limit", error_details: "resets 5pm"}' |
        TMUX_PANE=$one "$tt" state failed
    TT_WAIT_SETTLE=600 run tick
    assert_output "one ($one) out of usage: resets 5pm"
}

@test "a task stopping is told with its facts: commits ahead of its base, no PR" {
    commit_in one
    to "$one" "done"
    run tick
    assert_output "one ($one) stopped: 1 commit ahead of main, no PR"
}

@test "a pull request without checks is checks: none; failing ones are named" {
    commit_in two
    commit_in two
    pr two '[]'
    to "$two" "done"
    run tick
    assert_output "two ($two) stopped: 2 commits ahead of main, draft PR #7, checks: none"
    pr two "$failing"
    to "$two" working
    to "$two" "done"
    run tick
    assert_output "two ($two) stopped: 2 commits ahead of main, draft PR #7, checks: failing (test https://ci/1)"
}

@test "what happened meanwhile is told once, each pane's last change only" {
    to "$one" "done" 'Should I?'
    to "$one" working
    to "$one" "done"
    to "$two" "done" 'Which name?'
    run tick
    assert_line "two ($two) asks: Which name? [0 commits ahead of main, no PR]"
    assert_line "one ($one) stopped: 0 commits ahead of main, no PR"
    refute_output --partial "Should I?"
    run tick
    assert_output ""
}

@test "a stop that's what was last told isn't told again, unless work was sent since or the facts changed" {
    to "$one" "done"
    run tick
    assert_output "one ($one) stopped: 0 commits ahead of main, no PR"
    # Its person talking to it.
    to "$one" working
    to "$one" "done"
    run tick
    assert_output ""
    # Work from the orchestrator, a second after what it was told.
    sleep 1
    TMUX_PANE=$orch "$tt" send "$one" "and this" >/dev/null 2>&1
    to "$one" working
    to "$one" "done"
    run tick
    assert_output "one ($one) stopped: 0 commits ahead of main, no PR"
    commit_in one
    to "$one" working
    to "$one" "done"
    run tick
    assert_output "one ($one) stopped: 1 commit ahead of main, no PR"
}

@test "a task's report is told at once; its stop after it, with the same facts, isn't" {
    commit_in one
    TMUX_PANE=$one run "$tt" report "done: tests pass, PR next"
    assert_success
    TT_WAIT_SETTLE=600 run tick
    assert_output "one ($one) reports: done: tests pass, PR next [1 commit ahead of main, no PR]"
    to "$one" "done"
    TT_WAIT_SETTLE=0 run tick
    assert_output ""
}

@test "tt report outside a task's pane fails" {
    TMUX_PANE=$orch run "$tt" report "hi"
    assert_failure
    assert_output --partial "isn't one"
    run "$tt" report
    assert_failure
}

@test "older failing checks than HEAD say so" {
    pr one "$failing"
    commit_in one
    to "$one" "done"
    run tick
    assert_output --partial "checks: failing (test https://ci/1) (on an older commit: HEAD isn't pushed)"
}

@test "a task blocked past the limit gets its person notified once, and is told" {
    to "$two" blocked
    # tt state notifies first, when it turns blocked.
    eventually test -s "$tmp/notified"
    TT_WAIT_BLOCKED=0 run tick
    assert_output --partial "two ($two) has been blocked 0 min"
    TT_WAIT_BLOCKED=0 run tick
    assert_output ""
    eventually notified 2
    run cat "$tmp/notified"
    assert_line --index 1 --partial "two — ⚠ waiting on you|wants to use Bash"
}

@test "a task blocked under the limit isn't told" {
    to "$two" blocked
    TT_WAIT_BLOCKED=600 run tick
    assert_output ""
}

@test "a task that hasn't taken the work sent it past the limit is told once; with its hand-off unsent, how to send it" {
    # Its claude never shows a prompt: the hand-off stays unsent.
    TMUX_PANE=$orch "$tt" new -p 'fix it' three </dev/null >/dev/null 2>&1
    three=$(pane_of "$TT_WORKTREES/app/three")
    # Stopped without a word to its hooks since: the prompt never reached it.
    tmux set -p -t "$two" @agent_state "done"
    to "$one" "done"
    TT_WAIT_UNTAKEN=600 run tick
    assert_output "one ($one) stopped: 0 commits ahead of main, no PR"
    TT_WAIT_UNTAKEN=0 run tick
    assert_output "two ($two) hasn't taken the work sent it 0 min ago
three ($three) hasn't taken the work sent it 0 min ago; its hand-off was never submitted: if its prompt holds it, tt send $three <text> submits it, then the text"
    TT_WAIT_UNTAKEN=0 run tick
    assert_output ""
    # Sent again, it's told again.
    sleep 1
    TMUX_PANE=$orch "$tt" send "$two" "go on" >/dev/null 2>&1
    TT_WAIT_UNTAKEN=0 run tick
    assert_output "two ($two) hasn't taken the work sent it 0 min ago"
}

@test "checks changing on a stopped task's PR are told" {
    pr one '[{"name": "test", "status": "IN_PROGRESS", "conclusion": ""}]'
    to "$one" "done"
    run tick
    assert_output --partial "draft PR #7, checks: pending"
    pr one '[{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]'
    run tick
    assert_output "one ($one) PR changed, still stopped: 0 commits ahead of main, draft PR #7, checks: passing"
}

@test "a base that moves under a mergeable PR isn't told" {
    pr one '[]'
    run tick
    assert_output ""
    git -C "$tmp/app" commit -q --allow-empty -m moved
    run tick
    assert_output ""
}

@test "a PR that starts conflicting with its base is told once, to tasks at work too" {
    pr one '[]'
    tick >/dev/null
    pr one '[]' true CONFLICTING
    run tick
    # gh's stand-in has one PR, for any branch.
    assert_output "one ($one) PR #7 conflicts with main
two ($two) PR #7 conflicts with main"
    run tick
    assert_output ""
}

@test "GitHub still working out a conflict changes nothing; one resolved and back is told again" {
    pr one '[]' true CONFLICTING
    run tick
    assert_line "one ($one) PR #7 conflicts with main"
    pr one '[]' true UNKNOWN
    run tick
    assert_output ""
    pr one '[]' true CONFLICTING
    run tick
    assert_output ""
    pr one '[]'
    run tick
    assert_output ""
    pr one '[]' true CONFLICTING
    run tick
    assert_line "one ($one) PR #7 conflicts with main"
}

@test "a task stopping with a conflicting PR says so in its stop, not again" {
    pr one '[]' true CONFLICTING
    to "$one" "done"
    run tick
    assert_line "one ($one) stopped: 0 commits ahead of main, draft PR #7, checks: none, conflicts with main"
    refute_line "one ($one) PR #7 conflicts with main"
    run tick
    assert_output ""
}

@test "a closed PR, or gh failing, is no conflict" {
    pr one '[]' true CONFLICTING
    jq '.state = "CLOSED"' "$tmp/pr.json" >"$tmp/closed.json"
    mv "$tmp/closed.json" "$tmp/pr.json"
    run tick
    assert_output ""
    pr one '[]' true CONFLICTING
    touch "$tmp/gh.fails"
    run tick
    assert_output ""
}

@test "tt new records the task's base, which is what it's ahead of" {
    cd "$TT_WORKTREES/app/one"
    commit_in one
    TMUX_PANE=$orch "$tt" new three one </dev/null 2>/dev/null
    assert_equal "$(git config branch.three.ttBase) $(git config branch.one.ttBase)" "one main"
    three=$(pane_of "$TT_WORKTREES/app/three")
    agent_in "$three" working
    commit_in three
    to "$three" "done"
    run tick
    assert_output "three ($three) stopped: 1 commit ahead of one, no PR"
}

@test "a task tells only its own orchestrator: the one that last sent it work; none, no one" {
    orch2=$("$tt" orch new "$tmp/app" </dev/null)
    agent_in "$orch2"
    tick "$orch2" >/dev/null
    TMUX_PANE=$orch2 "$tt" send "$one" "mine now" >/dev/null 2>&1
    cd "$tmp/app"
    "$tt" new three </dev/null
    three=$(pane_of "$TT_WORKTREES/app/three")
    agent_in "$three" working
    to "$one" "done" 'Which one?'
    to "$two" "done" 'And this?'
    to "$three" "done" 'Anyone?'
    run tick "$orch2"
    assert_output "one ($one) asks: Which one? [0 commits ahead of main, no PR]"
    run tick
    assert_output "two ($two) asks: And this? [0 commits ahead of main, no PR]"
    tmux kill-pane -t "$orch2"
    to "$one" working
    to "$one" "done" 'Still?'
    run tick
    assert_output ""
}

@test "a stop that works on within the settle period never stopped; one that stays stopped is told" {
    commit_in one
    # Each background subagent that finishes: done, then working a second later.
    to "$one" "done"
    TT_WAIT_SETTLE=60 tick
    to "$one" working
    TT_WAIT_SETTLE=60 tick
    to "$one" "done"
    TT_WAIT_SETTLE=60 run tick
    assert_output ""
    TT_WAIT_SETTLE=0 run tick
    assert_output "one ($one) stopped: 1 commit ahead of main, no PR"
}

@test "a settled stop is told only while the task is still stopped" {
    to "$one" "done" 'Which way?'
    TT_WAIT_SETTLE=60 tick
    # Working again, its event not read yet.
    tmux set -p -t "$one" @agent_state working
    TT_WAIT_SETTLE=0 run tick
    assert_output ""
}

@test "the PR is looked up by its head branch in any state; gh failing is unknown, never no PR, and no change" {
    commit_in one
    pr one '[]'
    to "$one" "done"
    run tick
    assert_output "one ($one) stopped: 1 commit ahead of main, draft PR #7, checks: none"
    grep -qF "pr list --head one --state all --limit 1" "$tmp/gh.log"
    touch "$tmp/gh.fails"
    run tick
    assert_output ""
    commit_in one
    to "$one" working
    to "$one" "done"
    run tick
    assert_output "one ($one) stopped: 2 commits ahead of main, PR unknown (gh failed); last known: draft PR #7, checks: none"
}

@test "a question is told once, however many polls follow" {
    pr one '[{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]'
    to "$one" "done" 'Should I go ahead with 1-3?'
    run tick
    assert_output "one ($one) asks: Should I go ahead with 1-3? [0 commits ahead of main, draft PR #7, checks: passing]"
    pr one "$failing"
    run tick
    assert_output ""
}

@test "tt wait blocks until there's something, prints it and exits" {
    TMUX_PANE=$orch "$tt" wait >"$tmp/out" &
    pid=$!
    sleep 0.5
    kill -0 "$pid"
    to "$one" "done" 'Ready?'
    wait "$pid"
    assert_equal "$(cat "$tmp/out")" "one ($one) asks: Ready? [0 commits ahead of main, no PR]"
    test ! -e "$(wdir)/pid"
}

@test "one tt wait per orchestrator; another says so" {
    TMUX_PANE=$orch "$tt" wait >/dev/null &
    eventually test -s "$(wdir)/pid"
    TMUX_PANE=$orch run "$tt" wait
    assert_success
    assert_output --partial "tt wait already runs for $orch"
}

@test "tt wait with no task reporting to it exits 3; outside an orchestrator window it fails" {
    orch2=$("$tt" orch new "$tmp/app" </dev/null)
    agent_in "$orch2"
    TMUX_PANE=$orch2 run "$tt" wait
    assert_failure 3
    assert_output "no task reports to $orch2; nothing to wait for"
    TMUX_PANE=$one run "$tt" wait
    assert_failure
    assert_output --partial "isn't in an orchestrator window"
}

@test "an orchestrator's tt new, restore or send tags the task; without a tt wait running, it says how to hear" {
    "$tt" send "$one" "more" >/dev/null
    TMUX_PANE=$one run --separate-stderr "$tt" send "$two" "more"
    assert_equal "$stderr" ""
    TMUX_PANE=$orch run --separate-stderr "$tt" send "$one" "more"
    assert_output "$one: queued (it's working)"
    assert_equal "$stderr" "tt: $one reports to $orch; to hear from it, start tt wait as a background command (run_in_background)"
    assert_equal "$(tag "$one" @orch)" "$(tag "$orch" @orch_id)"
    TMUX_PANE=$orch "$tt" wait >/dev/null &
    eventually test -s "$(wdir)/pid"
    cd "$tmp/app"
    TMUX_PANE=$orch run --separate-stderr "$tt" new three </dev/null
    assert_success
    assert_equal "$stderr" ""
    assert_equal "$(tag "$(pane_of "$TT_WORKTREES/app/three")" @orch)" "$(tag "$orch" @orch_id)"
}

@test "a task an orchestrator restores reports to it" {
    "$tt" archive "$(window_of "$TT_WORKTREES/app/two")" 2>/dev/null
    TMUX_PANE=$orch "$tt" restore two </dev/null 2>/dev/null
    assert_equal "$(tag "$(pane_of "$TT_WORKTREES/app/two")" @orch)" "$(tag "$orch" @orch_id)"
}

@test "a task's questions while its person talks to it aren't told; once the orchestrator sends again, they are" {
    submitted "$one" "go"
    to "$one" "done" 'For the orchestrator?'
    run tick
    assert_output "one ($one) asks: For the orchestrator? [0 commits ahead of main, no PR]"
    submitted "$one" "let me try something"
    to "$one" "done" 'Which colour?'
    run tick
    assert_output ""
    TMUX_PANE=$orch "$tt" send "$one" "back to the plan" >/dev/null 2>&1
    submitted "$one" "back to the plan"
    to "$one" "done" 'Plan B?'
    run tick
    assert_output "one ($one) asks: Plan B? [0 commits ahead of main, no PR]"
}

@test "tt switch carrying a task on for its orchestrator is the orchestrator's prompt; for its person, theirs" {
    submitted "$one" "go"
    conversation "$TT_WORKTREES/app/one" "claude-${one#%}"
    "$tt" switch --force --now "$one" codex "$one" >/dev/null 2>&1
    assert_equal "$(tag "$one" @orch_pending)" 1
    submitted "$two" "go"
    submitted "$two" "my own idea"
    conversation "$TT_WORKTREES/app/two" "claude-${two#%}"
    "$tt" switch --force --now "$two" codex "$two" >/dev/null 2>&1
    assert_equal "$(tag "$two" @orch_pending)" ""
}

@test "an orchestrator's turn doesn't end while tasks report to it and no tt wait runs" {
    run stop_hook "$orch"
    assert_success
    assert_equal "$(jq -r .decision <<<"$output")" block
    assert_equal "$(jq -r .reason <<<"$output")" "Tasks report to you and no tt wait runs for you: start tt wait as a background command (run_in_background) before you end your turn."
    # Once a turn.
    run stop_hook "$orch" true
    assert_output ""
    TMUX_PANE=$orch "$tt" wait >/dev/null &
    eventually test -s "$(wdir)/pid"
    run stop_hook "$orch"
    assert_output ""
    # A task's own stop, and an orchestrator with no tasks, carry on as ever.
    run stop_hook "$one"
    assert_output ""
    orch2=$("$tt" orch new "$tmp/app" </dev/null)
    agent_in "$orch2"
    run stop_hook "$orch2"
    assert_output ""
}

@test "codex is told to wait in the foreground, with a timeout" {
    run stop_hook "$orch" false codex
    assert_equal "$(jq -r .reason <<<"$output")" "Tasks report to you and no tt wait runs for you: run tt wait --timeout 300 in the foreground (a 6-minute command timeout), again each time it prints that nothing came before you end your turn."
}

@test "tt wait --timeout exits once that long passed with nothing; a bad one is a usage error" {
    TMUX_PANE=$orch run "$tt" wait --timeout 0
    assert_success
    assert_output "nothing came in 0s; run tt wait again"
    TMUX_PANE=$orch run "$tt" wait --timeout soon
    assert_failure
    assert_output "tt: usage: tt wait [--timeout <seconds>]"
}

@test "tt wait ends, saying nothing, once its pane holds another conversation; one left from it doesn't count" {
    TMUX_PANE=$orch "$tt" wait >"$tmp/out" &
    pid=$!
    eventually test -s "$(wdir)/pid"
    tmux set -p -t "$orch" @agent_session another
    wait "$pid"
    assert_equal "$(cat "$tmp/out")" ""
    run stop_hook "$orch"
    assert_output ""
}

@test "an orchestrator made before ids gets one when it sends work" {
    tmux set -wu -t "$orch" @orch_id
    TMUX_PANE=$orch "$tt" send "$one" "go on" >/dev/null 2>&1
    test -n "$(tag "$orch" @orch_id)"
    assert_equal "$(tag "$one" @orch)" "$(tag "$orch" @orch_id)"
}
