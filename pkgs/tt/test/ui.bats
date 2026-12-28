#!/usr/bin/env bats
# tt ui: the pickers as tabs of one fzf that keeps running in a hidden session; find's codes, the tabs' rows and what
# enter does on each.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    task=$(pane_of "$TT_WORKTREES/app/task")
    # A short path, for fzf's socket in it, as for tmux's.
    export TMPDIR=$TMUX_TMPDIR
    tmux set-environment -g TMPDIR "$TMPDIR"
    ui=$TMPDIR/tt-$UID
}

teardown() {
    teardown_tt
}

# plain: stdin without its colours.
plain() { sed $'s/\033\\[[0-9;]*m//g'; }

# ui_session: the session tt ui runs in, here a plain one, tagged with the client and pane it was opened from.
ui_session() {
    tmux new-session -d -s tt-ui \; set -t =tt-ui: @tt_ui_client /dev/pts/99 \; set -t =tt-ui: @tt_ui_pane "$task"
}

# tab <name>: makes it the tab fzf shows.
tab() {
    mkdir -p "$ui"
    echo "$1" >"$ui/ui.tab"
}

# logged_tmux: tmux, logging each call's arguments to $tmp/tmux.log.
logged_tmux() {
    # shellcheck disable=SC2016 # expanded by the stub
    stub tmux 'echo "$*" >>"'"$tmp"'/tmux.log"; exec '"$(command -v tmux)"' "$@"'
}

