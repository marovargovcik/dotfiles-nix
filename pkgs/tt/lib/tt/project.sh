# shellcheck shell=bash
# Projects and tasks: a session per repo, a worktree and window per task. tt proj and tt new.

[ -z "${tt_lib_project:-}" ] || return 0
tt_lib_project=1

# shellcheck source=mux.sh
source "${BASH_SOURCE[0]%/*}/mux.sh"
# shellcheck source=agent.sh
source "${BASH_SOURCE[0]%/*}/agent.sh"
# dispatched is wait.sh's: bin/tt sources both.

# repo_root <path>: the main checkout of the repo a path is in.
repo_root() {
    local git
    git=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    echo "${git%/.git}"
}

# project <root>: the project session of a repo, created with the agent in "orch" if missing.
project() {
    local root=$1 s p cmd
    s=$(mux_project "$root")
    if [ -z "$s" ]; then
        cmd=$(agent_cmd "$root" resume orchestrator "$(provider)") || return
        p=$(mux_create_project "$root")
        mux_run "$p" "$cmd"
        s=$(mux_project "$root")
    fi
    echo "$s"
}

# linked_worktrees <root>: the worktrees of a repo other than the main checkout.
linked_worktrees() {
    git -C "$1" worktree list --porcelain | sed -n 's/^worktree //p' | tail -n +2
}

# worktree_path <root> <branch>: where a new worktree goes: the branch, slashes and all, as one directory.
worktree_path() { echo "$worktrees/${1##*/}/${2//\//-}"; }

# open_task <root> <path> <command>: a task window in a repo's session, running the command there (none: left at
# the shell's prompt); prints the pane.
open_task() {
    local root=$1 path=$2 cmd=$3 s branch p
    s=$(project "$root") || return
    branch=$(git -C "$path" branch --show-current)
    p=$(mux_create_task "$s" "$path" "${branch:-${path##*/}}") || return
    [ -z "$cmd" ] || mux_run "$p" "$cmd"
    echo "$p"
}

# is_worktree <dir>: whether the directory is still a linked worktree's: archived or removed, what's left of one has no
# .git file.
is_worktree() { [ -f "$1/.git" ]; }

# task_open <path>: whether a task window has the worktree. Not grep -q: it stops reading at the first match, and under
# pipefail the SIGPIPE would fail the pipe, and the worktree get a second window.
task_open() { mux_task_paths | grep -xF -- "$1" >/dev/null; }

# open_worktrees <root>: a window, resuming its conversation, for each of the repo's worktrees without one, in the
# repo's session, created if there's a window to open. One that fails is reported, and the rest still open.
open_worktrees() {
    local root=$1 path cmd
    while read -r path; do
        is_worktree "$path" || continue
        ! task_open "$path" || continue
        cmd=$(agent_cmd "$path" resume implementer "$(provider)") || return
        open_task "$root" "$path" "$cmd" >/dev/null || echo "tt: $path didn't open" >&2
    done < <(linked_worktrees "$root")
}

# proj <dir>: the repo's session, with a window for every worktree (after a reboot or a closed window); then goes
# there.
proj() {
    local dir=$1 root s
    root=$(repo_root "$dir") || die "$dir is not in a git repo"
    s=$(project "$root") || return
    open_worktrees "$root"
    mux_focus "$s"
}

# default_base <root>: the default branch as the remote has it now, or HEAD without one. Never prompts, so an agent
# running tt new can't hang on a password.
default_base() {
    local root=$1 base
    base=$(git -C "$root" rev-parse --abbrev-ref origin/HEAD 2>/dev/null) || base=HEAD
    [ "$base" = HEAD ] || GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND='ssh -o BatchMode=yes' \
        git -C "$root" fetch -q origin "${base#origin/}" 2>/dev/null || true
    echo "$base"
}

# add_worktree <root> <path> <branch> <base>: a worktree for the branch, which starts at base when it's new. The base
# is kept in the branch's config (branch.<branch>.ttBase), by name (HEAD: the branch it is), for tt wait to count
# commits ahead of and see it move; it goes with the branch, through tt archive and restore.
add_worktree() {
    local root=$1 path=$2 branch=$3 base=$4
    if git -C "$root" show-ref -q --verify "refs/heads/$branch"; then
        git -C "$root" worktree add -q "$path" "$branch"
        [ -z "$base" ] || git -C "$root" config "branch.$branch.ttBase" "$base"
        return
    fi
    [ -n "$base" ] || base=$(default_base "$root")
    # --no-track: the new branch's upstream isn't the base, so a bare `git push` can't land on main.
    git -C "$root" worktree add -q --no-track -b "$branch" "$path" "$base"
    [ "$base" != HEAD ] || base=$(git -C "$root" symbolic-ref -q --short HEAD) || return 0
    git -C "$root" config "branch.$branch.ttBase" "$base"
}

# new [-p prompt] [branch] [base]: a worktree and window for the repo in $PWD, the agent started on the prompt;
# prints the pane, for whoever handed the task off to follow it with tt read.
new() {
    local prompt='' opt OPTIND=1 branch base root path pane agent launch_model effort profile secret_ref gateway
    while getopts p: opt; do
        case $opt in p) prompt=$OPTARG ;; *) exit 2 ;; esac
    done
    shift $((OPTIND - 1))
    branch=${1:-} base=${2:-}
    [ -n "$branch" ] || read -rp 'branch: ' branch
    [ -n "$branch" ] || exit 0
    root=$(repo_root .) || die "not in a git repo"
    path=$(worktree_path "$root" "$branch")
    [ -e "$path" ] && die "$path already exists"
    resolve_role implementer "$(start_agent)"
    project "$root" >/dev/null
    add_worktree "$root" "$path" "$branch" "$base"
    pane=$(open_task "$root" "$path" "$(resume_cmd "$agent" '' '' "$launch_model" "$effort" "$profile" "$secret_ref" "$gateway")")
    dispatched "$pane" "$prompt"
    [ -z "$prompt" ] || mux_handoff "$pane" "$agent" "$prompt"
    mux_focus_new "$pane"
    echo "$pane"
}
