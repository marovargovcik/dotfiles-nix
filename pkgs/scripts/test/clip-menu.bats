#!/usr/bin/env bats
# clip-menu: the cliphist history in fzf, the entry under the cursor previewed.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    isolate cut
    printf '3\thello\n2\t[[ binary data 12 KiB png 640x480 ]]\n' >"$tmp/history"
    # shellcheck disable=SC2016 # expanded by the stub
    stub cliphist 'case $1 in
list) cat "'"$tmp"'/history" ;;
decode) echo "content $(cut -f1)" ;;
esac'
    # shellcheck disable=SC2016 # expanded by the stub
    stub chafa 'echo chafa "$@" "$(cat)" >>"'"$tmp"'/calls"'
    # shellcheck disable=SC2016 # expanded by the stub
    stub setsid '[ "$1" = -f ] && shift; exec "$@"'
    # shellcheck disable=SC2016 # expanded by the stub
    stub wl-copy 'echo wl-copy "$(cat)" >>"'"$tmp"'/calls"'
}

# fzf_picks <line>: an fzf that keeps the list it's shown in $tmp/menu and picks
# the line, or cancels when it's empty.
fzf_picks() {
    stub fzf 'cat >"'"$tmp"'/menu"; [ -n "'"$1"'" ] || exit 130; printf "%b\n" "'"$1"'"'
}

@test "the menu is cliphist's history, newest first" {
    fzf_picks ''
    run "$bin/clip-menu"
    assert_success
    assert_equal "$(cat "$tmp/menu")" "$(cat "$tmp/history")"
}

@test "enter copies the entry back" {
    fzf_picks '3\thello'
    run "$bin/clip-menu"
    assert_equal "$(calls)" "wl-copy content 3"
}

@test "escape copies nothing" {
    fzf_picks ''
    run "$bin/clip-menu"
    assert_equal "$(calls)" ""
}

@test "the preview draws an image to the pane's size" {
    FZF_PREVIEW_COLUMNS=80 FZF_PREVIEW_LINES=40 run "$bin/clip-menu" _preview 2
    assert_equal "$(calls)" "chafa -f sixel --scale max -s 80x40 - content 2"
}

@test "the preview shows text as it is" {
    run "$bin/clip-menu" _preview 3
    assert_output "content 3"
}
