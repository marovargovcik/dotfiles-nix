#!/usr/bin/env bats
# tt ui's find rows, a tree of sessions, windows and panes with the agents' states, and its preview of a row's pane.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    task=$(pane_of "$TT_WORKTREES/app/task")
    orch=$(tmux display -p -t app:0 '#{pane_id}')
}

teardown() {
    teardown_tt
}

# plain: stdin without its colours, and without what a row holds out of sight for a search.
plain() { sed $'s/\033\\[[0-9;]*m//g; s/\t \\{1000\\}.*//'; }

# under <row id>: what the row holds out of sight, for a search to find.
under() { grep "^$1"$'\t' <<<"$output" | sed $'s/\033\\[[0-9;]*m//g' | grep -o ' \{1000\}.*' | sed 's/^ *//'; }

# rule <width>: a session row's rule.
rule() { printf '─%.0s' $(seq "$1"); }

@test "a session, its windows and the panes of a split one, as a tree, each with its most urgent state" {
    agent_in "$orch" "done"
    agent_in "$task" blocked
    # How long each has been in its state: two minutes, three hours.
    tmux set -p -t "$orch" @agent_since $(($(date +%s) - 120)) \; set -p -t "$task" @agent_since $(($(date +%s) - 10800))
    tmux select-pane -t "$task" -T '✳ Fix the login'
    shell=$(tmux split-window -d -P -F '#{pane_id}' -t "$task" -c "$tmp/app")
    eventually runs "$shell" bash
    run find_rows
    assert_success
    assert_equal "$(plain <<<"$output" | tr '\t' '|')" "$(tag app session_id)|⚠ app $(rule 37) 2 windows
$(tag app:0 window_id)|✓ ├─ 0 orch ◆     done 2m     app  app:0
$(tag app:1 window_id)|⚠ └─ 1 task task  blocked 3h  Fix the login  app:1
$task|⚠    ├─ .0        blocked 3h  Fix the login  app:1.0
$shell|     └─ .1        bash        app  app:1.1
$(tag keep session_id)|  keep $(rule 36) 1 window
$(tag keep:0 window_id)|  └─ 0 bash       bash        home  keep:0"
}

@test "a session's row, and a split window's, hold what's under them out of sight, so a search keeps them" {
    tmux select-pane -t "$task" -T '✳ Fix the login'
    shell=$(tmux split-window -d -P -F '#{pane_id}' -t "$task" -c "$tmp/app")
    eventually runs "$shell" bash
    run find_rows
    assert_success
    under "$(tag app session_id)" | grep -qF 'Fix the login  app:1.0'
    under "$(tag app session_id)" | grep -qF '└─ .1        bash    app  app:1.1'
    under "$(tag app:1 window_id)" | grep -qF '└─ .1        bash    app  app:1.1'
    assert_equal "$(under "$(tag app:0 window_id)")" ""
    assert_equal "$(under "$shell")" ""
    under "$(tag keep session_id)" | grep -qF 'home  keep:0'
}

@test "what a row holds out of sight is a field per row under it" {
    shell=$(tmux split-window -d -P -F '#{pane_id}' -t "$task" -c "$tmp/app")
    run find_rows
    assert_equal "$(grep "^$(tag app session_id)" <<<"$output" | awk -F'\t' '{ print NF }')" 6
}

@test "a window's name is shown whole, however long" {
    tmux rename-window -t app:1 admin/ove-171-ban-the-syntactic-scala-style-rules-with
    run find_rows
    assert_success
    plain <<<"$output" | grep -q '└─ 1 admin/ove-171-ban-the-syntactic-scala-style-rules-with task '
}

