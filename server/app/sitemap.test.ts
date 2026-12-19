import { describe, expect, it } from "vitest";

import { getAllPosts } from "@/lib/blog/posts";

import sitemap from "./sitemap";

describe("sitemap.xml metadata route", () => {
  it("lists only the public marketing, legal, and blog routes on https://lull.family", () => {
    const entries = sitemap();
    const urls = entries.map((entry) => entry.url);

    expect(urls).toEqual(
      expect.arrayContaining([
        "https://lull.family",
        "https://lull.family/privacy",
        "https://lull.family/terms",
        "https://lull.family/support",
        "https://lull.family/blog",
        "https://lull.family/blog/best-free-baby-sleep-trackers-for-i-phone-which-include-nap-advice",
      ]),
    );
    // 5 fixed routes plus one per blog post.
    expect(urls).toHaveLength(5 + getAllPosts().length);
    expect(new Set(urls).size).toBe(urls.length);

    for (const url of urls) {
      expect(url.startsWith("https://lull.family")).toBe(true);
      expect(url).not.toContain("/api");
      expect(url).not.toContain("/join");
      expect(url).not.toContain("/openrouter");
    }
  });
});
