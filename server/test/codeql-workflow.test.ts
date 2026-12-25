import { readFileSync } from "node:fs";
import path from "node:path";

import { describe, expect, it } from "vitest";

const WORKFLOW_PATH = path.resolve(import.meta.dirname, "../../.github/workflows/codeql.yml");

describe(".github/workflows/codeql.yml hygiene (LUL-181)", () => {
  const loadWorkflow = () => readFileSync(WORKFLOW_PATH, "utf8");

  it("sets empty top-level permissions and least-privilege job permissions only", () => {
    const raw = loadWorkflow();
    const lines = raw.split(/\r?\n/);

    // Top-level permissions must be strictly empty: `permissions: {}`
    expect(lines).toContain("permissions: {}");

    // Extract job-level permissions block (4-space indented `permissions:` under job)
    const jobPermIdx = lines.findIndex((line) => /^    permissions:\s*$/.test(line));
    expect(jobPermIdx).toBeGreaterThan(-1);

    const jobPerms: Record<string, string> = {};
    for (let i = jobPermIdx + 1; i < lines.length; i += 1) {
      const line = lines[i]!;
      if (/^\s*$/.test(line) || /^\s*#/.test(line)) continue;
      const match = /^      ([a-z-]+):\s*(\S+)\s*$/.exec(line);
      if (!match) break;
      jobPerms[match[1]!] = match[2]!;
    }
    expect(jobPerms).toEqual({
      contents: "read",
      "security-events": "write",
    });
  });

  it("pins every uses: action to a 40-char commit SHA", () => {
    const raw = loadWorkflow();
    const usesMatches = [...raw.matchAll(/^\s*-?\s*uses:\s*(.+)$/gm)].map((m) => m[1]!.trim());
    expect(usesMatches.length).toBeGreaterThanOrEqual(3);

    for (const entry of usesMatches) {
      expect(entry, `unpinned action: ${entry}`).toMatch(
        /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_./-]+@[0-9a-f]{40}(?:\s+#.*)?$/,
      );
    }

    expect(usesMatches.some((u) => u.startsWith("actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"))).toBe(true);
    expect(usesMatches.some((u) => u.startsWith("github/codeql-action/init@536ab0cf61cdc964bbc218ac93b5274e7c297b2c"))).toBe(true);
    expect(usesMatches.some((u) => u.startsWith("github/codeql-action/analyze@536ab0cf61cdc964bbc218ac93b5274e7c297b2c"))).toBe(true);
  });

  it("scans javascript-typescript ONLY with build-mode: none and queries: security-extended (no swift)", () => {
    const raw = loadWorkflow();

    expect(raw).toMatch(/^\s*runs-on:\s*ubuntu-latest\s*$/m);
    expect(raw).toMatch(/^\s*timeout-minutes:\s*15\s*$/m);
    expect(raw).toMatch(/^\s*languages:\s*javascript-typescript\s*$/m);
    expect(raw).toMatch(/^\s*build-mode:\s*none\s*$/m);
    expect(raw).toMatch(/^\s*queries:\s*security-extended\s*$/m);
    expect(raw.toLowerCase()).not.toContain("swift");
  });

  it("configures expected triggers and concurrency", () => {
    const raw = loadWorkflow();

    expect(raw).toMatch(/^\s*push:\s*$/m);
    expect(raw).toMatch(/^\s*pull_request:\s*$/m);
    expect(raw).toMatch(/^\s*schedule:\s*$/m);
    expect(raw).toMatch(/cron:\s*["']17 3 \* \* 1["']/);
    expect(raw).toMatch(/^\s*workflow_dispatch:\s*$/m);
    expect(raw).toContain("server/**");
    expect(raw).toContain("scripts/**");
    expect(raw).toContain(".github/workflows/codeql.yml");
    expect(raw).toMatch(/group:\s*codeql-\$\{\{\s*github\.ref\s*\}\}/);
    expect(raw).toMatch(/cancel-in-progress:\s*true/);
  });
});
