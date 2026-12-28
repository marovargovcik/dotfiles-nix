#!/usr/bin/env bats
# tt state, run by the agent's hooks, and tt count, the status line's sum of what needs looking at.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    pane=$(pane_of "$TT_WORKTREES/app/task")
    eventually runs "$pane" claude
}

teardown() {
    teardown_tt
}

# notified <n>: whether there were n notifications.
notified() { [ "$(wc -l <"$tmp/notified")" -eq "$1" ]; }

# hook <state> <json> [agent]: tt state as the agent's hook in the task's pane runs it.
hook() { TMUX_PANE=$pane "$tt" state "$1" ${3:+"$3"} <<<"$2"; }

@test "start tags the pane with the agent and its session, and records it for tt up" {
    hook start '{"session_id": "s1", "source": "startup"}'
    assert_equal "$(tag "$pane" @agent) $(tag "$pane" @agent_session)" "claude s1"
    run cut -f5,8 "$XDG_STATE_HOME/tt/open.tsv"
    assert_output "task$(printf "\t")s1"
}

@test "start also keeps the session and transcript as that agent's own" {
    hook start '{"session_id": "s1", "transcript_path": "/t/s1.jsonl", "source": "startup"}'
    hook start '{"session_id": "x1", "transcript_path": "/t/x1.jsonl", "source": "clear"}' codex
    assert_equal "$(tag "$pane" @agent_session_claude) $(tag "$pane" @agent_transcript_claude)" "s1 /t/s1.jsonl"
    assert_equal "$(tag "$pane" @agent_session_codex) $(tag "$pane" @agent_transcript_codex)" "x1 /t/x1.jsonl"
    hook clear '{"session_id": "x1"}' codex
    assert_equal "$(tag "$pane" @agent_session_claude)" s1
}

@test "a state change tags the pane, not seen while nobody looks at it" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s1"}'
    assert_equal "$(tag "$pane" @agent_state)" working
    tmux set -p -t "$pane" @agent_seen 1
    hook "done" '{"session_id": "s1"}'
    assert_equal "$(tag "$pane" @agent_state)" "done"
    assert_equal "$(tag "$pane" @agent_seen)" ""
}

@test "the same state again changes nothing" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook "done" '{"session_id": "s1"}'
    tmux set -p -t "$pane" @agent_seen 1
    hook "done" '{"session_id": "s1"}'
    assert_equal "$(tag "$pane" @agent_seen)" 1
}

@test "events from another session in the pane are ignored" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s2"}'
    assert_equal "$(tag "$pane" @agent_state)" ""
}

@test "a start from a claude -p inside the agent leaves the pane to the agent" {
    # An agent no process above the hook is named after, as for a claude -p off the terminal: the tests may run
    # inside a real claude.
    hook start '{"session_id": "s1", "source": "startup"}' codex
    hook start '{"session_id": "s2", "source": "startup"}' codex
    assert_equal "$(tag "$pane" @agent_session)" s1
}

@test "/clear and /resume switch the pane to the new session" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook start '{"session_id": "s2", "source": "clear"}'
    assert_equal "$(tag "$pane" @agent_session)" s2
}

@test "clear removes the session's tags, and leaves the pane to the agent" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s1"}'
    hook clear '{"session_id": "s1"}'
    assert_equal "$(tag "$pane" @agent_session)$(tag "$pane" @agent_state)" ""
    assert_equal "$(tag "$pane" @agent)" claude
}

@test "another agent's hooks name it" {
    hook start '{"session_id": "s1", "source": "startup"}' codex
    assert_equal "$(tag "$pane" @agent)" codex
}

@test "an unknown state is refused" {
    run hook sleeping '{"session_id": ""}'
    assert_failure
    assert_output "tt: state is start, working, done, asking, blocked, limited, failed or clear"
}

@test "a turn that ends in a question is asking, not done" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook "done" '{"session_id": "s1", "last_assistant_message": "Ticket: Fix the login.\n\nShould I go ahead?\n"}'
    assert_equal "$(tag "$pane" @agent_state)" asking
}

