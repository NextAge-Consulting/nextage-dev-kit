# Kit Maintainer Handbook

The kit maintainer's handbook: how the kit is built, how its subsystems work inside, and how a change to it reaches every project. Working **with** the kit — developing, designing or running the pipeline in a project that uses it — starts at `overview.md` instead.

This doc is the architectural anchor. When something in the kit, a hook, a command, or a rule is unclear or appears to conflict with another piece, this handbook wins. Update the handbook first, then update the kit to match.

---

## 0. Kit source layout

The kit is just another project — it has its own `.claude/` with project-custom commands that only make sense when working in the kit. Everything a consumer receives syncs via `_claude-project/`. Nothing is installed globally for consumers at all.

| Path | Destination | Purpose |
|------|-------------|---------|
| `_claude-project/` | consumer `<project>/.claude/` via `/sync-dev-kit` | Project-level config that should exist in every project: rules, hooks, skills, the gitflow commands (`/work` included), agents, `settings.json`, `templates/` |
| `_github-project/` | consumer `<project>/.github/` via `/sync-dev-kit` | GitHub Actions workflows |
| `_gemini-project/` | consumer `<project>/.gemini/` via `/sync-dev-kit` | Gemini Code Assist config + styleguide (PR-time AI reviewer) |
| `_claude-maintainer/` | Never a project. `kit-maintainer.md`, `commands/` and `scripts/` are copied to `~/.claude/` by hand (§0.1); `sync/` and `migrations/` stay in the kit | `sync/` is the sync engine, its suite and the procedure every project's `/sync-dev-kit` runs from the kit clone (§9.4). `migrations/` holds each `PROMPT.md`, and sometimes a codemod it reaches through `devKitPath`, that `/sync-dev-kit` runs in a project's session. The rest is the maintainer's own surface: `kit-maintainer.md` and `/review-stack`. |
| `_statusline/statusline.sh` | `~/.claude/statusline.sh` via `/install-statusline` (one-time) | The kit's custom statusline asset; referenced by `install-statusline.md`. |
| `.github/` | Nowhere — this repo's own GitHub automation | The `stack-watch` workflow and its script (§9.13). Consumer workflows live in `_github-project/`, never here. |
| `tests/` | Nowhere — sync reads only the `_*-project/` folders | Tests for kit-shipped files that must not ship with them, e.g. `tests/templates/check-workspace-tiers.test.sh`. Each case copies the real script into a throwaway repo where sync would put it. |
| `.claude/` | This kit repo's own active config | Mirror of `_claude-project/` PLUS kit-custom commands and scripts that only make sense in this repo: `install-cpl`, `install-statusline`, `shipkit` and `shippack` (commands + their helper scripts) and `uxes` (§12a.11). These never propagate anywhere. |

### Why consumers get nothing globally

**A command file in `~/.claude/commands/` outranks a project's copy of the same name.** Claude Code resolves personal over project, so a global command silently wins — and `/sync-dev-kit` deliberately does not scan `~/.claude/`, so it can never be updated or removed by the normal pull. The result is a file that ships once and then diverges forever, invisibly.

`/work` ships per-project like every other kit command. A client session is entered with `@projectname`, and `/work` is never issued from the agents view, so nothing needs it before a repo is open.

A stale global copy is caught at the only reliable point — `work.sh` refuses to run, with removal instructions, when it finds a `~/.claude/commands/work.md`. It is the one thing that executes on every `/work`, whichever doc won, so it is the only place the stale file can be caught. Neither a sync nor an installer can be relied on to run.

`/sync-dev-kit` ships per project the same way. The command and its launcher script, `.claude/scripts/sync-dev-kit.sh`, are all a project holds; the launcher finds the kit clone through `~/.claude/dev-kit-config.json` and runs the clone's engine, so every sync runs the kit's current engine and procedure. `work.sh` refuses while a retired global `sync-dev-kit.md` is installed, for the same reason as `work.md`.

**Whoever holds a project's keys syncs it.** A project's team names one person as its kit syncer, who takes the kit's releases on the team's own schedule (`kit-sync-cheatsheet.md`). The maintainer syncs only the projects whose keys they hold. Only the maintainer changes the kit.

### 0.1. Setting up a maintainer machine

This happens twice in the kit's life — a new machine, or someone taking over a fork — so it is prose, not a command. A dedicated installer for a twice-ever operation is a maintenance surface that earns nothing, and one that is run so rarely it can never be trusted to deliver a change.

Clone the kit, then from inside it:

```bash
KIT=$(pwd)

# 1. The maintainer surface — this rule and /review-stack.
mkdir -p ~/.claude/commands ~/.claude/scripts
cp _claude-maintainer/commands/*.md      ~/.claude/commands/
cp _claude-maintainer/scripts/*.sh       ~/.claude/scripts/
cp _claude-maintainer/kit-maintainer.md  ~/.claude/
chmod +x ~/.claude/scripts/*.sh

# 2. Where the kit lives. Every project's /sync-dev-kit reads this to find the kit.
cat > ~/.claude/dev-kit-config.json <<EOF
{
  "devKitPath": "$KIT",
  "lastConfigured": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

# 3. The two per-machine markers. Deliberately unshipped — a consumer
#    machine must not be able to self-promote.
echo '@kit-maintainer.md' >> ~/.claude/CLAUDE.md   # makes the maintainer rule load
touch ~/.claude/kitmaster                          # block-kit-edit.sh goes inert; /sync-dev-kit syncs the working tree
```

The kit's own suites compile code the way a consumer's build does, and the kit has no
`package.json` to install from, so they take two compilers from the global npm root:
TypeScript for every suite that reads source, and Tailwind for the token checker's ships
check, which compiles an app's stylesheet. Without them the suites that need them say so
and skip, and the pre-ship gate passes them unrun.

```bash
npm i -g typescript tailwindcss @tailwindcss/node @tailwindcss/oxide
```

Both markers are required and they gate different things. The `@kit-maintainer.md` import is what makes the maintainer rules load; the `kitmaster` file is what makes `block-kit-edit.sh` stop blocking kit edits, and makes a project's `/sync-dev-kit` sync from the kit's working tree as it stands, uncommitted migrations included, instead of requiring a clean, current `main`. A machine with one and not the other is misconfigured — the rule without the marker tells you that you may edit kit files while the hook refuses, and the marker without the rule yields the hook while nothing tells you the routing rules.

Verify:

```bash
ls ~/.claude/commands/review-stack.md ~/.claude/kitmaster
jq -r .devKitPath ~/.claude/dev-kit-config.json
grep kit-maintainer ~/.claude/CLAUDE.md
```

**`~/.claude/` is a copy, never a symlink.** Symlinking it at the kit would make global tooling follow whatever branch or half-finished edit the kit working tree happens to be sitting on. And this copy is maintained the same way a consumer project is — by editing both the kit source and `~/.claude/` to byte-identical in one pass, proven with `diff`. Re-running a setup procedure is not how a change is delivered.

### Sync flow summary

- **`_claude-project/` → consumer `.claude/`** via `/sync-dev-kit` (diff/review, lockfile at `<project>/.claude/.kit-sync.json`).
- **`_github-project/` → consumer `.github/`** via `/sync-dev-kit` (same lockfile, same flow).
- **`_gemini-project/` → consumer `.gemini/`** via `/sync-dev-kit` (same lockfile, same flow).
- **`_claude-maintainer/` maintainer surface → `~/.claude/`** by hand, in the same pass as the kit-source edit (§0.1). `sync/` and `migrations/` are read from the kit clone and never copied.
- **The kit → its `main`** only through `/shipkit` (§9.14).
- **`_statusline/statusline.sh` → `~/.claude/statusline.sh`** via `/install-statusline` (kit-local command; one-time).

The kit isn't enforcing 100% compliance. It's a baseline sync — consumer projects can consciously deviate (custom rules in `<project>/.claude/rules/project/`, project-specific skills, project-specific commands that never come from the kit). Divergence is expected, not a failure.

---

## 1. Who this is for

**The kit maintainer** — the one person who changes the kit, releases it with `/shipkit`, and installs the maintainer surface (§0.1). A project's kit syncer needs only `kit-sync-cheatsheet.md`.

Everyone else works with the kit and never needs this file. Their guides are role by role: `developer-handbook.md`, `designer-handbook.md` and `devops-handbook.md`, tied together by `overview.md`. One person often wears several of those hats; each guide stays short so that wearing one never means reading the others.

---

## 2. Config architecture

### 2.1. Surfaces

| Surface | Who sees it | What lives there |
|---------|-------------|------------------|
| Repo `.claude/` (committed) | Local Claude, cloud Claude, every dev on the project | Rules, hooks, skills, commands, scripts, agents, `settings.json` |
| Repo `.mcp.json` (committed) | Local Claude, cloud Claude | MCP server declarations (Ref, Exa) with env var expansion for keys |
| Repo `.claude/settings.local.json` (gitignored) | Local Claude only on the dev's machine | Per-dev permission allowlist, machine-specific paths |
| `~/.claude/` (user-global, not synced) | Local Claude only on that dev's machine | Global Claude Code settings, plugins, auto-memory, the dev-kit bootstrap for the maintainer |

### 2.2. What's committed vs gitignored

**Committed in every consumer project:**

```
.claude/
├── CLAUDE.md
├── settings.json
├── hooks/
├── commands/
├── scripts/
├── rules/
├── skills/
└── agents/
.mcp.json
```

**Gitignored in every consumer project (add to `.gitignore`):**

```
.claude/settings.local.json
```

### 2.3. Why no user-level reliance

Cloud Claude sessions do not load anything from `~/.claude/` — verified against Anthropic's own docs at https://code.claude.com/docs/en/claude-code-on-the-web.md. Only the repo `.claude/` directory and `.mcp.json` reach cloud sessions. If config isn't committed to the repo, it does not exist in the cloud environment.

This is why everything moved to project-level. Global config is local-only; cloud demands repo-level config.

### 2.4. Managed settings precedence

Claude Code loads settings in this order (highest to lowest priority):

1. Enterprise-managed settings (not used here)
2. `~/.claude/settings.json` (user global — local only, doesn't load in cloud)
3. `.claude/settings.json` (repo — authoritative everywhere)
4. `.claude/settings.local.json` (per-dev — local only, never committed)

Design rule: put team-shared config in `.claude/settings.json`. Put per-dev overrides (machine paths, personal permissions) in `.claude/settings.local.json`.

---

## 3. The gitflow subsystem

Git operations use a layered defense stack. Rules alone are not enforcement — they are reminders. Each layer fills a different reliability tier:

| Layer | Mechanism | Reliability | Role |
|-------|-----------|-------------|------|
| 1 | Rule in `.claude/rules/git.md` | <50% — Claude may drift | Reminder |
| 2 | Skill `gitflow` with natural-language triggers | ~75% — Claude decides when to invoke | Discovery / routing |
| 3 | Slash commands in `.claude/commands/` (canonical list in `skills/gitflow/SKILL.md`) | ~95% — deterministic once invoked | Primary mechanism |
| 4 | Hook `git-guard.sh` | 100% of Claude's Bash calls — script always fires | Enforcement |
| 5 | CI gates (commitlint, typecheck on PR) + `/merge` self-gating | 100% — cannot merge without passing | Backstop |

Every layer exists simultaneously. Dropping any layer reduces the reliability floor.

### 3.1. Design principles

- **Natural language preferred.** The user says "commit this" or "merge to main" in natural language. The skill's trigger metadata catches this and routes to the slash command. The user never has to memorize slash commands, but they exist as explicit fallback.
- **Scripts own the mechanics.** Each slash command is a thin wrapper that invokes a `gitflow` skill script. Scripts are deterministic shell — no Claude judgment between invocation and execution.
- **The hook is the 100% layer for Claude-originated commands.** Even if Claude drifts past rule, skill, and command and runs raw `git commit`, `git-guard.sh` denies it — along with the destructive operations (`reset`, `restore`, `revert`, `clean`, `checkout <file>`).

  How gitflow itself gets through: no token, no allowlist. The hook is a Claude Code `PreToolUse` hook, so it inspects the **top-level command string of a tool call**. When Claude runs `/commit`, the hook sees the invocation of `commit.sh`; the `git commit --no-verify` *inside* that script is a subprocess the hook never observes. Sanctioned commits pass because they are never top-level `git commit` calls in the first place.

  (An earlier revision used a command-context token created by the gitflow scripts. That mechanism was removed — the subprocess-invisibility property makes it unnecessary. Do not reintroduce token logic.)

  **Scope limit — this layer does not cover humans.** A `PreToolUse` hook fires only on Claude's tool calls. A developer committing from a terminal or an IDE is invisible to it. That is deliberate: the only way to gate those is a `.git/hooks/pre-commit`, and git hooks cannot be tracked in git or survive a clone, so the kit does not manage them (see §3.1.1). Terminal-side discipline rests on the CI gates, which no local bypass can evade.
- **No version bump in feature-PR scripts; changelog has a single writer.** Version bumps and `changelog.md` updates are owned by `/deploy` (see pipeline.md §2.1). Feature-PR scripts (`commit.sh`, `open-pr.sh`, `merge.sh`) commit code only — they never touch the manifest version field or `changelog.md`.

#### 3.1.1. Why the kit does not manage `.git/hooks/`

A `.git/hooks/pre-commit` is the only mechanism that can gate a commit made from
a terminal or an IDE. The kit deliberately does not ship one.

The reason is that a git hook cannot be delivered. `.git/hooks/` is not tracked
by git and is not copied by `git clone`, so a kit-managed hook would have to be
installed by the sync script into every checkout, and reinstalled after every
fresh clone, by every developer, on every machine. Miss any one of those and the
protection is silently absent — with no signal that it is missing. A guarantee
that fails open and quietly is worse than a documented gap.

What replaces it:

- **For Claude**, `git-guard.sh` denies raw `git commit` (§3.1). This syncs, is
  tracked, and cannot go missing.
- **For humans**, the CI gates — commitlint and typecheck on the PR — are the
  real enforcement. They run server-side, so no local bypass (`--no-verify`,
  `SKIP_GIT_GUARD=1`, deleting a hook) evades them.

A hand-rolled commit therefore cannot reach `main` malformed; it can only be
locally untidy until CI rejects it. That residual is accepted knowingly.

### 3.2. Working on a branch

All Claude-driven editing happens on a branch in the project checkout. One checkout, one branch at a time. One body of work → one branch → one PR.

**Lifecycle (the only verb you type is `/work`):**

- `/work` — on `main`, refresh from `origin/main` and stay there; no branch is cut until the first `/commit`. On a feature branch, resume it. Idempotent within a body of work.
- `/work <issue#[,issue#…]>` — links the issue(s) to the branch you are standing on and cuts no branch, on `main` or anywhere else. Re-run it on a branch that already carries links to add more.
- `/work <PR#>` — the number is checked against GitHub first (issues and PRs share one sequence). A pull request is picked up: its branch fetched and switched to, the readiness wait run, then `/triage` or `/merge` handed over. A PR mixed into a list of issues is refused.
- `/work --retrieve <branch>` — fetch a teammate's branch, fast-forward any local copy, switch to it. Refuses on a dirty tree; `/checkpoint` first.
- `/work --discussion <slug or artifact URL>` — pull a finished discussion back: the `analysis` skill's published page, its comment threads and any feedback that arrived outside it become `project-documentation/temporary/<slug>-plan.md`, and the discussion folder is removed.

Every shape of `/work` also reads the developer's own `project-documentation/temporary/handoff-<login>.md` once per session, lists the open issues assigned to them, and folds both into the opening orientation (§12c).
- `/merge` — squash-merge the PR, land the checkout back on `main`, delete the merged local branch; in a worktree, remove the worktree instead.

**One session = one body of work = one branch = one PR.** All commits made during a session land on the same feature branch. Re-run `/work <N>` to add more issues mid-stream. Use `/open-pr` once and `/merge` once.

**End-of-day on unfinished work:** `/commit` it (pushed) or `/checkpoint` it (local only), close the session. Next session's `/work` sees you are already on the branch and resumes — same branch, same body of work, no new branch created.

**Uncommitted edits carry onto the new branch.** Starting to edit before typing `/work` is ordinary — you noticed something first. `/work` on `main` refreshes it with `fast_forward_local_main` (in `branch_helpers.sh`), which carries the edits across the fast-forward (`--autostash`) and names any file where they clash with what came in. The first `/commit` then cuts the branch with them on it.

**A failed refresh never blocks.** If the fetch fails — offline, expired auth, missing scope — `/work` reports the cause and leaves local `main` where it was; nothing is lost, and `/catchup` closes the gap. Resuming an existing branch refreshes nothing by design: you are mid-body-of-work, and integrating new `main` is `/catchup`'s job (§4.6).

**A branch in the checkout is the default unit of isolation; worktrees are opt-in, and only through `/work --worktree`.** The opt-in exists for one case: two sessions on one project at once. Sharing a checkout, they share one branch and one index, and `/commit` commits everything, so one session's commit sweeps up the other's half-done work.

A worktree's costs are why it is never the default. Gitignored files are linked in one by one (`work.sh` links every `.env`/`.env.*` and `.claude/settings.local.json`), dependencies install per worktree (never a symlinked `node_modules` — bundlers resolve it to the primary's path and load packages twice), a dev server started from the other checkout serves that checkout's code, and kit edits made in a worktree reach `main` only through its PR. Because the worktree sits under the primary at `.claude/worktrees/`, Claude Code loads the primary's `CLAUDE.md` as an ancestor alongside the worktree's own copy; settings come from the worktree's copy, and `settings.local.json` from the main checkout.

How the cycle stays safe inside one:

- **The branch is cut at once** (`wip/<login>-<label>` off `origin/main`) — two worktrees cannot both hold `main` — and `/commit` renames it from the first message while unpushed.
- **Worktree detection is git's own:** `git rev-parse --git-dir` differs from `--git-common-dir`. No config key.
- **`/merge` merges on GitHub only** inside a worktree — git refuses to check out the `main` the primary holds — and never deletes the folder the session stands in. `merge.md` runs `ExitWorktree` (keep) first, then `worktree-remove.sh` from the primary, which removes that one worktree only when its PR is merged and nothing uncommitted is in it: plain `git worktree remove`, which takes gitignored content with it and refuses on anything modified or untracked. No `--force`, no `rm -rf`. A failed removal is reported and never turns a landed merge into a failure.
- **`/deploy` accepts a detached HEAD exactly at `origin/main`** and pushes `HEAD:main`, so `/merge --deploy-from-worktree` can keep the worktree to release from; `/deploy` removes it afterwards the same way.
- **The guard hooks resolve the project from the edited file's own repository**, not from `CLAUDE_PROJECT_DIR`, which stays at the primary in a worktree session.
- **`.claude/worktrees/` is gitignored** (`templates/.gitignore-additions`); without it the primary's `/commit` would add every worktree as an embedded repository.

**`worktree.bgIsolation: "none"` in `settings.json` is what keeps worktrees opt-in, and it is load-bearing.** Claude Code enforces worktree isolation on a BACKGROUND session at edit time: the first `Write`/`Edit` is refused with *"This background session hasn't isolated its changes yet. Call EnterWorktree first"*, and the refusal names this setting as the way to disable it. The enforcement is on by default and has not been relaxed — the `EnterWorktree` TOOL being opt-in is a separate thing from the guard, which fires whether or not you ever call it.

So the key is **independent of whether worktrees are used**. It sits in a `worktree` block only because that is where the harness reads it, which makes it look like worktree configuration and makes it the obvious thing to delete in a worktree cleanup. Delete it and every background session in that consumer is pushed back into a worktree on its first edit, however gitflow is written. Bash-driven edits keep working, so the breakage surfaces only when a session happens to use the edit tools — which is why it can go unnoticed for a long stretch.

Keep the block, keep its comment, and do not fold it into "worktree leftovers" in a future cleanup.


### 3.3. Where `/work` lives

`/work` ships per-project, exactly like every other gitflow command:

- **`commands/work.md`** — `<project>/.claude/commands/work.md`, synced from `_claude-project/commands/work.md`.
- **`work.sh`** — `<project>/.claude/skills/gitflow/scripts/work.sh`. It needs its siblings (`branch_helpers.sh`, `issue_helpers.sh`) and operates on the project's git context.

It ships per-project, never globally. A command file in `~/.claude/commands/` **outranks** the project's copy of the same name, and `/sync-dev-kit` does not scan `~/.claude/`. A global `/work` therefore wins silently and can never be updated or removed by the normal pull — it ships once and diverges forever.

`work.sh` guards that one-way door: it refuses to run, with removal instructions, when it finds a `~/.claude/commands/work.md`. That guard is the only reliable catch, because `work.sh` is the one thing that executes on every `/work` regardless of which doc won, and neither a sync nor an installer can be relied on to run.

If cwd is not a git repo, `work.sh` exits 3 ("not in a git repository") — a clear error rather than a silent fallback.

### 3.4. Same workflow, three surfaces

The model above is identical across launch surfaces:

| Surface | How project context is established | How `/work` is invoked |
|---|---|---|
| Standalone CLI in repo | `cd ~/projects/<repo>` before launching Claude Code | Type `/work` after launch |
| Agents view (background) | `@<repo>` in the launch prompt sets cwd | Include `/work` (or `/work <issue#>`) in the launch prompt |
| Claude Cloud | Cloud session already inside the repo | Type `/work` after the session starts |

The user-facing commands (`/work`, `/commit`, `/open-pr`, `/merge`) behave identically across all three. The "is this a background session?" question is internal — `/work` behaves the same regardless of surface.

---

## 4. Commit workflow

### 4.1. Trigger