# ask <path>: what fzf's state says at the path, such as .totalCount, asked on its socket.
ask() { curl -s --unix-socket "$ui/ui.sock" http://localhost | jq -r "$1"; }

# says <path> <value>: whether fzf's state has the value at the path.
says() { [ "$(ask "$1")" = "$2" ]; }

# listed: whether fzf lists as many rows as find has.
listed() { says .totalCount "$(find_rows | wc -l | tr -d ' ')"; }

# searching: whether find shows its search input, which / shows once it has unbound the codes.
searching() { tmux capture-pane -p -t tt-ui | head -1 | grep -q "^/ "; }

# order_is <sessions>: whether tt order lists the sessions, on one line.
order_is() { [ "$("$tt" order | tr '\n' ' ')" = "$1" ]; }

@test "find's rows each have a code after their id: 0-9, then a-z, top down, and none past z" {
    for _ in $(seq 36); do tmux new-window -d -t keep:; done
    run "$tt" _ui-rows find
    assert_success
    assert_equal "$(cut -f2 <<<"$output" | plain | head -36 | tr -d '\n')" 0123456789abcdefghijklmnopqrstuvwxyz
    assert_equal "$(cut -f2 <<<"$output" | sed -n 37p)" " "
}

@test "tt ui's own session is left out of find and of the session order" {
    ui_session
    run "$tt" _ui-rows find
    refute_output --partial tt-ui
    assert_equal "$("$tt" order | tr '\n' ' ')" "app keep "
}

@test "a tab's actions: its header, its own keys bound and every other tab's not, and only loading listed" {
    run "$tt" _ui-tab order 120
    assert_success
    assert_output --partial 'unbind(0,1,2,'
    assert_output --partial ',ctrl-a)+'
    assert_output --partial '+rebind(j,k,l)+hide-input'
    assert_output --regexp '\+reload-sync\(printf .* - loading…\)$'
    assert_output --regexp $'\033\\[7m 5 order \033\\[0m'
    assert_equal "$(cat "$ui/ui.tab")" order
    run "$tt" _ui-tab find 120
    assert_output --partial '+rebind(0,1,2,'
    assert_output --partial ',z,/,ctrl-x,ctrl-s,ctrl-o)+hide-input'
    assert_output --partial '+change-nth(2,3,4,'
}

@test "once loading has loaded, the tab's rows; after agents', past the first head, and after archive's, statuses" {
    run "$tt" _ui-tab order
    run "$tt" _ui-loaded
    assert_output --regexp '^reload-sync\(.*tt _ui-rows order\)$'
    run "$tt" _ui-loaded
    assert_output ""
    "$tt" _ui-tab agents >/dev/null
    "$tt" _ui-loaded >/dev/null
    FZF_POS=1 run "$tt" _ui-loaded
    assert_output down
    run "$tt" _ui-loaded
    assert_output ""
    "$tt" _ui-tab agents >/dev/null
    "$tt" _ui-loaded >/dev/null
    FZF_POS=3 run "$tt" _ui-loaded
    assert_output ""
    "$tt" _ui-tab archive >/dev/null
    "$tt" _ui-loaded >/dev/null
    run "$tt" _ui-loaded
    assert_output --regexp '^reload\(.*tt _ui-rows archive --status\)$'
}

@test "the rows tt _notify reloads: the tab's while the ui is open, none once it's closed" {
    ui_session
    tab order
    run "$tt" _ui-rows
    assert_line --index 0 --partial app
    tmux set -u -t =tt-ui: @tt_ui_client
    run "$tt" _ui-rows
    assert_output ""
}

@test "the next and previous tab, wrapping around" {
    tab order
    "$tt" _ui-tab next >/dev/null
    assert_equal "$(cat "$ui/ui.tab")" find
    "$tt" _ui-tab prev >/dev/null
    assert_equal "$(cat "$ui/ui.tab")" order
    "$tt" _ui-tab prev >/dev/null
    assert_equal "$(cat "$ui/ui.tab")" restore
}

@test "an unknown tab is refused" {
    run "$tt" _ui-tab nope
    assert_failure
    assert_output "tt: no tab nope; tabs: find agents archive restore order"
}

@test "enter on find switches the client the ui was opened from to the row, which leaves the ui" {
    ui_session
    tab find
    logged_tmux
    run "$tt" _ui-enter "$(tag app:1 window_id)"
    grep -qxF "switch-client -c /dev/pts/99 -t $(tag app:1 window_id) ; select-window -t $(tag app:1 window_id) ; select-pane -t $(tag app:1 window_id) ; set -u -t =tt-ui: @tt_ui_client" "$tmp/tmux.log"
}

@test "enter on order goes to the session" {
    ui_session
    tab order
    logged_tmux
    run "$tt" _ui-enter app
    grep -qF "switch-client -c /dev/pts/99 -t $(tag app session_id) ;" "$tmp/tmux.log"
}

@test "enter on a row that goes nowhere does nothing" {
    tab agents
    run "$tt" _ui-enter -
    assert_success
    assert_output ""
}

@test "agents: in sections, what's in use marked, what changes nothing dimmed; each row's id is its command" {
    ui_session
    agent_in "$task"
    run "$tt" _ui-rows agents
    assert_success
    assert_line --index 1 $'-\t  \033[1;32m● claude\033[0m'
    assert_line --index 2 "switch --force codex $task"$'\t  ○ codex (gpt-6.2-sol)'
    assert_line --index 5 $'-\t  \033[1;32m● claude\033[0m'
    run plain <<<"$output"
    assert_line --index 0 $'-\tthis pane  app:task, on claude'
    assert_line --index 4 $'-\tall panes  and new ones, which start claude'
    assert_line --index 6 $'switch --force codex\t  ○ codex (gpt-6.2-sol)  1 pane to switch'
}

@test "agents: the panes to switch that are out of usage" {
    ui_session
    agent_in "$task" limited
    run "$tt" _ui-rows agents
    run plain <<<"$output"
    assert_line --index 6 $'switch --force codex\t  ○ codex (gpt-6.2-sol)  1 pane to switch, 1 out of usage'
}

@test "agents: Claude's models, default in use until one is set; Codex's from its cache" {
    ui_session
    mkdir -p "$HOME/.codex"
    echo '{"models": [{"slug": "gpt-6.2-sol", "description": "Fast", "visibility": "list"},
        {"slug": "gpt-6.2-astra", "description": "Most capable", "visibility": "list"}]}' >"$HOME/.codex/models_cache.json"
    "$tt" switch --set-model claude opus
    run "$tt" _ui-rows agents
    run plain <<<"$output"
    assert_line $'-\tclaude model  what tt starts claude on'
    assert_line $'switch --set-model claude default\t  ○ default  Claude Code picks'
    assert_line $'-\t  ● opus   '
    assert_line $'switch --set-model claude fable\t  ○ fable  '
    assert_line $'-\t  ● gpt-6.2-sol    Fast'
    assert_line $'switch --set-model codex gpt-6.2-astra\t  ○ gpt-6.2-astra  Most capable'
}

