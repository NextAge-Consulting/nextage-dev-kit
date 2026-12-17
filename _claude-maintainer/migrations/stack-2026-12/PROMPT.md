# Migration: the December pins, Biome 2.6 and single-flight form submits

`/sync-dev-kit` runs everything below the line in the consumer project's session, once it has landed the stack manifest blessed 2026-12-17 or later. A project with no `package.json` needs nothing. A project whose declared versions already match or pass every pin still runs the Biome, Knip and Forms sections: they follow the tools' new versions and the kit's form guidance, not the project's declarations.

## Estimate

Kind: asks for decisions — a sign-in and a double-clicked Save, checked in the running app
Your time: about 5 minutes for each app that configures Better Auth or uses TanStack Form; none when no app does.

Blast radius:

```bash
KIT=$(jq -r .devKitPath ~/.claude/dev-kit-config.json)
M="$KIT/_claude-project/stack-manifest.json"
git ls-files '*package.json' | while IFS= read -r f; do jq -r --arg f "$f" --slurpfile m "$M" '[(.dependencies // {}), (.devDependencies // {})] | add // {} | to_entries[] | select($m[0].packages[.key].installedBy == "project") | select($m[0].packages[.key].version != .value) | "\($f) \(.key) \(.value) -> \($m[0].packages[.key].version)"' "$f"; done
git ls-files '*package.json' | xargs grep -l '"@tanstack/query-core"'
npx --yes @biomejs/biome@$(jq -r '.packages["@biomejs/biome"].version' "$M") lint --max-diagnostics=none 2>&1 | grep -c 'noComponentHookFactories'
git grep -c 'handleSubmit()' -- '*.ts' '*.tsx'
git grep -l 'betterAuth(' -- '*.ts' '*.tsx'
```

The first list is every declared version that differs from the manifest's; one already newer stays where it is. The second names each `package.json` that declares `@tanstack/query-core` itself, which moves with React Query. The count is the code Biome 2.6 fails, each fixed in the code. The per-file `handleSubmit()` counts are the form submits the Forms section routes through one helper; none means that section changes nothing. The last list names each auth config, one per app to check in the running app. Reach is the listed `package.json` files, the lockfile and the files those counts name.

---

Move this project onto the kit's December pins. Work through every section to the end. Make no git commits — leave everything uncommitted for me to review.

Run every command from the repository root, setting this in each shell:

```bash
M=.claude/stack-manifest.json
```

If `jq -e '.blessed_at >= "2026-12-17"' "$M"` fails, stop: the sync has not landed this kit version.

When the project has no `package.json`, report that and stop.

An "app" is each workspace whose `package.json` has a `build` script.

## Baseline

Run `npm run check-types`, `npx biome lint`, `npm test`, `npx --yes knip@6.41.0 --no-config-hints`, and each app's `build` script. Keep each result, including the test count per vitest project and whether `|integration|` ran. A check that already fails here is fixed in this migration too.

## Versions

In every `package.json`, set each package the manifest pins with `installedBy` `project` to the manifest's version where the declared one is older. A version already newer stays. Either way it is written without a range: a `^` or `~` comes off.

```bash
jq -r '.packages | to_entries[] | select(.value.installedBy == "project") | "\(.key) \(.value.version)"' "$M"
```

Then, in the same `package.json` files:

- Set a declared `@tanstack/query-core` to the version `@tanstack/react-query` now has.
- Set every declared `@better-auth/*` package to the `better-auth` version now declared.
- Set a declared `postcss` to the lowest version the new `vite` requires (`npm view vite@<that version> dependencies.postcss`).
- In each app that declares `better-auth`, read the zod range it needs — `npm view better-auth@<that version> dependencies.zod` — and, when the app's own declared `zod` is outside it, raise it to the newest exact 4.x version inside it.

Run `npm install`, then `node scripts/check-stack.mjs` and `node scripts/check-dep-alignment.mjs`, and make both pass before going on.

## Biome

`npx biome lint` now runs Biome 2.6, whose `correctness/noComponentHookFactories` rule fails a component or hook created inside another function. Fix each one in the code; never suppress it (constitution §XIII):

- A component defined inline — an arrow function returning JSX inside another component, an object literal such as react-day-picker's `components={{ … }}`, or a `.map` callback — moves to module scope as a named component. Whatever it read from the enclosing scope becomes a prop.
- A function whose name starts with `use` and that is not a hook — an event handler, a flag — is renamed so it does not.

Fix any other error the new version reports the same way.

## Knip

Run `npx --yes knip@$(jq -r .packages.knip.version "$M") --no-config-hints` and fix each finding the baseline's knip 6.41.0 run did not report. An unused export loses its `export`; an unused file is deleted only when nothing imports it.

## Better Auth

In each app that configures Better Auth, run the read-only schema check at the `better-auth` version the app now declares, against the app's auth config, and keep its output:

```bash
npx --yes auth@<that version> check schema --cwd <app dir> --config <the auth config's path from the app dir>
```

Fix each mismatch it reports in the Drizzle schema, generate the migration with `drizzle-kit generate` (`.claude/rules/drizzle.md`), never apply it, and run the check again until it passes. Where the auth schema is not a Drizzle schema, report the mismatches instead. Where the check says schema validation is not available for the app's adapter, report that line, and let the integration tests that sign in through the app's auth config prove its tables.

## Forms

In each app that declares `@tanstack/react-form`, follow "Save is busy, not disabled" in `.claude/skills/mfing-bible-of-tanstack/references/forms.md`:

1. Where the app has no helper that returns early while `form.state.isSubmitting` is true and otherwise calls `form.handleSubmit()`, add `submitOnce` as that section gives it, in the module that calls `createFormHook`, or in the app's shared form folder when there is none.
2. Replace every direct `form.handleSubmit()` call — in a `<form onSubmit>` handler, a button's `onClick`, a keyboard shortcut — with `submitOnce(form)`, keeping each `preventDefault` and `stopPropagation` the handler already makes.
3. Change no button's `disabled` or busy state.

`git grep -n 'handleSubmit()' -- '*.ts' '*.tsx'` then finds only the helper itself.

## Prove it

Fix every failure in the code; never suppress one (constitution §XIII).

- `npm run check-types` passes.
- `npx biome lint` passes.
- `npm test` passes, with `|integration|` present whenever the baseline had it. A test that fails only because a migration generated above is unapplied is reported, not fixed.
- `node scripts/check-stack.mjs` and `node scripts/check-dep-alignment.mjs` pass.
- Each app's `build` script succeeds.
- Compare `git status` with the files you edited: report each new untracked path you did not create, and leave `.gitignore` alone.

## Report

- each version moved, per `package.json`, and each left because it was already newer;
- each Biome and knip finding fixed, by file;
- the schema check's output for each app, and any database migration generated, unapplied;
- each file whose submits now go through `submitOnce`, and where the helper lives;
- every check's result against the baseline;
- for me to verify in each app's built server, not the dev server: a page's styling loads; a sign-in by each method it offers, then a sign-out; and a quick double-click of Save on one form, which sends one write;
- anything you could not resolve.
