#!/usr/bin/env bats
# tt switch: agent panes from Claude Code to Codex and back, each agent on its own conversation in the pane.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    task=$(pane_of "$TT_WORKTREES/app/task")
    orch=$(tmux display -p -t app:0 '#{pane_id}')
    path=$TT_WORKTREES/app/task
}

teardown() {
    teardown_tt
}

@test "with no agent given, switch says what new panes start" {
    run "$tt" switch
    assert_output claude
}

# pickup <pane>: the pickup waiting for the pane's next prompt.
pickup() { tag "$1" @agent_pickup; }

@test "every claude pane goes over to codex in its directory with no prompt, its pickup kept for the next one; new panes start codex" {
    agent_in "$orch"
    agent_in "$task" "done"
    run "$tt" switch codex </dev/null
    assert_success
    assert_line "2 agents, and new panes, start on codex (gpt-6.2-sol)"
    assert_line "$orch: claude → codex (gpt-6.2-sol), takes over at its next prompt"
    assert_line "$task: claude → codex (gpt-6.2-sol), takes over at its next prompt"
    eventually codex_ran "$path" ''
    codex_ran "$tmp/app" ''
    [[ $(pickup "$task") == "tt switch moved this pane from Claude Code to you after Claude Code had finished its turn."* ]]
    [[ $(pickup "$task") == *"$tmp/t/claude-${task#%}"*"before you answer the prompt." ]]
    [[ $(pickup "$orch") == *"$tmp/t/claude-${orch#%}"* ]]
    eventually grep -qxF "$path$(printf '\t')gpt-6.2-sol" "$tmp/codex.model"
    run "$tt" switch
    assert_output "codex (gpt-6.2-sol)"
    "$tt" new other </dev/null
    eventually codex_ran "$TT_WORKTREES/app/other" ''
}

@test "the pickup's command prints the end of the conversation, messages only" {
    agent_in "$task"
    transcript=$tmp/claude.jsonl
    tmux set -p -t "$task" @agent_transcript_claude "$transcript"
    cat >"$transcript" <<'JSONL'
{"type": "user", "timestamp": "2026-01-01T10:00:00Z", "message": {"content": "fix the login"}}
{"type": "assistant", "timestamp": "2026-01-01T10:00:01Z", "message": {"content": [{"type": "text", "text": "On it."}, {"type": "tool_use", "name": "Bash"}]}}
{"type": "user", "timestamp": "2026-01-01T10:00:02Z", "message": {"content": [{"type": "tool_result", "content": "huge"}]}}
{"type": "attachment", "timestamp": "2026-01-01T10:00:03Z"}
JSONL
    "$tt" switch codex "$task"
    cmd=$(pickup "$task" | grep -o "jq -c .* | tail -n 40")
    run bash -c "$cmd"
    assert_output '["2026-01-01T10:00:00Z","user","fix the login"]
["2026-01-01T10:00:01Z","assistant","On it."]'
}

@test "back on claude, it resumes its own conversation and reads Codex's from the switch on" {
    agent_in "$task"
    "$tt" switch codex "$task"
    agent_in "$task" "" codex
    switched=$(tag "$task" @agent_switched)
    run "$tt" switch claude "$task"
    assert_output "$task: codex → claude, takes over at its next prompt"
    eventually claude_ran "$path" "--resume claude-${task#%}"
    [[ $(pickup "$task") == "tt switch moved this pane from Codex to you"* ]]
    [[ $(pickup "$task") == *"$tmp/t/codex-${task#%}"* ]]
    [[ $(pickup "$task") == *"--arg since $switched"* ]]
    agent_in "$task"
    "$tt" switch codex "$task"
    eventually codex_ran "$path" "resume codex-${task#%}"
}

@test "a conversation that never got a prompt, and so has no transcript, isn't resumed" {
    agent_in "$task"
    "$tt" switch codex "$task"
    agent_in "$task" "" codex
    rm "$tmp/t/claude-${task#%}"
    "$tt" switch claude "$task"
    eventually claude_ran "$path" ''
    [[ $(pickup "$task") == "tt switch moved this pane from Codex to you"* ]]
}

