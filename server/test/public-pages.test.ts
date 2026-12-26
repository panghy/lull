import fs from "node:fs";
import path from "node:path";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("next/font/google", () => ({
  Fraunces: () => ({
    variable: "--font-fraunces",
    className: "mock-fraunces",
  }),
  Inter: () => ({
    variable: "--font-inter",
    className: "mock-inter",
  }),
}));

import { APP_STORE_URL, isAppStoreLive } from "../app/_components/appStore";
import { PricingSection } from "../app/_components/landing/PricingSection";
import { getPricingCards } from "../app/_components/landing/pricing";
import RootLayout, {
  buildRootMetadata,
  generateMetadata,
  viewport as rootViewport,
} from "../app/layout";
import HomePage, { metadata as homeMetadata } from "../app/page";
import PrivacyPage, { metadata as privacyMetadata } from "../app/privacy/page";
import SupportPage, { metadata as supportMetadata } from "../app/support/page";
import TermsPage, { metadata as termsMetadata } from "../app/terms/page";

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const ORIGINAL_APP_STORE_LIVE = process.env.NEXT_PUBLIC_APP_STORE_LIVE;

afterEach(() => {
  if (ORIGINAL_APP_STORE_LIVE === undefined) {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
  } else {
    process.env.NEXT_PUBLIC_APP_STORE_LIVE = ORIGINAL_APP_STORE_LIVE;
  }
});

function readPngDimensions(filePath: string): { width: number; height: number } {
  const buf = fs.readFileSync(filePath);
  expect(buf.length).toBeGreaterThanOrEqual(24);
  expect(buf.subarray(0, 8).equals(PNG_SIGNATURE)).toBe(true);
  expect(buf.subarray(12, 16).toString("ascii")).toBe("IHDR");
  return {
    width: buf.readUInt32BE(16),
    height: buf.readUInt32BE(20),
  };
}

function assertValidWebp(filePath: string): void {
  const buf = fs.readFileSync(filePath);
  expect(buf.length).toBeGreaterThanOrEqual(16);
  expect(buf.subarray(0, 4).toString("ascii")).toBe("RIFF");
  expect(buf.subarray(8, 12).toString("ascii")).toBe("WEBP");
}

function render(Component: () => React.ReactElement): string {
  return renderToStaticMarkup(React.createElement(Component));
}

