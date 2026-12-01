# Pipeline

The DevOps reference for a kit-enabled project: how code gets from a merged PR to
production, the CI that gates it, and why it is built this way. The short version is
`devops-handbook.md`; this is what you or your AI read when setting something up or when it breaks.

- **Design rationale** → Part 1
- **Deploy** → Part 2 — `/deploy`, versions, the changelog, the trigger contract, buildspecs, failures
- **CI and repository config** → Part 3 — commitlint, Semgrep, dependency updates, dependency gates, Gemini, notification noise

**No branch protection.** This pipeline does not use GitHub branch protection. `/merge` self-gates by reading the PR's CI check-runs directly — it never depends on GitHub's "required checks" config — so the gate behaves identically on every repo regardless of plan, including a brand-new one with nothing configured. The one hard requirement: **`main` must not require a PR**, or the direct-push paths (`/ship-main`, `/deploy`) get rejected. A fresh repo has require-PR off by default, so there is nothing to set up — just don't turn it on.

---

# Part 1 — Pipeline Design

The pipeline is a layered gate between "code written" and "code in production." Each layer catches a different defect class; none subsumes another.

| Layer | Catches | Where |
|-------|---------|-------|
| Local (gitflow pre-commit, Claude rules) | Fast feedback; bypassable | Dev machine |
| CI on PR | Type errors, lint, SAST, unit + integration tests; **hard gate** | GitHub Actions; the full suite in the project's CodeBuild under `TEST_RUNNER` `aws` (§1.6) |
| AI review (advisory) | Structural diff defects, caller mismatches | Gemini on PR |
| E2E verification | "Whole app is broken" before a release | Claude-driven, manual `/e2e` |
| Production monitoring | Runtime throws, downtime (post-deploy catch-up) | Sentry / UptimeRobot |

## 1.1 Squash merge + self-gating (no branch protection)

The pipeline does not rely on GitHub branch protection. The merge gate lives in `/merge`, which reads the PR's CI check-runs directly and refuses to land a red PR — independent of any GitHub "required checks" config. That is why the gate behaves identically on every repo, including a brand-new one with nothing configured.

| Choice | Rationale |
|--------|-----------|
| Squash merge only (merge + rebase disabled) | One commit per feature on `main`. Clean history, trivial rollback (revert one commit = undo the feature). Branch commits (checkpoints, WIP) survive on the closed PR page. |
| `/merge` self-gates on CI | `/merge` reads the PR's check-runs and blocks on red. The gate is in the command, not in GitHub — it needs no branch-protection config to exist and can't be skipped from within gitflow. |
| No required human approval | CI + advisory AI review is the gate, not a human. A 2-dev shop reviewing each other's every PR is theater or a bottleneck. Tag a reviewer by hand when a change genuinely warrants it. |

**`main` must not require a PR.** This is the one hard requirement on the GitHub side, and it is the default on a fresh repo — so there is nothing to configure, just don't turn it on. The direct-push paths (`/ship-main`, `/deploy`'s bump push, the changes `/sync-dev-kit` leaves for you to land) push straight to `main`, and GitHub rejects those if require-PR is on. CI, commitlint, and Gemini still RUN on every PR (they fire on `pull_request` / gitflow triggers, not on protection) — they're simply not GitHub-merge-blocking, because `/merge` is the gate. `enforce_admins` is irrelevant — nothing admin-merges.

**A project at `ASSURANCE_LEVEL` `strict` adds one GitHub-side control:** a ruleset on `main` requiring the `full-suite` check, and a review if the project wants one, so the evidence that every change was tested lives in GitHub as well as in `/merge`. Its bypass list holds whoever runs `/deploy` and `/ship-main`, whose commits reach `main` by direct push. It is a setup step, not automated (`new-project-setup.md` step 3); §1.6.

**Coordinated / delayed releases** use the PR as a parking lot: open it, let CI go green, don't merge until the timing is right (after-hours, sign-off, campaign launch). No release branch needed at this scale.

### `/ship-main` — the deliberate direct-to-main exception

For quick infra / emergency / "get it in and back to clean" work, a full branch→PR→CI→merge cycle is theater. `/ship-main` commits a conventional message **directly on `main`** and pushes — no branch, no PR, no CI (a push to `main` triggers nothing; CI is `pull_request`-only, and deploys start only when `/deploy` dispatches them). It runs the same local gates as `/commit` — typecheck, lint, the integration tests reaching the change and the headless reviews (the assist that stays). Works as long as `main` does not require a PR (§1.1) — the default.

**The gate is explicit invocation, never inference.** A bare `/commit` on `main` still auto-branches (the safety for accidental-on-main); `/ship-main` is the opposite, on purpose, and only when asked for by name. Its commits land on `main` and feed the next `/deploy`'s bump exactly like a merged-PR squash commit. See `.claude/commands/ship-main.md`.

## 1.2 The gitflow subsystem (the workflow model)

Git operations route exclusively through gitflow — slash commands backed by scripts, fronted by a skill for natural-language routing, with a hook blocking raw destructive git. Four layers of defense: rule → skill → command → hook. Full subsystem in kitmaintainer-handbook.md §3–§6.

| Command | Role |
|---------|------|
| `/work [#issue]` | Start or resume the body-of-work branch; optionally link issues (status → In Progress, assign, dump context for Claude). |
| `/checkpoint` | Local save point; folded into the next `/commit` or `/ship-main`, never pushed. |
| `/commit` | Conventional commit (emoji + type), push, behind the local gates — typecheck, lint, Semgrep, the integration tests reaching the change, and the headless reviews run side by side, a passed review reused. The typecheck and integration gate skip on code unchanged but for comments and whitespace. Decides which linked issues are code complete, asking only when it cannot tell (status → Staged). |
| `/catchup` | Pull `main` into the feature branch. |
| `/open-pr` | Gate: every linked issue must be code complete, or named part of this PR. Push, open PR with `Closes #N` (status → Staged) — `Part of #N` for a part, which closes nothing — trigger advisory review. Warns when an app it touches has no current primary-route tests (refuses under `ASSURANCE_LEVEL` `strict`). |
| `/merge` | Refuse uncommitted changes, run the production build locally while waiting for CI and review, squash-merge, land on `main`. **Does not deploy.** |
| `/deploy` | The release boundary — see §1.3. |

Design choices baked in:

- **The changelog is the project's, written locally.** Claude writes the release's entry during `/deploy` by the project's own rule (`.claude/rules/project/changelog.md`); the kit holds no opinion on its content. Single-writer (`/deploy` only) eliminates duplicate entries. No `ANTHROPIC_API_KEY` secret, no runner. §2.3 / §2.4.
- **Version bump is local, not auto-on-merge.** See §1.3 — auto-bump-on-merge is a NEVER-restore anti-pattern.
- **PR title is the conventional-commit source.** Squash merge sets the squash commit = PR title; `commitlint` validates the **title only** (not branch commits — machine-generated PRs produce malformed branch commits with clean titles). The title drives the bump level. §3.1 / §3.1.
- **No persistent working branch.** After merge you're on `main`; next task gets a fresh descriptively-named branch. Branch-per-body-of-work is the entry model; kitmaintainer-handbook.md §3.2.

## 1.3 `/deploy` as a human-serialized release boundary

**`/merge` is not `/deploy`.** Multiple merges accumulate on `main`; a release ships everything since the last tag in one deliberate invocation.

`/deploy` does bump → changelog → tag → push → trigger-deploy in **one human-in-the-loop CLI run**, so the source-of-truth version field and the deployed artifact match **by construction**. The bump commit is **pushed directly to main** (require-PR off, the default — §1.1) — no release branch, no PR, no admin-merge; the bump commit + tag are the release record. Deploys are fired explicitly against post-bump HEAD — `aws codebuild start-build` under the `codebuild` backend, the fleet dispatched concurrently and polled together (§2.1). Full procedure in §2.1; trigger contract in §2.5.

**Why not auto-bump-on-merge** (the rejected pattern, NEVER restore):

| Failure | Cause |
|---------|-------|
| Pre-bump deploy | A push-to-main deploy ran parallel to the bump workflow and read `package.json` pre-bump → shipped wrong version. |
| Merge-vs-release lag | Tags landed after the merge on workflow scheduling; deploy fired on the bump commit, masking which change went live. |
| Adversarial commit-body parsing | Auto-bump scanning squash-commit bodies false-matched conventional markers / `BREAKING CHANGE` prose embedded in PR descriptions and upstream changelogs → wrong bump level shipped before a human could intervene. |

The lesson encoded throughout: **pipeline control signals read STRUCTURED metadata (commit subject line, `author.name`), never freeform body prose.** When a trap surfaces, fix the class, not the instance.

### Migration phase (gated, deploy step 1)

If a `MIGRATE_WORKFLOW` is configured, `/deploy` runs it **once, first, watched, and gated** before any app deploy fires — a real migration failure aborts the deploy before shipping app images against a half-applied schema. Solves two shapes:

- **Split-deploy monorepo** (e.g. a multi-app repo): the schema migration was duplicated inside all N app deploy workflows (no-op in the trailing N−1). Pulling it to one gated pre-step runs it exactly once.
- **Migrate-only repo** (a DB-maintenance service with no app artifact): `MIGRATE_WORKFLOW` set + `DEPLOY_WORKFLOWS` empty → deploy migrates with zero app workflows.

The migrate workflow body is project-owned and MUST exit 0 on a no-op and non-zero only on genuine failure (the orchestrator gates on run conclusion). **Never blanket `|| true`** — trap a specific no-op signal and re-raise everything else. Forward-only migrations keep old and new code compatible with the same schema (add column → use column → later remove column). See §2.1 "Migration phase" + the no-op-tolerant reference pattern.

## 1.4 Quality + security tools