@test "the icons: red blocked, green done and not looked at, yellow working, dim done and seen" {
    agent_in "$task" working
    run find_rows
    assert_line --index 2 --partial $'\033[33m…\033[0m └─ 1'
    TMUX_PANE=$task "$tt" state "done" <<<"{\"session_id\": \"claude-${task#%}\"}"
    run find_rows
    assert_line --index 2 --partial $'\033[32m✓\033[0m └─ 1'
    tmux set -p -t "$task" @agent_seen 1
    run find_rows
    assert_line --index 2 --partial $'\033[2m✓\033[0m └─ 1'
}

@test "an agent asking a question: a magenta ? until looked at, then a dim one; above done, below blocked" {
    agent_in "$task" asking
    agent_in "$orch" "done"
    run find_rows
    assert_line --index 0 --partial $'\033[1;35m?\033[0m \033[1m'app
    assert_line --index 2 --partial $'\033[1;35m?\033[0m └─ 1'
    tmux set -p -t "$task" @agent_seen 1
    run find_rows
    assert_line --index 2 --partial $'\033[2m?\033[0m └─ 1'
    assert_line --index 0 --partial $'\033[32m✓\033[0m \033[1m'app
}

@test "an agent out of usage: a red ⊘, below blocked, above asking" {
    agent_in "$task" limited
    agent_in "$orch" asking
    run find_rows
    assert_line --index 0 --partial $'\033[31m⊘\033[0m \033[1m'app
    assert_line --index 2 --partial $'\033[31m⊘\033[0m └─ 1'
    TMUX_PANE=$orch "$tt" state blocked <<<"{\"session_id\": \"claude-${orch#%}\"}"
    run find_rows
    assert_line --index 0 --partial $'\033[31m⚠\033[0m \033[1m'app
}

@test "a task's pull request, from its window's tag, in a column of its own" {
    eventually runs "$task" claude
    eventually runs "$orch" claude
    tmux set -w -t app:1 @tt_pr '482 draft fail changes'
    run find_rows
    assert_success
    assert_line --index 2 --partial $'\033[2m#482 draft\033[0m \033[31m✗\033[0m \033[31mchanges requested\033[0m  task'
    # The other windows' rows leave the column blank.
    plain <<<"$output" | grep -q '├─ 0 orch ◆     claude   *app  app:0'
}

@test "the preview of a pane is what it shows, without the blank lines below" {
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep:)
    # Typed before bash's prompt, the keys would echo above it and the output land after it.
    eventually shows "$shell" '$ '
    tmux send-keys -t "$shell" 'echo previewed' Enter
    eventually shows "$shell" previewed
    run --keep-empty-lines "$tt" _preview "$shell"
    assert_equal "${lines[-2]}" previewed
}

@test "the preview of a split window stacks its panes, each under a tag" {
    shell=$(tmux split-window -d -P -F '#{pane_id}' -t "$task" -c "$tmp/app")
    eventually runs "$task" claude
    eventually runs "$shell" bash
    FZF_PREVIEW_LINES=10 FZF_PREVIEW_COLUMNS=30 run --keep-empty-lines "$tt" _preview "$(tag "$task" window_id)"
    assert_equal "$(plain <<<"$output" | grep -c 'app:1')" 2
    assert_line --index 0 --partial ' app:1.0  claude  task  ◀ ac'
    assert_line --index 5 --partial ' app:1.1  bash  app '
}

@test "ctrl-o opens the pull request of the branch checked out in the row's pane" {
    # shellcheck disable=SC2016 # expanded by the stub
    stub gh 'echo "$PWD $*" >"'"$tmp"'/gh.log"'
    run "$tt" _pr "$task"
    assert_success
    eventually grep -qxF "$TT_WORKTREES/app/task pr view --web" "$tmp/gh.log"
}

@test "with no pull request, ctrl-o says so instead" {
    # shellcheck disable=SC2016 # expanded by the stub
    stub tmux 'echo "$*" >>"'"$tmp"'/tmux.log"; exec '"$(command -v tmux)"' "$@"'
    run "$tt" _pr "$task"
    assert_success
    eventually grep -qF "display-message tt: no pull request for task" "$tmp/tmux.log"
}
