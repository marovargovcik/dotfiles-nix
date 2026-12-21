# shellcheck shell=bash
# tt supervise: a loop in its own pane of an orchestrator window that tells the orchestrator what its session's tasks
# do, so the orchestrator never has to watch. It reads the session's event log (events.sh) from where it left off,
# and every few minutes git (commits ahead of the task's base) and gh (the branch's pull request, draft, checks). It
# reports facts and judges nothing: a task that stopped is "stopped", with its facts, never "done".
#
# What holds in every repo it does by itself:
#   a task stopped with a failing check (on what it pushed): the task gets the failing checks, up to the third time
#     the same ones fail; then the orchestrator is told instead
#   a task blocked on a prompt (a permission) for $sv_blocked_after seconds: its person gets a notification, as tt state
#     sends; the orchestrator is told too
# The rest goes to the orchestrator, everything since the last time in one tt send (queued while it works): a task
# asking, a task stopped (commits ahead, pull request, checks), checks or a pull request changing while a task is
# stopped, a task's base moving. A pull request without checks is "checks: none", neither passing nor failing.
#
# What it keeps, a directory per session in $sv_root: pid (the supervisor running), offset (how far into the log),
# outbox (what the orchestrator hasn't been sent yet), facts.at (when git and gh were last read), and per task, by
# branch: .facts (pull request and base as last told), .fail (failing checks, how many times in a row), .blocked
# (since when, the pane, what it asks; then "told").

[ -z "${tt_lib_supervise:-}" ] || return 0
tt_lib_supervise=1

# shellcheck source=events.sh
source "${BASH_SOURCE[0]%/*}/events.sh"
# shellcheck source=send.sh
source "${BASH_SOURCE[0]%/*}/send.sh"
# shellcheck source=alert.sh
source "${BASH_SOURCE[0]%/*}/alert.sh"
# shellcheck source=orch.sh
source "${BASH_SOURCE[0]%/*}/orch.sh"

# The repos whose sessions have a supervisor, a main checkout per line: tt up starts theirs again.
supervised=${XDG_STATE_HOME:-$HOME/.local/state}/tt/supervised
sv_root=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/tt/supervise
sv_blocked_after=${TT_SUPERVISE_BLOCKED:-600}
sv_facts_every=${TT_SUPERVISE_FACTS:-180}
sv_same_failure=3

# sv_say <text>: a line in the supervisor's own pane, with the time, for its person to read back.
sv_say() { printf '%s %s\n' "$(date +%H:%M)" "$1"; }

# sv_dir <session name>: what the session's supervisor keeps.
sv_dir() { printf '%s/%s\n' "$sv_root" "${1//\//_}"; }

# sv_key <branch>: a branch as a file name.
sv_key() { printf '%s\n' "${1//\//%}"; }

# sv_running <session name>: whether a supervisor runs for the session; prints its pid.
sv_running() {
    local pid
    read -r pid 2>/dev/null <"$(sv_dir "$1")/pid" || return 1
    kill -0 "$pid" 2>/dev/null && echo "$pid"
}

# sv_out <line>: a line for the orchestrator, sent with the rest at the end of the tick.
sv_out() {
    printf '%s\n' "$1" >>"$dir/outbox"
    sv_say "→ orch: $1"
}

# sv_orch: the orchestrator's pane: the agent pane in the supervisor's own window, else in the session's first
# orchestrator window with one.
sv_orch() {
    tmux list-panes -s -t "$TMUX_PANE" -F "$(formats '#{window_id}' '#{pane_id}' '#{@role}' "#{?$live,#{@agent},}")" |
        awk -F'\t' -v w="$(tmux display -p -t "$TMUX_PANE" '#{window_id}')" -v me="$TMUX_PANE" '
            $2 != me && $3 == "orchestrator" && $4 != "" { if ($1 == w) { print $2; found = 1; exit } if (!any) any = $2 }
            END { if (!found && any) print any }'
}

# sv_base <path> <branch> <root>: the task's base: what tt new recorded, else the repo's default branch.
sv_base() {
    git -C "$1" config "branch.$2.ttBase" 2>/dev/null ||
        git -C "$3" rev-parse --abbrev-ref origin/HEAD 2>/dev/null ||
        git -C "$3" symbolic-ref --short HEAD 2>/dev/null || echo main
}

