# shellcheck shell=bash
# tt archive and restore: a task's worktree goes (its branch stays) and comes back at the same path, so
# `claude --resume` finds the conversation. $log holds a line per archived task.

[ -z "${tt_lib_archive:-}" ] || return 0
tt_lib_archive=1

# shellcheck source=project.sh
source "${BASH_SOURCE[0]%/*}/project.sh"
# shellcheck source=takeover.sh
source "${BASH_SOURCE[0]%/*}/takeover.sh"
# save is up.sh's: bin/tt sources both.

# log_locked <command...>: runs the command while no other archive changes the log (they run side by side). mkdir
# makes the lock atomically; one a killed tt left is taken over after five seconds.
log_locked() {
    local i rc=0
    mkdir -p "${log%/*}"
    for ((i = 0; i < 50; i++)); do
        mkdir "$log.lock" 2>/dev/null && break
        sleep 0.1
    done
    "$@" || rc=$?
    rmdir "$log.lock" 2>/dev/null || true
    return "$rc"
}

# log_rewrite <command...>: the log as the command rewrites it, given the log as its last argument. Not sed -i: GNU
# and BSD sed spell it differently.
log_rewrite() { "$@" "$log" >"$log.tmp" && mv "$log.tmp" "$log"; }

# log_drop <line>: drops a line from the archive log.
log_drop() { log_locked log_rewrite sed "$1d"; }

# log_forget <path>: drops the newest line of the task at the path from the archive log.
log_forget() {
    # shellcheck disable=SC2016 # awk's own
    log_locked log_rewrite awk -F'\t' -v p="$1" 'NR == FNR { if ($4 == p) n = FNR; next } FNR != n' "$log"
}

# log_append <line>: adds the line to the log; opened under log_locked, so it isn't a file a rewrite has replaced.
log_append() { printf '%s\n' "$1" >>"$log"; }