@test "a question in markdown counts too; one earlier in the text doesn't" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook "done" '{"session_id": "s1", "last_assistant_message": "Here it is.\n**Go ahead?**"}'
    assert_equal "$(tag "$pane" @agent_state)" asking
    hook working '{"session_id": "s1"}'
    hook "done" '{"session_id": "s1", "last_assistant_message": "Why did it fail? A typo.\nFixed it."}'
    assert_equal "$(tag "$pane" @agent_state)" "done"
}

@test "without last_assistant_message, the question is read from the end of the transcript" {
    hook start '{"session_id": "s1", "source": "startup"}'
    {
        echo '{"type": "assistant", "message": {"content": [{"type": "text", "text": "Done?"}]}}'
        echo '{"type": "user", "message": {"content": "go on"}}'
        echo '{"type": "assistant", "message": {"content": [{"type": "text", "text": "Title: Fix it."}, {"type": "text", "text": "Shall I start?"}]}}'
        echo '{"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash"}]}}'
        printf '{"type": "system", "trunc'
    } >"$tmp/transcript.jsonl"
    hook "done" '{"session_id": "s1", "transcript_path": "'"$tmp/transcript.jsonl"'"}'
    assert_equal "$(tag "$pane" @agent_state)" asking
}

@test "Codex's question counts too" {
    hook start '{"session_id": "x1", "source": "startup"}' codex
    hook "done" '{"session_id": "x1", "last_assistant_message": "Want me to open the PR?"}' codex
    assert_equal "$(tag "$pane" @agent_state)" asking
}

@test "a state change records when it began" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s1"}'
    since=$(tag "$pane" @agent_since)
    assert [ $(($(date +%s) - since)) -le 2 ]
    hook clear '{"session_id": "s1"}'
    assert_equal "$(tag "$pane" @agent_since)" ""
}

@test "an agent nobody looks at notifies when it's done, asks or is blocked; once per state, and not for working" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s1"}'
    hook "done" '{"session_id": "s1", "last_assistant_message": "## Fixed the login\n\nTests pass."}'
    eventually notified 1
    hook "done" '{"session_id": "s1", "last_assistant_message": "Again."}'
    hook working '{"session_id": "s1"}'
    hook "done" '{"session_id": "s1", "last_assistant_message": "Ticket: [NUX-1] Fix it\nGo ahead?"}'
    eventually notified 2
    hook working '{"session_id": "s1"}'
    hook blocked '{"session_id": "s1", "tool_name": "Bash"}'
    eventually notified 3
    sleep 0.3
    run cat "$tmp/notified"
    assert_line --index 0 "--id-fd=3|-a|tt|-u|normal|-A|default=Go|app: task — ✓ done|Fixed the login"
    # Each replaces the pane's one before.
    assert_line --index 1 "--id-fd=3|-a|tt|-u|critical|-r|42|-A|default=Go|app: task — ? asks you|Go ahead?"
    assert_line --index 2 "--id-fd=3|-a|tt|-u|critical|-r|42|-A|default=Go|app: task — ⚠ waiting on you|wants to use Bash"
    assert_equal "${#lines[@]}" 3
}

@test "a pane's notification goes once the pane is seen" {
    hook start '{"session_id": "s1", "source": "startup"}'
    # shellcheck disable=SC2016 # expanded by the stub
    stub makoctl 'echo "$*" >>"'"$tmp"'/makoctl.log"'
    hook "done" '{"session_id": "s1", "last_assistant_message": "Fixed it."}'
    eventually test -s "$XDG_RUNTIME_DIR/tt-alerts/${pane#%}"
    "$tt" _unalert "$pane"
    assert_equal "$(cat "$tmp/makoctl.log")" "dismiss -n 42"
    "$tt" _unalert "$pane"
    assert_equal "$(wc -l <"$tmp/makoctl.log")" 1
}

@test "a click on a notification goes to the pane" {
    hook start '{"session_id": "s1", "source": "startup"}'
    # shellcheck disable=SC2016 # expanded by the stub
    stub notify-send 'echo default'
    # shellcheck disable=SC2016 # expanded by the stub
    stub tt 'echo "$*" >>"'"$tmp"'/tt.log"'
    TMUX_PANE=$pane src=$tmp/bin/tt bash -c 'source "$1/../lib/tt/alert.sh"; alert "done" "Fixed it."' _ \
        "${tt%/*}"
    eventually grep -qxF "_goto $pane" "$tmp/tt.log"
}

