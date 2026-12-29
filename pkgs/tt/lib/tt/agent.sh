# shellcheck shell=bash
# The agent, Claude Code or Codex: the command that starts it, its conversations, and its process.

[ -z "${tt_lib_agent:-}" ] || return 0
tt_lib_agent=1

# shellcheck source=common.sh
source "${BASH_SOURCE[0]%/*}/common.sh"

# prompt_arg <prompt>: the agent's prompt argument, read from a file so the typed line stays short: until a fresh pane's
# shell shows its prompt, the tty refuses a long typed line (over 1024 bytes on macOS, 4096 on Linux).
prompt_arg() {
    [ -n "$1" ] || return 0
    local f
    f=$(mktemp "${TMPDIR:-/tmp}/tt-handoff.XXXXXX")
    printf %s "$1" >"$f"
    # shellcheck disable=SC2016 # expanded by the shell that runs the command
    printf ' "$(cat %q && rm %q)"' "$f" "$f"
}

# provider: the agent new panes start, claude or codex.
provider() { cat "$provider_file" 2>/dev/null || echo claude; }

# start_agent: the agent a pane tt starts for its caller runs: the caller's own when an agent pane runs tt (an agent
# starting another starts its own kind), or else provider.
start_agent() {
    local agent=
    [ -z "${TMUX_PANE:-}" ] || agent=$(tmux display -p -t "$TMUX_PANE" "#{?$live,#{@agent},}" 2>/dev/null) || agent=
    echo "${agent:-$(provider)}"
}

# set_provider <claude|codex>: makes it the agent new panes start.
set_provider() {
    mkdir -p "${provider_file%/*}"
    echo "$1" >"$provider_file"
}

# Codex's models, as its TUI last fetched them.
codex_models_file=$HOME/.codex/models_cache.json
# Codex's model unless tt switch --model set another: its fast everyday one. Not what ~/.codex/config.toml says: the
# TUI writes that from its own picker, and it may be the most capable model, which spends the usage of many parallel
# panes in minutes.
codex_model=gpt-6.2-sol

# model <agent>: the model tt starts the agent on; none for claude unless set (Claude Code picks its own).
model() {
    cat "$model_dir/$1" 2>/dev/null && return
    [ "$1" != codex ] || echo "$codex_model"
}

# set_model <agent> <model>: makes it the model tt starts the agent on; an empty one goes back to the default.
set_model() {
    mkdir -p "$model_dir"
    if [ -n "$2" ]; then echo "$2" >"$model_dir/$1"; else rm -f "$model_dir/$1"; fi
}

