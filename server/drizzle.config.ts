import { defineConfig } from "drizzle-kit";

// Used by `pnpm db:generate` only. It compares lib/db/schema.ts with the snapshots in
// drizzle/meta and writes the next SQL migration. It never connects to a database.
export default defineConfig({
  dialect: "postgresql",
  schema: "./lib/db/schema.ts",
  out: "./drizzle",
});
