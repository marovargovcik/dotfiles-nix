# shellcheck shell=bash
# Shared by tt's tests: a tmux server and home of the test's own, throwaway repos, and stand-ins for claude, codex,
# gh and fzf on the PATH.

bats_require_minimum_version 1.5.0
bats_load_library bats-support
bats_load_library bats-assert

tt=$(realpath "$BATS_TEST_DIRNAME/../bin/tt")

# setup_tt: the test's own home, state, tmux server and stubs. tt runs with no terminal on stdin, as from a hook.
setup_tt() {
    # git's hooks export GIT_DIR and the like: run from one, as lefthook runs
    # these, every git call would act on the repo being committed to.
    local var
    for var in $(compgen -e GIT_); do unset "$var"; done
    tmp=$(realpath "$BATS_TEST_TMPDIR")
    export HOME=$tmp/home
    export XDG_CONFIG_HOME=$HOME/.config XDG_STATE_HOME=$HOME/.local/state XDG_CACHE_HOME=$HOME/.cache XDG_RUNTIME_DIR=$tmp/run
    export TT_WORKTREES=$tmp/worktrees TMPDIR=$tmp/tmp GIT_CONFIG_GLOBAL=$HOME/.gitconfig
    # A short path: a socket's can't be over about 100 bytes.
    TMUX_TMPDIR=$(mktemp -d /tmp/tt-test.XXXXXX)
    export TMUX_TMPDIR
    unset TMUX TMUX_PANE FZF_DEFAULT_OPTS
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$TMPDIR" "$tmp/bin"
    git config --global user.name Test
    git config --global user.email test@example.com
    git config --global init.defaultBranch main
    PATH=$tmp/bin:$PATH
    stub_claude
    stub_codex
    stub gh 'exit 1'
    # Never a real user unit.
    stub systemd-run 'exit 1'
    stub systemctl 'exit 3'
    # Notifications go to $tmp/notified, a line each, their arguments between |, each with id 42; a click's window
    # focus to $tmp/swaymsg.log, sway's one window being the process in $tmp/sway.pid. Never the real ones: a run
    # would leave notifications on the screen.
    # shellcheck disable=SC2016 # expanded by the stub
    stub notify-send 'IFS="|"; echo "$*" >>"'"$tmp"'/notified"; [[ $1 != --id-fd=3 ]] || echo 42 >&3'
    # shellcheck disable=SC2016 # expanded by the stub
    stub swaymsg 'echo "$*" >>"'"$tmp"'/swaymsg.log"
[ "$*" != "-t get_tree" ] || printf "{\"nodes\": [{\"pid\": %s}]}\n" "$(cat "'"$tmp"'/sway.pid" 2>/dev/null || echo 0)"'
    stub_fzf
    start_tmux
}

teardown_tt() {
    tmux kill-server 2>/dev/null || true
    rm -rf "$TMUX_TMPDIR"
}

# start_tmux: a server with a plain session "keep", which tt's own tmux calls then use, its panes running bash
# without the user's startup files.
start_tmux() {
    # Its first window too: the user's shell would set its title from their own startup files. Named, as bash: one
    # named by automatic-rename can stay "tmux", named before the pane's process became bash.
    tmux -f /dev/null new-session -d -s keep -n bash -c "$HOME" 'bash --norc --noprofile' \; \
        set -g default-command 'bash --norc --noprofile'
    # Until then the pane runs tmux, forked, which rows that show what a pane runs would show.
    eventually runs keep:0 bash
}

# stop_tmux: no server running, as before tt's first command after a reboot.
stop_tmux() {
    local pid
    pid=$(tmux display -p '#{pid}')
    tmux kill-server
    while kill -0 "$pid" 2>/dev/null; do sleep 0.05; done
}

# starts_in <dir>: whether a new window there starts there, with a shell that resolves its directory.
starts_in() {
    tmux new-window -d -c "$1" "bash --norc --noprofile -c 'pwd -P >$tmp/pwd'"
    eventually test -s "$tmp/pwd"
    assert_equal "$(cat "$tmp/pwd")" "$1"
}

# stub <tool> [script]: a stand-in for the tool that runs the script, such as `exit 1`.
stub() { stub_script "$tmp/bin/$1" "${2:-}"; }

