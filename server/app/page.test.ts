import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, describe, expect, it } from "vitest";

import { getPost } from "@/lib/blog/posts";

import { APP_STORE_PRELAUNCH_LABEL, APP_STORE_URL } from "./_components/appStore";
import HomePage, { metadata as homeMetadata } from "./page";

const ORIGINAL_APP_STORE_LIVE = process.env.NEXT_PUBLIC_APP_STORE_LIVE;

afterEach(() => {
  if (ORIGINAL_APP_STORE_LIVE === undefined) {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
  } else {
    process.env.NEXT_PUBLIC_APP_STORE_LIVE = ORIGINAL_APP_STORE_LIVE;
  }
});

function renderHome(): string {
  return renderToStaticMarkup(React.createElement(HomePage));
}

function extractElements(html: string, tagName: string): string[] {
  const results: string[] = [];
  const tokenRe = new RegExp(`<(\\/?)${tagName}(?=[\\s>/])[^>]*>`, "gi");
  let depth = 0;
  let start = -1;

  for (const match of html.matchAll(tokenRe)) {
    const token = match[0];
    const isClosing = match[1] === "/";
    const isSelfClosing = token.endsWith("/>");
    const index = match.index ?? 0;

    if (!isClosing) {
      if (depth === 0) {
        start = index;
      }
      if (!isSelfClosing) {
        depth += 1;
      } else if (depth === 0) {
        results.push(html.slice(start, index + token.length));
        start = -1;
      }
    } else if (depth > 0) {
      depth -= 1;
      if (depth === 0 && start !== -1) {
        results.push(html.slice(start, index + token.length));
        start = -1;
      }
    }
  }

  return results;
}

function extractOpeningTag(elementHtml: string): string {
  const end = elementHtml.indexOf(">");
  return end === -1 ? elementHtml : elementHtml.slice(0, end + 1);
}

function extractInnerHtml(elementHtml: string, tagName: string): string {
  const openEnd = elementHtml.indexOf(">");
  const closeStart = elementHtml.toLowerCase().lastIndexOf(`</${tagName.toLowerCase()}>`);
  if (openEnd === -1 || closeStart === -1 || closeStart <= openEnd) {
    return "";
  }
  return elementHtml.slice(openEnd + 1, closeStart);
}

function extractDivsMatching(html: string, predicate: (openTag: string) => boolean): string[] {
  const matches: string[] = [];
  const tokenRe = /<(\/?)div(?=[\s>/])[^>]*>/gi;
  const openStarts: number[] = [];

  for (const match of html.matchAll(tokenRe)) {
    const token = match[0];
    const isClosing = match[1] === "/";
    const isSelfClosing = token.endsWith("/>");
    const index = match.index ?? 0;

    if (!isClosing) {
      if (isSelfClosing) {
        if (predicate(token)) {
          matches.push(token);
        }
      } else {
        openStarts.push(index);
      }
    } else {
      const start = openStarts.pop();
      if (start !== undefined) {
        const block = html.slice(start, index + token.length);
        if (predicate(extractOpeningTag(block))) {
          matches.push(block);
        }
      }
    }
  }

  return matches;
}

function extractJsonLdScripts(html: string): string[] {
  const matches = [...html.matchAll(/<script\b[^>]*type="application\/ld\+json"[^>]*>([\s\S]*?)<\/script>/gi)];
  return matches.map((m) => m[1] ?? "");
}

function assertNoFocusableDescendants(fragment: string, label: string): void {
  expect(fragment, `${label} must not contain links with href`).not.toMatch(/<a\b[^>]*\bhref=/i);
  expect(fragment, `${label} must not contain buttons`).not.toMatch(/<button\b/i);
  expect(fragment, `${label} must not contain inputs`).not.toMatch(/<input\b/i);
  expect(fragment, `${label} must not contain selects`).not.toMatch(/<select\b/i);
  expect(fragment, `${label} must not contain textareas`).not.toMatch(/<textarea\b/i);
  expect(fragment, `${label} must not contain tabindex`).not.toMatch(/\btabindex\s*=/i);
  expect(fragment, `${label} must not contain interactive summary/details`).not.toMatch(
    /<(?:summary|details)\b/i,
  );
}

