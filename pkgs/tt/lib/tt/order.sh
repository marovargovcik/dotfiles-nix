# shellcheck shell=bash
# tt order: the order sessions are listed in, which tmux doesn't keep. It lives in a file, a session name per line,
# so it outlasts the server; sessions not in it come after, in tmux's order.

[ -z "${tt_lib_order:-}" ] || return 0
tt_lib_order=1

# shellcheck source=mux.sh
source "${BASH_SOURCE[0]%/*}/mux.sh"

# sessions: the sessions running, but tt ui's.
sessions() { tmux list-sessions -f "#{!=:#{session_name},$ui_session}" -F '#{session_name}' 2>/dev/null; }

# order_all: every name in the order file, then the sessions it doesn't name yet.
order_all() {
    {
        [ ! -f "$order" ] || cat "$order"
        sessions
    } | awk '!seen[$0]++'
}

# session_order: the running sessions, in order.
session_order() {
    awk 'NR == FNR { live[$0]; next } $0 in live' <(sessions) <(order_all)
}

# in_session_order: list-panes' lines (the session name second), sessions in order, windows and panes as they were.
in_session_order() {
    awk -F'\t' 'NR == FNR { rank[$0] = NR; next } { print rank[$2] "\t" $0 }' <(session_order) - |
        sort -s -n -t"$tab" -k1,1 | cut -f2-
}

# order_move <session> <up|down>: swaps the session with the running one above or below it and saves the order. Names
# of sessions that aren't running keep their place, so a session back after a restart lands where it was.
order_move() {
    local name=$1 step=1 all i j s
    local -A live
    [ "$2" = up ] && step=-1
    while IFS= read -r s; do live[$s]=1; done < <(sessions)
    [ -n "${live[$name]:-}" ] || die "no session $name"
    mapfile -t all < <(order_all)
    for ((i = 0; i < ${#all[@]}; i++)); do [ "${all[i]}" = "$name" ] && break; done
    for ((j = i + step; j >= 0 && j < ${#all[@]}; j += step)); do
        [ -n "${live[${all[j]}]:-}" ] || continue
        all[i]=${all[j]} all[j]=$name
        mkdir -p "${order%/*}"
        printf '%s\n' "${all[@]}" >"$order.$$" && mv "$order.$$" "$order"
        notify
        return 0
    done
}

# order_cmd [<session> <up|down>]: the sessions in order, or moves one.
order_cmd() {
    case $# in
    0) session_order ;;
    2)
        case $2 in up | down) order_move "$1" "$2" ;; *) die "move a session up or down" ;; esac
        ;;
    *) die "order [<session> <up|down>]" ;;
    esac
}