# stub_claude: a claude that logs its directory and arguments (a prompt's lines joined) to $tmp/claude.log, then shows
# what's pasted into it under the name claude, which is what tmux sees the pane run. A read loop rather than cat: a
# multi-call coreutils' cat picks its tool from its name, so it can't run as claude.
stub_claude() {
    # shellcheck disable=SC2016 # expanded by the stub
    stub claude 'a="$*"
printf "%s\t%s\n" "$PWD" "${a//$'"'\\n'"'/ }" >>"'"$tmp"'/claude.log"
exec -a claude bash -c "while IFS= read -r line; do printf \"%s\\n\" \"\$line\"; done"'
}

# stub_codex: codex as stub_claude has claude, logging to $tmp/codex.log without the flags every codex gets; the model
# (-m) goes to $tmp/codex.model, after its directory.
stub_codex() {
    # shellcheck disable=SC2016 # expanded by the stub
    stub codex 'args=()
while [ $# -gt 0 ]; do
    case $1 in
    -c) printf "%s\t%s\n" "$PWD" "$2" >>"'"$tmp"'/codex.config" && shift ;;
    -s | -a) shift ;;
    -m) printf "%s\t%s\n" "$PWD" "$2" >>"'"$tmp"'/codex.model" && shift ;;
    *) args+=("$1") ;;
    esac
    shift
done
a="${args[*]}"
printf "%s\t%s\n" "$PWD" "${a//$'"'\\n'"'/ }" >>"'"$tmp"'/codex.log"
exec -a codex bash -c "while IFS= read -r line; do printf \"%s\\n\" \"\$line\"; done"'
}

# stub_fzf: an fzf that picks nothing, as esc does, so no test waits on one.
stub_fzf() { stub fzf 'cat >/dev/null; exit 130'; }

# find_rows: tt ui's find rows without their codes.
find_rows() { "$tt" _ui-rows find | cut -f1,3-; }

