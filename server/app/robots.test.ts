import { describe, expect, it } from "vitest";

import robots from "./robots";

describe("robots.txt metadata route", () => {
  it("allows public pages, disallows private/API/invite routes, and links the sitemap", () => {
    const config = robots();
    const rules = Array.isArray(config.rules) ? config.rules : [config.rules];
    const wildcard = rules.find((rule) => rule.userAgent === "*");

    expect(wildcard).toBeDefined();
    expect(wildcard?.allow).toBe("/");

    const disallowed = Array.isArray(wildcard?.disallow)
      ? wildcard.disallow
      : wildcard?.disallow
        ? [wildcard.disallow]
        : [];
    expect(disallowed).toContain("/api/");
    expect(disallowed).toContain("/join/");
    expect(disallowed).toContain("/openrouter/");
    expect(disallowed).not.toContain("/.well-known/");
    expect(disallowed).not.toContain("/apple-app-site-association");

    expect(config.sitemap).toBe("https://lull.family/sitemap.xml");
  });
});
