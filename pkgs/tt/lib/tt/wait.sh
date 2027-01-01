# shellcheck shell=bash
# tt wait and tt report: how an orchestrator hears from its tasks. Nothing is typed into its prompt: Claude Code runs
# tt wait as a background command, which blocks until one of its tasks has something to tell, prints that and exits;
# the agent is woken by the command ending, and starts the next tt wait. Codex, which no command ending wakes, runs
# it in the foreground with --timeout, again each time it prints that nothing came (wait_how). What happens while it
# isn't waiting stays in the session's event log (events.sh), behind its own place in it, for the next tt wait. Its
# Stop hook (orch_stop) won't let its turn end while tasks report to it and no tt wait runs.
#
# A task's orchestrator is the one that started it, or last sent it work: its @orch names the orchestrator's @orch_id
# (mux_orch_id), set by dispatched; tt up keeps both. Only that one hears from it; a task with none, or whose
# orchestrator is gone, reports to no one. Several orchestrators in a session each read the log from their own place,
# and take their own tasks' lines.
#
# A prompt the orchestrator sent a task is marked (@orch_pending, until the task's prompt hook takes it); any other is
# its person's (@agent_person, orch_prompted): while they talk to it, its questions are theirs, not told.
#
# What it tells, facts only, never "done":
#   a task asking (its question), unless its person is talking to it; out of usage: at once
#   a task's own report (tt report, run in its pane): at once
#   a task stopped, once it has been for $wt_settle seconds (an agent stops for a second each time a background
#     subagent finishes): commits ahead of its base, PR, checks (none, pending, failing with which, passing). Not when
#     it's the same as last told and the orchestrator hasn't sent it work since: its person talking to it
#   a stopped task's PR changing (checks, merged), read with git and gh every $wt_facts_every seconds
#   a task's open or draft PR conflicting with its base on GitHub, once per conflict, stopped or not
#   a task blocked on a prompt for $wt_blocked_after seconds; its person gets a notification too
#   a task that hasn't taken the work sent it $wt_untaken_after seconds ago, and isn't working, once per sending; with
#     its hand-off never submitted, that tt send submits it
#
# What it keeps, a directory per orchestrator id in $wt_root/<session>: pid (the tt wait running, and the agent
# conversation it runs for), offset (how far into the log), outbox (what it has yet to print), facts.at (when git and
# gh were last read), and per task, by branch: .stop (since when it stopped, and how, until it settles), .blocked
# (since when, what it asks; then "told"), .told (when it was last told of, and its facts then), .pr (its PR as last
# known), .conflict (there while its PR's conflict has been told), .active (its last line in the log), .untaken (the
# sending it was told it hasn't taken).

[ -z "${tt_lib_wait:-}" ] || return 0
tt_lib_wait=1

# shellcheck source=events.sh
source "${BASH_SOURCE[0]%/*}/events.sh"
# shellcheck source=alert.sh
source "${BASH_SOURCE[0]%/*}/alert.sh"

wt_root=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/tt/wait
wt_blocked_after=${TT_WAIT_BLOCKED:-600}
wt_facts_every=${TT_WAIT_FACTS:-180}
wt_settle=${TT_WAIT_SETTLE:-60}
wt_untaken_after=${TT_WAIT_UNTAKEN:-180}
wt_tick=${TT_WAIT_TICK:-2}
wt_gh_timeout=30

# wt_dir <session name> <orchestrator id>: what that orchestrator's tt wait keeps.
wt_dir() { printf '%s/%s/%s\n' "$wt_root" "${1//\//_}" "$2"; }

# orch_id <pane>: the orchestrator's id, given one now when its window has none (made before ids were).
orch_id() {
    local id
    id=$(tmux display -p -t "$1" '#{@orch_id}' 2>/dev/null) || return 1
    if [ -z "$id" ]; then
        id=$(mux_orch_id)
        tmux set -w -t "$1" @orch_id "$id"
    fi
    printf '%s\n' "$id"
}

# wait_how <agent>: how that agent runs tt wait.
wait_how() {
    case $1 in
    codex) echo "run tt wait --timeout 300 in the foreground (a 6-minute command timeout), again each time it prints that nothing came" ;;
    *) echo "start tt wait as a background command (run_in_background)" ;;
    esac
}

# wt_key <branch>: the task's files in $dir, a branch as a file name.
wt_key() { printf '%s/%s\n' "$dir" "${1//\//%}"; }

