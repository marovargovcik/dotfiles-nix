# shellcheck shell=bash
# A pane's conversations, one per agent, and the start of an agent on them: its own conversation back, and when the
# pane was on the other agent, the pickup: what tells it where that one left off. The pickup is its first prompt only
# when there's a turn to carry on (one cut off, a question to ask again, a prompt given). An agent that had finished
# starts with no prompt, which costs nothing until someone types: the pickup waits in the pane's @agent_pickup, and
# the first prompt's hook (tt state working) adds it to that prompt as context.

[ -z "${tt_lib_takeover:-}" ] || return 0
tt_lib_takeover=1

# shellcheck source=mux.sh
source "${BASH_SOURCE[0]%/*}/mux.sh"
# shellcheck source=agent.sh
source "${BASH_SOURCE[0]%/*}/agent.sh"

# A pane's conversations, tab-separated: the session of the agent on it, that agent, each agent's session and
# transcript, and when tt switch last moved it. $open and the archive log keep them as their last columns, so a
# line written before there were two agents (the session alone) still reads.
# shellcheck disable=SC2034 # used by the files that source this one
convs=$(formats '#{@agent_session}' '#{@agent}' '#{@agent_session_claude}' '#{@agent_session_codex}' \
    '#{@agent_transcript_claude}' '#{@agent_transcript_codex}' '#{@agent_switched}')

# A pane's pickup as one more field of a record, the last one, so a line written without still reads: its newlines are
# \036 there and its tabs \035, which run_agent turns back.
# shellcheck disable=SC2034 # used by the files that source this one
pickup_field=$'#{s/\n/\036/;s/\t/\035/:@agent_pickup}'

# Each transcript's messages as one JSON array a line, timestamp, role and text, without tool calls and their output,
# which make up most of a transcript. $since leaves out the older ones.
# shellcheck disable=SC2016 # jq's variables
claude_jq='select((.type == "user" or .type == "assistant") and .timestamp >= $since)
    | [.timestamp, .type, (.message.content | if type == "string" then . else map(.text // empty) | join("\n") end)]
    | select(.[2] != "")'
# shellcheck disable=SC2016 # jq's variables
codex_jq='select(.type == "response_item" and .payload.type == "message" and .timestamp >= $since
        and (.payload.role == "user" or .payload.role == "assistant"))
    | [.timestamp, .payload.role, (.payload.content | map(.text // empty) | join("\n"))]
    | select(.[2] != "" and (.[2] | startswith("<") | not))'

# agent_name <agent>: what the agent is called in a prompt.
agent_name() { case $1 in codex) echo Codex ;; *) echo Claude Code ;; esac }

# pickup <from> <transcript> <since> <waiting> <how>: what an agent taking a pane over from the other one needs: where
# its conversation is, with a command that prints the end of it, from the time given on (the last switch, when the
# incoming agent is back in its own conversation); and what it was waiting on its person for, if it was. How: now (a
# prompt to carry on with the work), limited (the same, the other one's turn cut off by its usage limit), or later
# (context for its person's next prompt, the other one having finished).
pickup() {
    local from=$1 transcript=$2 since=$3 waiting=$4 how=$5 name prog
    name=$(agent_name "$from")
    case $how in
    later) printf 'tt switch moved this pane from %s to you after %s had finished its turn. ' "$name" "$name" ;;
    limited) printf 'tt switch moved this pane from %s to you: its usage limit cut its turn off. Take its work over. ' \
        "$name" ;;
    *) printf 'tt switch moved this pane from %s to you: take its work over. ' "$name" ;;
    esac
    if [ -n "$transcript" ]; then
        if [ "$from" = codex ]; then prog=$codex_jq; else prog=$claude_jq; fi
        # On one line, in single quotes: the programs have none.
        prog=$(printf %s "$prog" | tr '\n' ' ' | tr -s ' ')
        printf 'Its conversation is in %s. Read the end of it first: this prints its messages, oldest first, ' \
            "$transcript"
        printf "without tool calls:\n\n    jq -c --arg since %q '%s' %q | tail -n 40\n\n" "$since" "$prog" "$transcript"
        [ -z "$since" ] || printf 'It took this pane over from you at %s; that lists only what came after. ' "$since"
        printf 'Then check git status and git diff'
    else
        printf 'Its conversation is not on record: check git status, git diff and git log'
    fi
    if [ "$how" = later ]; then
        printf ' to see where it left things, before you answer the prompt.'
    else
        printf ', work out what was in progress, and carry on with it.'
    fi
    [ -z "$waiting" ] || printf '\n\nWhen it stopped, %s was waiting on its person for this; ask them again:\n\n%s' \
        "$name" "$waiting"
}