@test "enter on agents: a switch runs in the background and closes the ui; a model is set, and the rows reload" {
    ui_session
    agent_in "$task"
    tab agents
    run "$tt" _ui-enter "switch --force codex $task"
    # shellcheck disable=SC2016 # the close action's own shell expands it
    assert_output --regexp '^execute-silent\[.*tmux switch-client -c "\$c" -l \|\| tmux switch-client -c "\$c" -n; '

    eventually codex_ran "$TT_WORKTREES/app/task" ''
    run "$tt" _ui-enter "switch --set-model codex gpt-x"
    assert_output --regexp '^reload-sync\(.*tt _ui-rows agents\)\+change-footer\(enter: switch, '
    assert_equal "$(cat "$XDG_STATE_HOME/tt/model/codex")" gpt-x
}

@test "archive: enter archives the tasks selected, in the terminal" {
    tab archive
    run "$tt" _ui-enter "$(tag app:1 window_id)"
    assert_output --regexp "^execute\(.*tt _ui-archive $(tag app:1 window_id)\)\+reload-sync\(.*tt _ui-rows archive --status\)$"
    run "$tt" _ui-archive "$(tag app:1 window_id)"
    assert_success
    assert [ ! -e "$TT_WORKTREES/app/task" ]
}

@test "restore: the archived tasks newest first, the repo's of the pane the ui came from first; enter brings one back" {
    "$tt" new other </dev/null
    "$tt" archive "$(window_of "$TT_WORKTREES/app/task")" "$(window_of "$TT_WORKTREES/app/other")" 2>/dev/null
    run "$tt" _ui-rows restore
    assert_equal "$(cut -f1 <<<"$output" | tr '\n' ' ')" "2 1 "
    assert_line --index 0 --partial ' app            other '
    # A row of another repo's, newer, comes after app's for a ui opened from app.
    printf '2026-01-01\t/elsewhere/lib\tfix\t/elsewhere/wt\t\tfix\n' >>"$XDG_STATE_HOME/tt/archive.tsv"
    ui_session
    tmux set -t =tt-ui: @tt_ui_pane "$(pane_of "$TT_WORKTREES/app")"
    run "$tt" _ui-rows restore
    assert_equal "$(cut -f1 <<<"$output" | tr '\n' ' ')" "2 1 3 "
    run "$tt" _ui-tab restore
    refute_output --partial change-query
    logged_tmux
    run "$tt" _ui-restore 1
    assert [ -d "$TT_WORKTREES/app/task" ]
    assert_equal "$(cut -f3 "$XDG_STATE_HOME/tt/archive.tsv" | tr '\n' ' ')" "other fix "
    grep -qF "switch-client -c /dev/pts/99 -t $(pane_of "$TT_WORKTREES/app/task") ;" "$tmp/tmux.log"
}

@test "up starts the ui: fzf on find in its own session, without a status line, kept current by tt _notify" {
    rm "$tmp/bin/fzf"
    run "$tt" up
    assert_success
    eventually tmux has-session -t =tt-ui
    assert_equal "$(tmux show -v -t =tt-ui: status)" off
    eventually listed
    eventually shows tt-ui ' 1 find '
    tmux set -t =tt-ui: @tt_ui_client /dev/pts/99
    tmux new-window -d -t keep:
    "$tt" _notify
    eventually listed
}

