import { describe, expect, it } from "vitest";

import {
  clientKnowsPumped,
  LULL_APP_VERSION_HEADER,
  resolvePatchedFeedingTypes,
} from "./account";

describe("LUL-135 clientKnowsPumped (X-Lull-App-Version)", () => {
  it("uses the x-lull-app-version header name", () => {
    expect(LULL_APP_VERSION_HEADER).toBe("x-lull-app-version");
  });

  it.each([
    ["missing (null)", null],
    ["missing (undefined)", undefined],
    ["empty string", ""],
    ["whitespace only", "   "],
    ["0.9", "0.9"],
    ["0.9.9", "0.9.9"],
    ["1.0", "1.0"],
    ["1.0.0", "1.0.0"],
    ["1.0.1", "1.0.1"],
    ["1.0.2", "1.0.2"],
    ["1.0 with build number", "1.0 (48)"],
    ["1.0.2 with build number", "1.0.2 (2612210900)"],
    ["single component", "1"],
    ["prefixed with v", "v1.1"],
    ["prerelease suffix", "1.1-beta"],
    ["four components", "1.1.0.1"],
    ["non-numeric build", "1.1 (abc)"],
    ["empty parens", "1.1 ()"],
    ["trailing junk", "1.1 (2612220900) extra"],
    ["non-version text", "unknown"],
    ["injection attempt", "1.1; drop"],
    ["oversized header (> 40 chars)", `1.1 (${"1".repeat(35)})`],
    ["oversized whitespace padding (> 40 chars)", `${" ".repeat(41)}1.1`],
    ["oversized build digits (> 16 digits)", `1.1 (${"1".repeat(17)})`],
  ])("returns false for legacy/invalid header: %s", (_label, header) => {
    expect(clientKnowsPumped(header)).toBe(false);
  });

  it.each([
    ["1.1", "1.1"],
    ["1.1.0", "1.1.0"],
    ["trimmed whitespace around 1.1", "  1.1  "],
    ["1.1 with timestamp build", "1.1 (2612220900)"],
    ["1.1.0 with timestamp build", "1.1.0 (2612220900)"],
    ["1.1.1", "1.1.1"],
    ["1.2", "1.2"],
    ["1.2.3", "1.2.3"],
    ["1.10", "1.10"],
    ["2.0", "2.0"],
    ["2.0.1 with build", "2.0.1 (49)"],
  ])("returns true for >= 1.1 header: %s", (_label, header) => {
    expect(clientKnowsPumped(header)).toBe(true);
  });
});

describe("LUL-135 resolvePatchedFeedingTypes", () => {
  it("preserves pumped for legacy clients omitting it", () => {
    expect(resolvePatchedFeedingTypes(["breast", "pumped"], ["breast", "formula"], null)).toEqual([
      "breast",
      "formula",
      "pumped",
    ]);
    expect(resolvePatchedFeedingTypes(["pumped"], [], "1.0.2")).toEqual(["pumped"]);
    expect(resolvePatchedFeedingTypes(["pumped"], ["formula"], "malformed")).toEqual([
      "formula",
      "pumped",
    ]);
  });

  it("allows >= 1.1 clients to remove pumped", () => {
    expect(resolvePatchedFeedingTypes(["breast", "pumped"], ["formula"], "1.1")).toEqual([
      "formula",
    ]);
    expect(resolvePatchedFeedingTypes(["pumped"], [], "1.1 (2612220900)")).toEqual([]);
  });

  it("does not add pumped when not previously stored and deduplicates incoming values", () => {
    expect(resolvePatchedFeedingTypes(["breast"], ["formula", "formula"], null)).toEqual([
      "formula",
    ]);
    expect(
      resolvePatchedFeedingTypes(["breast", "pumped"], ["pumped", "breast", "pumped"], null),
    ).toEqual(["pumped", "breast"]);
  });
});