describe("public lull.family pages & repo hygiene", () => {
  it("renders the night landing page at / with real iOS screenshots, Monthly default pricing, 8 App Store CTAs, and spec fixes", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    expect(isAppStoreLive()).toBe(true);

    const html = render(HomePage);
    expect(html).toContain("Lull");
    expect(html).toContain("iPhone, iPad &amp; Apple Watch · iOS/iPadOS 26 · watchOS 26 or later");
    expect(html).toContain("Restful nights, calmer days.");
    expect(html).toContain(
      "Log naps, feeds, and stirs in seconds. Lull quietly adapts the rest of the day.",
    );
    expect(html).toContain("Free manual logging forever · Up to 6 caregivers");
    // Single Hero CTA (secondary "See how it works" button removed).
    expect(html).not.toContain("See how it works");

    // Monthly toggle is active by default, with all 6 SKU prices visible in initial SSR HTML.
    expect(html).toMatch(/aria-pressed="true"[^>]*>Monthly<\/button>/);
    expect(html).toMatch(/aria-pressed="false"[^>]*>Annual · save up to 23%<\/button>/);
    expect(html).toContain("$1.99");
    expect(html).toContain("$19.99");
    expect(html).toContain("$12.99");
    expect(html).toContain("$119.99");
    expect(html).toContain("$24.99");
    expect(html).toContain("$239.99");

    // Real iOS screenshots embedded inside phone bezels.
    expect(html).toContain('src="/screenshots/home.webp"');
    expect(html).toContain('src="/screenshots/chat.webp"');
    expect(html).toContain('src="/screenshots/subscription.webp"');
    expect(html).toContain('src="/screenshots/plans.webp"');
    expect(html).toMatch(/src="\/screenshots\/home\.webp"[^>]*fetchPriority="high"|fetchpriority="high"[^>]*src="\/screenshots\/home\.webp"|src="\/screenshots\/home\.webp"[^>]*fetchpriority="high"/i);
    expect(html).toMatch(/src="\/screenshots\/chat\.webp"[^>]*loading="lazy"|loading="lazy"[^>]*src="\/screenshots\/chat\.webp"/);
    expect(html).toMatch(/src="\/screenshots\/subscription\.webp"[^>]*loading="lazy"|loading="lazy"[^>]*src="\/screenshots\/subscription\.webp"/);
    expect(html).toMatch(/src="\/screenshots\/plans\.webp"[^>]*loading="lazy"|loading="lazy"[^>]*src="\/screenshots\/plans\.webp"/);
    expect(html).not.toContain("Sample screens show Milo");

    // All 8 CTAs link directly to the App Store when live.
    const appStoreMatches = html.match(
      new RegExp(`href="${APP_STORE_URL.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}"`, "g"),
    );
    expect(appStoreMatches?.length).toBe(8);

    // Internal relative links & footer requirements.
    expect(html).toContain('href="/privacy"');
    expect(html).toContain('href="/terms"');
    expect(html).toContain('href="/support"');
    expect(html).toContain('href="https://github.com/panghy/lull"');
    expect(html).toContain('href="mailto:hello@lull.family"');
    expect(html).toContain("© 2026 Clement Pang (Lull)");
    expect(html).not.toContain('href="https://lull.family/privacy"');
    expect(html).not.toContain('href="https://lull.family/terms"');
    expect(html).not.toContain('href="https://lull.family/support"');

    // Factual & compliance copy fixes.
    expect(html).toContain("4</p>");
    expect(html).toContain("babies per family");
    expect(html).not.toMatch(/>8<\/p>\s*<p[^>]*>babies per family/);
    expect(html).toContain("6</p>");
    expect(html).toContain("caregivers total");
    expect(html).toContain("(BYOK)");
    expect(html).toContain("iOS 26");
    expect(html).toContain("Live Activities");
    expect(html).toContain("10-second Undo");
    expect(html).toContain("Does Lull follow a specific sleep-training method?");
    expect(html).toContain("encrypted OpenRouter key");
    expect(html).toContain("manual logging");
    expect(html).toContain("not medical advice");

    // All 9 FAQ items use native collapsed <details>/<summary> accordions (100% SSR-indexed).
    const detailsMatches = html.match(/<details[\s>]/g) ?? [];
    const summaryMatches = html.match(/<summary[\s>]/g) ?? [];
    expect(detailsMatches.length).toBe(9);
    expect(summaryMatches.length).toBe(9);
    expect(html).not.toMatch(/<details[^>]*\sopen(?:=|\s|>)/);

    // US English normalization.
    expect(html).toContain("color");
    expect(html).toContain("canceled");
    expect(html).not.toMatch(/\bcolour\b/i);
    expect(html).not.toMatch(/\bcancelled\b/i);

    // Semantic HTML & accessibility: strictly one <h1>.
    const h1Matches = html.match(/<h1[\s>]/g) ?? [];
    expect(h1Matches.length).toBe(1);

    // Opaque managed models: never promise specific model IDs or vendor names.
    expect(html).not.toMatch(/claude|anthropic|openai|gpt-|gemini|haiku|sonnet|opus/i);

    // Security / CSP hygiene: zero Claude Design runtime or CDN artifacts.
    expect(html).not.toMatch(
      /open-from-disk|support\.js|<x-dc|<dc-import|<sc-for|<sc-if|unpkg\.com|cdn\.jsdelivr/i,
    );

    // Root layout renders cleanly with font variables.
    const rootMetadata = generateMetadata();
    expect(rootMetadata.robots).toBeUndefined();
    const layoutHtml = renderToStaticMarkup(
      React.createElement(RootLayout, { children: React.createElement("div", null, "ok") }),
    );
    expect(layoutHtml).toContain("ok");
    expect(layoutHtml).toContain("--font-fraunces");
    expect(layoutHtml).toContain("--font-inter");
  });

  it("gates all 8 CTAs and Smart App Banner cleanly when NEXT_PUBLIC_APP_STORE_LIVE is false", () => {
    process.env.NEXT_PUBLIC_APP_STORE_LIVE = "false";
    expect(isAppStoreLive()).toBe(false);

    const html = render(HomePage);
    expect(html).not.toContain(APP_STORE_URL);
    // Pre-launch mode: all 8 CTAs plus hero eyebrow, footer, and FAQ stay consistent.
    const comingSoonCtaMatches =
      html.match(/href="#pricing"[^>]*>Coming soon on the App Store<\/a>/g) ?? [];
    expect(comingSoonCtaMatches.length).toBe(8);
    expect(html).toContain("Coming soon · iPhone, iPad &amp; Apple Watch");
    expect(html).toContain("Coming soon for iPhone, iPad &amp; Apple Watch (iOS 26, watchOS 26)");
    expect(html).toContain(
      "Not yet. Lull runs on iPhone and iPad (iOS/iPadOS 26), with an Apple Watch companion (watchOS 26 or later, paired with an iPhone).",
    );
    expect(html).not.toContain("On the App Store");
    expect(html).not.toContain("Available on the App Store");
    expect(html).not.toContain("free to download on iPhone");

    const meta = generateMetadata();
    expect(meta.itunes).toBeUndefined();

    // Flipping back to "true" restores App Store CTAs and Smart App Banner.
    process.env.NEXT_PUBLIC_APP_STORE_LIVE = "true";
    expect(isAppStoreLive()).toBe(true);
    expect(generateMetadata().itunes).toEqual({ appId: "6844405353" });
    expect(buildRootMetadata(false).itunes).toBeUndefined();
    expect(buildRootMetadata(true).itunes).toEqual({ appId: "6844405353" });
  });

  it("defaults PricingSection to Monthly and computes Monthly/Annual cards accurately with trials on Standard/BYOK and none on Pro", () => {
    const monthlyCards = getPricingCards("monthly");
    expect(monthlyCards.map((c) => c.id)).toEqual(["free", "byok", "standard", "pro"]);

    const [freeM, byokM, standardM, proM] = monthlyCards;
    expect(freeM?.price).toBe("$0");
    expect(freeM?.per).toBe("forever");
    expect(freeM?.hasTrial).toBe(false);

    expect(byokM?.price).toBe("$1.99");
    expect(byokM?.per).toBe("a month");
    expect(byokM?.savePercent).toBe(16);
    expect(byokM?.hasTrial).toBe(true);
    expect(byokM?.note).toContain("$19.99/yr");
    expect(byokM?.note).toContain("save 16%");
    expect(byokM?.note).toContain("7-day free trial");

    expect(standardM?.price).toBe("$12.99");
    expect(standardM?.per).toBe("a month");
    expect(standardM?.savePercent).toBe(23);
    expect(standardM?.hasTrial).toBe(true);
    expect(standardM?.recommended).toBe(true);
    expect(standardM?.note).toContain("$119.99/yr");
    expect(standardM?.note).toContain("save 23%");
    expect(standardM?.note).toContain("7-day free trial");

    expect(proM?.price).toBe("$24.99");
    expect(proM?.per).toBe("a month");
    expect(proM?.savePercent).toBe(20);
    expect(proM?.hasTrial).toBe(false);
    expect(proM?.note).toContain("$239.99/yr");
    expect(proM?.note).toContain("save 20%");
    expect(proM?.note).not.toContain("7-day free trial");

    const annualCards = getPricingCards("annual");
    const [, byokA, standardA, proA] = annualCards;
    expect(byokA?.price).toBe("$19.99");
    expect(byokA?.per).toBe("a year");
    expect(byokA?.note).toContain("$1.67/mo");
    expect(byokA?.note).toContain("$1.99/mo");
    expect(byokA?.note).toContain("7-day free trial");

    expect(standardA?.price).toBe("$119.99");
    expect(standardA?.per).toBe("a year");
    expect(standardA?.note).toContain("$10.00/mo");
    expect(standardA?.note).toContain("$12.99/mo");
    expect(standardA?.note).toContain("7-day free trial");

    expect(proA?.price).toBe("$239.99");
    expect(proA?.per).toBe("a year");
    expect(proA?.note).toContain("$20.00/mo");
    expect(proA?.note).toContain("$24.99/mo");
    expect(proA?.note).toContain("No free trial");

    // Default PricingSection renders Monthly active with all 6 SKU prices present.
    const defaultHtml = renderToStaticMarkup(
      React.createElement(PricingSection, { appStoreLive: true }),
    );
    expect(defaultHtml).toMatch(/aria-pressed="true"[^>]*>Monthly<\/button>/);
    expect(defaultHtml).toMatch(/aria-pressed="false"[^>]*>Annual · save up to 23%<\/button>/);
    expect(defaultHtml).toContain("$12.99");
    expect(defaultHtml).toContain("$119.99/yr");

    const annualHtml = renderToStaticMarkup(
      React.createElement(PricingSection, { appStoreLive: true, initialPeriod: "annual" }),
    );
    expect(annualHtml).toMatch(/aria-pressed="false"[^>]*>Monthly<\/button>/);
    expect(annualHtml).toMatch(/aria-pressed="true"[^>]*>Annual · save up to 23%<\/button>/);
    expect(annualHtml).toContain("a year");
    expect(annualHtml).toContain("$119.99");
  });

  it("renders /privacy matching PrivacyInfo.xcprivacy collected data types and operator contact", () => {
    expect(privacyMetadata.title).toBe("Privacy Policy");
    const html = render(PrivacyPage);
    expect(html).toContain("Privacy Policy");
    expect(html).toContain("Clement Pang");
    expect(html).toContain("hello@lull.family");
    expect(html).toContain("Sign in with Apple");
    expect(html).toContain("Purchase");
    expect(html).toContain("Baby profiles");
    expect(html).toContain("APNs");
    expect(html).toContain("paired Apple Watch device identifiers");
    expect(html).toContain("Vercel");
    expect(html).toContain("Neon");
    expect(html).toContain("Upstash QStash");
    expect(html).toContain("OpenRouter");
    expect(html).toContain("Children");
    expect(html).toContain("originalTransactionId");
    expect(html).toContain("California");
    expect(html).toContain("Delete account");
    expect(html).toMatch(/do not sell|never sell|no cross-app tracking/i);
    expect(html).toContain("not medical advice");
    expect(html).toContain("/lull-icon.png");
    expect(html).toContain("https://github.com/panghy/lull");
    // SiteShell header CTA keeps >= 44px touch target height.
    expect(html).toMatch(/class="lull-btn lull-btn-muted"[^>]*min-height:44px/);
  });

  it("discloses unlinked product analytics and cookie-less web analytics on /privacy", () => {
    const html = render(PrivacyPage);
    const section = (n: number) => {
      const start = html.indexOf(`>${n}. `);
      const end = html.indexOf(`>${n + 1}. `, start);
      expect(start).toBeGreaterThan(-1);
      return html.slice(start, end === -1 ? undefined : end);
    };
    expect(section(1)).toContain("Product Interaction");
    expect(section(1)).toMatch(/random identifier/i);
    expect(section(1)).toMatch(/not linked to your account/i);
    expect(section(1)).toMatch(/cookie-less/i);
    expect(section(2)).toMatch(/aggregate/i);
    expect(section(3)).toContain("Vercel Web Analytics");
    expect(section(3)).toContain("Vercel Speed Insights");
    expect(section(3)).toMatch(/cookie-less/i);
    expect(section(5)).toContain("90 days");
  });

  it("discloses optional Standard/Pro BYOK key handling and inference routing on /privacy (LUL-7)", () => {
    const html = render(PrivacyPage);
    const section = (n: number) => {
      const start = html.indexOf(`>${n}. `);
      const end = html.indexOf(`>${n + 1}. `, start);
      expect(start).toBeGreaterThan(-1);
      return html.slice(start, end === -1 ? undefined : end);
    };
    const s1 = section(1).replace(/&#x27;|&apos;/g, "'");
    expect(s1).toContain("BYOK Credentials");
    expect(s1).toMatch(/optional/i);
    expect(s1).toMatch(/Standard or Pro/);
    expect(s1).toContain("AES-256-GCM");
    expect(s1).toMatch(/never stored in plaintext on your device/);
    expect(s1).toMatch(/permanently deleted from Lull's server when you turn off/);
    const s3 = section(3).replace(/&#x27;|&apos;/g, "'");
    expect(s3).toMatch(/zero-data-retention/i);
    expect(s3).toMatch(/opts in to using their own OpenRouter key/);
    expect(s3).toMatch(/governed by your own OpenRouter account settings/);
  });

  it("renders cookie-less Vercel Web Analytics and Speed Insights inside the root layout body", () => {
    const source = fs.readFileSync(path.resolve(import.meta.dirname, "../app/layout.tsx"), "utf8");
    expect(source).toContain('import { Analytics } from "@vercel/analytics/next";');
    expect(source).toContain('import { SpeedInsights } from "@vercel/speed-insights/next";');
    const body = source.slice(source.indexOf("<body"), source.indexOf("</body>"));
    expect(body).toContain("<Analytics />");
    expect(body).toContain("<SpeedInsights />");
    const pkg = JSON.parse(
      fs.readFileSync(path.resolve(import.meta.dirname, "../package.json"), "utf8"),
    );
    expect(pkg.dependencies["@vercel/analytics"]).toBeTruthy();
    expect(pkg.dependencies["@vercel/speed-insights"]).toBeTruthy();
    // Do not pin engines.node in package.json so Vercel's Project Setting controls the runtime cleanly.
    expect(pkg.engines?.node).toBeUndefined();
  });

  it("renders /terms with non-medical disclaimer, Apple third-party terms, Texas law, and subscription terms", () => {
    expect(termsMetadata.title).toBe("Terms of Use");
    const html = render(TermsPage);
    expect(html).toContain("Terms of Use");
    expect(html).toContain("Clement Pang");
    expect(html).toContain("State of Texas, USA");
    expect(html).toContain("third-party beneficiaries");
    expect(html).toContain("reportaproblem.apple.com");
    expect(html).toContain("hello@lull.family");
    expect(html).toContain("not medical advice");
    expect(html).toContain("24 hours");
    expect(html).toContain("Apple");
    expect(html).toContain("Standard");
    expect(html).toContain("Pro");
    expect(html).toContain("BYOK");
    expect(html).toContain("7-day free trial");
    expect(html).toContain("manual logging");
    expect(html).toContain("Family Sharing");
  });

  it("renders /support with hello@lull.family contact, accurate caregiver limit, and account help", () => {
    expect(supportMetadata.title).toBe("Support");
    const html = render(SupportPage);
    expect(html).toContain("Support");
    expect(html).toContain("mailto:hello@lull.family");
    expect(html).toContain("Restore Purchases");
    expect(html).toContain("Delete account");
    expect(html).toContain("not medical advice");
    expect(html).toContain("up to 6 caregivers total");
    expect(html).not.toContain("invite up to 6 caregivers");
  });

  it("renders refreshed /support FAQ with 8 anchored cards, shared metadata description, and App Store compliance (LUL-180)", () => {
    const expectedDescription =
      "Help with Lull on iPhone, iPad, and Apple Watch: setup, subscriptions, billing grace periods, caregiver sharing, Live Activities, and account management.";
    expect(expectedDescription.length).toBe(153);

    // Shared SUPPORT_DESCRIPTION across metadata, OpenGraph, and Twitter; canonical kept; no FAQPage JSON-LD.
    expect(supportMetadata.description).toBe(expectedDescription);
    expect((supportMetadata.openGraph as Record<string, unknown> | undefined)?.description).toBe(
      expectedDescription,
    );
    expect((supportMetadata.twitter as Record<string, unknown> | undefined)?.description).toBe(
      expectedDescription,
    );
    expect(supportMetadata.alternates?.canonical).toBe("/support");

    const source = fs.readFileSync(
      path.resolve(import.meta.dirname, "../app/support/page.tsx"),
      "utf8",
    );
    expect(source).toContain("const SUPPORT_DESCRIPTION =");
    expect(source).not.toContain("FAQPage");
    expect(source).not.toContain("application/ld+json");

    const html = render(SupportPage);
    expect(html).not.toContain("FAQPage");
    expect(html).not.toContain("application/ld+json");

    // Extract main section and verify exact 8 stable card IDs in locked order.
    const mainMatch = html.match(/<main>([\s\S]*?)<\/main>/);
    expect(mainMatch?.[1]).toBeTruthy();
    const mainHtml = mainMatch?.[1] ?? "";

    const cardIds = Array.from(mainHtml.matchAll(/<div\s+id="([^"]+)"/g), (m) => m[1] ?? "");
    expect(cardIds).toEqual([
      "apple-watch",
      "subscription",
      "restore",
      "billing",
      "caregivers",
      "notifications",
      "byok",
      "delete-account",
    ]);

    const htmlEntities: Record<string, string> = {
      "&amp;": "&",
      "&#x27;": "'",
      "&apos;": "'",
      "&quot;": '"',
      "&lt;": "<",
      "&gt;": ">",
    };
    const decodeEntities = (value: string) =>
      value.replace(/&(amp|#x27|apos|quot|lt|gt);/g, (entity) => htmlEntities[entity] ?? entity);

    const stripHtmlTags = (input: string, replacement: string): string => {
      let out = "";
      let i = 0;
      while (i < input.length) {
        if (input[i] === "<") {
          const close = input.indexOf(">", i + 1);
          if (close === -1) {
            out += input.slice(i);
            break;
          }
          if (close > i + 1) {
            out += replacement;
            i = close + 1;
            continue;
          }
        }
        out += input[i];
        i += 1;
      }
      return out;
    };

    const h2Texts = Array.from(mainHtml.matchAll(/<h2[^>]*>([\s\S]*?)<\/h2>/g), (m) =>
      decodeEntities(stripHtmlTags(m[1] ?? "", "").trim()),
    );
    expect(h2Texts).toEqual([
      "Apple Watch app & complications",
      "Manage or cancel a subscription",
      "Restore Purchases",
      "Payment issues, grace periods & free mode",
      "Share Lull with caregivers",
      "Live Activities & reminders",
      "Using your own OpenRouter key (optional BYOK)",
      "Delete your account",
      "Medical questions",
    ]);

    const mainText = decodeEntities(stripHtmlTags(mainHtml, " ").replace(/\s+/g, " ").trim());

    // Header & footer intact.
    expect(html).toContain('href="mailto:hello@lull.family"');
    expect(mainText).toContain("Medical questions");
    expect(mainText).toContain("Lull is a sleep planning and tracking tool, not medical advice.");

    // Card 1: Apple Watch app & complications
    expect(mainText).toContain("watchOS 26 or later");
    expect(mainText).toContain("Automatic App Install");
    expect(mainText).toContain("Available Apps → Lull");
    expect(mainText).toContain("circular, corner, or rectangular");
    expect(mainText).toContain("Smart Stack");
    expect(mainText).toContain("Always-On ring");
    expect(mainText).toContain("latest version");

    // Card 2: Manage or cancel a subscription
    expect(mainText).toContain("Settings → Subscription → Manage Subscription");
    expect(mainText).toContain("iOS Settings → Apple Account → Subscriptions");
    expect(mainText).toContain("end of your current billing period");
    expect(mainText).toContain("manual logging stays free forever");

    // Card 3: Restore Purchases
    expect(mainText).toContain("family owner can open Settings → Subscription and tap Restore Purchases");
    expect(mainText).toContain(
      "Invited caregivers do not need to restore — they inherit the family's plan automatically.",
    );

    // Card 4: Payment issues, grace periods & free mode
    expect(mainText).toContain("16-day Billing Grace Period");
    expect(mainText).toContain("tap Update on the banner");
    expect(mainText).toContain("7-day grace period");
    expect(mainText).toContain(
      "manual logging, full history, past chats, and caregiver sync remain free forever",
    );
    expect(html).toContain('href="https://reportaproblem.apple.com"');

    // Card 5: Share Lull with caregivers
    expect(mainText).toContain("One Lull subscription covers up to 6 caregivers total in the same family");
    expect(mainText).toContain("Apple Family Sharing is not needed");
    expect(mainText).toContain("Settings → Caregivers → Add a caregiver");
    expect(mainText).toContain("QR code or share link");
    expect(mainText).toContain("single-use and valid for 24 hours");

    // Card 6: Live Activities & reminders
    expect(mainText).toContain("Lock Screen / Dynamic Island");
    expect(mainText).toContain("Settings → Notifications");
    expect(mainText).toContain("Live Activities toggle");
    expect(mainText).toContain("Off in iOS Settings");
    expect(mainText).toContain("Open Settings");

    // Card 7: Using your own OpenRouter key (optional BYOK)
    expect(mainText).toContain("Settings → Model & key");
    expect(mainText).toContain("Settings → Subscription → Use my own OpenRouter key");
    expect(mainText).toContain("encrypted on Lull's server and never stored on your phone");
    expect(mainText).toContain("OpenRouter privacy settings");
    expect(mainText).toContain("zero-data-retention");
    expect(mainText).toContain("Switch back to Lull's included AI");
    expect(mainText).toContain("permanently deletes your saved key");

    // Card 8: Delete your account
    expect(mainText).toContain("Settings → Account → Delete account");
    expect(mainText).toContain("Deleting your account does not cancel an Apple subscription");

    // Negative guards: zero CSV import / competitor import mentions.
    expect(mainText).not.toMatch(/\bcsv\b|napper|huckleberry/i);

    // Negative guards: zero raw model IDs or vendor names.
    expect(mainText).not.toMatch(
      /claude|anthropic|openai|gpt-|gemini|haiku|sonnet|opus|deepseek|llama|mistral|qwen/i,
    );
    expect(mainText).not.toMatch(/\b(?:anthropic|openai|google|meta-llama|deepseek|mistralai|x-ai)\//i);

    // Guideline 3.1.1 neutrality: zero external OpenRouter or non-Apple payment/credit-purchase links.
    expect(html).not.toMatch(/openrouter\.ai/i);
    expect(mainText).not.toMatch(
      /\b(?:buy|purchase|add)\s+credits\b|\btop\s+up\b|stripe\.com|billing portal/i,
    );
    const externalHrefs = Array.from(html.matchAll(/href="(https?:\/\/[^"]+)"/g), (m) => m[1] ?? "");
    const allowedExternalHrefs = new Set([
      "https://github.com/panghy/lull",
      "https://reportaproblem.apple.com",
      APP_STORE_URL,
    ]);
    for (const href of externalHrefs) {
      expect(allowedExternalHrefs.has(href)).toBe(true);
    }
  });

  it("configures root Smart App Banner, SEO metadata, viewport themeColor, and per-route canonicals", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const rootMetadata = generateMetadata();

    expect(rootMetadata.metadataBase?.toString()).toBe("https://lull.family/");
    expect(rootMetadata.itunes).toEqual({ appId: "6844405353" });
    expect(rootMetadata.alternates?.canonical).toBe("/");
    expect(rootMetadata.robots).toBeUndefined();

    // Landing page title uses exact absolute title while subpages inherit layout template.
    expect(homeMetadata.title).toEqual({
      absolute: "Lull — Calm baby sleep tracker & nap planner for iPhone",
    });

    // themeColor must live on viewport export, not metadata (Next.js 16 deprecation).
    expect(rootViewport.themeColor).toBe("#05060e");
    expect("themeColor" in rootMetadata).toBe(false);

    const og = rootMetadata.openGraph as Record<string, unknown> | undefined;
    expect(og).toBeDefined();
    expect(og?.type).toBe("website");
    expect(og?.siteName).toBe("Lull");
    expect(String(og?.title ?? "")).toContain("Lull");
    expect(String(og?.description ?? "")).toContain("baby sleep planner");

    const twitter = rootMetadata.twitter as Record<string, unknown> | undefined;
    expect(twitter).toBeDefined();
    expect(twitter?.card).toBe("summary");
    expect(String(twitter?.title ?? "")).toContain("Lull");

    const metaText = JSON.stringify({
      title: rootMetadata.title,
      homeTitle: homeMetadata.title,
      description: rootMetadata.description,
      openGraph: rootMetadata.openGraph,
      twitter: rootMetadata.twitter,
    });
    expect(metaText).not.toMatch(/claude|anthropic|openai|gpt-|gemini|haiku|sonnet|opus/i);
    expect(metaText).not.toMatch(/diagnos|medical advice|pediatrician-approved|treat|cure/i);

    // Subpages must declare their own canonical URLs instead of inheriting "/".
    expect(privacyMetadata.alternates?.canonical).toBe("/privacy");
    expect(termsMetadata.alternates?.canonical).toBe("/terms");
    expect(supportMetadata.alternates?.canonical).toBe("/support");
  });

  it("ships valid PNG app icons, public lull-icon.png (256x256), opengraph-image.png (1200x630), and 4 WebP iOS screenshots", () => {
    const appDir = path.resolve(import.meta.dirname, "../app");
    const publicDir = path.resolve(import.meta.dirname, "../public");

    const iconDims = readPngDimensions(path.join(appDir, "icon.png"));
    expect(iconDims.width).toBe(iconDims.height);
    expect(iconDims.width).toBeGreaterThanOrEqual(192);
    expect(iconDims.width).toBeLessThanOrEqual(512);

    const appleIconDims = readPngDimensions(path.join(appDir, "apple-icon.png"));
    expect(appleIconDims).toEqual({ width: 180, height: 180 });

    const publicIconDims = readPngDimensions(path.join(publicDir, "lull-icon.png"));
    expect(publicIconDims).toEqual({ width: 256, height: 256 });

    const ogDims = readPngDimensions(path.join(appDir, "opengraph-image.png"));
    expect(ogDims).toEqual({ width: 1200, height: 630 });

    for (const file of ["home.webp", "chat.webp", "plans.webp", "subscription.webp"]) {
      assertValidWebp(path.join(publicDir, "screenshots", file));
    }
  });

  it("applies mobile web audit fixes: compact 1-row nav, >=44px touch targets, mobile pricing order, auto how-it-works height, and lazy chat.webp", () => {
    delete process.env.NEXT_PUBLIC_APP_STORE_LIVE;
    const homeHtml = render(HomePage);
    const css = fs.readFileSync(path.resolve(import.meta.dirname, "../app/globals.css"), "utf8");

    // P0: mobile navbar hides redundant nav CTA and tightens the 4 anchor links onto one row.
    expect(homeHtml).toContain('class="lull-nav-brand"');
    expect(homeHtml).toContain('class="lull-nav-links"');
    expect(homeHtml).toContain('class="lull-btn lull-btn-muted lull-nav-cta"');
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-nav-cta\s*\{[^}]*display:\s*none/);
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-nav-links\s*\{[^}]*font-size:\s*14px/);

    // P1: >= 44px touch targets on brand, nav, and footer links across /, /privacy, /terms, /support.
    expect(css).toMatch(/\.lull-nav-brand\s*\{[^}]*min-height:\s*44px/);
    expect(css).toMatch(/\.lull-footer-link\s*\{[^}]*min-height:\s*44px/);
    expect(homeHtml).toContain('class="lull-footer-link" href="/privacy"');
    expect(homeHtml).toContain('class="lull-footer-link" href="/terms"');
    expect(homeHtml).toContain('class="lull-footer-link" href="/support"');
    expect(homeHtml).toContain('class="lull-footer-link" href="/blog"');
    expect(homeHtml).toContain('class="lull-footer-link" href="https://github.com/panghy/lull"');
    expect(homeHtml).toContain('class="lull-footer-link" href="mailto:hello@lull.family"');

    for (const SubPage of [PrivacyPage, TermsPage, SupportPage]) {
      const subHtml = render(SubPage);
      expect(subHtml).toMatch(/href="\/"[^>]*min-height:44px/);
      expect(subHtml).toMatch(/href="\/privacy"[^>]*min-height:44px/);
      expect(subHtml).toMatch(/href="\/terms"[^>]*min-height:44px/);
      expect(subHtml).toMatch(/href="\/support"[^>]*min-height:44px/);
      expect(subHtml).toMatch(/href="\/blog"[^>]*min-height:44px/);
      expect(subHtml).toMatch(/href="mailto:hello@lull\.family"[^>]*min-height:44px/);
    }

    // P1: mobile single-column pricing cards order Free -> Standard -> Pro -> BYOK while keeping Monthly default.
    expect(homeHtml).toContain('class="lull-pricing-card lull-pricing-card-free"');
    expect(homeHtml).toContain('class="lull-pricing-card lull-pricing-card-standard"');
    expect(homeHtml).toContain('class="lull-pricing-card lull-pricing-card-pro"');
    expect(homeHtml).toContain('class="lull-pricing-card lull-pricing-card-byok"');
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-pricing-card-free\s*\{\s*order:\s*1;/);
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-pricing-card-standard\s*\{\s*order:\s*2;/);
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-pricing-card-pro\s*\{\s*order:\s*3;/);
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-pricing-card-byok\s*\{\s*order:\s*4;/);

    // P1: How-it-works decorative preview uses .lull-how-visual with min-height: auto on mobile.
    expect(homeHtml).toContain('class="lull-how-visual"');
    expect(css).toMatch(/\.lull-how-visual\s*\{[^}]*min-height:\s*236px/);
    expect(css).toMatch(/@media\s*\(max-width:\s*767px\)[\s\S]*\.lull-how-visual\s*\{[^}]*min-height:\s*auto/);
  });

  it("maintains public repo hygiene in README.md and LICENSE", () => {
    const repoRoot = path.resolve(import.meta.dirname, "../..");
    const readme = fs.readFileSync(path.join(repoRoot, "README.md"), "utf8");
    const license = fs.readFileSync(path.join(repoRoot, "LICENSE"), "utf8");
    expect(readme).not.toContain("This repo is private");
    expect(readme).toContain("lull.family");
    expect(readme).toContain("LICENSE");
    expect(license).toContain("All rights reserved");
    expect(license).toContain("hello@lull.family");
  });
});
