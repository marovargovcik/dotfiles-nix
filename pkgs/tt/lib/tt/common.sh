# shellcheck shell=bash
# What every part of tt shares: its files, the record format, and tmux format snippets.
# shellcheck disable=SC2034 # used by the files that source this one

[ -z "${tt_lib_common:-}" ] || return 0
tt_lib_common=1

log=${XDG_STATE_HOME:-$HOME/.local/state}/tt/archive.tsv
trash_root=${XDG_CACHE_HOME:-$HOME/.cache}/tt/trash
# The order tt ui's find lists sessions in, a name per line (tt order).
order=${XDG_STATE_HOME:-$HOME/.local/state}/tt/session-order
# What tt up reopens: a line per agent pane, rewritten on every agent state change.
open=${XDG_STATE_HOME:-$HOME/.local/state}/tt/open.tsv
# The agent new panes start: claude, or what tt switch last set.
provider_file=${XDG_STATE_HOME:-$HOME/.local/state}/tt/provider
# The model tt starts each agent on, a file per agent: what tt switch --model last set.
model_dir=${XDG_STATE_HOME:-$HOME/.local/state}/tt/model
# Held while tt up runs. A directory: mkdir either makes it or fails, atomically.
lock=$open.lock
worktrees=${TT_WORKTREES:-$HOME/.worktrees}
# Open pickers listen here, a socket each named <kind>.<pid>.sock, to reload
# when an agent's state changes.
pickers=${TMPDIR:-/tmp}/tt-$UID
# The hidden session tt ui's fzf runs in, left out of what tt lists.
ui_session=tt-ui

tab=$'\t'
# Records are tab-separated, but read splits them on \037: tab is whitespace to
# read, so an empty field between two tabs would vanish and shift the rest.
us=$'\037'

# Prompts tt gave an agent that it hasn't submitted yet, a file per pane, a line each (sent_key): tt state tells them
# from what its person typed.
sent_dir=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/tt/sent

# sent_key <prompt>: what a prompt is known by: its first line that isn't blank, its spaces squeezed, 80 characters.
sent_key() { printf '%s\n' "$1" | awk 'NF { $1 = $1; print substr($0, 1, 80); exit }'; }

# sent <pane> <prompt>: notes a prompt tt gives the pane's agent.
sent() {
    local key
    key=$(sent_key "$2")
    [ -n "$key" ] || return 0
    mkdir -p "$sent_dir"
    printf '%s\n' "$key" >>"$sent_dir/${1#%}"
}

# fields: stdin's tab-separated records with \037 between fields, for read.
fields() { tr '\t' '\037'; }

# formats <field...>: tmux format fields joined by tabs, one record per pane, window or session.
formats() {
    local IFS=$tab
    printf '%s\n' "$*"
}

# The title the pane's program set (Claude Code: the conversation's); tmux starts
# every pane with the host name, which says nothing.
title='#{?#{==:#{pane_title},#{host}},,#{pane_title}}'
# An agent's tags hold only while it's still what the pane runs: one that was
# killed never gets to SessionEnd and leaves them behind.
live='#{==:#{pane_current_command},#{@agent}}'
live_state="#{?$live,#{@agent_state},}"
# What a pane does: the agent's state (idle without one yet), or else its program.
doing="#{?$live,#{?#{@agent_state},#{@agent_state},idle},#{pane_current_command}}"

# is_shell <command>: whether a pane's program is a shell, at whose prompt tt can start an agent.
is_shell() { case $1 in bash | zsh | fish | sh | dash | ksh) return 0 ;; *) return 1 ;; esac }

# die <message>: prints it after "tt:" and exits.
die() {
    echo "tt: $*" >&2
    exit 1
}

# strip_spinner <label>: the conversation title without the spinner Claude Code puts before it.
strip_spinner() {
    local label=$1
    [[ $label =~ ^[^[:alnum:]]+\ (.*)$ ]] && label=${BASH_REMATCH[1]}
    printf '%s\n' "$label"
}

# has_key <key> <name>: whether a ticket key (lowercase) is a whole segment of a worktree's name or a branch.
has_key() { [[ ${2,,} =~ (^|[/-])$1(-|$) ]]; }