# run_agent <pane> <agent> <prompt> <waiting> <conversations> [how [model [effort [profile [secret_ref [gateway]]]]]]: starts the agent at the pane's shell prompt on the
# pane's conversations ($convs, and $pickup_field from a record), tagging the pane with them. When another agent was on
# the pane, the pickup ($how: now, limited, later by default; later with a prompt given is now) starts the prompt, or
# waits in @agent_pickup for the first one; fresh starts a new conversation, with none. The same agent back gets the
# pickup recorded, still waiting. The switch's time is kept for the next one. The pane is
# tagged with the agent here, not left to its start hook: Codex runs that only at its first prompt, and an untagged
# pane is no agent's to tt (tt switch would pass it by). Its session stays unset, so the start still claims the pane;
# @agent_started has save (up.sh) record it meanwhile.
run_agent() {
    local pane=$1 to=$2 prompt=$3 waiting=$4 how=${6:-later} cur from sc sx tc tx since session transcript now
    local later='' kept p=(-p -t "$1")
    IFS=$us read -r cur from sc sx tc tx since kept <<<"$5"
    from=${from:-claude}
    # Tagged before each agent had its own: the agent's session is the pane's, and Claude Code's transcript is where
    # its directory and session say.
    if [ "$from" = codex ]; then sx=${sx:-$cur}; else sc=${sc:-$cur}; fi
    [ -n "$tc" ] || [ -z "$sc" ] || tc=$(claude_dir "$(tmux display -p -t "$pane" '#{pane_current_path}')")/$sc.jsonl
    # A conversation with no transcript never got a prompt (Claude Code writes none until then): nothing to resume.
    [ -z "$tc" ] || [ -e "$tc" ] || sc='' tc=''
    [ -z "$tx" ] || [ -e "$tx" ] || sx='' tx=''
    if [ "$to" = codex ]; then session=$sx; else session=$sc; fi
    [ "$how" != fresh ] || session=''
    if [ "$from" != "$to" ]; then
        now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        if [ "$how" != fresh ]; then
            if [ "$from" = codex ]; then transcript=$tx; else transcript=$tc; fi
            # Back in its own conversation, the incoming agent knows what came before the last switch.
            [ -n "$session" ] || since=''
            [ "$how" != later ] || [ -z "$prompt" ] || how=now
            if [ "$how" = later ]; then
                later=$(pickup "$from" "$transcript" "$since" '' later)
            else
                prompt=$(pickup "$from" "$transcript" "$since" "$waiting" "$how")${prompt:+$'\n\n'$prompt}
            fi
        fi
        # A pickup from an earlier switch is the other agent's: it goes either way.
        if [ -n "$later" ]; then
            tmux set "${p[@]}" @agent_pickup "$later"
        else
            tmux set -u "${p[@]}" @agent_pickup
        fi
    elif [ -n "$kept" ]; then
        tmux set "${p[@]}" @agent_pickup "$(tr '\035\036' '\t\n' <<<"$kept")"
    fi
    tmux set "${p[@]}" @agent "$to" \; set "${p[@]}" @agent_session_claude "$sc" \; set "${p[@]}" @agent_session_codex "$sx" \; \
        set "${p[@]}" @agent_transcript_claude "$tc" \; set "${p[@]}" @agent_transcript_codex "$tx" \; \
        set "${p[@]}" @agent_switched "${now:-$since}" \; set "${p[@]}" @agent_started "$(date +%s)"
    # Carrying on where the other agent was: a task working for its orchestrator (its person not talking to it) still
    # is, so the prompt counts as the orchestrator's (orch_prompted).
    [ -z "$prompt" ] || [ "$from" = "$to" ] || [ -z "$(tmux display -p -t "$pane" '#{@orch}')" ] ||
        [ "$(tmux display -p -t "$pane" '#{@agent_person}')" = 1 ] || tmux set "${p[@]}" @orch_pending 1
    mux_run "$pane" "$(resume_cmd "$to" "$session" "$prompt" "${@:7}")"
}