describe("lull.family homepage crawlability & JSON-LD (LUL-158)", () => {
  it("keeps <header> nav-only and places the single <h1> and hero section inside <main>", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();

    const headers = extractElements(html, "header");
    const mains = extractElements(html, "main");
    const h1s = extractElements(html, "h1");

    expect(headers).toHaveLength(1);
    expect(mains).toHaveLength(1);
    expect(h1s).toHaveLength(1);

    const headerHtml = headers[0]!;
    const mainHtml = mains[0]!;

    // <header> wraps ONLY <nav class="lull-nav" aria-label="Primary">.
    const headerNavs = extractElements(headerHtml, "nav");
    expect(headerNavs).toHaveLength(1);
    expect(extractOpeningTag(headerNavs[0]!)).toContain('class="lull-nav"');
    expect(extractOpeningTag(headerNavs[0]!)).toContain('aria-label="Primary"');
    expect(headerHtml).not.toContain("<h1");
    expect(headerHtml).not.toContain("Restful nights, calmer days.");
    expect(headerHtml).not.toContain("lull-hero");

    const headerWithoutNav = extractInnerHtml(headerHtml, "header").replace(headerNavs[0]!, "").trim();
    expect(headerWithoutNav).toBe("");
    expect(extractOpeningTag(headerHtml)).toContain("background:var(--night-bg-top)");

    // <main> opens with the hero <section id="top"> containing <h1>, hero copy, and starfield.
    const mainSections = extractElements(mainHtml, "section");
    expect(mainSections.length).toBeGreaterThanOrEqual(5);
    const heroSection = mainSections[0]!;
    expect(extractOpeningTag(heroSection)).toContain('id="top"');
    expect(extractOpeningTag(heroSection)).toContain(
      "linear-gradient(180deg, var(--night-bg-top) 0%, var(--night-bg) 62%, var(--night-bg) 100%)",
    );
    expect(heroSection).toContain('class="stars"');
    expect(heroSection).toContain('class="lull-hero"');
    expect(heroSection).toContain("<h1");
    expect(heroSection).toContain("Restful nights, calmer days.");
    expect(heroSection).toContain(
      "Log naps, feeds, and stirs in seconds. Lull quietly adapts the rest of the day.",
    );
    expect(heroSection).toContain("Free manual logging forever · Up to 6 caregivers");
  });

  it("marks every decorative phone and UI mockup block aria-hidden=\"true\" with zero focusable descendants", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();

    // All 3 "How it works" HTML/CSS UI mockup cards have aria-hidden="true" and zero focusable descendants.
    const howVisuals = extractDivsMatching(html, (tag) => /\bclass="[^"]*\blull-how-visual\b/.test(tag));
    expect(howVisuals).toHaveLength(3);
    for (const [idx, block] of howVisuals.entries()) {
      expect(extractOpeningTag(block), `lull-how-visual #${idx + 1}`).toContain('aria-hidden="true"');
      assertNoFocusableDescendants(block, `lull-how-visual #${idx + 1}`);
    }

    // Hero phone mockup group has aria-hidden="true" and zero focusable descendants.
    const heroPhones = extractDivsMatching(html, (tag) => /\bclass="[^"]*\blull-hero-phones\b/.test(tag));
    expect(heroPhones).toHaveLength(1);
    expect(extractOpeningTag(heroPhones[0]!)).toContain('aria-hidden="true"');
    assertNoFocusableDescendants(heroPhones[0]!, "lull-hero-phones");

    // Every rendered PhoneFrame (.lull-phone) across Hero, Families, and Pricing is inside an aria-hidden="true" div.
    const allPhones = extractDivsMatching(html, (tag) => /\bclass="[^"]*\blull-phone\b/.test(tag));
    expect(allPhones).toHaveLength(4);

    const ariaHiddenDivs = extractDivsMatching(html, (tag) => /\baria-hidden="true"/.test(tag));
    // Every aria-hidden="true" div must have zero focusable descendants and must not hide real copy/cards/FAQs.
    for (const [idx, block] of ariaHiddenDivs.entries()) {
      assertNoFocusableDescendants(block, `aria-hidden div #${idx + 1}`);
      expect(block).not.toMatch(/<h[1-6]\b/i);
      expect(block).not.toContain("lull-pricing-card");
      expect(block).not.toContain("lull-faq-item");
    }

    // Verify every single screenshot phone mockup lives inside an aria-hidden="true" container.
    const hiddenCombined = ariaHiddenDivs.join("\n");
    for (const screenshot of [
      "/screenshots/chat.webp",
      "/screenshots/home.webp",
      "/screenshots/subscription.webp",
      "/screenshots/plans.webp",
    ]) {
      expect(hiddenCombined, `screenshot ${screenshot} must be inside aria-hidden="true"`).toContain(
        `src="${screenshot}"`,
      );
    }
  });

  it("emits valid, XSS-safe SoftwareApplication + Organization JSON-LD matching LUL-158 spec", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();

    const scripts = extractJsonLdScripts(html);
    expect(scripts).toHaveLength(1);
    const rawJson = scripts[0]!;

    // Zero raw `<` inside the script body.
    expect(rawJson).not.toContain("<");

    // Source explicitly escapes `<` as `\u003c` for XSS safety.
    const pageSource = fs.readFileSync(path.resolve(import.meta.dirname, "./page.tsx"), "utf8");
    expect(pageSource).toContain('replace(/</g, "\\\\u003c")');

    // Never leak managed model IDs or vendor names (CISO Rule #3).
    expect(rawJson).not.toMatch(/claude|anthropic|openai|gpt-|gemini|haiku|sonnet|opus/i);

    const parsed = JSON.parse(rawJson) as {
      "@context": string;
      "@graph": Array<Record<string, unknown>>;
    };
    expect(parsed["@context"]).toBe("https://schema.org");
    expect(Array.isArray(parsed["@graph"])).toBe(true);
    expect(parsed["@graph"]).toHaveLength(2);

    const org = parsed["@graph"].find((node) => node["@type"] === "Organization");
    const app = parsed["@graph"].find((node) => node["@type"] === "SoftwareApplication");

    expect(org).toEqual({
      "@type": "Organization",
      "@id": "https://lull.family/#organization",
      name: "Lull",
      url: "https://lull.family",
      logo: "https://lull.family/lull-icon.png",
      sameAs: [APP_STORE_URL],
    });

    expect(app).toEqual({
      "@type": "SoftwareApplication",
      name: "Lull: Baby Sleep & Nap Tracker",
      operatingSystem: "iOS, iPadOS, watchOS",
      applicationCategory: "LifestyleApplication",
      url: APP_STORE_URL,
      downloadUrl: APP_STORE_URL,
      description:
        "Log sleep, feeds and diapers in seconds and get a gentle plan for naps and bedtime that the whole family can share.",
      offers: {
        "@type": "Offer",
        price: "0",
        priceCurrency: "USD",
      },
      publisher: {
        "@id": "https://lull.family/#organization",
      },
    });

    // Explicitly verify forbidden fields are absent: no aggregateRating, no reviews, no subscription pricing tiers.
    expect(app).not.toHaveProperty("aggregateRating");
    expect(app).not.toHaveProperty("review");
    expect(app).not.toHaveProperty("reviews");
    expect(Array.isArray(app?.offers)).toBe(false);
    expect(rawJson).not.toContain("12.99");
    expect(rawJson).not.toContain("24.99");
    expect(rawJson).not.toContain("1.99");
  });

  it("omits App Store URLs from JSON-LD when NEXT_PUBLIC_APP_STORE_LIVE is false", () => {
    process.env.NEXT_PUBLIC_APP_STORE_LIVE = "false";
    const html = renderHome();

    const scripts = extractJsonLdScripts(html);
    expect(scripts).toHaveLength(1);
    const rawJson = scripts[0]!;
    expect(rawJson).not.toContain("<");
    expect(rawJson).not.toContain(APP_STORE_URL);

    const parsed = JSON.parse(rawJson) as {
      "@context": string;
      "@graph": Array<Record<string, unknown>>;
    };
    const org = parsed["@graph"].find((node) => node["@type"] === "Organization");
    const app = parsed["@graph"].find((node) => node["@type"] === "SoftwareApplication");

    expect(org).toEqual({
      "@type": "Organization",
      "@id": "https://lull.family/#organization",
      name: "Lull",
      url: "https://lull.family",
      logo: "https://lull.family/lull-icon.png",
    });
    expect(app).toMatchObject({
      "@type": "SoftwareApplication",
      name: "Lull: Baby Sleep & Nap Tracker",
      operatingSystem: "iOS, iPadOS, watchOS",
      applicationCategory: "LifestyleApplication",
      url: "https://lull.family",
      offers: {
        "@type": "Offer",
        price: "0",
        priceCurrency: "USD",
      },
      publisher: {
        "@id": "https://lull.family/#organization",
      },
    });
    expect(app).not.toHaveProperty("downloadUrl");
  });
});

