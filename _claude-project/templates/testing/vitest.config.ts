// The shared vitest configuration — the kit's, kept current by /sync-dev-kit. What
// differs between projects is read from test/project.ts (test/define.ts describes it).
//
// Run it from the repository root: `vitest run -c <shared module>/vitest.config.ts`.

import { existsSync, readFileSync } from "node:fs";
import { availableParallelism } from "node:os";
import { dirname, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { config as loadDotenv } from "dotenv";
import { runnerImport } from "vite";
import { configDefaults, defineConfig, type Plugin } from "vitest/config";
import type { TestProject } from "./test/define.ts";
import type * as Settings from "./test/settings.ts";

// This file's folder is the shared module; the repository root is the nearest folder
// above it holding .claude/sync-substitutions.json, wherever the module sits.
const here = fileURLToPath(new URL(".", import.meta.url));
function findRepoRoot(from: string): string {
  for (let dir = from; ; dir = dirname(dir)) {
    if (existsSync(resolve(dir, ".claude/sync-substitutions.json"))) return dir;
    if (dir === dirname(dir)) throw new Error(`vitest.config.ts: no .claude/sync-substitutions.json above ${from}`);
  }
}
const repoRoot = findRepoRoot(here);
const shared = relative(repoRoot, here) || ".";
const inShared = (glob: string) => (shared === "." ? glob : `${shared}/${glob}`);

// The repository's .env is read into a sandbox, never into process.env. What the tests may
// read from it is the project's list, test/project.ts envKeys, promoted below once that file
// is loaded. The layered settings (test/settings.ts) read the same sandbox.
const envSandbox: Record<string, string> = {};
loadDotenv({ path: resolve(repoRoot, ".env"), processEnv: envSandbox, quiet: true });
// GitHub Actions hands the full suite every repository secret as one JSON value, since a
// workflow cannot name a secret known only at run time. Only the declared keys are taken
// from it, and it is removed before any worker spawns, so no test sees the rest.
const ciSecrets: Record<string, string> = process.env.TEST_SECRETS ? JSON.parse(process.env.TEST_SECRETS) : {};
if (typeof ciSecrets !== "object" || ciSecrets === null || Array.isArray(ciSecrets)) {
  throw new Error("vitest.config.ts: TEST_SECRETS is not a JSON object of secrets — CI sets it to toJSON(secrets).");
}
delete process.env.TEST_SECRETS;
const settings = JSON.parse(readFileSync(resolve(repoRoot, ".claude/sync-substitutions.json"), "utf8"));
const dbEngine = settings.DB_ENGINE;

// A test may import an app's own code, which reaches its own files through the app's
// `@/` alias (typescript-rules.md, Workspace Imports). The alias belongs to the importing
// app, so it is resolved per importer, from the `@/*` entry of the nearest tsconfig.json
// above the importing file.
const appAlias = new Map<string, string | null>();
function aliasRootFor(importer: string): string | null {
  for (let dir = dirname(importer); dir !== dirname(dir); dir = dirname(dir)) {
    if (appAlias.has(dir)) return appAlias.get(dir) ?? null;
    const tsconfig = resolve(dir, "tsconfig.json");
    if (!existsSync(tsconfig)) continue;
    const target = readFileSync(tsconfig, "utf8").match(/"@\/\*"\s*:\s*\[\s*"([^"]+)\/\*"/)?.[1];
    const root = target ? resolve(dir, target) : null;
    appAlias.set(dir, root);
    return root;
  }
  return null;
}
const appAliases: Plugin = {
  name: "app-aliases",
  enforce: "pre",
  async resolveId(source, importer) {
    if (!source.startsWith("@/") || !importer) return null;
    const root = aliasRootFor(importer);
    return root ? this.resolve(resolve(root, source.slice(2)), importer, { skipSelf: true }) : null;
  },
};

// test/project.ts is loaded through Vite's module runner, not imported: the project's
// settings import its own code (the schema), and a static import would pull that whole
// graph into the bundled config, where Vite 8 flags every extensionless import in it.
export default defineConfig(async () => {
  const project = (await runnerImport<{ default: TestProject }>(resolve(here, "test/project.ts"))).module.default;

  // Every key the tests need is declared once, in envKeys. A value already in the
  // environment wins — a loader in front of vitest, or a CI runner's own — then CI's
  // secrets, then .env. DATABASE_URL is never promoted: globalSetup.ts sets it per run to
  // the database it created or checked. Workers inherit what is set here.
  const envKeys = project.envKeys ?? [];
  for (const key of envKeys) {
    // `||`, not `??`: an empty value falls through to the next source. A secret the
    // repository lacks reaches CI as "", and .env may keep an empty key a loader fills.
    const value = process.env[key] || ciSecrets[key] || envSandbox[key];
    if (value) process.env[key] = value;
  }
  // A run whose integration tests must run (CI's full suite, the CodeBuild test project)
  // fails on a declared key it has no value for, naming it, rather than skipping the tier.
  const missing = envKeys.filter((key) => !process.env[key]);
  if (process.env.TEST_ENV_REQUIRED === "true" && missing.length > 0) {
    throw new Error(
      `vitest.config.ts: test/project.ts envKeys declares ${missing.join(", ")}, and this run has no value for ${missing.length === 1 ? "it" : "them"}. ` +
        "In GitHub Actions add each as a repository secret; in the CodeBuild test project, as an environment variable (testing.md §1).",
    );
  }

  // The integration tier is the engine's: /sync-dev-kit ships the DB_ENGINE's globalSetup.ts
  // and integration-helpers.ts, and the harness says whether it can run here (canRun) —
  // PostgreSQL's needs its Neon keys, SQL Server's always runs and names what is missing. No
  // harness, or one with no canRun, means unit tests only. In CI, INTEGRATION_CI_OFF declares
  // that CI cannot reach the database.
  const harnessFile = resolve(here, "test/globalSetup.ts");
  const harness = existsSync(harnessFile)
    ? (await runnerImport<{ canRun?: (env: NodeJS.ProcessEnv) => boolean }>(harnessFile)).module
    : {};
  const runsIntegration = Boolean(harness.canRun?.(process.env)) && !(process.env.CI && settings.INTEGRATION_CI_OFF);
  // Loaded the same way, not imported: a value import of a .ts path fails the shared
  // module's typecheck, and an extensionless one is what Vite 8 flags.
  const { positiveInteger, resolveSetting } = (await runnerImport<typeof Settings>(resolve(here, "test/settings.ts"))).module;

  // Each layered setting is resolved here, once, from the kit's default, test/project.ts and
  // the developer's .env (test/settings.ts), before any worker spawns; a value that is set
  // but invalid fails the run here, naming its key.
  const integrationWorkers = resolveSetting(
    { kind: positiveInteger, kitDefault: Math.max(8, availableParallelism()), projectKey: "integrationWorkers", envKey: "INTEGRATION_WORKERS" },
    project,
    envSandbox,
  );
  // SQL Server's lock-wait limit reaches the workers through provide; integration-helpers.ts
  // reads it with inject() and sets it on each test's transaction.
  const provide =
    dbEngine === "SQLServer"
      ? {
          lockTimeoutMs: resolveSetting(
            { kind: positiveInteger, kitDefault: 10_000, projectKey: "lockTimeoutMs", envKey: "INTEGRATION_LOCK_TIMEOUT_MS" },
            project,
            envSandbox,
          ),
        }
      : {};

  // The include covers all three kinds of integration test: primary-route tests
  // (*.primary.integration.test.ts), risk tests (*.integration.test.ts) and development tests
  // (*.dev.integration.test.ts). The full suite is the first two; a development test runs only
  // when INTEGRATION_DEV_TESTS=1 is set, as /commit's run of the tests reaching a change sets it.
  const integrationInclude = project.integrationInclude ?? [inShared("test/**/*.integration.test.ts")];
  const devTests = process.env.INTEGRATION_DEV_TESTS === "1" ? [] : ["**/*.dev.integration.test.ts"];
  const setupFiles = [resolve(here, "test/test-utils.ts")];

  // Each inline project extends the root config below, which sets only the reporters, and
  // carries its own plugins and root. Its plugins change the Vite config, so it gets its own
  // Vite server rather than sharing the root's.
  const unitProject = {
    plugins: [appAliases],
    test: {
      name: "unit",
      root: repoRoot,
      environment: "node" as const,
      globals: false,
      include: project.unitInclude ?? [inShared("test/**/*.test.ts")],
      exclude: [...configDefaults.exclude, ...integrationInclude, ...(project.unitExclude ?? [])],
      setupFiles,
    },
  };

  // Every test runs in a rolled-back transaction on the run's one database, so the tests
  // run in parallel; the work is I/O-bound, so the worker count does not stop at the CPUs.
  // How many the database can serve is the project's to set, and a developer's to override
  // (integrationWorkers, INTEGRATION_WORKERS).
  // The group order runs integration after unit, so a unit failure is reported first.
  const integrationProject = {
    plugins: [appAliases],
    test: {
      name: "integration",
      root: repoRoot,
      environment: "node" as const,
      globals: false,
      include: integrationInclude,
      exclude: [...configDefaults.exclude, ...devTests],
      globalSetup: [resolve(here, "test/globalSetup.ts")],
      setupFiles,
      maxWorkers: integrationWorkers,
      provide,
      sequence: { groupOrder: 1 },
    },
  };

  return {
    test: {
      reporters: ["default"],
      projects: [
        unitProject,
        ...(runsIntegration ? [integrationProject] : []),
        ...(project.vitestProjects ?? []).map((p) => ({ ...p, plugins: [appAliases, ...(p.plugins ?? [])] })),
      ],
    },
  };
});
