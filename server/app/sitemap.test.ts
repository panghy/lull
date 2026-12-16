import { describe, expect, it } from "vitest";

import sitemap from "./sitemap";

describe("sitemap.xml metadata route", () => {
  it("lists only the public marketing and legal routes on https://lull.family", () => {
    const entries = sitemap();
    const urls = entries.map((entry) => entry.url);

    expect(urls).toEqual(
      expect.arrayContaining([
        "https://lull.family",
        "https://lull.family/privacy",
        "https://lull.family/terms",
        "https://lull.family/support",
      ]),
    );
    expect(urls).toHaveLength(4);

    for (const url of urls) {
      expect(url.startsWith("https://lull.family")).toBe(true);
      expect(url).not.toContain("/api");
      expect(url).not.toContain("/join");
      expect(url).not.toContain("/openrouter");
    }
  });
});
