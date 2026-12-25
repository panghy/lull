import { createHash } from "node:crypto";

import { describe, expect, it } from "vitest";

import { POST_SOURCES } from "@/content/blog";

import type { Block, Inline } from "./markdown";
import { formatPostDate, getAllPosts, getPost, parsePost } from "./posts";

const SLUG = "best-free-baby-sleep-trackers-for-i-phone-which-include-nap-advice";

function links(blocks: Block[]): string[] {
  const out: string[] = [];
  const walk = (nodes: Inline[]) => {
    for (const node of nodes) {
      if (node.type === "link") out.push(node.href);
      if (node.type !== "text") walk(node.children);
    }
  };
  for (const block of blocks) {
    if (block.type === "heading" || block.type === "paragraph") walk(block.children);
    if (block.type === "list") block.items.forEach(walk);
    if (block.type === "table") [block.header, ...block.rows].forEach((row) => row.forEach(walk));
  }
  return out;
}

describe("parsePost", () => {
  const valid = '---\ntitle: "T"\ndescription: "D"\nslug: "my-post"\ndate: 2026-12-19\n---\n\nBody\n';

  it("parses a valid post", () => {
    expect(parsePost("my-post", valid)).toMatchObject({
      slug: "my-post",
      title: "T",
      description: "D",
      date: "2026-12-19",
    });
  });

  it("rejects a front matter slug that does not match its registry key", () => {
    expect(() => parsePost("other", valid)).toThrow(/does not match/);
  });

  it("rejects missing fields and bad dates", () => {
    expect(() => parsePost("p", "---\ndescription: D\ndate: 2026-12-19\n---\n")).toThrow(/title/);
    expect(() => parsePost("p", "---\ntitle: T\ndate: 2026-12-19\n---\n")).toThrow(/description/);
    expect(() => parsePost("p", "---\ntitle: T\ndescription: D\ndate: Dec 19\n---\n")).toThrow(/date/);
    expect(() => parsePost("Bad Slug", "---\ntitle: T\ndescription: D\ndate: 2026-12-19\n---\n")).toThrow(/slug/);
  });
});

describe("getAllPosts", () => {
  it("orders posts newest first and finds one by slug", () => {
    const sources = {
      older: "---\ntitle: O\ndescription: D\ndate: 2026-01-01\n---\n",
      newer: "---\ntitle: N\ndescription: D\ndate: 2026-12-01\n---\n",
    };

    expect(getAllPosts(sources).map((post) => post.slug)).toEqual(["newer", "older"]);
    expect(getPost("older", sources)?.title).toBe("O");
    expect(getPost("missing", sources)).toBeUndefined();
  });
});