| Tool | Role | Why |
|------|------|-----|
| **Biome** (CI lint) | Lint-only (formatter disabled), `recommended` preset. The kit owns `biome.base.json`; a project's `biome.json` extends it and adds its own plugins and settings. The base turns on `noConsole` for application code (tests, `scripts/`, `infra/`, config files, the server entry and the token checker's project checks exempt) and carries the kit's GritQL plugins in `biome-plugins/`: a server-function handler not wrapped in `logFailures`, an `innerHTML`/`outerHTML` assignment, `new Function`, an emoji used as an icon in JSX, and an iframe sandbox allowing scripts. | AI-authored JSX omits a11y patterns (training data omits them); `any` blinds the type info AI reasons from. Formatter off because a 100%-AI codebase has no human formatting concern and enabling it produces a giant normalization diff. Fix violations in source, suppress only as last resort (constitution §XIII). |
| **Semgrep CE** (CI SAST) | `--config auto`, ~10s. Mandatory `.semgrepignore`. | Free, 1000+ rules. The ignore file is mandatory, not optional — generic secret-regex rules false-match base64 runs inside binary assets (PDF/EPS) and time out CI per file. Ship it with Semgrep, don't wait for the incident. §3.2. |
| **Gemini Code Assist** (advisory PR review) | Inline + summary on every PR, free for private repos. Triage via `/triage`. | Independent model family (most distinct second opinion from Claude). Reads `.claude/rules/*.md` + `.gemini/styleguide.md` as review context — cites constitution rules unprompted. Catches the structural-diff-defect class; complements (does not replace) tests. `/triage` walks its findings; config in §3.7. |
| **Dependency pass** (`dependency-triage` skill) | `npm audit` + `npm outdated` on a fixed weekly day; updates made on a branch and landed through gitflow. No bot opens PRs. | Every update gets the full suite, the build gate and review like any other change. The pass takes a version only past its cooldown (patch 3d / minor 7d / major 30d), sitting out the 48–72h window where supply-chain attacks get caught and the bad version yanked — a security fix included. §3.3. |
| **Dependency policy** (`project-documentation/dependency-policy.md`) | One page: severity→timeline table, who owns it, exceptions with review dates, the build-graph list, and the weekly pass. | A pass with no written timelines and owners has no answer to "who acts on this, and by when". Synced `merge` mode: the owners, alerts, timelines, exceptions, build-graph, pass-log and project-notes regions are each client's own. §3.5. |
| **dep-alignment** (CI gate, Node-only) | Fails a PR if any shared dependency is declared at more than one version across workspaces. Node-gated in `ci.yml`, no-op on single-package / Python-only repos. | A monorepo runs ONE stack; cross-app version skew causes "works in one app, breaks in another" outages a bump to one workspace's manifest creates when the others are left behind. Reads `package.json` only, no install. §3.6 / dependency-management.md. |
| **knip** (CI gate, Node-only, per project) | Fails a PR on unused files, exports, types and dependencies, and on imports of packages a workspace never declares. One kit-owned `knip.config.ts`; the project turns the gate on with `KNIP_GATE`. | AI-written code accretes exports, files and dependencies nothing uses, and every one is context the next change reads as live. Neither the type-checker nor Biome sees across workspaces. §3.9. |

**Rejected, and why** (terse — empirical, not theoretical):

| Rejected | Why |
|----------|-----|
| CodeRabbit (Pro or free-CLI) | Pro's one paid-worthy feature (cross-file code-graph) is made redundant by constitution §XIV (every signature change updates all callers in the same edit). Free tier degrades to summary-only post-trial + manual CLI invocation. |
| Sourcery | Paid, yet missed defects the free options caught; high false-positive rate; broken-on-push re-review; bundled security scan duplicates `npm audit`. |
| Snyk | Redundant with `npm audit` + the dependency pass + `/deploy`'s vulnerability check + Semgrep at small-shop scale. Upgrade path is a 5-seat-minimum cliff. |
| Socket.dev | Zero unique signal above `npm audit` on a clean codebase; free tier truncates the dep tree; adds per-release triage cost. |

