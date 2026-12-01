# Migration: the tests' environment keys are declared in envKeys

`/sync-dev-kit` runs everything below the line in the consumer project's session, once it has landed the kit's `vitest.config.ts` and `test-utils.ts` that give the tests only the keys `test/project.ts` declares in `envKeys`, and the `ci.yml` and CodeBuild script that fail the full suite on a declared key with no value. It applies to a project whose shared module holds `test/project.ts`. On PostgreSQL the Neon keys its integration harness reads are added to `envKeys`; on every engine, a declared key the full suite's runner does not set is named, since it fails that run. Any other project needs nothing.

## Estimate

Kind: mechanical
Your time: none — runs unattended.

Blast radius:

```bash
SHARED=$(jq -r '.SHARED_MODULE_DIR // ""' .claude/sync-substitutions.json)
echo "engine: $(jq -r '.DB_ENGINE // ""' .claude/sync-substitutions.json)  shared module: ${SHARED:-none}"
ls "$SHARED/test/project.ts"
grep -n "envKeys" "$SHARED/test/project.ts"
grep -oE '^NEON_[A-Z_]+=.' .env | cut -d= -f1
```

It applies when `project.ts` is listed. On `PostgreSQL` it changes one line of `project.ts`: `envKeys` gains `NEON_API_KEY`, `NEON_PROJECT_ID`, and each of `NEON_DATABASE_NAME` and `NEON_ROLE_NAME` the last command lists. On any engine it checks each declared key against the repository's secrets. No shared module, or no `project.ts`: it does not apply.

---

Declare every environment key this project's tests read in `test/project.ts` `envKeys`, and name any the full suite's runner does not set. Make no git commits — leave everything uncommitted for me to review.

Run every command from the repository root.

1. Read `DB_ENGINE` and `SHARED_MODULE_DIR` from `.claude/sync-substitutions.json`. When the shared module is empty or `<SHARED_MODULE_DIR>/test/project.ts` does not exist, report that the migration does not apply and stop.
2. On `PostgreSQL` only, work out the Neon keys: `NEON_API_KEY` and `NEON_PROJECT_ID` always; `NEON_DATABASE_NAME` and `NEON_ROLE_NAME` each only when `.env` sets it to a non-empty value, or when the project's test scripts run through a loader whose configuration names it (testing.md, "Credentials kept outside .env"). A declared key with no value fails the full suite, so an optional key the project never sets stays out. Add the missing ones to the `envKeys` array passed to `defineTestProject`, after the keys already there, creating the property when there is none.
3. Run `npm run check-types` and confirm it passes.
4. Read where the full suite runs: `bash .claude/skills/gitflow/scripts/settings.sh TEST_RUNNER --no-env`. When `INTEGRATION_CI_OFF` is set in `.claude/sync-substitutions.json`, say that CI does not require the keys and skip to the report.
5. When the runner is `github`, list the repository's Actions secrets with `gh secret list --json name --jq '.[].name'`, and name every declared key that is not among them: the person who administers the repository adds each under Settings → Secrets and variables → Actions, or the next CI run fails naming it. When `gh secret list` cannot run, say so and name every declared key for them to check.
6. When the runner is `aws`, name every declared key: each must be an environment variable on the CodeBuild test project (infrastructure.md, "The full suite in CodeBuild"), or the next run there fails naming it. Where the project's Terraform defines that CodeBuild project, name each declared key its `environment_variable` blocks do not set.

Report the keys added to `envKeys`, or why the migration did not apply; the typecheck result; and each declared key the full suite's runner does not set, with who adds it and where.
