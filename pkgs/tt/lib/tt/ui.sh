# shellcheck shell=bash
# tt ui: tt's pickers as the tabs of one fzf: find, agents (tt switch), archive, restore and order.
# The fzf keeps running in a session of its own, $ui_session, so a shortcut shows it at once: tt ui tells it which tab
# to show, on its --listen socket, then switches the client to the session; closing switches it back. Not a popup:
# one would hold a second tmux client attached to the session, and tmux waits 500ms after each esc there, for
# answers the popup never gives to its queries. A tab change is fzf actions (new rows, header and key bindings), not
# a new picker. Rows stay current through tt _notify while the ui is open; closed, it lists nothing, so it opens on
# nothing stale. Its keys run the tt that started it, by its path in the Nix store: after a rebuild, the next tt ui or
# tt up starts it again (ui_stale).
#
# find starts without a query: every row has a code (0-9, then a-z, top down), and typing one goes to that row; / starts
# a search, and esc ends it. A go switches the client the ui was opened on (switch-client -c) to the row.
#
# order: j/k move the cursor; l grabs the session under it, which j/k then move, and l or esc drop it. j, k and l are
# also find's codes: fzf binds a key to one action whatever the tab, so theirs asks tt _ui-key what the tab does.

[ -z "${tt_lib_ui:-}" ] || return 0
tt_lib_ui=1

# shellcheck source=pick.sh
source "${BASH_SOURCE[0]%/*}/pick.sh"
# shellcheck source=archive.sh
source "${BASH_SOURCE[0]%/*}/archive.sh"
# shellcheck source=switch.sh
source "${BASH_SOURCE[0]%/*}/switch.sh"
# shellcheck source=pr.sh
source "${BASH_SOURCE[0]%/*}/pr.sh"

ui_tabs=(find agents archive restore order)
# fzf listens here, and reads its tab from ui_tab_file: what tt _notify's reload and enter act on.
ui_sock=$pickers/ui.sock
ui_tab_file=$pickers/ui.tab
# The tab whose rows are on their way, while it shows loading (then "<tab> listed", until the cursor is placed).
ui_load_file=$pickers/ui.load
# How wide find's rows were when last listed, for its preview to take the rest.
ui_find_width=$pickers/ui.find-width
# The session order's l grabbed, to move.
ui_grab_file=$pickers/ui.grab
ui_codes=0123456789abcdefghijklmnopqrstuvwxyz
# The keys only one tab binds: find's codes, search and row keys; archive's select-all; order's j, k and l, among the
# codes.
ui_code_keys=0,1,2,3,4,5,6,7,8,9,a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t,u,v,w,x,y,z
ui_find_keys="$ui_code_keys,/,ctrl-x,ctrl-s,ctrl-o"
ui_tab_keys="$ui_find_keys,ctrl-a"

# ui_current: the tab fzf shows.
ui_current() { cat "$ui_tab_file" 2>/dev/null || echo find; }

# ui_go_cmd: the shell command that goes to the row ({1}): the client the ui was opened on switches there, and is no
# longer the ui's (@tt_ui_client).
ui_go_cmd() {
    # shellcheck disable=SC2016 # the shell fzf runs it in expands it
    printf 'tmux switch-client -c "$(tmux show -qv -t =%s: @tt_ui_client)" -t {1} \\; select-window -t {1} \\; ' \
        "$ui_session"
    printf 'select-pane -t {1} \\; set -u -t =%s: @tt_ui_client' "$ui_session"
}

# ui_empty: the fzf action that lists nothing once the ui is closed, else the tab's rows again.
ui_empty() { printf 'reload-sync(%s _ui-rows)' "$(printf %q "$0")"; }

# ui_go <target>: ui_go_cmd's go, from tt.
ui_go() {
    local client
    client=$(tmux show -qv -t "=$ui_session:" @tt_ui_client)
    tmux switch-client ${client:+-c "$client"} -t "$1" \; select-window -t "$1" \; select-pane -t "$1" \; \
        set -u -t "=$ui_session:" @tt_ui_client
}