# wt_out <line>: a line for the orchestrator, printed when the tick ends.
wt_out() { printf '%s\n' "$1" >>"$dir/outbox"; }

# wt_conv: the conversation in the orchestrator's pane ($me).
wt_conv() { tmux display -p -t "$me" '#{@agent_session}' 2>/dev/null; }

# wt_running: whether a tt wait runs for the orchestrator ($dir), for the conversation in its pane now: one left from
# an agent since gone wakes no one; prints its pid.
wt_running() {
    local pid conv
    IFS=$us read -r pid conv 2>/dev/null <"$dir/pid" || return 1
    kill -0 "$pid" 2>/dev/null && [ "$conv" = "$(wt_conv)" ] && echo "$pid"
}

# wt_init: a first look starts at the log's end: what happened before the orchestrator sent work isn't its.
wt_init() {
    local log
    [ ! -f "$dir/offset" ] || return 0
    log=$(event_log "$sname")
    if [ -f "$log" ]; then wc -c <"$log" | tr -d ' ' >"$dir/offset"; else echo 0 >"$dir/offset"; fi
}

# wt_mine <task pane>: whether the task reports to this orchestrator ($oid).
wt_mine() { [ "$(tmux display -p -t "$1" '#{@orch}' 2>/dev/null)" = "$oid" ]; }

# wt_base <path> <branch> <root>: the task's base: what tt new recorded, else the repo's default branch.
wt_base() {
    git -C "$1" config "branch.$2.ttBase" 2>/dev/null ||
        git -C "$3" rev-parse --abbrev-ref origin/HEAD 2>/dev/null ||
        git -C "$3" symbolic-ref --short HEAD 2>/dev/null || echo main
}

