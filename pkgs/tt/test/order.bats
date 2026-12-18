#!/usr/bin/env bats
# tt order: the order tt ui's find lists sessions in, saved by name as sessions move.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    for s in aa bb cc; do tmux new-session -d -s "$s"; done
    order=$XDG_STATE_HOME/tt/session-order
}

teardown() {
    teardown_tt
}

# plain: stdin without its colours.
plain() { sed $'s/\033\\[[0-9;]*m//g'; }

# sessions: the sessions as tt order lists them, on one line.
sessions() { "$tt" order | tr '\n' ' '; }

@test "with nothing saved, sessions come in tmux's order" {
    assert_equal "$(sessions)" "aa bb cc keep "
}

@test "sessions the file doesn't name come after the ones it does" {
    mkdir -p "${order%/*}"
    printf '%s\n' cc gone aa >"$order"
    assert_equal "$(sessions)" "cc aa bb keep "
}

@test "a session moves down and up, saved at once, and stops at the ends" {
    "$tt" order bb down
    assert_equal "$(sessions)" "aa cc bb keep "
    "$tt" order bb down
    "$tt" order bb down
    assert_equal "$(sessions)" "aa cc keep bb "
    "$tt" order aa up
    assert_equal "$(sessions)" "aa cc keep bb "
    "$tt" order bb up
    assert_equal "$(tr '\n' ' ' <"$order")" "aa cc bb keep "
}

@test "a session that isn't running keeps its place, and moves skip it" {
    mkdir -p "${order%/*}"
    printf '%s\n' aa gone bb cc keep >"$order"
    "$tt" order bb up
    assert_equal "$(tr '\n' ' ' <"$order")" "bb gone aa cc keep "
}

@test "a session that isn't running, or a move that isn't up or down, is refused" {
    run "$tt" order zz up
    assert_failure
    assert_output "tt: no session zz"
    run "$tt" order aa left
    assert_failure
}

@test "find lists sessions in that order" {
    mkdir -p "${order%/*}"
    printf '%s\n' keep cc >"$order"
    run find_rows
    # A session row's id starts with $; with no agent in it, its first word is its name.
    assert_equal "$(plain <<<"$output" | awk -F'\t' '/^\$/ { split($2, w, " "); printf "%s ", w[1] }')" \
        "keep cc aa bb "
}