**CI (`ci.yml`) runs every check that can tell, and fails rather than passing unlooked.** A `detect` job names the stacks present and notes the ones it skips. GitHub bills each job by the minute, rounded up, so the Node checks that finish in seconds run as steps of one `node-checks` job — `dep-alignment`, `workspace-tiers`, `stack-standard`, `check-types`, `biome`, the design checks and `knip`. Each step runs even when an earlier one failed, so one run reports every failure, and any failed step fails the job. Both Node jobs cache the installed `node_modules` — the root's and each workspace's — keyed on the runner's OS and architecture, the exact Node version, `package-lock.json` and every `package.json`; an exact hit skips `npm ci` but still runs the project's own install scripts (`preinstall`, `install`, `postinstall`, `prepare`, in the root and every workspace), since what they generate can live outside `node_modules`; a miss runs `npm ci` and saves the result. The `check-types` step applies when `package.json` declares `check-types` or the repository has TypeScript sources (`.ts`, `.tsx`, `.mts`, `.cts` outside `node_modules`, `.claude` and `dist`; the kit's `knip.config.ts` does not count) — then a missing script fails it; otherwise it passes saying check-types does not apply, and the commit gate does the same. In a repository that declares workspaces, the root script is `"check-types": "node scripts/check-types.mjs"`: it runs each workspace's own `check-types` script concurrently, one per CPU at most, prints a failing workspace's output whole, says how many workspaces it checked, and fails when any failed — or when none declares the script, a declared workspace's `package.json` cannot be read, or a workspace glob matches nothing. The design-checks step runs `lint:tokens` and `lint:design` whenever `design.md` exists at the repository root, and a missing script fails it. The `vitest` job always runs a declared `test` script; without one it fails when the root package or a workspace holds a vitest config or a `*.test.*` / `*.spec.*` file, and otherwise passes saying it does not apply — tests inside a nested directory with its own `package.json` that is no workspace belong to that package. When the repository has `*.integration.test.ts` files other than development tests (`*.dev.integration.test.ts`, never in the full suite), the integration tests must run: the job fails when a key `test/project.ts` declares in `envKeys` has no repository secret, naming it, and fails when the integration project did not run, because it would otherwise drop out and the run pass green. The full suite runs once per code fingerprint (`code-fingerprint.mjs` in the gitflow skill — the tree with comments and whitespace left out of TypeScript and JavaScript, Markdown, `project-documentation/` and the design judge's ledger left out altogether, every other file byte for byte), taken of the checked-out commit: the PR merged into `main`, the code the suite tests. Every run records its result on the PR's head commit as the `full-suite` commit status, success or failure, whose description carries that fingerprint; when an earlier commit of the same PR has a `full-suite` success on the same fingerprint, the job skips `npm test` and posts a success "carried forward from <sha>". A commit that only rewords comments re-runs nothing, and a PR whose `main` moved has a new merge result, so a new fingerprint, and runs again. The job needs `statuses: write`; a record that cannot be posted warns. Under `TEST_RUNNER` `aws` the job runs `npm test -- --project unit` instead, requires no repository secrets, records nothing, and says so: the project's CodeBuild test project runs the full suite and reports `full-suite` (§1.6). The `python` job typechecks from the repository root whenever a root `pyproject.toml` or `pyrightconfig.json` exists, with the commit gate's choice of checker — pyright, else mypy — and fails on any error. Pyright is the stack manifest's pin (`pyright`, `installedBy: ci`), installed over any version the project declares; the commit gate runs the pyright installed locally and warns when it differs from the pin. The `knip` step runs knip when `KNIP_GATE` is `"true"`, passes with a notice when the project has decided against the gate, passes with a warning while the key is undecided, and fails on any other value (§3.9). The `project` job holds the repository's own CI steps in its `project-steps` region, which sync carries across kit updates; `detect` skips it while the region holds only the kit's placeholder step.

**Revisit threshold for the rejected dep-security tools:** a real supply-chain incident slipping through the dependency pass + cooldown + `/deploy`'s vulnerability check + Semgrep. The kit's cross-file caller analysis (what paid review vendors charge for) is handled in-house by constitution §XIV at edit time.

## 1.5 Testing model

**Philosophy:** test real code against real data. Mocks only where unavoidable (auth — a session concern, not business logic). Priority on logic that produces predictable, verifiable output where a silent change ships wrong results — not "feel-good" coverage.

| Tier | Tooling | What | Gate |
|------|---------|------|------|
| Unit | Vitest | Pure functions with complex, predictable output (pricing math, packing algorithms, financial totals). Synthetic fixtures, in-memory. | CI hard gate |
| Integration | Vitest (`integration` project) | Real server functions against a real database — on PostgreSQL an **ephemeral branch**, one per run, forked copy-on-write from production and deleted after; on SQL Server the development database. Each test runs in an always-rolled-back transaction (`dbTest`), so tests run in parallel. Three kinds, told apart by file name: primary-route and risk tests make up the full suite; development tests run only at `/commit` and `/ship-main`, while their code changes (testing.md §3). | CI hard gate (CodeBuild under `TEST_RUNNER` `aws`, §1.6) |
| Migration-during-PR | drizzle-kit in `globalSetup.ts` | A PR's pending migration runs once against the prod-schema branch before tests — the same drizzle-kit migrate that the deploy's migration build runs against production, validated in the same CI pass. | CI hard gate |
| E2E | Claude + `agent-browser` | Standalone `/e2e` **manual verification** — see below. | NOT a hard gate |

**Why real DB branches over mocks:** mocks drift from real database behavior — the exact failure the model is meant to catch. A branch is a copy-on-write clone of prod schema + data; tests insert/update/delete freely, prod is never touched. External services follow the same "real not mock" rule: Stripe Test Mode (real Stripe, no money — not a mock) and Mailpit (real SMTP capture) rather than network interception that drifts.

**E2E is a manual verification, not a hard gate (current reality).** The model is **Claude-as-intelligent-tester**: Claude drives `agent-browser` (via Bash, never MCP — MCP pollutes context with browser state) through plain-English flow files. Failure is **behavioral** — if Claude can't complete a flow (blank page, broken button, 404, hydration crash), that's the test. No `.spec.ts`, no test runner, no committed selectors. Flows are run by the `/e2e` skill and written + maintained by a companion `/e2e-author` skill (flow-file format + the agent-browser recipe library).

| Decision | Rationale |
|----------|-----------|
| NOT scripted Playwright/Cypress in CI | Maintenance tax: selectors break on every UI change; ~full-time job at scale; unrealistic for a small team. Infra (containerized app + branch + secrets) is significant and not load-bearing at this scale. |
| Manual verification, not hard gate | Cloud sessions can't run `agent-browser`, so a hard gate would be impassible. `/e2e` is a standalone command the user runs when they want it — it is not wired into `/merge`. Flow files declare `triggers:` globs; the `/e2e` skill scopes which flows run by intersecting with the current diff (docs-only diff → zero flows). |
| Behavioral failure detection | Tests the real stack (real Stripe test mode, real DB branch, real auth, real runtime) — catches the "all functions work but the page doesn't render" class scripted unit/integration tests miss. |
| Paired with production monitoring | Because E2E is a manual verification not an enforced barrier, Sentry + UptimeRobot provide post-deploy catch-up. |

Structured assertions are added by **accretion** — only when a specific failure class keeps slipping through does that step get codified as a structured `agent-browser eval` check. Default is behavioral. testing.md §2.

## 1.6 Where the full suite runs, and the assurance level

Two project settings shape the full suite's path, both in `.claude/sync-substitutions.json` and resolved by the gitflow skill's `settings.sh`, which fails naming the key and the file on a value outside its set.

**`TEST_RUNNER` — where the full suite runs.** Layered: the kit default, then the project's value, then a developer's own `TEST_RUNNER=` line in `.env`, most specific wins. CI reads the project's value only.

| Value | The full suite on a PR | `/deploy` with no recorded pass on `main`'s exact code |
|---|---|---|
| `github` (the default) | `ci.yml`'s `vitest` job, recorded as the `full-suite` commit status carrying the code fingerprint (§1.4) | Runs it on the deploying machine |
| `aws` | The project's CodeBuild test project, `<CODEBUILD_PROJECT_PREFIX>test`, started by the repository's PR webhook through the AWS–GitHub connection, running the kit's `infra/codebuild/buildspec-test.yml`. It reports the `full-suite` check to the PR, and records the fingerprint as the build's exported `FULL_SUITE_FP`. The `vitest` job runs the unit tests only, and says so | Starts a build of the test project on `HEAD` with the deploy-trigger key and waits for it |

A project picks `aws` for fewer GitHub minutes, less dependence on GitHub, or a database on a private network that only a build inside the account can reach. It needs `CODEBUILD_PROJECT_PREFIX`, `AWS_REGION` and the deploy-trigger key whatever `DEPLOY_BACKEND` is, the key's extra grants (`new-project-setup.md` §7c), and the test project itself (`infrastructure.md`, "The full suite in CodeBuild").

Under `aws`, `/deploy` finds a pass by reading the test project's newest 100 builds for a `SUCCEEDED` one whose `FULL_SUITE_FP` is `HEAD`'s fingerprint, then the GitHub statuses, so a pass CI recorded before the move still counts. A build carries a pass forward the same way: an earlier `SUCCEEDED` build on the same fingerprint, and the suite does not run again. Whichever commit a build tests, a pass is trusted only on a matching fingerprint, so what the build tests changes how often a pass is reused, never whether a wrong one is trusted.

**How a PR build behaves:**

- A PR webhook build tests the PR's head commit, not its merge into `main`; its pass matches `main` after the squash merge when the branch held `main`'s latest commit.
- The CodeConnections connection the build clones through also posts its status to the PR, with no further setup.
- The PR shows that status under the `buildStatusConfig` context exactly as configured, `full-suite`.

**`ASSURANCE_LEVEL` — how much the gates refuse rather than warn.** Project only; no `.env` layer, because the level is the project's commitment.

| | `assist` (the default; one- and two-person shops) | `strict` (a project that must evidence its controls, e.g. ISO 27001) |
|---|---|---|
| `/ship-main` | Any change, behind the local gates | Docs only — `project-documentation/` and Markdown; anything else refused (exit 16) |
| `/deploy` | No recorded pass → the suite runs where `TEST_RUNNER` points; `INTEGRATION_DEPLOY_OFF` can excuse it | No recorded pass → a CodeBuild test build under `aws`, a refusal under `github` (exit 26); the suite never runs on the deploying machine, and `INTEGRATION_DEPLOY_OFF` excuses nothing |
| `/open-pr` | An app with no current primary-route tests is a warning | The same is a refusal (exit 16), and so is a check that could not run |
| GitHub | Nothing required (§1.1) | A ruleset on `main` requiring the `full-suite` check (§1.1, `new-project-setup.md` step 3) |

---

# Part 2 — Deploy

## 2.1 `/deploy` procedure (direct-push to main)

> **`/deploy` pushes the version bump DIRECTLY to `main`** — no release branch, no PR, no admin-merge. It reuses the same direct-to-main mechanism as `/ship-main` (`.claude/commands/ship-main.md`). The bump commit + tag ARE the release record. This works because the pipeline uses no branch protection and `main` does not require a PR (§1.1, new-project-setup.md step 3). No command admin-merges: `/deploy` direct-pushes the bump, and `/sync-dev-kit` does no git at all (it stamps the lockfile and leaves the synced files for the user to land via `/ship-main`). So `enforce_admins: false` is not required by anything.

`/deploy` is the **human-serialized release boundary**: bump and deploy fire in one invocation, in order, so the source-of-truth version and the deployed artifact match by construction — no skew. The bump commit lands on `main` moments before the deploy is dispatched; the deploy reads the just-bumped source. (See §2.6 for why auto-bump-on-merge is forbidden.)

File: `.claude/skills/gitflow/scripts/deploy.sh`. Slash command spec: `.claude/commands/deploy.md`.

**Procedure:**

1. **State gates** (refuse to run if any fail):
   - On `main`, or detached exactly at `origin/main` — a worktree `/merge` kept to deploy from, which `/deploy` removes once the release ships
   - Working tree clean
   - Local `main` == `origin/main` (no stale local; nothing un-pushed)
   - HEAD's required check-runs are not `failure` / `timed_out` / `cancelled`
   - At least one commit since the last `v*.*.*` tag
   - No high or critical npm vulnerability with a fix past `dependency-policy.md`'s window without a current exception (`vulnerability-check.mjs`) — a warning under `ASSURANCE_LEVEL` `assist`, a refusal (exit 27) under `strict`, which also refuses when the check could not run (§3.3)
   - The full test suite passes on the exact code on `main` — run only when that code has no passing record. `deploy.sh` takes `HEAD`'s code fingerprint and looks for a `full-suite` success carrying it: on `HEAD`, on every commit since the last tag, and on the head commit of every PR merged since then (`commits/<sha>/pulls`). Under `TEST_RUNNER` `aws` it reads the CodeBuild test project's builds first (§1.6). Found → it names the pass it trusts and runs neither the suite nor the integration preflight. Not found, or the record unreadable → it runs the suite where `TEST_RUNNER` points: on the deploying machine, or a CodeBuild test build on `HEAD` it waits for. The question is only "has this exact code passed the full suite"; how the code reached `main` — a `/ship-main` commit, a merge after `main` moved — changes the answer only by changing the code. `INTEGRATION_DEPLOY_OFF` still turns the run off, except under `ASSURANCE_LEVEL` `strict`, where no pass and no CodeBuild runner is a refusal

2. **Bump-level inference** (Claude does this in `/deploy` Step 2 before invoking the script):
   - Scan SUBJECT lines of commits since last tag
   - `<type>!:` or `BREAKING CHANGE:` footer → major
   - `feat(...):` → minor
   - `fix(...):` / `perf(...):` / `refactor(...):` → patch
   - `chore(...):` / `docs(...):` / `test(...):` / `style(...):` / `ci(...):` / `build(...):` → patch (Option B — chore counts as a release)
   - Highest wins. NEVER skip the bump when there are commits to deploy.

3. **Changelog entry**, when the project has a changelog rule (`.claude/rules/project/changelog.md`): Claude writes the entry the rule describes as a patch to `changelog.md` — §2.4. No rule, no entry.

4. **Script execution** (`deploy.sh --level <patch|minor|major> [--changelog-patch <file>]`):
   - Among the state gates, before anything is bumped: the patch must change only `changelog.md` and apply (`git apply --check`), or the script stops at exit 14 with nothing changed
   - `npm version <level> --no-git-tag-version` (Node) or `sed` rewrite of `version = "x.y.z"` (Python)
   - `git apply` the changelog patch, when there is one
   - Commit the bump (and the changelog) ON `main` as `🚀 release: v<NEW>` (`--no-verify`; validation already ran)
   - **Push `main` directly** to origin. A rejected push — require-PR still on, or `origin/main` advanced since the state gate — stops the script with exit 11 before anything is tagged; the release commit stays local, one ahead of `origin/main`, and is undone before `/deploy` runs again. The bump commit + tag are the release record — no release branch, no PR, no admin-merge.
   - `git tag v<NEW> <bump-sha>` and `git push origin v<NEW>` (tags aren't gated by `branches/*` protection rules; tag-protection rules are separate and only need configuration if cross-account tag pollution is a concern)
   - **Migration phase (if `MIGRATE_WORKFLOW` is set):** dispatch the migration — `aws codebuild start-build` on the migrate project under the default `codebuild` backend, `gh workflow run <migrate-wf> --ref main` under `github` — then watch it to completion **gated**: a real migration failure aborts the deploy here (exit 18 trigger / 19 run) BEFORE any app deploy is dispatched. Always watched, even under `--no-watch` (that flag only governs the app-deploy watch). Deploying app images against a failed/half-applied schema is the failure mode this gate exists to prevent. **Skipped entirely** when `MIGRATE_PATHS` is set and `git diff --name-only <last-tag>..HEAD -- <MIGRATE_PATHS>` is empty (no migration files changed since the last deploy) — no build is started. See the **Migration phase** subsection below.
   - For each service in `DEPLOY_WORKFLOWS` (resolved via the per-project `.claude/sync-substitutions.json`; falls back to `deploy.yml` if unset AND no `MIGRATE_WORKFLOW`), dispatch its deploy against post-bump HEAD — `aws codebuild start-build` on `<CODEBUILD_PROJECT_PREFIX><service>` under `codebuild`, `gh workflow run <wf> --ref main` under `github`. A migrate-only repo (`MIGRATE_WORKFLOW` set, `DEPLOY_WORKFLOWS` empty) stops after the migration phase — no `deploy.yml` fallback.
   - Watch the deploys (unless `--no-watch`): under `codebuild` the fleet is polled together and every build's status is reported before a failure exits; under `github` each run is watched in turn with `gh run watch`.

5. **Reporting**: success → report `v<NEW>` + the build (or workflow run) URL. Failure modes (state gates, bump, push, tag push, deploy dispatch, deploy build, migration trigger/run) all exit non-zero with specific codes — Claude surfaces the code + stderr and stops. Exits 18 (migration trigger failed) / 19 (migration run failed or run-id unresolved) abort before any app deploy.

**What `/deploy` does NOT do:**
- Does NOT run a CI, lint, typecheck or build pass — those gates already fired on the merged feature PRs, and `/merge` owns the production build gate while the PR is still open. A `/ship-main` commit reaches `/deploy` with no gate by design.
- Does NOT open a release PR or admin-merge anything — the bump commit pushes straight to `main` (require-PR off, the default).
- Does NOT auto-bump on every feature-PR merge (the bot-PR pattern caused version-skew; see §2.6).
- Does NOT decide anything about a changelog's content — that is the project's rule.

**`/sync-dev-kit` does NO git in the project.** Sync only applies the accepted kit updates to the working tree and stamps the lockfile — it does not commit or push. The synced files are left uncommitted; the user lands them with `/ship-main` (or `/commit`). Committing is gitflow's job, not sync's — see kitmaintainer-handbook.md §9.4.1.

**Migration audit when adopting direct-push deploy:** `/sync-dev-kit` brings `deploy.sh` (direct-push, no release branch / PR / admin-merge) + `commands/deploy.md`. Consumer-side checks:
1. Confirm `main` does not require a PR (the default — pipeline.md §1.1). With require-PR on, the direct push to main is rejected.
2. Confirm `.commitlintrc.json` includes `"release"` in `type-enum` (the `🚀 release:` subject still flows through the bump-level scan).
3. Confirm every name in `DEPLOY_WORKFLOWS` has a dispatch target: under `codebuild`, a CodeBuild project named `<CODEBUILD_PROJECT_PREFIX><service>`; under `github`, a workflow whose ONLY trigger is `workflow_dispatch:` (§2.5) — push-to-main and tag-push triggers would double-fire.

**Split-deploy consumers (`DEPLOY_WORKFLOWS` substitution).** The substitution lives in `.claude/sync-substitutions.json` (runtime-read by `deploy.sh` via `jq`, NOT placeholder-substituted into any kit template). Format: space-separated workflow filenames, e.g. `"deploy-shop.yml deploy-dealer.yml"`. Behavior:
- Empty / missing → `deploy.sh` falls back to `deploy.yml`.
- Populated → `deploy.sh` dispatches every listed service: concurrently under `codebuild`, one watched run at a time under `github`.
- Bare service names on the command line (`/deploy worker`) or the repeatable `--workflow <name>` flag override the substitution for one invocation — useful for re-firing a single service after a partial failure.

**Migration phase (`MIGRATE_WORKFLOW` substitution).** A single workflow that `/deploy` runs as **step 1** — once, before any app deploy, watched to completion and gated. Solves two problems: (a) in a split-deploy monorepo, the schema migration was duplicated inside all N app deploy workflows (no-op in the trailing N−1, but present "in case one runs alone"); pulling it to a single gated pre-step runs it exactly once; (b) a DB-only repo (no UI / no app artifact — e.g. a service that maintains a database for a legacy app) can `/deploy` to migrate with zero app deploys.

- Substitution lives in `.claude/sync-substitutions.json` (runtime-read by `deploy.sh` via `jq`, NOT placeholder-substituted). A single `migrate.yml`-shaped name: under `codebuild` it maps to the migrate project by prefix (or `CODEBUILD_MIGRATE_PROJECT`), under `github` it is the workflow filename. `--migrate-workflow <file>` CLI flag overrides it.
- Empty / missing → no migration phase (any migration stays inline in the app deploy workflows).
- Set → `deploy.sh` dispatches it and waits for it to finish. Real failure → exit 19, deploy aborts before any app deploy.
- `MIGRATE_WORKFLOW` set + `DEPLOY_WORKFLOWS` empty → **migration-only deploy** (no `deploy.yml` fallback). This is the DB-maintenance-repo shape.
- Migration is **never invoked on its own** — there is no `/migrate` command. It exists only as deploy's first phase (you would never migrate without deploying). The migrate project (or, under `github`, the migrate workflow's `workflow_dispatch:` trigger) is purely the mechanical hook `deploy.sh` uses to fire it.

**Migration-skip (`MIGRATE_PATHS` substitution).** The migration *step* is already idempotent (drizzle-kit skips applied migrations), but dispatching it at all costs ~2 min — build boot + `npm ci` just to reach a no-op. `MIGRATE_PATHS` lets `deploy.sh` decide *locally, before starting any build* whether the migration is worth dispatching.

- Space-separated git pathspec(s) naming where migration files live (drizzle: `apps/shared/src/db/migrations`; Prisma: `prisma/migrations`; Alembic: `alembic/versions`). **Multiple paths supported** — a repo with several databases lists every migration dir; the workflow fires if *any* changed. Runtime-read from `.claude/sync-substitutions.json`; `--migrate-paths <path>...` overrides.
- Before firing `MIGRATE_WORKFLOW`, `deploy.sh` runs `git diff --name-only "$LAST_TAG"..HEAD -- $MIGRATE_PATHS`. **Empty → skip the workflow entirely** (nothing to apply). Non-empty → fire as normal.
- **The reference is `LAST_TAG` — the PREVIOUS deploy's tag, captured at the state gate before this run creates its own tag.** This is load-bearing: a fresh `git describe` at the migrate step would return *this run's* just-pushed tag, making the diff empty every time → always-skip (silently broken). Never recompute it.
- Empty / missing `MIGRATE_PATHS` → **no skip; the workflow always fires**. The skip is strictly opt-in per project.
- **Safe under the failed-migration recovery model.** If a prior deploy's migration failed, that deploy's tag still exists → re-running `/deploy` stops at the "no commits since tag" gate, forcing the documented manual recovery (which applies the migration); the migrate workflow stays idempotent as the backstop. The only way to skip a genuinely-pending migration is to actively ignore a failed deploy and force past its abort — operator error, not a design hole. `git diff` failure → exit 20 (fail-loud, never skip on an errored check).
- Does **not** reorder anything: the bump/tag block stays before the deploy, exactly as it must (every build runs from post-bump HEAD, so the version it carries is the bumped one). The skip is a guard in front of the migrate trigger, nothing more.

**Dispatch backend (`DEPLOY_BACKEND` substitution).** Which compute `/deploy` dispatches to. **`codebuild` is the default and the stance.** It starts AWS CodeBuild projects via `aws codebuild start-build`, so everything that touches AWS runs on AWS compute — no workflow holds an AWS credential, and the only remaining GitHub dependency is the git clone. `github` fires GitHub Actions workflows via `gh workflow run`, and stays in the script because a repo deploying somewhere with no AWS account behind it has nowhere to put a build project.

Two more values exist so a project can state the truth rather than be read as an unprovisioned `codebuild`. **`custom`** means the project DOES deploy, by a procedure `/deploy` does not dispatch — an SSH push to a box, a hosting provider's own CLI, a hand-run script. **`none`** means it does not deploy at all; the kit itself is the example. Both stop `deploy.sh` at exit 2 before any bump, commit or tag, so nothing is released and the message says which of the two it was.

The key answers exactly one question — what else must be set — and nothing more. `codebuild` needs the `aws` CLI, `CODEBUILD_PROJECT_PREFIX` and `AWS_REGION`; `github` needs `gh` and real `workflow_dispatch:` workflows; `custom` and `none` need nothing. That is why `custom` is not split by transport: the shape of a bespoke deploy belongs in the project's own deploy script and its rule under `rules/project/`, where it can actually be run, not in a config value that only ever gets compared for equality.

- **`DEPLOY_WORKFLOWS` stays the single service list on both dispatching backends.** Under `codebuild` a filename maps to a project by `CODEBUILD_PROJECT_PREFIX` — `deploy-worker.yml` with prefix `myapp-deploy-` is project `myapp-deploy-worker`. There is deliberately no second list to drift out of step with the first. `CODEBUILD_MIGRATE_PROJECT` names the migration project when it does not follow that pattern.
- **The backend is read from a per-consumer substitution, never sniffed from the repo.** A release boundary must not guess where it is shipping from. An unset or empty key lands on `codebuild` and then fails loud (exit 2, before any bump) if the project has not provisioned for it — it never silently ships through the other backend.
- **Under `codebuild` the fleet is dispatched concurrently and polled together**, where `github` watches each run in turn — a six-service release costs the slowest service rather than the sum of all six. A single non-`SUCCEEDED` build fails the release (exit 13), and every build's status is reported first so one broken service does not hide the others'.
- **The migrate gate is identical on both dispatching backends:** watched to completion, a real failure aborts (exit 18 trigger / 19 run) before any app ships.
- `codebuild` requires the `aws` CLI (exit 8 without it) and `CODEBUILD_PROJECT_PREFIX` (exit 2 without it). Any other value for the key fails loud with exit 2 — before any bump, tag or push.

**The migrate-build body contract (project-owned).** The kit owns the *orchestration*; the migration's *body* — the migrate buildspec under `codebuild` — is project-specific (the kit ships none — deploys aren't generalizable). The body MUST:

1. Run the project's migration command against the **production** database (e.g. `drizzle-kit migrate` with the prod `DATABASE_URL` read from Parameter Store by the CodeBuild service role). Run it standalone — `drizzle-kit migrate` needs only the DB URL and the migration files, not a running app container. On Neon, read the **direct** (non-pooled) endpoint: the pooler runs in transaction mode and does not hold the session-level advisory lock drizzle-kit takes, so a pooled URL can half-apply a migration instead of failing cleanly. Validate the value's shape before using it, and never echo it.
2. **Exit 0 on a no-op** (no pending migrations) and **non-zero only on a genuine failure.** `drizzle-kit migrate` is idempotent and on the documented happy path exits 0 when there's nothing to apply — but verify your `drizzle-kit` version's actual no-op exit behavior, because the orchestrator gates purely on the build's conclusion: a spurious non-zero will (correctly, per the contract) abort the deploy. If your command false-fails on no-op, trap it in the command rather than letting the build report failure:

   ```yaml
   # buildspec reference pattern — adapt the no-op signal to YOUR command/version (verify first)
   build:
     commands:
       - |
         if ! out=$(npm run db:migrate 2>&1); then
           # only swallow the verified no-op signal; re-raise everything else
           if printf '%s' "$out" | grep -qiE 'no (pending )?migrations|nothing to (migrate|apply)|already applied|up to date'; then
             printf '%s\n' "$out"; echo "no pending migrations — treating as success"
           else
             printf '%s\n' "$out" >&2; exit 1
           fi
         else
           printf '%s\n' "$out"
         fi
   ```

   Do NOT blanket `|| true` the migration — that swallows real failures and defeats the gate. The trap must match a *specific* no-op signal and re-raise anything else.

See `commands/deploy.md` for the full slash-command spec.

## 2.2 Version bump semantics

Applied at `/deploy` time across the SUBJECT lines of all commits since the last `v*.*.*` tag. Highest match wins.

| Subject pattern | Bump |
|-----------------|------|
| `<type>!:` or `BREAKING CHANGE:` footer | major |
| `feat(...):` | minor |
| `fix(...):`, `perf(...):`, `refactor(...):` | patch |
| `chore(...):`, `docs(...):`, `test(...):`, `style(...):`, `ci(...):`, `build(...):` | patch (Option B — chore counts as a release) |
| Anything else | patch |

Option B intentionally treats `chore` as patch-bumping. Rationale: `chore(deps): bump foo` IS a release-worthy change — the deployed artifact has new dependencies. Skipping bump on `chore` would ship a new artifact under an unchanged version, breaking version-as-build-identity.

NEVER skip the bump when there are commits to deploy. "Deploy + no version change = lie."

## 2.3 Changelog ownership (single writer = `/deploy`)

**`changelog.md` has exactly one writer: `/deploy`.** No CI workflow, no `changelog.yml`, no per-PR entries on feature branches. `deploy.sh` applies the release's entry in the release commit pushed directly to `main`.

**The content is the project's.** Who reads the changelog, what goes in, how an entry reads, what heads it and where it sits are set by the project's rule in `.claude/rules/project/changelog.md`, which loads when `changelog.md` is read. The kit holds no opinion on any of it. A project with no rule gets no changelog: its releases still ship, the release commit carrying the bump alone.

**Why single-writer.** Feature-PR scripts do not touch `changelog.md` at all — `deploy.sh` is the only script taking a changelog argument. A single writer is what keeps duplicate entries out.

- `/open-pr` does not write to `changelog.md`. It pushes the branch and creates the PR, full stop.
- `/merge` does not write to `changelog.md`. It squash-merges the feature PR.
- `/deploy` is the only command that touches `changelog.md`. The entry covers every commit since the last tag — typically multiple feature PRs grouped into one release.

## 2.4 The changelog patch (not a workflow)

Changelog writing is NOT a GitHub Action. Claude writes the entry locally during `/deploy`, and `deploy.sh` lands it.

**Procedure (`/deploy`):**
1. `/deploy` reads `.claude/rules/project/changelog.md`. With none, it skips to the release with no patch.
2. Claude reads `changelog.md`, writes the release's entry into a temporary copy as the rule says — the new version is known from the bump level — and diffs the copy into a unified patch carrying only the new lines (`commands/deploy.md` Step 3).
3. Claude invokes `deploy.sh --changelog-patch <file>`.
4. Among its state gates the script checks that the patch changes only `changelog.md` and applies; a patch that fails either stops the deploy at exit 14 before anything is bumped. After the bump it applies the patch, commits both as `🚀 release: v<NEW>` on `main`, and pushes `main` directly (§2.1).

**Why a patch, not an edit in the tree.** `deploy.sh` refuses a dirty working tree (exit 4) before it bumps, and the bump and the entry must land in the one release commit that is tagged — and stay local together when the push is rejected (exit 11). A patch keeps all three, and carries only the new lines however long the changelog grows.

## 2.5 Deploy trigger contract (MANDATORY)

**A deploy starts only when `/deploy` dispatches it.** Nothing about a push, a tag, a merge or a schedule may start one.

- **`codebuild` (the default):** every deploy and migrate CodeBuild project has **no source webhook and no schedule**. `deploy.sh` starts it with `aws codebuild start-build` against post-bump `main`.
- **`github`:** every deploy and migrate workflow's ONLY trigger is `workflow_dispatch:`. `deploy.sh` fires it with `gh workflow run <wf> --ref main`.

```yaml
on:
  workflow_dispatch:
```

**Why dispatch ONLY:**

A trigger on tag push double-fires: `/deploy` creates the tag AND dispatches the deploy, so a tag-triggered build runs twice.

A trigger on push to `main` reintroduces the pre-bump race (the deploy reads `package.json` before the bump) and makes *every* `/merge` ship, not just the merges the user intends as a release. `/merge` is not `/deploy` (§2.1).

**The contract:**

```
/merge       → squash commit lands on main           → NOTHING fires
/merge       → squash commit lands on main           → NOTHING fires
/deploy      → bump + tag + push + dispatch          → each deploy fires once
                                                        against post-bump HEAD
                                                        with correct version
```

Multiple merges between deploys are normal. The deploy ships everything since the last release tag in one bump.

**What goes inside the deploy is consumer-specific** — build, ECR push, host rollout, verification. The kit ships no deploy buildspec or `deploy.yml`, only this contract and the body pattern in §2.7.

**Audit when adopting `/deploy`:** a CodeBuild project with a webhook or an EventBridge schedule attached, or a workflow with any of these, must lose it:

- `on: push:` (any branches or tags)
- `on: schedule:`
- `on: workflow_run:`
- `if: !contains(github.event.head_commit.message, 'chore: bump version')` — dead code under dispatch-only; remove it

If the deploy does anything that needs a "fire automatically on X" hook, that work belongs somewhere else, not in the deploy.

## 2.6 Anti-pattern: never auto-bump the version on merge

Version bump + tag live in the local `/deploy` command (§2.1), never in a CI workflow or a release-bot. Do NOT introduce auto-bump-on-merge — a `version-bump.yml` workflow or a release-bot PR. It fails three ways:

- **Version skew** — the bump trails the feature merge by a cycle, so the version on `main` doesn't match the deployed code.
- **Pre-bump deploys** — a push-triggered deploy races the bump workflow and ships the wrong version.
- **Adversarial body parsing** — scanning commit *bodies* for `BREAKING CHANGE` / conventional markers false-matches prose embedded in PR descriptions. Pipeline control signals read STRUCTURED metadata (commit subject, `author.name`), never freeform body text.

## 2.7 Deploy buildspec body pattern (build → push → roll out)

The kit ships no deploy buildspec — deploy targets vary per project — so each consumer authors its own, dispatched only by `/deploy` (§2.5, §2.1).

**One deploy buildspec per project, one CodeBuild project per service.** Every service's project points at the same `infra/codebuild/buildspec.yml` and sets its own environment variables (service, image name, Dockerfile, SSM path, health port). A change to the build shape is made once; each service still fails in isolation.

Body shape:

- **`install`** — the session-manager-plugin (the rollout reaches the host through SSM), and a `docker buildx` builder.
- **`pre_build`** — assert the ECR repository and its lifecycle policy exist (§2.7.1, `new-project-setup.md` §7a), verify the client build-time variables (`infrastructure.md`), log in to ECR.
- **`build`** — `docker buildx build --target production`, pushed tagged with the release version (`v<package.json version>`) and the short sha, with a registry build cache. A version already in the registry is deployed, not rebuilt; with immutable version tags that is what lets a failed deploy be re-run. Base images come from the ECR Public mirror (`infrastructure.md`).
- **`post_build`** — reach the host by **instance id** over SSH with an `aws ssm start-session` `ProxyCommand` (no inbound `:22`), take a host-side `flock` so concurrent service rollouts serialize, `docker compose pull <service>` then `docker compose up -d --force-recreate --no-deps <service>` with `IMAGE_TAG` set to the release, and poll `/health` until it answers **with that version**, dumping its logs if it never does, then `docker image prune -af` so the host keeps one image per service. The host script is read whole before it runs and ends with a completion marker the build requires — `infrastructure.md`, "A deploy is done when the new version says so".

Selective per-app deploy (rebuild only apps whose files changed) is NOT part of the model — `/deploy` ships everything since the last tag in one intentional release; `/deploy <service>` is the explicit way to ship less.

### 2.7.1 New-container provisioning checklist (ECR)

Adding a NEW container/service to a consumer's docker-compose has TWO AWS-side
prerequisites that fail with the same opaque error when missed — a `403 Forbidden`
on a blob/manifest HEAD during push or pull (ECR returns 403, not 404, for both
missing repos and unauthorized ones):

1. **Add the ECR repository together with its lifecycle policy to the project's
   Terraform in the org repo** — `aws_ecr_repository` named `<prefix>-<service>` and its
   `aws_ecr_lifecycle_policy` (`new-project-setup.md` 7a has both), requested with an
   issue there and made real by `/deploy`. The CodeBuild service role intentionally lacks
   `ecr:CreateRepository` and `ecr:PutLifecyclePolicy`, so a build can never create one.

2. **IAM policies must be PREFIX-scoped, never enumerated.** Both the CodeBuild
   service role's push policy AND the host's pull role must use
   `arn:aws:ecr:<region>:<acct>:repository/<prefix>-*` as the resource — an
   enumerated ARN list means every new container needs TWO policy edits that
   nobody remembers — producing a push 403 from the enumerated push policy and a
   pull 403 from the enumerated EC2 pull role.
   Include `ecr:DescribeRepositories` in both so the guard step below works.

3. **The deploy buildspec asserts both in `pre_build`**, before ECR login, so a
   missing repository or policy surfaces as an actionable error instead of the 403.
   The guard, the read-only grants it needs and why it must tell a missing policy
   from a missing permission are in `new-project-setup.md` §7a.

The kit ships no deploy buildspec (§2.5), so this is adoption guidance: audit existing
consumers' push/pull policies for enumerated ARNs once, and keep the guard in every
deploy buildspec. Checklist row: E67.

## 2.8 `/deploy` failed or didn't ship

`/deploy` is fully local. If it exits non-zero, the script reports the exit code:

- `2`: bad args
- `3`: not on main → `git checkout main`
- `4`: dirty working tree → `/commit` first
- `5`: out of sync with origin → `git pull` or push pending work
- `6`: HEAD has failed CI check-runs on GitHub → fix CI on main first
- `7`: no commits since last `v*.*.*` tag → nothing to deploy
- `8`: a required CLI is missing — `gh`, or `aws` under the default `codebuild` backend
- `9`: `npm` / `python3` missing
- `10`: `npm version` / manifest-mutation failed
- `11`: push rejected → is require-PR off for this repo? (require-PR on `main` rejects direct pushes; the pipeline expects it off — pipeline.md §1.1)
- `12`: dispatching a deploy failed → under `codebuild`, does the CodeBuild project `<CODEBUILD_PROJECT_PREFIX><service>` exist and may the deploy-trigger credential start it? Under `github`, does the workflow exist on the default branch with `workflow_dispatch:`?
- `13`: a deploy build failed → open the build URL the script printed (CodeBuild console, or the Actions run under `github`) and read its log
- `17`: tag push failed → check tag-protection rules
- `18`: the migration could not be dispatched → same checks as `12`, for the migrate project
- `19`: the migration failed → nothing app-side shipped; fix the migration, then re-dispatch the migration and the deploys by hand (`commands/deploy.md` Recovery) — never deploy apps against a failed migration
- `20`: the `MIGRATE_PATHS` diff failed → the skip check errored, so nothing was skipped silently
- `21`: the deploy-trigger AWS credential in `.env` is missing or invalid → fix it (`new-project-setup.md` §7c); caught before anything mutated. Under `promote`, the promote key
- `22`: UI awaiting the human's approval, or out of step with the UI inventory → walk the pending items (the `design-system` skill's review); caught before anything mutated
- `23`: `promote` named a version with no release tag on origin
- `24`: `promote` succeeded and Prod is on the new version, but the GitHub Release was not created → run the `gh release create` the script printed
- `28`: `promote` succeeded and the Release is published, but the project's own release step failed → read its output, then run the `bash .claude/project-release.sh <version>` the script printed
- `25`: a commit in the release names `Needs <org-repo>#N` and that change is not live → `/deploy` it in the org repo first; caught before anything mutated
- `26`: the test suite failed, could not run, or ran without the integration tests the repository has → fix it on a branch and ship the fix; caught before anything mutated (`testing.md` §3)
- `27`: under `ASSURANCE_LEVEL` `strict`, a high or critical vulnerability with a fix is past the dependency policy's window with no current exception, or the check could not run → run the dependency pass, or record an exception the human approves; caught before anything mutated (§3.3)