# log_task <repo> <branch> <path> <label> <conversations>: appends an archived task to the log: date, repo, branch,
# path, conversation, label, then the rest of the pane's conversations ($convs) and its pickup ($pickup_field). With no
# conversation on record, it's the newest Claude Code one in the worktree, unless Codex was on the pane: one never
# prompted has none, and would be given Claude Code's as its own.
log_task() {
    local repo=$1 branch=$2 path=$3 label=$4 session=${5%%"$tab"*} rest=${5#*"$tab"} line
    [ -n "${rest//$tab/}" ] || rest=
    [ -n "$session" ] || [ "${rest%%"$tab"*}" = codex ] || session=$(session_in "$path")
    printf -v line '%s\t%s\t%s\t%s\t%s\t%s%s' "$(date +%F)" "$repo" "$branch" "$path" "$session" "${label//$tab/ }" \
        "${rest:+$tab$rest}"
    log_locked log_append "$line"
}

# set_aside <window> <path>: moves the worktree's node_modules aside on the same volume and prints where, or nothing
# without one. Deleting it (~400k files) took most of archive's time; empty_trash deletes it in the background once
# the worktree is gone.
set_aside() {
    local w=$1 path=$2 trash
    [ -d "$path/node_modules" ] || return 0
    trash=$trash_root/${w#@}-$$
    mkdir -p "$trash" && mv "$path/node_modules" "$trash/" && echo "$trash"
}

# archive <window> [n/total]: removes a task's worktree (the branch stays), closes its window and logs it for
# restore; n/total numbers its line. A worktree git won't remove comes back; one half-deleted is reported. Logged
# first, so a tt killed while git deletes still leaves the task to restore.
archive() {
    local w=$1 path repo label conv branch trash cmd
    IFS=$us read -r path repo label < <(tmux display -p -t "$w" "#{@task_path}$us#{@repo}$us$title")
    conv=$(tmux display -p -t "$w" "$convs$tab$pickup_field")
    [ -n "$path" ] || {
        echo "tt: $w is not a task window" >&2
        return 1
    }
    [ -z "$(git -C "$path" status --porcelain)" ] || {
        echo "tt: ${path##*/} has uncommitted changes; kept" >&2
        return 1
    }
    # On a detached HEAD, the commit, which restore checks out the same way.
    branch=$(git -C "$path" branch --show-current)
    if [ -z "$branch" ]; then
        branch=$(git -C "$path" rev-parse HEAD)
        [ -n "$(git -C "$path" for-each-ref --contains HEAD refs/heads refs/remotes)" ] || {
            echo "tt: ${path##*/} is on a commit no branch has; kept" >&2
            return 1
        }
    fi
    label=$(strip_spinner "$label")
    log_task "$repo" "$branch" "$path" "$label" "$conv"
    trash=$(set_aside "$w" "$path") || trash=
    # The window first, so claude isn't writing in a directory being removed.
    tmux kill-window -t "$w"
    stop_procs "$path"
    if ! remove_worktree "$repo" "$path" "[${2:-1/1}] $label ($branch)" && registered "$repo" "$path"; then
        log_forget "$path"
        [ -z "$trash" ] || { mv "$trash/node_modules" "$path/" && rmdir "$trash"; }
        cmd=$(agent_cmd "$path" resume implementer "$(provider)") || return
        open_task "$repo" "$path" "$cmd" >/dev/null
        return 1
    fi
    [ -z "$trash" ] || empty_trash "$trash"
    [ -e "$path" ] || return 0
    find "$path" -depth -type d -empty -delete 2>/dev/null || true
    [ -e "$path" ] || return 0
    echo "tt: ${path##*/} is archived, but $path still holds $(($(find "$path" ! -type d | wc -l))) file(s)" >&2
    return 1
}

# registered <repo> <path>: whether the path is still one of the repo's worktrees. git unregisters a worktree even
# when it fails to delete it.
registered() {
    git -C "$1" worktree list --porcelain | grep -qxF "worktree $2"
}

# stop_procs <path>: stops what still runs in the worktree, such as a detached build server writing into it while git
# deletes it: TERM, then KILL after five seconds. Spares tt and its callers.
stop_procs() {
    local path=$1 pid spare=" " pids=() alive i
    pid=$BASHPID
    while [ "${pid:-0}" -gt 1 ]; do
        spare+="$pid "
        pid=$(ps -o ppid= -p "$pid" | tr -d ' ') || pid=
    done
    # From /, so the subshell itself isn't in the worktree.
    while read -r pid; do
        [[ $spare == *" $pid "* ]] || pids+=("$pid")
    done < <(cd / && lsof -d cwd -Fpn 2>/dev/null | awk -v p="$path" '
        /^p/ { pid = substr($0, 2) }
        /^n/ { n = substr($0, 2); if (n == p || index(n, p "/") == 1) print pid }')
    [ ${#pids[@]} -gt 0 ] || return 0
    kill "${pids[@]}" 2>/dev/null || true
    for ((i = 0; i < 50; i++)); do
        alive=()
        for pid in "${pids[@]}"; do kill -0 "$pid" 2>/dev/null && alive+=("$pid"); done
        [ ${#alive[@]} -gt 0 ] || return 0
        sleep 0.1
    done
    kill -9 "${alive[@]}" 2>/dev/null || true
}

# remove_worktree <repo> <path> <line>: git worktree remove, then the line and how long it took; git's own errors
# follow the line.
remove_worktree() {
    local repo=$1 path=$2 line=$3 err start=$SECONDS rc=0
    err=$(mktemp)
    git -C "$repo" worktree remove "$path" 2>"$err" || rc=$?
    if [ "$rc" -eq 0 ]; then
        printf '%s: archived in %ds\n' "$line" $((SECONDS - start)) >&2
    else
        printf '%s: not archived\n' "$line" >&2
        cat "$err" >&2
    fi
    rm -f "$err"
    return "$rc"
}

# empty_trash <dir>: deletes what archive set aside, detached so it outlives the popup, along with anything an
# earlier run left behind (older than an hour).
empty_trash() {
    # shellcheck disable=SC2016 # the inner sh expands them
    nohup sh -c 'rm -rf "$1"; find "$2" -mindepth 1 -maxdepth 1 -mmin +60 -exec rm -rf {} +' \
        _ "$1" "$trash_root" >/dev/null 2>&1 &
}

# status_of <window> <path> <agent state>: what a worktree has that archiving would set aside, for tt ui's archive tab.
# The pull request's state (open, draft, merged or closed) comes from the window's @tt_pr, which pr.sh keeps current.
status_of() {
    local w=$1 path=$2 agent=$3 pr base ahead n out tags=()
    cd "$path" || return
    pr=$(tmux show -wqv -t "$w" @tt_pr 2>/dev/null) || pr=
    read -r _ pr _ <<<"$pr"
    base=$(git rev-parse --abbrev-ref origin/HEAD 2>/dev/null) || base=main
    ahead=$(git rev-list --count "$base..HEAD" 2>/dev/null) || ahead=0
    n=$(($(git status --porcelain | wc -l))) # BSD wc pads with spaces
    case $agent in working | blocked | asking | limited) tags+=("claude $agent") ;; esac
    [ "$n" -gt 0 ] && tags+=("$n uncommitted")
    [ -n "$pr" ] && tags+=("pr $pr")
    case $pr in
    merged | closed) ;;
    *)
        if [ "$ahead" -gt 0 ]; then
            tags+=("$ahead ahead")
            push_tag
        elif [ "$n" -eq 0 ] && [ -z "$pr" ]; then
            tags+=(untouched)
        fi
        ;;
    esac
    printf -v out ' · %s' "${tags[@]}"
    echo "${out:3}"
}

# push_tag: for status_of, in the worktree: how much of its branch isn't on the remote, added to its tags.
push_tag() {
    local remote unpushed
    remote=refs/remotes/origin/$(git branch --show-current)
    if ! git rev-parse -q --verify "$remote" >/dev/null; then
        tags+=("not pushed")
        return
    fi
    unpushed=$(git rev-list --count "$remote..HEAD")
    [ "$unpushed" -eq 0 ] || tags+=("$unpushed unpushed")
}

# task_row <window> <path> <repo> <label>: a task as tt ui's archive tab shows it, before its status: repo, label,
# branch. Long branches are cut so the status after them stays in view.
task_row() {
    local w=$1 path=$2 repo=$3 label branch
    label=$(strip_spinner "$4")
    branch=$(git -C "$path" branch --show-current)
    [ ${#branch} -le 28 ] || branch="${branch:0:27}…"
    printf '%s\t%-12s %-34.34s %s%*s ' "$w" "${repo##*/}" "$label" "$branch" $((28 - ${#branch})) ''
}

# rows [--status]: tt ui's archive tab's rows, one per task; with --status, statuses worked out in parallel and printed
# in task order.
rows() {
    local tmp i=0 w path agent repo label
    tmp=$(mktemp -d)
    while IFS=$us read -r w path agent repo label; do
        i=$((i + 1))
        {
            task_row "$w" "$path" "$repo" "$label"
            if [ "${1:-}" = --status ]; then status_of "$w" "$path" "$agent"; else echo; fi
        } >"$tmp/$(printf %03d $i)" &
    done < <(mux_tasks | fields)
    wait
    cat "$tmp"/* 2>/dev/null || true
    rm -rf "$tmp"
}

# archive_cmd <window...>: archives the windows given, side by side; fails if any stays. Each one's lines show whole
# when done, under a line counting the seconds and naming the branches still going.
archive_cmd() {
    local w out line i=0 rc=0 start=$SECONDS cols pids=() names=() left=()
    [ $# -gt 0 ] || die "archive <window...>; tt ui's archive tab picks them"
    # From /: one archive's stop_procs would stop another still in the worktree tt was started in.
    cd / || return
    out=$(mktemp -d)
    for w; do
        i=$((i + 1))
        names[i]=$(tmux display -p -t "$w" '#{@task}' 2>/dev/null) || true
        names[i]=${names[i]:-$w}
        archive "$w" "$i/$#" 2>"$out/$i" &
        pids[i]=$!
    done
    cols=$(tput cols 2>/dev/null) || cols=80
    while [ ${#pids[@]} -gt 0 ]; do
        left=()
        for i in "${!pids[@]}"; do
            if kill -0 "${pids[i]}" 2>/dev/null; then
                left+=("${names[i]}")
                continue
            fi
            wait "${pids[i]}" || rc=1
            unset 'pids[i]'
            [ ! -t 2 ] || printf '\r\e[K' >&2
            cat "$out/$i" >&2
        done
        [ ${#left[@]} -gt 0 ] || break
        if [ -t 2 ]; then
            printf -v line 'archiving %d of %d… %ds  %s' ${#left[@]} $# $((SECONDS - start)) "${left[*]}"
            printf '\r\e[K%s' "${line:0:cols-1}" >&2
        fi
        sleep 0.2
    done
    rm -rf "$out"
    return $rc
}

# log_line_of <key>: the line of the newest archived task whose branch carries the key (e.g. NUX-392) as a whole
# segment.
log_line_of() {
    awk -F'\t' -v k="${1,,}" 'tolower($3) ~ ("(^|[/-])" k "(-|$)") { n = NR } END { print n }' "$log"
}

# restore [-p prompt] <key>: the newest archived task whose branch has the key: restore_line.
restore() {
    local prompt='' opt OPTIND=1 n
    while getopts p: opt; do
        case $opt in p) prompt=$OPTARG ;; *) exit 2 ;; esac
    done
    shift $((OPTIND - 1))
    [ -n "${1:-}" ] || die "restore [-p prompt] <key>; tt ui's restore tab picks one"
    [ -s "$log" ] || die "nothing archived"
    n=$(log_line_of "$1")
    [ -n "$n" ] || die "nothing archived matches $1"
    restore_line "$n" "$prompt"
}

# restore_line <n> <prompt>: the archived task on the log's line n: its worktree back at the same path on the same
# branch, start_agent's agent resuming on the prompt (taking over, when the task was on the other one); prints the pane.
restore_line() {
    local n=$1 prompt=$2 repo branch path session rest pane agent launch_model effort profile secret_ref gateway
    IFS=$us read -r _ repo branch path session _ rest < <(sed -n "${n}p" "$log" | fields)
    [ -n "$path" ] || die "no archived task on line $n"
    resolve_role implementer "$(start_agent)"
    project "$repo" >/dev/null
    git -C "$repo" worktree add -q "$path" "$branch"
    pane=$(open_task "$repo" "$path" '')
    dispatched "$pane" "$prompt"
    run_agent "$pane" "$agent" "$prompt" '' "$session$us$rest" later "$launch_model" "$effort" "$profile" "$secret_ref" "$gateway"
    save
    log_drop "$n"
    mux_focus_new "$pane"
    echo "$pane"
}