# The jq for gh pr list: the newest pull request whose head is the branch, in any state: number, state (draft, open,
# merged, closed), the commit it's at, checks (none, failing, pending, passing), whether it conflicts with its base
# (yes, no, or unknown while GitHub works that out; no unless it's open or a draft), its base, and the failing checks,
# each its name and link. No pull request, an empty list, prints nothing.
# shellcheck disable=SC2016 # jq's variables
wt_pr_jq='.[0] // empty | (.statusCheckRollup // []) as $r
    | [$r[] | select((.conclusion // .state // "") | test("^(FAILURE|TIMED_OUT|CANCELLED|ACTION_REQUIRED|STARTUP_FAILURE|ERROR)$"))] as $f
    | [.number,
       (if .state == "OPEN" then (if .isDraft then "draft" else "open" end) else .state | ascii_downcase end),
       .headRefOid,
       (if ($r | length) == 0 then "none" elif ($f | length) > 0 then "failing"
        elif any($r[]; (.status // "COMPLETED") != "COMPLETED" or ((.state // "") | test("^(PENDING|EXPECTED)$")))
        then "pending" else "passing" end),
       (if .state != "OPEN" or .mergeable == "MERGEABLE" then "no"
        elif .mergeable == "CONFLICTING" then "yes" else "unknown" end),
       .baseRefName,
       ($f | map((.name // .context) + " " + (.detailsUrl // .targetUrl // "")) | join(", "))]
    | map(tostring) | join("\u001f")'

# wt_facts <branch> <path>: reads git and gh for the task into base, ahead, head, and pr, pr_state, pr_head, checks,
# conflict, pr_base (the PR's own base), failing: empty without a pull request; pr "?" when gh failed or took over
# $wt_gh_timeout seconds, which says nothing either way.
wt_facts() {
    local branch=$1 path=$2 out
    base=$(wt_base "$path" "$branch" "$root")
    ahead=$(git -C "$path" rev-list --count "$base..HEAD" 2>/dev/null) || ahead='?'
    head=$(git -C "$path" rev-parse HEAD 2>/dev/null) || head=
    pr='' pr_state='' pr_head='' checks='' conflict='' pr_base='' failing=''
    if ! out=$(cd "$path" && timeout "$wt_gh_timeout" gh pr list --head "$branch" --state all --limit 1 \
        --json number,isDraft,state,headRefOid,statusCheckRollup,mergeable,baseRefName --jq "$wt_pr_jq" \
        2>/dev/null); then
        pr='?'
        return 0
    fi
    IFS=$us read -r pr pr_state pr_head checks conflict pr_base failing <<<"$out"
}

# wt_describe: the facts wt_facts read, as a line: "3 commits ahead of main, draft PR #230, checks: none".
wt_describe() {
    local s=s line
    [ "$ahead" != 1 ] || s=
    line="$ahead commit$s ahead of $base"
    if [ "$pr" = '?' ]; then
        line+=", PR unknown (gh failed)$(wt_last_known)"
    elif [ -z "$pr" ]; then
        line+=", no PR"
    else
        line+=", $pr_state PR #$pr, checks: $checks"
        [ -z "$failing" ] || line+=" ($failing)"
        [ "$pr_head" = "$head" ] || line+=" (on an older commit: HEAD isn't pushed)"
        [ "$conflict" != yes ] || line+=", conflicts with $pr_base"
    fi
    printf '%s\n' "$line"
}

# wt_last_known: what was last known of the task's pull request ($key.pr), as "; last known: draft PR #7, checks:
# passing".
wt_last_known() {
    local n state head checks
    read -r n state head checks 2>/dev/null <"$key.pr" || return 0
    if [ -n "$n" ]; then
        printf '; last known: %s PR #%s, checks: %s' "$state" "$n" "$checks"
    else
        printf '; last known: no PR'
    fi
}

# wt_summary: the task's pull request, to tell of it again only when it changes.
wt_summary() { printf '%s\n' "$pr $pr_state $pr_head $checks"; }

# wt_conflict_new: whether the task's PR conflicts with its base and that isn't told yet ($key.conflict), which it is
# from now. gh failing, or GitHub still working it out (as it does once the base moves), changes nothing.
wt_conflict_new() {
    [ "$pr" != '?' ] || return 1
    case $conflict in
    unknown) return 1 ;;
    yes)
        [ ! -f "$key.conflict" ] || return 1
        : >"$key.conflict"
        ;;
    *)
        rm -f "$key.conflict"
        return 1
        ;;
    esac
}

# wt_told: the facts are what the orchestrator was last told of the task ($key.told).
wt_told() { printf '%s%s%s\n' "$(date +%s)" "$us" "$head $ahead $(wt_summary)" >"$key.told"; }

# wt_tell <branch> <pane> <stopped|asks|reports> [text]: the task and its facts go to the orchestrator. A stop whose
# facts are what it was last told, with no work sent it since (@orch_sent), isn't news: its person talking to it.
wt_tell() {
    local branch=$1 pane=$2 kind=$3 text=${4:-} path key base ahead head pr pr_state pr_head checks conflict pr_base
    local failing
    local told_at told sent
    path=$(tmux display -p -t "$pane" '#{@task_path}' 2>/dev/null) || path=
    [ -d "$path" ] || return 0
    wt_facts "$branch" "$path"
    key=$(wt_key "$branch")
    [ "$pr" = '?' ] || wt_summary >"$key.pr"
    case $kind in
    asks)
        # Its person's question, in their own talk with it.
        [ "$(tmux display -p -t "$pane" '#{@agent_person}' 2>/dev/null)" != 1 ] || return 0
        wt_out "$branch ($pane) asks: $text [$(wt_describe)]"
        ;;
    reports) wt_out "$branch ($pane) reports: $text [$(wt_describe)]" ;;
    stopped)
        IFS=$us read -r told_at told 2>/dev/null <"$key.told" || told_at=0 told=
        sent=$(tmux display -p -t "$pane" '#{@orch_sent}' 2>/dev/null) || sent=
        [ "$told" != "$head $ahead $(wt_summary)" ] || [ "${sent:-0}" -gt "$told_at" ] || return 0
        wt_out "$branch ($pane) stopped: $(wt_describe)"
        ;;
    esac
    # The line just said any conflict: wt_poll needn't.
    wt_conflict_new || true
    wt_told
}

# wt_events: the log's lines since the offset: reports all, state changes each pane's last only (what it did before
# that is past), in order.
wt_events() {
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
    head -c "$size" "$dir/batch" | awk -F'\t' '{ line[NR] = $0; pane[NR] = $2; rep[NR] = $5 == "report"
            if (!rep[NR]) last[$2] = NR }
        END { for (i = 1; i <= NR; i++) if (rep[i] || last[pane[i]] == i) print line[i] }'
    echo $((offset + size)) >"$dir/offset"
}

# wt_read: acts on what the log says since the last tick, for this orchestrator's tasks. A stop (done, or asking) is
# noted, not told: wt_settled tells it. Out of usage, and a report, are told at once. Any line is the task at work
# (.active, for wt_untaken).
wt_read() {
    local t pane branch agent state asked key
    while IFS=$us read -r t pane branch agent state asked; do
        [ -n "$branch" ] || continue
        wt_mine "$pane" || continue
        key=$(wt_key "$branch")
        echo "$t" >"$key.active"
        case $state in
        blocked) [ -f "$key.blocked" ] || printf '%s%s%s%s%s\n' "$t" "$us" "$pane" "$us" "$asked" >"$key.blocked" ;;
        asking | "done")
            rm -f "$key.blocked"
            printf '%s%s%s%s%s%s%s%s%s\n' "$t" "$us" "$pane" "$us" "$branch" "$us" "$state" "$us" "$asked" >"$key.stop"
            ;;
        limited)
            rm -f "$key.blocked" "$key.stop"
            wt_out "$branch ($pane) out of usage: ${asked:-usage limit reached}"
            ;;
        report) wt_tell "$branch" "$pane" reports "$asked" ;;
        *) rm -f "$key.blocked" "$key.stop" ;;
        esac
    done < <(wt_events | fields)
}