A deploy build that fails after the migration ran leaves the new schema under the old code. Read the build log first: a failure outside the code — a registry rate limit, a transient network error — is fixed by re-dispatching the same builds, with no new bump and no second migration.

## 2.9 `/deploy promote` — a separate Prod

For a project whose Prod is its own environment, `/deploy` releases to Test and `/deploy promote <version>` puts a tested release onto Prod. Nothing is bumped, built or tagged.

- **Its own CodeBuild project per service,** `<CODEBUILD_PROMOTE_PREFIX><service>`, under a prefix different from the deploy prefix — the deploy key may start anything under the deploy prefix, and every developer holds it. Its build steps are defined in the project's infrastructure code, not read from the repository, so a pushed branch cannot change what runs with Prod's permissions.
- **Started with the release tag as its source** and `VERSION` set. It refuses a version whose image was never deployed to Test, or was built from another commit.
- **Planned downtime:** stop, migrate, start. A failed migration restarts the previous version. The rollout has the same version-checked health and completion marker as a deploy.
- **The image is tagged `prod-<version>`,** so a registry lifecycle can keep what Prod has run apart from Test's deploys.
- **Then `deploy.sh` publishes the GitHub Release** for the tag. A version that already has one (a rollback) publishes nothing.
- **Then the project's own release step runs, when it has one:** `.claude/project-release.sh <version>`, from the repository root, in `deploy.sh`'s environment, so the promote key is the credential in force. It is the project's file, never synced: what it adds to the release — files a build stored for the version, a notice — where they come from, and what the promote key may read to fetch them are the project's own. It runs on a re-promotion too, so it replaces what it attached before. A non-zero exit ends the promotion with 28.
- **Its own key,** `DEPLOY_PROMOTE_AWS_ACCESS_KEY_ID` / `_SECRET_ACCESS_KEY`, scoped to the promote projects (`new-project-setup.md` §7c). Whoever holds it may promote.