describe("published posts in content/blog", () => {
  // Pins the article text: the 2026-12-19 agency download plus a final newline, with exactly
  // two edits Clement approved: `?utm_source=openai` stripped from the 4 links that had it, and
  // "Lull: Nap Planner" renamed to "Lull: Baby Sleep & Nap Tracker" (the live App Store name;
  // Apple refused "Lull: Baby Sleep Tracker" because another developer uses it).
  it("keeps the agency article text as supplied, apart from the two approved edits", () => {
    const digest = createHash("sha256").update(POST_SOURCES[SLUG] ?? "").digest("hex");
    expect(digest).toBe("9d6981d64bf1a65714649a15fb45018f80cdb29a2898ecf1462801cf732d8ab8");
    expect(POST_SOURCES[SLUG]).not.toContain("utm_source=openai");
    expect(POST_SOURCES[SLUG]).not.toContain("Lull: Nap Planner");
    expect(POST_SOURCES[SLUG]).not.toContain("Lull: Baby Sleep Tracker");
    expect(POST_SOURCES[SLUG]).toContain("Lull: Baby Sleep & Nap Tracker");
  });

  it("includes the free baby sleep trackers article with its title and safe links", () => {
    const post = getPost(SLUG);
    expect(post).toBeDefined();
    expect(post!.title).toBe("Best Free Baby Sleep Trackers for iPhone: Which Include Nap Advice?");
    expect(post!.date).toBe("2026-12-19");

    const types = post!.blocks.map((block) => block.type);
    expect(types).toContain("table");
    expect(post!.blocks.filter((block) => block.type === "heading").length).toBeGreaterThan(5);

    const hrefs = links(post!.blocks);
    expect(hrefs.length).toBeGreaterThan(10);
    for (const href of hrefs) expect(href).toMatch(/^https:\/\//);
  });

  it("every post parses", () => {
    for (const post of getAllPosts()) expect(post.blocks.length).toBeGreaterThan(0);
  });
});

describe("formatPostDate", () => {
  it("formats in UTC", () => {
    expect(formatPostDate("2026-12-19")).toBe("December 19, 2026");
  });
});

describe("published post: iPhone baby sleep planners under $15", () => {
  const PLANNERS = "best-i-phone-baby-sleep-planners-under-15-a-month-naps-and-bedtime-compared";

  // Pins the article text: the 2026-12-20 agency download plus a final newline, with exactly one
  // edit Clement asked for: `?utm_source=openai` stripped from the 9 links that had it. The article
  // never uses the full app name (only "Lull" / "Lull Standard"), so no name edit was needed.
  it("keeps the agency article text as supplied, apart from the approved tracking-tag removal", () => {
    const source = POST_SOURCES[PLANNERS] ?? "";
    expect(createHash("sha256").update(source).digest("hex")).toBe(
      "ea90c44661c4b8cfe7851436f9d4ed1a3dced09ebf02b4e37c36cbf1f4d8ac50",
    );
    expect(source).not.toMatch(/utm_[a-z]+=/);
  });

  it("parses with its title, date, table, and only https links", () => {
    const post = getPost(PLANNERS);
    expect(post).toBeDefined();
    expect(post!.title).toBe("Best iPhone Baby Sleep Planners Under $15 a Month: Naps and Bedtime Compared");
    expect(post!.date).toBe("2026-12-19");
    expect(post!.blocks.map((block) => block.type)).toContain("table");

    const hrefs = links(post!.blocks);
    expect(hrefs.length).toBeGreaterThan(15);
    for (const href of hrefs) expect(href).toMatch(/^https:\/\//);
  });
});

describe("published post: iPad baby nap and bedtime planners with free trials", () => {
  const IPAD = "best-baby-nap-and-bedtime-planners-for-i-pad-with-free-trials";

  // Pins the article text: the 2026-12-21 agency download plus a final newline, with exactly the
  // two standard edits: `utm_source=openai` stripped from the 10 links that had it (keeping
  // `?scrollTo=true` on the Huckleberry pricing links), and "Lull: Nap Planner" renamed to
  // "Lull: Baby Sleep & Nap Tracker" (the live App Store name).
  it("keeps the agency article text as supplied, apart from the two standard edits", () => {
    const source = POST_SOURCES[IPAD] ?? "";
    expect(createHash("sha256").update(source).digest("hex")).toBe(
      "683719af2938cbd3b9d5c7ed8dc5439ffcc6cb6f3cc40b855c3d587ea21950ec",
    );
    expect(source).not.toMatch(/utm_[a-z]+=/);
    expect(source).not.toContain("Lull: Nap Planner");
    expect(source).toContain("| Lull: Baby Sleep & Nap Tracker |");
    expect(source).toContain("https://huckleberrycare.com/pricing?scrollTo=true)");
  });

  it("parses with its title, date, table, and only https or site links", () => {
    const post = getPost(IPAD);
    expect(post).toBeDefined();
    expect(post!.title).toBe("Best Baby Nap and Bedtime Planners for iPad With Free Trials");
    expect(post!.date).toBe("2026-12-19");
    expect(post!.blocks.map((block) => block.type)).toContain("table");

    const hrefs = links(post!.blocks);
    expect(hrefs.length).toBeGreaterThan(15);
    for (const href of hrefs) expect(href).toMatch(/^https:\/\//);
  });
});

describe("published post: free shared baby tracker apps for parents and a babysitter", () => {
  const SHARED = "best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter";

  // Pins the article text: the 2026-12-23 agency download plus a final newline, with exactly the
  // two standard edits: `utm_source=openai` stripped from the 9 links that had it (keeping
  // `?scrollTo=true` on the Huckleberry pricing link), and "Lull: Nap Planner" renamed to
  // "Lull: Baby Sleep & Nap Tracker" (the live App Store name).
  it("keeps the agency article text as supplied, apart from the two standard edits", () => {
    const source = POST_SOURCES[SHARED] ?? "";
    expect(createHash("sha256").update(source).digest("hex")).toBe(
      "45d82d2eaf3cb28faf4dcd30b23a7dd863c01f003a1b356fc08c54d6bfbdd9a8",
    );
    expect(source).not.toMatch(/utm_[a-z]+=/);
    expect(source).not.toContain("Lull: Nap Planner");
    expect(source).toContain("| **Lull: Baby Sleep & Nap Tracker** |");
    expect(source).toContain("[Lull: Baby Sleep & Nap Tracker](https://lull.family/)");
    expect(source).toContain("https://huckleberrycare.com/pricing?scrollTo=true)");
  });

  it("parses with its title, date, table, and only https or site links", () => {
    const post = getPost(SHARED);
    expect(post).toBeDefined();
    expect(post!.title).toBe("Best Free Shared Baby Tracker Apps for Parents and a Babysitter");
    expect(post!.date).toBe("2026-12-19");
    expect(post!.blocks.map((block) => block.type)).toContain("table");

    const hrefs = links(post!.blocks);
    expect(hrefs.length).toBeGreaterThan(15);
    for (const href of hrefs) expect(href).toMatch(/^https:\/\//);
  });
});

describe("published post: shared baby care apps for six caregivers under $15 a month", () => {
  const SIX_CAREGIVERS = "best-shared-baby-care-apps-for-six-caregivers-under-15-a-month-total";

  // Pins the verbatim 2026-12-25 agency download plus a single trailing newline (no utm_ tags or
  // legacy app names were present in the supplied file, so zero edits were needed).
  it("keeps the agency article text verbatim with no tracking parameters", () => {
    const source = POST_SOURCES[SIX_CAREGIVERS] ?? "";
    expect(createHash("sha256").update(source).digest("hex")).toBe(
      "25180fd92e326521c44284fa9c2616b47c603707cba97eb0d2c59fb155255e6e",
    );
    expect(source).not.toMatch(/utm_/i);
  });

  it("parses with its title, date, table, ordered list, and only https links", () => {
    const post = getPost(SIX_CAREGIVERS);
    expect(post).toBeDefined();
    expect(post!.title).toBe("Best Shared Baby Care Apps for Six Caregivers Under $15 a Month Total");
    expect(post!.date).toBe("2026-12-19");
    expect(post!.blocks.some((block) => block.type === "table")).toBe(true);
    expect(post!.blocks.some((block) => block.type === "list" && block.ordered)).toBe(true);

    const hrefs = links(post!.blocks);
    expect(hrefs.length).toBeGreaterThan(15);
    for (const href of hrefs) {
      expect(href).toMatch(/^https:\/\//);
      expect(href).not.toMatch(/utm_/i);
    }
  });
});
