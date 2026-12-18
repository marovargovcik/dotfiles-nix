#!/usr/bin/env bats
# Pull requests: one GitHub query per repo for its task windows' branches, cached, and each task window tagged with
# its branch's.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    "$tt" new other </dev/null
    # gh api graphql as GitHub answers it, before the --jq query; the query itself runs in jq. Each call logged, with
    # the branches it asks for.
    # shellcheck disable=SC2016 # expanded by the stub
    stub gh 'b=; q=; while [ $# -gt 0 ]; do case $1 in --jq) q=$2 ;; -f) case $2 in b[0-9]*) b+=" ${2#*=}" ;; esac ;; esac; shift; done
echo "$PWD$b" >>"'"$tmp"'/gh.log"
jq -r "$q" "'"$tmp"'/prs.json"'
    cat >"$tmp/prs.json" <<'JSON'
{"data": {"repository": {
 "b0": {"nodes": []},
 "b1": {"nodes": [
  {"headRefName": "task", "number": 9, "state": "OPEN", "isDraft": false, "reviewDecision": "APPROVED",
   "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "PENDING"}}}]}},
  {"headRefName": "task", "number": 11, "state": "CLOSED", "isDraft": false, "reviewDecision": null,
   "commits": {"nodes": [{"commit": {"statusCheckRollup": null}}]}}]}
}}}
JSON
}

teardown() {
    teardown_tt
}

# has_pr <task path>: whether the task's window is tagged with a pull request.
has_pr() { [ -n "$(tag "$(window_of "$1")" @tt_pr)" ]; }

@test "a refresh tags each task window with its branch's open pull request over a newer one, and those without none" {
    run "$tt" _prs
    assert_success
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @tt_pr)" "9 open pending approved"
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @tt_pr_tab)" $'●'
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/other")" @tt_pr)" ""
}

@test "checks: one failed fails them, all passed pass; a draft is a draft; a merged one has no checks mark" {
    cat >"$tmp/prs.json" <<'JSON'
{"data": {"repository": {
 "b0": {"nodes": [
  {"headRefName": "other", "number": 4, "state": "MERGED", "isDraft": false, "reviewDecision": "",
   "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "SUCCESS"}}}]}}]},
 "b1": {"nodes": [
  {"headRefName": "task", "number": 9, "state": "OPEN", "isDraft": true, "reviewDecision": "CHANGES_REQUESTED",
   "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "FAILURE"}}}]}}]}
}}}
JSON
    run "$tt" _prs
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @tt_pr)" "9 draft fail changes"
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @tt_pr_tab)" $'✗'
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/other")" @tt_pr)" "4 merged pass -"
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/other")" @tt_pr_tab)" $''
}

@test "it asks only for the branches of the repo's task windows, and not at all when it has none" {
    "$tt" _prs
    assert_equal "$(cat "$tmp/gh.log")" "$tmp/app other task"
    tmux kill-window -t "$(window_of "$TT_WORKTREES/app/task")" \; kill-window -t "$(window_of "$TT_WORKTREES/app/other")"
    for at in "$HOME"/.cache/tt/prs/*.at; do echo $(($(cat "$at") - 60)) >"$at"; done
    "$tt" _prs
    assert_equal "$(wc -l <"$tmp/gh.log" | tr -d ' ')" 1
}

@test "the cache holds for a minute: a second refresh asks GitHub nothing" {
    "$tt" _prs
    "$tt" _prs
    assert_equal "$(wc -l <"$tmp/gh.log" | tr -d ' ')" 1
}

@test "a failing gh keeps the tags, waits a minute too, and find's footer says why until a fetch succeeds" {
    "$tt" _prs
    cp "$tmp/bin/gh" "$tmp/gh.ok"
    stub gh 'echo failed >>"'"$tmp"'/gh.log"; echo "HTTP 504: 504 Gateway Timeout (https://api.github.com/graphql)" >&2; exit 1'
    # A minute later.
    for at in "$HOME"/.cache/tt/prs/*.at; do echo $(($(cat "$at") - 60)) >"$at"; done
    run "$tt" _prs
    assert_success
    assert_equal "$(tag "$(window_of "$TT_WORKTREES/app/task")" @tt_pr)" "9 open pending approved"
    run "$tt" _prs
    assert_equal "$(grep -cx failed "$tmp/gh.log")" 1
    run "$tt" _ui-tab find 120
    assert_output --partial 'no pull requests for app: HTTP 504: 504 Gateway Timeout https://api.github.com/graphql'
    cp "$tmp/gh.ok" "$tmp/bin/gh"
    for at in "$HOME"/.cache/tt/prs/*.at; do echo $(($(cat "$at") - 60)) >"$at"; done
    "$tt" _prs
    run "$tt" _ui-tab find 120
    refute_output --partial 'no pull requests'
}

@test "count refreshes them in the background, without waiting for it" {
    run "$tt" count
    assert_success
    eventually has_pr "$TT_WORKTREES/app/task"
}