# build <name>: another build of tt, a copy at a path of its own as in the Nix store; prints its tt.
build() {
    mkdir -p "$tmp/$1"
    cp -r "$BATS_TEST_DIRNAME/../bin" "$BATS_TEST_DIRNAME/../lib" "$tmp/$1/"
    echo "$tmp/$1/bin/tt"
}

# serves <tt>: whether the ui's pane runs that tt.
serves() { ps -o args= -p "$(tag tt-ui pane_pid)" | grep -qF "$1 _ui-serve"; }

# client <session>: a terminal attached to the session, in a window of a tmux server of its own; prints its name.
client() {
    tmux -L outer -f /dev/null new-session -d -x 150 -y 40 "env -u TMUX tmux -L default attach -t '=$1'"
    eventually on "$1"
    tmux list-clients -F '#{client_name}'
}

# on <session>: whether the client shows the session.
on() { [ "$(tmux list-clients -F '#{session_name}')" = "$1" ]; }

@test "after a rebuild, tt ui starts the picker again with the new build, then shows it; esc goes back" {
    rm "$tmp/bin/fzf"
    old=$(build old)
    new=$(build new)
    "$old" up
    eventually listed
    serves "$old"
    client=$(client app)
    pid=$(tag tt-ui pane_pid)
    "$old" ui order "$client"
    assert on tt-ui
    # While a client shows it, it's left alone.
    "$new" up
    "$new" ui find "$client"
    assert_equal "$(tag tt-ui pane_pid)" "$pid"
    tmux send-keys -t tt-ui Escape
    eventually on app
    "$new" ui order "$client"
    serves "$new"
    assert on tt-ui
    assert_equal "$(tag tt-ui @tt_ui_client)" "$client"
    eventually shows tt-ui 'j/k: down/up'
    tmux send-keys -t tt-ui Escape
    eventually on app
    # The same build again: the picker stays as it is.
    pid=$(tag tt-ui pane_pid)
    "$new" up
    "$new" ui find "$client"
    assert_equal "$(tag tt-ui pane_pid)" "$pid"
}

@test "up starts a picker of an older build again, but not one archiving a task" {
    rm "$tmp/bin/fzf"
    old=$(build old)
    new=$(build new)
    "$old" up
    eventually listed
    pid=$(tag tt-ui pane_pid)
    # Archive's enter, at work on the ui's terminal.
    stub_script "$tmp/busy" 'sleep 100'
    tmux send-keys -t tt-ui M-3
    eventually shows tt-ui 'ctrl-a: all'
    curl -s --unix-socket "$ui/ui.sock" http://localhost -d "execute($tmp/busy _ui-archive @1)"
    eventually pgrep -f "$tmp/busy _ui-archive"
    "$new" up
    assert_equal "$(tag tt-ui pane_pid)" "$pid"
    pkill -f "$tmp/busy _ui-archive"
    "$new" up
    eventually serves "$new"
    eventually listed
}

@test "a tab shows at once, listing only loading, then its rows; closing empties the list" {
    rm "$tmp/bin/fzf"
    "$tt" up
    eventually listed
    tmux set -t =tt-ui: @tt_ui_client /dev/pts/99
    # agents' rows wait while $tmp/hold is there.
    # shellcheck disable=SC2016 # expanded by the stub
    stub tmux 'case "$*" in *@tt_ui_pane*) while [ -e "'"$tmp"'/hold" ]; do sleep 0.05; done ;; esac
        exec '"$(command -v tmux)"' "$@"'
    touch "$tmp/hold"
    tmux send-keys -t tt-ui M-2
    eventually shows tt-ui 'enter: switch, or set the model'
    eventually says .totalCount 1
    says '.current.text' $'-\tloading…'
    rm "$tmp/hold"
    eventually says .position 1
    tmux send-keys -t tt-ui Escape
    eventually says .totalCount 0
}

