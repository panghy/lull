import fs from "node:fs";
import path from "node:path";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

import RootLayout, { metadata as rootMetadata } from "../app/layout";
import HomePage from "../app/page";
import PrivacyPage, { metadata as privacyMetadata } from "../app/privacy/page";
import SupportPage, { metadata as supportMetadata } from "../app/support/page";
import TermsPage, { metadata as termsMetadata } from "../app/terms/page";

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

  it("renders /support with hello@lull.family contact and subscription/account help", () => {
    expect(supportMetadata.title).toBe("Support");
    const html = render(SupportPage);
    expect(html).toContain("Support");
    expect(html).toContain("mailto:hello@lull.family");
    expect(html).toContain("Restore Purchases");
    expect(html).toContain("Delete account");
    expect(html).toContain("not medical advice");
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