Any of:
- User says "commit this", "commit", "commit the changes"
- User types `/commit` explicitly
- Claude detects work is complete (NEVER proactively — always waits for the user's explicit word, per `git.md` rule)

### 4.2. Procedure

1. Claude runs `git status` and `git diff --stat` to see actual changes
2. Claude categorizes changes by feature/purpose — groups related files, identifies distinct changes
3. Claude loads `skills/gitflow/references/commit-types.md` for emoji/type mapping
4. Claude builds conventional commit message:
   - Single feature: `<emoji> <type>: <description>`
   - Multi-feature: primary type + bullet list
5. Claude invokes `/commit` (or the skill auto-invokes on natural language)
6. The command calls `skills/gitflow/scripts/commit.sh` with the message
7. Script picks the branch: on `main` it cuts `<type>/<slug>` from the message; on a branch whose PR is assigned to someone else (`pr_handed_off`) it cuts one stacked on it, records the parent, and carries only the issue links added since the hand-off; anywhere else it commits in place. Then it stages all changes, commits with `--no-verify`, and pushes.
8. `git-guard.sh` never fires on that commit — the script's `git commit` is a subprocess, not a top-level tool call (§3.1). No token is involved.
9. Before staging, the script runs the gates that MIRROR CI so a failure costs a second here rather than a round trip after the PR is open: typecheck, Biome lint, and Semgrep over the files this commit touches (gated on CI declaring a `semgrep` job, and scoped to changed files so it stays seconds — CI still scans everything). Then the project gate: when `.claude/project-gate.sh` exists it runs with the fold base, and a failure exits 4 — the kit's own is §9.11. Then the integration gate (`run_integration_gate`): the coverage check, then the project's `test:related` script (`vitest related`) with `--run --project integration` on the changed TypeScript — through the project's script, so a credentials loader in front of vitest applies; integration tests, changed TypeScript and no `test:related` fail. That run is also where a database the tests cannot use is reported — the harness's globalSetup refuses before any test connects, naming the fix, and the gate prints its output whole; when no integration test reaches the change, no globalSetup runs and nothing touches the database. The separate `test:preflight` runs only at `/deploy`. The typecheck, biome, knip and the integration gate skip on unchanged code: each pass records the code fingerprint it passed on under the git dir (`gitflow-pass/<gate>`, via `gate_fingerprint` / `gate_unchanged` / `gate_record_pass` in `gates.sh`), and the next run on the same fingerprint says "code unchanged since the last pass (comments, whitespace and prose only)" and does not run. The fingerprint is `code-fingerprint.mjs`, beside the gitflow scripts: one hash of the working tree (tracked and unignored files), TypeScript and JavaScript read by TypeScript's parser — the syntax tree and every token's text, with comments and whitespace dropped, except tool-directive comments, the line distances in a file holding one, and JSDoc in JavaScript — and every other file by its git blob id, except Markdown, `project-documentation/` and the design judge's ledger `.claude/ui-pending.json`, which no check reads and which are left out, so an approval or a doc edit re-runs nothing. A file the parser cannot read cleanly, or a tree without TypeScript to load, is hashed byte for byte. The integration gate's record adds the fold base, since its coverage check and its `vitest related` measure from there. Only a pass is recorded, `--skip-typecheck` records nothing, and without node the gates run every time. Then the headless reviews and the design judge, run side by side by `run_headless_reviews` in `gates.sh`, so the gate takes as long as the slowest; each one's output is captured and printed whole, in a fixed order, once all finish, and a review failing fails the gate. The rule review (`rule-review.sh`): every rule-prose file changed since the fold base — the set `hooks/rule-prose.sh` defines — goes to a headless `claude -p` with no tools, no settings and no CLAUDE.md, which reports history, justification and counted lists in added lines only. The design judge (`design-judge.sh`, §12a.7): the locator finds every candidate in the change and the judge answers one yes/no question per candidate; a yes is a pending item in `.claude/ui-pending.json`, and the commit goes ahead; the session fixes each one that changes nothing on screen or in behaviour and puts the rest to the human. The SQL review (`sql-review.sh`): every Drizzle `sql` template on a changed line goes to a headless `claude -p` with the project's drizzle configs and its Drizzle schema files — found by content, every file that defines a table with a Drizzle table function, so introspected tables outside every config's `schema` count — which reports a table or column typed as text where the schema's object belongs, and only a name the schema confirms; the templates, then the configs and schema files, are inlined until 300,000 bytes (`SQL_REVIEW_MAX_BYTES`) are spent and the rest listed for the reviewer to read, so no change is too big to review; the developer fixes each finding or commits with `SKIP_SQL_REVIEW=1`. The SQL and test reviews can read the repository with Read, Grep and Glob — the only tools they have, pre-approved, with the repository added by `--add-dir` while each runs from a temp dir so no project settings or CLAUDE.md load; the rule review and the judge have no tools. The test judge (`test-review.sh`): when a TypeScript source or test file changed since the fold base, a headless `claude -p` receives each changed source file's diff and the top-level declarations it touches, every changed test, every test that imports a changed file, and the application code a changed test imports, and can read the rest of the repository, with the kit's criteria for what earns a test embedded in its prompt — what makes code risky, the primary-route, risk, development and unit kinds told apart by file name, ORM-only and duplicate tests, and that a test must call the application's code. It reports four kinds of finding: `missing` (risky behaviour no test proves), `reimplements` (a test running its own copy of the logic), `superfluous` (ORM-only, or a duplicate of another test, primary-route tests included) and `misnamed` (a test filed as the wrong kind); every finding fails the gate, as in the other reviews, and the developer fixes it or the human commits with `SKIP_TEST_REVIEW=1`. No change is too big to review: the input inlines, in that order, the changed sources' diffs, the changed tests, the covering tests and the context until 300,000 bytes (`TEST_REVIEW_MAX_BYTES`) are spent, and lists every file that did not fit by path under "NOT INLINED — read with the Read tool"; the gate prints what it listed and counts both in its summary. Before reporting a test `missing` or a duplicate, the reviewer greps the repository's tests for the function's name, so a test anywhere counts. All of them run on the developer's Claude subscription; a missing CLI or a failed call fails the gate, which exits 4. A review that passes records a key under the git dir (`gitflow-review-cache/<review>`, via `review-cache.sh`): a hash of the review script, its system prompt and schema, and the whole input it sent — the content under review and every reference file folded into it; a review that can read the repository adds the path and content hash of every file it is pointed at — the test judge every test file, the SQL review every drizzle config and schema file — so a change to one re-asks the review even when the input sent is unchanged. The next run with the same key says it is reusing that pass and makes no call, so re-running `/commit` after fixing something else does not pay for the same review again. A finding, or a review that could not run, is never recorded. commitlint is the one gate that remains CI-only, because it validates the PR title, which does not exist yet at commit time.

### 4.3. What the script does NOT do

- Does not update `changelog.md` (single-writer: `/deploy` is the sole author — see pipeline.md §2.1, §2.4)
- Does not bump version (handled by `/deploy` — see pipeline.md §2.1)
- Does not create a tag (same)
- Does not rename a branch, except an unpushed `wip/` branch `/work --worktree` cut, which takes the name derived from the message

### 4.4. Claude's responsibility

Generating a GOOD commit message is Claude's job, not the user's. The user saying "commit" is the only input required. Claude analyzes all diffs (current session + anything else uncommitted from previous sessions), produces one conventional commit message, and invokes the command.

### 4.5. Upstream tracking and `safe_push` (added 2026-05-12 evening)

**The bug we hit.** A branch created from `origin/main` can inherit `branch.<new>.{remote,merge}` tracking `origin/main` (git's `branch.autoSetupMerge` default). Under `push.default=simple` (modern default), a plain `git push` then fails with:

```
fatal: The upstream branch of your current branch does not match
the name of your current branch.
```

…because the upstream NAME (`main`) does not match the local branch NAME (`feat/...`). This bit issue #139's first push.

**Fixes layered top-down:**

| Layer | Where | What |
|---|---|---|
| Primary | `branch_helpers.sh:create_and_switch` | `git checkout -b` from local HEAD creates the branch with NO upstream; the first push sets it. |
| Belt-and-suspenders | `branch_helpers.sh:safe_push` | Reads `@{u}`; if it does NOT match `origin/<local-branch>`, push with `-u origin <local-branch>` to (re)set tracking. Used by `commit.sh`, `open-pr.sh`. |
| Recovery | `commit.sh --push-only` | When a prior `/commit` committed locally but failed at push (typical: a branch left with bogus tracking), retry the push without re-running typecheck/stage/commit. |

**Caller recovery for half-shipped commits.** A feature branch that inherited the bogus upstream still carries it. The fix in `commit.sh` (safe_push) is delivered THROUGH the file at `<project>/.claude/skills/gitflow/scripts/commit.sh`. For a stranded branch (committed but not pushed), invoke `commit.sh --push-only` while standing on the stranded branch:

```bash
cd <project>
<project>/.claude/skills/gitflow/scripts/commit.sh --push-only
```

The script reads `git branch --show-current` against cwd's git context, so it operates on whichever branch is checked out.

### 4.6. Catchup workflow (`/catchup`)

`/catchup` is the single command for "refresh the branch I'm on from origin." Behavior depends on which branch is checked out at invocation:

- **On main (between bodies of work, or just reviewing):** fetch `origin/main`, fast-forward local main, carrying any uncommitted changes across (`--autostash`): the usual case is work started before catching up, and the person needs the new commits without choosing a branch first. Fail-loud on local-only commits (anomalous under gitflow), and with exit 8 when the carried changes conflict with what came in — they stay safe in the stash. This is what you run when starting a session after someone else has merged + deployed and you want your local repo current before doing anything else.
- **On a feature branch:** merge `origin/<base>` (default `main`) INTO the feature branch via `--no-ff`. Push via `safe_push`.
- **On a stacked branch** (`branch.<name>.gitflow-parent` set by `/commit`): the base is the parent while its PR is open, so reviewers' fixes reach the work built on it. Once the parent merged or closed, the branch's own PR is re-pointed at `main` if `/merge` has not already done it (a parent merged some other way), the parent record is dropped, and `main` is the base.

One mental model: "catchup brings the branch I'm on up to date with origin."

**When to invoke (on main):**
- Starting a session two days after another developer merged + deployed.
- Reviewing someone else's just-merged work without touching feature branches.

**When to invoke (on a feature branch):**
- `gh pr view <N>` reports `mergeStateStatus: DIRTY` / `mergeable: CONFLICTING`.
- Long-lived branch lagged main by more than a couple of merges.
- Pre-`/open-pr` integration when you know main has changed.

Without this primitive the only paths would be `git merge origin/main` or `git rebase origin/main` (both forbidden direct git per `git.md`), or closing the PR and re-opening from a fresh branch off updated main — which works but wastes a whole PR cycle.

**Modes:**

| Invocation | Branch | Behavior |
|---|---|---|
| `/catchup` | main | Fetch `origin/main`, fast-forward local main with uncommitted changes carried across. Refuse on diverged main. Report old → new SHA + commit count pulled. |
| `/catchup` | feature | Fetch `origin/main`. If HEAD already contains it, no-op. Otherwise `git merge --no-ff origin/main` and push via `safe_push`. |
| `/catchup --base <branch>` | feature | Same as above against `origin/<branch>`. Ignored on main. |
| `/catchup --continue` | feature | After conflict resolution: stage all, complete merge commit, push. |
| `/catchup --abort` | feature | Abandon in-progress merge; restore tree. |

`--continue` / `--abort` are feature-branch-only — the on-main path is a fast-forward with no merge commit and no conflict possibility.

The on-main path delegates to `fast_forward_local_main` in `branch_helpers.sh`. The same helper is invoked by `/work` before cutting any new branch (see §3.2), so the freshness guarantee is uniform across both entry points.

**Conflict path.** On conflict, `catchup.sh` lists the affected files and exits non-zero. Claude / human resolves conflicts in-tree using `Edit` (no `<<<<<<<`/`=======`/`>>>>>>>` markers left), verifies with `git diff --check`, then runs `/catchup --continue` to complete and push.

**Why merge, not rebase:**

- **No force-push.** Rebase rewrites history and requires `--force-with-lease`; that class of operation stays behind explicit authorization.
- **Clean squash at ship time.** When `/merge` squashes the PR, the entire branch (including the catchup merge commit) collapses into one commit on main — no intermediate structure pollutes main.
- **Single conflict pass.** Rebase replays N commits and can surface the same conflict N times; merge resolves it once.

If linearizing history is genuinely needed before opening a PR, use `SKIP_GIT_GUARD=1 git rebase origin/main` as the rare-case escape hatch — that's not a primitive.

**Carve-out.** `catchup.sh` is authorized to run `git merge` and `git merge --abort` (see `git.md` carve-out list). This is the only gitflow script with that carve-out, and only for the catchup use case — not a license for any other script to call merge.

---

## 5. Checkpoint workflow

### 5.1. Trigger

- User says "checkpoint", "checkpoint this", "save progress"
- `/checkpoint` slash command

### 5.2. Procedure

1. Claude invokes `/checkpoint` (or skill auto-invokes)
2. Command calls `skills/gitflow/scripts/checkpoint.sh` with optional message suffix
3. Script stages all and commits with `🔖 wip: <timestamp or message>` on the current branch, `main` included. No branch is cut and nothing is pushed.
4. No local typecheck runs — checkpoints are never gated (speed over compliance for WIP)

Checkpoints are meant to be fast. Skip analysis. No changelog. No version.

### 5.3. The fold

`/commit` and `/ship-main` fold every unpushed checkpoint into the one real commit they make. `checkpoint_fold_base` (`branch_helpers.sh`) walks back from HEAD over commits whose subject starts `🔖 wip:` and that no remote ref contains; once every gate has passed, `fold_checkpoints` soft-resets to that base and the script commits once. The gates scan from the base, so content saved in checkpoints — which skipped them — is checked too.

Why the fold exists: `/deploy` reads subjects on `main` to compute the bump, so a checkpoint must never land there. Why after the gates: a failing gate then leaves the checkpoints exactly as they were.

`/commit` on `main` cuts its branch first, moving the checkpoints with it, and resets local `main` to the base straight away. Until `/commit` or `/ship-main` runs, local `main` is ahead of `origin/main`: `fast_forward_local_main` refuses and names the checkpoints, and `/deploy`'s in-sync gate refuses.

A checkpoint already on a remote is never folded — rewriting it would need a force-push.

`skills/gitflow/scripts/checkpoint.test.sh` covers all of this against a real bare origin.

---

## 6. Open-PR and merge workflow

### 6.1. Model

| Step | Who does it | Where |
|------|-------------|-------|
| Push branch, create PR with conventional title + AI-written description | Claude (via `/open-pr`) | Local or cloud |
| Run CI checks (commitlint, typecheck, Biome, Semgrep, tests) | `ci.yml` GitHub Action | CI |
| Wait for CI green + (if `/gemini review` was triggered for current HEAD) Gemini review on HEAD | `wait-for-pr-ready.sh` (invoked by `/open-pr`, `/triage`, `/merge`) | Local poll loop |
| Walk Gemini comments one at a time | Claude (via `/triage`) | Local or cloud |
| Verify CI + Gemini ready on HEAD, squash-merge PR | Claude (via `/merge`) | Local or cloud |
| Bump version + the project's changelog entry + tag + push + trigger deploy | Claude (via `/deploy`) | Local |

Dev actions per PR: `/open-pr` to start, `/triage` if Gemini has items, `/merge` to land on main. **`/merge` does NOT ship.** Multiple merged PRs accumulate on main; when ready to release, run `/deploy` to bump version, add the project's changelog entry, tag, push, and dispatch the deploy (CodeBuild projects by default). The readiness wait inside `/open-pr` / `/triage` / `/merge` is the same poll loop — the user sits at the keyboard while CI/Gemini run, the script blocks until ready or fails loud on timeout.

### 6.2. `/open-pr` procedure

1. Claude analyzes branch diff vs main: `git diff --stat main..HEAD` + `git log --oneline main..HEAD`
2. Claude generates PR title in conventional format (emoji + type + description)
3. Claude generates PR body from diff analysis. The body template (`commands/open-pr.md` Step 4) carries a `## Signature-change attestations` section: one type-check line for every type-visible change, plus a `Callers scanned: <symbol> → <file:line>, …` line for each compiler-blind seam change (raw-SQL names, string-keyed dispatch, cross-process payloads). This is the in-house enforcement surface for constitution §XIV (no paid cross-file code-graph review needed).
4. Claude settles who takes the PR: the author, unless the human names someone (`--to <login>`), asks to choose (`--to` alone, or `GITFLOW_PR_TO=ask` — Claude lists the collaborators), or their `GITFLOW_PR_TO` names a login.
5. Command calls `skills/gitflow/scripts/open-pr.sh`:
   - On a branch whose PR is already open, `--to` re-assigns it and nothing else runs.
   - Check the primary-route tests of every app, and the shared module, the branch changes (`primary_route_check`, running the primary-route-tests skill's `drift.mjs check --changed`): never audited, tests with no snapshot, or past the drift threshold — `THRESHOLD` in `drift.mjs`, a kit constant — prints a warning naming `/primary-route-audit <app>`, and the PR opens. `primary_route_refuses` is the hook the strict assurance level flips to make that a refusal (exit 16) before the push. Stands down, saying so, where the skill is not installed or `DB_ENGINE` is `None`.
   - Push the branch (`safe_push`).
   - A stacked branch — one `/commit` cut from a handed-off PR, recorded as `branch.<name>.gitflow-parent` — opens against that parent while the parent's PR is open, so its review shows only its own changes.
   - Detect `gh` availability — if present, `gh pr create --title ... --body ...`
   - If no `gh` (cloud containers), fall back to GitHub REST API via `curl` + `$GITHUB_TOKEN`
   - Assign the PR: to the author, or to the taker with their review requested (`hand_pr_to` in `branch_helpers.sh`).
6. **Handed to someone else:** the author's run ends here. The taker picks the PR up with `/work <PR#>`, which runs the readiness wait below in their session. The author keeps working on the branch; `/commit` there sees the PR is assigned to someone else and stacks a new branch on it, and `/catchup` follows the parent until it merges.
7. Otherwise the command invokes `skills/gitflow/scripts/wait-for-pr-ready.sh`:
   - **Trigger-aware** (2026-05-28): reads PR comments to decide whether to expect a Gemini review for the current HEAD. A `/gemini review` comment with `created_at` > HEAD's committer date arms the Gemini wait; absence means CI-only readiness. No author filter — manual triggers from the user are honored identically to scripted triggers.
   - Polls every 30s. Re-reads HEAD + trigger state each cycle (handles mid-wait pushes). Re-reads `GEMINI_NOT_INSTALLED` from `.claude/sync-substitutions.json` each cycle.
   - Ready = required CI checks pass AND (`GEMINI_NOT_INSTALLED=="true"` OR no `/gemini review` trigger for current HEAD OR Gemini Code Assist has posted a review on current HEAD). Under `TEST_RUNNER` `aws` (the project's value, `settings.sh --no-env`) the `full-suite` status must also be present, since CodeBuild can post it after GitHub's own checks finish.
   - Times out fail-loud after 15min with diagnostic naming likely causes (Gemini queued/rate-limited despite trigger, App not actually installed, PR in draft state, CI legitimately slow).
   - Exit 2 on CI failure, 3 on timeout, 5 on Ctrl-C.
8. commitlint CI check gates PR title format — blocks merge if malformed.
9. On wait exit 0: command prompts the user to run `/triage` (if Gemini items expected) or `/merge` (if not). Explicit handoff — never auto-invokes.

Note: `/open-pr` does NOT touch `changelog.md`; `/deploy` is the single changelog writer (pipeline.md §2.1).

### 6.3. `/merge` procedure

1. Claude checks `gh pr list` for current branch's PR
2. If multiple open PRs, list them and ask which
3. Command calls `skills/gitflow/scripts/merge.sh`:
   - **Uncommitted changes gate** — first of all, before any build and before anything reaches GitHub: tracked or untracked changes exit 26, each file listed and marked when the PR changes it too. The build gate builds the working folder, not the PR, so an uncommitted fix would hide a break the PR contains; and an edit to a file the PR changed would stop the post-merge switch to `main` after the merge had already landed. `merge.md` asks: commit with a review, commit without one, or — only when no listed file is in the PR and this is not a worktree — `--carry-uncommitted`, which merges and carries the edits onto `main` through a stash. Discarding them is never offered.
   - **Base drift gate** — next. When `origin/main` has moved past the branch, a trial merge (`git merge-tree`, which touches no file, index or ref) decides: a conflict refuses with exit 23 before any build or wait, and drift that merges cleanly is reported and the merge continues. The same drift report (`main_drift_report` in `branch_helpers.sh`) runs as a warning in `/work`, `/commit` and `/open-pr`, so a branch cut from a stale `main` is flagged when it is cut rather than at the squash. `--force-unchecked` bypasses it.
   - **Local production build gate** — every workspace that declares a `build` script (or the root, in a single-package repo) builds in the background while `wait-for-pr-ready.sh` polls in the foreground, and before the squash (exit 15 on failure, nothing merged), so the build's minutes are spent inside the wait. Its output is captured and printed whole when it finishes, never interleaved with the wait's polling. Whichever fails first stops the other: a failed build stops the wait and exits 15 with the build's output; a failed wait stops the build — every process under it — or, where its processes cannot be found, lets it finish, reports where it stood, and exits 11. An interrupt stops both. The gate counts the declared build scripts first and reports how many it built; with none it says so rather than reporting a build that never ran (`run_build_gate` in `gates.sh`). CI type-checks, lints and tests but never builds, so a build-only break (bundler / Tailwind / an import alias a package's own tsconfig doesn't map) is invisible to every earlier gate. `/merge` is the last moment the PR is still OPEN — a failure here is fixed on the branch that caused it, inside the PR already under review, instead of needing a second PR to repair the first. Not in CI on purpose: CI fires on every push, so building there would tax every commit, `/open-pr` and triage fix; once per merge is the right frequency. A passing build records its code fingerprint, taken before the build writes anything (`gitflow-pass/production-build`), so a re-run of `/merge` on the same code — after a failed wait, or with comments changed only — skips the build, saying so; a failed build is never recorded. `--workspaces` is added only when `package.json` actually declares a `workspaces` key (jq-tested — it errors on a single-package repo); a repo with no `package.json` skips the gate entirely. `--force-unchecked` bypasses it along with the CI gate.
   - **Stacked PR whose parent is not merged** — refused with exit 24 before anything else: squashing it would land it in the parent's branch, not `main`. Merging the parent re-points it.
   - Runs `wait-for-pr-ready.sh` (same poll as `/open-pr` step 7), alongside the build gate above — trigger-aware: catches the post-`/triage` case where the user invoked `/commit --review` and a fresh Gemini review is expected on the new HEAD. `/commit --no-review` posts no trigger and the wait proceeds CI-only. Bypassable via `--force-unchecked` for emergency hotfixes only (skips the build and the drift check too).
   - **Someone else's PR** gets an approving review from the person merging, posted before the squash, so the PR records who wrote, reviewed and merged it. A failed approval is reported and the merge goes ahead.
   - On a passed build and wait: `gh pr merge --squash` with the PR's own title and body as the commit message — explicit, because GitHub's default squash message depends on a per-repository setting, and its "commit messages" option drops the PR body and with it the `Closes #N` line `/deploy` reads (exit 22 if the title or body cannot be read, nothing merged). Open PRs stacked on the branch are then re-pointed at `main` — deleting a PR's base branch through the API closes that PR rather than moving it — and the remote branch is deleted as a separate, best-effort step, its absence confirmed.
   - **Post-merge cleanup**: switch this checkout to `main`, fast-forward it to the merged tip, delete the now-merged local branch, and reinstall dependencies if landing on the new `main` changed a package manifest.
   - **In a worktree** none of that runs: the script prints `WORKTREE-REMOVE`/`WORKTREE-BRANCH`, and `merge.md` runs `ExitWorktree` (keep) and then `worktree-remove.sh` from the primary (§3.2). With `--deploy-from-worktree` the worktree is detached at the merged `origin/main` and its branch deleted instead, for `/deploy` to release from and then remove.
4. **No further action needed from Claude.** The checkout is standing on the merged `main`; the next `/work` cuts a fresh branch from there.
5. **No automated post-merge action.** No version bump, no tag, no deploy. The squash commit sits on main until `/deploy` is invoked. Multiple merges may accumulate between deploys.

Changelog ownership, the `/deploy` procedure and version bumps are DevOps reference: `pipeline.md` Part 2.

### 6.4. `/triage` — Gemini review walkthrough

`/triage` walks through open Gemini Code Assist review comments on the current PR **one at a time**. Used between `/open-pr` and `/merge` when Gemini's review surfaces actionable items.

Procedure:
1. Resolve the open PR for the current branch via `gh pr list --head <branch>` (or accept a PR number argument)
1.5. Confirm Gemini reviewed the current HEAD: invoke `wait-for-pr-ready.sh --pr <N>` first. The wait is trigger-aware — it reads PR comments to decide whether a `/gemini review` was posted for the current HEAD. If the trigger comment exists and Gemini has posted its review, ready. If no trigger comment exists for HEAD (e.g. last `/commit` was `--no-review`), CI-only ready — meaning there is no fresh Gemini review for triage to walk. Surface that to the user; they can re-trigger (`gh pr comment <N> --body '/gemini review'`) and re-invoke, or skip triage. `GEMINI_NOT_INSTALLED="true"` short-circuits the Gemini path entirely.
2. Pull Gemini reviews + inline comments via `gh api` filtered by `user.login == "gemini-code-assist[bot]"`; filter stale-commit and user-resolved items; keep the API's order, which is Gemini's severity order and the order the PR page shows
3. Present item 1 with location, severity, Gemini's concern, proposed fix, and a one-line recommendation (`fix | skip | discuss`); **wait** for user decision
4. On `fix`: implement and stage it, uncommitted, and post a threaded `Fixed in upcoming commit.` reply on the finding.
5. On `skip`: post a 1-2 sentence **threaded** reply with the reason via `gh api POST .../comments/{id}/replies` (not `gh pr comment` — that loses thread context), written and posted without asking the user to approve its wording. **Then stage an inline source comment at the flagged line stating the carve-out reason** (one to three lines, e.g. `// §VI safe: absolute-instant audit timestamp, not user-facing`). Both are required: PR-thread reply is the audit trail; inline comment is the durable record. Gemini reviews are stateless across cycles — without the source-level record, the same finding resurfaces on the next push and costs another triage cycle. Inline comment lands as part of the single end-of-triage commit (not a separate commit).
6. Advance to item 2; repeat until done. Final summary lists fixed/replied/skipped counts, then one `/commit` with every fix and carve-out comment, on the user's go-ahead; they choose `--review` or `--no-review` for the new HEAD.

Hard rules: one item at a time (no batching), never auto-act, NEVER commit mid-triage (single end-of-triage commit batches all fixes + carve-out comments; multiple `--review` commits = multiple Gemini cycles + wasted quota), every declined finding lands an inline source comment at the flagged line, Gemini-only for MVP (human reviewer comments and other bots are future scope), recommendation is a hint not a filter.

See `commands/triage.md` for the full procedure and edge cases.

### 6.5. `/ship-main` — the deliberate direct-to-main exception

`/ship-main` commits a conventional message **directly on `main`** and pushes — no branch, no PR, no CI. It is the conscious exception for quick infra / config / emergency / "get it in and back to clean" work where a full branch → PR → CI → merge cycle is theater.

| Use `/ship-main` | Use `/commit` (the default) |
|---|---|
| Conscious infra / config / emergency change you want on main NOW | Real feature work |
| You accept no PR, no CI, no review — main's history is the trail | You want branch → PR → CI → review → merge |
| Sitting on dirty `main` and want back to clean | Anything that deserves review |

**Never inferred.** Being on dirty `main` is often *accidental* — work started before `/work` — so a bare `/commit` on `main` still auto-branches — that's the safety. `/ship-main` is the opposite, on purpose, and only when invoked by name.

- **Validation stays.** The script runs `check-types`, `biome lint`, `knip` (when `KNIP_GATE` is on), `semgrep`, the project gate, the integration gate, the headless reviews and the design judge over the files the commit touches — the same gates as `/commit` (§4.2 step 9), and they matter more here: a finding that slips through does not sit on a branch awaiting review, it lands on the default branch and breaks CI for everyone. `--skip-typecheck` is a true-emergency override for the TYPECHECK alone; every other gate sits outside that guard, and only a review has its own human-authorized `SKIP_*_REVIEW=1`.
- **Pushes straight to main.** If `origin/main` advanced, it rebases the commit onto it and re-pushes; conflict → stop and resolve.
- **Feeds `/deploy` like any main commit.** `/ship-main` commits land on `main` and are read by the next `/deploy` (commit subjects since the last tag) to compute the bump level, exactly like a merged-PR squash commit. Conventional format is therefore required, not optional.
- **Requires require-PR off** (the default — pipeline.md §1.1). With require-PR set, GitHub rejects the direct push.

Full spec: `commands/ship-main.md`.

---

### 6.6. The org repo's flow

An org repo (`REPO_KIND` = `org`) changes AWS, so its PR is released by applying it, and
only then merged — `main` there only ever holds what is live. Its people-facing page is
`org-repo-cheatsheet.md`.

**Two halves, one switch.** `repo_kind.sh` answers two questions — `repo_holds_infra`
(`org`, `combo`) and `repo_holds_app` (`app`, `combo`) — and every script asks those,
never the kind. A combo repo is a project that keeps its own Terraform — its layout, state and docs, with
no org setup: each command runs the infrastructure half below for Terraform and the app
half for code, with no logic of its own. `/deploy` hands to `deploy-org.sh` when the repo holds infrastructure and either holds
no app or runs on a PR branch; on main in a combo repo it releases the app. A combo PR
that also changes the app — a file outside `infra/terraform/`, `project-documentation/`,
`.claude/` and Markdown — is released in the same run: after the merge, `deploy-org.sh`
execs `deploy.sh` from main with the arguments it was given. `/merge` in a
combo repo refuses only a PR `changed-roots.sh` finds Terraform in.

- **`/open-pr`** commits uncommitted work through the `/commit` procedure, plans every root
  `changed-roots.sh` reports, and writes each root's `plan-summary.sh --block` into the
  body. `open-pr.sh` refuses a body missing a changed root's block (exit 14).
- **`/deploy`** — `deploy.sh` hands over to `deploy-org.sh`: the PR targets main and the
  branch holds all of main (exit 30, 31), CI green (`wait-for-pr-ready.sh`), a fresh plan
  per root compared with the PR's block, apply, `merge.sh` with
  `GITFLOW_ORG_DEPLOY=1`, `gen-reference.sh` committed straight to main (as `deploy.sh`
  commits the release, so no CI run waits on generated docs; exit 29 if it fails), then every issue the PR closes moved to
  the deploy status. A mismatch stops before any apply (exit 26); a failed apply stops
  before the merge (exit 28). A root whose fresh plan is empty is already live and is not
  re-applied, so a re-run after a failed merge only merges.
- **The audit level** (`ORG_AUDIT` = `on`): `deploy-org.sh` refuses while
  `infrastructure-access-and-change.md` is missing (exit 32), and an org `open-pr.sh`
  refuses a branch linking no issue (exit 15). `ORG_DEPLOY_APPROVAL` = `required`:
  `deploy-org.sh` refuses until the PR's review decision is `APPROVED` (exit 33). Both are
  checked before anything is planned.
- **`/merge`** refuses without `GITFLOW_ORG_DEPLOY=1` (exit 25). **`/ship-main`** refuses a
  Terraform change unless every root it touches plans no changes (exit 14) and ships docs as usual.
- **In an app repo**, `deploy.sh` reads `Needs <owner>/<repo>#N` from the release's
  commits and refuses (exit 25) until each is live — the org PR merged, or a merged PR
  that closes the org issue, whatever the repository's auto-close setting.

## 7. Commit types and the changelog

### 7.1. Commit types

See `skills/gitflow/references/commit-types.md`. Summary:

| Emoji | Type | Use |
|-------|------|-----|
| ✨ | feat | New feature |
| 🐛 | fix | Bug fix |
| 📚 | docs | Documentation |
| 🎨 | style | Formatting |
| ♻️ | refactor | Restructuring, no behavior change |
| ⚡ | perf | Performance |
| 🧪 | test | Testing |
| 🔧 | chore | Maintenance |
| 🔖 | wip | Checkpoint (auto-format) |

Format: `<emoji> <type>: <description>` (imperative mood, first line <72 chars).

### 7.2. The changelog

The kit ships no changelog rules. A project's changelog is set by its own `.claude/rules/project/changelog.md` — audience, content, format, headers, placement — and `/deploy` writes an entry only when that rule exists. The kit owns the mechanics: `/deploy` Step 3 writes the entry as a patch, and `deploy.sh --changelog-patch` checks it among the state gates and lands it in the release commit (pipeline.md §2.3–§2.4).

---

## 8. Project bootstrap

A new project is set up by walking `new-project-setup.md` with Claude. The kit's part is its step 4: the "Set up" prompt in `kit-sync-cheatsheet.md` copies `/sync-dev-kit` and its launcher into the project, and the first `/sync-dev-kit` brings everything else — `.claude/`, `.github/`, `.gemini/`, the root configs and `.gitignore` lines — and walks the settings.

---

## 9. Kit sync workflow

### 9.1. Philosophy

Nothing is ever full-replaced. Every sync is a three-way comparison per file: kit current vs kit baseline (last sync) vs project current. Every difference is shown as a diff, Claude recommends a resolution, the user decides. Resumable — if the user stops mid-review, partial syncs preserve state in the lockfile.

### 9.2. Lockfile

`.claude/.kit-sync.json` in every consumer project (committed):

```json
{
  "kitRepo": "https://github.com/NextAge-Consulting/nextage-dev-kit",
  "lastSyncedCommit": "<kit commit SHA at last sync>",
  "lastSyncedAt": "<ISO timestamp>",
  "files": {
    ".claude/hooks/git-guard.sh": { "sha": "<hash of what sync wrote>", "mode": "owned" },
    ".claude/rules/project/ui-inventory.md": { "sha": "<hash of what sync wrote>", "mode": "merge", "skeleton": "<hash of the kit-owned text>" },
    ".github/workflows/pr-title.yml": { "sha": "<hash of what sync wrote>", "mode": "owned", "skeleton": "<hash without the action refs>", "skeletonPins": true },
    ".gemini/config.yaml": { "sha": "<kit hash at refusal>", "mode": "owned", "declined": true }
  },
  "pendingMigrations": ["<a migration a sync listed and did not run>"],
  "migrationsRunAhead": ["<a migration run before the kit committed it>"]
}
```

Committed so every dev and every cloud session has the same baseline. `sha` is the hash of what sync wrote — substituted, canonicalized for `settings.json`, region-merged for a `merge` file, with the project's newer action pins carried for a workflow. `skeleton` is recorded for `merge` files and workflows only, and `skeletonPins` marks a workflow's, taken without its action refs (§9.10). `pendingMigrations` is present only while a migration is carried to the next sync; `migrationsDone` exists only during a sync, between `--migration-done` and `--finalize`. `migrationsRunAhead` is present only while the project holds a migration it ran from the maintainer's working tree that the kit's history up to `lastSyncedCommit` does not yet contain (§9.4).

### 9.3. Sync states per file

| State | When | Action |
|---|---|---|
| `clean` | Kit and project both match the baseline | Silent skip |
| `clean-first` | No baseline yet; project already matches the kit | Silent skip; finalize records the baseline |
| `clean-converged` | Both moved to the same content (a `merge` file whose project changed only its regions lands here too) | Silent skip; finalize records the baseline |
| `kit-only` | Kit changed, project did not | Show diff, recommend apply |
| `patched` | `owned`/`merge` file: project changed kit-owned text and the patch register sanctions it | Reported every sync with both issues and a recommendation (§9.10) |
| `unsanctioned` | `owned`/`merge` file: project changed kit-owned text with no register entry | Reported loudly every sync; revert to the kit or register it |
| `conflict` | `owned` file, no register entry: both changed, differently | Three-way diff; recommend the kit's version |
| `conflict-first` | No baseline yet; project and kit differ | Show both, the user decides |
| `template-kept` | `template` seed the project already has (untouched, adapted or deleted), which the kit has since changed | Silent skip — a seed is the project's |
| `merge-unmarked` | `merge` file whose project copy has no region markers | Never written; the content is moved into the regions by hand |
| `merge-invalid` | `merge` file with malformed markers, or a project region the kit lacks | Never written until the markers are fixed |
| `new-kit` | Kit file the project does not have | Show, recommend apply, or decline |
| `declined` | The project refused this file at its current kit content | Silent skip |
| `project-deleted` | Baseline and kit have it; the project deleted it | Ask: re-add or accept |
| `removed-kit` | Kit deleted a file the project still has | Ask: delete or keep as project-owned |

The scan also reports `unmapped_templates` (a `templates/` file with no destination mapping — a kit defect), `skipped_unconfigured` (files skipped because the setting their destination depends on — `SHARED_MODULE_DIR`, `DB_ENGINE`, `DESIGN_UI_PACKAGE`, `DESIGN_FEED_BARREL` — is empty or rules them out), `repo_kind` and `skipped_by_repo_kind` (§9.12), `stale_patches` (§9.10), and `migrations_pending` (§9.4).

### 9.4. Sync procedure

`/sync-dev-kit` (invoked from the project root, on whatever branch you are standing on). The command is a launcher; the procedure it follows is `_claude-maintainer/sync/procedure.md` in the kit clone:

1. **Prepare the clone.** `.claude/scripts/sync-dev-kit.sh --prepare` finds the clone through `devKitPath` (`~/.claude/dev-kit-config.json`). On a syncer's machine it refuses unless the clone is on a clean `main`, then fast-forwards it to `origin/main` — the kit's latest release. On a maintainer's machine (`kitmaster`) it syncs the working tree as it stands, and the scan warns when that is dirty or behind its remote.
2. **Scan, writing nothing.** `--scan` reports every file's state (§9.3), the settings the walkthrough will ask about, and the migrations pending.
3. **Brief, then ask once for the go-ahead.** Claude tells the user what this sync asks of them: one line for the mechanical file count, each file that needs a person, each setting to decide, and each migration's estimate (§9.4.3) — the user's interactive minutes and how much of the project it touches. A no changes nothing.
4. **Settings.** `--apply-substitutions` writes the substitutions file, and the walkthrough (§9.8) fills it.
5. **The mechanical pass.** Every `kit-only` and `new-kit` file is applied with `--apply-file`, without asking file by file. Then each file that needs a person is put to the user, one at a time.
6. Run each migration the scan lists (`migrations_pending`) in the same session, oldest first, recording each with `--migration-done`. The list is the migrations the kit added after the project's `lastSyncedCommit`, plus any carried forward; a first sync runs none. One that commit itself holds is never listed, so a squash or a rebase that leaves the commit out of the kit's history and re-adds its migrations in a new commit offers none of them again. On a maintainer's machine it ends with every migration the working tree holds and the kit's HEAD does not (`migrations_uncommitted`), in name order — the order one commit adding them lists them in — less those already run, so a kit change is tested with its migration before `/shipkit` commits it. A migration that breaks consumers on purpose is how the pre-ship gate's accepted findings get fixed (§9.11)
7. At end (`--finalize`): **stamp the lockfile** — set `lastSyncedCommit` to kit HEAD SHA + `lastSyncedAt` (per-file SHAs are already current from `--apply-file`), carry any listed committed migration not run into `pendingMigrations`, and record each uncommitted one run in `migrationsRunAhead`. That record keeps it from running again when the kit commits it after this `lastSyncedCommit`; finalize drops an entry once the kit's history up to the new `lastSyncedCommit` holds that migration, or, on the maintainer's machine, once the draft is gone from the working tree. A syncer's finalize prunes the record the same way but never adds to it, and keeps an entry its release does not hold yet. A first sync on the maintainer's machine records every uncommitted migration, as the project starts on the working tree. **Sync does not commit or push** — committing is gitflow's job, not sync's. The applied `.claude/` changes plus the lockfile bump are left as a normal uncommitted change in the working tree; the user lands them with `/ship-main` (or `/commit`). Sync runs **zero git mutations in the project** (see §9.4.1); its only git is `--prepare`'s fetch and fast-forward of the kit clone.

### 9.4.1. Why sync does no git (the bootstrap problem)

Sync modifies the very mechanism that runs gitflow commands (`.claude/commands/`, `.claude/skills/`, `.claude/settings.json`, etc.). If sync were to commit itself via `/commit` or `/merge`, an unanswerable question arises: which version of those commands runs — the old one being replaced, or the new one being installed?

The resolution is simple: **sync does no git at all.** It applies the accepted kit updates to the working tree and stamps the lockfile — nothing more. The commit is a **separate, later, user-initiated step** (`/ship-main` is the natural fit; it commits + pushes straight to `main` in one move). Because no commit happens *during* sync, the "which version runs" question never arises, and there is no need for `SKIP_GIT_GUARD`, a kit-sync branch, a PR, or an admin-merge. This also un-duplicates logic that now lives in `ship-main.sh` — sync syncs; gitflow commits.

This also means:

- **Sync runs on whatever branch you are on, mid-feature included.** There is deliberately no on-`main` requirement. The lockfile records the KIT's SHAs, so applying on a feature branch stamps exactly the values it would on `main`; abandon the branch and the stamp is discarded with the files it describes. Running mid-feature is the point — a rule fixed while working is live in context for the rest of the session rather than stranded until a merge.
- **After sync, the changes are uncommitted.** The interactive `--apply-file` review IS the review — each change was inspected and accepted before it landed in the working tree. Land the result with `/ship-main` (straight to `main`, no PR — there's nothing for a sync PR to gate on: `.claude/` rules, slash commands, sync scripts have no runtime surface to test). `/ship-main` requires require-PR off (the default); `enforce_admins` is irrelevant — nothing admin-merges.
- **Applied kit updates ride the same commit as the rest of the body of work.** That is the house model (one body of work, one PR — `rules/git.md`), not something to avoid. Splitting them out would be exactly the ceremony the constitution forbids.

### 9.4.2. Long, interrupted sessions

The interactive part (steps 4–6) can stretch across multiple sessions:

- User invokes `/sync-dev-kit`, reviews + accepts 3 files, closes the session.
- The lockfile records per-file SHAs as each is applied; pending files are still surfaced in the next `--scan`.
- Working tree has 3 uncommitted .claude/ changes between sessions. No commit yet.
- User reopens `/sync-dev-kit` next session; Claude scans, picks up where left off, reviews remaining files.
- When the review queue is empty (or the user explicitly stops with "finalize anyway"), Claude invokes `--finalize`.
- `--finalize` stamps the lockfile. The accumulated changes stay uncommitted until the user lands them with `/ship-main` or `/commit`.

The user's UX is just `/sync-dev-kit`. Claude orchestrates the modes (`--prepare` → `--scan` → `--apply-substitutions` → `--apply-file` per file → `--finalize`). The user never sees the internal mode flags.

### 9.4.3. Migration estimates

**A migration is a prompt written against a project that already holds the new kit files, so the briefing cannot dry-run it.** It reports an estimate instead, from the migration's own `## Estimate` section, above its `---`:

- **`Kind`** — mechanical, or asks for decisions, naming which. `/shipkit` reads it for the release title.
- **`Your time`** — the developer's minutes in the session deciding, per decision point. A mechanical migration is "none — runs unattended" however much code it changes; the unattended work is never estimated.
- **`Blast radius`** — read-only commands, written by the migration's author, that count what the change affects in this project. The author knows what "affected" means for their change; only the project knows how many it has. The commands read new kit content from the clone, since the project still holds the old.

The briefing runs those commands and combines the counts with the other two lines: "asks for decisions, 12 blocks, about 25 minutes." A migration without an Estimate gets a cold estimate, from its opening paragraph and steps, labelled as such. Across a backlog every migration is measured against the project as it stands: an earlier migration may change what a later one counts, but not its order of magnitude, and that is what the briefing is for. `.claude/rules/project/migrations.md` is how a migration and its Estimate are written; `/shipkit` refuses to release one without it.

### 9.6. Settings.json handling

`.claude/settings.json` uses 3-way comparison like every other file, with one wrinkle: both sides are compared as **jq-canonicalized JSON** rather than raw bytes, so a reordered key or reindented block does not surface as a diff on content that is semantically identical.

Every field — `hooks`, `permissions`, `env` — flows through normal 3-way state. The kit owns them all; there is no project-owned carve-out.

**Implementation:**

- `canonicalize_settings` in `_claude-maintainer/sync/sync-dev-kit.sh` reads JSON on stdin and emits `jq '.'` output on stdout.
- `sha256_settings_kit` / `sha256_settings_proj` replace the generic `sha256_substituted` / `sha256` for the `_claude-project/settings.json` path, so both sides go through the same normalization.
- The same canonicalization applies in `--apply-file _claude-project/settings.json`, so the written file matches the SHA the scan computed.
- The lockfile baseline SHA for settings.json tracks the canonicalized content.

**A project's own hooks go in `.claude/settings.project.json`** — `{"hooks": {<event>: [<entries>]}}` in `settings.json`'s own shape, committed and owned by the project. `canonicalize_settings` composes it into the kit's file, each event's entries after the kit's, so the written `settings.json` carries both and Claude Code runs every matching entry. Sync never writes the sidecar and `block-kit-edit.sh` does not guard it. A change to it reaches `settings.json` on the next sync, as `kit-only`. A sidecar holding anything but `hooks`, or invalid JSON, stops the scan (exit 5).

Cross-reference: §9.7 (placeholder substitutions, the general kit-template specialization mechanism).

### 9.7. Placeholder substitutions (`sync-substitutions.json`)

Some kit templates — workflow files, config files — contain values that are specific to each consumer project. Shipping these as hardcoded strings ties the kit to one project; shipping them as plain placeholders means every consumer's actual values conflict with the kit on every sync. Neither works.

The solution is an inline placeholder + per-project substitution table.

**Kit side** — templates use `{{KEY}}` markers:

```ini
# In _claude-project/gitflow-project.conf:
GITFLOW_PROJECT_ID="{{GITFLOW_PROJECT_ID}}"
```

`{{KEY}}` syntax is used specifically because it's unambiguous — won't collide with legitimate content in shell, YAML, JSON, or Markdown. (Older `<name>` style risks matching literal angle-bracket text in docs.) All future kit templates use `{{KEY}}` for any project-specific value.

**Consumer side** — `.claude/sync-substitutions.json` maps each key to its real value for this project:

```json
{
  "GITFLOW_PROJECT_ID": "PVT_...",
  "GITFLOW_STATUS_FIELD_ID": "PVTSSF_...",
  "GITFLOW_STATUS_IN_PROGRESS_ID": "..."
}
```

Current kit-referenced placeholders (authoritative list is in `_claude-project/sync-substitutions.json`'s `_placeholders_referenced_by_kit` block):

| Key | Consumed by | What the value is |
|-----|------------|-------------------|
| `GITFLOW_PROJECT_ID` | `_claude-project/gitflow-project.conf` | GraphQL node ID of the Project the lifecycle transitions write to. Empty → no board (silent skip). Set → the other four `GITFLOW_STATUS_*` keys are all required; an empty one fails the command that needs it. |
| `GITFLOW_STATUS_FIELD_ID` | `_claude-project/gitflow-project.conf` | GraphQL field ID of the Status single-select on that project |
| `GITFLOW_STATUS_IN_PROGRESS_ID` | `_claude-project/gitflow-project.conf` | GraphQL option ID for "In Progress" — set by `/work <N>` |
| `GITFLOW_STATUS_STAGED_ID` | `_claude-project/gitflow-project.conf` | GraphQL option ID for "Staged" (code complete, waiting for deployment) — set by `/commit` and `/ship-main` for each issue answered code complete, and by `/open-pr` for every linked issue |
| `GITFLOW_STATUS_DEPLOYED_ID` | `_claude-project/gitflow-project.conf` | GraphQL option ID for the deploy status — set by `/deploy` after tag push for every issue named by a closing keyword since the last tag. The column may be named anything (`Done`, `Deployed`, …). `/merge` does NOT trigger it. |
| `GEMINI_NOT_INSTALLED` | gitflow scripts (runtime-read via `jq`) | Inverted-default toggle — DEFAULT (missing/empty) = Gemini is installed → trigger scripts (`/open-pr`, `/commit --review`) post `/gemini review` comments, and `wait-for-pr-ready.sh` honors triggered reviews. Set `"true"` only when Gemini is genuinely absent from the repo → trigger scripts skip posting and the wait treats Gemini as `skipped`. Naming captures a fact about the repo, not a config preference. Semantics deliberately INVERTED from `GITFLOW_*` (which use empty = disabled) because the name encodes a negation. See "Runtime-read placeholders" below |
| `AWS_ACCOUNT_ID` | `_claude-project/rules/cli-utilities.md` (runtime-read via `jq`) | 12-digit AWS account ID this project's infra lives in. Confirm `aws sts get-caller-identity` matches it before any operation. Empty → project has no AWS. See "Runtime-read placeholders" below |
| `AWS_REGION` | `_claude-project/rules/cli-utilities.md` (runtime-read via `jq`) | Default AWS region for this project's resources, e.g. `us-east-1`. Passed as an explicit `--region` on every AWS CLI command; never the shell default, which is per-machine and routinely points elsewhere. Empty → project has no AWS. See "Runtime-read placeholders" below |
| `AWS_PROFILE` | `_claude-project/rules/cli-utilities.md` (runtime-read via `jq`) | Named AWS CLI profile for this project's account, e.g. `acme-prod`. Passed as an explicit `--profile` on every AWS CLI command. Empty → default profile / no AWS. See "Runtime-read placeholders" below |
| `ORG_REPO` | `skills/terraform/SKILL.md`, `deploy.sh` (runtime-read via `jq`) | `owner/name` of the organization's org repo — all of the account's Terraform, the org map at `project-documentation/org-map.md`, the infrastructure docs. A project files its infrastructure needs as issues there. In the org repo it names itself. Empty and listed in `_intentionally_empty` → no AWS. `infrastructure-terraform.md` |
| `DB_ENGINE` | `_claude-project/rules/postgres-drizzle.md`, `rules/sqlserver-drizzle.md`, `skills/postgres-neon-drizzle/SKILL.md`, `rules/testing-verification.md` (runtime-read via `jq`); sync's destination mapping for each engine's test harness; `templates/testing/vitest.config.ts` (read at test time) | Which engine the project runs on, and the single gate deciding which engine-specific guidance applies. Five exact, case-sensitive values: `PostgreSQL`, `SQLServer`, `Other` (has a DB, neither of those — the project supplies its own rule under `rules/project/`), `None` (no database at all), and empty (**not yet declared** — re-surfaced every sync; engine rules must not assume an engine). Empty NEVER means "no database"; that is `None`. Gating on the presence of a `drizzle.config.ts` is the bug this key replaces — a config file proves Drizzle, not the dialect. See "Runtime-read placeholders" below |
| `DEPLOY_BACKEND`, `DEPLOY_WORKFLOWS`, `MIGRATE_WORKFLOW`, `MIGRATE_PATHS`, `CODEBUILD_PROJECT_PREFIX`, `CODEBUILD_MIGRATE_PROJECT`, `CODEBUILD_PROMOTE_PREFIX` | `deploy.sh` (runtime-read) | The release path `/deploy` dispatches to, its services, its gated migration phase, and — for a project with a separate Prod — the promote projects `/deploy promote` starts — DevOps reference, `pipeline.md` §2.1 |
| `FORM_LIB_EXEMPT_APPS` | `scripts/check-stack.mjs` (runtime-read) | Front-end apps that deliberately use no form library. An app neither declaring the library nor listed here fails the check until someone answers the question |
| `SHARED_MODULE_DIR` | sync's destination mapping for `templates/testing/*` | The workspace holding the shared module and its test scaffolding, e.g. `apps/shared`. Empty → the testing templates are skipped (`skipped_unconfigured`). The integration harness also needs `DB_ENGINE`: `globalSetup.ts`, `integration-helpers.ts` and `harness.integration.test.ts` land from the PostgreSQL files on `PostgreSQL` and from `testing/sqlserver/` on `SQLServer`; any other engine gets them reported under `DB_ENGINE` instead. `testing.md` §1 |
| `DESIGN_UI_PACKAGE` | sync's destination mapping for `templates/design-system/*`; the `claude-design` engine, `check-design-tokens.mjs` and `check-stack.mjs`, which also expands the manifest's `$DESIGN_UI_PACKAGE` trigger (runtime-read) | The UI package holding the design system, from the repository root, e.g. `packages/ui`. Its config sits at `<DESIGN_UI_PACKAGE>/design-system/design-system.config.mjs`. Empty → the project publishes no design system: the templates are skipped and the engine refuses to run. The UI source the token checker, the design judge and `/design-audit` read is found from it, never listed: this package and every workspace whose `package.json` depends on it by name (`ui-sources.mjs`) |
| `DESIGN_FEED_BARREL` | `templates/design-system/tsconfig.types.json` (substituted); the engine (runtime-read) | The module exporting every component a design may mount, relative to the UI package. Required whenever `DESIGN_UI_PACKAGE` is set |
| `DESIGN_TOKEN_FILES` | the engine and the token checker (runtime-read) | Stylesheets declaring the tokens in light and dark blocks, relative to the UI package. Required whenever `DESIGN_UI_PACKAGE` is set |
| `DESIGN_TYPE_FILE` | the engine and the token checker (runtime-read) | The stylesheet defining the `@utility type-*` roles. Empty → no type roles |
| `DESIGN_STYLES_FILE` | the engine and the token checker (runtime-read) | The UI package's Tailwind entry stylesheet. Empty → none |
| `DESIGN_VENDORED_DIR` | the token checker (runtime-read) | The vendored shadcn `components/ui` folder. Empty → nothing vendored |
| `DESIGN_VENDORED_RESTYLED` | the token checker and the status check (runtime-read) | `"true"` when the vendored atoms are restyled onto the project's roles, so every class rule applies to them. Empty and listed in `_intentionally_empty` → set aside on the human's word: they keep registry defaults, only the arbitrary-spacing rule applies, and the status check counts them as set aside. Missing, or empty and unlisted → undecided: the status check holds them pending, so `/work` shows them and `/deploy` refuses |
| `DESIGN_FIELD_LOOK_CLASSES` | the token checker (runtime-read) | Classes that paint a text field's look; a raw `<input>` or `<textarea>` carrying one fails. Empty → only `rounded-*` is checked |
| `DESIGN_EXEMPT_COMPONENTS` | the token checker (runtime-read) | Headless primitives and `currentColor` glyphs a call site may style. Empty → none |
| `ORG_AUDIT` | `open-pr.sh`, `deploy-org.sh` (runtime-read) | Org repos. `on` → `/deploy` refuses without `infrastructure-access-and-change.md` (exit 32) and an org `/open-pr` refuses a PR linking no issue (exit 15). Off during setup. Empty and listed in `_intentionally_empty` → off |
| `ORG_DEPLOY_APPROVAL` | `deploy-org.sh` (runtime-read) | Org repos. `required` → `/deploy` applies only a PR whose GitHub review decision is `APPROVED` (exit 33). Empty and listed in `_intentionally_empty` → off |
| `REPO_KIND` | `sync-dev-kit.sh` (read at scan and apply); the gitflow scripts through `repo_kind.sh` (runtime-read) | `app` — every kit file syncs, gitflow as documented; `org` — an org repo: skips the application tooling (§9.12), and gitflow follows `org-repo-cheatsheet.md` (§6.6); `combo` — both: every kit file syncs, and each command runs both halves (§6.6). Empty → undecided: behaves as `app`, re-surfaced every sync. Any other value stops the scan with exit 2 |
| `INTEGRATION_COMMIT_OFF`, `INTEGRATION_CI_OFF`, `INTEGRATION_DEPLOY_OFF` | `gates.sh`, `ci.yml`, `deploy.sh` (runtime-read) | One per place the integration tests are enforced, each empty by default, meaning on: `/commit` and `/ship-main` run the coverage check and the tests a change reaches, CI runs the coverage check and fails when integration tests exist and did not run, `/deploy` runs the suite before it bumps unless that exact code has a full-suite pass recorded — on GitHub, or in CodeBuild under `TEST_RUNNER` `aws`. All three set means the project does not require integration tests. A non-empty value turns that one off, and the value is the reason every check that stands down prints. Listed in `_intentionally_empty` → the default is confirmed and the walkthrough stops asking. `testing.md` §3 |
| `TEST_RUNNER` | `settings.sh` for `deploy.sh`, `wait-for-pr-ready.sh` and `ci.yml`'s `vitest` job (runtime-read); sync's destination mapping for `templates/codebuild/buildspec-test.yml` | Where the full suite runs: `github` (the default) on GitHub Actions, or `aws` in the CodeBuild project `<CODEBUILD_PROJECT_PREFIX>test` — CI then runs the unit tests only, and `/deploy` reads and starts that project's builds. Layered: kit default → this value → a developer's `.env` line; CI reads this value only. The test buildspec syncs to `infra/codebuild/` only under `aws`; any other value reports it under `skipped_unconfigured`. Empty → `github`. Any value outside the two fails, naming the key and the file. `pipeline.md` §1.6 |
| `ASSURANCE_LEVEL` | `settings.sh` for `ship-main.sh`, `deploy.sh`, `open-pr.sh` (runtime-read) | `assist` (the default) or `strict`: `/ship-main` docs only, `/deploy` only on a recorded full-suite pass and never running the suite on the deploying machine, `/open-pr` refusing missing or drifted primary-route tests. Project only, no `.env` layer. Empty → `assist`. `pipeline.md` §1.6 |
| `KNIP_GATE` | the `knip` step of `ci.yml`'s `node-checks` job (runtime-read) | `"true"` → CI runs knip with the kit's `knip.config.ts` and fails on any finding. Empty and listed in `_intentionally_empty` → the gate is off. Missing, or empty and unlisted → undecided: the job passes with a warning naming the key. `pipeline.md` §3.9 |

The kit ships a template at `_claude-project/sync-substitutions.json` with empty values and inline docs of every placeholder kit templates currently reference. Consumer projects bootstrap automatically: `load_substitutions` in `sync-dev-kit.sh` copies the kit template to `.claude/sync-substitutions.json` on first run if absent. Population is then walked through interactively — see §9.8.

**Sync flow** — `sync-dev-kit.sh` uses the substitutions in two places:

1. **During scan**: the `kit_sha` for each file is computed AFTER substituting placeholders with project values. So a kit template with `{{ORG}}` matches a project file with `acme` and reports `clean`, not `conflict`. Three states per key, with deliberately distinct behavior:
   - **Key present, non-empty value** → normal substitution, `{{KEY}}` → value.
   - **Key present, empty string value** → substitution still happens, `{{KEY}}` → empty. This is the explicit opt-out for features that gate on a placeholder being unset (e.g. `GITFLOW_*` for gitflow project integration). The conf file lands with `FOO=""` and runtime treats as off.
   - **Key absent from the file** → no substitution, `{{KEY}}` marker survives in the content. Surfaces as a real diff on every scan until the consumer addresses it. Used as a "you haven't decided yet" signal — distinct from empty (informed off).

2. **During apply** (`--apply-file`): substituted content is written to the project. The project file on disk contains real values, never placeholders. Lockfile baseline SHA tracks the substituted content.

**Keys starting with `_`** in the JSON are reserved for metadata/comments (e.g., `_comment`, `_placeholders_referenced_by_kit`) and are ignored by the substitution engine. Use them to document what each placeholder means without affecting replacement.

**Runtime-read placeholders** — recognized variant of the pattern:

Most placeholders follow the canonical model: kit content has `{{KEY}}` markers, sync substitutes at apply time, the substituted value is baked into the consumer file. Changing the value requires another `/sync-dev-kit` pass to re-apply.

Some placeholders are read at runtime instead. Scripts in the kit query `.claude/sync-substitutions.json` directly via `jq` at execution time:

```bash
GEMINI_NOT_INSTALLED=$(jq -r '.GEMINI_NOT_INSTALLED // ""' .claude/sync-substitutions.json)
```

Properties:

- No `{{KEY}}` marker appears in any kit template — step 2 of the "adding a placeholder" procedure below is skipped.
- Changing the value in the JSON takes effect on the very next script invocation; no re-sync needed.
- The walkthrough still surfaces empty keys per §9.8, so first-time setup behaves identically to canonical placeholders.
- The catalog entry in `_placeholders_referenced_by_kit` MUST explicitly note "runtime-read" so future kit maintainers don't expect a `{{KEY}}` marker to exist somewhere.

When to use each model:

| Use canonical (`{{KEY}}`) | Use runtime-read |
|---|---|
| Value is consumed by static config files (YAML, conf, dotenv) | Value gates dynamic script behavior |
| Value rarely changes — re-sync friction is acceptable | Value may toggle without other kit changes (e.g. installing a GitHub App on a repo) |
| Multiple files need the same value substituted into them | Single decision read from one place at runtime |

**Adding a new placeholder** (kit-side work):
1. Pick a key name matching `{{[A-Z_]+}}` convention.
2. Use `{{KEY}}` in the template wherever the project-specific value belongs. **Skip if runtime-read** — the value will be read from `.claude/sync-substitutions.json` at execution time instead.
3. Add a documentation entry to `_claude-project/sync-substitutions.json`'s `_placeholders_referenced_by_kit` block. Required content: human-readable description, where the value gets consumed, **and** a discovery command if the value is programmatically obtainable (e.g. `gh api graphql ...` for the gitflow project IDs). Discovery commands let the §9.8 walkthrough fetch values rather than asking the user to paste them. For runtime-read placeholders, explicitly note "runtime-read" in the description.
4. Add the key to the top-level body of `_claude-project/sync-substitutions.json` with an empty string value. (Empty signals "feature disabled / not yet populated"; the §9.8 walkthrough surfaces it for the consumer.)
5. Commit kit.
6. In every consumer project, the next `/sync-dev-kit` merges the new key into `.claude/sync-substitutions.json` carrying its empty default, and the §9.8 walkthrough surfaces it for population on that same run. The merge (`load_substitutions`) is what delivers the key. Exactly two things in that file are the consumer's — the VALUES of non-`_` keys, and `_intentionally_empty` (data, not prose). Everything else is the kit's and is overwritten from the template on every sync, including every comment block (`_comment`, `_placeholders_referenced_by_kit`, `_documented_behavior`, `_intentionally_empty_doc`) — they document kit-owned settings, so letting them drift per-project just leaves stale copies that mislead the next reader. Project-specific prose does not belong in them. The new key lands empty and absent from `_intentionally_empty`, which is the "deferred decision" state the walkthrough re-surfaces every sync until it's populated or explicitly disabled.

   The merge exists because this file is in the sync `SKIP_LIST` — every project's values differ, so the kit's empty template would conflict forever after first sync. It is therefore never applied as a file, and `load_substitutions`'s bootstrap only fires on a project that lacks it entirely. Merging per-key is the only path by which a key added AFTER a project bootstrapped reaches that project. This matters most for runtime-read keys: canonical `{{KEY}}` placeholders would at least leave an unsubstituted marker in the synced file as a standing diff, but runtime-read keys have no marker anywhere, so a missing one fails silently — the rule that reads it ships, its config surface does not.

### 9.8. Substitutions setup walkthrough

The kit ships templates with `{{KEY}}` placeholders and the consumer ships `.claude/sync-substitutions.json` with values for those keys. Section 9.7 covers the mechanism. This section covers the FIRST-RUN UX — how `/sync-dev-kit` walks a new consumer project (or an existing one with newly-empty keys) through populating values.

**When the walkthrough fires**

After the go-ahead, `--apply-substitutions` runs `load_substitutions`, which copies the kit template to `.claude/sync-substitutions.json` if absent and merges in the kit's new keys. The scan before it does neither: it reads the template in place of a missing file, holds the merge in memory, and reports both (`substitutions_bootstrap`, `substitutions_new_keys`). `/sync-dev-kit` then reads the consumer file, identifies every key whose value is empty string, cross-references each against `_placeholders_referenced_by_kit`, and walks the user through them one at a time. Empty-key walkthrough happens BEFORE the per-file diff loop — populating subs first means kit_shas computed during the diff loop reflect the just-populated values, eliminating false-positive diffs on files that gate on the new keys.

**Per-key flow**

For each empty key:

1. **Show the description** from `_placeholders_referenced_by_kit`.
2. **Branch on discoverability:**
   - If the description includes a `gh api graphql ...` command (or other shell-runnable discovery): offer to run it. On accept, run the command, parse the JSON output, present the candidate value(s), and ask the user to confirm. Common case: project IDs, field IDs, status option IDs — all queryable via `gh api graphql`.
   - If the value is not programmatically discoverable (org login, repo slug, custom string): ask the user directly. Show what the value should look like (example from the description).
3. **Three resolutions** the user can pick:
   - **Populate** — write the real value to the JSON.
   - **Disable** — explicitly leave empty. Confirms feature-off intent. Suppresses re-prompt on subsequent syncs (until the user manually clears the value or a new key gets added).
   - **Defer** — skip for now. Re-prompts on next sync. Useful when the user needs to go set something up externally first (create the GitHub App, configure the project board, etc.).

**Distinguishing intentional empty from unset empty**

Both intentional-disable and not-yet-populated states sit as `""` in the JSON, so the bare value isn't enough to tell them apart. The walkthrough records intent in a sidecar block at the top of the JSON:

```json
{
  "_intentionally_empty": ["GITFLOW_PROJECT_ID", "GITFLOW_STATUS_FIELD_ID", "GITFLOW_STATUS_IN_PROGRESS_ID", "GITFLOW_STATUS_STAGED_ID", "GITFLOW_STATUS_DEPLOYED_ID"],
  "_comment": "...",
  "GITFLOW_PROJECT_ID": "",
  "GITFLOW_STATUS_FIELD_ID": "",
  "GITFLOW_STATUS_IN_PROGRESS_ID": "",
  "GITFLOW_STATUS_STAGED_ID": "",
  "GITFLOW_STATUS_DEPLOYED_ID": ""
}
```

Keys listed in `_intentionally_empty` are skipped by the walkthrough (the user has already decided). Keys with empty values NOT in that list are surfaced for decision. The substitution engine ignores `_`-prefixed keys (per §9.7), so this metadata doesn't affect substitution behavior.

**On every subsequent sync**

The walkthrough re-runs against the current state of the consumer file:
- Newly-added kit keys are merged into the consumer file with empty values by the scan's additive key merge (`load_substitutions` in `sync-dev-kit.sh`); the walkthrough surfaces them.
- Keys the kit no longer ships are never removed — the merge only adds. Delete a retired key from the consumer file by hand.
- Keys the user previously populated stay populated; not surfaced.
- Keys in `_intentionally_empty` stay skipped.
- Keys that were "deferred" last time (still empty, not in `_intentionally_empty`) get re-surfaced.

This preserves the missing-vs-empty-vs-populated invariants from §9.7 while adding intentional-empty as a fourth state stored only in metadata.

**Where the walkthrough lives**

The orchestration is in the sync procedure (`_claude-maintainer/sync/procedure.md`), Step 1.5. Claude reads the substitutions file, the `_placeholders_referenced_by_kit` block, and the `_intentionally_empty` list, then drives the per-key flow with the user. Discovery commands are invoked via `Bash`. Updates are written by re-serializing the JSON via `jq`.

### 9.9. Template-mode seeds, ack and decline

**A mode is chosen in this order, stopping at the first that fits:** `owned`, with placeholders for values that differ; `merge`, for text a project adds beside the kit's; `owned` with a project extension file it imports, for project logic; and `template` last. A `template` file is a seed — the project's own content from the start — and it receives no kit change after it lands.

**The test scaffolding is `owned`, with one seed.** Every file in `templates/testing/` is the kit's except `project.ts`, which lands at `<SHARED_MODULE_DIR>/test/project.ts` and holds what differs between projects: the timezone, the schema, extra databases and their migrate configs (PostgreSQL), the development database's setup doc and migration chains (SQL Server), extra vitest projects and include globs, extra `.env` keys, an after-migrate hook, and the test user's roles. `define.ts` is the contract. A project's own helpers live in files of their own beside it. A dual-database project declares its second database in `project.ts`; the kit's `globalSetup.ts` migrates it and `integration-helpers.ts`'s `dbTestOn` gives it a test function — so every harness fix still reaches every project.

**The other seed is `biome.json`**: one `extends` of the kit-owned `biome.base.json`, which carries every rule, plus the project's own additions. Biome reads it as strict JSON, so it cannot carry merge-region markers.

**A seed is offered once.** A project that never had it sees `new-kit`. Once it has the file — untouched, adapted or deleted — a kit change reports `template-kept`, a silent skip; a declined seed stays `declined` whatever the kit later does to it.

**Ack — `sync-dev-kit.sh --ack-file <kit-path>` — advances the lockfile baseline to the kit's current content without writing the project file. The test is whether the kit's current content has been INCORPORATED.** An ack asserts "this kit version has been seen." Acking *instead of* applying makes that false and hides a real enforced update. Acking an `owned` file *after* hand-merging the kit's change into a registered patch is the legitimate case: the kit's change is in the file, the register sanctions what still differs, and the file reports `patched` with `kit_changed: false` until the kit moves again. The script does not enforce the distinction; the `/sync-dev-kit` walkthrough does, where the user can see which situation they are in.

**A project takes every kit file and every `.gitignore` line, used there or not** — declining is for a file that would actively break something in that project, never for one it simply has no use for, because every declined file makes its later syncs differ from every other project's. **A file the project does not want at all is `--decline-file`.** A consumer that has no copy sees `new-kit`, and "skip" is not an answer — a skipped `new-kit` leaves no lockfile entry, so it is offered again on every sync forever. Declining records the kit's current content as a refusal without creating the file, and the entry reports `declined` (silent). Ack is the wrong tool here and the script refuses it in both directions: ack on a file you do not have would report `project-deleted` next scan, and decline on a file you DO have is rejected with a pointer to ack. A refusal of an `owned` or `merge` file is per kit VERSION — change the file in the kit and it is offered again; a refused seed stays refused — and `--apply-file` undoes it by overwriting the entry.

**TS LSP diagnostics on kit-side files**: the kit repo has no npm deps (see kit-repo-github-config §1), so any LSP scoped to the kit will flag `Cannot find module 'vitest'` / `Cannot find name 'process'` on the template `.ts` files. Expected — they aren't meant to compile in the kit, only in the consumer where the deps exist.

### 9.10. Merge regions and the patch register

**A `merge` file is kit-owned except inside named project regions.** The markers use the file's own comment syntax — `<!-- project:begin <name> -->` … `<!-- project:end <name> -->` in Markdown, `# project:begin <name>` … `# project:end <name>` in YAML and `.gitattributes`. Names are `[A-Za-z0-9_-]+`, unique per file, never nested. `mode_for_kit_path` declares which files are `merge`: `templates/ui-inventory.md`, `templates/dependency-policy.md`, `templates/.gitattributes`, `_github-project/workflows/ci.yml` (the `project` job's `project-steps` region) and `_gemini-project/styleguide.md` (the `project-rules` region).

**What sync writes:** the substituted kit file, with each region's body replaced by the project's body for the same name. A region the project does not have yet takes the kit's body as its seed. A project region the kit does not have is `merge-invalid` — writing would lose it. When the kit renames or drops a region, the project's own sync carries it: `--apply-file <kit_path> --carry-region <from>=<into>` writes the body of the project's region `<from>` into the kit's region `<into>`, after any body the project already holds there and in place of the seed when it holds none. A carry names a region the project has and the kit lacks, and one the kit has; anything else refuses.

**How the scan tells a region edit from an outside edit.** The lockfile records two hashes for a `merge` file: `sha`, of what was written, and `skeleton`, of that file with every region body removed. A project skeleton that matches neither the recorded skeleton nor the kit's current one means kit-owned text was edited in the project → `patched` or `unsanctioned`. Otherwise the scan compares the composed result with the project file: equal is `clean` (or `clean-converged` after a region edit), different is `kit-only`, which is always safe to apply. A file with no recorded skeleton yet (first merge-aware sync) reports `clean-first`, `kit-only` when only region seeds differ, or `conflict-first`.

**A workflow's action pins are the project's above the kit's.** Every file under `_github-project/workflows/`, `owned` or `merge`, is written with each `uses: <action>@<sha>  # vX.Y.Z` taken at whichever version is newer, the kit's or the project's, read from the `# vX.Y.Z` comment. A project may raise its pins, and sync never reverts them; a project behind the kit is brought up to the kit's pin, as `kit-only`. Every other line is the kit's. The skeleton leaves the action refs out, so a raised pin is never a project edit; the lockfile marks that skeleton `skeletonPins`, and one recorded without it is read as no skeleton at all. A pin with no version comment takes the kit's.

**First sync of an existing project file without markers is `merge-unmarked`**, and `--apply-file` refuses it. Someone moves the project's content into the kit's regions by hand, then the next scan proceeds normally.

**The patch register.** `.claude/.kit-patches.json` is the project's record of sanctioned edits to kit-owned text:

```json
{"patches":[{"path":".claude/hooks/example.sh","kitIssue":"owner/repo#12","projectIssue":"#34","reason":"…"}]}
```

`path` is the destination path, the lockfile's key. `block-kit-edit.sh` allows an edit to a listed file once both issues are filled in. Its deny message for an owned file carries the script Claude puts to the human — the reason, whether it blocks the work, and the three steps of a temporary patch — so the register is reached only through the human's yes. On a `merge` file the hook allows an edit that changes only region bodies, comparing the file before and after with every region body removed; that check needs `python3`. Sync reads the register and never writes it, except `--remove-patch <dest>`, which drops one entry and prints it. A listed file that differs from the kit is `patched`, and the scan attaches the issues' states (via `gh issue view`; `unknown` when `gh` cannot answer) and a recommendation: `keep` (kit unchanged, issue open), `merge-kit-keep-patch` (kit changed, issue open), `take-kit` (kit changed, issue closed — apply, remove the entry, close the project issue) or `kit-issue-closed-file-unchanged`. An entry whose file no longer differs, or is not kit-owned, is listed under `stale_patches`.

### 9.11. The kit's pre-ship gate

**The kit ships nothing a consumer's gates would reject.** The kit has no CI, so its `.claude/project-gate.sh` — kit-only, run by the gitflow gates on `/commit` and `/ship-main` — meets the change the way each consumer will after syncing it:

- syntax: `node --check`, `bash -n` and `jq empty` on each changed file of those kinds;
- semgrep `--config auto` on the changed code files, as consumer CI runs it;
- the suites beside each changed file — `foo.mjs` → `foo.test.mjs` / `foo.test.sh`, `foo.sh` → `foo.test.sh`, a template script → `tests/templates/<name>.test.sh`, the stack manifest → the check-stack suite; a `.claude/` copy runs its `_claude-project/` source's suites;
- `.claude/kit-gate/replay.mjs`: each changed project-facing check — the token check, the comparison tool, the UI status check, the knip config, check-stack, workspace tiers — runs in its committed and its working-tree version against every consumer beside the kit, and a finding only the new version reports fails the gate.

**A change whose new findings in consumers are expected and theirs to fix on sync skips the replay on the maintainer's word:** `SKIP_KIT_REPLAY=1`. The other steps still run.

**A change that breaks projects on purpose ships the migration that fixes them.** The migration's `gate-accepts.txt` lists those findings as literal fragments, one per line; while the migration is among the changed files, a finding holding one is reported as resolved by it rather than failing the gate.

### 9.12. Repo kind — what an org repo receives

**An org repo (`REPO_KIND` = `org`) receives the kit minus its application tooling.**
It holds an organization's Terraform and its cross-project docs: no application code,
database, UI, dev server or `package.json`. `is_app_only()` in `sync-dev-kit.sh` names the files
it skips — the kit's own template-only set (`dev-kit-workflow.md`'s manifest) less
`cli-utilities.md` and the analysis skill with its report generator, which infrastructure
work uses, and `/deploy`, which applies and merges there — plus the
Biome seed. The kit's own `.claude/` is the proof that the core works without them.

- `dest_for_kit_path` maps an app-only file to no destination, and `dest_key_for_kit_path`
  names `REPO_KIND` as the reason. The scan counts them (`skipped_by_repo_kind`) instead of
  listing each under `skipped_unconfigured`.
- A repo switched to `org` that already has an app-only file sees it as `removed-kit`, and
  `--apply-file <dest_path>` deletes it. `--apply-file <kit_path>` on an app-only file is
  refused with exit 4.
- `ci.yml` and the commit gate already detect what a repo holds, so an org repo runs
  semgrep and the Terraform checks and skips the Node and Python jobs without any setting.

**A new kit item gets an org-repo decision alongside its dogfood decision** (`dev-kit-workflow.md`):
an item that only makes sense with application code is added to `is_app_only()` in the same
change.

### 9.13. Watching the pins

**The kit has no `package.json`, so no dependency pass ever sees the versions in
`stack-manifest.json`.** Each version there is a minimum, so a consumer's dependency
pass that raises a pinned package passes its stack check, noted as ahead of the kit — but
the kit's instructions stay written for the old version until the pin moves, and an
advisory against a pin reaches the kit only if someone notices it in a consumer. The kit repo's own `stack-watch` workflow
(`.github/workflows/stack-watch.yml`, running `.github/scripts/stack-watch.sh`) closes that gap.

| Run | When | Files |
|---|---|---|
| `pins` | the 26th of each month | one `stack-review` issue: every pin behind latest, with the release count in between |
| `advisories` | every Monday | one `stack-advisory` issue: every pinned version a published advisory affects — from the GitHub Advisory Database and from each package's own repository advisories, which some projects publish without reaching the database |

Each keeps one open issue per label and rewrites it on the next run. Neither decides
anything: the issue is the cue to run `/review-stack`, which reads it, recommends, and,
once you approve, moves the pins. The review's report names the issue, and the commit that
lands the review cites it by number. An advisory with no fix upstream stays in the issue until the review
decides it does not reach how we use the package and records it under that package's
`advisoriesReviewed` in `stack-manifest.json`, with why; the watch names a recorded
advisory in its log and files nothing for it.

**The workflows' action pins move at every release.** `/shipkit` runs
`.claude/scripts/bump-action-pins.sh`, which writes each action the kit's workflows use —
`_github-project/workflows/` and the kit's own `.github/workflows/` — at the newest
release in its major that is at least seven days old, as its exact commit SHA. A newer
major is named, not taken: `/shipkit` reads its release notes and takes it with
`--major <action>` when nothing the kit's workflows use has changed. The kit's pin is the
floor every project's sync brings it up to (§9.10).

Run either by hand from the Actions tab (`workflow_dispatch`), or locally with
`--dry-run` to print the issue instead of filing it:

```bash
bash .github/scripts/stack-watch.sh advisories --dry-run
bash .github/scripts/stack-watch.sh pins --dry-run
```

**The workflow's own token cannot write the organization's project board.** A new issue
lands on the board through the board's auto-add, unless the repository secret
`STACK_WATCH_PROJECT_TOKEN` holds a token with `project` scope — then the script adds it
directly, and a failed add fails the run.

### 9.14. Releasing the kit — `/shipkit`

**Everything reaches the kit's `main` through `/shipkit`, and every merge to `main` is a release.** A project's `/sync-dev-kit` takes the kit's latest `main`, so nothing may land there that is not ready to sync. The pre-ship gate refuses on `main` (`release_path_check`), which keeps `/ship-main` off the kit.

One run, in the kit, when the maintainer types it:

1. `.claude/scripts/shipkit.sh --plan`, read-only: the version, the base the release is measured from (the last release tag, or `origin/main` before the first), the migrations it adds with each one's `Kind`, the title, any new migration with no Estimate — which stops the release — and every added line naming a project that syncs this kit on this machine, which is reviewed before anything is committed, because the kit is public.
2. Claude writes the release notes: what changed, for a project's syncer, and a Migrations section with each migration's Kind, its `Your time` and what it touches.
3. `/commit`, `/open-pr` with the title and the notes as the body, Gemini's review, and `/merge` — each by its own procedure, the pre-ship gate included. Claude waits for the review and triages it alone, by `/triage`'s mechanics: every fix-or-skip call is its own, and only a finding that is the maintainer's decision — one that changes what projects experience beyond a defect fix, reverses a recorded decision, or rests on an unrecorded preference — is put to them. The fixes land in one `/commit --no-review`.
4. `shipkit.sh --release` on `main`: `VERSION`, the commit `🚀 release: <version>`, the push, the tag and the GitHub release.

**Versions are UTC dates** — `2026.10.23`, and `2026.10.23.2` for a second release that day. **The title states the migration impact:** `2026.10.25 — 2 migrations, 1 asks for decisions`, or `— no migrations`. The GitHub releases are the kit's one record of what changed.

### 9.15. Releasing the Design Packs — `/shippack`

**The Design Packs repository is its own public repository, released from the kit session by `/shippack`.** `/shipkit` never publishes it; its plan reports `unshipped_pack` when the packs checkout beside the kit holds work no pack release has.

One run, in the kit, when the maintainer types it with the project the pieces were cut from:

1. `.claude/scripts/shippack.sh --plan`, read-only: the packs checkout (the folder beside the kit named as `PACKS_REPOSITORY` is, or `--packs`), the version, the files changed since the last release, the coverage of the reference pages, and `private_hits` — every line that names a project beside the kit that syncs it, or carries an email that is not an example one, a cloud resource name, an access key or an address. Claude reads each and takes out what is real.
2. `shippack.sh --prove --source <project>`: `design-pack.mjs prove-all`, which proves a piece once. Each proof is recorded in `pieces/proved.json` with the piece's fingerprint (`pieceFingerprint`): every file in its folder, and every file of each piece it depends on, directly or through another. Only a piece whose fingerprint has moved — it changed, or one it is built on did — is proved again (`provedState`); `--all` proves every piece.
3. `shippack.sh --release --version <v>` on `main`: refuses while any piece has no recorded proof of what it is now (`prove-all --check`), then the commit `📦 release: <version>`, the push, and the tag.

**Versions are UTC dates**, as the kit's are. `git describe` on the packs checkout gives the version an install writes into each file's pointer, so the first release is what lets `compare` show a project what a pack has changed since.

## 10. Environment variables

**None are required.** Documentation and research run on the built-in `WebSearch`
and `WebFetch` tools, which need no key or account.

One optional key, set once per dev in shell rc (`.bashrc` / `.zshrc`):

```bash
export EXA_API_KEY="..."
```

It enables the `research` skill's tier 3 — non-English and primary sources, and
conceptual research. Absent, those degrade to tier 1/2 and nothing else changes.

Cloud sessions: set it in the cloud environment's env-var editor. Per-dev, not committed anywhere.



Maintainer's local: `includeGitInstructions: false` in `~/.claude/settings.json` strips Claude's native git instructions from the system prompt, reducing fallback to raw git. User-level only; doesn't load in cloud. Not a required setting — hook backstop catches anything this doesn't.

---

## 11. Templates and integrations

Workflow templates live at `_github-project/workflows/` and land in a consumer's `.github/workflows/`; edit the kit files, never a doc's snippet of them. How a project uses the CI, deploy, dependency and Gemini templates is DevOps reference, `pipeline.md` Parts 2–3; test scaffolding and `/e2e` are `testing.md`. What stays here is the machinery behind the rest.

### 11.1. Issue → branch → PR linking

Issue↔branch↔PR linking is first-class in the gitflow subsystem. Two commands drive it:

- **`/work <issue#>`** — links the issue to the current branch and cuts NO branch. An issue number says what the work is about, never which pipeline it belongs in: an issue can be a docs or infra change belonging straight on `main`, and in a repo with no CI and no deploy the PR round-trip buys nothing. Cutting a branch here would make `/ship-main` unreachable for the whole session. The link graph lives in git config (`branch.<name>.gitflow-issues`), so on `main` it simply parks under `branch.main.gitflow-issues`; `/commit` and `/checkpoint` carry it, and its code-complete marks, onto the branch they create (`migrate_branch_linked_issues`) and clear the source, while `/ship-main` consumes the complete ones as a `Closes #N` line. Issue numbers are NOT in any branch name — a branch may close several issues, so embedding one misleads. Moves the linked issue to `In Progress` on the configured project. Assigns to the current `gh`-authenticated user. Dumps issue body + comments to stdout so Claude reads them in-turn and responds with understanding + questions BEFORE any code is written.

Board transition + assignment are **fail-loud when configured** — see the failure-semantics table in the gitflow-project-integration subsection below. `GITFLOW_PROJECT_ID` empty = feature off, silent skip. Any other broken state (missing scope, wrong option ID, an issue that cannot be added to the project) = script exits non-zero with the underlying cause. An issue not yet on the project is added to it, with a warning that it was filed without `file-issue.sh`.

**Storage**: `git config --local branch.<name>.gitflow-issues = "23 25 26"` — git wipes on branch delete, no stray metadata files. Code-complete marks sit beside it in `branch.<name>.gitflow-complete = "23 25"`, and the issues whose Staged comment has been posted in `branch.<name>.gitflow-noted`.

**Code complete** means finished and waiting for deployment. `/commit` and `/ship-main` ask, for each linked issue not yet marked, whether it is code complete (`--complete "<N,N>"`); each yes is marked on the branch and moved to Staged once the push lands. `--complete` naming an issue not linked on the branch exits 2 before anything happens. `/checkpoint` asks nothing — it is partway by definition — and leaves links and marks where they are. `/ship-main` names only the complete issues in its `Closes` line, moves them to Staged and unlinks exactly those after the push; incomplete ones stay parked on `main`. `/open-pr` is a gate: every linked issue must be complete or named part of the PR. An unmarked one is asked first ("Does this PR finish #42, or is it part of #42?"); finishing passes `--complete`, part passes `--part`, which writes `Part of #N` instead of `Closes #N` and leaves the issue's board status alone; an issue in neither makes `open-pr.sh` exit 12 before pushing, and one in both exits 2.

**Every issue reaching Staged gets one comment for its author** — what was built, what they will see, and where it differs from what they asked (`skills/gitflow/references/staged-comment.md`). Claude writes it as `<notes_dir>/<N>.md` and passes `--notes <notes_dir>`; `commit.sh`, `open-pr.sh` and `ship-main.sh` refuse (exit 2, before committing or pushing) when an issue about to be staged has none, and post it once the board has moved. The comment is posted once per issue: `/open-pr` re-staging an issue `/commit` already staged posts nothing.

**PR body injection**: `/open-pr` reads the git-config list and prepends `Closes #23, #25, #26` to the PR body. gitflow always writes the closing keyword — it is the history, and it is how `/deploy` finds what shipped — and never closes an issue itself. Whether one closes is GitHub configuration: the repository's "Auto-close issues with merged linked pull requests" setting and the board's "Auto-close issue" workflow. `github-project-board-setup.md` §3 has both settings and the three ways of working they combine into.

**PR titles do NOT include issue #s** — same rationale as branch names. A multi-issue PR with one number in the title misrepresents itself. Linkage lives in the body's `Closes #N` line, which is sufficient. Rule codified in `.claude/commands/open-pr.md` Step 3.

**Board lifecycle (four states):**

| State | Trigger | Mechanism |
|-------|---------|-----------|
| Todo | Board default — no gitflow command fires this | — |
| In Progress | `/work <N[,N…]>` | `move_issue_to_in_progress` in `issue_helpers.sh` |
| Staged | `/commit` or `/ship-main`, for each issue answered code complete; `/open-pr`, for every linked issue it finishes (not a `--part` one) | `move_issue_to_staged` after the push lands / after successful PR create |
| Deploy status (`Done`, `Deployed`, …) | `/deploy` (after tag push — shipped to production) | `move_issue_to_deployed`, sourced from `git log "$LAST_TAG..HEAD"` parsed for `Closes`/`Fixes`/`Resolves #N` |

`/merge` intentionally does NOT transition. "Staged" spans everything from code complete through PR, CI, review and merge; the deploy status is reserved for the deploy boundary. If a consumer's flow decouples merge from deploy (long-lived release branches, multi-stage rollouts), the conventions still hold — the deploy status lands when `/deploy` fires, not before.

**Config surface** — `.claude/gitflow-project.conf` (substituted from `sync-substitutions.json` at sync time):

- `GITFLOW_PROJECT_ID` — GraphQL node ID of the project. Empty = feature off (silent skip everywhere).
- `GITFLOW_STATUS_FIELD_ID` — Status single-select field ID on that project.
- `GITFLOW_STATUS_IN_PROGRESS_ID` — option ID for In Progress.
- `GITFLOW_STATUS_STAGED_ID` — option ID for Staged.
- `GITFLOW_STATUS_DEPLOYED_ID` — option ID for the deploy status, whatever the column is named.

With `GITFLOW_PROJECT_ID` set, all four are required.

**Failure semantics (Zero Tolerance — fail-loud-when-configured):**

| Condition | Behavior |
|-----------|----------|
| `GITFLOW_PROJECT_ID` empty | Silent skip — feature disabled, kit default |
| `GITFLOW_PROJECT_ID` set + `GITFLOW_STATUS_FIELD_ID` empty | ERROR + return 1 (config gap) |
| `GITFLOW_PROJECT_ID` set + a specific status option ID empty | ERROR + return 1 — populate the key; every status is required once a board is configured |
| Issue not on the configured project | Added by `add_issue_to_project`, then a WARNING that it was filed without `file-issue.sh`; the status is set as normal. A failed add → ERROR + return 1 (wrong PROJECT_ID, or missing scope) |
| GraphQL mutation fails | ERROR + return 1 — almost always missing `project` scope on gh auth (`gh auth refresh -s project`) |

Caller scripts run under `set -e`; a non-zero return from any helper propagates to script exit. All transitions are idempotent — retry after fixing the cause.

A board failure after the push has landed exits 11, so the caller can tell "nothing happened" from "the git side is done": `commit.sh` (commit and push landed; `/open-pr` sets every linked issue to Staged again), `ship-main.sh` (commit live; the next `/deploy` still moves the named issues), `open-pr.sh` (PR open; set the status on the board once the cause is fixed). A Staged comment that fails to post after the board has moved exits 13, and the script prints the exact `gh issue comment` that posts it.

**How to populate the IDs** (bash, with `gh` authenticated and `project` scope):

```bash
# 1. Find the project node ID
gh api graphql -f query='{ organization(login:"<ORG>") { projectsV2(first:10) { nodes { id title } } } }'
# (or user(login:"<USER>") for user-owned projects)

# 2. With the project ID, fetch the Status field + all option IDs in one call
gh api graphql -f query='{ node(id:"<PROJECT_ID>") { ... on ProjectV2 { fields(first:20) { nodes { ... on ProjectV2SingleSelectField { id name options { id name } } } } } } }'
# Copy: Status field's id → GITFLOW_STATUS_FIELD_ID
#       "In Progress" option's id → GITFLOW_STATUS_IN_PROGRESS_ID
#       "Staged" option's id → GITFLOW_STATUS_STAGED_ID
#       the deploy column's option id → GITFLOW_STATUS_DEPLOYED_ID
```

Then populate the five `GITFLOW_*` keys in `.claude/sync-substitutions.json` (via the `/sync-dev-kit` walkthrough, which offers to run the discovery commands above and parse the output for you). Re-run sync to substitute into `gitflow-project.conf` on disk.

Kit ships a placeholder template at `_claude-project/gitflow-project.conf` with empty values. Each consumer project fills in their own IDs once (committed to the repo). There is no per-transition opt-out: a board gitflow drives has all four statuses. A project with no board leaves all five keys empty and lists them in `_intentionally_empty`.

### 11.2. Dev server protocol (`rules/dev-server.md` + `hooks/dev-server-guard.sh`)

**What this is.** A behavioral rule + a PreToolUse Bash hook that together govern how Claude interacts with dev servers. Lives in kit-synced `rules/dev-server.md` and `hooks/dev-server-guard.sh`. The rule file is the source of truth; the hook enforces the single rule that matters most at tool-call time.

**Why it exists.** A blunt `NEVER RUN THE DEV SERVER WITHOUT EXPLICIT PERMISSION` block on `npm run dev` / `npm start` / `pkill` makes every legitimate E2E run a permission round-trip. The rule instead targets the specific failure modes it must prevent — Claude stacking duplicate servers (`:3001` → `:3002` → `:3003`), killing ports to "take" them from the user, starting alternate ports when the primary is in use, or starting servers for trivial reasons:

- Rule 1 (always check first) + rule 2 (use the occupied port, don't alternate-port) handle the stacking-ports failure.
- Rule 4 (never kill processes you didn't start) handles the cardinal sin — killing the user's live testing server.
- Rule 5 (leave servers running after use) handles the churn of tear-down-then-restart cycles.
- Rule 3 (if the port is free, start with announcement) + the hook's anti-kill guard govern starting and killing servers without a blanket block on `npm run dev`.

**The hook.** `dev-server-guard.sh` is now a focused anti-kill guard — it blocks `pkill`, `fuser -k`, `lsof … | xargs kill`, and similar patterns targeting dev servers. It does NOT block `npm run dev` starts; the behavioral rule governs those.

**Emergency override.** `SKIP_SERVER_GUARD=1 <command>` bypasses the kill-block for cases where the user has explicitly authorized killing a specific process. Use sparingly and only when authorized.

**Ships via:** `/sync-dev-kit` copies `_claude-project/rules/dev-server.md` → `<consumer>/.claude/rules/dev-server.md` and `_claude-project/hooks/dev-server-guard.sh` → `<consumer>/.claude/hooks/dev-server-guard.sh`. Hook must remain executable (`chmod +x`). Hook registration in `.claude/settings.json` is per-project — the `PreToolUse` block must reference `$CLAUDE_PROJECT_DIR/.claude/hooks/dev-server-guard.sh`; adopting projects must include that entry.

**Project-level override.** If a project still carries a `## Development Server Protocol` block in `.claude/rules/project/projectrules.md`, delete it — the kit-synced rule supersedes it.

---

### 11.3. UI inventory rule (synced as `merge` mode)

**What it is.** A per-project rule at `.claude/rules/project/ui-inventory.md`, path-targeted to `{**/*.tsx,**/*.jsx}` so it auto-loads on every UI edit. It enumerates, as content rather than as references: every recipe and behaviour rule and what it governs, the components that exist with each one's block type and status, the hooks, and the standing prohibitions. A screen's content in its feature folder is never on it.

**Why it is not just another pointer.** `rules/ui-patterns.md` and `rules/ui-design.md` already auto-load on the same globs, and both tell the reader to go and open a skill. Following a pointer is a separate act, taken at the moment you already feel ready to write — so it is the step that gets skipped, and a screen ships that reinvents a browse recipe and hand-rolls a submit control whose block was one import away. The inventory carries the names themselves, in the forced read, which is what removes "I did not know it existed" as a possibility.

**Why it ships from `templates/`.** `is_skipped` excludes `_claude-project/rules/project/*` from the scan entirely — that tree is the consumer's own, and the kit never compares against it. So a seed placed there would reach nobody. `_claude-project/templates/ui-inventory.md` plus an explicit `dest_for_kit_path` entry is what lets the kit put one file into a directory it otherwise never writes to.

**Mode is `merge`.** Every enumeration — the recipes, the behaviour rules, the components, the hooks, the prohibitions — is a project region; the headings, the instructions and "Keeping this file true" are the kit's. It arrives once as `new-kit`, the project fills its regions, and later kit changes to the text around them arrive as `kit-only` and apply without touching the project's lists (§9.10).

**How it stays true.** Not by a note asking nicely — through the two skills that already gate on human sign-off. The `ui-patterns` skill adds a recipe's or rule's line in the same pass that writes its reference; the `design-system` skill adds a component's line in the same pass that builds it, and `check-ui-status.mjs` fails while the list and the files disagree. An inventory that lags is worse than none, because it is read as complete.

**Kit does not dogfood it** — no UI here, nothing to enumerate. Listed in the dogfood manifest in `.claude/rules/project/dev-kit-workflow.md`.

---

## 12. The dev-server subsystem

Sibling to gitflow (§3). Owns one concern: launching dev servers in the correct directory with a deterministic port.

### 12.1. Why this subsystem exists

The Agents-view workflow makes a naive "cmd-t → `cd` → `npm run dev`" flow unreliable, for two reasons:

1. **iTerm `cmd-t` lands in `~/projects`, not the project.** Agents view spawns the host shell from `~/projects` with no project context, so "Reuse previous session's directory" reuses the wrong directory.
2. **Silent vite port-bump.** When `:3001` is occupied (most projects default to it), vite silently bumps to `:3002`. Browser-testing `localhost:3001` then tests the wrong project's server.

Solving #1 by adjusting iTerm settings is impossible — Agents view doesn't update the host shell's cwd. Solving #2 manually requires the user to know every project's port and check `lsof` before every `npm run dev`. Neither is scalable across multiple projects.

`/dev` is the structural fix: a spawned tab with the correct `cd`, plus an `lsof` pre-check with a `+10` port-step on collision. Which terminal opens that tab is the backend ladder in §12.2.2.

### 12.2. Layout

| Path | Purpose |
|------|---------|
| `_claude-project/skills/dev-server/SKILL.md` | Natural-language routing layer (same shape as gitflow skill). |
| `_claude-project/skills/dev-server/scripts/dev.sh` | Implementation: project-root detection, port probing, and the tab-launch backend ladder (§12.2.2). Supports `--tunnel` flag (§12.3.2). |
| `_claude-project/skills/dev-server/scripts/dev-with-tunnel.mjs` | Implementation for `--tunnel`: spawns `cloudflared tunnel run` + `npm run dev:<app>` in one tab. Hostname read from the developer's cloudflared config, matched on subdomain (default `<app>`). Byte-identical across consumer projects. See §12.3.2. |
| `_claude-project/skills/dev-server/templates/DevServer.json` | iTerm DynamicProfile template. Installed once per dev machine to `~/Library/Application Support/iTerm2/DynamicProfiles/DevServer.json`. Applies to the iTerm backend only. See §12.2.1. |
| `_claude-project/commands/dev.md` | `/dev` slash command spec. |
| `_claude-project/rules/dev-server.md` | The 5 lifecycle rules (check first, use occupied, never kill, leave running). Updated with `/dev` canonical-path declaration. |
| `project-documentation/devserver-cheatsheet.md` | One-page user reference. Companion to `gitflow-cheatsheet.md`. |

### 12.2.1. DevServer iTerm profile (one-time install per dev machine)

`/dev` spawns tabs using a separate iTerm profile called **DevServer** with `Allow Title Setting = true`. Required because:

- Standard iTerm profiles for daily use (CPL, etc.) set `Allow Title Setting = false` to prevent Claude Code's startup OSC-0 width-probe from corrupting Claude's tab title. The width probe is hardcoded in the Claude binary at startup (one OSC 0 sequence inside an alt-screen buffer, no OSC 22 push/pop to restore — verified empirically against `~/.local/bin/claude`).
- With the regular profile's `Allow Title Setting = false`, iTerm auto-derives `session.name` from cwd via shell integration's `OSC 1337 ; CurrentDir` updates. Any AppleScript `set name` call is overridden within ~300ms.
- The DevServer profile flips `Allow Title Setting = true`, which lets `/dev`'s inline `printf '\e]0;TITLE\a'` actually set the title. Since this profile is used ONLY by `/dev`-spawned tabs (which run vite/etc. — no title-probing), there's no collateral damage on Claude or any other tab.

Install:

```bash
mkdir -p "$HOME/Library/Application Support/iTerm2/DynamicProfiles"
cp <project>/.claude/skills/dev-server/templates/DevServer.json \
   "$HOME/Library/Application Support/iTerm2/DynamicProfiles/DevServer.json"
```

iTerm hot-loads DynamicProfiles — no restart needed. `/dev` fails with a clear error if the profile is missing.

### 12.2.2. Where the tab opens (backend ladder)

`stage_app` tries four backends in a fixed order. **The order is load-bearing** — it decides which terminal a user's dev server appears in, and rearranging it silently changes that.

| Order | Condition | Backend | Why here |
|---|---|---|---|
| 1 | `$TMUX` is set | `tmux new-window` in the current session | tmux sets it in every shell it spawns, so when it is present it is proof rather than inference. |
| 2 | a tmux client is attached | `tmux new-window -t <that session>` | Same class of signal as 1 and it belongs at the same rank: an ATTACHED client is a person with their eyes on that session. Prefers the focused client; with several attached and none focused, the first is as good a guess as exists. |
| 3 | otherwise | `osascript` → iTerm2 tab | Reads no environment at all, which is why it survives the Agents-view gap below. |
| 4 | `tmux` on PATH, nobody attached | `tmux new-window -t dev`, session created if absent | Last resort. A detached tmux server says nothing about which window the user is looking at. |
| — | none of the above | refuse, printing the intended command and path | |

**Why 2 exists, and why it is not redundant with 1.** `$TMUX` is a *proxy* for "the user is in tmux", and the proxy leaks. A Claude Code session running inside tmux hands its Bash tool an environment with `$TMUX` stripped, so 1 misses the exact case it was written for; with no iTerm2 installed the run then falls all the way to 4 and the server lands in a detached `dev` session the user never sees. That was the observed failure: a tmux-only Mac user ran `/dev web`, the server started correctly, and it was invisible to them. Order 2 asks tmux which client is attached, which answers the same question without depending on inherited environment.

**Why 4 must stay below 3.** Ranked above `osascript`, any macOS user who happens to have a detached tmux server running would silently stop getting iTerm tabs and start accumulating windows in a session they are not watching.

**There is no `uname` branch.** The platform is never the question: Linux never satisfies 3, and macOS reaches 4 only once iTerm2 has already failed.

A `new-window` failure in 1 or 2 refuses rather than falling through — in both cases we know where the user is sitting, so another terminal would put the server where they are not looking.

**Every `new-window` passes `-d`.** tmux otherwise makes the new window active, so staging a server yanks the user's view off whatever they were doing. When that thing is the Claude Code session they ran `/dev` from, Claude simply vanishes and there is no affordance telling them how to get back — the observed report was "it opened the server and I lost Claude". `-d` creates the window in the background; the `where:` line already tells the user `Ctrl-b n` reaches it. Staging a server is not a request to be looked at.

The iTerm2 backend's `create tab` does also make its new tab active, and that is deliberately left alone: iTerm draws a labelled tab bar, so the user can see both where they landed and the tab they came from. tmux gives a window number in a status line a non-tmux user does not read, which is why the same behaviour is harmless in one and disorienting in the other.

The tmux window is titled with the same `<app> @ <project-name> (:<port>)` string as the iTerm tab, and `automatic-rename` is pinned off on that window so a long-running dev server cannot relabel it from its own process name. The staged command is followed by `exec $SHELL`, so the window outlives a crashing server and keeps its output on screen — matching the iTerm tab, where `write text` runs the command in a shell that survives it.

### 12.2.3. The Agents-view environment gap

§12.1 names the cwd half of this: Agents view spawns its host shell from `~/projects` with no project context. The same gap drops terminal identity.

An Agents-view session's host is spawned by launchd (`LAUNCHCTL_ENV_REEXEC`, `XPC_SERVICE_NAME` and `INVOCATION_ID` are present in its environment), so it does not inherit the interactive shell's. `TERM_PROGRAM`, `ITERM_SESSION_ID` and `LC_TERMINAL` are therefore absent. `ITERM_PROFILE` and `LC_TERMINAL_VERSION` survive, but only because a fresh login shell re-sources `~/.iterm2_shell_integration.zsh` — they are not evidence of inheritance.

**So terminal identity must never be detected from the environment in this subsystem.** A gate on `TERM_PROGRAM` would make `/dev` refuse in exactly the sessions it was written for. `osascript` works there because it asks iTerm over Apple Events and consults no variable. `$TMUX` is trustworthy in one direction only: tmux sets it directly in the shell the script runs in, so when it is present it is true. **Its absence proves nothing**, which is the trap — Claude Code strips it from the Bash tool's environment even when the session is running inside tmux, so a missing `$TMUX` is not evidence that the user is outside tmux. That is why order 2 asks tmux directly rather than trusting the fall-through.

### 12.3. Invocations

| Input | Effect |
|-------|--------|
| `/dev` | List `dev*` scripts from the resolved project's `package.json`. Await user choice. |
| `/dev <app>` | Stage `npm run dev:<app>` at the project root on the detected port (auto-bumped on collision). |
| `/dev <app1> <app2>` | One iTerm tab per app. |
| `/dev <app> --tunnel` | Stage `npm run dev:tunnel:<app>` — cloudflared + vite in one tab, public at the developer's own ingress hostname for `<subdomain>` (default `<app>`). Mutually exclusive with `--main`. See §12.3.2. |
| `/dev --status` | List listening processes on `:3000-:3099` (pid, port, cwd, cmd). Never kills. |

### 12.3.2. Cloudflare tunnel mode (`--tunnel`)

`/dev <app> --tunnel` swaps the staged script from `dev:<app>` to `dev:tunnel:<app>`. Consumer projects wire that script in `package.json`:

```json
"dev:tunnel:shop":   "node .claude/skills/dev-server/scripts/dev-with-tunnel.mjs shop",
"dev:tunnel:dealer": "node .claude/skills/dev-server/scripts/dev-with-tunnel.mjs dealer"
```

The kit ships `dev-with-tunnel.mjs` at `_claude-project/skills/dev-server/scripts/dev-with-tunnel.mjs`. **Byte-identical across all consumer projects.** **The kit facilitates the tunnel and never configures it.** Each developer runs their own named tunnel on their own Cloudflare account and domain; the script reads the hostname from the cloudflared config `cloudflared tunnel run` uses — the ingress `hostname:` whose first label is the subdomain — and refuses with what to add when none matches or more than one does. The subdomain is the script's optional second argument, defaulting to `<app>`; a project whose app folder has a generic name (`web`) passes its product name there, because the script name must match the folder for `/dev` to find the app's `vite.config.ts` while the hostname must be unique on the developer's machine.

`~/.cloudflared/config.yml` (per-user-machine, not in the repo) carries per-app ingress rules:

```yaml
ingress:
  - hostname: shop.example.com
    service: http://localhost:3001
  - hostname: dealer.example.com
    service: http://localhost:3010
```

`dev-with-tunnel.mjs`:

1. Reads `PORT` from env (set by `dev.sh`'s `lsof` pick) and resolves the hostname from the cloudflared config, exiting before anything spawns when it cannot.
2. Spawns `cloudflared tunnel run` (uses local `~/.cloudflared/config.yml`).
3. Injects `BETTER_AUTH_URL` and `VITE_BETTER_AUTH_URL` = `https://<hostname>` into the dev-server environment so any better-auth (or other origin-aware service) sees the tunnel URL as its public base. Without this, better-auth defaults to `http://localhost:<port>` and login redirects + cookie domains break under the tunnel. Both env vars are no-ops in apps that don't use better-auth.
4. Spawns `npm run dev:<app>` once the tunnel reports "Registered tunnel connection".

**Multi-replica behavior.** `/dev shop --tunnel` + `/dev dealer --tunnel` each spawn their own `cloudflared` process. Cloudflare treats them as replicas of the same tunnel UUID; both share the ingress map; traffic load-balances. Each replica costs ~30–50MB RAM + a few edge keepalive connections. Acceptable; matches the "single-script-per-tab" model.

**One-time DNS** (Cloudflare dashboard, per-machine setup): wildcard CNAME `*.<your-domain>` → `<tunnel-uuid>.cfargotunnel.com`, Proxied. Universal SSL covers single-label wildcards natively; no paid Advanced Certificate needed.

### 12.4. Port-override algorithm

For each chosen app, `dev.sh`:

1. Reads default port from `apps/<app>/vite.config.ts` (monorepo) or root `vite.config.ts` (flat). Falls back to `3000`.
2. Probes via `lsof -iTCP:<port> -sTCP:LISTEN`. If free, uses it.
3. On collision: steps `+10`. Cap at 3 hops:
   - shop: `3001 → 3011 → 3021`
   - dealer: `3010 → 3020 → 3030`
4. Refuses beyond 3 hops with the occupant list for each occupied slot.
5. Launches via vite CLI `--port` override: `npm run dev:<app> -- --port <N>`. CLI flag overrides `vite.config.ts` without any config change.

### 12.5. Why no hook enforcement (and why that's fine)

Gitflow has `git-guard.sh` blocking raw `git commit` / `git push` because those mutate shared state (origin/main, releases, CI) — silent bypass = production damage.

Dev-server has **no** equivalent guard. Three reasons:

1. **E2E auto-starts servers.** `.claude/skills/e2e/SKILL.md` step 3 starts a dev server when no port is occupied (required so a verification run can proceed unattended). A hook would either block e2e (breaking the verification path) or need an env-var bypass (every bypass token weakens the structural claim).
2. **`agent-browser` precedent.** Browser automation is also "skill-only by convention," no hook blocks raw `chromium-launcher` invocations. Works fine because the skill is the path of least resistance.
3. **Failure mode is local and recoverable.** Silent vite port-bump testing the wrong server is annoying, not destructive. The `/dev` skill's `lsof` pre-check eliminates it for anyone using the skill — and they will, because it's the easy path.

The 5 rules in `dev-server.md` remain authoritative for any running server, regardless of how it was started. The `/dev` skill makes following them trivial; e2e codifies its own exception.

### 12.6. Universal across projects

Lives in `_claude-project/skills/dev-server/` → synced to every consumer project via `/sync-dev-kit` (§9). Same skill works for:

- Monorepos with multiple workspace apps (`dev:shop`, `dev:dealer`, …).
- Flat repos with a single `dev` script (`/dev` prompts → runs the one option).
- Any project following the `dev*` script convention in root `package.json`.

No per-project zshrc helpers. No project-specific shell aliases. The kit is the source of truth.

### 12.7. Open work

- Non-vite default-port detection (Next.js, Astro). Currently falls back to `3000`. Future: project-level `.claude/dev-server.json` map.
- A session with neither tmux nor iTerm2 has no backend (§12.2.2). The skill exits with a clear message and prints the intended command and path for the user to run by hand.

---

## 12a. The User Experience System subsystem

Sibling to gitflow (§3) and dev-server (§12). It owns one concern: how a project's User
Experience System — its tokens, atoms, blocks, recipes, behaviour rules and screens — is
built from, kept true and approved. The kit holds no opinion on how anything looks or
behaves. Every look and every behaviour is the project's, decided by the human; the kit
provides the kinds, the words, the checks, the judge and the publishing. Opinion arrives
in a project through a Design Pack (`project-documentation/uxes-design-packs.md`
while the first pack is unbuilt) or through the human.

`uxes-layers.svg`, beside this handbook, draws the whole subsystem on one page: each layer,
what it holds, who owns it, which check judges it and when. Open it before reading on.

### 12a.1. The kinds, and where each lives

The vocabulary is the `design-system` skill's ("The kinds"): token (base and role), atom,
block (one block type each, from `references/block-types.md`), recipe (a page type's
frame in code plus its instructions in prose), behaviour rule (prose listing its code),
behaviour code, screen. A component is an atom or a block, with variants, props, slots and
guarantees. Three words cover "a little different": a variant, an option, or a human's
exception on one screen. Every file names what governs it in its first lines, and
`check-ui-status.mjs` fails a pointer that names nothing.

Several apps on one system: the tokens, atoms and blocks are one system, and a frame two
apps draw is one shared block varied by slot and option; an app's own block exists only
where its layout or behaviour differs, with the human's reason on its inventory line; a recipe or rule that holds
for some apps names them on its `apps:` line (workspaces as the root `package.json`
declares them; absent means every app). `check-ui-status.mjs` fails an `apps:` naming no
workspace, and `locate.mjs` pairs references for the conflict question, reaches blocks for
the reach question and holds screens to rules only within a shared app.

| Concern | Lives in |
|---|---|
| The kinds, naming, pointers, status words, the procedure | Kit-canonical `_claude-project/skills/design-system/SKILL.md` |
| The block-type vocabulary | `_claude-project/skills/design-system/references/block-types.md` |
| How a recipe or behaviour rule is written | `_claude-project/skills/ui-patterns/SKILL.md` |
| The judge's questions | `_claude-project/skills/design-system/references/judge-questions.md` |
| Base tokens, role tokens, type roles | The project's stylesheets named by `DESIGN_TOKEN_FILES`, `DESIGN_TYPE_FILE`, `DESIGN_STYLES_FILE` |
| Components, recipes' frames | The project's UI package (`DESIGN_UI_PACKAGE`) |
| Recipes' instructions, behaviour rules | The project's `.claude/skills/ui-patterns/references/` |
| The inventory | The project's `rules/project/ui-inventory.md` (synced `merge`, §11.3) |
| `design.md` | Generated from the stylesheet (`claude-design/scripts/design-md.mjs`); its prose hand-written |
| Accessibility floors | Kit-canonical `_claude-project/rules/a11y-baseline.md`, auto-loaded on JSX |

The stylesheet and the components are the system. `design.md` and the Claude Design
system are published views of it and never diverge from it.

### 12a.2. Skill invocation via path-targeted rules

`_claude-project/rules/ui-design.md` auto-loads on `{design.md,**/*.tsx,**/*.jsx,**/*.css,**/*.scss}`
and tells Claude to invoke the `design-system` skill; `_claude-project/rules/ui-patterns.md`
auto-loads on JSX and tells it to invoke the `ui-patterns` skill and read the recipe and
rules that govern the block types it touches. Neither rule restates the skill.

### 12a.3. No system yet: build one, pending

A project with no system halts nothing. The first UI task puts the base theme's tokens in
the token stylesheet, names the roles the screen needs over them, builds the first blocks
from the atoms, and marks all of it pending for the human's review. A project taking a
Design Pack names its tokens and roles the same way, and the pack's pieces install over
them, pending.

### 12a.4. `design.md` is generated

`design.md` follows the open DESIGN.md format, which the design tools read. Its token
frontmatter — colors, typography, rounded, spacing — is written from the token stylesheet
by `skills/claude-design/scripts/design-md.mjs`, run by `npm run build:design-system` and
by `generate.mjs`; the stylesheet's `publish: off` / `publish: on` markers decide what it
carries, exactly as they decide what Claude Design carries. Its `components:` block, which
has no source in code, and its prose body are hand-written and kept across regenerations.
The token checker fails when the token section on disk differs from what the stylesheet
generates. A project with no `design.md` gets one with the format's sections as empty
headings.

`npm run lint:design` (the format's own linter, `@google/design.md` in `devDependencies`)
still runs in CI's `node-checks` job beside `lint:tokens` whenever `design.md` exists. A
project that arrives with a `design.md` in hand and no stylesheet imports it once: the
format's command-line tool exports a document's tokens as Tailwind CSS, that export becomes
the base tokens in the token stylesheet, and `design.md` is regenerated from there. The
stylesheet is built first.

### 12a.5. Status: pending, approved, deferred

Every component, recipe, behaviour rule and token carries one of three words, and so does
a line a judge's finding names. `pending` blocks `/deploy` and nothing else; `approved` is
the human's word alone; `deferred` is the human choosing not to look, blocks nothing, needs
no reason, carries the file's or line's fingerprint, and is pending again when the code
changes. `check-ui-status.mjs` decides status, the inventory, the block types, every
pointer and the judge's ledger, and prints what it inspected. No commit is refused on a
matter of judgement.

### 12a.6. The checks

**The token checker** (`skills/design-system/scripts/check-design-tokens.mjs`,
`npm run lint:tokens`) decides everything mechanical from the `DESIGN_*` keys: classes off
a role, arbitrary values, roles named by size, a fixed height, a colour or any restyling at a call site (the properties the project's Tailwind compiles each class to, so padding, a gap, a border, a radius, a shadow, type or a state on a component fails where it is written, on the lines a change touched, in a part as in a screen), a
faded colour or a frame atom in a screen, bare scroll areas, raw fields, token resolution
and reach, light and dark parity, every text pair's contrast, a reference naming what does
not exist, the generated files and `design.md` current, and every app's entry stylesheet
shipping the classes its code uses: each is compiled as the app's build compiles it, with
`@tailwindcss/node` and the oxide scanner from the repository root and the stylesheet's own
`source(…)` and `@source` lines, and a class used in the app's own source or a workspace it
imports (`ui-sources.mjs`, `workspaceImports`) that the built CSS lacks is a finding naming
the folder the stylesheet leaves out and the `@source` line that scans it. A class Tailwind
makes no rule of is never a finding. The screen rules judge changed
lines only (`--base`, `DESIGN_TOKENS_BASE`, or where the work left `origin/main`), so an
untouched screen is never blocked. The spacing scale is the project's own, from its
design-system config; without one, a step between steps is not judged. A project's own
checks are `*.mjs` under `<UI package>/design-system/checks/`.

**The status check** (`skills/ui-patterns/scripts/check-ui-status.mjs`) is §12a.5's. It
reports the vendored atoms as a layer (`vendoredState`): pending while
`DESIGN_VENDORED_RESTYLED` is undecided, set aside when the key is empty and listed in
`_intentionally_empty`, silent once it is `"true"`; the token check's `--controls` lists
what restyling them would change. Its
`--maturity` prints, per commit that added a screen, how many inventory lines the system
gained: a maturing system trends to zero.

**`compare-ui-values.mjs`** proves a change leaves every visible value the same, through
the project's own Tailwind build, light and dark, moved styles told apart from changed.

**`render-comparison.mjs`** builds the static comparison pages
(`references/comparison-pages.md`): `sample` compiles option markup with the project's
Tailwind; `capture-script` prints what `agent-browser eval` runs in a live page to take a
section with its ancestors and the page's stylesheets; `captured` turns that into a page
that opens with the app stopped, each ancestor held at its measured width, fonts and images
carried in the file, an option being a class swap or an edit to the elements a selector
names. A script in the page crops each option to the piece — whatever it draws outside its
own box included — numbers the options, scales them together to fit one row, and each
option is also written alone. It exits 1 on a class no stylesheet
styles or a font file it cannot find. Its suite runs the capture in a real browser when
`agent-browser` is installed, and says so when it is not.

### 12a.7. The judge

Code locates, the judge decides, the session fixes what is mechanical, and the human approves what shows and how the app behaves. `scripts/locate.mjs` finds every
candidate in a change (`--base`) or a layer (`--all --layer`) using nothing a project
tunes: a class added at a call site, a new block and its neighbours, a changed screen
against the rules that govern it, pairs of rules sharing a surface, roles with their
purposes. Which token a class uses is Tailwind's own answer: the locator compiles each class with the project's Tailwind (`classTokens`, on `compare-ui-values.mjs`'s compiler) and takes the custom properties its declarations read, so nothing is inferred from how a class is spelled; a type utility is its own role. Which component a tag is comes from TypeScript the same way: `componentBindings` resolves each file's imports through the project's tsconfig, aliases and barrels, so a tag is the component its import names and never another of the same name, and an import of the project's own code that does not resolve stops the locator with the file and path. A block's name is the exported component named as its file is; its summary is its code with the imports left out, carried on to what it draws; its inventory row is matched by path where the row gives one; and a tag is handed to the judge whole, however many lines it is written over. A source line changed only in its comments, or part of an import that binds
names, is not a change, and a file with no other change is untouched, so a header, a
pointer or an import added to every file judges nothing. A line whose code the same change
removed elsewhere only moved, and is not a change either. A component, recipe or rule
carrying `ui-status: approved` or `deferred` is not asked about its own contents at a commit:
the human has answered for it, and `/design-audit` still asks. What a Design Pack installs is
not asked about in the change that adds it (`arrived`, `arrivingRoles` in `locate.mjs`): each
file carrying the pack's pointer that the change's starting point did not hold, and each role
those files read, with what a type role is made of and its theme alias; an edit in a later
change is asked about as any other. A changed screen is held to its
rules on the lines the change touched: the lines around them are the judge's context, a
yes that quotes none of the touched lines is not kept, and the item is placed on the
touched line its evidence quotes. A yes about rules rests the same way on the sentences it
quotes — one from a rule that reaches a block it was not written for, one from each of two
rules in conflict, kept only when one is on a touched line — found by their text, so a
sentence wrapped over several lines or moved down its file is still the one judged. A yes
about a component as a whole rests on its file. `scripts/judge.mjs` asks one question per candidate from
`references/judge-questions.md` — one narrow yes/no with the evidence quoted, a fresh
headless Claude given that candidate and nothing else, three times, majority wins; a
quote not in the candidate discards the answer. The three answers, and the candidates
themselves, are asked at once, `JUDGE_CONCURRENCY` calls in flight (default 8). A second
block of one type is code's own finding and is never asked.

Every question ships with invented cases of both answers under
`scripts/judge-fixtures/<QUESTION>/`, and `node scripts/judge.mjs --test` runs them; a
question that does not give the known answer on nearly every run is rewritten or dropped.
The kit's gate runs the cases before a release (§9.11).

`skills/gitflow/scripts/design-judge.sh` runs at `/commit` and `/ship-main` beside the
rule, SQL and test reviews. Every yes is written to `.claude/ui-pending.json` with what it
is about — the token, class, rule or other piece the candidate named — a token's purpose,
and what it rests on: a line with its fingerprint, the quoted sentences with their files,
or a component's file. Two flags on one line are two items and none has to be traced
again. The session sorts them in the same turn: one that can be settled
with nothing changing on screen or in behaviour it fixes on the flagged line, proved by
`compare-ui-values.mjs`; only one that changes what shows or how the app behaves goes to
the human. The status check lists each item as pending until the human
approves the line (`design-accepted — <reason>`), defers it (`design-deferred
<fingerprint>`) — either on the line or on a comment-only line directly above it — or the
line's code changes, when it is re-judged. An item resting on sentences leaves the same
way: the human's word above the line a sentence starts on, or any of its sentences no
longer in its file. An item about a whole component leaves when the human approves or
defers the component. `itemState` in `check-ui-status.mjs` decides all three, for the
status check and for the judge's own merge of the ledger; a no from a later asking
removes nothing. The judge never fails a commit,
and a judge that cannot run says so and exits clean: it is advice, and `/deploy` still
waits on whatever the ledger holds. `/design-audit` asks the same questions over a whole
layer when the human asks.

### 12a.8. Block types

`skills/design-system/references/block-types.md` is the kit-owned vocabulary — overlays,
screen frames, record, collections, filtering, feedback and status — each with a
definition, how it ends, the neighbours it is not to be confused with, and for a frame the
atom it wraps. It names kinds, never looks. A page type's block is a recipe's frame:
slots and the behaviour every screen of that type shares, no content. Nothing is typed as
untyped: a piece that fits no type exactly is an atom, a variant of an existing block, a
block of the nearest type with the reason on its inventory line, or content.

The status check fails an inventory line whose Type is not on the list and a reference
whose `block-types:` names an unknown type; the token check reads the Wraps column as the
frame atoms a screen may not import; the locator reads the neighbours for the duplicate
question. A type joins the list when it appears in two consumer projects or two
reference design systems, and only as a kind a business application has. Renaming or
removing one ships with the migration that renames its inventory lines.

### 12a.9. Claude Design

The `claude-design` skill and `/ui-design` carry a design's life — `start`,
`create-design`, `work`, `feedback`, `implement` — and the system's publishing,
`publish-system` and `apply-system`. The engine (`scripts/build.mjs` from a per-project
`design-system/design-system.config.mjs`) reads the same stylesheet the token checker and
`design-md.mjs` read, so the three never disagree about what the system holds; it
resolves every token per theme, fails on anything the format would drop, bundles the feed
barrel for React 18 on the design page, writes the generated safelist and class-merge
files the UI package commits, numbers each publish as a release, and
`scripts/render-check.mjs` mounts every preview in light, dark and canvas mounting. A gap
a design needs is a tweak on the page the human flips to approve or reject; the AI
recommends no option. Two rules follow and live in the `design-system` skill: every token
resolvable and commented, and components kept inside what React 18 and 19 share.

Project-specific values live in the `DESIGN_*` substitution keys (§9.7), the config, and
each design's `project-documentation/temporary/design-<name>/` folder while it is in
progress. `references/config-example.mjs` documents every key the engine reads.

### 12a.10. Kit does not dogfood it

The kit has no UI. The whole subsystem is template-only, listed in the dogfood manifest in
`.claude/rules/project/dev-kit-workflow.md`; only `design-judge.sh`, a gitflow script, is
dogfooded, and in the kit it says the design-system skill is not installed and exits clean.
`project-documentation/designer-handbook.md` is the human's introduction and
`ui-design-cheatsheet.md` the one-page reference.

### 12a.11. `/uxes` — loading the system whole

The subsystem is one mechanism spread over many files, and advice on one part given
without the rest contradicts the rest. `/uxes` is how a session is given the whole: the
human types it when the conversation turns to the User Experience System, in a project or
in the kit. Its text is the briefing, so running it puts the system in context with no
file to go and open.

| Where | File | Holds |
|---|---|---|
| A project | `_claude-project/commands/uxes.md` | The layers, the path of a change from edit to `/deploy`, where status is kept, what moves it, who decides what, how a piece is sorted, and that the project conforms to the kit |
| The kit | `.claude/commands/uxes.md`, kit-custom | The project's file, inlined by an `@` reference, then the settled decisions and the table of what each kit change moves with it |

Both end by requiring the session to state, before it advises or edits, the layer the
change sits in, what it reaches, and the settled sentence that governs it, quoted. That
statement is what shows the human the briefing was applied.

Both are instructions about the same system as the skills, the rules and the inventory
template, at a different depth. A change to how the system works changes them in the same
change; the kit's file lists what it must stay true to.

### 12a.12. Design Packs

A Design Pack carries behaviour, recipes and layout from one project to another that keeps
its own look; the design is `uxes-design-packs.md`. `/design-pack` and the `design-pack`
skill drive two scripts in `skills/design-packs/scripts/`: `design-pack.mjs` (the command
line, extract and prove) and `install.mjs` (install and compare). Packs live in the public
repository `PACKS_REPOSITORY` names, as `pieces/<piece>/` folders and `packs/<name>.json`
lists; the kit holds every tool.

**Extract cuts; the session then adjusts the piece in its folder** into what any project
would use: what the source project added for itself comes out there, in the code and in
`piece.json`, and the comments and prose are reworded. Extract takes no settings. The
answers a person gives during an install — `standIn` and `beside` — are kept in
`project-documentation/temporary/design-pack-answers.json` while it is under way.

**Every file has one home piece, read from its own header** (`classify`): a file carrying
one rule travels in that rule's piece; a file carrying several is a piece of its own, which
depends on each of those rules, and which they name a carrier; a recipe's frame carrying no
rule travels with the recipe; any other block is its own piece. A rule is whole without
its carriers, unless it has no code of its own, when it is installed with them. A vendored atom is a control: a piece of its own (`kind: 'control'`), which the pieces importing it record under `atoms` with its `piece`, and which install adds to the order where the project has no file for it; an atom the project made
travels, with the rule it carries or with whatever imports it, and one no component imports (`carriedByAComponent`) is a piece of its own that every recipe or rule naming it in its prose depends on. A helper with no pointer travels with what imports it,
unless it is built on a generated file — the class-merge helper — which the receiving
project has its own of. A piece's files come from the UI package and from each workspace of
the system another workspace depends on; an app's own code, a screen, server code and code
outside those workspaces are the source project's own. Listed as a rule's code they stay
behind and are named for the guide; imported by a piece's file they refuse the piece. The
exception is a file every project built on the kit has one of its own, by name
(`EVERY_PROJECT_HAS`: the logger and the user-facing error class): a piece expects the
receiving project's and never holds it.

**`extract <piece>`** works the piece out from those homes and TypeScript's own resolution
of every import (`workOut`), and refuses, naming each: an import of the source project's
own code or of a generated file, an import that resolves to nothing, a recipe whose frame
is an app's own. A piece is found and reused by what it is called, so extract lists, as
advice that refuses nothing, each line in the source project's own domain words
(`businessWords`): the words of its repository, its packages and their scopes, its apps,
its feature folders and its routes, less the words its own blocks, references and block
types are named with. It writes the piece folder: the code at its path in the source
project, with each workspace's package name on an import replaced by
`@design-pack/<its folder>`; the reference, without its `apps:` and `reference:` lines and
without the code that stayed behind; `inventory.md`; and `piece.json`:

| Field | Holds |
|---|---|
| `files` | What travels |
| `pieces` | The pieces it is installed with: what its code imports, and each rule its files carry |
| `carriers` | For a rule, the pieces that carry it beside other rules |
| `atoms` | Each file it expects the project to have, with the exports taken from it and, under `uses`, each prop the piece gives an export with the literal values it passes |
| `roles` | Each role its classes use, with its purpose and the classes that read it: a type role or named utility, and the tokens Tailwind's build says each class reads. A role the app pack's `carries` names (`whyCarried`) also holds the source project's `value` (`valuesOf`) and the pack's `why`; `extract --pack <file>` reads the list, and `roles <folder>` prints every role with its value for the human to choose from |
| `packages` | Each library it imports, at the version installed |
| `themes` | The themes the source project's roles hold values for: light, and dark where its token files redefine them |
| `workspaces` | Each source workspace its files sat in, with its pack name |
| `imports` | Each package-name import, with the pack file it meant |

It prints what a person has still to do: the comments and prose to reword, every string a
user reads, and the wiring the source project does with the piece.

**`prove <piece folder>`** runs after the session has adjusted and reworded the piece. It
says which files' code now differs from the source project's with comments left out
(`codeOnly`, TypeScript's printer) and whether `piece.json` does, and counts the domain
words still in the folder; none of that refuses. What holds an adjusted piece is the
proof that follows, run from the folder's own `piece.json`. It then builds a project in a
temporary folder (`proveInFixture`), laid out as the source project is, holding the piece,
every piece it depends on from the folders beside it, the source project's stylesheets and
ambient declarations, and nothing else of the source project: each expected file is a
stand-in typed from the declarations the compiler writes for the source file, and each
library is linked from the source project's `node_modules`. There the piece must typecheck
under the source project's compiler options, build with the source project's Vite, pass
the token check with every line judged — a token only the rest of the source project
reached is marked `not-yet-built` first — read back the same roles `piece.json` names, and
pass the status check. Extract refuses an uncommitted tree or anything the status check holds, and writes
nothing into the source project but the piece folder; prove reads the project as it
stands.

**`install <piece or app pack>`** first asks whether the project is ready (`compliance`):
the token check over the whole project with the vendored atoms read whatever
`DESIGN_VENDORED_RESTYLED` says, and the status check. A file a pack already landed is the
install's own work and is not counted, nor is what waits on the human once an install is
under way; anything else either check names refuses the install. It then plans, and
copies only with `--apply` (`planInstall`, `applyInstall`). `--app <workspace>` names
the apps the pieces are for: each landed recipe and behaviour rule gains `apps:` naming
them (`landedReference`), and a rule that would land with no app named stops the install,
because a reference with no `apps:` governs every app of the project. The plan orders the pieces with each dependency ahead of
it; lands each file in the workspace named as its own where the receiving project has one
in its system, else in the UI package, a component named as its folder's files are
(`destOf`); rewrites each import to the file it meant — a relative path inside a workspace,
the package's name and the subpath its `exports` gives across them (`specifierFor`); finds
the project's own file for each one the pieces expect, by path, by name, or as the one file
exporting everything taken (`findExpected`); and lists the roles and libraries the project
lacks, the themes the pieces are built for that the project's token files hold no values
for, each lacking role with its classes and, once files have landed, the installed files
still using them. Under each stand-in it lists what the pieces pass it that its file never
mentions — a variant, an option — and which exports it lacks; neither waits, and both are
fitted after the copy. It copies nothing while anything waits on a person (`blockers`): an
expected file not found at all, or a file that would stand beside one of the project's own
— the same path, the same name, a block of the same type, or a helper of its folder
exporting the same name — until `beside` answers `use-existing`, `replace` or
`keep-both: <the human's reason>` for it. A code file lands `pending` and a recipe or
behaviour rule `approved`; `approve` (`approveInstalled`), run on the human's word after
the role review and the look over the reference pages, marks every installed file still
pending approved with its inventory line and drops the judge's ledger items resting on
those files, leaving any about a role. A file of the project's own that takes a pack
file's place under `use-existing` is marked `// ui-pack-for: <piece>/<file>` by the copy
(`plan.standsIn`, `standingIn`): `approve` treats it as installed, and `knip.config.ts`
reads both marks as a piece's published API. Each lands with its
pointer, `// ui-pack: <piece>/<file> @ <version>` in code and `pack:` in a reference's
frontmatter; a reference's `code:` names what landed; a rule already installed gains each
carrier that lands later; a file of the project's own that a rule now lists as its code is
pointed back at the rule; and the inventory lines land, a component's pending and a
rule's approved, in the region their rows
belong to, only for files that landed, each named as it landed and by its path where the
project has another of that name. A recipe carrying `pack:` lands with no `reference:` line and needs none
(`check-ui-status.mjs`): it names one once the project has built a real screen of the
type. `coverage <folder of pieces>` reports which components of a pack no reference page
— a pack file headed `// ui-recipe:` — reaches through its imports. The version is the packs checkout's own (`git describe`). Fitting roles, building a
missing atom and the guide's wiring are the session's, by the skill's steps.

**`compare [<file>]`** reads every file carrying a pointer (`installedFiles`) and prints
what the pack's history has changed in its pack file since the version it points at. It
merges nothing.

## 12b. Autonomous mode

`/autonomous <what to work on>` is the only way a turn becomes autonomous when a human launched it. The mode itself is defined in `rules/autonomous-sessions.md`; the command exists to enter it reliably.

The argument is free-form natural language. Scope resolves from a named plan file (`/autonomous execute plan @<path>`), from the conversation (`/autonomous I'm stepping away — finish what we've been discussing`), or from the argument itself (`/autonomous fix the failing integration tests and open a PR`).

Every invocation converges on the same steps: resolve scope, get it into a plan document under `project-documentation/temporary/`, stamp an autonomous line with the date into that document, run to completion without check-ins, then clear the stamp and produce the final report.

The stamp is the point. The mode is declared mid-conversation, and a long turn gets summarized — taking the sentence that set the mode with it. A line in a file survives compaction; the conversation does not.

Dogfooded: the command lives in both `_claude-project/commands/autonomous.md` and the kit's own `.claude/commands/`.

Full spec: `commands/autonomous.md`.

## 12c. Session handoff

`/handoff` writes `project-documentation/temporary/handoff-<login>.md`; `/work` reads it. Together they are the continuity mechanism across sessions — the file survives compaction and a closed terminal, which the conversation does not.

**The handoff is per developer, keyed by GitHub login (`gh api user`).** It is one person's continuity between their own sessions, not a baton passed between people. A single shared file broke as soon as a project had two active developers: one person's items landed in the other's session start, flagged as unmoved in a session that could do nothing about them, and two people rewriting one committed file conflicted on every merge. So tasks live in GitHub issues, where an owner is explicit; project context lives in the topic docs; and the handoff keeps only the messy middle — what you were doing, where you left it, and what you are waiting on. The commands never edit another developer's file on their own initiative. At the human's direction they do: another developer's handoff is how you reach them at the start of their next session — "ask Sam to look at xyz" — so the item goes into their file under From others, signed and dated, created if they have none, and nothing else there changes. Their `/work` raises it. A login that cannot be resolved stops `/handoff` rather than writing under a guess.

The document is written for the next session's AI, rewritten in full every time, and holds no git state. Branch names, file counts and last commits are stale the moment the next `/commit` runs, and `git log` returns them for free.

**Continuity is enforced by classification, not by memory.** `/handoff` reads the outgoing document before writing the new one, and every open item in it resolves to exactly one of four outcomes: done (needs evidence from the session), dropped (needs a stated reason), carried (the default), or waiting on (released by an event outside the developer's sessions, and naming the issue or doc that tracks it). Silence is not a resolution — that is what stops a session that worked three of four items from dropping the fourth. The counter-pressure against the document growing into an unpruned backlog is the unmoved flag: an item carried unchanged into a third consecutive handoff is surfaced to the human with its age, since they are the one who can say whether it still matters. A waiting-on item never counts toward it: no session can move it, so raising it every session is noise.

**Every item is checked against its source before it is carried or raised.** A carried line gets repeated to the human as fact, and the drift usually starts upstream — a topic doc still listing a step as open after it was done, which the handoff then copies forward session after session. Both commands check the tree, the doc or the issue first, and fix the source when it is the source that went stale.

**Empty sections are absent, not empty.** Only the date, the summary of what happened, and the document index are mandatory. A session can finish clean with no blockers, no open questions and no next step, and that is a complete handoff. Manufacturing a next step to fill a heading is worse than omitting the heading, because the next session acts on it.

`/handoff` also sweeps the rest of `temporary/`, applying the spent-plan rule from `rules/development-guidelines.md`: durable content promoted present-tense into the right permanent doc, the plan file deleted. A file named in another developer's handoff, or whose header names someone else as its reader, is theirs and never swept — one developer's handoff not mentioning a file says nothing about whether it is spent. The `handoff-*.md` files are exempt — they are the folder's permanent residents, replaced rather than retired.

`/work` reads the handoff once per session, on whichever invocation came first, including `--issue` and free-text forms. What the human pointed the session at leads the orientation summary; the handoff folds in where it bears on that, or trails as a marked note when it does not.

`/autonomous` ends by invoking `/handoff` rather than doing the sweep inline. The run's final report and the handoff are different artifacts: the report is the account of the run, delivered in the conversation; the handoff is the next session's starting context, on disk.

Dogfooded: the command lives in both `_claude-project/commands/handoff.md` and the kit's own `.claude/commands/`.

Full spec: `commands/handoff.md`.

## 12d. Analysis and discussion pages

The `analysis` skill publishes a shared analysis as a claude.ai Artifact that readers discuss in comments, and `/work --discussion <slug or artifact link>` pulls that discussion back into an action plan. When to use it, what readers see and the discussion folder: `analysis-and-discussions.md`.

**Where it lives in the kit:**

| Piece | Kit source | Role |
|---|---|---|
| Format decision and publishing | `_claude-project/skills/analysis/SKILL.md` | writes the folder, builds and publishes the page, writes the pointer |
| Page generator | `_claude-project/lib/gen-report.mjs` | discussion and report pages, and E2E reports |
| Pull-back | `_claude-project/commands/work.md` Step 3b | reads the page, the comments and the feedback; writes the plan |
| Folder lookup | `_claude-project/skills/gitflow/scripts/work.sh` (`--discussion`) | resolves slug or link to the folder and prints the pointer; `work.test.sh` covers it |
| When to build a page | `_claude-project/rules/communication.md` | the cue words, and Artifacts as the way to share |
| Sweep exemption | `_claude-project/commands/handoff.md`, `rules/development-guidelines.md` | keeps open discussion folders out of the `temporary/` sweep |

The skill and the generator are template-only: the kit has no stakeholders to share with, so it does not run them itself (`.claude/rules/project/dev-kit-workflow.md`). `/work`, `/handoff` and the rules are dogfooded.


## 13. Troubleshooting

### 13.1. Sync shows files I don't recognize as kit-only

Kit added new files since your last sync. The lockfile's `lastSyncedCommit` is behind kit HEAD. Run through the diff review normally; accept or reject each.

## 14. Testing the kit's hooks

How: `.claude/rules/project/hook-testing.md`, which loads when a hook is edited. Why it looks nothing like an app's test suite:

**A broken guard fails open, and silence is also what success looks like.** Every guard allows by printing nothing and exiting 0 — byte-for-byte what a guard that crashed, mis-parsed its input or matched nothing produces. A hook can be inert for months with no symptom but a block nobody was expecting.

**The blast radius is every project at once,** arriving at each one's next sync with the authority of shared tooling nobody re-reads.

**The environment is the bug.** The defects found in practice were portability and encoding errors, not logic. A guard matching with `\b` in `sed` was inert on every Mac — BSD `sed` has no `\b` — and a Linux CI runner would have certified it healthy indefinitely. That is why suites run on edit, on the machine, through `test-on-edit.sh`: CI on Linux conceals exactly this class, and running at sync time lands a failure on whoever synced next, with no context for it.

**Allow cases come first** because a guard that blocks legitimate work gets routed around within a day, and then protects nothing. **Deny payloads go through a JSON encoder** because four guards built theirs by interpolating the command into a heredoc; any command with a double quote produced unparseable JSON, which is discarded, and the command ran. **Escape hatches are tested from the command string** because two hooks checked `SKIP_X=1` in their own environment, where a command prefix never sets it — the documented override had never worked. **Environment-dependent hooks point at temp fixtures** because a `block-kit-edit.sh` suite inheriting the maintainer's `HOME` passes every case by doing nothing.

Every one of those defects passed a reading. None survived a test.

**The shared pieces:**

| File | Role |
|---|---|
| `hooks/guard-lib.sh` | Sourced by every guard. `require_tools` refuses the action (deny, block or warning, by event) when `jq` or `python3` does not actually run, naming the tool and this platform's install line — a guard that cannot read its input never allows. A passing check is remembered per `PATH` for the session. `normalize_path` / `path_rel_to` give one spelling per file across `\`, drive letters (`C:/`, `/c/`, `/cygdrive/c/`) and symlinks. `project_root_for` gives the checkout holding a file — a worktree's own root inside one, where `CLAUDE_PROJECT_DIR` still names the primary. `sha256_file` uses `sha256sum` or `shasum`. On Windows it wraps `jq` in `--binary` mode (jq 1.7+) so output is LF. Plain bash 3.2, no `jq` or `python3`, because its first job is to report them missing. |
| `hooks/toolchain-check.sh` | First `SessionStart` hook. Checks `jq` and `python3` run, that the commit gate can typecheck (a `check-types` script where the repository has TypeScript sources; pyright or mypy for a root `pyproject.toml` or `pyrightconfig.json`), and on Windows refreshes once per `.gitattributes` change every tracked file whose disk copy is CRLF and otherwise identical to Git's (marker `kit-eol-checked` in the git dir). It warns the human and tells Claude when something is missing. |
| `hooks/test-helpers.sh` | Fixtures for the suites: `path_without <tool>` (a `PATH` missing a tool), `path_with_store_python` (the Windows Store `python3` stub) and `assert_refuses_without`, which proves a guard refuses rather than allows when its tool is gone. |

**`bash_edit_replay`.** `bash-edit-guard.sh` replays a shell command's file changes through the Edit/Write guards, with `bash_edit_replay: true` in the payload. A guard that needs the whole change reads it from that flag: `block-kit-edit.sh` then compares the file on disk with its committed (`HEAD`) version, because the change has already landed. A guard that could not run on a replay is reported, not counted as an allow.

---

## 15. Pipeline roadmap

What the kit's pipeline does today and what is deliberately deferred. The design itself is `pipeline.md`.

**Phases 1–6: DONE** (current capabilities). **Phases 7–10 + follow-ups: DEFERRED** roadmap.

### Done (current capabilities)

| Phase | Capability |
|-------|------------|
| 1 | GitHub config (squash-only, auto-delete branches) + basic CI (type-check + Biome + Semgrep, parallel jobs, concurrency-cancel). |
| 2 | gitflow subsystem (`/work` `/commit` `/checkpoint` `/open-pr` `/merge` `/catchup`), commitlint title gate, issue↔branch↔PR linking, raw-git hook guard. |
| 3 | Release automation via local `/deploy` (bump + changelog + tag + push + dispatch deploy), direct-push of the version bump to `main`, deploys dispatched only by `/deploy` (CodeBuild by default). |
| 4 | Quality/security: Gemini advisory review, the weekly dependency pass (cooldown, `npm audit`, `/deploy`'s vulnerability check), Node LTS check, Semgrep + `.semgrepignore`. |
| 5 | Test infrastructure: Vitest config (unit + integration projects), one-branch-per-run ephemeral Neon harness with transaction-per-test isolation, migration-during-PR, test dir structure + auth/util scaffolding, Vitest in CI. The integration tier is required by default and enforced: `check-integration-coverage.mjs` judges changed database functions of a risky shape and changed integration tests, `/commit` runs the integration tests a change reaches, CI fails when integration tests did not run, `/deploy` runs the suite before it bumps (`testing.md` §3). |
| 6 | Unit + foundational integration tests for the complex-logic functions (pricing, packing, totals); all green in CI as a required check. |

### Deferred roadmap

#### Phase 7 — Integration tests (server-function scope)

Builds on the Phase-6 `dbTest` / one-branch-per-run wiring; the per-PR migration pattern is in place. Scope is the server-function-file layer — none written yet.

| What | Priority | Blocker |
|------|----------|---------|
| Checkout flows (money path) | CRITICAL | Stripe test keys as CI secrets + Mailpit |
| Product/listing, account/approval, price-list generation functions | HIGH | None (DB branch in place) |
| Init/cache, order retrieval | MEDIUM | None |
| Contact, admin | LOW | None |

- **Shared blockers:** Stripe Test Mode keys promoted to CI secrets; Mailpit in the test docker-compose (Phase 5D below); auth mocked (the one acceptable mock — shape stubs already exist).
- **How written:** dedicated session per function file; Claude generates tests following the project's testing patterns. Review gate per test: *"if this function changed and produced wrong results, would this test catch it?"*
- **Effort:** initial batch ≈ 3–5 days. Neon cost variable, budget ~$5–15/mo once integration tests are the main consumer.

#### Phase 8 — E2E hardening

The E2E model (Claude-as-tester via `agent-browser`, flow files, standalone `/e2e` command) is **shipped and exercised**. What remains is hardening, not building.

| Item | What | Blocker / effort |
|------|------|------------------|
| Substantive behavioral assertions | Move beyond render-checks to correctness: price-math, cart+shipping recalculation, payment elements mount + accept input, post-login tier reflects correctly. | Per-flow, accretion-on-demand |
| New-flow expansion | Confirmation-email verification (needs Mailpit); generation flows. | Mailpit (Phase 5D) for the email flow |

#### Phase 9 — Production monitoring

Fully independent — can start anytime. None of the three pieces started.

| Item | What | Cost | Notes |
|------|------|------|-------|
| Error tracking (Sentry) | Account (Team plan, **flat / unlimited users**, not per-seat); install client + server SDKs in each app; source maps; perf monitoring; alert rules. | ~$26/mo | Multiple devs need access (free tier = 1 user). Decision locked. |
| Uptime monitoring (UptimeRobot) | Account + per-URL HTTP monitors (5-min interval) + alert contacts. | $0 | ~5-min setup. |
| Log viewer | Browser-accessible Pino-aware admin log viewer (level/namespace/search filter, file selection, pagination, context view, download, admin-gated). | $0 | **Decision still open:** port an existing in-house admin viewer (~1 day; parses Pino JSON natively) vs. Dozzle (10-min, but raw stdout — no Pino-field parsing, no filter, no download). The in-house port is recommended; pick before starting. |

**Effort:** Sentry ~half-day (apps + source maps); UptimeRobot minutes; log viewer ~1 day if porting.

#### Follow-up optimizations (cross-cutting)

| Item | What | Why deferred |
|------|------|--------------|
| Mailpit (Phase 5D) | Add Mailpit to the test docker-compose; configure app to use Mailpit SMTP in test mode. | Unit tests don't need email; needed by Phase 7 integration tests. |
| Unit-test enforcement (Phase 5E) | Editing complex-logic dirs verifies corresponding unit tests exist + pass; flag if missing. Integration tests are already enforced (`testing.md` §3). | Deferred until real tests landed (now done); the advisory-review styleguide already covers the PR side. |
| Surfacing `workflow_run` filter | Filter the surfacing trigger to fire only on dependency-merge deploys (author-based). | Advisory-refresh value applies only when a new dep version shipped; current cadence works, just noisier. |
| Autonomous-gitflow invocation guard | A `PreToolUse` hook on gitflow invocations that blocks when the latest user prompt contains no authorization keyword. | Text rules ("never proactively invoke git") aren't load-bearing — rule-reading and tool-calling are decoupled. Structural fix (same class as the destructive-git guard). Not yet scoped. |
| Evaluate fallow.tools | [fallow.tools](https://fallow.tools/) — "codebase intelligence for typescript and javascript." Assess as a CI codebase-analysis step (quality/dead-code/dependency signal). Not yet trialed. | Candidate flagged 2026-06; needs hands-on eval before adopting into CI templates. |

---

## 16. What's deliberately NOT here

- **Automated kit-update PRs.** No GitHub Action opens PRs against projects: each project's syncer runs `/sync-dev-kit` when the team is ready, and the release notes say what it will ask of them.
- **A package or pinned versions.** The kit is not published as a package, and a project cannot pin an older release: `/sync-dev-kit` takes the latest `main`, and the dated releases (§9.14) are its record.
- **A maintainer-setup command.** Setting up a maintainer machine is prose in §0.1, not a slash command. It happens twice in the kit's life, and a command run that rarely can never be trusted to deliver a change — the temptation to use it as a propagation step is exactly the failure. `/install-statusline` and `/install-cpl` remain commands because they build or fetch something rather than copying files.
- **A global sync.** Consumers receive nothing globally at all. The only global artifacts are the maintainer surface and the statusline, both installed once per machine. A global command file outranks a project's copy and cannot be reached by `/sync-dev-kit`, so anything shipped there diverges silently — see §0.

---

## 17. References

- `skills/gitflow/SKILL.md` — gitflow skill, trigger metadata and routing
- `skills/gitflow/references/commit-types.md` — commit type emoji/format reference
- `skills/gitflow/scripts/*.sh` — the scripts that actually do git operations
- `.claude/rules/git.md` — git workflow rule (reminder layer)
- `.claude/hooks/git-guard.sh` — raw-git blocker (commit + destructive ops)
- `.claude/hooks/bash-edit-guard.sh` — replays every Edit-matched hook over the files a Bash command changed (`tool_response.bashEditDiff`)
- `.claude/hooks/bash-edit-diff-check.sh` — SessionStart warning when `bashEditDiffEnabled` is not on. Only user or managed settings, or `CLAUDE_CODE_BASH_EDIT_DIFF` in the launch environment, turn it on; Claude Code ignores both from a project's settings
- `.claude/hooks/rule-prose.sh` — the one definition of rule prose, shared by `rule-authoring-guard.sh` and `rule-review.sh`
- `templates/settings.base.json` — settings.json starting point for new projects
- `templates/.mcp.json` — MCP template for new projects
- `developer-onboarding.md` — second-dev setup doc
- Anthropic docs: https://code.claude.com/docs/en/claude-code-on-the-web.md (cloud session behavior)
- Anthropic docs: https://code.claude.com/docs/en/mcp.md (MCP config, env var expansion)
- Exa docs: https://docs.exa.ai/reference/exa-mcp (Exa MCP HTTP transport for Claude Code)
