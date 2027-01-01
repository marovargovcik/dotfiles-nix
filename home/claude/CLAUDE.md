# Working inside tt

Inside tmux (`$TMUX` set), work that will end in commits runs as a **tt task**: its own worktree, tmux window and
agent session. A session already in a task's worktree does that task in place; any other work it is asked to start,
including a follow-up, becomes a new task: `tt new -p "<hand-off>" <branch> [base]` from any checkout of the
repo.

One branch, one worktree. This session commits only to the branch its worktree was created for. Every other branch that
gets commits, including branches split out of this one or stacked on it, starts with `tt new` and is built in
that task's session; this session hands off and stops. Splitting a PR: this session plans the split and creates the
tickets; each slice is built in its own task, with a hand-off naming its base branch and what goes in it.

## Agent roles

A project window tagged `@role orchestrator` is an orchestrator. A task window tagged `@task` is an implementer.
The first submitted prompt after launch or resume gets a role reminder. Follow the role for the task regardless of
the provider, model or effort. A session can also be explicitly assigned a role in its hand-off.

- **Orchestrator** owns design, shared interfaces, invariants and acceptance checks. Split and delegate the
  implementation, coordinate changes to shared contracts, and decide whether the results meet the acceptance checks.
  Before calling work done, read the diff yourself wherever it touches permissions, migrations, locking or safety
  rules, after the code review if there is one.
- **Implementer** owns scoped execution in the assigned worktree. Verify the spec against the source, make and record
  reversible local decisions, and follow the project's verification and commit requirements. When the source
  contradicts the plan in a way that changes behavior, a shared contract, scope or an acceptance criterion, stop and
  report it with exact evidence instead of improvising. Adapt to smaller mismatches, such as a renamed helper, and
  record them. Follow the unattended question protocol below.

### Task hand-off

Before dispatching a substantial task, inspect the source and tests at its intended base. Trace the entry point
through the code that owns the behavior and choose the implementation approach. Settle design decisions that
affect behavior, compatibility or other tasks. Assign ownership of shared changes and establish their order
before dispatch. The implementer should be able to start with a targeted source check and proceed to edits.
If a design question still requires substantial investigation, resolve it before dispatching implementation.

Write for an implementer that follows a settled plan well but may fill a gap plausibly without flagging it. Add
decisions and examples, not length. Split work too large for one session into steps, each its own ticket, branch,
hand-off and, where the repo uses them, PR. Order them so that each leaves the base branch working. Once the product is
live, nothing unsafe may reach users in between.

For substantial delegated work, turn those findings into a scoped Markdown spec with the headings below. Include the
pinned base commit or dependent branch, the user's requirements, and the relevant project constraints. Use a concise
equivalent for trivial work.

- **Goal & Non-Goals** describes the deliverable and its boundaries.
- **Architectural Contracts** identifies shared interfaces, invariants, compatibility or migration requirements, and
  which task owns each shared piece.
- **File-by-File Plan** names the entry points and call path, and the edits at specific files and symbols. Write out
  the exact types, signatures, table columns, API messages and error behavior that the change adds or alters. For each
  part, name an existing implementation to copy and say what must differ. Work out the hard parts, such as queries,
  locking and access rules, as code or pseudocode with the reasoning. List the commits in order, with tests passing at
  each. Leave local naming, private helpers and test layout to the implementer.
- **Acceptance Criteria & Tests** defines specific cases, each with its input and expected result, the test file or
  existing fixture to use when relevant, the exact verification commands, and known unknowns.
- **Red Flags to Avoid** calls out concrete pitfalls and constraints that could otherwise be missed.

`tt` reads `roles.json` in `${XDG_CONFIG_HOME:-$HOME/.config}/tt/` when it starts an agent for a role. To run
Claude Opus 5.6 as orchestrator and Sonnet for implementers, put this in that file, keeping any other role
entries you already have.

```json
{
  "orchestrator": { "provider": "claude", "model": "claude-opus-5-6" },
  "implementer": { "provider": "claude", "model": "sonnet" }
}
```

While Claude Code usage is limited, use Codex GPT-6.2-Sol at medium effort for the orchestrator instead:

```json
{
  "orchestrator": { "provider": "codex", "model": "gpt-6.2-sol", "effort": "medium" }
}
```

Every role takes the same fields, independently. Set `provider` to `claude` or `codex`, with a
model and effort supported by that CLI. Omitted fields use the usual provider, its tt model, and the CLI effort
default, respectively. When reopening or restoring, tt uses the current role settings and resumes or hands over
the saved conversation. An explicit `tt switch` still takes effect immediately on the panes it moves.

To use Claude Code with DeepSeek for implementation, add `"implementer": { "profile": "deepseek" }` to the same
object. This selects Claude Code and defaults to `deepseek-flash` at `https://api.deepseek.com/anthropic`.
On the T14, set `"implementer": { "profile": "deepseek", "gateway": true }` to use the local system gateway.
See the README for provisioning. If you use an HTTP proxy, include `127.0.0.1` in `NO_PROXY`.

For direct access, use the environment, a private key file, or a 1Password reference.
To read the key from 1Password, add `"secret_ref": "op://Vault/Item/Field"` to the implementer settings. Enable
CLI integration in the 1Password desktop app under Settings → Developer and approve its authorization prompt
when requested. tt resolves the reference on each launch and resume. If the lookup fails, the launch stops.

Without a reference, make `DEEPSEEK_API_KEY` available in the launch pane's environment, or supply a private,
one-line key file at `${XDG_CONFIG_HOME:-$HOME/.config}/tt/deepseek-api-key` with mode 600. Set
`DEEPSEEK_API_KEY_FILE` in the launch pane's environment to use a different file. The launcher reads the key on
each start and resume. Keep the key file outside Git and Nix-managed configuration.

When the project calls for a review, a Claude Code implementer runs the `code-review` skill in its own session after
committing: the project's own if it has one, otherwise the built-in one. It reviews everything the branch adds to the
base recorded for the task, against the spec from the hand-off. Use the findings to decide what needs fixing, then
record them where the project says.

A Codex implementer instead runs a fresh headless Sonnet review after committing. Set `base` to the task's recorded
base commit and `head` to the committed head. Save the requirements to `"$dir/spec.md"` and the pinned diff to
`"$dir/diff"` in a fresh temporary directory outside the repo, then run from the repo:

```sh
dir=$(mktemp -d)
git diff "$base" "$head" > "$dir/diff"
# Save the task requirements to "$dir/spec.md".
env -u TMUX -u TMUX_PANE claude -p --model sonnet --effort medium --permission-mode dontAsk \
  --strict-mcp-config --add-dir "$dir" --tools "Read,Grep,Glob,Agent,Skill" \
  --allowedTools "Read,Grep,Glob,Agent,Skill" \
  --disallowedTools "Edit,Write,NotebookEdit,AskUserQuestion,Bash" -- \
  "/code-review Base $base, head $head. Diff: $dir/diff. Requirements: $dir/spec.md. Scope the change and
  surrounding area once yourself. If the skill calls for subagents, use forks that inherit that context; they must not
  pin the range or rediscover changed files, and read more only to prove or reject a concrete finding. Wait for all
  subagents and print the complete review. Stop after the review; do not triage, edit, commit, or post."
```

Check each finding against the code, fix and record it as the skill and project say. If the command fails or returns
no review, report that; do not review your own work instead.

## Where a request belongs

Reading anything anywhere is fine: files, `git log`, `gh`, other sessions' output. A request that changes anything in
another repo, however small (a pull, a checkout, an edit, a command with side effects), goes to that repo's place in
tmux; this session doesn't do it itself.

`tt places <ticket|path|repo>` lists the candidates, most specific first. One direct match (the ticket key, or
a path naming exactly one place) is the go-ahead: act without asking. Several, a fuzzy match, or none: ask, listing
them, and recommend one.

- **this**: do it here.
- **task / session / shell**: `tt send <pane> "<hand-off>"`. For a shell, pick one at a prompt, not one running
  a server.
- **archived**: `tt restore -p "<hand-off>" <ticket>`, not a new task.
- **closed** (a worktree whose window was closed): tell the user, `tt proj` reopens its window; don't start a
  duplicate.
- **nothing**: a new task, if the work ends in commits.

