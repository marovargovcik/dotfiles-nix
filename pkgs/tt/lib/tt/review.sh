# shellcheck shell=bash
# tt review: a fresh read-only review of a committed change, with its findings on stdout.

# shellcheck source=agent.sh
source "${BASH_SOURCE[0]%/*}/agent.sh"

# review_input <base commit> <head commit> <hand-off>
review_input() {
    printf '%s\n\n' 'Review the commit diff below against the hand-off. Report actionable findings with file and line numbers. If there are none, say so. Make no changes.' "$3"
    git --no-pager diff --no-ext-diff --no-textconv --no-color "$1" "$2" --
}

review() {
    local base head agent launch_model effort profile
    local flags
    [ "$#" -eq 3 ] && [ -n "$3" ] || die 'review <base> <head> <hand-off>'
    base=$(git rev-parse --verify --end-of-options "$1^{commit}") || return
    head=$(git rev-parse --verify --end-of-options "$2^{commit}") || return
    resolve_role reviewer "$(start_agent)"
    role_flags "$agent" "$launch_model" "$effort"
    case $agent in
    codex)
        review_input "$base" "$head" "$3" |
            codex -a never exec --ephemeral --ignore-user-config --ignore-rules -s read-only "${flags[@]}" -
        ;;
    claude)
        review_input "$base" "$head" "$3" |
            claude --print --no-session-persistence --setting-sources "" --strict-mcp-config \
                --settings '{"disableAllHooks":true}' --disable-slash-commands --tools "" "${flags[@]}"
        ;;
    esac
}
