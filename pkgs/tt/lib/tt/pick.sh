# shellcheck shell=bash
# tt ui's find tab, its parts: the rows (a session, window or pane each, as a tree), the preview of a row's pane, its
# keys' kills and pull request, and the reload an agent's state change triggers.

[ -z "${tt_lib_pick:-}" ] || return 0
tt_lib_pick=1

# shellcheck source=order.sh
source "${BASH_SOURCE[0]%/*}/order.sh"

# pick_rows: find's rows, like the tree: a session, then each window, then each pane, but only for windows split
# into several (a one-pane window is its pane), sessions in tt order's order. Each row starts with its tmux id
# ($ session, @ window, % pane), then the agent's state as an icon (a session or window takes the most urgent under
# it: ⚠ blocked, ⊘ out of usage, ? asking and not looked at, ✓ done and not looked at, … working, a dim ? or ✓ once
# seen). A session row is its name in bold and a rule; windows and panes hang under it as a tree (├─ └─). Window rows
# show their active pane: the role (◆ orchestrator, or task), the agent's state and how long it's been in it (or the
# program), the task's pull request as the last refresh found it (pr.sh), and Claude's conversation title (or the
# directory). Columns fit their widest value. Each window and pane row ends with session:window[.pane] dimmed, so
# typing a session name also finds what's under it (fzf can't search hidden fields). A session's row, and a split
# window's, end with what's under them, out of sight past the right edge, a field per row: a search keeps the rows
# above what it finds.
pick_rows() {
    local role='#{?#{==:#{@role},orchestrator},◆,#{?#{@task},task,}}' format
    format=$(formats '#{session_id}' '#{session_name}' '#{session_windows}' \
        '#{window_id}' '#{window_index}' '#{window_name}' '#{window_panes}' "$role" \
        '#{pane_id}' '#{pane_index}' '#{pane_active}' "#{=8:$doing}" "$title" '#{b:pane_current_path}' \
        "$live_state" '#{@agent_seen}' "#{?$live,#{@agent_since},}" '#{@tt_pr}')
    # tt ui's session is left out.
    tmux list-panes -a -f "#{!=:#{session_name},$ui_session}" -F "$format" | in_session_order |
        LC_ALL=C awk -F'\t' -v now="$(date +%s)" -f "${BASH_SOURCE[0]%/*}/pick-rows.awk"
}

# pick_nth <first>: --nth for find's rows, each field from the first matched apart, so a query can't match across
# the rows a session's row holds out of sight.
pick_nth() { seq -s, "$1" $(($1 + 300)); }

# notify: tells every open picker (tt ui's) to reload with tt _<kind>-rows, in the background so a hook doesn't wait. A
# socket nothing answers on is left over from a picker that died: it goes.
notify() {
    local s kind self
    self=$(printf %q "$0")
    for s in "$pickers"/*.sock; do
        [ -S "$s" ] || continue
        kind=${s##*/} kind=${kind%%.*}
        curl -s -o /dev/null --max-time 2 --unix-socket "$s" http://localhost \
            -d "reload-sync($self _$kind-rows)" || rm -f "$s"
    done >/dev/null 2>&1 &
}

# capture <pane>: the pane as it looks now, without the blank lines below the last output, so following the end shows
# the latest of it.
capture() {
    tmux capture-pane -ep -t "$1" 2>/dev/null |
        awk '{ t = $0; gsub(/\033\[[0-9;]*m|[[:space:]]/, "", t) }
             t == "" { b++; next } { for (; b > 0; b--) print ""; print }'
}

# preview <target>: a row's pane. A session shows its active window; a window split into several panes shows each of
# them stacked, the tail of each under a tag naming it, like the tree does.
preview() {
    local target=$1 panes p id name what dir active tag out i rows cols each format
    if [[ $target == %* ]] || [ "$(tmux display -p -t "$target" '#{window_panes}' 2>/dev/null)" -le 1 ]; then
        capture "$target"
        return 0
    fi
    format=$(formats '#{pane_id}' '#{session_name}:#{window_index}.#{pane_index}' "$doing" '#{b:pane_current_path}' \
        '#{pane_active}')
    mapfile -t panes < <(tmux list-panes -t "$target" -F "$format")
    rows=${FZF_PREVIEW_LINES:-40} cols=${FZF_PREVIEW_COLUMNS:-80}
    each=$((rows / ${#panes[@]} - 1))
    ((each < 1)) && each=1
    for p in "${panes[@]}"; do
        IFS=$tab read -r id name what dir active <<<"$p"
        tag=" $name  $what  $dir "
        [ "$active" = 1 ] && tag+=" ◀ active "
        printf '\033[7m%-*.*s\033[0m\n' "$cols" "$cols" "$tag"
        mapfile -t out < <(capture "$id" | tail -n "$each")
        ((${#out[@]})) && printf '%s\033[0m\n' "${out[@]}"
        for ((i = ${#out[@]}; i < each; i++)); do echo; done
    done
}

# open_pr <target>: the pull request of the branch checked out where the row's pane is, in the browser. Looked up
# only when asked, and in the background: the picker stays usable while gh asks GitHub, and tmux's status line says
# so if there is none.
open_pr() {
    local dir
    dir=$(tmux display -p -t "$1" '#{pane_current_path}') || return 0
    {
        if ! (cd "$dir" && gh pr view --web); then
            tmux display-message "tt: no pull request for $(git -C "$dir" branch --show-current 2>/dev/null || echo "$dir")"
        fi
    } </dev/null >/dev/null 2>&1 &
}

# kill_target <row|session> <id>: kills the row's session, window or pane (or its whole session) after asking.
# kill-window and kill-session, not the tree's x: in tmux 3.8, x on the session the tree runs in crashes the server.
# The row's own kind comes from its id: $ session, @ window, % pane.
kill_target() {
    local target=$2 what fmt answer
    [ "$1" = session ] && target=$(tmux display -p -t "$target" '#{session_id}')
    case $target in
    \$*) what=session fmt='#{session_name}' ;;
    @*) what=window fmt='#{session_name}:#{window_index} #{window_name}' ;;
    *) what=pane fmt='#{session_name}:#{window_index}.#{pane_index}' ;;
    esac
    read -rp "kill $what $(tmux display -p -t "$target" "$fmt")? [y/N] " answer </dev/tty
    [ "$answer" = y ] && tmux "kill-$what" -t "$target"
    return 0
}
