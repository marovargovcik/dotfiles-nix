#!/usr/bin/env bash
# Run only in the pane's new process so tmux commands and tt's records contain no credentials.
set +x
set -euo pipefail

key=${DEEPSEEK_API_KEY:-}
if [ -z "$key" ]; then
    key_file=${DEEPSEEK_API_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/tt/deepseek-api-key}
    if [ -f "$key_file" ] && [ -r "$key_file" ]; then
        IFS= read -r key <"$key_file" || true
    fi
fi
if [ -z "$key" ]; then
    printf '%s\n' 'tt: DeepSeek needs DEEPSEEK_API_KEY or a readable key file (DEEPSEEK_API_KEY_FILE, default tt/deepseek-api-key under XDG_CONFIG_HOME).' >&2
    exit 1
fi

export TT_DEEPSEEK=1
export ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic
export ANTHROPIC_AUTH_TOKEN=$key
unset ANTHROPIC_API_KEY DEEPSEEK_API_KEY key
export ANTHROPIC_DEFAULT_OPUS_MODEL=deepseek-flash
export ANTHROPIC_DEFAULT_SONNET_MODEL=deepseek-flash
export ANTHROPIC_DEFAULT_HAIKU_MODEL=deepseek-flash
export CLAUDE_CODE_SUBAGENT_MODEL=deepseek-flash
exec claude "$@"
