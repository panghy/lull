import fs from "node:fs";
import path from "node:path";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, describe, expect, it } from "vitest";

import { APP_STORE_URL } from "./_components/appStore";
import HomePage from "./page";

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
