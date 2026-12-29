#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # Each test sets its own independent launcher environment.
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

@test "secret_ref requires a DeepSeek implementer and an op reference" {
    for settings in \
        '{"implementer":{"secret_ref":"op://Vault/Item/Field"}}' \
        '{"implementer":{"profile":"deepseek","secret_ref":"file:///tmp/key"}}' \
        '{"implementer":{"profile":"deepseek","secret_ref":"op://Vault/Item/Field\n"}}'; do
        printf '%s\n' "$settings" >"$roles"
        run "$tt" new task </dev/null
        assert_failure
        assert_output --partial 'invalid settings for implementer'
        [ ! -e "$TT_WORKTREES/app/task" ]
    done
}

@test "gateway mode requires a DeepSeek implementer and excludes secret_ref" {
    for settings in \
        '{"implementer":{"gateway":true}}' \
        '{"implementer":{"profile":"deepseek","gateway":"true"}}' \
        '{"implementer":{"profile":"deepseek","gateway":true,"secret_ref":"op://Vault/Item/Field"}}'; do
        printf '%s\n' "$settings" >"$roles"
        run "$tt" new task </dev/null
        assert_failure
        assert_output --partial 'invalid settings for implementer'
        [ ! -e "$TT_WORKTREES/app/task" ]
    done
}

