import { readFileSync } from "node:fs";
import path from "node:path";

import { describe, expect, it, vi } from "vitest";

import { normalizeDatabaseUrl } from "./client";

describe("normalizeDatabaseUrl", () => {
  it.each([
    [
      "sslmode=require",
      "postgresql://user:pass@example.com:5432/neondb?sslmode=require",
      "postgresql://user:pass@example.com:5432/neondb?sslmode=verify-full",
    ],
    [
      "sslmode=prefer",
      "postgres://user:pass@example.com/neondb?sslmode=prefer",
      "postgres://user:pass@example.com/neondb?sslmode=verify-full",
    ],
    [
      "sslmode=verify-ca",
      "postgresql://user:pass@example.com/neondb?sslmode=verify-ca",
      "postgresql://user:pass@example.com/neondb?sslmode=verify-full",
    ],
    [
      "case-insensitive sslmode=REQUIRE",
      "postgresql://user:pass@example.com/neondb?sslmode=REQUIRE",
      "postgresql://user:pass@example.com/neondb?sslmode=verify-full",
    ],
    [
      "case-insensitive sslmode=Prefer",
      "postgresql://user:pass@example.com/neondb?sslmode=Prefer",
      "postgresql://user:pass@example.com/neondb?sslmode=verify-full",
    ],
    [
      "case-insensitive sslmode=Verify-CA",
      "postgresql://user:pass@example.com/neondb?sslmode=Verify-CA",
      "postgresql://user:pass@example.com/neondb?sslmode=verify-full",
    ],
    [
      "uselibpqcompat=false with sslmode=require",
      "postgresql://user:pass@example.com/neondb?uselibpqcompat=false&sslmode=require",
      "postgresql://user:pass@example.com/neondb?uselibpqcompat=false&sslmode=verify-full",
    ],
    [
      "empty sslrootcert with sslmode=require",
      "postgresql://user:pass@example.com/neondb?sslrootcert=&sslmode=require",
      "postgresql://user:pass@example.com/neondb?sslrootcert=&sslmode=verify-full",
    ],
    [
      "preserves all other query parameters",
      "postgresql://user:pass@example.com:5432/neondb?channel_binding=require&sslmode=require&connect_timeout=10&application_name=lull",
      "postgresql://user:pass@example.com:5432/neondb?channel_binding=require&sslmode=verify-full&connect_timeout=10&application_name=lull",
    ],
  ])("rewrites %s to sslmode=verify-full", (_label, input, expected) => {
    expect(normalizeDatabaseUrl(input)).toBe(expected);
  });

  it.each([
    [
      "sslmode=verify-full",
      "postgresql://user:pass@example.com/neondb?sslmode=verify-full&channel_binding=require",
    ],
    ["sslmode=disable", "postgresql://user:pass@localhost:5432/postgres?sslmode=disable"],
    ["sslmode=no-verify", "postgresql://user:pass@example.com/neondb?sslmode=no-verify"],
    ["sslmode=allow", "postgresql://user:pass@example.com/neondb?sslmode=allow"],
    [
      "uselibpqcompat=true",
      "postgresql://user:pass@example.com/neondb?uselibpqcompat=true&sslmode=require",
    ],
    [
      "uselibpqcompat=TRUE (case-insensitive)",
      "postgresql://user:pass@example.com/neondb?uselibpqcompat=TRUE&sslmode=prefer",
    ],
    [
      "non-empty sslrootcert",
      "postgresql://user:pass@example.com/neondb?sslmode=verify-ca&sslrootcert=/etc/ssl/certs/ca.pem",
    ],
    [
      "sslrootcert=system",
      "postgresql://user:pass@example.com/neondb?sslmode=require&sslrootcert=system",
    ],
    ["missing sslmode", "postgresql://user:pass@example.com/neondb"],
    ["missing sslmode with other params", "postgresql://user:pass@example.com/neondb?connect_timeout=5"],
  ])("leaves %s untouched", (_label, input) => {
    expect(normalizeDatabaseUrl(input)).toBe(input);
  });

  it.each(["", "not-a-url", "://missing-scheme", "postgres://[invalid-ipv6"])(
    "returns malformed string %j unchanged without throwing or logging",
    (raw) => {
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
      const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
      try {
        expect(normalizeDatabaseUrl(raw)).toBe(raw);
        expect(errorSpy).not.toHaveBeenCalled();
        expect(warnSpy).not.toHaveBeenCalled();
        expect(logSpy).not.toHaveBeenCalled();
      } finally {
        errorSpy.mockRestore();
        warnSpy.mockRestore();
        logSpy.mockRestore();
      }
    },
  );

  it("is reused by server/lib/db/client.ts, server/scripts/migrate.mts, and server/scripts/comp.mts", () => {
    const serverRoot = path.resolve(import.meta.dirname, "../..");
    for (const rel of ["lib/db/client.ts", "scripts/migrate.mts", "scripts/comp.mts"]) {
      const source = readFileSync(path.join(serverRoot, rel), "utf8");
      expect(source, rel).toContain("normalizeDatabaseUrl(");
    }
  });
});