# ui_close: the fzf actions that close the ui: the client goes back to the session it came from (or the next one, if
# that's gone), and is no longer the ui's; the list empties.
# shellcheck disable=SC2016 # the shell fzf runs it in expands it
ui_close() {
    printf 'execute-silent[c=$(tmux show -qv -t =%s: @tt_ui_client); tmux switch-client -c "$c" -l || ' "$ui_session"
    printf 'tmux switch-client -c "$c" -n; tmux set -u -t =%s: @tt_ui_client]+%s\n' "$ui_session" "$(ui_empty)"
}

# ui_find_rows: pick_rows, each with its code after its id; their width (in characters, as shown, with the code)
# goes to $ui_find_width. LC_ALL=C: the width counts characters from UTF-8 bytes, as pick-rows.awk does.
ui_find_rows() {
    mkdir -p "$pickers"
    pick_rows | LC_ALL=C awk -F'\t' -v codes="$ui_codes" -v out="$ui_find_width" '{
        t = $2
        gsub(/\033\[[0-9;]*m|[\200-\277]/, "", t)
        if (length(t) > w) w = length(t)
        c = substr(codes, NR, 1)
        sub(/\t/, "\t" (c == "" ? " " : "\033[1;36m" c "\033[0m") "\t")
        print
    } END { print w + 2 >out }'
}

# ui_head <title> [note]: a section's head row, which goes nowhere.
ui_head() {
    printf -- '-\t\033[1;36m%s\033[0m' "$1"
    [ -z "${2:-}" ] || printf '  \033[2m%s\033[0m' "$2"
    echo
}

# ui_choice <id> <current> <text>: a row under a head: what's in use now (current 1) marked ●, the others ○; one
# that goes nowhere (id -), and isn't what's in use, dimmed.
ui_choice() {
    if [ "$2" = 1 ]; then
        printf -- '%s\t  \033[1;32m● %s\033[0m\n' "$1" "$3"
    elif [ "$1" = - ]; then
        printf -- '-\t  \033[2m○ %s\033[0m\n' "$3"
    else
        printf '%s\t  ○ %s\n' "$1" "$3"
    fi
}