Include the user's request in their words and the relevant findings in the hand-off. A new task needs its base and,
when stacking on an open PR, that PR. After handing off, a session that isn't
the orchestrator reports the pane ID and stops, and follows it with `tt read <pane>` only when asked; the orchestrator
ends its turn (below).

## Orchestrating

The orchestrator designs each substantial change from the source before dispatch (see Task hand-off), then
delegates implementation to `tt new` tasks. Each hand-off says that an orchestrator started the
task and that the implementer runs unattended. An unattended implementer works to the project's definition of done
without stopping for the user and records review findings and decisions made without certainty where the project says.

It hears from its tasks through `tt wait`: it blocks until a task the orchestrator started or last sent work has
something to tell (a question, a report, stopped with its commits, pull request and checks, a PR that changed, a PR that
conflicts with its base, blocked on a prompt, out of usage, work it hasn't taken), prints it and exits. Claude Code runs
it as a background command (`run_in_background`), which wakes it on exit; Codex runs `tt wait --timeout 300` in the
foreground with a 6-minute command timeout, again each time it prints that nothing came. Before ending any turn while
tasks run, the orchestrator makes sure one `tt wait` is running (a second one just says one runs); its Stop hook refuses
the stop otherwise. It exits 3 once no task reports to it. It never polls a task with `tt read` or a loop; it reads a
pane only to answer what `tt wait` told. It answers asking tasks with `tt send`. A prompt starting "tt up:" means tmux
came back after a restart: its tasks were resumed but stopped where they were; it sends them on. The user may type into
any task, or the orchestrator, at any time; that doesn't stop it, and a task's questions to the user aren't the
orchestrator's to answer (`tt wait` leaves them out). `tt send` exits 4 while the pane's prompt holds the user's draft:
nothing was sent; send it again after the next `tt wait`.

An implementer in a task an orchestrator started ends each piece of work and each question with
`tt report "<one line>"`, then stops. A completion report includes the commit, verification results, any PR, and
deviations or open questions.

A project's own instructions may fill these slots, in plain terms. Where one is missing, the default applies:

- **Definition of done**: committed on the branch, the project's tests pass, plus a draft PR if the repo uses PRs.
- **Verifying a change**: whatever the README or build files show.
- **Where work is planned**: the orchestrator splits the request itself and keeps its own plan.
- **Integrating finished work**: the user merges the PR; the orchestrator stops at done.

Dependencies: a dependent piece starts once its blockers are done. With PRs it stacks on the blocker's branch; where the
project integrates into main itself, it starts from main after the blocker is integrated. A base that moved or merged is
no reason by itself to rebase a PR or merge the base into it: each push reruns CI. The orchestrator asks a task for
that, in a hand-off or later, only when the PR conflicts with its base (`gh pr view <number> --json mergeable` says
`CONFLICTING`), when the work needs something that landed there, or when the user asks.

Questions:

- An implementer in an unattended session decides implementation questions itself and records them where the project keeps
  review findings. It asks only about work across tasks (names, interfaces, decisions a sibling task shares), about
  the product, or about a contradiction with the plan that the Implementer role says to report, and never with
  AskUserQuestion (that blocks the pane, which only the person can answer): it ends its turn with the question. Every
  question says what it found, the options, its recommendation, and whether it's a one-way or two-way door. A product
  question that's a two-way door doesn't wait: it takes its recommendation, records it as answered-but-unsure, and says
  so in the question.
- The orchestrator checks rather than invents. It answers only from its plan, its decisions log, or the project's docs
  (ticket, glossary, ADRs), and says which; it may read the implementer's diff in its worktree, or its pane, first.
  Otherwise, for a two-way door: "take your recommendation and record it"; for a one-way door, it asks the user.
- It keeps a decisions log for the run, in a file outside the repo (or the scratchpad) that survives compaction, and
  sends a decision that affects sibling tasks to them.

The orchestrator comes to the user only when work can't move: a task blocked on a prompt, a one-way-door or product
decision it can't make, a failure no task can fix. It asks with AskUserQuestion in its own pane, so tt's notification
fires. It never answers a task's permission prompt by sending keys.

When every piece is done (and integrated, where the project integrates), it reports to the user one line per piece.
