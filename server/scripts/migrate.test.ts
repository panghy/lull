import { execFile } from "node:child_process";
import path from "node:path";

import { describe, expect, it } from "vitest";

const SCRIPT = path.resolve(import.meta.dirname, "migrate.mts");
// Nothing listens here. If the script tried to connect, it would fail and exit 1.
const UNREACHABLE = "postgres://nobody:nothing@127.0.0.1:1/none";

interface Run {
  code: number;
  output: string;
}

/** Runs the script the way `pnpm build` does, with only the given variables set. */
function run(args: string[], env: Record<string, string>): Promise<Run> {
  const base = { PATH: process.env.PATH ?? "", HOME: process.env.HOME ?? "" };
  return new Promise((resolve) => {
    execFile(
      process.execPath,
      [SCRIPT, ...args],
      { env: { ...base, ...env, NODE_ENV: "test" }, encoding: "utf8", timeout: 30_000 },
      (error, stdout, stderr) => {
        const code = error ? (typeof error.code === "number" ? error.code : 1) : 0;
        resolve({ code, output: stdout + stderr });
      },
    );
  });
}

describe("scripts/migrate.mts --on-deploy (the build step)", () => {
  it.each([
    ["a preview build", { VERCEL_ENV: "preview" }],
    ["a development build", { VERCEL_ENV: "development" }],
    ["CI or a developer machine", {}],
  ])("never touches a database in %s, even with both URLs set", async (_name, env) => {
    const result = await run(["--on-deploy"], {
      ...env,
      DATABASE_URL: UNREACHABLE,
      DATABASE_URL_UNPOOLED: UNREACHABLE,
    });

    expect(result).toEqual({
      code: 0,
      output: "migrate: skipped (not a Vercel production build)\n",
    });
  });

  it("skips, and says so, in a production build without DATABASE_URL_UNPOOLED", async () => {
    const result = await run(["--on-deploy"], {
      VERCEL_ENV: "production",
      DATABASE_URL: UNREACHABLE,
    });

    expect(result.code).toBe(0);
    expect(result.output).toContain("SKIPPED. DATABASE_URL_UNPOOLED is not set");
  });

  it("migrates in a production build with DATABASE_URL_UNPOOLED, and fails the build when that fails", async () => {
    const result = await run(["--on-deploy"], {
      VERCEL_ENV: "production",
      DATABASE_URL_UNPOOLED: UNREACHABLE,
    });

    // It tried the direct URL (the only one set) and could not connect.
    expect(result.code).toBe(1);
    expect(result.output).toContain("migrate: failed");
  });
});

describe("scripts/migrate.mts (by hand)", () => {
  it("fails without a database URL", async () => {
    const result = await run([], {});

    expect(result.code).toBe(1);
    expect(result.output).toContain("set DATABASE_URL_UNPOOLED (or DATABASE_URL)");
  });

  it("uses DATABASE_URL when there is no direct URL", async () => {
    const result = await run([], { DATABASE_URL: UNREACHABLE });

    expect(result.code).toBe(1);
    expect(result.output).toContain("migrate: failed");
  });
});