# ui_agents_rows: tt switch as rows, in sections: the pane the ui was opened from to either agent, all panes to
# either, then each agent's model. A row's id is the tt command it runs, a head's -.
ui_agents_rows() {
    local pane cur where to name n busy out agent m slug desc w id slugs=() descs=()
    pane=$(tmux show -qv -t "=$ui_session:" @tt_ui_pane)
    IFS=$us read -r cur where < <(tmux display -p -t "${pane:-none}" "#{?$live,#{@agent},}$us#S:#W" 2>/dev/null)
    ui_head "this pane" "${where:-none}${where:+, }$([ -n "$cur" ] && echo "on $cur" || echo "no agent in it")"
    for to in claude codex; do
        id=-
        [ -z "$cur" ] || [ "$cur" = "$to" ] || id="switch --force $to $pane"
        ui_choice "$id" "$([ "$cur" = "$to" ] && echo 1)" "$(on "$to")"
    done
    printf -- '-\t \n'
    ui_head "all panes" "and new ones, which start $(provider)"
    for to in claude codex; do
        read -r n busy out < <(agent_panes | awk -F'\t' -v a="$to" '$2 != a {
            n++; if ($3 == "working") b++; if ($3 == "limited") l++ } END { print n + 0, b + 0, l + 0 }')
        name=$(on "$to")
        if [ "$n" -gt 0 ]; then
            name+=$'  \033[2m'"$n pane$([ "$n" = 1 ] || echo s) to switch"
            [ "$busy" -eq 0 ] || name+=", $busy working"
            [ "$out" -eq 0 ] || name+=", $out out of usage"
            name+=$'\033[0m'
        fi
        id=-
        [ "$n" -eq 0 ] && [ "$(provider)" = "$to" ] || id="switch --force $to"
        ui_choice "$id" "$([ "$id" = - ] && echo 1)" "$name"
    done
    for agent in claude codex; do
        printf -- '-\t \n'
        ui_head "$agent model" "what tt starts $agent on"
        m=$(model "$agent")
        [ -n "$m" ] || m=default
        slugs=() descs=() w=0
        while IFS=$us read -r slug desc; do
            slugs+=("$slug") descs+=("${desc:0:50}")
            [ ${#slug} -le "$w" ] || w=${#slug}
        done < <(models "$agent" | fields)
        [ ${#slugs[@]} -gt 0 ] || ui_choice - '' "no models: Codex's cache is missing"
        for n in "${!slugs[@]}"; do
            slug=${slugs[n]} desc=${descs[n]}
            name=$(printf "%-${w}s" "$slug")${desc:+$'  \033[2m'$desc$'\033[0m'}
            if [ "$slug" = "$m" ]; then
                ui_choice - 1 "$name"
            else
                ui_choice "switch --set-model $agent $slug" '' "$name"
            fi
        done
    done
}

# ui_restore_rows: the archive log, newest first, each row's id its line: the repo's of the pane the ui was opened
# from first.
ui_restore_rows() {
    local root
    [ -s "$log" ] || return 0
    root=$(repo_root "$(tmux display -p -t "$(tmux show -qv -t "=$ui_session:" @tt_ui_pane)" \
        '#{pane_current_path}' 2>/dev/null)" 2>/dev/null) || root=
    awk -F'\t' -v root="$root" '{
        k = split($2, r, "/")
        l[NR] = sprintf("%d\t%s  %-14s %-28s %s", NR, $1, r[k], $3, $6); here[NR] = $2 == root
    } END {
        for (i = NR; i > 0; i--) if (here[i]) print l[i]
        for (i = NR; i > 0; i--) if (!here[i]) print l[i]
    }' "$log"
}

# ui_order_rows: the sessions in order, each with its window count and its agents' states, the one grabbed marked.
ui_order_rows() {
    local grab
    grab=$(cat "$ui_grab_file" 2>/dev/null) || grab=
    awk -F'\t' -v grab="$grab" '
        FILENAME == ARGV[1] { windows[$1] = $2; next }
        FILENAME == ARGV[2] { if ($2 != "") states[$1, $2]++; next }
        { names[++n] = $0; if (length($0) > w) w = length($0) }
        function count(s, st, icon) { return states[s, st] ? sprintf("%s %d  ", icon, states[s, st]) : "" }
        END {
            for (i = 1; i <= n; i++) {
                s = names[i]
                agents = count(s, "blocked", "\033[31m⚠\033[0m") count(s, "limited", "\033[31m⊘\033[0m") \
                    count(s, "asking", "\033[1;35m?\033[0m") count(s, "working", "\033[33m…\033[0m") \
                    count(s, "done", "\033[32m✓\033[0m")
                win = sprintf("\033[2m%2d window%s\033[0m", windows[s], windows[s] == 1 ? " " : "s")
                if (s == grab) row = sprintf("\033[1;33m▶ %-" w "s\033[0m", s)
                else row = sprintf("  %-" w "s", s)
                printf "%s\t%s  %s  %s\n", s, row, win, agents
            }
        }' <(tmux list-sessions -F "#{session_name}$tab#{session_windows}") \
        <(tmux list-panes -a -F "#{session_name}$tab$live_state") <(session_order)
}

# ui_rows [tab] [--status]: the tab's rows, the tab fzf shows by default (as tt _notify reloads it): archive's with
# their statuses then, which take a second, and none while the ui is closed (no @tt_ui_client).
ui_rows() {
    local which=${1:-$(ui_current)} status=${2:-}
    if [ -z "${1:-}" ]; then
        [ -n "$(tmux show -qv -t "=$ui_session:" @tt_ui_client 2>/dev/null)" ] || return 0
        status=--status
    fi
    case $which in
    find) ui_find_rows ;;
    agents) ui_agents_rows ;;
    archive) rows "$status" ;;
    restore) ui_restore_rows ;;
    order) ui_order_rows ;;
    esac
}

