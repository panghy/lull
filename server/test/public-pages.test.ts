import fs from "node:fs";
import path from "node:path";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

import RootLayout, { metadata as rootMetadata, viewport as rootViewport } from "../app/layout";
import HomePage from "../app/page";
import PrivacyPage, { metadata as privacyMetadata } from "../app/privacy/page";
import SupportPage, { metadata as supportMetadata } from "../app/support/page";
import TermsPage, { metadata as termsMetadata } from "../app/terms/page";

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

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

function render(Component: () => React.ReactElement): string {
  return renderToStaticMarkup(React.createElement(Component));
}

describe("public lull.family pages & repo hygiene", () => {
  it("renders a public marketing landing page at / with opaque tiers, links, and non-medical disclosure", () => {
    const html = render(HomePage);
    expect(html).toContain("Lull");
    expect(html).toContain("$12.99");
    expect(html).toContain("$119.99");
    expect(html).toContain("$24.99");
    expect(html).toContain("$239.99");
    expect(html).toContain("$1.99");
    expect(html).toContain("$19.99");
    expect(html).toContain("manual logging");
    expect(html).toContain("not medical advice");
    expect(html).toContain("/privacy");
    expect(html).toContain("/terms");
    expect(html).toContain("/support");
    // Opaque managed models: never promise specific model IDs or vendor names for Standard/Pro.
    expect(html).not.toMatch(/claude|anthropic|openai|gpt-|gemini|haiku|sonnet|opus/i);
    // Root layout is indexable for public launch.
    expect(rootMetadata.robots).toBeUndefined();
    const layoutHtml = renderToStaticMarkup(
      React.createElement(RootLayout, { children: React.createElement("div", null, "ok") }),
    );
    expect(layoutHtml).toContain("ok");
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
    expect(section(3)).toMatch(/cookie-less/i);
    expect(section(5)).toContain("90 days");
  });

  it("renders cookie-less Vercel Web Analytics inside the root layout body", () => {
    const source = fs.readFileSync(path.resolve(import.meta.dirname, "../app/layout.tsx"), "utf8");
    expect(source).toContain('import { Analytics } from "@vercel/analytics/next";');
    const body = source.slice(source.indexOf("<body"), source.indexOf("</body>"));
    expect(body).toContain("<Analytics />");
    const pkg = JSON.parse(
      fs.readFileSync(path.resolve(import.meta.dirname, "../package.json"), "utf8"),
    );
    expect(pkg.dependencies["@vercel/analytics"]).toBeTruthy();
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

  it("configures root Smart App Banner, SEO metadata, viewport themeColor, and per-route canonicals", () => {
    expect(rootMetadata.metadataBase?.toString()).toBe("https://lull.family/");
    expect(rootMetadata.itunes).toEqual({ appId: "6844405353" });
    expect(rootMetadata.alternates?.canonical).toBe("/");
    expect(rootMetadata.robots).toBeUndefined();

    // themeColor must live on viewport export, not metadata (Next.js 16 deprecation).
    expect(rootViewport.themeColor).toBe("#0a0b2c");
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

  it("ships valid PNG app icons without adding opengraph-image.png yet", () => {
    const appDir = path.resolve(import.meta.dirname, "../app");
    const iconDims = readPngDimensions(path.join(appDir, "icon.png"));
    expect(iconDims.width).toBe(iconDims.height);
    expect(iconDims.width).toBeGreaterThanOrEqual(192);
    expect(iconDims.width).toBeLessThanOrEqual(512);

    const appleIconDims = readPngDimensions(path.join(appDir, "apple-icon.png"));
    expect(appleIconDims).toEqual({ width: 180, height: 180 });

    expect(fs.existsSync(path.join(appDir, "opengraph-image.png"))).toBe(false);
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
