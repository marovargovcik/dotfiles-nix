# shellcheck shell=bash
# Pull requests: which task already has one, and how it stands. One GitHub query per repo, for the branches of its
# task windows only, cached in $prs_dir and refreshed in the background at most once a minute (from tt count, run by
# the status line every few seconds, and when tt ui opens), never per row as rows are drawn. A refresh tags each task
# window with its branch's pull request; tt ui's find and the status line's window names read the tags.
#
#   window   @tt_pr       "<number> <state> <checks> <review>", - for an empty field: state open, draft, merged or
#                         closed; checks pass, fail or pending; review approved or changes
#   window   @tt_pr_tab   the same, short, for the window's name in the status line

[ -z "${tt_lib_pr:-}" ] || return 0
tt_lib_pr=1

# shellcheck source=pick.sh
source "${BASH_SOURCE[0]%/*}/pick.sh"

prs_dir=${XDG_CACHE_HOME:-$HOME/.cache}/tt/prs

# The jq, per branch: its open pull request, or else its newest; checks as one word, from GitHub's rollup of them
# (any failed, else any still running, else passed); the review only when it decided something.
# shellcheck disable=SC2016 # jq's variables
prs_jq='[.data.repository[].nodes[]] | group_by(.headRefName) | map(sort_by([.state == "OPEN", .number]) | last) | .[]
    | (.commits.nodes[0].commit.statusCheckRollup.state // "") as $c
    | [.headRefName, .number,
       (if .state == "OPEN" and .isDraft then "draft" else .state | ascii_downcase end),
       ({SUCCESS: "pass", FAILURE: "fail", ERROR: "fail", PENDING: "pending", EXPECTED: "pending"}[$c] // "-"),
       ({APPROVED: "approved", CHANGES_REQUESTED: "changes"}[.reviewDecision // ""] // "-")]
    | @tsv'

# prs_query <n>: the GraphQL query for n branches, $b0 to $b<n-1>: an alias per branch, its newest pull requests.
prs_query() {
    local i vars='' fields=''
    for ((i = 0; i < $1; i++)); do
        vars+=", \$b$i: String!"
        fields+=" b$i: pullRequests(headRefName: \$b$i, first: 5, orderBy: {field: CREATED_AT, direction: DESC}) {
            nodes { headRefName number state isDraft reviewDecision
                    commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } } }"
    done
    # shellcheck disable=SC2016 # GraphQL's variables
    printf 'query($owner: String!, $name: String!%s) { repository(owner: $owner, name: $name) {%s } }\n' "$vars" "$fields"
}

# Nerd Font glyphs (the terminal's font is one), as GitHub draws a pull request in each state.
pr_open=$'' pr_draft=$'' pr_merged=$'' pr_closed=$''

# prs_file <repo>: the repo's cache: a line per branch with a pull request: branch, number, state, checks, review.
# The file may be missing: nothing fetched yet, or only failures.
prs_file() { printf '%s/%s.tsv\n' "$prs_dir" "${1//[^A-Za-z0-9]/-}"; }

# prs_fresh <repo>: whether the repo's cache was fetched under a minute ago, by the time in its .at file (epoch
# seconds). Not the file's own time: BSD and GNU stat differ, and BSD find's -mmin rounds up to whole minutes.
prs_fresh() {
    local at
    read -r at 2>/dev/null <"$(prs_file "$1").at" || return 1
    [ $(($(date +%s) - at)) -lt 60 ]
}

# prs_branches <repo>: the branches of the repo's task windows, a line each.
prs_branches() {
    tmux list-windows -a -F "$(formats '#{@task}' '#{@repo}')" 2>/dev/null |
        awk -F'\t' -v repo="$1" '$1 != "" && $2 == repo { print $1 }' | sort -u
}

# prs_fetch <repo>: the repo's task branches' pull requests into its cache. A failure keeps gh's error in .err and
# what the cache held, but still stamps it, so it's tried again only a minute later.
prs_fetch() {
    local repo=$1 f out b i=0 args=()
    f=$(prs_file "$repo")
    mkdir -p "$prs_dir"
    date +%s >"$f.at"
    while read -r b; do
        args+=(-f "b$i=$b")
        i=$((i + 1))
    done < <(prs_branches "$repo")
    if [ "$i" -eq 0 ]; then
        : >"$f"
        rm -f "$f.err"
        return 0
    fi
    # gh fills in {owner} and {repo} from the checkout's remote.
    if out=$(cd "$repo" && gh api graphql -F owner='{owner}' -F name='{repo}' -f query="$(prs_query "$i")" \
        "${args[@]}" --jq "$prs_jq" 2>"$f.err"); then
        printf '%s\n' "$out" | grep . >"$f.$$" || true
        mv "$f.$$" "$f"
        rm -f "$f.err"
    else
        return 1
    fi
}

# prs_errors: a line per repo of a project session whose last fetch failed: its name and gh's last line of error.
prs_errors() {
    local repo e
    while read -r repo; do
        e=$(grep . "$(prs_file "$repo").err" 2>/dev/null | tail -1) || continue
        printf '%s: %s\n' "${repo##*/}" "$e"
    done < <(tmux list-sessions -F '#{@kind}#{@repo}' 2>/dev/null | sed -n 's/^agent//p' | sort -u)
}

# prs_tag <repo>: tags each task window of the repo's session with its branch's pull request from the cache, or
# untags it.
prs_tag() {
    local repo=$1 w pr short args=()
    while IFS=$us read -r w pr short; do
        if [ -n "$pr" ]; then
            args+=(set -w -t "$w" @tt_pr "$pr" \; set -w -t "$w" @tt_pr_tab "$short" \;)
        else
            args+=(set -wu -t "$w" @tt_pr \; set -wu -t "$w" @tt_pr_tab \;)
        fi
    done < <(tmux list-windows -a -F "$(formats '#{window_id}' '#{@task}' '#{@repo}')" 2>/dev/null |
        awk -F'\t' -v repo="$repo" -v open="$pr_open" -v draft="$pr_draft" -v merged="$pr_merged" \
            -v closed="$pr_closed" '
            FILENAME == ARGV[1] { pr[$1] = $2 " " $3 " " $4 " " $5; st[$1] = $3; ck[$1] = $4; next }
            $2 == "" || $3 != repo { next }
            !($2 in pr) { print $1 "\037\037"; next }
            {
                glyph = st[$2] == "open" ? open : st[$2] == "draft" ? draft : st[$2] == "merged" ? merged : closed
                check = ck[$2] == "fail" ? "✗" : ck[$2] == "pending" ? "●" : ""
                print $1 "\037" pr[$2] "\037" glyph (st[$2] == "open" || st[$2] == "draft" ? check : "")
            }' <(cat "$(prs_file "$repo")" 2>/dev/null) -)
    [ ${#args[@]} -gt 0 ] || return 0
    # Without the ; that ends the last command.
    tmux "${args[@]:0:${#args[@]}-1}"
}

# prs_refresh: fetches the pull requests of every repo with a project session whose cache is over a minute old, and
# tags its task windows; open pickers then reload. A task window opened since gets its tags with the next fetch. One
# refresh per repo at a time: a lock directory, which mkdir makes or fails to, atomically; one left by a killed
# refresh expires.
prs_refresh() {
    local repo f fetched=
    command -v gh >/dev/null || return 0
    mkdir -p "$prs_dir"
    while read -r repo; do
        if [ ! -d "$repo" ] || prs_fresh "$repo"; then continue; fi
        f=$(prs_file "$repo")
        find "$f.lock" -maxdepth 0 -mmin +2 -exec rmdir {} \; 2>/dev/null || true
        mkdir "$f.lock" 2>/dev/null || continue
        # The tags stay as they were when GitHub doesn't answer.
        if prs_fetch "$repo"; then
            prs_tag "$repo"
            fetched=1
        fi
        rmdir "$f.lock"
    done < <(tmux list-sessions -F '#{@kind}#{@repo}' 2>/dev/null | sed -n 's/^agent//p' | sort -u)
    [ -z "$fetched" ] || notify
}

# prs_refresh_bg: prs_refresh, detached: what calls it (the status line's tt count, a picker opening) doesn't wait
# for GitHub, and its output doesn't hold the status line's pipe open.
prs_refresh_bg() { prs_refresh </dev/null >/dev/null 2>&1 & }