# wt_settled: a task stopped $wt_settle seconds ago, and stopped the same way still, is told. One that worked again in
# between never stopped.
wt_settled() {
    local f t pane branch state asked now
    now=$(date +%s)
    for f in "$dir"/*.stop; do
        [ -f "$f" ] || continue
        IFS=$us read -r t pane branch state asked <"$f"
        [ $((now - t)) -ge "$wt_settle" ] || continue
        rm -f "$f"
        [ "$(tmux display -p -t "$pane" "$live_state" 2>/dev/null)" = "$state" ] || continue
        if [ "$state" = asking ]; then
            wt_tell "$branch" "$pane" asks "${asked:-(no question)}"
        else
            wt_tell "$branch" "$pane" stopped
        fi
    done
}

# wt_blocked: a task blocked for $wt_blocked_after seconds, and still blocked, gets its person notified, once, and the
# orchestrator told.
wt_blocked() {
    local f t pane asked told branch now
    now=$(date +%s)
    for f in "$dir"/*.blocked; do
        [ -f "$f" ] || continue
        IFS=$us read -r t pane asked told <"$f"
        [ -z "$told" ] && [ $((now - t)) -ge "$wt_blocked_after" ] || continue
        if [ "$(tmux display -p -t "$pane" "$live_state" 2>/dev/null)" != blocked ]; then
            rm -f "$f"
            continue
        fi
        branch=$(tmux display -p -t "$pane" "#{@task}")
        TMUX_PANE=$pane alert blocked "$asked"
        printf '%s%s%s%s%s%stold\n' "$t" "$us" "$pane" "$us" "$asked" "$us" >"$f"
        wt_out "$branch ($pane) has been blocked $(((now - t) / 60)) min on a prompt only its person can answer ($asked); they were notified"
    done
}

# wt_untaken: a task sent work $wt_untaken_after seconds ago that hasn't taken it (@orch_pending still set, no state
# change since @orch_sent) and isn't working is told, once per sending: its agent never started on it (an Enter the
# TUI dropped, a trust dialog, a crash). With its hand-off (@tt_handoff) still in its prompt, tt send submits that.
wt_untaken() {
    local now pane branch pending sent handoff state key active told line
    now=$(date +%s)
    while IFS=$us read -r pane branch pending sent handoff state; do
        [ -n "$branch" ] && [ "$pending" = 1 ] && [[ $sent =~ ^[0-9]+$ ]] || continue
        [ $((now - sent)) -ge "$wt_untaken_after" ] || continue
        case $state in working | blocked | limited) continue ;; esac
        wt_mine "$pane" || continue
        key=$(wt_key "$branch")
        read -r active 2>/dev/null <"$key.active" || active=0
        [ "$active" -lt "$sent" ] || continue
        read -r told 2>/dev/null <"$key.untaken" || told=
        [ "$told" != "$sent" ] || continue
        echo "$sent" >"$key.untaken"
        line="$branch ($pane) hasn't taken the work sent it $(((now - sent) / 60)) min ago"
        [ -z "$handoff" ] || [ ! -f "$handoff" ] ||
            line+="; its hand-off was never submitted: if its prompt holds it, tt send $pane <text> submits it, then the text"
        wt_out "$line"
    done < <(tmux list-panes -s -t "$s" -F "$(formats '#{pane_id}' '#{@task}' '#{@orch_pending}' '#{@orch_sent}' \
        '#{@tt_handoff}' "$live_state")" | fields)
}

# wt_poll: every $wt_facts_every seconds, git and gh for each of the orchestrator's tasks. The first look at a task
# only notes its facts, but tells a conflict. After that: a PR that starts conflicting with its base, at work or not;
# and a stopped task's PR whose facts changed, left while the task works or its stop hasn't settled.
wt_poll() {
    local at now pane branch path state key base ahead head pr pr_state pr_head checks conflict pr_base failing prev
    now=$(date +%s)
    read -r at 2>/dev/null <"$dir/facts.at" || at=0
    [ $((now - at)) -ge "$wt_facts_every" ] || return 0
    echo "$now" >"$dir/facts.at"
    ! git -C "$root" remote get-url origin >/dev/null 2>&1 ||
        GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND='ssh -o BatchMode=yes' git -C "$root" fetch -q origin 2>/dev/null || true
    while IFS=$us read -r pane branch path state; do
        [ -n "$branch" ] && [ -d "$path" ] || continue
        wt_mine "$pane" || continue
        key=$(wt_key "$branch")
        wt_facts "$branch" "$path"
        if wt_conflict_new; then
            wt_out "$branch ($pane) PR #$pr conflicts with $pr_base"
        fi
        case $state in done) [ ! -f "$key.stop" ] || continue ;; *) continue ;; esac
        # A failed look at gh is no change.
        [ "$pr" != '?' ] || continue
        if ! IFS= read -r prev 2>/dev/null <"$key.pr"; then
            wt_summary >"$key.pr"
            continue
        fi
        [ "$prev" != "$(wt_summary)" ] || continue
        wt_summary >"$key.pr"
        wt_out "$branch ($pane) PR changed, still stopped: $(wt_describe)"
        wt_told
    done < <(tmux list-panes -s -t "$s" \
        -F "$(formats "#{pane_id}" "#{@task}" "#{@task_path}" "$live_state")" | fields)
}

# wt_flush: prints what's in the outbox, and empties it; fails when there's nothing.
wt_flush() {
    [ -s "$dir/outbox" ] || return 1
    cat "$dir/outbox"
    : >"$dir/outbox"
}

# wt_tasks: whether any live task reports to the orchestrator.
wt_tasks() {
    local pane branch
    while IFS=$us read -r pane branch; do
        [ -n "$branch" ] && wt_mine "$pane" && return 0
    done < <(tmux list-panes -s -t "$s" -F "$(formats '#{pane_id}' '#{@task}')" | fields)
    return 1
}

# wt_setup: the orchestrator ($TMUX_PANE) into me and oid, its session into s, sname and root, its directory into dir;
# dies outside an orchestrator window.
wt_setup() {
    local role
    me=${TMUX_PANE:-}
    [ -n "$me" ] || die "tt wait runs in an orchestrator's pane"
    IFS=$us read -r s sname root role < <(tmux display -p -t "$me" \
        "#{session_id}$us#{session_name}$us#{@repo}$us#{@role}" 2>/dev/null) || die "no pane $me"
    [ "$role" = orchestrator ] || die "tt wait is for an orchestrator; $me isn't in an orchestrator window"
    oid=$(orch_id "$me")
    dir=$(wt_dir "$sname" "$oid")
    mkdir -p "$dir"
    wt_init
}

# wait_tick: one pass; prints what there is to tell, and fails when there's nothing.
wait_tick() {
    wt_read
    wt_settled
    wt_blocked
    wt_untaken
    wt_poll
    wt_flush
}

# wait_cmd [--timeout <seconds>]: blocks until one of the orchestrator's tasks has something to tell, prints it, exits.
# Exits 3 when no task reports to it; with --timeout, 0 once that long passed with nothing. One at a time per
# orchestrator: another one says so and exits. It ends, saying nothing, once its pane holds another conversation or
# none: no one is left to read it.
wait_cmd() {
    local me oid s sname root dir pid conv timeout='' end=''
    case $#:${1:-} in
    0:) ;;
    2:--timeout)
        [[ $2 =~ ^[0-9]+$ ]] || die "usage: tt wait [--timeout <seconds>]"
        timeout=$2
        ;;
    *) die "usage: tt wait [--timeout <seconds>]" ;;
    esac
    wt_setup
    if pid=$(wt_running); then
        echo "tt wait already runs for $me (pid $pid); it reports when there's something"
        return 0
    fi
    conv=$(wt_conv)
    printf '%s%s%s\n' "$$" "$us" "$conv" >"$dir/pid"
    # shellcheck disable=SC2064 # $dir now: it's local, gone by the time the script exits
    trap "rm -f $(printf %q "$dir/pid")" EXIT
    trap 'exit 0' INT TERM
    [ -z "$timeout" ] || end=$(($(date +%s) + timeout))
    while ! wait_tick; do
        if ! wt_tasks; then
            echo "no task reports to $me; nothing to wait for"
            return 3
        fi
        if [ -n "$end" ] && [ "$(date +%s)" -ge "$end" ]; then
            echo "nothing came in ${timeout}s; run tt wait again"
            return 0
        fi
        [ "$(wt_conv)" = "$conv" ] || return 0
        sleep "$wt_tick"
    done
}

# wait_once: one pass of tt wait, for the tests.
wait_once() {
    local me oid s sname root dir
    wt_setup
    wait_tick || true
}

# report <text>: run in a task's pane, a line for its orchestrator, told at once with the task's facts.
report() {
    local text=${1:-} task agent
    [ -n "$text" ] || die "report needs a text"
    [ -n "${TMUX_PANE:-}" ] || die "tt report runs in a task's pane"
    IFS=$us read -r task agent < <(tmux display -p -t "$TMUX_PANE" "#{@task}$us#{@agent}" 2>/dev/null) ||
        die "no pane $TMUX_PANE"
    [ -n "$task" ] || die "tt report runs in a task's pane; $TMUX_PANE isn't one"
    log_event "${agent:-agent}" report "$text"
}

# dispatched <pane> [prompt]: tt new, restore and send, just before they hand the pane work. From an orchestrator's
# agent, a pane of its own session reports to it from now on (@orch on its window), its work sent now (@orch_sent),
# and a prompt given is the orchestrator's (@orch_pending, for orch_prompted). Without a tt wait running for that
# orchestrator, it says how to hear from the pane.
dispatched() {
    local me=${TMUX_PANE:-} s sname role agent oid dir
    [ -n "$me" ] && [ "$1" != "$me" ] || return 0
    IFS=$us read -r s sname role agent < <(tmux display -p -t "$me" \
        "#{session_id}$us#{session_name}$us#{@role}$us#{?$live,#{@agent},}" 2>/dev/null) || return 0
    [ "$role" = orchestrator ] && [ -n "$agent" ] || return 0
    [ "$(tmux display -p -t "$1" '#{session_id}')" = "$s" ] || return 0
    oid=$(orch_id "$me")
    tmux set -w -t "$1" @orch "$oid" \; set -w -t "$1" @orch_sent "$(date +%s)"
    [ -z "${2:-}" ] || tmux set -p -t "$1" @orch_pending 1
    dir=$(wt_dir "$sname" "$oid")
    mkdir -p "$dir"
    wt_init
    wt_running >/dev/null || echo "tt: $1 reports to $me; to hear from it, $(wait_how "$agent")" >&2
}

# orch_prompted: tt state's part when a prompt is submitted in $TMUX_PANE: the orchestrator's (@orch_pending, taken
# now), or, in a task an orchestrator has sent work, its person's (@agent_person) until the orchestrator sends again.
orch_prompted() {
    local pending orch
    IFS=$us read -r pending orch < <(tmux display -p -t "$TMUX_PANE" "#{@orch_pending}$us#{@orch}") || return 0
    if [ -n "$pending" ]; then
        tmux set -pu -t "$TMUX_PANE" @orch_pending \; set -pu -t "$TMUX_PANE" @agent_person
    elif [ -n "$orch" ]; then
        tmux set -p -t "$TMUX_PANE" @agent_person 1
    fi
}

# orch_stop <agent> <stop_hook_active>: tt state's part when an orchestrator's turn ends: while tasks report to it and
# no tt wait runs (one just started gets a second to say so), its Stop hook blocks the stop, with what to run. Once a
# turn: one the hook already carried on (stop_hook_active) ends.
orch_stop() {
    local agent=$1 me=$TMUX_PANE s sname role oid dir i
    [ "$2" != true ] || return 0
    IFS=$us read -r s sname role oid < <(tmux display -p -t "$me" \
        "#{session_id}$us#{session_name}$us#{@role}$us#{@orch_id}" 2>/dev/null) || return 0
    [ "$role" = orchestrator ] && [ -n "$oid" ] || return 0
    wt_tasks || return 0
    dir=$(wt_dir "$sname" "$oid")
    for i in 1 2 3 4 5 6 7 8 9 10; do
        ! wt_running >/dev/null || return 0
        [ "$i" = 10 ] || sleep 0.1
    done
    jq -n --arg r "Tasks report to you and no tt wait runs for you: $(wait_how "$agent") before you end your turn." \
        '{decision: "block", reason: $r}'
}