# stub_composer <agent> <screen> [dropped]: an agent whose TUI shows the screen, waits for a bracketed paste and a
# separate Enter, dropping the first <dropped> Enters, then records the bytes submitted in $tmp/<agent>.input (the
# next submissions in .input.2, .input.3, ...), runs $tmp/on-submit if there is one, and shows its prompt empty again.
stub_composer() {
    local agent=$1 prompt=$2
    stub "$agent" "printf '%s\t%s\n' \"\$PWD\" \"\$*\" >>'$tmp/$agent.args'
exec -a '$agent' bash '$tmp/composer.sh' '$prompt' '$tmp/$agent.input' '${3:-0}' '$tmp/on-submit'"
    cat >"$tmp/composer.sh" <<'BASH'
prompt=$1 dest=$2 dropped=$3 hook=$4 n=1
export LC_ALL=C
# key: the next byte typed. Not read -n, which turns a typed \r into \n.
key() {
    byte=$(dd bs=1 count=1 2>/dev/null && echo .)
    byte=${byte%.}
}
stty raw -echo
# From the line's start, as a TUI draws its screen whole: a shell's prompt can still be on it, when the command
# was typed ahead of it.
printf '\r\e[K\e[?2004h%s\r\e[2C' "$prompt"
while :; do
    data=
    while [[ $data != *$'\e[201~' ]]; do
        key
        data+=$byte
    done
    [[ $data == $'\e[200~'* ]] || exit 1
    body=${data#$'\e[200~'}
    body=${body%$'\e[201~'}
    printf '\r\e[K%s %s' "${prompt%% *}" "$body"
    key
    [[ $byte == $'\r' ]] || exit 1
    while ((dropped > 0)); do
        dropped=$((dropped - 1))
        key
        [[ $byte == $'\r' ]] || exit 1
    done
    if ((n == 1)); then printf '%s' "$body" >"$dest"; else printf '%s' "$body" >"$dest.$n"; fi
    n=$((n + 1))
    [ ! -x "$hook" ] || "$hook"
    printf '\r\e[K%s' "${prompt%% *} "
done
BASH
}

# provider <agent>: the agent new panes start, as tt switch sets it.
provider() {
    mkdir -p "$XDG_STATE_HOME/tt"
    echo "$1" >"$XDG_STATE_HOME/tt/provider"
}

# git_repo <name>: a repo with one commit on main, as the working directory.
git_repo() {
    mkdir -p "$tmp/$1"
    cd "$tmp/$1" || return
    git init -q
    git commit -q --allow-empty -m init
}

# eventually <command...>: retries the command for up to five seconds, for what panes do in their own time.
eventually() { within 5 "$@"; }

# within <seconds> <command...>: retries the command for up to that long.
within() {
    local i n=$(($1 * 10))
    shift
    for ((i = 0; i < n; i++)); do
        "$@" 2>/dev/null && return 0
        sleep 0.1
    done
    "$@"
}

# hook_on_submit: stub_composer's agent tells tt of each prompt submitted, as its UserPromptSubmit hook does, as the
# session agent_in gives the pane.
hook_on_submit() {
    # shellcheck disable=SC2016 # expanded by the hook
    stub_script "$tmp/on-submit" 'printf "{\"session_id\": \"claude-%s\", \"hook_event_name\": \"UserPromptSubmit\"}" \
    "${TMUX_PANE#%}" | "'"$tt"'" state working >/dev/null 2>&1'
}

# stub_script <path> <script>: an executable script there.
stub_script() {
    printf '#!/usr/bin/env bash\n%s\n' "$2" >"$1"
    chmod +x "$1"
}

# shows <pane> <text>: whether the pane shows the text.
shows() { tmux capture-pane -p -J -t "$1" | grep -qF "$2"; }

# runs <pane> <program>: whether the pane runs the program, as tmux sees it.
runs() { [ "$(tag "$1" pane_current_command)" = "$2" ]; }

# empty <dir>: whether the directory has nothing in it.
empty() { [ -z "$(ls -A "$1")" ]; }

# claude_ran <dir> <arguments>: whether claude started in the directory with those arguments.
claude_ran() {
    grep -qxF "$1$(printf '\t')$2" "$tmp/claude.log" 2>/dev/null
}

# codex_ran <dir> <arguments>: whether codex started in the directory with those arguments, past its flags.
codex_ran() {
    grep -qxF "$1$(printf '\t')$2" "$tmp/codex.log" 2>/dev/null
}

# prompted <agent> <dir> <text>: whether the agent started in the directory with the text in its arguments.
prompted() {
    grep -F "$2$(printf '\t')" "$tmp/$1.log" 2>/dev/null | grep -qF -- "$3"
}

# tag <target> <option>: a tmux user option of a session, window or pane.
tag() { tmux display -p -t "$1" "#{$2}"; }

# window_of <task path>: the window of the task in that worktree.
window_of() {
    tmux list-windows -a -F '#{window_id} #{@task_path}' | awk -v p="$1" '$2 == p { print $1 }'
}

# conversation <dir> <session>: a Claude Code conversation started in the directory, as tt finds it to resume it.
conversation() {
    local dir=$HOME/.claude/projects/${1//[^A-Za-z0-9]/-}
    mkdir -p "$dir"
    touch "$dir/$2.jsonl"
}

# pane_of <task path>: the pane of the task in that worktree.
pane_of() { tmux display -p -t "$(window_of "$1")" '#{pane_id}'; }

# agent_in <pane> [state] [agent]: claude (or the agent) running in the pane, its hooks having told tt the state; start
# with none. Its session is <agent>-<pane number>, its transcript $tmp/t/<session>.
agent_in() {
    local agent=${3:-claude} sid
    sid=$agent-${1#%}
    mkdir -p "$tmp/t"
    touch "$tmp/t/$sid"
    eventually runs "$1" "$agent"
    printf '{"session_id": "%s", "transcript_path": "%s", "source": "startup"}' "$sid" "$tmp/t/$sid" |
        TMUX_PANE=$1 "$tt" state start "$agent"
    [ -z "${2:-}" ] || printf '{"session_id": "%s"}' "$sid" | TMUX_PANE=$1 "$tt" state "$2" "$agent"
}

# agent_pane <agent>: a pane of its own running the agent, its hooks having told tt so, as the caller of a tt command
# that an agent runs (TMUX_PANE=<it>); prints it. The agent logs its start in $HOME.
agent_pane() {
    local p
    p=$(tmux new-window -d -P -F '#{pane_id}' -t keep: -c "$HOME" "$1")
    agent_in "$p" "" "$1"
    echo "$p"
}