@test "find: / searches, a session's row staying above what it finds; esc ends the search" {
    rm "$tmp/bin/fzf"
    "$tt" up
    eventually listed
    # Once / has unbound the codes: typed before, the t is taken as a code.
    tmux send-keys -t tt-ui /
    eventually searching
    tmux send-keys -t tt-ui task
    eventually says .matchCount 2
    assert_equal "$(ask '.matches[].text' | cut -f1 | tr '\n' ' ')" "$(tag app session_id) $(tag app:1 window_id) "
    tmux send-keys -t tt-ui Escape
    eventually says .query ""
    eventually says .matchCount "$(ask .totalCount)"
}

@test "find: a code goes to its row, and one past the last row goes nowhere" {
    rm "$tmp/bin/fzf"
    "$tt" up
    eventually listed
    logged_tmux
    tmux set -t =tt-ui: @tt_ui_client /dev/pts/99
    # Keys act in the order typed: once 2 has gone to its row, z has acted too.
    tmux send-keys -t tt-ui z
    tmux send-keys -t tt-ui 2
    eventually grep -qF "switch-client -c /dev/pts/99 -t $(tag app:1 window_id) ;" "$tmp/tmux.log"
    run grep -c switch-client "$tmp/tmux.log"
    assert_output 1
}

@test "order: l grabs the session, j and k move it, l drops it; on find, j stays a code" {
    tab order
    run "$tt" _ui-key j app
    assert_output down
    run "$tt" _ui-key l app
    assert_output --regexp '^reload-sync\(.*tt _ui-rows order\)\+change-footer\(.*moving app'
    run "$tt" _ui-rows order
    assert_line --index 0 --partial $'app\t\033[1;33m▶ app '
    run "$tt" _ui-key j
    assert_output --regexp '\+pos\(2\)$'
    order_is "keep app "
    run "$tt" _ui-key k
    assert_output --regexp '\+pos\(1\)$'
    order_is "app keep "
    "$tt" _ui-key l >/dev/null
    run "$tt" _ui-key k app
    assert_output up
    tab find
    run "$tt" _ui-key j
    # shellcheck disable=SC2016 # fzf's variable, in its action
    assert_output --regexp '^pos\(20\)\+transform\[test "\$FZF_POS" = 20 && test \{1\} != - \|\| exit 0; tmux switch-client '
}

@test "order's rows: name, window count and agents' states, in columns" {
    agent_in "$task"
    tmux set -p -t "$task" @agent_state working
    run "$tt" _ui-rows order
    run plain <<<"$output"
    assert_line --index 0 $'app\t  app    2 windows  … 1  '
    assert_line --index 1 $'keep\t  keep   1 window   '
}

@test "alt-5 shows the order tab; l grabs the session under the cursor, j moves it down, esc drops it" {
    rm "$tmp/bin/fzf"
    "$tt" up
    eventually listed
    # Open, as tt ui leaves it: tt _notify's reloads list nothing for a closed ui.
    tmux set -t =tt-ui: @tt_ui_client /dev/pts/99
    tmux send-keys -t tt-ui M-5
    eventually says '.current.text | split("\t")[0]' app
    tmux send-keys -t tt-ui l
    eventually test -s "$ui/ui.grab"
    tmux send-keys -t tt-ui j
    eventually order_is "keep app "
    eventually says '.current.text | split("\t")[0]' app
    tmux send-keys -t tt-ui Escape
    eventually test ! -e "$ui/ui.grab"
    tmux send-keys -t tt-ui j
    # Keys act in the order typed: once k has moved the cursor, j has acted too.
    tmux send-keys -t tt-ui k
    eventually says '.current.text | split("\t")[0]' keep
    order_is "keep app "
}