# ui_header <tab>: the tabs, the one shown in reverse video, and alt+N to go to each.
ui_header() {
    local t i=0 out=''
    for t in "${ui_tabs[@]}"; do
        i=$((i + 1))
        if [ "$t" = "$1" ]; then out+=$'\033[7m'" $i $t "$'\033[0m'; else out+=" $i $t "; fi
        out+=' '
    done
    printf '%s \033[2malt-1..5 or ctrl-h/ctrl-l: tab\033[0m' "$out"
}

# ui_footer <tab>: the tab's keys; on find, under them, each repo whose pull requests GitHub last failed to give, and
# why. Without parentheses, which would end fzf's change-footer(...).
ui_footer() {
    case $1 in
    find)
        echo '0-9 a-z: go  enter: go  /: search  ctrl-o: open PR  ctrl-x: kill row  ctrl-s: kill session  esc: close'
        prs_errors | tr -d '()' | sed $'s/^/\033[31mno pull requests for /; s/$/\033[0m/'
        ;;
    agents)
        local m
        m=$(model "$(provider)")
        echo "enter: switch, or set the model  esc: close    ● in use    new agents start $(provider)${m:+ · $m}"
        ;;
    archive) echo 'tab: select  ctrl-a: all  enter: archive  esc: close' ;;
    restore) echo 'enter: restore  esc: close    the repo you came from first' ;;
    order)
        local grab
        grab=$(cat "$ui_grab_file" 2>/dev/null) || grab=
        if [ -n "$grab" ]; then
            printf '\033[1;33mmoving %s\033[0m  j/k: move it down/up  l or esc: drop it  enter: go\n' "$grab"
        else
            echo 'j/k: down/up  l: grab the session, to move it  enter: go  esc: close'
        fi
        ;;
    esac
}

# ui_tab <tab|next|prev> [columns]: the fzf actions that show the tab, and makes it the one fzf shows. It shows at
# once, listing only loading; its rows follow (ui_loaded), so the ui opening on the tab needn't wait for them. find's
# preview takes the width its last rows left beside them (columns: fzf's width, $FZF_COLUMNS inside fzf). The query is
# cleared before these actions, not by them: from a transform, fzf 0.74 brings it back on hide-input.
ui_tab() {
    local which=$1 cols=${2:-${FZF_COLUMNS:-120}} self a i list
    self=$(printf %q "$0")
    case $which in
    next | prev)
        for ((i = 0; i < ${#ui_tabs[@]}; i++)); do [ "${ui_tabs[i]}" = "$(ui_current)" ] && break; done
        [ "$which" = next ] && i=$((i + 1)) || i=$((i - 1 + ${#ui_tabs[@]}))
        which=${ui_tabs[i % ${#ui_tabs[@]}]}
        ;;
    find | agents | archive | restore | order) ;;
    *) die "no tab $which; tabs: ${ui_tabs[*]}" ;;
    esac
    mkdir -p "$pickers"
    echo "$which" >"$ui_tab_file"
    rm -f "$ui_grab_file"
    echo "$which" >"$ui_load_file"
    a="unbind($ui_tab_keys)+clear-multi+change-prompt(> )"
    a+="+change-header($(ui_header "$which"))+change-footer($(ui_footer "$which"))"
    case $which in
    find)
        [ -s "$ui_find_width" ] || ui_find_rows >/dev/null
        read -r list <"$ui_find_width"
        list=$((list + 4))
        a+="+rebind($ui_find_keys)+hide-input+change-multi(0)+change-nth($(pick_nth 2))"
        a+="+change-preview($self _preview {1})"
        a+="+change-preview-window[right,$((cols - list)),follow,<$((list + 60))(down,50%,follow)]+show-preview"
        ;;
    archive)
        a+="+rebind(ctrl-a)+show-input+change-multi+change-nth(..)+change-preview($self _preview {1})"
        a+="+change-preview-window(right,50%,follow)+show-preview"
        ;;
    restore) a+="+show-input+change-multi(0)+change-nth(..)+hide-preview" ;;
    order) a+="+rebind(j,k,l)+hide-input+change-multi(0)+change-nth(..)+hide-preview" ;;
    agents) a+="+hide-input+change-multi(0)+change-nth(..)+hide-preview" ;;
    esac
    # A second reload here would cancel this one: the rows follow once it has loaded (ui_loaded).
    printf '%s+reload-sync(printf %s - loading…)\n' "$a" "'%s\t\033[2m%s\033[0m\n'"
}

# ui_loaded: what fzf does once a list has loaded, as fzf actions: after a tab's loading, its rows, the cursor on the
# first (fzf keeps its place in the list: loading's one row); after agents', past the first head, unless the cursor
# has moved since, and after archive's, their statuses, which take a second.
ui_loaded() {
    local self which listed
    self=$(printf %q "$0")
    read -r which listed 2>/dev/null <"$ui_load_file" || return 0
    if [ -n "$listed" ]; then
        rm -f "$ui_load_file"
        case $which in
        agents) [ "${FZF_POS:-1}" != 1 ] || echo down ;;
        archive) echo "reload($self _ui-rows archive --status)" ;;
        esac
        return
    fi
    case $which in
    agents | archive) echo "$which listed" >"$ui_load_file" ;;
    *) rm -f "$ui_load_file" ;;
    esac
    echo "reload-sync($self _ui-rows $which)"
}

