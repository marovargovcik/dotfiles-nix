# shellcheck shell=bash
# tt supervise: a background service per project session, a systemd user unit (tt-supervise-<session>) with no pane
# of its own, that tells the session's orchestrators what their tasks do, so they never have to watch. tt new,
# restore and send start it when an orchestrator runs them, and tt up after a reboot. It reads the session's event
# log (events.sh) from where it left off, and every few minutes git (commits ahead of the task's base) and gh (the
# branch's pull request, draft, checks). It reports facts and judges nothing: a task that stopped is "stopped", with
# its facts, never "done". What it does goes to the journal.
#
# What holds in every repo it does by itself:
#   a task stopped with a failing check (on what it pushed): the task gets the failing checks, up to the third time
#     the same ones fail; then the orchestrator is told instead
#   a task blocked on a prompt (a permission) for $sv_blocked_after seconds: its person gets a notification, as tt state
#     sends; the orchestrator is told too
# The rest goes to the task's orchestrator, everything since the last time in one tt send (queued while it works): a
# task asking, a task out of usage, a task stopped (commits ahead, pull request, checks), checks or a pull request
# changing while a task is stopped, a task's base moving. A pull request without checks is "checks: none", neither
# passing nor failing.
#
# A task's orchestrator is the one that started it, or last sent it work (@orch on its window, set by dispatched);
# a session may have several. One supervisor per session still: one reader of its event log.
#
# Its person may type into any task, or an orchestrator, at any time; every task is told of all the same. What goes
# to a pane whose composer holds their draft (tt send refuses it, exit 4) is tried again each tick (sv_resend,
# sv_flush).
#
# What it keeps, a directory per session in $sv_root: pid (the supervisor running), offset (how far into the log),
# outbox (what the orchestrators haven't been sent yet, each line after its task's pane), facts.at (when git and gh
# were last read), and per task, by branch: .facts (pull request and base as last told), .fail (failing checks, how
# many times in a row), .resend (failing checks waiting on a draft: the pane, the text), .blocked (since when, the
# pane, what it asks; then "told"), .stop (since when it stopped, and how, until it settles).

[ -z "${tt_lib_supervise:-}" ] || return 0
tt_lib_supervise=1

# shellcheck source=events.sh
source "${BASH_SOURCE[0]%/*}/events.sh"
# shellcheck source=send.sh
source "${BASH_SOURCE[0]%/*}/send.sh"
# shellcheck source=alert.sh
source "${BASH_SOURCE[0]%/*}/alert.sh"

sv_root=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/tt/supervise
sv_blocked_after=${TT_SUPERVISE_BLOCKED:-600}
sv_facts_every=${TT_SUPERVISE_FACTS:-180}
# How long a task stays stopped (done, asking) before it counts: an agent stops for a second each time a
# background subagent finishes.
sv_settle=${TT_SUPERVISE_SETTLE:-60}
sv_same_failure=3
sv_gh_timeout=30

# sv_say <text>: a line for the journal.
sv_say() { printf '%s\n' "$1"; }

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

# sv_out <task pane> <line>: a line for the task's orchestrator, sent with the rest at the end of the tick.
sv_out() {
    printf '%s\t%s\n' "$1" "$2" >>"$dir/outbox"
    sv_say "→ orch: $2"
}

# sv_orch <task pane>: the orchestrator the task reports to: its @orch while that's an agent in an orchestrator window
# of the session ($s), else the session's first orchestrator agent.
sv_orch() {
    local want
    want=$(tmux display -p -t "$1" '#{@orch}' 2>/dev/null) || want=
    tmux list-panes -s -t "$s" -F "$(formats '#{pane_id}' '#{@role}' "#{?$live,#{@agent},}")" |
        awk -F'\t' -v want="$want" '$2 == "orchestrator" && $3 != "" {
            if ($1 == want) { print $1; found = 1; exit } if (!any) any = $1 }
            END { if (!found && any) print any }'
}

# sv_base <path> <branch> <root>: the task's base: what tt new recorded, else the repo's default branch.
sv_base() {
    git -C "$1" config "branch.$2.ttBase" 2>/dev/null ||
        git -C "$3" rev-parse --abbrev-ref origin/HEAD 2>/dev/null ||
        git -C "$3" symbolic-ref --short HEAD 2>/dev/null || echo main
}