@test "the reviewer gets the specified diff and hand-off in a fresh read-only session" {
    echo 'review this line' >review.txt
    git add review.txt
    git commit -qm change
    base=$(git rev-parse HEAD^)
    head=$(git rev-parse HEAD)
    echo 'uncommitted content' >>review.txt
    export TMUX_PANE
    TMUX_PANE=$(tmux display -p -t keep:0 '#{pane_id}')
    export TT_DEEPSEEK=1 ANTHROPIC_AUTH_TOKEN=deepseek-gateway ANTHROPIC_BASE_URL=http://127.0.0.1:18765
    export CLAUDE_CODE_AUTO_COMPACT_WINDOW=120000
    # shellcheck disable=SC2016 # expanded by the stubs
    for cli in claude codex; do
        stub "$cli" '[ -z "${TMUX_PANE+x}${TMUX+x}" ] || exit 1
[ -z "${TT_DEEPSEEK+x}${ANTHROPIC_AUTH_TOKEN+x}${ANTHROPIC_BASE_URL+x}" ] || exit 1
[ -z "${CLAUDE_CODE_AUTO_COMPACT_WINDOW+x}" ] || exit 1
[ ! -e review.txt ] || exit 1
printf "%s\n" "$@" >&2
cat'
    done
    printf '%s\n' '{"reviewer":{"provider":"codex","model":"gpt-6.2-sol","effort":"medium"}}' >"$roles"
    run "$tt" review HEAD^ HEAD 'check the new line'
    assert_success
    assert_line never
    assert_line -- '--ephemeral'
    assert_line read-only
    assert_line hooks
    assert_line shell_tool
    assert_line gpt-6.2-sol
    assert_line 'model_reasoning_effort="medium"'
    assert_line 'check the new line'
    assert_line '+review this line'
    assert_line "Base $base"
    assert_line "Head $head"
    assert_output --partial 'Your tt role is reviewer'
    refute_output --partial 'uncommitted content'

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

@test "DeepSeek gateway launches and resumes without passing direct credentials to Claude" {
    export DEEPSEEK_API_KEY=mock-env DEEPSEEK_API_KEY_FILE=$tmp/secret ANTHROPIC_API_KEY=mock-native
    export ANTHROPIC_AUTH_TOKEN=mock-bearer ANTHROPIC_CUSTOM_HEADERS='Authorization: mock-override'
    export CLAUDE_CODE_USE_BEDROCK=1
    printf '%s\n' mock-file >"$DEEPSEEK_API_KEY_FILE"
    stop_tmux
    start_tmux
    printf '%s\n' '{"implementer":{"profile":"deepseek","gateway":true},"orchestrator":{"provider":"codex"}}' >"$roles"
    mv "$tmp/bin/claude" "$tmp/ordinary-claude"
    # shellcheck disable=SC2016 # expanded by the stubs
    stub claude '
[[ ${ANTHROPIC_BASE_URL:-} == http://127.0.0.1:18765 && ${ANTHROPIC_AUTH_TOKEN:-} == deepseek-gateway ]] || exit 1
[[ -z ${DEEPSEEK_API_KEY+x}${DEEPSEEK_API_KEY_FILE+x}${ANTHROPIC_API_KEY+x}${ANTHROPIC_CUSTOM_HEADERS+x}${CLAUDE_CODE_USE_BEDROCK+x} ]] || exit 1
exec "'"$tmp"'/ordinary-claude" "$@"'

    run "$tt" new task </dev/null
    assert_success
    pane=$output
    path=$TT_WORKTREES/app/task
    eventually claude_ran "$path" '--model deepseek-flash --effort low'
    agent_in "$pane"
    sid=$(tag "$pane" @agent_session)
    stop_tmux
    start_tmux
    run "$tt" up </dev/null
    assert_success
    eventually claude_ran "$path" "--model deepseek-flash --effort low --resume $sid"

    "$tt" archive "$(window_of "$path")" 2>/dev/null
    printf '%s\n' '{"implementer":{"profile":"deepseek","gateway":true,"effort":"medium"}}' >"$roles"
    run "$tt" restore task </dev/null
    assert_success
    eventually claude_ran "$path" "--model deepseek-flash --effort medium --resume $sid"
}

@test "the DeepSeek implementer reads the current key at launch and resume, while ordinary Claude keeps its environment" {
    unset CLAUDE_CODE_AUTO_COMPACT_WINDOW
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
   [ -z "${ANTHROPIC_API_KEY+x}" ] &&
   [ "${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}" = 120000 ]; then
    printf "%s\tdeepseek\n" "$PWD"
elif [ "${ANTHROPIC_API_KEY:-}" = mock-native ] &&
     [ -z "${ANTHROPIC_AUTH_TOKEN+x}${ANTHROPIC_BASE_URL+x}${CLAUDE_CODE_AUTO_COMPACT_WINDOW+x}" ]; then
    printf "%s\tnative\n" "$PWD"
fi >>"'"$tmp"'/claude-routing"
exec "'"$tmp"'/ordinary-claude" "$@"'
    printf '%s\n' '{"implementer":{"profile":"deepseek"},"orchestrator":{"provider":"claude","model":"sonnet"}}' >"$roles"
    run "$tt" new task </dev/null
    assert_success
    path=$TT_WORKTREES/app/task
    eventually claude_ran "$path" '--model deepseek-flash --effort low'
    eventually grep -Fx "$path"$'\tdeepseek' "$tmp/claude-routing"
    eventually claude_ran "$tmp/app" '--model sonnet'
    eventually grep -Fx "$tmp/app"$'\tnative' "$tmp/claude-routing"
    pane=$output
    run tmux capture-pane -p -t "$pane" -S -
    # The key is absent from both shell input and the pane's saved conversation metadata.
    refute_output --partial 'mock-first'
    agent_in "$pane"
    sid=$(tag "$pane" @agent_session)
    "$tt" archive "$(window_of "$path")" 2>/dev/null
    printf '%s\n' '{"implementer":{"profile":"deepseek","effort":"medium"}}' >"$roles"
    printf '%s' mock-rotated >"$DEEPSEEK_API_KEY_FILE"
    : >"$tmp/claude-routing"
    run "$tt" restore task </dev/null
    assert_success
    eventually claude_ran "$path" "--model deepseek-flash --effort medium --resume $sid"
    eventually grep -Fx "$path"$'\tdeepseek' "$tmp/claude-routing"
    run cat "$XDG_STATE_HOME/tt/open.tsv"
    refute_output --partial 'mock-rotated'
}

@test "DeepSeek accepts an environment key and exits clearly when no key is available" {
    local launcher=${tt%/*}/../lib/tt/deepseek.sh
    # shellcheck disable=SC2016 # expanded by the stub
    stub claude '[[ ${ANTHROPIC_AUTH_TOKEN:-} == mock-env && -z ${ANTHROPIC_API_KEY+x} && -z ${DEEPSEEK_API_KEY+x} &&
    ${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-} == 150000 && ${CLAUDE_CODE_EFFORT_LEVEL:-} == high ]]'
    DEEPSEEK_API_KEY=mock-env ANTHROPIC_API_KEY=mock-native CLAUDE_CODE_AUTO_COMPACT_WINDOW=150000 \
        CLAUDE_CODE_EFFORT_LEVEL=high run bash "$launcher" --effort low
    assert_success
    DEEPSEEK_API_KEY='' DEEPSEEK_API_KEY_FILE=$tmp/missing run bash "$launcher"
    assert_failure
    assert_output --partial 'DeepSeek needs DEEPSEEK_API_KEY or a readable key file'
}

@test "DeepSeek resolves the configured reference on launch and restore" {
    # shellcheck disable=SC2016 # the reference contains a literal dollar sign
    printf '%s\n' '{"implementer":{"profile":"deepseek","secret_ref":"op://Example Vault/Example \\ Item/$field"}}' >"$roles"
    printf '%s' mock-op-launch >"$tmp/op-value"
    # shellcheck disable=SC2016 # expanded by the stubs
    stub op '
[[ $# == 2 && $1 == read && $2 == '\''op://Example Vault/Example \ Item/$field'\'' ]] || exit 1
cat "'"$tmp"'/op-value"'
    mv "$tmp/bin/claude" "$tmp/ordinary-claude"
    # shellcheck disable=SC2016 # expanded by the stub
    stub claude '
if [[ $PWD == */task ]]; then
    [[ ${ANTHROPIC_AUTH_TOKEN:-} == "$(cat "'"$tmp"'/op-value")" ]] || exit 1
fi
exec "'"$tmp"'/ordinary-claude" "$@"'

    run "$tt" new task </dev/null
    assert_success
    refute_output --partial mock-op-launch
    pane=$output
    path=$TT_WORKTREES/app/task
    eventually claude_ran "$path" '--model deepseek-flash --effort low'
    run tmux capture-pane -p -t "$pane" -S -
    refute_output --partial mock-op-launch
    agent_in "$pane"
    sid=$(tag "$pane" @agent_session)
    "$tt" archive "$(window_of "$path")" 2>/dev/null
    printf '%s' mock-op-restore >"$tmp/op-value"

    run "$tt" restore task </dev/null
    assert_success
    refute_output --partial mock-op-restore
    pane=$output
    eventually claude_ran "$path" "--model deepseek-flash --effort low --resume $sid"
    run tmux capture-pane -p -t "$pane" -S -
    refute_output --partial mock-op-restore
    run cat "$XDG_STATE_HOME/tt/open.tsv"
    refute_output --partial mock-op-
}

@test "DeepSeek secret lookup failures stop the launcher even with an environment key" {
    local launcher=${tt%/*}/../lib/tt/deepseek.sh ref=op://Vault/Item/Field
    DEEPSEEK_API_KEY=mock-env PATH="$tmp/no-op" run "$BASH" "$launcher" --secret-ref "$ref"
    assert_failure
    assert_output --partial 'requires the 1Password CLI'

    stub op 'echo mock-op-error >&2; echo mock-op-value; exit 1'
    DEEPSEEK_API_KEY=mock-env run bash "$launcher" --secret-ref "$ref"
    assert_failure
    assert_output --partial 'secret_ref lookup failed'
    refute_output --partial mock-op-

    stub op 'exit 0'
    DEEPSEEK_API_KEY=mock-env run bash "$launcher" --secret-ref "$ref"
    assert_failure
    assert_output --partial 'resolved to an empty value'
}

# Simulate the CLI consuming the JSON hook response, one line per submitted prompt.
mock_role_hook() {
    # shellcheck disable=SC2016 # expanded by the mock hook
    stub_script "$tmp/on-submit" 'sid=$(tmux display -p -t "$TMUX_PANE" "#{@agent_session}")
sid=${sid:-mock-${TMUX_PANE#%}}
jq -nc --arg sid "$sid" "{session_id: \$sid, hook_event_name: \"UserPromptSubmit\"}" |
    "'"$tt"'" state working "'"$1"'" |
    jq -jr ".hookSpecificOutput.additionalContext // empty" >>"'"$tmp"'/prompt-context"
printf "\n" >>"'"$tmp"'/prompt-context"'
}

@test "Claude's initial task hand-off gets implementer context once and keeps the original prompt" {
    stub_composer claude '❯ '
    mock_role_hook claude
    run "$tt" new -p 'apply the scoped spec' task </dev/null
    assert_success
    pane=$output
    within 15 test -s "$tmp/prompt-context"
    assert_equal "$(cat "$tmp/claude.input")" 'apply the scoped spec'
    assert_equal "$(cat "$tmp/prompt-context")" 'Your tt role is implementer. Follow the corresponding behavior in the shared tt instructions.'
    run "$tt" send "$pane" 'run the acceptance checks'
    assert_success
    eventually grep -qx 'run the acceptance checks' "$tmp/claude.input.2"
    eventually grep -qx '' "$tmp/prompt-context"
    assert_equal "$(grep -c 'Your tt role is implementer' "$tmp/prompt-context")" 1
}

@test "an idle untagged Codex task gets implementer context when sent its first real hand-off" {
    printf '%s\n' '{"implementer":{"provider":"codex","model":"gpt-6.2-sol"}}' >"$roles"
    stub_composer codex '› Ask Codex to do anything'
    mock_role_hook codex
    run "$tt" new task </dev/null
    assert_success
    pane=$output
    eventually runs "$pane" codex
    assert_equal "$(tag "$pane" @agent)" ''
    [ ! -e "$tmp/codex.input" ]
    [ ! -e "$tmp/prompt-context" ]
    run "$tt" send "$pane" 'implement the task'
    assert_success
    within 15 test -s "$tmp/prompt-context"
    assert_equal "$(cat "$tmp/codex.input")" 'implement the task'
    assert_equal "$(cat "$tmp/prompt-context")" 'Your tt role is implementer. Follow the corresponding behavior in the shared tt instructions.'
}

@test "a restored task receives implementer context on its command-line hand-off" {
    "$tt" new task </dev/null
    path=$TT_WORKTREES/app/task
    pane=$(pane_of "$path")
    agent_in "$pane"
    sid=$(tag "$pane" @agent_session)
    "$tt" archive "$(window_of "$path")" 2>/dev/null
    mock_role_hook claude
    mv "$tmp/bin/claude" "$tmp/ordinary-claude"
    # shellcheck disable=SC2016 # expanded by the mock CLI
    stub claude 'if [ "${*: -1}" = "continue the scoped task" ]; then "'"$tmp"'/on-submit"; fi
exec "'"$tmp"'/ordinary-claude" "$@"'
    run "$tt" restore -p 'continue the scoped task' task </dev/null
    assert_success
    eventually claude_ran "$path" "--resume $sid continue the scoped task"
    assert_equal "$(cat "$tmp/prompt-context")" 'Your tt role is implementer. Follow the corresponding behavior in the shared tt instructions.'
}