@test "the click's goto: the client used last shows the pane, and sway focuses the terminal it runs in" {
    hook start '{"session_id": "s1", "source": "startup"}'
    # The client is a process in the terminal sway knows, as tmux runs in a shell in foot.
    sleep 30 &
    client=$!
    echo $$ >"$tmp/sway.pid"
    # shellcheck disable=SC2016 # expanded by the stub
    stub tmux 'echo "$*" >>"'"$tmp"'/tmux.log"; case "$1" in list-clients) printf "5\tidle\t1\n9\tlast\t'"$client"'\n" ;; esac'
    run "$tt" _goto "$pane"
    kill "$client"
    assert_success
    grep -qF "switch-client -c last -t $pane ; select-window -t $pane ; select-pane -t $pane" "$tmp/tmux.log"
    grep -qxF "[pid=$$] focus" "$tmp/swaymsg.log"
}

@test "outside tmux nothing is tagged" {
    run env -u TMUX_PANE "$tt" state working <<<'{"session_id": "s1"}'
    assert_success
    assert_equal "$(tag "$pane" @agent_state)" ""
}

@test "the agent's state goes to a file named after its pid, in tmux or not" {
    mkdir "$tmp/agent"
    ln -s "$(command -v bash)" "$tmp/agent/claude"
    # shellcheck disable=SC2016 # expanded by the agent's shell
    "$tmp/agent/claude" -c 'echo $$ >"$1/pid"; "$2" state working <<<"{\"session_id\": \"s1\"}"; true' _ "$tmp" "$tt"
    assert_equal "$(cat "$XDG_RUNTIME_DIR/agents/$(cat "$tmp/pid")")" "working$(printf "\t")s1"
    # shellcheck disable=SC2016 # expanded by the agent's shell
    "$tmp/agent/claude" -c 'echo $$ >"$1/pid"; "$2" state clear <<<"{}"; true' _ "$tmp" "$tt"
    assert [ ! -e "$XDG_RUNTIME_DIR/agents/$(cat "$tmp/pid")" ]
}

@test "count: blocked agents, and asking and finished ones nobody looked at" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook blocked '{"session_id": "s1"}'
    second=$(tmux split-window -d -P -F '#{pane_id}' -t "$pane" claude)
    agent_in "$second" "done"
    third=$(tmux split-window -d -P -F '#{pane_id}' -t "$pane" claude)
    agent_in "$third" asking
    run "$tt" count
    assert_output "⚠1 ?1 ✓1 "
    tmux set -p -t "$second" @agent_seen 1 \; set -p -t "$third" @agent_seen 1
    run "$tt" count
    assert_output "⚠1 "
}

@test "count ignores the tags of an agent that's gone" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook blocked '{"session_id": "s1"}'
    # Once claude runs: before, bash would still be the pane's, and claude start after count.
    eventually runs "$pane" claude
    tmux send-keys -t "$pane" C-d
    eventually runs "$pane" bash
    run "$tt" count
    assert_output ""
}

# events: the session's event log, without the time.
events() { cut -f2- "$XDG_RUNTIME_DIR/tt/events/app.log"; }

@test "each change goes to the session's event log: time, pane, task, agent, state, and what it asks" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s1"}'
    hook working '{"session_id": "s1"}'
    hook blocked '{"session_id": "s1", "tool_name": "Bash"}'
    hook "done" '{"session_id": "s1", "last_assistant_message": "Found it.\n\nShould I fix the login?"}'
    hook "done" '{"session_id": "s1", "last_assistant_message": "Fixed."}'
    hook clear '{"session_id": "s1"}'
    run events
    assert_output "$(printf "%s\ttask\tclaude\t%s\t%s\n" "$pane" working "" "$pane" blocked "wants to use Bash" \
        "$pane" asking "Should I fix the login?" "$pane" "done" "" "$pane" clear "")"
    run awk -F'\t' '$1 !~ /^[0-9]+$/' "$XDG_RUNTIME_DIR/tt/events/app.log"
    assert_output ""
}

