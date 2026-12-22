# tt ui's find rows, from a line per pane of tmux list-panes, the fields of pick_rows' format:
#   1 session id, 2 session name, 3 its window count, 4 window id, 5 window index, 6 window name, 7 its pane count,
#   8 window role, 9 pane id, 10 pane index, 11 whether it's the window's active pane, 12 what it does, 13 title,
#   14 directory name, 15 agent state, 16 whether the agent was seen since, 17 when it went into that state (epoch
#   seconds), 18 the window's pull request (@tt_pr: number, state, checks, review)
# now: the time, in epoch seconds.
# A row starts with its tmux id and a tab; fzf shows what follows. Columns are as wide as their widest value, so the
# title gets what's left of the list's width. Run with LC_ALL=C: width() counts characters from UTF-8 bytes.
#
# A search keeps its sessions: a session's row also holds the text of every row under it, and a split window's that of
# its panes, after enough spaces to be past the list's right edge (fzf runs with --no-hscroll). A match anywhere
# under a session so keeps its row, above the match. Each row's text is a field of its own, which fzf matches apart
# (--nth names each field), so a query can't match across two rows.

# How urgent an agent's state is: blocked, out of usage, asking and not looked at, done and not looked at, working,
# asking and seen, done and seen, nothing.
function rank(state, seen) {
    if (state == "blocked") return 7
    if (state == "limited") return 6
    if (seen == "" && state == "asking") return 5
    if (seen == "" && state == "done") return 4
    return state == "working" ? 3 : state == "asking" ? 2 : state == "done" ? 1 : 0
}

function icon(r) {
    return r == 7 ? "\033[31m⚠\033[0m" : r == 6 ? "\033[31m⊘\033[0m" : r == 5 ? "\033[1;35m?\033[0m" : \
        r == 4 ? "\033[32m✓\033[0m" : r == 3 ? "\033[33m…\033[0m" : r == 2 ? "\033[2m?\033[0m" : \
        r == 1 ? "\033[2m✓\033[0m" : " "
}

# age: how long since the epoch second t, the largest unit only: 40s, 12m, 3h, 2d.
function age(t,  s) {
    if (t == "") return ""
    s = now - t
    if (s < 0) s = 0
    return s < 60 ? s "s" : s < 3600 ? int(s / 60) "m" : s < 86400 ? int(s / 3600) "h" : int(s / 86400) "d"
}

# pr: a window's pull request from its @tt_pr, coloured: #number, its state (open green, draft dim, merged magenta,
# closed red), its checks (✓ passed, ✗ failed, ● running) and a review's decision.
function pr(tag,  f, c, s) {
    if (split(tag, f, " ") < 4) return ""
    c = f[2] == "open" ? "32" : f[2] == "merged" ? "35" : f[2] == "closed" ? "31" : "2"
    s = sprintf("\033[%sm#%s %s\033[0m", c, f[1], f[2])
    if (f[3] == "pass") s = s " \033[32m✓\033[0m"
    else if (f[3] == "fail") s = s " \033[31m✗\033[0m"
    else if (f[3] == "pending") s = s " \033[33m●\033[0m"
    if (f[4] == "approved") s = s " \033[32mapproved\033[0m"
    else if (f[4] == "changes") s = s " \033[31mchanges requested\033[0m"
    return s
}

function repeat(s, n,  t) {
    t = ""
    while (n-- > 0) t = t s
    return t
}

# width: s's characters, not counting UTF-8's continuation bytes.
function width(s) {
    gsub(/[\200-\277]/, "", s)
    return length(s)
}

function pad(s, w) { return s repeat(" ", w - shown(s)) }

# The width s shows at, without its colours.
function shown(s) {
    gsub(/\033\[[0-9;]*m/, "", s)
    return width(s)
}

function widen(name, s) { if (shown(s) > widths[name]) widths[name] = shown(s) }

# Every row waits for the end, to learn the columns' widths and the most urgent state under each window and session.
{
    r = rank($15, $16)
    sub(/^[^[:alnum:]]+ /, "", $13)  # Claude Code's spinner before the title
    info = $13 != "" ? $13 : $14
    # An agent's state with how long it's been in it.
    what = $15 != "" && $17 != "" ? $12 " " age($17) : $12
    widen("doing", what)

    # A session: its name in bold, a rule, and its window count.
    if ($1 != session) {
        session = $1; nwindows = 0
        kind[++n] = "s"; id[n] = $1; session_of[n] = $1; s = n
        head[n] = sprintf("\033[1m%s\033[0m \033[2m%s %d window%s\033[0m", $2, repeat("─", 40 - width($2)), $3, ($3 == 1 ? "" : "s"))
    }

    # A window hangs under its session: index, name, role, then its active pane's doing and info.
    if ($4 != window) {
        window = $4; npane = 0; last_window = (++nwindows == $3)
        kind[++n] = "w"; id[n] = $4; window_of[n] = $4; session_of[n] = $1; w = n; parent[n] = s
        tree[n] = last_window ? "└─" : "├─"; index_[n] = $5; name[n] = $6; role[n] = $8
        widen("index", $5); widen("name", $6); widen("role", $8)
    }
    if (r > window_rank[$4]) window_rank[$4] = r
    if (r > session_rank[$1]) session_rank[$1] = r
    # session:window dimmed at the end, so typing a session name also finds what's under it.
    if ($11 == 1) { doing[w] = what; text[w] = info; tag[w] = $2 ":" $5; prs[w] = pr($18); widen("pr", prs[w]) }

    # A pane gets a row of its own only in a window split into several.
    if ($7 > 1) {
        kind[++n] = "p"; id[n] = $9; rank_[n] = r; parent[n] = w
        tree[n] = (last_window ? "   " : "│  ") (++npane == $7 ? "└─" : "├─"); index_[n] = "." $10
        doing[n] = what; text[n] = info; tag[n] = $2 ":" $5 "." $10
        widen("pane", index_[n])
    }
}

END {
    # A window's head: tree, index, name and role (when any window has one). A pane's label pads to the same width,
    # so doing lines up under it.
    wh = 2 + 1 + widths["index"] + 1 + widths["name"] + (widths["role"] ? 1 + widths["role"] : 0)
    if (5 + 1 + widths["pane"] > wh) wh = 5 + 1 + widths["pane"]
    for (i = 1; i <= n; i++) {
        if (kind[i] == "s") { row[i] = icon(session_rank[session_of[i]]) " " head[i]; continue }
        if (kind[i] == "w") {
            h = tree[i] " " pad(index_[i], widths["index"]) " " pad(name[i], widths["name"])
            if (widths["role"]) h = h " " role[i]
            ic = icon(window_rank[window_of[i]])
        } else {
            h = tree[i] " " index_[i]
            ic = icon(rank_[i])
        }
        # The pull request's column, when any window has one; a pane's row leaves it blank.
        p = widths["pr"] ? pad(prs[i], widths["pr"]) "  " : ""
        row[i] = sprintf("%s %s  %s  %s%s  \033[2m%s\033[0m", ic, pad(h, wh), pad(doing[i], widths["doing"]), p, text[i], tag[i])
        # What the row says, without its colours, under its window (a pane's) and session.
        t = row[i]
        gsub(/\033\[[0-9;]*m/, "", t)
        for (p = parent[i]; p; p = parent[p]) under[p] = under[p] "\t" t
    }
    off = repeat(" ", 1000)
    for (i = 1; i <= n; i++) printf "%s\t%s%s\n", id[i], row[i], under[i] == "" ? "" : "\t" off substr(under[i], 2)
}
