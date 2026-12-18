#!/usr/bin/env bats
# tt archive: a task's worktree goes, its branch stays, and the log remembers it for restore.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new nux-12-login </dev/null
    path=$TT_WORKTREES/app/nux-12-login
    window=$(window_of "$path")
}

teardown() {
    teardown_tt
}

@test "the worktree and window go, the branch stays, and the log gets a line" {
    conversation "$path" 2222
    tmux select-pane -t "$window" -T '✳ Fix the login'
    run "$tt" archive "$window"
    assert_success
    assert_output --regexp '^\[1/1\] Fix the login \(nux-12-login\): archived in [0-9]+s$'
    assert [ ! -e "$path" ]
    assert_equal "$(window_of "$path")" ""
    git show-ref -q --verify refs/heads/nux-12-login
    assert_equal "$(cat "$XDG_STATE_HOME/tt/archive.tsv")" \
        "$(printf '%s\t' "$(date +%F)" "$tmp/app" nux-12-login "$path" 2222)Fix the login"
}

@test "a worktree with uncommitted changes is kept" {
    touch "$path/new-file"
    run "$tt" archive "$window"
    assert_failure
    assert_output "tt: nux-12-login has uncommitted changes; kept"
    assert [ -e "$path" ]
    assert_equal "$(window_of "$path")" "$window"
}

@test "a window that isn't a task is refused" {
    run "$tt" archive "$(tag keep window_id)"
    assert_failure
    assert_output --partial "is not a task window"
}

@test "node_modules goes aside before the worktree, and is deleted after it" {
    mkdir "$path/node_modules"
    echo node_modules >"$path/.gitignore"
    git -C "$path" add .gitignore && git -C "$path" commit -qm ignore
    run "$tt" archive "$window"
    assert_success
    assert [ ! -e "$path" ]
    assert [ -d "$XDG_CACHE_HOME/tt/trash" ]
    eventually empty "$XDG_CACHE_HOME/tt/trash"
}

@test "a worktree git won't remove comes back in a window, and leaves the log as it was" {
    git -C "$tmp/app" worktree lock "$path"
    run "$tt" archive "$window"
    assert_failure
    assert_line --index 0 "[1/1]  (nux-12-login): not archived"
    assert [ -e "$path" ]
    assert [ -n "$(window_of "$path")" ]
    assert [ ! -s "$XDG_STATE_HOME/tt/archive.tsv" ]
}

@test "what still runs in the worktree is stopped before it goes" {
    (cd "$path" && {
        sleep 300 >/dev/null 2>&1 3>&- &
        echo $! >"$tmp/pid"
    })
    run "$tt" archive "$window"
    assert_success
    assert [ ! -e "$path" ]
    run kill -0 "$(cat "$tmp/pid")"
    assert_failure
}

@test "empty directories something made after git removed the worktree go too" {
    real_git=$(command -v git)
    stub git "\"$real_git\" \"\$@\" || exit
[ \"\$3 \$4\" != 'worktree remove' ] || mkdir -p \"\$5/target/global-logging\""
    run "$tt" archive "$window"
    assert_success
    assert [ ! -e "$path" ]
}

@test "a worktree git unregistered but couldn't delete stays archived, and what's left is reported" {
    echo target >"$path/.gitignore"
    git -C "$path" add .gitignore && git -C "$path" commit -qm ignore
    mkdir -p "$path/target/stuck"
    touch "$path/target/stuck/file"
    chmod a-w "$path/target/stuck"
    run "$tt" archive "$window"
    chmod u+w "$path/target/stuck"
    assert_failure
    assert_line --regexp "^tt: nux-12-login is archived, but $path still holds [1-9][0-9]* file\\(s\\)$"
    assert_equal "$(window_of "$path")" ""
    assert_equal "$(wc -l <"$XDG_STATE_HOME/tt/archive.tsv" | tr -d ' ')" 1
    assert [ -e "$path/target/stuck/file" ]
}

@test "several tasks go side by side, each logged, and its line printed whole" {
    "$tt" new other </dev/null
    other=$TT_WORKTREES/app/other
    run "$tt" archive "$window" "$(window_of "$other")"
    assert_success
    assert_line --regexp '^\[1/2\]  \(nux-12-login\): archived in [0-9]+s$'
    assert_line --regexp '^\[2/2\]  \(other\): archived in [0-9]+s$'
    assert [ ! -e "$path" ]
    assert [ ! -e "$other" ]
    assert_equal "$(cut -f3 "$XDG_STATE_HOME/tt/archive.tsv" | sort | tr '\n' ' ')" "nux-12-login other "
}

@test "one task that stays fails the archive, and leaves the others' lines in the log" {
    "$tt" new other </dev/null
    "$tt" new third </dev/null
    other=$TT_WORKTREES/app/other
    git -C "$tmp/app" worktree lock "$other"
    run "$tt" archive "$window" "$(window_of "$other")" "$(window_of "$TT_WORKTREES/app/third")"
    assert_failure
    assert_line "[2/3]  (other): not archived"
    assert [ -e "$other" ]
    assert [ ! -e "$path" ]
    assert_equal "$(cut -f3 "$XDG_STATE_HOME/tt/archive.tsv" | sort | tr '\n' ' ')" "nux-12-login third "
}

@test "run from inside a worktree being archived, every task still goes" {
    "$tt" new other </dev/null
    other=$TT_WORKTREES/app/other
    cd "$path"
    run "$tt" archive "$window" "$(window_of "$other")"
    cd "$tmp"
    assert_success
    assert [ ! -e "$path" ]
    assert [ ! -e "$other" ]
}

@test "on a detached HEAD, the log keeps the commit" {
    git -C "$path" checkout -q --detach
    run "$tt" archive "$window"
    assert_success
    assert_equal "$(cut -f3 "$XDG_STATE_HOME/tt/archive.tsv")" "$(git rev-parse main)"
}

@test "on a detached HEAD no branch has, the worktree is kept" {
    git -C "$path" checkout -q --detach
    git -C "$path" commit -q --allow-empty -m lost
    run "$tt" archive "$window"
    assert_failure
    assert_output "tt: nux-12-login is on a commit no branch has; kept"
    assert [ -e "$path" ]
}

@test "the archive tab's rows: repo, title and branch, then what archiving would set aside" {
    tmux select-pane -t "$window" -T '✳ Fix the login'
    git -C "$path" commit -q --allow-empty -m work
    run "$tt" _ui-rows archive --status
    assert_success
    assert_output "$window$(printf '\t')app          Fix the login                      nux-12-login                 1 ahead · not pushed"
}

@test "a task's statuses: uncommitted files, its PR from the window's tag, nothing done" {
    touch "$path/a" "$path/b"
    tmux set -w -t "$window" @tt_pr '12 merged pass -'
    run "$tt" _ui-rows archive --status
    assert_output --partial "nux-12-login                 2 uncommitted · pr merged"
    rm "$path/a" "$path/b"
    git -C "$path" commit -q --allow-empty -m work
    tmux set -w -t "$window" @tt_pr '12 draft - -'
    run "$tt" _ui-rows archive --status
    assert_output --partial "nux-12-login                 pr draft · 1 ahead · not pushed"
    git -C "$path" reset -q --hard main
    tmux set -wu -t "$window" @tt_pr
    run "$tt" _ui-rows archive --status
    assert_output --partial "nux-12-login                 untouched"
}

@test "with no window given, archive refuses" {
    run "$tt" archive
    assert_failure
    assert_output "tt: archive <window...>; tt ui's archive tab picks them"
    assert [ -e "$path" ]
}