---

# Part 3 — CI and repository config

The workflow and config templates reach a project with the kit and land in `.github/`, `.gemini/` and the repo root. The files in the project are authoritative; the snippets here are documentation.

## 3.1 `pr-title.yml`

**PR-title validator (conventional commits). Title ONLY — not branch commits.**

Fires on `pull_request: opened/edited/synchronize/reopened`. Pipes the PR title through `@commitlint/cli` with the repo's `.commitlintrc.json` config. No third-party action — just `actions/checkout` + `actions/setup-node` + an inline `npx commitlint`.

**Why title-only:**
- Consumer repos squash-merge with `commit title = PR_TITLE`. The squash commit that lands on `main` IS the PR title; branch commits are discarded.
- Nothing local validates a commit message: `/commit` and `/ship-main` compose a conventional one from `references/commit-types.md`, and the scripts commit what they are given. A `/ship-main` commit reaches `main` with no PR, so this check never sees it.
- Machine-generated PRs (Dependabot, Renovate) produce malformed branch commits on a regular basis. Dependabot specifically double-scopes `chore(deps)(deps):` even when `include: scope` is absent from `dependabot.yml`. Linting those branch commits blocks merges that would land as clean squashes.

**Do NOT swap in a commitlint action that lints every commit in the PR** (`wagoid/commitlint-github-action` and similar do this by default). It rejects Dependabot PRs whose branch commits don't conform even when the PR title is clean, and the branch commits never reach `main`.