# The jq for gh pr list: the newest pull request whose head is the branch, in any state: number, state (draft, open,
# merged, closed), the commit it's at, checks (none, failing, pending, passing), and the failing ones, each its name
# and link. No pull request, an empty list, prints nothing.
# shellcheck disable=SC2016 # jq's variables
sv_pr_jq='.[0] // empty | (.statusCheckRollup // []) as $r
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
# pr_head, checks, failing: empty without a pull request; pr "?" when gh failed or took over $sv_gh_timeout seconds,
# which says nothing either way.
sv_facts() {
    local branch=$1 path=$2 root=$3 out
    base=$(sv_base "$path" "$branch" "$root")
    ahead=$(git -C "$path" rev-list --count "$base..HEAD" 2>/dev/null) || ahead='?'
    head=$(git -C "$path" rev-parse HEAD 2>/dev/null) || head=
    base_at=$(git -C "$path" rev-parse -q --verify "$base^{commit}" 2>/dev/null) || base_at=gone
    pr='' pr_state='' pr_head='' checks='' failing=''
    if ! out=$(cd "$path" && timeout "$sv_gh_timeout" gh pr list --head "$branch" --state all --limit 1 \
        --json number,isDraft,state,headRefOid,statusCheckRollup --jq "$sv_pr_jq" 2>/dev/null); then
        pr='?'
        return 0
    fi
    IFS=$us read -r pr pr_state pr_head checks failing <<<"$out"
}

# sv_describe: the facts sv_facts read, as a line: "3 commits ahead of main, draft PR #230, checks: none".
sv_describe() {
    local s=s line
    [ "$ahead" != 1 ] || s=
    line="$ahead commit$s ahead of $base"
    if [ "$pr" = '?' ]; then
        line+=", PR unknown (gh failed)$(sv_last_known)"
    elif [ -z "$pr" ]; then
        line+=", no PR"
    else
        line+=", $pr_state PR #$pr, checks: $checks"
        [ "$pr_head" = "$head" ] || line+=" (on an older commit: HEAD isn't pushed)"
    fi
    printf '%s\n' "$line"
}

# sv_last_known: what was last known of the task's pull request ($key.facts.pr), as "; last known: draft PR #7,
# checks: passing".
sv_last_known() {
    local n state head checks
    read -r n state head checks 2>/dev/null <"$key.facts.pr" || return 0
    if [ -n "$n" ]; then
        printf '; last known: %s PR #%s, checks: %s' "$state" "$n" "$checks"
    else
        printf '; last known: no PR'
    fi
}

# sv_summary: what the orchestrator was last told of a task's pull request, to tell it again only when it changes.
sv_summary() { printf '%s\n' "$pr $pr_state $pr_head $checks"; }

# sv_failing <branch> <pane>: a stopped task's checks fail on what it pushed: it gets them (sv_to_task), unless
# they're the same ones for the third time in a row; then the orchestrator is told.
sv_failing() {
    local branch=$1 pane=$2 f prev n=1
    f=$dir/$(sv_key "$branch").fail
    IFS=$us read -r prev n 2>/dev/null <"$f" && [ "$prev" = "$failing" ] && n=$((n + 1)) || n=1
    printf '%s%s%s\n' "$failing" "$us" "$n" >"$f"
    if [ "$n" -ge "$sv_same_failure" ]; then
        sv_out "$pane" "$branch ($pane) stopped $n times on the same failure: $failing"
    else
        sv_to_task "$branch" "$pane" \
            "Checks fail on PR #$pr: $failing. gh pr checks and gh run view --log-failed show why."
    fi
}

# sv_to_task <branch> <pane> <text>: the text goes to the task. A draft of its person's in its composer (tt send's
# exit 4) keeps it in $key.resend, for sv_resend to try again each tick; any other refusal goes to the orchestrator.
sv_to_task() {
    local branch=$1 pane=$2 text=$3 rc=0 f
    f=$dir/$(sv_key "$branch").resend
    (send "$pane" "$text" >/dev/null 2>&1) || rc=$?
    case $rc in
    0)
        rm -f "$f"
        sv_say "→ $branch: ${text%%:*}"
        ;;
    4)
        [ -f "$f" ] || sv_say "→ $branch: waits on its person's draft: ${text%%:*}"
        printf '%s%s%s\n' "$pane" "$us" "$text" >"$f"
        ;;
    *)
        rm -f "$f"
        sv_out "$pane" "$branch ($pane) couldn't be sent: $text"
        ;;
    esac
}