@test "a turn its usage limit ended is limited, notified with what the limit said, and logged" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s1"}'
    hook failed '{"session_id": "s1", "hook_event_name": "StopFailure", "error": "rate_limit",
        "error_details": "You have hit your limit · resets 5pm", "last_assistant_message": "Halfway"}'
    assert_equal "$(tag "$pane" @agent_state)" limited
    eventually notified 1
    run cat "$tmp/notified"
    assert_output "--id-fd=3|-a|tt|-u|critical|-A|default=Go|app: task — ⊘ out of usage|You have hit your limit · resets 5pm"
    run events
    assert_line "$(printf '%s\ttask\tclaude\tlimited\tYou have hit your limit · resets 5pm' "$pane")"
}

@test "a turn any other API error ended is blocked on that error" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook working '{"session_id": "s1"}'
    hook failed '{"session_id": "s1", "error": "server_error", "error_details": {"status": 500}}'
    assert_equal "$(tag "$pane" @agent_state)" blocked
    run events
    assert_line "$(printf '%s\ttask\tclaude\tblocked\tits turn failed: server_error: {"status":500}' "$pane")"
    hook working '{"session_id": "s1"}'
    hook failed '{"session_id": "s1", "error": "overloaded"}'
    run events
    assert_line "$(printf '%s\ttask\tclaude\tblocked\tits turn failed: overloaded' "$pane")"
}

@test "count: agents out of usage" {
    hook start '{"session_id": "s1", "source": "startup"}'
    hook failed '{"session_id": "s1", "error": "rate_limit"}'
    tmux set -p -t "$pane" @agent_seen 1
    run "$tt" count
    assert_output "⊘1 "
}

@test "the first prompt gets the pane's pickup as context, once; tool use and others' prompts don't" {
    hook start '{"session_id": "s1", "source": "startup"}'
    tmux set -p -t "$pane" @agent_pickup "tt switch moved this pane
from Codex to you"
    run hook working '{"session_id": "s1", "hook_event_name": "PostToolUse"}'
    assert_output ""
    run hook working '{"session_id": "s2", "hook_event_name": "UserPromptSubmit"}'
    assert_output ""
    run hook working '{"session_id": "s1", "hook_event_name": "UserPromptSubmit"}'
    assert_success
    assert_equal "$(jq -r .hookSpecificOutput.hookEventName <<<"$output")" UserPromptSubmit
    assert_equal "$(jq -r .hookSpecificOutput.additionalContext <<<"$output")" "Your tt role is implementer. Follow the corresponding behavior in the shared tt instructions.

tt switch moved this pane
from Codex to you"
    assert_equal "$(tag "$pane" @agent_pickup)" ""
    run hook working '{"session_id": "s1", "hook_event_name": "UserPromptSubmit"}'
    assert_output ""
}

@test "Codex's first prompt gets it the same way" {
    hook start '{"session_id": "x1", "source": "startup"}' codex
    tmux set -p -t "$pane" @agent_pickup "where Claude Code left off"
    run hook working '{"session_id": "x1", "hook_event_name": "UserPromptSubmit"}' codex
    assert_equal "$(jq -r .hookSpecificOutput.additionalContext <<<"$output")" "Your tt role is implementer. Follow the corresponding behavior in the shared tt instructions.

where Claude Code left off"
}

@test "a pane outside a task logs no branch" {
    pane=$(tmux display -p -t app:0 '#{pane_id}')
    agent_in "$pane"
    hook working '{"session_id": "claude-'"${pane#%}"'"}'
    run events
    assert_output "$(printf '%s\t\tclaude\tworking\t' "$pane")"
}

@test "an orchestrator window gives its own role context to Codex" {
    pane=$(tmux display -p -t app:0 '#{pane_id}')
    hook start '{"session_id": "x1", "source": "startup"}' codex
    run hook working '{"session_id": "x1", "hook_event_name": "UserPromptSubmit"}' codex
    assert_success
    assert_equal "$(jq -r .hookSpecificOutput.additionalContext <<<"$output")" \
        "Your tt role is orchestrator. Follow the corresponding behavior in the shared tt instructions."
    run hook working '{"session_id": "x1", "hook_event_name": "UserPromptSubmit"}' codex
    assert_success
    assert_output ""
}