**Required `permissions:` block.** The workflow declares `permissions: { contents: read, pull-requests: read }`. Kept even though the inline approach only reads `github.event.pull_request.title` — cheap, documented, explicit.

**Its own workflow, not a `ci.yml` job.** It must re-run when the title is edited, because editing the title is how a failed check gets fixed. `ci.yml` does not run on `edited`; adding it there would re-run every test on each title or description edit, and `cancel-in-progress` would cancel a test run still going.

**`.commitlintrc.json` requires a custom `parserPreset`.** The gitflow commit format is emoji-prefix (`✨ feat: ...`, `🐛 fix: ...`), which stock `@commitlint/config-conventional` rejects because its default `headerPattern` expects the type token at position 0. The template ships a `parserOpts.headerPattern` that tolerates an optional leading emoji cluster before the type. Keep this in sync with the commit format in the gitflow skill's `references/commit-types.md` — if the commit format changes, the parser regex must change too.

## 3.2 `.semgrepignore` (MANDATORY when adopting Semgrep)

Semgrep walks every tracked path by default. In any repo with design assets, reference documents, or other binaries under version control, generic secret-regex rules (`detected-private-key`, `detected-github-token`) match base64-ish noise inside EPS/PDF/PSD binary streams and fire per-file timeouts. A repo carrying a few hundred PDF/EPS brand assets times out on every Semgrep CI run until `.semgrepignore` excludes them.

The kit seeds `/.semgrepignore` when a project is set up. Scope includes `project-documentation/`, `docs/`, design binaries (pdf/eps/ai/psd/indd/sketch/fig/xd), raster/vector images, video/audio, archives, fonts, build outputs, and lockfiles. Lockfiles excluded because `npm audit` and the dependency pass own dep security — Semgrep scanning them is noise.

Ship this as part of Semgrep adoption. Do NOT wait for a timeout-warning incident to discover the need.

## 3.3 Dependency updates (no bot PRs)

**No bot opens dependency PRs.** Every update is
made by the weekly dependency pass (§3.4) on a branch and lands through `/commit`,
`/open-pr` and `/merge` like any other change, so it gets the full suite — in CodeBuild
under `TEST_RUNNER` `aws` — the build gate and review. A machine PR gets none of that
without help: a PR from outside the team runs without the repository's secrets, and
merging one with `gh pr merge` skips `/merge`'s build gate.

**Three things say an update is due:**

| Signal | When | What it costs |
|---|---|---|
| The dependency pass (`npm audit`, `npm outdated`, the Node LTS check) | A fixed weekly day | Minutes when there is nothing to do |
| `/deploy`'s vulnerability check (§2.1) | Every release | Seconds; it names each high or critical advisory with a fix past the policy's window |
| GitHub's vulnerability alerts | The day an advisory is published | An email per alert — a per-project choice (§3.5) |

**The cooldown.** The pass takes a version only once it has been published for 3 days
(a patch), 7 (a minor) or 30 (a major) — `npm view <pkg> time`, or `npm install
--before=<date>` to apply one cutoff to everything an install resolves, transitive
versions included. A security fix gets the same cooldown: a compromised release is
caught and yanked inside that window far more often than not
(Shai-Hulud / tinycolor; Phoenix Security recommends 48–72h).

**Why weekly, by hand, and no bot.** A bot on a weekly cadence produces waves of ~9 PRs a
day (majors, dev-majors, grouped batches, framework-track minors) — unsurvivable for a
2-person shop:

- **Matthew Hou (6-engineer team) — dev.to case**: weekly bot PRs = 40–60 PRs/week → turned it off, switched to batched review + quarterly major audits. Post-change: dep incidents 3→0, review time 8hr/wk → 4hr/mo.
- **HN 647-pt thread** on Filippo's "Turn Dependabot off": mainline sentiment is "merge relentlessly OR turn off + do quarterly audits."

And a bot PR is the wrong unit anyway: a build-graph update has to be applied to today's
`main` and built in the deploy image, so the PR's own branch is only ever a reminder.

