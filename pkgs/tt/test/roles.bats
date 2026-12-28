#!/usr/bin/env bats

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    mkdir -p "$XDG_CONFIG_HOME/tt"
    roles=$XDG_CONFIG_HOME/tt/roles.json
}

teardown() {
    teardown_tt
}

@test "orch and task resolve independent settings, and explicit switch uses its own model" {
    cat >"$roles" <<'JSON'
{
  "orchestrator": {"provider":"codex","model":"gpt-6.2-sol","effort":"medium"},
  "implementer": {"provider":"claude","model":"sonnet","effort":"low"}
}
JSON
    run "$tt" new task </dev/null
    assert_success
    pane=$output
    path=$TT_WORKTREES/app/task
    eventually codex_ran "$tmp/app" 'resume --last'
    eventually grep -Fx "$tmp/app"$'\tgpt-6.2-sol' "$tmp/codex.model"
    eventually grep -Fx "$tmp/app"$'\tmodel_reasoning_effort="medium"' "$tmp/codex.config"
    eventually claude_ran "$path" '--model sonnet --effort low'
    run "$tt" orch new </dev/null
    assert_success
    eventually codex_ran "$tmp/app" ''

    agent_in "$pane"
    run "$tt" switch --model gpt-6-luna codex "$pane"
    assert_success
    eventually grep -Fx "$path"$'\tgpt-6-luna' "$tmp/codex.model"
    run -1 grep -F "$path"$'\tmodel_reasoning_effort=' "$tmp/codex.config"
}

@test "up and restore use current role settings with the saved conversation" {
    "$tt" new task </dev/null
    path=$TT_WORKTREES/app/task
    task=$(pane_of "$path")
    orch=$(tmux display -p -t app:0 '#{pane_id}')
    agent_in "$orch"
    agent_in "$task"
    sid=$(tag "$task" @agent_session)
    cat >"$roles" <<'JSON'
{
  "orchestrator": {"provider":"codex","effort":"medium"},
  "implementer": {"model":"haiku"}
}
JSON
    stop_tmux
    start_tmux
    run "$tt" up </dev/null
    assert_success
    eventually codex_ran "$tmp/app" ''
    eventually claude_ran "$path" "--model haiku --resume $sid"
    "$tt" archive "$(window_of "$path")" 2>/dev/null
    printf '%s\n' '{"implementer":{"provider":"codex","model":"gpt-6.2-sol","effort":"high"}}' >"$roles"
    run "$tt" restore task </dev/null
    assert_success
    eventually codex_ran "$path" ''
    eventually grep -Fx "$path"$'\tmodel_reasoning_effort="high"' "$tmp/codex.config"
}

@test "invalid role settings fail before creating a worktree" {
    printf '%s\n' '{"implementer":{"provider":"unknown"}}' >"$roles"
    run "$tt" new task </dev/null
    assert_failure
    assert_output --partial 'invalid settings for implementer'
    [ ! -e "$TT_WORKTREES/app/task" ]
}

@test "the reviewer gets the specified diff and hand-off in a fresh read-only session" {
    echo 'review this line' >review.txt
    git add review.txt
    git commit -qm change
    # shellcheck disable=SC2016 # expanded by the stubs
    for cli in claude codex; do
        stub "$cli" 'printf "%s\n" "$@" >&2; cat'
    done
    printf '%s\n' '{"reviewer":{"provider":"codex","model":"gpt-6.2-sol","effort":"medium"}}' >"$roles"
    run "$tt" review HEAD^ HEAD 'check the new line'
    assert_success
    assert_line never
    assert_line -- '--ephemeral'
    assert_line read-only
    assert_line gpt-6.2-sol
    assert_line 'model_reasoning_effort="medium"'
    assert_line 'check the new line'
    assert_line '+review this line'

    printf '%s\n' '{"reviewer":{"provider":"claude","model":"haiku","effort":"low"}}' >"$roles"
    run "$tt" review HEAD^ HEAD 'check it again'
    assert_success
    assert_line -- '--no-session-persistence'
    assert_line -- '--tools'
    assert_line haiku
    assert_line low
    assert_line 'check it again'
    assert_line '+review this line'
}

@test "the DeepSeek implementer reads the current key at launch and resume, while ordinary Claude keeps its environment" {
    export ANTHROPIC_API_KEY=mock-native
    export DEEPSEEK_API_KEY_FILE=$tmp/secret
    stop_tmux
    start_tmux
    printf '%s' mock-first >"$DEEPSEEK_API_KEY_FILE"
    mv "$tmp/bin/claude" "$tmp/ordinary-claude"
    # shellcheck disable=SC2016 # expanded by the stub
    stub claude '
if [ "${ANTHROPIC_BASE_URL:-}" = https://api.deepseek.com/anthropic ] &&
   [ "${ANTHROPIC_AUTH_TOKEN:-}" = "$(cat "$DEEPSEEK_API_KEY_FILE")" ] &&
   [ -z "${ANTHROPIC_API_KEY+x}" ]; then
    printf "%s\tdeepseek\n" "$PWD"
elif [ "${ANTHROPIC_API_KEY:-}" = mock-native ] &&
     [ -z "${ANTHROPIC_AUTH_TOKEN+x}${ANTHROPIC_BASE_URL+x}" ]; then
    printf "%s\tnative\n" "$PWD"
fi >>"'"$tmp"'/claude-routing"
exec "'"$tmp"'/ordinary-claude" "$@"'
    printf '%s\n' '{"implementer":{"profile":"deepseek"},"orchestrator":{"provider":"claude","model":"sonnet"}}' >"$roles"
    run "$tt" new task </dev/null
    assert_success
    path=$TT_WORKTREES/app/task
    eventually claude_ran "$path" '--model deepseek-flash'
    eventually grep -Fx "$path"$'\tdeepseek' "$tmp/claude-routing"
    eventually grep -Fx "$tmp/app"$'\tnative' "$tmp/claude-routing"
    pane=$output
    run tmux capture-pane -p -t "$pane" -S -
    # The key is absent from both shell input and the pane's saved conversation metadata.
    refute_output --partial 'mock-first'
    agent_in "$pane"
    sid=$(tag "$pane" @agent_session)
    "$tt" archive "$(window_of "$path")" 2>/dev/null
    printf '%s' mock-rotated >"$DEEPSEEK_API_KEY_FILE"
    : >"$tmp/claude-routing"
    run "$tt" restore task </dev/null
    assert_success
    eventually claude_ran "$path" "--model deepseek-flash --resume $sid"
    eventually grep -Fx "$path"$'\tdeepseek' "$tmp/claude-routing"
    run cat "$XDG_STATE_HOME/tt/open.tsv"
    refute_output --partial 'mock-rotated'
}

@test "DeepSeek accepts an environment key and exits clearly when no key is available" {
    local launcher=${tt%/*}/../lib/tt/deepseek.sh
    # shellcheck disable=SC2016 # expanded by the stub
    stub claude '[[ ${ANTHROPIC_AUTH_TOKEN:-} == mock-env && -z ${ANTHROPIC_API_KEY+x} && -z ${DEEPSEEK_API_KEY+x} ]]'
    DEEPSEEK_API_KEY=mock-env ANTHROPIC_API_KEY=mock-native run bash "$launcher"
    assert_success
    DEEPSEEK_API_KEY='' DEEPSEEK_API_KEY_FILE=$tmp/missing run bash "$launcher"
    assert_failure
    assert_output --partial 'DeepSeek needs DEEPSEEK_API_KEY or a readable key file'
}
