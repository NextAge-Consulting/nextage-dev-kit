// This project's test settings. The kit's test files read them; this file is the
// project's, and /sync-dev-kit seeds it once and never offers it again.
//
// Every setting is described in ./define.ts. Helpers of the project's own — domain
// fakes, a second database's test function — go in files of their own beside this one.

import * as schema from "../src/db/schema";
import { defineTestProject } from "./define";

export default defineTestProject({
  timezone: "America/Chicago",
  schema,
  // Every environment key the tests read. PostgreSQL's integration branch needs these two;
  // add NEON_DATABASE_NAME / NEON_ROLE_NAME when the project sets them, and any key a test
  // needs for an outside service:
  // envKeys: ["NEON_API_KEY", "NEON_PROJECT_ID"],
  // SQL Server only — the development database the integration tests check first:
  // integrationDatabase: {
  //   setupDoc: "project-documentation/dev-database.md, \"Integration tests\"",
  //   migrations: [{ folder: "src/db/migrations", apply: "SKIP_DB_GUARD=1 npm run db:migrate" }],
  // },
});