**GitHub's security-update PRs stay off** in every project: they open the day a fix
publishes and skip the cooldown. A project that wants the notice turns on *alerts* only
(§3.5).

**Action pins and the Node image need no bot.** The kit's monthly pin watch raises
action pins in the kit's workflows, and `/sync-dev-kit` raises a project's pins to the
kit's wherever they are older, keeping any that are newer. Dockerfiles name the Node
major as a floating tag (`node:26-bookworm-slim`), so a rebuild takes the newest patch;
the major itself is the kit's (`.claude/stack-manifest.json`) and moves every project
at once with a migration.

**Commit-message prefix**: a dependency update is a `chore(deps)` / `chore(deps-dev)`
commit — a subject-only `chore` type, which `deploy.sh`'s bump-level inference (§2.1
Step 2) treats as a patch. It ships at the next `/deploy` with whatever else has
accumulated.

## 3.4 `dependency-triage` skill (the weekly dependency + vulnerability pass)

The weekly dependency **process** is a kit skill (`.claude/skills/dependency-triage/`); the per-project **policy** — timelines, owner, exceptions, the build-graph list — is `dependency-policy.md` (§3.5). Claude runs the analysis, the updates and the verification; the human approves each exception and lands the work through `/commit`.

**Why a skill, not a doc:** you want Claude to *execute* the same triage everywhere, identically — reading prose and re-deriving the process each time is exactly what drifts. The skill encodes the load-bearing facts so they don't have to be re-argued per project.

