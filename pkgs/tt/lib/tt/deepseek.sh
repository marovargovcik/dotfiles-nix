#!/usr/bin/env bash
# Run only in the pane's new process so tmux commands and tt's records contain no credentials.
set +x
set -euo pipefail

base_url=https://api.deepseek.com/anthropic
if [ "${1:-}" = --gateway ]; then
    shift
    base_url=http://127.0.0.1:18765
    # Claude Code expects an auth token even when the gateway handles authentication.
    key=deepseek-gateway
    unset DEEPSEEK_API_KEY_FILE ANTHROPIC_CUSTOM_HEADERS \
        CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY
elif [ "${1:-}" = --secret-ref ]; then
    if ! command -v op >/dev/null; then
        printf '%s\n' 'tt: DeepSeek secret_ref requires the 1Password CLI (op).' >&2
        exit 1
    fi
    if ! key=$(op read "$2" 2>/dev/null); then
        printf '%s\n' 'tt: DeepSeek secret_ref lookup failed. Check the reference and 1Password authorization.' >&2
        exit 1
    fi
    shift 2
    if [ -z "$key" ]; then
        printf '%s\n' 'tt: DeepSeek secret_ref resolved to an empty value.' >&2
        exit 1
    fi
else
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
fi

export TT_DEEPSEEK=1
export ANTHROPIC_BASE_URL=$base_url
export ANTHROPIC_AUTH_TOKEN=$key
unset ANTHROPIC_API_KEY DEEPSEEK_API_KEY key
export ANTHROPIC_DEFAULT_OPUS_MODEL=deepseek-flash
export ANTHROPIC_DEFAULT_SONNET_MODEL=deepseek-flash
export ANTHROPIC_DEFAULT_HAIKU_MODEL=deepseek-flash
export CLAUDE_CODE_SUBAGENT_MODEL=deepseek-flash
export CLAUDE_CODE_AUTO_COMPACT_WINDOW=${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-120000}
exec claude "$@"