# resolve_role <role> <fallback agent>: sets agent, launch_model, effort, profile, secret_ref and gateway.
resolve_role() {
    local role=$1 fallback=$2 config=${XDG_CONFIG_HOME:-$HOME/.config}/tt/roles.json row=
    local configured_agent
    if [ -n "$role" ] && [ -e "$config" ]; then
        row=$(jq -ers --arg role "$role" '
            def optional($pattern): . == null or (type == "string" and test($pattern));
            if length != 1 or (.[0] | type) != "object" then error("expected one object") else .[0] end
            | .[$role] | if . == null then {} else . end
            | if type == "object" and (.provider | optional("\\A(claude|codex)\\z"))
                and (.model | optional("\\A[a-zA-Z0-9][a-zA-Z0-9._:/-]*\\z"))
                and (.effort | optional("\\A[a-zA-Z0-9][a-zA-Z0-9_-]*\\z"))
                and (.profile == null or ($role == "implementer" and .profile == "deepseek"
                    and (.provider == null or .provider == "claude")))
                and (.secret_ref == null or ($role == "implementer" and .profile == "deepseek"
                    and (.secret_ref | optional("\\Aop://[^[:cntrl:]]+\\z"))))
                and (.gateway == null or ($role == "implementer" and .profile == "deepseek"
                    and (.gateway | type) == "boolean" and (.gateway == false or .secret_ref == null)))
              then [.provider, .model, .effort, .profile, .secret_ref,
                    (if .gateway then "true" else "" end)] | join("\t")
              else error("invalid role settings") end
        ' "$config") || die "$config: invalid settings for $role"
    fi
    IFS=$us read -r configured_agent launch_model effort profile secret_ref gateway <<<"${row//$tab/$us}"
    agent=${configured_agent:-$fallback}
    if [ "$profile" = deepseek ]; then
        agent=claude
        launch_model=${launch_model:-deepseek-flash}
        effort=${effort:-low}
    else
        [ -n "$launch_model" ] || launch_model=$(model "$agent")
    fi
}

# codex_models [all]: Codex's models from its cache, a line each: slug, then name and description, tab-separated; the
# ones its picker lists, or all of them. Nothing without the cache.
codex_models() {
    [ -f "$codex_models_file" ] || return 0
    jq -r --arg all "${1:-}" '.models[] | select($all != "" or .visibility == "list")
        | [.slug, .display_name, (.description // "")] | @tsv' "$codex_models_file"
}

# Claude Code's models: the aliases claude --model takes for the latest of each. It keeps no list of them.
claude_models=(fable opus sonnet haiku)

# models <agent>: the models tt can start the agent on, a line each: slug, then a description, tab-separated. Claude's
# start with default, Claude Code's own pick.
models() {
    if [ "$1" = claude ]; then
        printf 'default\tClaude Code picks\n'
        printf '%s\t\n' "${claude_models[@]}"
    else
        codex_models | cut -f1,3
    fi
}

# on <agent>: the agent with the model it starts on, as "codex (gpt-6.2-sol)".
on() {
    local m
    m=$(model "$1")
    echo "$1${m:+ ($m)}"
}

# claude_dir <dir>: where Claude Code keeps the conversations started in a directory.
claude_dir() { echo "$HOME/.claude/projects/${1//[^A-Za-z0-9]/-}"; }

# session_in <dir>: the newest Claude Code session started in a directory.
session_in() {
    local f
    # shellcheck disable=SC2012 # session files are named by UUID
    f=$(ls -t -- "$(claude_dir "$1")"/*.jsonl 2>/dev/null | head -1) || true
    [ -n "$f" ] && basename "$f" .jsonl || true
}

# Codex's counterpart of Claude Code's auto mode. No sandbox: tt new adds worktrees outside the directory, tt send
# talks to tmux's socket, git push and gh need the network. What the model asks approval for, a reviewer model
# decides.
codex_flags="-s danger-full-access -a on-request -c 'approvals_reviewer=\"auto_review\"'"

# role_flags <agent> <model> <effort>: sets the caller's flags array.
role_flags() {
    local agent=$1 m=$2 effort=$3
    flags=()
    case $agent in
    codex)
        [ -z "$m" ] || flags+=(-m "$m")
        [ -z "$effort" ] || flags+=(-c "model_reasoning_effort=\"$effort\"")
        ;;
    claude)
        [ -z "$m" ] || flags+=(--model "$m")
        [ -z "$effort" ] || flags+=(--effort "$effort")
        ;;
    esac
}

# resume_cmd <agent> <session> <prompt> [model [effort [profile [secret_ref [gateway]]]]]
# An explicit switch uses the provider's usual model.
resume_cmd() {
    local agent=$1 session=$2 prompt=$3 m=${4-$(model "$1")}
    local flags
    role_flags "$agent" "$m" "${5:-}"
    case $agent:${6:-} in
    claude:deepseek)
        printf 'bash %q' "${BASH_SOURCE[0]%/*}/deepseek.sh"
        if [ "${8:-}" = true ]; then
            printf ' --gateway'
        elif [ -n "${7:-}" ]; then
            printf ' --secret-ref %q' "$7"
        fi
        ;;
    codex:*) printf 'codex%s %s' "${session:+ resume}" "$codex_flags" ;;
    *) printf 'claude' ;;
    esac
    [ "${#flags[@]}" -eq 0 ] || printf ' %q' "${flags[@]}"
    if [ -n "$session" ]; then
        [ "$agent" = codex ] || printf ' --resume'
        printf ' %q' "$session"
    fi
    prompt_arg "$prompt"
}

# agent_cmd <dir> <resume|new> <role> <fallback agent>: starts a role, resuming its newest conversation if asked.
agent_cmd() {
    local dir=$1 resume=$2 agent launch_model effort profile secret_ref gateway session=
    resolve_role "$3" "$4"
    if [ "$resume" = resume ]; then
        if [ "$agent" = codex ]; then session=--last; else session=$(session_in "$dir"); fi
    fi
    resume_cmd "$agent" "$session" '' "$launch_model" "$effort" "$profile" "$secret_ref" "$gateway"
}

# agent_proc <agent>: the nearest agent process above this hook: pid, process group, and its terminal's foreground
# group.
agent_proc() {
    local pid=$PPID parent pg tpg comm
    while [ "${pid:-0}" -gt 1 ]; do
        read -r parent pg tpg comm < <(ps -o ppid=,pgid=,tpgid=,comm= -p "$pid") || return 1
        if [ "${comm##*/}" = "$1" ]; then
            echo "$pid $pg $tpg"
            return
        fi
        pid=$parent
    done
    return 1
}

# holds_terminal <agent>: whether that agent holds its terminal. A claude -p that the agent runs is off the terminal,
# in a session of its own.
holds_terminal() {
    local pid pg tpg
    read -r pid pg tpg < <(agent_proc "$1") || return 1
    [ "$pg" = "$tpg" ]
}

# record <agent> <state> <session>: every agent's state, in tmux or not, in a file named after its pid, for
# caffeine-agents: state, then session. A file whose process is gone is stale.
record() {
    local dir=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/agents pid _
    read -r pid _ < <(agent_proc "$1") || return 0
    mkdir -p "$dir"
    if [ "$2" = clear ]; then
        rm -f "$dir/$pid"
    else
        printf '%s\t%s\n' "$2" "$3" >"$dir/$pid"
    fi
}