**The pipeline assumption is the simplification.** The skill *assumes* the kit pipeline (gitflow + `/deploy` + CI-does-not-build) rather than parameterizing a build-gate — because a project running the pass is on the full pipeline by definition (the build-runs-at-`/deploy`, PR-CI-doesn't-build property is uniform across consumers; testing.md §1 "Wiring CI" + §2.1). A project that broke from the pipeline owns the subtraction.

**What's universal (in the skill) vs project-specific (discovered):**
- Universal: the "PR-CI doesn't build" fact; the two blast-radius tiers (leaf, build graph); the cooldown; fixing a transitive advisory through its direct parent; build-graph-built-before-the-PR; the verification standard; the guardrails.
- Project-specific, **discovered at runtime** (not configured): which packages are build graph (the kit's list plus the `build-graph` region in `dependency-policy.md` — §3.5); the build/run commands and app ports (read the project's `Dockerfile.*` + deploy workflows). This is deliberate — the values vary and AI reads them from the repo; a config surface would be over-engineering.

**Pairs with** the build-graph list in `dependency-policy.md` (§3.5), `/deploy`'s vulnerability check (§3.3) and the `dep-alignment` gate (§3.6). Deeper dependency discipline: `dependency-management.md`.

## 3.5 `dependency-policy.md` (synced as `merge` mode)

The operating procedure for dependency and vulnerability work: who runs the pass, how
long a known issue may stay open, what counts as the build graph, and every exception
with its review date. The triage skill (§3.4) executes it; `/deploy`'s vulnerability
check reads its timelines and exceptions.

**Lives at** `project-documentation/dependency-policy.md`, seeded by the kit. It lands in the project's
docs rather than `.claude/` because it is read by a human on a cadence, not loaded as
a rule on every turn.

**Mode `merge`.** The `owners`, `alerts`, `timelines`, `exceptions`, `build-graph`,
`pass-log` and `project-notes` regions are each client's own; the kit owns every line around them. A consumer tunes its regions freely,
and a kit change to the surrounding text applies without touching them
(kitmaintainer-handbook.md §9.10).

**The timelines table is the only dial.** Tightening toward a formal standard —
ISO 27001 Annex A 8.8 wants a documented discover → prioritise → treat → review
process with defined roles, timelines and evidence — is editing that table and adding
a sign-off, not writing a different document. A 8.8 does not require zero
vulnerabilities; it requires them managed deliberately and defensibly, which is what
the exceptions-with-expiry-dates section provides.

**Two shapes, one policy, set by `ASSURANCE_LEVEL`.** A gate assumes whoever hits it can
resolve it, and a build-graph update can cost hours, so how hard the kit insists is the
project's choice:

| | `assist` (small team) | `strict` (audited — ISO 27001, a client's security review) |
|---|---|---|
| `/deploy`'s vulnerability check | Names each high or critical advisory with a fix past its window, and deploys | Refuses (exit 27) until it is updated or a current exception covers it, and when the check could not run |
| GitHub vulnerability alerts | Usually off | On — continuous monitoring with its own history |
| Pass log | — | Every pass recorded: date, findings, decisions, who decided |

Either way the weekly cadence is the project's habit, not an enforced schedule; the
check at `/deploy` is what makes a fixable serious vulnerability impossible to ship
silently.

## 3.6 `dep-alignment` check + `scripts/check-dep-alignment.mjs` (cross-workspace dependency-version gate)

Monorepo invariant enforcement: every shared dependency is declared at **one** version across all workspaces. Version skew across apps produces runtime failures no other check catches, and a bump made to one workspace's manifest creates that skew when the others are left behind. This gate is the safety net. Full discipline (trust-but-verify, solid-version philosophy, the "logged-in not 200" verification standard, accepted-residuals handling) lives in **`dependency-management.md`**.

**The script.** `scripts/check-dep-alignment.mjs` reads the root `package.json`, expands `workspaces` (literal dirs and trailing-glob `apps/*`; also the `{ packages: [...] }` form), and fails (exit 1) if any dependency name is declared at more than one version-range across the manifests. No install — it reads `package.json` files only. A single-package repo (no `workspaces`) has one manifest, so it's a guaranteed pass: **safe to run on any Node repo.** Fails loud on an unreadable *declared* workspace manifest (never reports "aligned" while a manifest is broken — constitution §X).

**Lives at** `scripts/check-dep-alignment.mjs`, arriving with the kit.

**CI wiring.** `dep-alignment` is a step of `ci.yml`'s `node-checks` job, which is Node-gated (`needs: detect`, `if: needs.detect.outputs.node == 'true'`), so a Python-only consumer skips it cleanly — it never blocks a non-Node repo (testing.md §1 "Wiring CI"; a skipped job is neutral, and `/merge` self-gates only on the check-runs that actually report). The step runs `node scripts/check-dep-alignment.mjs` directly, before `npm ci`.

**Local convenience.** Consumers add to root `package.json`:

```json
"scripts": { "check:deps": "node scripts/check-dep-alignment.mjs" }
```

so `npm run check:deps` reproduces the CI gate locally. The CI step calls the script directly and does NOT depend on this npm script existing, but adopting it is the documented convention (the script's failure message and `dependency-management.md §1` both assume `npm run check:deps`).

**Updating a shared dep:** bump it to the same version in *every* workspace that declares it in one change, run `npm run check:deps` (must be ✓), then verify per `dependency-management.md §5`. Never bump one workspace and not the others — the gate fails the PR, by design.

## 3.7 `.gemini/config.yaml` + `.gemini/styleguide.md` (Gemini Code Assist config)

Gemini Code Assist is the kit's chosen AI PR reviewer (consumer / free tier). Install via [github.com/marketplace/gemini-code-assist](https://github.com/marketplace/gemini-code-assist) at the org level. **Reviews are comment-triggered, not auto-fired on PR open** (see §3.7.1 below). The kit's `.gemini/config.yaml` disables Gemini's auto-trigger and the gitflow scripts post `/gemini review` comments at the deliberate moments where review is wanted.

The kit ships two files:
- `.gemini/config.yaml` — reviewer behavior knobs
- `.gemini/styleguide.md` — project-specific rules Gemini reads on every review

`config.yaml` is `owned` — the same in every project. `styleguide.md` is `merge` mode: a project's own review rules go in its `project-rules` region, under "Project rules", and the kit owns every line around it.

**What `config.yaml` sets:**

| Setting | Why |
|---|---|
| `have_fun: false` | No flair / poems in PR summaries. Operational tone. |
| `ignore_patterns` | Skip generated code (`*.gen.ts`, `routeTree.gen.ts`, `*.generated.*`) and lockfiles. Note: Gemini already skips `.github/workflows/**` by Google policy and skips markdown by default — those are not in this list because they're vendor-side. |
| `code_review.comment_severity_threshold: LOW` | Surface everything; consumer triages via `/triage`. Tighten to `MEDIUM`/`HIGH` if review noise becomes excessive. |
| `code_review.max_review_comments: -1` | Unlimited per-PR. The threshold above is the noise control. |
| `code_review.pull_request_opened.summary: false` | Disabled 2026-05-12. `/open-pr` writes the structured PR body; Gemini's auto-summary was duplication. |
| `code_review.pull_request_opened.code_review: false` | **Disabled 2026-05-28.** Reviews are comment-triggered exclusively — gitflow scripts post `/gemini review` at controlled points (see §3.7.1). |
| `code_review.pull_request_opened.include_drafts: false` | Don't review draft PRs. Mirrors the prior reviewer's behavior. |

**What `styleguide.md` adds:**

The styleguide is project-context Gemini reads on every review. The kit template includes:
- Constitution §XIV (caller-scan attestation requirement) — surfaces if the actor forgot the attestation
- Constitution §X (fail-fast / fail-loud) — flags new silent error handlers
- Constitution §VI (timezone-aware code) — flags `new Date()` without explicit tz
- Constitution §XIII (suppression discipline) — flags new lint suppressions without specific reasons
- Severity guidance (`Critical | High | Medium | Low`)
- A "what NOT to flag" section (test files, generated files)
- A "Project rules" section whose `project-rules` region holds this repository's own rules

The kit's text assumes the kit's stack (TanStack Start). A rule that does not fit one project is a kit issue, not a local edit outside the region.

**Why Gemini and not a paid alternative**: see `pipeline.md` §1.4 (rejected tools). Short version: Gemini's consumer / free tier matches CR Pro's catch quality on the bake-off seed defects, reads in-repo `.claude/rules/*.md` as review context out of the box, and runs at $0/seat. The 33 PR/day quota is far above typical 2-dev-shop cadence.

### 3.7.1 Comment-driven Gemini triggers (2026-05-28 redesign)

Prior model (pre-2026-05-28): Gemini auto-reviewed on PR open + `commit.sh` posted `/gemini review` on every push. `wait-for-pr-ready.sh` blocked until Gemini reviewed the current HEAD on every call. Problems: (a) deploy.sh's release PR triggered Gemini despite having no code to review — wasted quota + hung merge; (b) late-triage commits re-triggered Gemini reviews the user had already decided to ship without; (c) the trigger side and wait side operated in separate vacuums — a silently-failed `gh pr comment` left `/merge` hanging forever waiting for a review that was never coming.

Current model: **trigger reality drives wait reality.** A single observable — the presence of a `/gemini review` comment on the PR scoped to the current HEAD's committer date — couples both sides.

| Site | Trigger behavior |
|---|---|
| `/open-pr` | Always posts `/gemini review` after `gh pr create`. Fail-loud if post fails. |
| `/commit --review` | Posts `/gemini review` after push. Fail-loud if post fails. |
| `/commit --no-review` | Does NOT post. The wait at `/merge` sees no trigger and proceeds CI-only. |
| `/commit` (PR open, no flag) | `.claude/commands/commit.md` asks the user in prose; the answer determines `--review` / `--no-review`. |
| `/commit` (no PR open) | Nothing to comment on; skips silently. |
| `/checkpoint` | Never posts. Checkpoints are mid-flight saves below the review threshold; `/commit` is the signal that work is review-ready. |
| `/deploy` | Never posts. The bump commit pushes directly to `main` — no PR exists for Gemini to review. |

The wait side reads truth, not intent. `wait-for-pr-ready.sh` queries the PR's top-level comments (via `gh api repos/{owner}/{repo}/issues/{pr}/comments`), filters to `/gemini review` body (case-insensitive, exact match — not prose like "I'll run /gemini review later"), and scopes to comments created AFTER the HEAD's committer date. If such a comment exists → wait for a Gemini review on HEAD. If absent → CI-only readiness. No author filter — manual triggers from the user (or from a consumer developer, or from any maintainer) are honored identically to scripted triggers.

This removes the "vacuum" failure mode: a silently-failed `gh pr comment` is now fail-loud at the trigger site (`commit.sh` exits 10, `open-pr.sh` exits 9), and the downstream wait never assumes Gemini is coming when it isn't.

Posting via `gh pr comment` lands the trigger under the developer's GitHub identity (gh CLI auth, not a `[bot]`-suffix account), so Gemini's loop-prevention filter (per Google's own gemini-cli PR #16746, which ignores `[bot]` commenters) does not suppress it.

`GEMINI_NOT_INSTALLED="true"` in `.claude/sync-substitutions.json` short-circuits the entire path: trigger scripts skip posting, and the wait skips the Gemini check entirely (treats it as `Gemini=skipped`). Use only on repos where the Gemini App is genuinely absent — the value records a fact about the repo, not a preference.

## 3.8 GitHub email noise — what triggers what, and how to silence it

Each dev's noise tolerance differs. This section maps every email GitHub sends on a project running this pipeline to the setting that controls it, so each dev can decide for themselves what to keep and what to mute. **All settings are per-account, not per-repo or per-org** — your tuning doesn't affect anyone else.

**Settings live in three places (override priority: thread > repo > account):**

1. **Account settings** — `https://github.com/settings/notifications`. Global routing rules, default email, Actions/Dependabot scope, comment subscriptions.
2. **Repo Watch dropdown** — top-right of any repo page. Choose `All Activity` / `Participating and @mentions` / `Ignore` / `Custom`. `Custom` lets you check Issues / Pull requests / Releases / Discussions / Security alerts independently.
3. **Per-thread mute** — on a single PR / issue / discussion: `Unsubscribe` link in the right sidebar. Only stops that one thread.

**Trigger → setting map:**

| Email trigger | Source | Where to silence |
|---|---|---|
| New PR opened on a watched repo | Repo Watch | Repo Watch → Custom → uncheck Pull requests, OR set Watch to `Participating and @mentions` |
| New issue opened on a watched repo | Repo Watch | Repo Watch → Custom → uncheck Issues, OR drop to Participating |
| Comment on a PR/issue you're not subscribed to | Repo Watch | Same as above |
| Comment on a PR you authored / commented on | Account: Participating | Account → Notifications → Participating → uncheck Email (rare — most devs keep this on) |
| @mention of you anywhere | Account: Participating | Same as above. Note: Participating ALSO covers PRs you reviewed, issues you assigned yourself, etc. |
| PR review submitted on your PR | Account: Participating | Same. Or per-thread mute. |
| PR you authored was merged | Account: Participating | Same. Most devs want this one. |
| New release published | Repo Watch | Repo Watch → Custom → uncheck Releases |
| Discussion created/replied | Repo Watch | Repo Watch → Custom → uncheck Discussions |
| GitHub Actions workflow failed | Account: Actions | Account → Notifications → Actions → set to `Only notify for failed workflows` (default) or `Off` |
| GitHub Actions workflow succeeded after failing | Account: Actions | Same. Setting also controls this. |
| GitHub Actions workflow first-time failure / restored success | Account: Actions | Same setting; granular sub-options in the same panel. |
| Dependabot security alert opened | Account: Dependabot alerts | Account → Notifications → Dependabot alerts → toggle Email/Web. Repo-level kill switch: Settings → Code security → Dependabot alerts. |
| Gemini PR summary / code review | Repo Watch | Posted as PR comments — Repo Watch / Participating. Gemini does not have a separate noise-suppression knob like CR's `review_status`. |
| Gemini replied to your inline comment | Account: Participating | Same as any reply. |
| Vulnerability alert (org-wide) | Org settings | `https://github.com/organizations/<org>/settings/security_analysis` — owner only. |
| Workflow run cancelled / skipped | Not emailed by default | Only `Only notify for failed workflows` produces emails; cancels/skips are silent. |

**Common scope-down patterns:**

- **"Just deploy failures, nothing else"** → set every repo's Watch to `Participating and @mentions` (or `Ignore` if you don't want even those); Account → Actions → `Only notify for failed workflows`. You'll still see PRs you author / review / get mentioned in, plus any deploy-failure email.
- **"PRs I'm involved in only"** → Watch all repos as `Participating and @mentions`. No `All Activity` anywhere. Most signal-heavy devs land here.
- **"Watch the team's repo, ignore my own"** → mix Watch settings per repo; account-level rules are global, repo Watch is per-repo.

**Per-org email routing:** Account → Notifications → "Custom routing" lets you send each org's emails to a different address (e.g. `work@`, `personal@`). Useful if you contribute across multiple orgs and want filtering at your mail client.

**What you cannot disable:**
- Account security emails (login from new device, password change, 2FA changes) — always on, by design.
- Direct repository invitations.
- Org membership invitations.

**Verifying your config:** check `https://github.com/notifications` shortly after a known-noisy event (open a draft PR, push to it). If something showed up that you tried to mute, the relevant setting is one of the rows above; trace the trigger column to the source.

## 3.9 `knip` check + `knip.config.ts` (unused-code gate)

**What it catches.** Unused files, exports, types and dependencies, and imports of packages a workspace never declares — across workspaces, which neither `tsc` nor Biome sees.

**One configuration, owned by the kit.** `knip.config.ts` lands at the repo root, `owned`. It reads the project's layout at run time — the workspaces in the root `package.json`, the `schema` each `drizzle*.config.*` names, the stylesheet a package script hands to the Tailwind CLI, and `SHARED_MODULE_DIR`, `DESIGN_UI_PACKAGE`, `DESIGN_FEED_BARREL` and `DESIGN_VENDORED_DIR` — so it never needs editing. Its entries are the kit's conventions: `server-start.mjs`, `src/server.ts`, `src/{start,router}.{ts,tsx}`, `design-system/**`, `public/**/*.js`, every file under a `static/` directory, root `scripts/*`, the testing template's harness files, and the feed barrel. A nested directory with its own `package.json` that is no root workspace — a test harness, a tool — is analysed as its own package, so its imports count against its own manifest.

**Browser JavaScript served by a non-JavaScript server goes in a `static/` directory** (python-rules.md): knip has no import to follow from a Python page to its script, and treats everything there as a served asset whose exports the page may call. Drizzle configs are read, never executed: they throw without a database URL, which is every CI run.

**There is no per-project ignore list.** A finding that is not dead code is a gap in `knip.config.ts`: raise it on the kit and fix it there, for every project. The exemptions the file does carry are kit-wide — the vendored shadcn atoms, the files a Design Pack installed and the project's own files standing in for one (each says so in its opening lines, with `// ui-pack:` or `// ui-pack-for:`) and the test harness are API surfaces, and the exports of `src/server.ts`, the design-system config and the Drizzle schema are consumed by a tool, not an import.

**A file copied whole from another kit says so in its opening lines: `// kit-copy: <kit>/<path>`, optionally followed by ` @ <version>`.** Some kits ship code by copying files into an app and check that the copy stays complete. The app may switch on only part of it, so a copied file nothing imports yet is that kit's API. Each such file is an entry in its workspace, so the packages it imports count as used, and an API surface, so its unused exports and types are not reported. The kit that does the copying writes the line into its copy header; `// kit-copy: mail-kit/mail/code/imap.server.ts @ 2026.11.20` is one. Code shared between repositories is better published as a package, which knip never looks inside; the marker is for a kit that copies.

**The gate is the project's call, `KNIP_GATE`.** A codebase reaches zero findings once, in a cleanup, and the gate holds it there.

| `KNIP_GATE` | The `knip` step |
|---|---|
| `"true"` | Runs knip, prints each finding type with its count and annotates the PR; any finding fails the step, and so the `node-checks` job |
| empty, listed in `_intentionally_empty` | Passes with a notice that the gate is off |
| missing, or empty and unlisted | Passes with a warning naming the key — undecided, and re-surfaced every sync |
| anything else | Fails |

**The version is the stack manifest's** (`knip`, `installedBy: ci`). The step runs `npx --yes knip@<version>`, and `stack-standard` fails when the workflow names any other.

**Run it locally** from the repo root, after `npm install`:

```bash
npx --yes knip@6.41.0 --no-config-hints
```