const HTML_ENTITIES: Record<string, string> = {
  "&amp;": "&",
  "&#x27;": "'",
  "&apos;": "'",
  "&quot;": '"',
  "&lt;": "<",
  "&gt;": ">",
};

function decodeEntities(text: string): string {
  return text.replace(/&(amp|#x27|apos|quot|lt|gt);/g, (entity) => HTML_ENTITIES[entity] ?? entity);
}

function stripHtmlTags(html: string, replacement = " "): string {
  let out = "";
  let i = 0;
  while (i < html.length) {
    if (html[i] === "<") {
      const close = html.indexOf(">", i + 1);
      if (close === -1) {
        out += html.slice(i);
        break;
      }
      if (close > i + 1) {
        out += replacement;
        i = close + 1;
        continue;
      }
    }
    out += html[i];
    i += 1;
  }
  return out;
}

function stripTags(html: string): string {
  return decodeEntities(stripHtmlTags(html, " ").replace(/\s+/g, " ").trim());
}

describe("lull.family Apple Watch homepage updates (LUL-161)", () => {
  it("updates Hero eyebrow, Footer line, and <160 char LANDING_DESCRIPTION for Apple Watch while keeping Hero clean", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const liveHtml = renderHome();
    const liveMains = extractElements(liveHtml, "main");
    const liveFooters = extractElements(liveHtml, "footer");
    expect(liveMains).toHaveLength(1);
    expect(liveFooters).toHaveLength(1);

    const liveHero = extractElements(liveMains[0]!, "section")[0]!;
    expect(decodeEntities(liveHero)).toContain(
      "iPhone, iPad & Apple Watch · iOS/iPadOS 26 · watchOS 26 or later",
    );
    // Keep hero clean — no "New in Lull 1.1" or changelog banner in hero.
    expect(liveHero).not.toMatch(/New in Lull|Lull 1\.1|changelog/i);
    expect(decodeEntities(liveFooters[0]!)).toContain(
      "iPhone, iPad & Apple Watch (iOS 26, watchOS 26)",
    );

    // Pre-launch branch.
    process.env.NEXT_PUBLIC_APP_STORE_LIVE = "false";
    const preHtml = renderHome();
    const preHero = extractElements(extractElements(preHtml, "main")[0]!, "section")[0]!;
    const preFooter = extractElements(preHtml, "footer")[0]!;
    expect(decodeEntities(preHero)).toContain("Coming soon · iPhone, iPad & Apple Watch");
    expect(preHero).not.toMatch(/New in Lull|Lull 1\.1|changelog/i);
    expect(decodeEntities(preFooter)).toContain(
      "Coming soon for iPhone, iPad & Apple Watch (iOS 26, watchOS 26)",
    );

    // LANDING_DESCRIPTION includes Apple Watch and is strictly under 160 characters.
    const metaDesc = String(homeMetadata.description ?? "");
    const ogDesc = String((homeMetadata.openGraph as Record<string, unknown> | undefined)?.description ?? "");
    const twitterDesc = String((homeMetadata.twitter as Record<string, unknown> | undefined)?.description ?? "");
    expect(metaDesc).toContain("Apple Watch");
    expect(metaDesc.length).toBeGreaterThan(0);
    expect(metaDesc.length).toBeLessThan(160);
    expect(ogDesc).toBe(metaDesc);
    expect(twitterDesc).toBe(metaDesc);
    expect(metaDesc).not.toMatch(/claude|anthropic|openai|gpt-|gemini|haiku|sonnet|opus/i);
  });

  it("renders #apple-watch directly before #families with word-for-word copy, gated CTA, #watch-setup link, and decorative aria-hidden Watch illustration", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();
    const mainHtml = extractElements(html, "main")[0]!;
    const sections = extractElements(mainHtml, "section");
    const sectionIds = sections.map((sec) => {
      const m = /\bid="([^"]+)"/.exec(extractOpeningTag(sec));
      return m?.[1] ?? "";
    });

    const watchIdx = sectionIds.indexOf("apple-watch");
    const familiesIdx = sectionIds.indexOf("families");
    expect(watchIdx).toBeGreaterThan(0);
    expect(familiesIdx).toBe(watchIdx + 1);

    const watchSection = sections[watchIdx]!;
    const watchText = decodeEntities(watchSection);

    // Exact h2 heading (no extra h1).
    expect(watchSection).not.toContain("<h1");
    const h2s = extractElements(watchSection, "h2");
    expect(h2s).toHaveLength(1);
    expect(stripTags(h2s[0]!)).toBe("Baby logging, right from your wrist.");

    // Exact body copy.
    expect(watchText).toContain(
      "Check how long your baby has been awake or asleep. Press and hold Asleep or Woke up to log sleep, or record bottles, breastfeeding and diaper changes on Apple Watch.",
    );

    // Exact 3 feature lines (title + one-sentence body each).
    expect(watchText).toContain("Glance, then get back to your day.");
    expect(watchText).toContain("Watch face complications show awake or asleep time at a glance.");
    expect(watchText).toContain("A little room to undo.");
    expect(watchText).toContain("Every log from your wrist can be undone for 10 seconds.");
    expect(watchText).toContain("One shared family log.");
    expect(watchText).toContain(
      "Logs sync through your paired iPhone, and queue offline until it's back in reach.",
    );

    // Visible free/paid line.
    expect(watchText).toContain(
      "Manual logging, history and sync for up to 6 caregivers stay free. Adaptive AI planning and Ask Lull chat require a paid plan.",
    );

    // Primary CTA (live) via getAppStoreCta.
    const liveCtaRe = new RegExp(
      `<a\\b[^>]*href="${APP_STORE_URL.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}"[^>]*rel="noopener noreferrer"[^>]*>\\s*Get Lull on the App Store\\s*<\\/a>`,
    );
    expect(watchSection).toMatch(liveCtaRe);

    // Secondary link to #watch-setup.
    expect(watchSection).toMatch(
      /<a\b[^>]*href="#watch-setup"[^>]*>\s*Already have Lull\? Set up Apple Watch\s*<\/a>/,
    );

    // Small note.
    expect(watchText).toContain(
      "Included with Lull 1.1. Requires a paired iPhone and Apple Watch running watchOS 26 or later; the iPhone app requires iOS 26.",
    );

    // Decorative Watch visual is aria-hidden="true" with zero focusable descendants and zero headings.
    const watchVisuals = extractDivsMatching(
      watchSection,
      (tag) => /\bclass="[^"]*\blull-watch-visual\b/.test(tag),
    );
    expect(watchVisuals).toHaveLength(1);
    expect(extractOpeningTag(watchVisuals[0]!)).toContain('aria-hidden="true"');
    assertNoFocusableDescendants(watchVisuals[0]!, "lull-watch-visual");
    expect(watchVisuals[0]!).not.toMatch(/<h[1-6]\b/i);

    // Pre-launch gating on #apple-watch CTA.
    process.env.NEXT_PUBLIC_APP_STORE_LIVE = "false";
    const preHtml = renderHome();
    const preWatchSection = extractElements(extractElements(preHtml, "main")[0]!, "section")[watchIdx]!;
    expect(preWatchSection).not.toContain(APP_STORE_URL);
    expect(preWatchSection).not.toContain("Get Lull on the App Store");
    expect(preWatchSection).toMatch(
      new RegExp(`<a\\b[^>]*href="#pricing"[^>]*>\\s*${APP_STORE_PRELAUNCH_LABEL}\\s*<\\/a>`),
    );
  });

  it("adds Apple Watch FAQs (with id=\"watch-setup\") and updates Android FAQ without adding FAQPage JSON-LD", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();
    const mainHtml = extractElements(html, "main")[0]!;
    const faqSection = extractElements(mainHtml, "section").find((sec) =>
      /\bid="faq"/.test(extractOpeningTag(sec)),
    );
    expect(faqSection).toBeDefined();

    const details = extractElements(faqSection!, "details");
    expect(details).toHaveLength(9);
    for (const item of details) {
      expect(extractOpeningTag(item)).not.toMatch(/\sopen(?:=|\s|>)/);
    }

    const byQuestion = new Map<string, { openTag: string; answer: string }>();
    for (const item of details) {
      const summary = extractElements(item, "summary")[0] ?? "";
      const answerP = extractElements(item, "p")[0] ?? "";
      byQuestion.set(stripTags(summary), {
        openTag: extractOpeningTag(item),
        answer: stripTags(answerP),
      });
    }

    const watchSetup = byQuestion.get("How do I get Lull on Apple Watch?");
    expect(watchSetup).toBeDefined();
    expect(watchSetup?.openTag).toContain('id="watch-setup"');
    expect(watchSetup?.answer).toBe(
      "Lull for Apple Watch comes with the iPhone app and needs watchOS 26 or later. If Automatic App Install is on, it appears on your watch by itself. Otherwise open the Watch app on your iPhone, go to Available Apps and tap Install. With your iPhone nearby, the watch signs in on its own. Then add a Lull complication to your watch face.",
    );

    const autoDetect = byQuestion.get("Does Lull detect sleep automatically on Apple Watch?");
    expect(autoDetect?.answer).toBe(
      "No. You log sleep yourself with a press and hold on Asleep or Woke up. Apple Watch is not a baby sleep sensor or a medical monitor.",
    );

    const androidFaq = byQuestion.get("Is there an Android version?");
    expect(androidFaq?.answer).toBe(
      "Not yet. Lull runs on iPhone and iPad (iOS/iPadOS 26), with an Apple Watch companion (watchOS 26 or later, paired with an iPhone).",
    );

    // Schema rule: NO FAQPage JSON-LD added; existing 2-node @graph unchanged.
    const scripts = extractJsonLdScripts(html);
    expect(scripts).toHaveLength(1);
    expect(scripts[0]).not.toContain("FAQPage");
    const parsed = JSON.parse(scripts[0]!) as { "@graph": Array<Record<string, unknown>> };
    expect(parsed["@graph"]).toHaveLength(2);
  });

  it("renders \"Comparing baby trackers?\" block inside <main> after #faq and directly above <footer> with exact live post metadata", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();
    const mainHtml = extractElements(html, "main")[0]!;
    const sections = extractElements(mainHtml, "section");
    const faqIdx = sections.findIndex((sec) => /\bid="faq"/.test(extractOpeningTag(sec)));
    expect(faqIdx).toBeGreaterThan(0);
    // Directly after #faq and last section inside <main> (right above <footer>).
    expect(sections.length).toBe(faqIdx + 2);

    const compareSection = sections[faqIdx + 1]!;
    expect(mainHtml.indexOf(compareSection)).toBeGreaterThan(mainHtml.indexOf(sections[faqIdx]!));
    expect(html.indexOf(compareSection)).toBeLessThan(html.indexOf("<footer"));
    expect(compareSection).not.toContain("<h1");

    const h2s = extractElements(compareSection, "h2");
    expect(h2s).toHaveLength(1);
    expect(stripTags(h2s[0]!)).toBe("Comparing baby trackers?");

    // Zero claim that these posts review Apple Watch.
    expect(decodeEntities(compareSection)).not.toMatch(/apple watch|watchos/i);

    const slug1 = "best-free-baby-sleep-trackers-for-i-phone-which-include-nap-advice";
    const slug2 = "best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter";
    const post1 = getPost(slug1);
    const post2 = getPost(slug2);
    expect(post1).toBeDefined();
    expect(post2).toBeDefined();

    // Strictly relative links ONLY to the two live posts (zero unpublished or other blog links).
    const hrefs = [...compareSection.matchAll(/<a\b[^>]*\bhref="([^"]+)"/gi)].map((m) => m[1]);
    expect(hrefs).toEqual([`/blog/${slug1}`, `/blog/${slug2}`]);

    const compareText = decodeEntities(compareSection);
    expect(compareText).toContain(post1!.title);
    expect(compareText).toContain(post1!.description);
    expect(compareText).toContain(post2!.title);
    expect(compareText).toContain(post2!.description);
  });

  it("styles the Apple Watch visual and comparison grid responsively without horizontal overflow", () => {
    const css = fs.readFileSync(path.resolve(import.meta.dirname, "./globals.css"), "utf8");
    expect(css).toMatch(/\.lull-watch-visual\b/);
    expect(css).toMatch(/\.lull-compare-grid\b/);
    expect(css).toMatch(/\.lull-watch-case\b[\s\S]*max-width:\s*100%/);
    expect(css).toMatch(/\.lull-watch-screen\b[\s\S]*aspect-ratio:\s*410\s*\/\s*502/);
    expect(css).toMatch(/\.lull-watch-back\b[\s\S]*opacity:\s*0\.\d+/);
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-watch-back\s*\{[^}]*display:\s*none/);

    // PR #394 review NIT: hover color on .lull-compare-title is driven by CSS, not overridden inline.
    expect(css).toMatch(/\.lull-compare-title\s*\{[^}]*color:\s*var\(--accent\)/);
    expect(css).toMatch(
      /\.lull-compare-card:hover\s+\.lull-compare-title\s*\{[^}]*color:\s*var\(--accent-hover\)/,
    );
    const html = renderHome();
    const compareTitleTags = [...html.matchAll(/<h3\b[^>]*class="[^"]*\blull-compare-title\b[^"]*"[^>]*>/gi)];
    expect(compareTitleTags).toHaveLength(2);
    for (const [tag] of compareTitleTags) {
      expect(tag).not.toMatch(/\bcolor\s*:/i);
    }
  });

  it("renders both real 410x502 App Store Watch screenshots inside aria-hidden #apple-watch bezels", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();
    const mainHtml = extractElements(html, "main")[0]!;
    const watchSection = extractElements(mainHtml, "section").find((sec) =>
      /\bid="apple-watch"/.test(extractOpeningTag(sec)),
    );
    expect(watchSection).toBeDefined();

    const watchVisuals = extractDivsMatching(
      watchSection!,
      (tag) => /\bclass="[^"]*\blull-watch-visual\b/.test(tag),
    );
    expect(watchVisuals).toHaveLength(1);
    const visual = watchVisuals[0]!;
    expect(extractOpeningTag(visual)).toContain('aria-hidden="true"');
    assertNoFocusableDescendants(visual, "lull-watch-visual");
    expect(visual).not.toMatch(/<h[1-6]\b/i);
    expect(visual).not.toMatch(/<svg\b/i);

    // Front watch (watch-awake) and back overlapping watch (watch-nursing) inside sleek CSS bezels.
    const backWatches = extractDivsMatching(
      visual,
      (tag) => /\bclass="[^"]*\blull-watch-back\b/.test(tag),
    );
    const frontWatches = extractDivsMatching(
      visual,
      (tag) => /\bclass="[^"]*\blull-watch-front\b/.test(tag),
    );
    expect(backWatches).toHaveLength(1);
    expect(frontWatches).toHaveLength(1);
    expect(backWatches[0]).toContain('src="/screenshots/watch-nursing.webp"');
    expect(frontWatches[0]).toContain('src="/screenshots/watch-awake.webp"');
    expect(backWatches[0]).toContain('width="410"');
    expect(backWatches[0]).toContain('height="502"');
    expect(backWatches[0]).toContain('loading="lazy"');
    expect(frontWatches[0]).toContain('width="410"');
    expect(frontWatches[0]).toContain('height="502"');
    expect(frontWatches[0]).toContain('loading="lazy"');

    // Both WebP assets exist on disk in server/public/screenshots/ with exact 410x502 dimensions.
    const screenshotsDir = path.resolve(import.meta.dirname, "../public/screenshots");
    for (const file of ["watch-awake.webp", "watch-nursing.webp"]) {
      const buf = fs.readFileSync(path.join(screenshotsDir, file));
      expect(buf.length, `${file} must be non-empty`).toBeGreaterThanOrEqual(30);
      expect(buf.subarray(0, 4).toString("ascii")).toBe("RIFF");
      expect(buf.subarray(8, 12).toString("ascii")).toBe("WEBP");
      const chunk = buf.subarray(12, 16).toString("ascii");
      let width = 0;
      let height = 0;
      if (chunk === "VP8 ") {
        width = buf.readUInt16LE(26) & 0x3fff;
        height = buf.readUInt16LE(28) & 0x3fff;
      } else if (chunk === "VP8X") {
        width = 1 + buf.readUIntLE(24, 3);
        height = 1 + buf.readUIntLE(27, 3);
      } else if (chunk === "VP8L") {
        const bits = buf.readUInt32LE(21);
        width = (bits & 0x3fff) + 1;
        height = ((bits >> 14) & 0x3fff) + 1;
      }
      expect({ file, width, height }).toEqual({ file, width: 410, height: 502 });
    }
  });

  it("updates front watch-awake.webp alt text for v1.1.2 without mentioning awake duration (LUL-176)", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const html = renderHome();
    const mainHtml = extractElements(html, "main")[0]!;
    const watchSection = extractElements(mainHtml, "section").find((sec) =>
      /\bid="apple-watch"/.test(extractOpeningTag(sec)),
    );
    expect(watchSection).toBeDefined();

    const frontWatches = extractDivsMatching(
      watchSection!,
      (tag) => /\bclass="[^"]*\blull-watch-front\b/.test(tag),
    );
    expect(frontWatches).toHaveLength(1);
    const frontWatch = frontWatches[0]!;
    expect(frontWatch).toContain('src="/screenshots/watch-awake.webp"');

    const altMatch = /\balt="([^"]*)"/.exec(frontWatch);
    expect(altMatch?.[1]).toBe(
      "Lull Apple Watch home screen showing next nap countdown, Asleep button, and Bottle, Breast, and Diaper quick logging",
    );
    expect(frontWatch).not.toMatch(/awake duration/i);
  });

  it("refreshes watch-awake.webp to a valid 410x502 WebP distinct from the pre-v1.1.2 asset (LUL-176)", () => {
    const PRE_V1_1_2_WATCH_AWAKE_SHA256 =
      "83ed0be43e521ccc5f1c7ebe011433c8367e4348006997a460a4cc0c1fc3d49c";
    const filePath = path.resolve(import.meta.dirname, "../public/screenshots/watch-awake.webp");
    const buf = fs.readFileSync(filePath);

    expect(buf.length).toBeGreaterThanOrEqual(30);
    expect(buf.subarray(0, 4).toString("ascii")).toBe("RIFF");
    expect(buf.subarray(8, 12).toString("ascii")).toBe("WEBP");
    const chunk = buf.subarray(12, 16).toString("ascii");
    let width = 0;
    let height = 0;
    if (chunk === "VP8 ") {
      width = buf.readUInt16LE(26) & 0x3fff;
      height = buf.readUInt16LE(28) & 0x3fff;
    } else if (chunk === "VP8X") {
      width = 1 + buf.readUIntLE(24, 3);
      height = 1 + buf.readUIntLE(27, 3);
    } else if (chunk === "VP8L") {
      const bits = buf.readUInt32LE(21);
      width = (bits & 0x3fff) + 1;
      height = ((bits >> 14) & 0x3fff) + 1;
    }
    expect({ width, height }).toEqual({ width: 410, height: 502 });

    const sha256 = crypto.createHash("sha256").update(buf).digest("hex");
    expect(sha256).not.toBe(PRE_V1_1_2_WATCH_AWAKE_SHA256);
  });
});