# sv_resend: what waits on a task's draft (sv_to_task) goes to it once the draft is gone. A task that works again
# (its person submitted it) drops it: its next stop is told afresh.
sv_resend() {
    local f pane text branch
    for f in "$dir"/*.resend; do
        [ -f "$f" ] || continue
        IFS=$us read -r pane text <"$f"
        branch=$(tmux display -p -t "$pane" '#{@task}' 2>/dev/null) || branch=
        if [ -z "$branch" ]; then rm -f "$f"; else sv_to_task "$branch" "$pane" "$text"; fi
    done
}

# sv_stopped <branch> <pane> [asked]: a task stopped: what it asks, if it asks, and its facts go to the orchestrator,
# once for that stop; or, done, its failing checks to it.
sv_stopped() {
    local branch=$1 pane=$2 asked=${3:-} path key base ahead head base_at pr pr_state pr_head checks failing
    path=$(tmux display -p -t "$pane" '#{@task_path}' 2>/dev/null) || path=
    [ -d "$path" ] || return 0
    sv_facts "$branch" "$path" "$root"
    key=$dir/$(sv_key "$branch")
    [ "$pr" = '?' ] || sv_summary >"$key.facts.pr"
    if [ -n "$asked" ]; then
        sv_out "$pane" "$branch ($pane) asks: $asked [$(sv_describe)]"
        return
    fi
    if [ "$checks" = failing ] && [ "$pr_head" = "$head" ]; then
        sv_failing "$branch" "$pane"
        return
    fi
    rm -f "$key.fail"
    sv_out "$pane" "$branch ($pane) stopped: $(sv_describe)"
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

# sv_read: acts on what the log says since the last tick. A task that stops (done, or asking) is noted, not told: an
# agent whose background work (subagents) finishes stops for a second, then works on. sv_settled tells it. One out of
# usage (limited) is told at once: it won't work on.
sv_read() {
    local t pane branch agent state asked key
    while IFS=$us read -r t pane branch agent state asked; do
        [ -n "$branch" ] || continue
        key=$dir/$(sv_key "$branch")
        case $state in
        blocked) [ -f "$key.blocked" ] || printf '%s%s%s%s%s\n' "$t" "$us" "$pane" "$us" "$asked" >"$key.blocked" ;;
        asking | "done")
            rm -f "$key.blocked"
            printf '%s%s%s%s%s%s%s%s%s\n' "$t" "$us" "$pane" "$us" "$branch" "$us" "$state" "$us" "$asked" >"$key.stop"
            ;;
        limited)
            rm -f "$key.blocked" "$key.stop"
            sv_out "$pane" "$branch ($pane) out of usage: ${asked:-usage limit reached}"
            ;;
        *) rm -f "$key.blocked" "$key.stop" "$key.resend" ;;
        esac
    done < <(sv_events | fields)
}

# sv_settled: a task stopped $sv_settle seconds ago, and stopped the same way still, is told: what it asks, or its
# facts (sv_stopped). One that worked again in between never stopped.
sv_settled() {
    local f t pane branch state asked now
    now=$(date +%s)
    for f in "$dir"/*.stop; do
        [ -f "$f" ] || continue
        IFS=$us read -r t pane branch state asked <"$f"
        [ $((now - t)) -ge "$sv_settle" ] || continue
        rm -f "$f"
        [ "$(tmux display -p -t "$pane" "$live_state" 2>/dev/null)" = "$state" ] || continue
        if [ "$state" = asking ]; then
            sv_stopped "$branch" "$pane" "${asked:-(no question)}"
        else
            sv_stopped "$branch" "$pane"
        fi
    done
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
        branch=$(tmux display -p -t "$pane" "#{@task}")
        TMUX_PANE=$pane alert blocked "$asked"
        printf '%s%s%s%s%s%stold\n' "$t" "$us" "$pane" "$us" "$asked" "$us" >"$f"
        sv_out "$pane" "$branch ($pane) has been blocked $(((now - t) / 60)) min on a prompt only its person can answer ($asked); they were notified"
    done
}

# sv_poll: every $sv_facts_every seconds, git and gh for each task of the session. The first look at a task only
# notes its facts; after that, a base that moved is told, and a pull request whose facts changed while its task is
# stopped, done (the stop itself was told once, by sv_stopped): failing checks go to the task (sv_failing), the rest
# to the orchestrator. A task at work is left until it stops.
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
            if [ "$base_at" = gone ]; then sv_out "$pane" "$branch ($pane): its base $base is gone"; else
                sv_out "$pane" "$branch ($pane): its base $base moved to ${base_at:0:7}"
            fi
        fi
        echo "$base_at" >"$key.facts.base"
        # A stop not settled yet (sv_settled) is no stop. A question is told once, with the facts then: its answer is
        # what matters, not checks finishing meanwhile.
        case $state in done) [ ! -f "$key.stop" ] || continue ;; *) continue ;; esac
        # A failed look at gh is no change.
        [ "$pr" != '?' ] || continue
        if ! IFS= read -r prev 2>/dev/null <"$key.facts.pr"; then
            sv_summary >"$key.facts.pr"
            continue
        fi
        [ "$prev" != "$(sv_summary)" ] || continue
        sv_summary >"$key.facts.pr"
        if [ "$checks" = failing ] && [ "$pr_head" = "$head" ]; then
            sv_failing "$branch" "$pane"
        else
            [ "$checks" = failing ] || rm -f "$key.fail"
            sv_out "$pane" "$branch ($pane) PR changed, still stopped: $(sv_describe)"
        fi
    done < <(tmux list-panes -s -t "$s" \
        -F "$(formats "#{pane_id}" "#{@task}" "#{@task_path}" "$live_state")" | fields)
}

# sv_flush: what's in the outbox goes to each task's orchestrator (sv_orch), all of its lines in one tt send; kept for
# the next tick when there's no orchestrator to take them (none running, blocked on a prompt, or its composer holding
# its person's draft).
sv_flush() {
    local task line orch keep=''
    local -A to=() raw=()
    [ -s "$dir/outbox" ] || return 0
    while IFS=$us read -r task line; do
        orch=$(sv_orch "$task")
        if [ -z "$orch" ] || [ "$(tmux display -p -t "$orch" '#{@agent_state}')" = blocked ]; then
            keep+=$task$tab$line$'\n'
            continue
        fi
        to[$orch]+="- $line"$'\n'
        raw[$orch]+=$task$tab$line$'\n'
    done < <(fields <"$dir/outbox")
    for orch in "${!to[@]}"; do
        (send "$orch" "tt supervise:
${to[$orch]%$'\n'}" >/dev/null) || keep+=${raw[$orch]}
    done
    printf '%s' "$keep" >"$dir/outbox"
}

# supervise_tick <session name>: one pass for the session; fails when the session is gone.
supervise_tick() {
    local s sname=$1 root dir
    IFS=$us read -r s root < <(tmux display -p -t "=$sname:" "#{session_id}$us#{@repo}" 2>/dev/null) || return 1
    dir=$(sv_dir "$sname")
    mkdir -p "$dir"
    sv_read
    sv_resend
    sv_settled
    sv_blocked
    sv_poll
    sv_flush
}

# supervise <session name>: the loop, a tick every two seconds, one per session; what it does goes to its stdout,
# the journal. It ends with its session.
supervise() {
    local sname=$1 root pid
    root=$(tmux display -p -t "=$sname:" '#{@repo}' 2>/dev/null) || die "no session $sname"
    [ -n "$root" ] || die "$sname isn't a project session (tt proj)"
    ! pid=$(sv_running "$sname") || die "a supervisor already runs for $sname (pid $pid)"
    mkdir -p "$(sv_dir "$sname")"
    echo $$ >"$(sv_dir "$sname")/pid"
    trap 'rm -f "$(sv_dir "$sname")/pid"' EXIT
    trap 'exit 0' INT TERM
    sv_say "supervising $sname"
    while tmux has-session -t "=$sname" 2>/dev/null; do
        supervise_tick "$sname" || sv_say "tick failed"
        sleep 2
    done
    sv_say "$sname is gone"
}

# sv_session [session]: the session's name and repo, by default $TMUX_PANE's; dies unless it's a project session.
sv_session() {
    local s=${1:-}
    [ -n "$s" ] || s=$(tmux display -p -t "${TMUX_PANE:-}" '#{session_id}' 2>/dev/null) || die "no session"
    IFS=$us read -r sname root < <(tmux display -p -t "$s" "#{session_name}$us#{@repo}" 2>/dev/null) ||
        die "no session $s"
    [ -n "$root" ] || die "$sname isn't a project session (tt proj)"
}

# sv_unit <session name>: the supervisor's systemd user unit.
sv_unit() { printf 'tt-supervise-%s\n' "${1//[^A-Za-z0-9_.-]/_}"; }

# supervise_start [session]: the session's supervisor (by default $TMUX_PANE's), a systemd user service, unless one
# runs; prints what it did. It takes tt's environment: the tmux socket's, and the state and runtime directories.
supervise_start() {
    local sname root unit pid v env=()
    sv_session "${1:-}"
    unit=$(sv_unit "$sname")
    if pid=$(sv_running "$sname") || systemctl --user is-active --quiet "$unit" 2>/dev/null; then
        echo "$unit runs already"
        return 0
    fi
    for v in PATH HOME TMPDIR TMUX_TMPDIR XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR TT_WORKTREES \
        TT_SUPERVISE_BLOCKED TT_SUPERVISE_FACTS TT_SUPERVISE_SETTLE; do
        [ -z "${!v:-}" ] || env+=(-E "$v=${!v}")
    done
    # shellcheck disable=SC2154 # src is the absolute path set by tt.
    systemd-run --user --quiet --collect --unit="$unit" --slice=tt.slice "${env[@]}" "$src" _supervise "$sname" ||
        die "$unit didn't start"
    echo "started $unit"
}

# supervise_status [session]: whether the session's supervisor runs, and each task it watches: its state, and the
# orchestrator it reports to. Fails when none runs.
supervise_status() {
    local sname root unit pid s pane branch state up=0
    sv_session "${1:-}"
    unit=$(sv_unit "$sname")
    if pid=$(sv_running "$sname"); then
        echo "$unit: running (pid $pid), its log: journalctl --user -u $unit"
    else
        echo "$unit: not running; tt supervise start starts it"
        up=1
    fi
    s=$(tmux display -p -t "=$sname:" '#{session_id}')
    while IFS=$us read -r pane branch state; do
        [ -n "$branch" ] || continue
        printf '%s (%s) %s → %s\n' "$branch" "$pane" "${state:-idle}" "$(sv_orch "$pane")"
    done < <(tmux list-panes -s -t "$s" -F "$(formats '#{pane_id}' '#{@task}' "$live_state")" | fields)
    return "$up"
}

# supervise_up: tt up's part: a supervisor for each project session with a task.
supervise_up() {
    local s
    while read -r s; do
        (supervise_start "$s" >/dev/null 2>&1) || true
    done < <(tmux list-windows -a -F "#{session_id}$tab#{@kind}$tab#{@task}" 2>/dev/null |
        awk -F'\t' '$2 == "agent" && $3 != "" && !seen[$1]++ { print $1 }')
}

# dispatched <pane>: tt new, restore and send, once they've handed the pane work. From an orchestrator's agent, a pane
# of its own session reports to it from now on (@orch on its window), and the session's supervisor starts unless it
# runs.
dispatched() {
    local me=${TMUX_PANE:-} s role agent out
    [ -n "$me" ] && [ "$1" != "$me" ] || return 0
    IFS=$us read -r s role agent < <(tmux display -p -t "$me" "#{session_id}$us#{@role}$us#{?$live,#{@agent},}" \
        2>/dev/null) || return 0
    [ "$role" = orchestrator ] && [ -n "$agent" ] || return 0
    [ "$(tmux display -p -t "$1" '#{session_id}')" != "$s" ] || tmux set -w -t "$1" @orch "$me"
    out=$(supervise_start "$s" 2>&1) || true
    case $out in *" runs already") ;; *) echo "tt: $out" >&2 ;; esac
}
