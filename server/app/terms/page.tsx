import type { Metadata } from "next";

import {
  SiteShell,
  accentLinkStyle,
  cardStyle,
  headingStyle,
  mutedStyle,
  sectionTitleStyle,
} from "../_components/SiteShell";

export const metadata: Metadata = {
  title: "Terms of Use",
  description: "Terms of Use and auto-renewing subscription terms for Lull.",
  alternates: {
    canonical: "/terms",
  },
  openGraph: {
    type: "website",
    locale: "en_US",
    url: "/terms",
    siteName: "Lull",
    title: "Terms of Use — Lull",
    description: "Terms of Use and auto-renewing subscription terms for Lull.",
  },
  twitter: {
    card: "summary",
    title: "Terms of Use — Lull",
    description: "Terms of Use and auto-renewing subscription terms for Lull.",
  },
};

export default function TermsPage() {
  return (
    <SiteShell>
      <h1 style={headingStyle}>Terms of Use</h1>
      <p style={{ ...mutedStyle, marginTop: 0 }}>
        Effective date: December 15, 2026 · Operator: Clement Pang (&ldquo;Lull&rdquo;) · Contact:{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
      </p>

      <div style={{ ...cardStyle, borderColor: "rgba(252, 212, 102, 0.45)", marginBottom: 24 }}>
        <strong>1. Not Medical Advice (Important):</strong> Lull is a parenting sleep-tracking and
        schedule-planning tool.{" "}
        <strong>
          Lull does not provide medical advice, diagnosis, or treatment, and is not a substitute for
          professional pediatric care.
        </strong>{" "}
        AI-generated sleep plans and chat replies are informational suggestions based on the events
        you log and general age ranges — they can be wrong and must always be evaluated with your
        own judgment. Always follow safe-sleep practices (back to sleep on a firm, flat surface with
        nothing loose in the sleep space). If your baby has a fever, trouble breathing, reduced wet
        diapers, poor feeding, is unusually hard to wake, or causes you any medical concern, contact
        your pediatrician or emergency services immediately.
      </div>

      <h2 style={sectionTitleStyle}>2. Free Manual Logging &amp; Auto-Renewing Subscriptions</h2>
      <p>
        Lull is free to download. Manual event logging (sleep, feeds, diapers, cues, stirs, notes),
        history viewing, and caregiver sync remain free even without an active subscription.
      </p>
      <p>
        Optional family-wide subscriptions unlock adaptive AI planning, proactive AI nudges, and Ask
        Lull chat for your whole Lull family (up to 6 caregivers):
      </p>
      <ul>
        <li>
          <strong>Standard:</strong> $12.99/month or $119.99/year (7-day free trial for eligible new
          subscribers).
        </li>
        <li>
          <strong>Pro:</strong> $24.99/month or $239.99/year.
        </li>
        <li>
          <strong>BYOK (Bring Your Own Key):</strong> $1.99/month or $19.99/year (7-day free trial
          for eligible new subscribers); requires your own OpenRouter API key, and your OpenRouter
          inference costs are billed directly by OpenRouter.
        </li>
      </ul>
      <p>
        <strong>Billing, Trials &amp; Renewal:</strong>
      </p>
      <ul>
        <li>
          Payment is charged to your Apple Account at confirmation of purchase (or when a free trial
          ends, if eligible).
        </li>
        <li>
          Subscriptions renew automatically unless canceled at least{" "}
          <strong>24 hours before the end of the current period</strong>.
        </li>
        <li>
          Manage or cancel anytime in <strong>iOS Settings → Apple Account → Subscriptions</strong>.
          Deleting the app or deleting your Lull account does <strong>not</strong> automatically
          cancel an Apple subscription.
        </li>
        <li>
          Refunds are handled directly by Apple at{" "}
          <a href="https://reportaproblem.apple.com" style={accentLinkStyle}>
            reportaproblem.apple.com
          </a>
          .
        </li>
        <li>
          <strong>Apple Family Sharing is not enabled</strong> on Lull subscriptions because one
          Lull subscription already covers up to 6 invited caregivers inside the app.
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>3. Managed AI Models &amp; Fair Use</h2>
      <ul>
        <li>
          On Standard and Pro plans, Lull selects, routes, and continuously upgrades the underlying
          AI models automatically; we do not guarantee any specific third-party model or vendor.
        </li>
        <li>
          To keep subscriptions sustainable for every family, managed tiers are subject to automated
          fair-use and burst protections. If a family&apos;s usage significantly exceeds normal
          household patterns, Lull may temporarily route requests to a faster model (without cutting
          off access) until the rolling allowance refreshes, or rate-limit excessive automated or
          off-topic requests.
        </li>
        <li>
          You agree to use Ask Lull strictly for baby sleep and care planning and not to resell,
          scrape, or automate Lull as a general-purpose AI proxy.
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>4. Billing Grace &amp; Family Changes</h2>
      <ul>
        <li>
          If a renewal payment fails, Apple provides a <strong>16-day Billing Grace Period</strong>{" "}
          during which AI planning continues uninterrupted while you update your payment method.
        </li>
        <li>
          If a paying member leaves or deletes their account, their Apple subscription is detached
          from the old family and the remaining caregivers receive a{" "}
          <strong>7-day transition grace period</strong> to start a new plan.
        </li>
        <li>
          If a subscription expires without renewal, AI planning and chat pause while manual
          logging, history, and caregiver sync remain accessible.
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>5. Disclaimers, Limitation of Liability &amp; Apple Terms</h2>
      <p>
        Lull is provided &ldquo;as is&rdquo; and &ldquo;as available&rdquo; without warranties of
        any kind. To the maximum extent permitted by law, Lull is not liable for indirect,
        incidental, special, or consequential damages arising from your use of the app or reliance
        on AI-generated plans.
      </p>
      <p>
        These Terms are between you and Clement Pang, not Apple Inc. (&ldquo;Apple&rdquo;). Apple
        has no obligation to furnish maintenance or support for Lull. To the extent Lull fails to
        conform to any applicable warranty, you may notify Apple for a refund of the purchase price
        (if any), and Apple has no other warranty obligation. Apple and its subsidiaries are
        third-party beneficiaries of these Terms and may enforce them against you.
      </p>

      <h2 style={sectionTitleStyle}>6. Governing Law &amp; Contact</h2>
      <p>
        These Terms are governed by the laws of the <strong>State of Texas, USA</strong>, without
        regard to conflict-of-law rules. Questions? Email{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
        .
      </p>
    </SiteShell>
  );
}
