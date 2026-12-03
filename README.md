# NextAge Dev Kit

An opinionated operating standard for AI-driven development with Claude Code: the rules, hooks, skills, commands and settings that every project it runs in shares, synced from this one source.

## Who it is for

The kit is shared with our clients and development partners, so everyone working on a project together works inside the same Claude Code harness — the same rules, the same guards, the same git workflow. It encodes one way of working, deliberately.

It is also open source under the [MIT License](LICENSE). Anyone may use it, fork it, and change it to suit how they work.

## How changes reach the kit

The rules the kit owns are the same in every project that uses it. A project receives them through `/sync-dev-kit`, and they are changed only here, in the kit — Claude Code blocks edits to kit-owned files inside a project, so no project drifts from the others.

**Clients and partners propose changes through [GitHub issues](https://github.com/NextAge-Consulting/nextage-dev-kit/issues).** Suggestions from anyone are welcome and read. A suggestion that does not fit our way of working will not land here; fork the kit and make it yours. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Platform support

- **macOS — supported.** Built and tested on Apple Silicon macOS: Homebrew under `/opt/homebrew`, hooks written for the bash 3.2 Apple ships, BSD `sed` and `awk`, iTerm2 for `/dev` tabs and the launcher profiles. `project-documentation/macbook-setup.md` describes the machine it expects.
- **Linux — limited.** `/dev` opens servers in tmux. The hooks and gitflow scripts are plain bash and expected to run, but are not tested there, and GNU `sed`/`awk` differ from the BSD ones they target. The iTerm2 launcher profiles have no equivalent.
- **Windows (Git Bash) — limited.** The hooks handle Windows paths, CRLF output and the Store `python3` stub, and keep checkouts on LF line endings; `project-documentation/windows-handbook.md` sets a machine up. Not yet tested on a Windows machine. WSL is untested.

## What This Is

- **Blueprint Repository**: Defines your standard development setup and AI agent behaviors
- **Sync Source**: Central location for configurations that should be consistent across projects
- **Cloud-Ready**: All enforcement config lives at the project level, visible to cloud agents and scheduled triggers

## Quick Start

### First Time Setup (One Time)

```bash
# 1. Clone this dev kit
git clone https://github.com/NextAge-Consulting/nextage-dev-kit.git
cd nextage-dev-kit
```

**If you are a developer, designer or DevOps engineer, you are done** — nothing is installed into `~/.claude/`. Every kit command arrives inside your project. Start with `project-documentation/overview.md`, which points you to your role's guide.

**If you are your project's kit syncer**, `project-documentation/kit-sync-cheatsheet.md` is your page: one prompt sets the project up, and `/sync-dev-kit` takes each release.

**If you are the kit maintainer**, follow `project-documentation/kitmaintainer-handbook.md` §0.1 to copy the maintainer surface into `~/.claude/`.

### For New/Existing Projects

Once the project is set up (`kit-sync-cheatsheet.md`, "Set up"), its kit syncer runs, in the project:
```
/sync-dev-kit
```

It brings this machine's kit clone to the kit's latest release, briefs the syncer on what the release will ask of them and of the project, and on their go brings in every kit-owned file — `.claude/` (settings, hooks, rules, skills, commands, scripts), `.github/`, `.gemini/` and the root configs — then walks each setting and decision it listed, and runs the release's migrations. It commits nothing.

### Optional Utilities

From the dev kit directory:
```
/install-cpl          # Install Claude Project Launcher
/install-statusline   # Install custom statusline to ~/.claude/
```

## Architecture

### Template (`_claude-project/`)

Source of truth for what syncs to consumer projects.

```
_claude-project/
├── settings.json          # Hooks, permissions, env vars
├── CLAUDE.md              # Minimal project entry point
├── rules/                 # Rule templates
│   ├── constitution.md    # Core enforcement rules
│   ├── git.md             # Git workflow rules
│   ├── (other rules)
│   ├── integrations/      # MCP-dependent rules
│   └── project/           # Empty — project-specific rules go here
├── hooks/                 # Claude Code enforcement hooks, each with a sibling X.test.sh
│   ├── git-guard.sh       # Blocks destructive git commands and raw commits
│   ├── bash-edit-guard.sh # Runs the Edit guards over files a shell command changed
│   ├── rule-authoring-guard.sh
│   ├── ui-screen-guard.sh
│   └── (other guards)
├── skills/                # Claude Code skills
│   ├── gitflow/           # Work sessions, commits, PRs, merges, deploys
│   ├── rule-authoring/    # How rules, skills and commands are written
│   └── (other skills)
├── commands/              # Slash commands (/work, /commit, /ship-main, …)
├── output-styles/
├── lib/
└── templates/             # Seeds for files the project owns
```

### Consumer Project (after sync)

```
project/
├── .claude/
│   ├── settings.json      # Hooks, permissions, env
│   ├── rules/             # Synced rules
│   │   ├── constitution.md
│   │   ├── (shared rules)
│   │   └── project/       # YOUR project-specific rules (never synced)
│   ├── hooks/             # Enforcement hook scripts
│   ├── skills/            # Synced skills
│   ├── commands/          # Shared commands only
│   └── scripts/           # Shared scripts only
└── CLAUDE.md              # Optional
```

The kit does NOT manage `.git/hooks/`. Git hooks cannot be tracked in git and do
not survive a clone, so enforcement lives entirely in the Claude Code hooks under
`.claude/hooks/` (which do sync) plus the CI gates. See kitmaintainer-handbook.md §3.

### Global `~/.claude/` (minimal)

The kit installs no commands globally. A kit syncer's machine holds one pointer to its kit clone; everything else is project-level.

```
~/.claude/
├── settings.json              # Your UI prefs (unmanaged by kit)
├── statusline.sh              # Optional (install via /install-statusline)
└── dev-kit-config.json        # devKitPath: where this machine's kit clone is
```

## Project-Specific Rules

Each project can have custom rules that won't be overwritten by sync:

```
.claude/rules/project/
└── my-custom-rules.md    # Never synced, never touched
```

`/sync-dev-kit` never compares or overwrites anything there; the one file it writes there is the UI inventory, and only inside the inventory's own project regions.

## Key Components

### Rules

| File | Purpose |
|------|---------|
| `constitution.md` | Core enforcement (quality, naming, security, timezones, error handling) |
| `development-guidelines.md` | Documentation locations, env config, code health |
| `communication.md` | What to report and what to cut |
| `working-discipline.md` | Goals are fixed; judgment applies to the how |
| `autonomous-sessions.md` | The single definition of an unattended turn |
| `asking-questions.md` | Which mechanism carries a question, and what an option must carry |
| `git.md` | Git workflow rules (routes through the gitflow skill) |
| `testing-verification.md` | Who runs tests, and how the suite is invoked |
| `dependencies.md` | Lockfile installs and pinned node version |
| `typescript-rules.md` / `python-rules.md` | Language rules, loaded by path targeting |
| `drizzle.md` | Drizzle on any engine: queries through the schema, migrations, a partly-owned schema |
| `postgres-drizzle.md` / `sqlserver-drizzle.md` | Engine specifics, each gated on `DB_ENGINE` |
| `ui-design.md` / `ui-patterns.md` / `a11y-baseline.md` | UI tokens, composition, accessibility floor |
| `dev-server.md` | Dev servers are started by the human, via `/dev` |
| `cli-utilities.md` | AWS CLI account/region discipline |
| `memory-discipline.md` | Routing a fact to a rule, a doc, or memory |
| `bash-rules.md` | Shell script rules, loaded by path targeting |
| `integrations/agent-browser.md` | Browser automation |
| `project/**` | Project-owned rules; never synced from the kit |

### Hooks

| Hook | Purpose |
|------|---------|
| `git-guard.sh` | Blocks destructive git commands; routes the rest through gitflow |
| `block-db-commands.sh` | Blocks migration commands (requires human approval) |
| `block-drizzle-handroll.sh` | Blocks hand-authored migration bookkeeping |
| `block-kit-edit.sh` | Blocks consumer edits to kit-owned files |
| `dev-server-guard.sh` | Prevents AI from killing a dev server it did not start |
| `block-console-log.sh` | Enforces structured logging |
| `npm-guard.sh` | Blocks bare `npm install` when a lockfile exists |
| `rule-authoring-guard.sh` | Stops the first change to each rule, skill, command or CLAUDE.md in a session and hands Claude the `rule-authoring` rules |
| `ui-screen-guard.sh` | Stops a change that gives a file a `ui-recipe` pointer — a new screen, or a pointer added or changed — and hands Claude that recipe and the rules it names, with the rules for every kind of screen listed |
| `bash-edit-guard.sh` | Runs every Edit guard over the files a shell command changed |
| `bash-edit-diff-check.sh` | Warns at session start when Claude Code will not report shell-changed files |
| `test-on-edit.sh` | Runs the relevant tests after an edit |

### Skills

| Skill | Purpose |
|-------|---------|
| `gitflow` | Work sessions, commits, PRs, review triage, merges |
| `research` | The documentation/research ladder — WebSearch, WebFetch, Exa, ctx7 |
| `mfing-bible-of-tanstack` | TanStack Start/Router/Query/Table/Form house rules |
| `postgres-neon-drizzle` | Schema, migrations, collations, Neon branching |
| `design-system` | Tokens and atoms, backed by the project's `design.md` |
| `ui-patterns` | How surfaces are composed and how they behave |
| `shadcn` | shadcn/ui component management |
| `agent-browser` | Browser automation for testing |
| `e2e` / `e2e-author` | Running and authoring plain-English E2E flows |
| `analysis` | Written analyses packaged to share and discuss, pulled back with `/work --discussion` |
| `dependency-triage` | The weekly dependency and vulnerability pass |
| `dev-server` | Routes dev-server requests to `/dev` |
| `terraform` | AWS changes as Terraform in the organization's org repo: asking for infrastructure from a project, plan and deploy, adopting, the infrastructure docs |
| `rule-authoring` | How a rule is written so that it binds |

## Commands

| Command | Available | Purpose |
|---------|-----------|---------|
| `/sync-dev-kit` | Every project | Bring the project up to the kit's latest release |
| `/shipkit` | Kit only | Release the kit |
| `/install-cpl` | Kit only | Install Claude Project Launcher |
| `/install-statusline` | Kit only | Install custom statusline |


## Tech Stack Context

Optimized for TypeScript/React but adaptable. Includes Python variants of constitution and guidelines (`*-py.md` files). The sync system auto-detects project type and filters language-specific rules.

## Migration from Legacy Structure

If your project uses the old AGENTS.md/AIRules pattern:

1. Run `/sync-dev-kit` — it warns about legacy files
2. Move custom rules to `.claude/rules/project/`
3. Delete `AGENTS.md` and `AIRules/` if present
4. Delete `~/.claude/commands/work.md` and `~/.claude/commands/sync-dev-kit.md` if present — a global command outranks the project's copy and silently shadows it. `work.sh` refuses to run until they are gone.

## For AI Agents

This is a **meta-repository** — it defines configurations for OTHER projects.

**Key principle**: `_claude-project/` is the template (syncs OUT). `.claude/` is this project's own config (managed independently). When changing either, consider if the change belongs in the other.

See `.claude/rules/project/dev-kit-workflow.md` for details.

## Documentation Map

| Doc | Purpose |
|-----|---------|
| `project-documentation/kitmaintainer-handbook.md` | Full architecture, sync flow, three-surface layout. The authoritative reference. |
| `project-documentation/gitflow-cheatsheet.md` | Day-to-day developer reference for `/work`, `/checkpoint`, `/commit`, `/open-pr`, `/merge`. |
| `project-documentation/analysis-and-discussions.md` | Analysis and discussion pages: when to build one, what readers see, and the `/work --discussion` pull-back into an action plan. |
| `project-documentation/kit-repo-github-config.md` | How THIS repo is configured on GitHub and why it differs from consumer projects. Pre-flight sanity checklist before changes that might need GitHub-side config. |
| `project-documentation/dependency-management.md` | The monorepo "one stack" discipline + the `dep-alignment` CI gate: trust-but-verify on old workarounds, solid-version philosophy, the "logged-in not 200" verification standard, accepted-residuals handling. |
| `project-documentation/macbook-setup.md` | Fresh Apple Silicon MacBook, end to end: Xcode CLT, Homebrew, shell, the CLI toolchain, editors, GUI apps, Parallels for legacy WINDEV work, launcher and statusline. |
| `project-documentation/windows-handbook.md` | What a Windows machine needs before the kit's hooks run: Git Bash, `jq`, a real `python3`, line endings, the Defender exclusion. |
| `project-documentation/zshrc.example` | Reference `~/.zshrc` — Homebrew ordering, Node LTS pin, the secrets pattern. |
| `project-documentation/developer-onboarding.md` | Second-dev setup procedure, once the machine is ready. |