# The jq for gh pr view: number, state (draft, open, merged, closed), the commit it's at, checks (none, failing,
# pending, passing), and the failing ones, each its name and link.
# shellcheck disable=SC2016 # jq's variables
sv_pr_jq='(.statusCheckRollup // []) as $r
    | [$r[] | select((.conclusion // .state // "") | test("^(FAILURE|TIMED_OUT|CANCELLED|ACTION_REQUIRED|STARTUP_FAILURE|ERROR)$"))] as $f
    | [.number,
       (if .state == "OPEN" then (if .isDraft then "draft" else "open" end) else .state | ascii_downcase end),
       .headRefOid,
       (if ($r | length) == 0 then "none" elif ($f | length) > 0 then "failing"
        elif any($r[]; (.status // "COMPLETED") != "COMPLETED" or ((.state // "") | test("^(PENDING|EXPECTED)$")))
        then "pending" else "passing" end),
       ($f | map((.name // .context) + " " + (.detailsUrl // .targetUrl // "")) | join(", "))]
    | map(tostring) | join("\u001f")'

# sv_facts <branch> <path> <root>: reads git and gh for the task into base, ahead, head, base_at, and pr, pr_state,
# pr_head, checks, failing (empty without a pull request).
sv_facts() {
    local branch=$1 path=$2 root=$3 out
    base=$(sv_base "$path" "$branch" "$root")
    ahead=$(git -C "$path" rev-list --count "$base..HEAD" 2>/dev/null) || ahead='?'
    head=$(git -C "$path" rev-parse HEAD 2>/dev/null) || head=
    base_at=$(git -C "$path" rev-parse -q --verify "$base^{commit}" 2>/dev/null) || base_at=gone
    pr='' pr_state='' pr_head='' checks='' failing=''
    out=$(cd "$path" && gh pr view "$branch" --json number,isDraft,state,headRefOid,statusCheckRollup \
        --jq "$sv_pr_jq" 2>/dev/null) || return 0
    IFS=$us read -r pr pr_state pr_head checks failing <<<"$out"
}

# sv_describe: the facts sv_facts read, as a line: "3 commits ahead of main, draft PR #230, checks: none".
sv_describe() {
    local s=s line
    [ "$ahead" != 1 ] || s=
    line="$ahead commit$s ahead of $base"
    if [ -z "$pr" ]; then
        line+=", no PR"
    else
        line+=", $pr_state PR #$pr, checks: $checks"
        [ "$pr_head" = "$head" ] || line+=" (on an older commit: HEAD isn't pushed)"
    fi
    printf '%s\n' "$line"
}

# sv_summary: what the orchestrator was last told of a task's pull request, to tell it again only when it changes.
sv_summary() { printf '%s\n' "$pr $pr_state $pr_head $checks"; }

# sv_failing <branch> <pane>: a stopped task's checks fail on what it pushed: it gets them, unless they're the same
# ones for the third time in a row; then the orchestrator is told.
sv_failing() {
    local branch=$1 pane=$2 f prev n=1
    f=$dir/$(sv_key "$branch").fail
    IFS=$us read -r prev n 2>/dev/null <"$f" && [ "$prev" = "$failing" ] && n=$((n + 1)) || n=1
    printf '%s%s%s\n' "$failing" "$us" "$n" >"$f"
    if [ "$n" -ge "$sv_same_failure" ]; then
        sv_out "$branch ($pane) stopped $n times on the same failure: $failing"
    elif (send "$pane" "Checks fail on PR #$pr: $failing. gh pr checks and gh run view --log-failed show why." \
        >/dev/null); then
        sv_say "→ $branch: failing checks of PR #$pr"
    else
        sv_out "$branch ($pane) stopped with failing checks, and couldn't be sent them: $failing"
    fi
}

# sv_stopped <branch> <pane>: a task stopped (done): its facts go to the orchestrator, or its failing checks to it.
sv_stopped() {
    local branch=$1 pane=$2 path key base ahead head base_at pr pr_state pr_head checks failing
    path=$(tmux display -p -t "$pane" '#{@task_path}' 2>/dev/null) || path=
    [ -d "$path" ] || return 0
    sv_facts "$branch" "$path" "$root"
    key=$dir/$(sv_key "$branch")
    sv_summary >"$key.facts.pr"
    if [ "$checks" = failing ] && [ "$pr_head" = "$head" ]; then
        sv_failing "$branch" "$pane"
        return
    fi
    rm -f "$key.fail"
    sv_out "$branch ($pane) stopped: $(sv_describe)"
}

# sv_events: the log's lines since the offset, each pane's last only (what it did before that is past), in order.
sv_events() {
    local log size offset
    log=$(event_log "$sname")
    [ -f "$log" ] || return 0
    size=$(wc -c <"$log" | tr -d ' ')
    read -r offset 2>/dev/null <"$dir/offset" || offset=0
    # A shorter log is a new one.
    [ "$offset" -le "$size" ] || offset=0
    [ "$offset" -lt "$size" ] || return 0
    tail -c +$((offset + 1)) "$log" | head -c $((size - offset)) >"$dir/batch"
    # Only whole lines: a line still being written waits for the next tick.
    size=$(awk '{ n += length($0) + 1 } END { print n + 0 }' "$dir/batch")
    head -c "$size" "$dir/batch" | awk -F'\t' '{ line[NR] = $0; pane[NR] = $2; last[$2] = NR }
        END { for (i = 1; i <= NR; i++) if (last[pane[i]] == i) print line[i] }'
    echo $((offset + size)) >"$dir/offset"
}

# sv_read: acts on what the log says since the last tick.
sv_read() {
    local t pane branch agent state asked key
    while IFS=$us read -r t pane branch agent state asked; do
        [ -n "$branch" ] || continue
        key=$dir/$(sv_key "$branch")
        case $state in
        blocked) [ -f "$key.blocked" ] || printf '%s%s%s%s%s\n' "$t" "$us" "$pane" "$us" "$asked" >"$key.blocked" ;;
        asking)
            rm -f "$key.blocked"
            sv_out "$branch ($pane) asks: $asked"
            ;;
        "done")
            rm -f "$key.blocked"
            sv_stopped "$branch" "$pane"
            ;;
        *) rm -f "$key.blocked" ;;
        esac
    done < <(sv_events | fields)
}

# sv_blocked: a task blocked for $sv_blocked_after seconds, and still blocked, gets its person notified, once.
sv_blocked() {
    local f t pane asked told branch now
    now=$(date +%s)
    for f in "$dir"/*.blocked; do
        [ -f "$f" ] || continue
        IFS=$us read -r t pane asked told <"$f"
        [ -z "$told" ] && [ $((now - t)) -ge "$sv_blocked_after" ] || continue
        if [ "$(tmux display -p -t "$pane" "$live_state" 2>/dev/null)" != blocked ]; then
            rm -f "$f"
            continue
        fi
        branch=$(tmux display -p -t "$pane" '#{@task}')
        TMUX_PANE=$pane alert blocked "$asked"
        printf '%s%s%s%s%s%stold\n' "$t" "$us" "$pane" "$us" "$asked" "$us" >"$f"
        sv_out "$branch ($pane) has been blocked $(((now - t) / 60)) min on a prompt only its person can answer ($asked); they were notified"
    done
}

# sv_poll: every $sv_facts_every seconds, git and gh for each task of the session. The first look at a task only
# notes its facts; after that, a base that moved is told, and a pull request that changed while its task is stopped:
# failing checks go to the task (sv_failing), the rest to the orchestrator. A task at work is left until it stops.
sv_poll() {
    local at now pane branch path state key base ahead head base_at pr pr_state pr_head checks failing prev
    now=$(date +%s)
    read -r at 2>/dev/null <"$dir/facts.at" || at=0
    [ $((now - at)) -ge "$sv_facts_every" ] || return 0
    echo "$now" >"$dir/facts.at"
    ! git -C "$root" remote get-url origin >/dev/null 2>&1 ||
        GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND='ssh -o BatchMode=yes' git -C "$root" fetch -q origin 2>/dev/null || true
    while IFS=$us read -r pane branch path state; do
        [ -n "$branch" ] && [ -d "$path" ] || continue
        key=$dir/$(sv_key "$branch")
        sv_facts "$branch" "$path" "$root"
        if read -r prev 2>/dev/null <"$key.facts.base" && [ "$prev" != "$base_at" ]; then
            if [ "$base_at" = gone ]; then sv_out "$branch ($pane): its base $base is gone"; else
                sv_out "$branch ($pane): its base $base moved to ${base_at:0:7}"
            fi
        fi
        echo "$base_at" >"$key.facts.base"
        case $state in done | asking) ;; *) continue ;; esac
        if ! read -r prev 2>/dev/null <"$key.facts.pr"; then
            sv_summary >"$key.facts.pr"
            continue
        fi
        [ "$prev" != "$(sv_summary)" ] || continue
        sv_summary >"$key.facts.pr"
        if [ "$checks" = failing ] && [ "$pr_head" = "$head" ] && [ "$state" = "done" ]; then
            sv_failing "$branch" "$pane"
        else
            [ "$checks" = failing ] || rm -f "$key.fail"
            sv_out "$branch ($pane) is $state: $(sv_describe)"
        fi
    done < <(tmux list-panes -s -t "$TMUX_PANE" -F "$(formats '#{pane_id}' '#{@task}' '#{@task_path}' "$live_state")" |
        fields)
}

# sv_flush: what's in the outbox goes to the orchestrator in one tt send; kept for the next tick when there's no
# orchestrator to take it (none running, or blocked on a prompt).
sv_flush() {
    local orch
    [ -s "$dir/outbox" ] || return 0
    orch=$(sv_orch)
    [ -n "$orch" ] || return 0
    [ "$(tmux display -p -t "$orch" '#{@agent_state}')" != blocked ] || return 0
    (send "$orch" "tt supervise:
$(sed 's/^/- /' "$dir/outbox")" >/dev/null) && : >"$dir/outbox"
}

# supervise_tick: one pass, for the session of $TMUX_PANE.
supervise_tick() {
    local sname root dir
    IFS=$us read -r sname root < <(tmux display -p -t "$TMUX_PANE" "#{session_name}$us#{@repo}")
    dir=$(sv_dir "$sname")
    mkdir -p "$dir"
    sv_read
    sv_blocked
    sv_poll
    sv_flush
}

# supervise: the loop, in $TMUX_PANE, a tick every two seconds. One per session. Its repo is noted for tt up to start
# it again; ctrl-c stops it for good.
supervise() {
    local sname root pid
    [ -n "${TMUX_PANE:-}" ] || die "supervise runs in a tmux pane"
    IFS=$us read -r sname root < <(tmux display -p -t "$TMUX_PANE" "#{session_name}$us#{@repo}")
    [ -n "$root" ] || die "supervise runs in a project session (tt proj)"
    # An agent's command would run it in the agent's own pane, for as long as the tool call lasts.
    [ -z "$(tmux display -p -t "$TMUX_PANE" "#{?$live,#{@agent},}")" ] ||
        die "supervise runs in a pane of its own: tt supervise start opens one"
    ! pid=$(sv_running "$sname") || die "a supervisor already runs for $sname (pid $pid)"
    mkdir -p "$(sv_dir "$sname")" "${supervised%/*}"
    echo $$ >"$(sv_dir "$sname")/pid"
    grep -qxF "$root" "$supervised" 2>/dev/null || echo "$root" >>"$supervised"
    trap '{ grep -vxF "$root" "$supervised" || true; } >"$supervised.$$"; mv "$supervised.$$" "$supervised"; exit 0' INT
    tmux select-pane -t "$TMUX_PANE" -T supervise
    sv_say "supervising $sname"
    while :; do
        supervise_tick || sv_say "tick failed"
        sleep 2
    done
}

# supervise_start [session]: a supervisor for the session (by default $TMUX_PANE's), in a pane of its own under its
# first orchestrator window's agent, unless one runs; prints its pane.
supervise_start() {
    local s=${1:-} sname root w
    [ -n "$s" ] || s=$(tmux display -p -t "${TMUX_PANE:-}" '#{session_id}' 2>/dev/null) || die "no session"
    IFS=$us read -r sname root < <(tmux display -p -t "$s" "#{session_name}$us#{@repo}") || die "no session $s"
    [ -n "$root" ] || die "$sname isn't a project session (tt proj)"
    if sv_running "$sname" >/dev/null; then
        echo "a supervisor runs for $sname already"
        return 0
    fi
    w=$(mux_orchs "$s" | head -1)
    [ -n "$w" ] || die "$sname has no orchestrator window"
    # shellcheck disable=SC2154 # src is the absolute path set by tt.
    tmux split-window -d -v -l 8 -P -F '#{pane_id}' -t "$w" -c "$root" "exec $(printf %q "$src") supervise"
}

# supervise_up: tt up's part: a supervisor again for each repo noted, whose session is back.
supervise_up() {
    local root s
    [ -s "$supervised" ] || return 0
    while read -r root; do
        s=$(mux_project "$root")
        [ -z "$s" ] || supervise_start "$s" >/dev/null
    done <"$supervised"
}