# ui_enter <id...>: what enter does on the tab's rows (the selected ones, or the one under the cursor), as fzf actions.
ui_enter() {
    local self args
    self=$(printf %q "$0")
    [ $# -gt 0 ] && [ "$1" != - ] || return 0
    case $(ui_current) in
    find)
        ui_go "$1"
        ui_empty
        ;;
    order)
        ui_go "$(tmux display -p -t "=$1:" '#{session_id}')"
        ui_empty
        ;;
    agents)
        read -ra args <<<"$1"
        if [ "${args[1]}" = --set-model ]; then
            "$0" "${args[@]}" >/dev/null 2>&1
            echo "reload-sync($self _ui-rows agents)+change-footer($(ui_footer agents))"
        else
            tmux run-shell -b "$self $(printf '%q ' "${args[@]}") >/dev/null"
            ui_close
        fi
        ;;
    archive) printf 'execute(%s _ui-archive %s)+reload-sync(%s _ui-rows archive --status)\n' "$self" "$*" "$self" ;;
    restore) printf 'execute(%s _ui-restore %s)+%s\n' "$self" "$1" "$(ui_empty)" ;;
    esac
}

# ui_code <code>: the fzf actions of find's code: to its row, and on there, unless the list is shorter (pos() stops at
# the last row) or it's loading.
# shellcheck disable=SC2016 # fzf's shell expands it
ui_code() {
    local i=${ui_codes%%"$1"*}
    i=$((${#i} + 1))
    printf 'pos(%d)+transform[test "$FZF_POS" = %d && test {1} != - || exit 0; %s >/dev/null; echo %q]\n' \
        "$i" "$i" "$(ui_go_cmd)" "$(ui_empty)"
}

# ui_key <j|k|l> [session]: what the key does on the tab shown, as fzf actions: in order, j and k move the cursor, or
# the session grabbed, and l grabs the session under the cursor (the one given), or drops the one grabbed; elsewhere,
# it's find's code.
ui_key() {
    local self grab i
    self=$(printf %q "$0")
    [ "$(ui_current)" = order ] || {
        ui_code "$1"
        return
    }
    grab=$(cat "$ui_grab_file" 2>/dev/null) || grab=
    case $1 in
    l)
        if [ -n "$grab" ]; then rm -f "$ui_grab_file"; elif [ -n "${2:-}" ]; then echo "$2" >"$ui_grab_file"; fi
        echo "reload-sync($self _ui-rows order)+change-footer($(ui_footer order))"
        ;;
    j | k)
        local dir=down
        [ "$1" = j ] || dir=up
        [ -n "$grab" ] || {
            echo "$dir"
            return
        }
        order_move "$grab" "$dir"
        i=$(session_order | grep -nxF -- "$grab" | cut -d: -f1)
        echo "reload-sync($self _ui-rows order)+pos(${i:-1})"
        ;;
    esac
}

# ui_wait: after a failure, holds what it printed on screen until a key.
ui_wait() { read -rsn1 -p $'\npress a key' </dev/tty || true; }

# ui_archive <window...>: archive's enter, in the terminal, for its progress and errors.
ui_archive() { archive_cmd "$@" || ui_wait; }

# ui_restore <log line>: restore's enter: the task comes back, and the client goes to it.
ui_restore() {
    local pane
    pane=$(restore_line "$1" '' </dev/null) || {
        ui_wait
        return 0
    }
    ui_go "$pane"
}

# ui_post <actions>: sends fzf the actions.
ui_post() { curl -s -o /dev/null --max-time 2 --unix-socket "$ui_sock" http://localhost -d "$1"; }

# ui_running: whether the ui's fzf answers on its socket.
ui_running() { [ -S "$ui_sock" ] && curl -s -o /dev/null --max-time 1 --unix-socket "$ui_sock" http://localhost; }

# ui_stale: whether the ui's session runs another build of tt than this one (@tt_ui_build) and can be started again
# now: no client shows it, and it isn't archiving or restoring a task, which that would cut off.
ui_stale() {
    local build clients tty
    IFS=$us read -r build clients tty < <(tmux display -p -t "=$ui_session:" \
        "#{@tt_ui_build}$us#{session_attached}$us#{pane_tty}")
    [ "$build" != "$src" ] && [ "$clients" = 0 ] || return 1
    ! pgrep -t "${tty#/dev/}" -f ' _ui-(archive|restore) ' >/dev/null
}

# ui_start [--wait]: starts the ui's session, unless it's there and not stale; --wait waits for its fzf to listen. A
# stale one gets its program started again in the same pane, so the session stays, with who opened it. The session
# has no status line, and a client that lands on it without tt ui (its own session killed) moves on to the next one.
ui_start() {
    local i serve
    serve="exec $(printf %q "$src") _ui-serve"
    if tmux has-session -t "=$ui_session" 2>/dev/null; then
        if ui_stale; then
            # The old fzf's socket goes first, so --wait hears from the new one only.
            rm -f "$ui_sock"
            tmux respawn-pane -k -t "=$ui_session:" -c "$HOME" "$serve" \; \
                set -t "=$ui_session:" @tt_ui_build "$src"
        fi
    else
        mux_new_session -d -s "$ui_session" -x 200 -y 50 "$serve" \; set status off \; set @tt_ui_build "$src"
        local landed="#{&&:#{==:#{session_name},$ui_session},#{!=:#{client_name},#{@tt_ui_client}}}"
        tmux set-hook -g 'client-session-changed[90]' "if -F '$landed' 'switch-client -n'"
    fi
    [ "${1:-}" = --wait ] || return 0
    for ((i = 0; i < 50; i++)); do
        ui_running && return 0
        sleep 0.1
    done
    die "the ui didn't start"
}

# ui_serve: the ui session's program: fzf on the find tab, started again if it ever exits. Every key that would end
# fzf closes the ui instead. ESCDELAY: esc acts after 25ms, not fzf's 100.
ui_serve() {
    local self esc i binds=()
    self=$(printf %q "$0")
    mkdir -p "$pickers"
    for ((i = 0; i < ${#ui_codes}; i++)); do
        case ${ui_codes:i:1} in
        j | k | l) binds+=(--bind="${ui_codes:i:1}:transform($self _ui-key ${ui_codes:i:1} {1})") ;;
        *) binds+=(--bind="${ui_codes:i:1}:$(ui_code "${ui_codes:i:1}")") ;;
        esac
    done
    # esc ends a search in find, drops order's grab, and otherwise closes.
    esc="read -r t <$(printf %q "$ui_tab_file"); if [ \"\$t\" = find ] && [ \"\$FZF_INPUT_STATE\" != hidden ];"
    esc+=" then echo 'hide-input+rebind($ui_find_keys)+first'; elif [ -s $(printf %q "$ui_grab_file") ];"
    esc+=" then $self _ui-key l; else echo '$(ui_close)'; fi"
    for i in "${!ui_tabs[@]}"; do
        binds+=(--bind="alt-$((i + 1)):clear-query+transform($self _ui-tab ${ui_tabs[i]})")
    done
    while :; do
        rm -f "$ui_sock"
        ESCDELAY=25 fzf --listen="$ui_sock" --id-nth=1 --ansi --no-sort --no-hscroll --ellipsis= --no-input --multi \
            --delimiter='\t' --with-nth=2.. --tabstop=1 --info=inline-right \
            --bind="start:transform($self _ui-tab find 200)" \
            --bind="load:transform:[ ! -s $(printf %q "$ui_load_file") ] || $self _ui-loaded" "${binds[@]}" \
            --bind="/:show-input+change-prompt(/ )+unbind($ui_code_keys,/)" \
            --bind="esc:clear-query+transform:$esc" \
            --bind="ctrl-c:$(ui_close),ctrl-g:$(ui_close),ctrl-q:$(ui_close)" \
            --bind="ctrl-h:clear-query+transform($self _ui-tab prev)" \
            --bind="ctrl-l:clear-query+transform($self _ui-tab next)" \
            --bind="enter:transform($self _ui-enter {+1}),double-click:transform($self _ui-enter {+1})" \
            --bind="ctrl-x:execute($self _kill row {1})+reload-sync($self _ui-rows find)" \
            --bind="ctrl-s:execute($self _kill session {1})+reload-sync($self _ui-rows find)" \
            --bind="ctrl-o:execute-silent($self _pr {1})" \
            --bind=ctrl-a:toggle-all --bind=ctrl-/:toggle-preview \
            </dev/null >/dev/null || true
        sleep 0.5
    done
}

# ui_open [tab] [client] [pane]: shows the ui on the tab (find by default), for the client and the pane it was opened
# from (the current ones by default), starting it if it isn't running, or runs an older build. On a client in
# the ui already, only the tab changes. Pull requests over a minute old are fetched again, and the rows reload when
# they're in.
ui_open() {
    local which=${1:-find} client=${2:-} pane=${3:-} on_ui width a
    [ -n "${TMUX:-}" ] || [ -n "$client" ] || die "ui runs in tmux"
    [ -n "$client" ] || client=$(tmux display -p '#{client_name}')
    [ -n "$pane" ] || pane=$(tmux list-clients -f "#{==:#{client_name},$client}" -F '#{pane_id}')
    if ! tmux has-session -t "=$ui_session" 2>/dev/null || ui_stale; then ui_start --wait; fi
    IFS=$us read -r on_ui width < <(tmux list-clients -f "#{==:#{client_name},$client}" \
        -F "#{==:#{session_name},$ui_session}$us#{client_width}")
    [ -n "$width" ] || die "no client $client"
    [ "$on_ui" = 1 ] ||
        tmux set -t "=$ui_session:" @tt_ui_client "$client" \; set -t "=$ui_session:" @tt_ui_pane "$pane"
    a="clear-query+$(ui_tab "$which" "$width")"
    # fzf may be starting again.
    ui_post "$a" || { ui_start --wait && ui_post "$a"; }
    [ "$on_ui" = 1 ] || tmux switch-client -c "$client" -t "=$ui_session:"
    prs_refresh_bg
}