@test "one pane goes alone: the others and what new panes start stay" {
    agent_in "$orch"
    agent_in "$task"
    run "$tt" switch codex "$task"
    assert_output "$task: claude → codex (gpt-6.2-sol), takes over at its next prompt"
    eventually runs "$task" codex
    assert runs "$orch" claude
    run "$tt" switch
    assert_output claude
}

@test "panes on the agent already stay" {
    agent_in "$orch"
    agent_in "$task"
    "$tt" switch codex "$task"
    agent_in "$task" "" codex
    run "$tt" switch codex
    assert_output "1 agent, and new panes, start on codex (gpt-6.2-sol)
$orch: claude → codex (gpt-6.2-sol), takes over at its next prompt"
    run "$tt" switch codex "$task"
    assert_output "$task: on codex already"
}

@test "a working agent stays unless --force, then carries on at once" {
    agent_in "$task" working
    run "$tt" switch codex </dev/null
    assert_failure
    assert_output "0 agents, and new panes, start on codex (gpt-6.2-sol)
$task app:task is working
tt: left as they are; --force switches them too"
    assert runs "$task" claude
    run "$tt" switch --force codex </dev/null
    assert_output "1 agent, and new panes, start on codex (gpt-6.2-sol)
$task: claude → codex (gpt-6.2-sol), takes over now"
    eventually prompted codex "$path" "moved this pane from Claude Code to you: take its work over."
    prompted codex "$path" "carry on with it."
    assert_equal "$(pickup "$task")" ""
}

@test "an agent its usage limit stopped switches without --force and carries on at once" {
    agent_in "$task" working
    printf '{"session_id": "claude-%s", "error": "rate_limit"}' "${task#%}" | TMUX_PANE=$task "$tt" state failed
    run "$tt" switch codex "$task"
    assert_success
    assert_output "$task: claude → codex (gpt-6.2-sol), takes over now"
    eventually prompted codex "$path" "moved this pane from Claude Code to you: its usage limit cut its turn off."
    prompted codex "$path" "$tmp/t/claude-${task#%}"
}

@test "an agent whose screen shows its usage limit counts as stopped by it, though its hooks say working" {
    agent_in "$orch"
    agent_in "$task"
    "$tt" switch codex >/dev/null
    agent_in "$orch" working codex
    agent_in "$task" "done" codex
    tmux send-keys -t "$orch" "■ You've hit your usage limit. Upgrade to Pro, or try again at 5:02 PM." Enter
    tmux send-keys -t "$task" "Usage limit reached" Enter
    eventually shows "$orch" 'usage limit.'
    eventually shows "$task" 'Usage limit reached'
    run "$tt" switch claude </dev/null
    assert_success
    assert_line "$orch: codex → claude, takes over now"
    assert_line "$task: codex → claude, takes over now"
    eventually prompted claude "$path" "moved this pane from Codex to you: its usage limit cut its turn off."
    prompted claude "$tmp/app" "its usage limit cut its turn off."
}

@test "a blocked agent's question goes along, at once" {
    agent_in "$task" blocked
    tmux send-keys -t "$task" 'Allow git push? (y/n)' Enter
    eventually shows "$task" 'Allow git push?'
    "$tt" switch codex "$task"
    eventually prompted codex "$path" "Claude Code was waiting on its person for this; ask them again:"
    prompted codex "$path" "Allow git push? (y/n)"
}

@test "--now: a finished pane carries on at once; --fresh: a new conversation, nothing to pick up" {
    agent_in "$orch" "done"
    agent_in "$task" "done"
    other=$(tmux split-window -d -P -F '#{pane_id}' -t "$task")
    tmux send-keys -t "$other" claude Enter
    agent_in "$other" "done"
    run "$tt" switch --now "$task" --fresh "$other" codex </dev/null
    assert_success
    assert_line "$orch: claude → codex (gpt-6.2-sol), takes over at its next prompt"
    assert_line "$task: claude → codex (gpt-6.2-sol), takes over now"
    assert_line "$other: claude → codex (gpt-6.2-sol), on a new conversation"
    eventually prompted codex "$path" "moved this pane from Claude Code to you: take its work over."
    assert_equal "$(pickup "$task")" ""
    assert_equal "$(pickup "$other")" ""
    [ -n "$(pickup "$orch")" ]
    # Only the --now pane got a prompt.
    eventually [ "$(wc -l <"$tmp/codex.log")" -eq 3 ]
    assert_equal "$(grep -c "moved this pane" "$tmp/codex.log")" 1
}

@test "codex, which runs its start hook only at its first prompt, still holds the pane it took over: switch moves it back" {
    agent_in "$task" "done"
    run "$tt" switch codex "$task"
    assert_output "$task: claude → codex (gpt-6.2-sol), takes over at its next prompt"
    eventually runs "$task" codex
    assert_equal "$(tag "$task" @agent)" codex
    run "$tt" switch claude
    assert_success
    assert_line "$task: codex → claude, takes over at its next prompt"
    eventually claude_ran "$path" "--resume claude-${task#%}"
}

@test "--fresh doesn't resume the incoming agent's own conversation, and drops a pickup left from before" {
    agent_in "$task"
    "$tt" switch codex "$task"
    agent_in "$task" "" codex
    "$tt" switch claude "$task"
    eventually claude_ran "$path" "--resume claude-${task#%}"
    [ -n "$(pickup "$task")" ]
    agent_in "$task"
    run "$tt" switch --fresh "$task" codex "$task"
    assert_output "$task: claude → codex (gpt-6.2-sol), on a new conversation"
    eventually runs "$task" codex
    assert_equal "$(pickup "$task")" ""
    run codex_ran "$path" "resume codex-${task#%}"
    assert_failure
}

@test "--now and --fresh panes move along with the panes given; a pane can't have both" {
    agent_in "$orch"
    agent_in "$task"
    run "$tt" switch --now "$orch" --fresh "$orch" codex
    assert_failure
    assert_output "tt: $orch: --now or --fresh, not both"
    run "$tt" switch --now "$orch" codex "$task"
    assert_output "$task: claude → codex (gpt-6.2-sol), takes over at its next prompt
$orch: claude → codex (gpt-6.2-sol), takes over now"
}

@test "a pane with no agent is refused" {
    shell=$(tmux new-window -d -P -F '#{pane_id}' -t keep:)
    run "$tt" switch codex "$shell"
    assert_failure
    assert_output "tt: $shell runs no agent"
}

@test "--model: what tt starts the agent on from now on, whatever Codex's own config says" {
    agent_in "$task"
    run "$tt" switch --model gpt-6-luna codex "$task"
    assert_output "$task: claude → codex (gpt-6-luna), takes over at its next prompt"
    eventually grep -qxF "$path$(printf '\t')gpt-6-luna" "$tmp/codex.model"
    run "$tt" switch
    assert_output claude
    run "$tt" switch --model opus
    assert_output "claude (opus)"
    "$tt" new other </dev/null
    eventually claude_ran "$TT_WORKTREES/app/other" '--model opus'
    run "$tt" switch --model default
    assert_output claude
}

@test "a codex model has to be one in Codex's cache" {
    mkdir -p "$HOME/.codex"
    echo '{"models": [{"slug": "gpt-6.2-sol", "visibility": "list"}, {"slug": "gpt-reserve", "visibility": "hide"},
        {"slug": "gpt-6.2-astra", "visibility": "list"}]}' >"$HOME/.codex/models_cache.json"
    run "$tt" switch --model gpt-9 codex
    assert_failure
    assert_output "tt: codex has no model gpt-9; it has: gpt-6.2-sol gpt-6.2-astra"
    run "$tt" switch
    assert_output claude
    "$tt" switch --set-model codex gpt-reserve
    provider codex
    run "$tt" switch
    assert_output "codex (gpt-reserve)"
}
