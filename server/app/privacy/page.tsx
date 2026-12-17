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
  title: "Privacy Policy",
  description: "How Lull collects, uses, and protects your family's data.",
  alternates: {
    canonical: "/privacy",
  },
  openGraph: {
    type: "website",
    locale: "en_US",
    url: "/privacy",
    siteName: "Lull",
    title: "Privacy Policy — Lull",
    description: "How Lull collects, uses, and protects your family's data.",
  },
  twitter: {
    card: "summary",
    title: "Privacy Policy — Lull",
    description: "How Lull collects, uses, and protects your family's data.",
  },
};

export default function PrivacyPage() {
  return (
    <SiteShell>
      <h1 style={headingStyle}>Privacy Policy</h1>
      <p style={{ ...mutedStyle, marginTop: 0 }}>
        Effective date: December 15, 2026 · Operator: Clement Pang (&ldquo;Lull&rdquo;,
        &ldquo;we&rdquo;, &ldquo;us&rdquo;) · Contact:{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
      </p>

      <p>
        Lull is built for parents and caregivers. We collect only the information needed to sync
        your family&apos;s baby log across devices, generate adaptive sleep plans and reminders, and
        verify App Store subscriptions. We never sell your personal data, we run no third-party
        advertising, and we perform no cross-app tracking.
      </p>

      <h2 style={sectionTitleStyle}>1. Information We Collect</h2>
      <div style={cardStyle}>
        <ul style={{ margin: 0, paddingLeft: 20, display: "flex", flexDirection: "column", gap: 10 }}>
          <li>
            <strong>Sign in with Apple User ID:</strong> An Apple-issued identifier used solely to
            authenticate your account and link you to your Lull family, plus any optional caregiver
            display name you enter.
          </li>
          <li>
            <strong>Purchase &amp; Subscription History:</strong> Apple StoreKit 2 signed
            transactions, renewal metadata, and App Store Server Notifications used to verify and
            maintain your family&apos;s subscription tier. Payment cards and billing details are
            handled exclusively by Apple — Lull never receives your payment details.
          </li>
          <li>
            <strong>Baby &amp; Family Content You Provide:</strong> Baby profiles (name, birth date,
            optional due date, pronouns, feeding preferences), logged events (sleep, feeds, diapers,
            stirs, cues, notes), AI-generated sleep plans, and Ask Lull chat messages.
          </li>
          <li>
            <strong>Device &amp; Push Identifiers:</strong> Apple Push Notification service (APNs)
            device tokens, paired Apple Watch device identifiers, app build version, and supported
            feature manifest used to deliver family sync and reminders you opt into.
          </li>
          <li>
            <strong>BYOK Credentials (BYOK Tier &amp; Optional on Standard or Pro):</strong> If
            you subscribe to the BYOK tier, or if you are a Standard or Pro family owner and turn on
            the optional &ldquo;Use my own OpenRouter key&rdquo; setting, your OpenRouter API key
            is encrypted at rest (AES-256-GCM) on Lull&apos;s server and is never stored in
            plaintext on your device. Your key is permanently deleted from Lull&apos;s server when
            you turn off the optional setting or delete your account.
          </li>
          <li>
            <strong>Product Interaction (Not Linked to You):</strong> A small set of in-app funnel
            events (for example, finishing onboarding, viewing plans, or starting a purchase), tagged
            with a random identifier that the app resets when you sign out and that is not linked to
            your account, family, device, or Apple ID. These events never include names, baby
            details, log contents, chat messages, IP addresses, or advertising identifiers. On
            lull.family, we use cookie-less web analytics and performance monitoring (page views and
            Core Web Vitals) without cookies or cross-site tracking.
          </li>
        </ul>
      </div>

      <h2 style={sectionTitleStyle}>2. How We Use Information</h2>
      <ul>
        <li>
          Sync baby logs, profiles, and plans across invited caregivers in your family (up to 6
          caregivers).
        </li>
        <li>
          Generate adaptive daily sleep plans and reply to Ask Lull chat messages when an active AI
          subscription is enabled.
        </li>
        <li>Schedule and deliver push notifications and reminders you enable.</li>
        <li>
          Verify Apple subscription entitlements, enforce fair-use and abuse protections, and
          maintain service reliability.
        </li>
        <li>
          Measure, in aggregate only, how many people complete onboarding, view plans, and subscribe,
          so we can improve the app. We never use this to profile individuals or for advertising.
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>3. Service Providers &amp; AI Processing</h2>
      <p>We share data only with the infrastructure providers needed to run Lull:</p>
      <ul>
        <li>
          <strong>Vercel</strong> (application hosting and API compute, plus Vercel Web Analytics
          and Vercel Speed Insights: cookie-less, aggregate page-view counts and page performance
          metrics for lull.family)
        </li>
        <li>
          <strong>Neon</strong> (managed PostgreSQL database storage)
        </li>
        <li>
          <strong>Upstash QStash</strong> (delayed scheduling of sleep/feed reminders and sync
          pushes)
        </li>
        <li>
          <strong>Apple</strong> (Sign in with Apple authentication, APNs push delivery, and App
          Store billing)
        </li>
        <li>
          <strong>AI Inference (Active AI Plans Only):</strong> On Standard, Pro, and BYOK plans,
          relevant baby log context and chat messages are transmitted over encrypted HTTPS
          connections via <strong>OpenRouter</strong> to AI model providers solely to produce your
          sleep plan and replies. On Standard and Pro using Lull&apos;s included AI, Lull requests
          zero-data-retention, non-training routing (<code>data_collection: deny</code>) wherever
          supported. On BYOK plans, or when a Standard or Pro family owner opts in to using their
          own OpenRouter key, inference privacy, logging, and retention are governed by your own
          OpenRouter account settings.
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>4. Children&apos;s Privacy</h2>
      <p>
        Lull is intended strictly for adult parents and caregivers (18 years or older) to record
        care information about their infants and toddlers. Lull is not directed to children under 13
        (or 16 in the EEA/UK), and we do not knowingly collect personal information directly from
        children.
      </p>

      <h2 style={sectionTitleStyle}>5. Data Retention &amp; Account Deletion</h2>
      <p>
        You can delete your account anytime inside the app at{" "}
        <strong>Settings → Account → Delete account</strong>, or by emailing{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
        .
      </p>
      <ul>
        <li>
          <strong>Solo family:</strong> Deleting your account revokes your Sign in with Apple
          authorization and permanently deletes your family, babies, events, plans, chat history,
          and encrypted BYOK key.
        </li>
        <li>
          <strong>Shared family:</strong> Deleting your account removes your member profile and
          devices while preserving shared family logs for the remaining caregivers.
        </li>
        <li>
          <strong>Billing &amp; anti-fraud records:</strong> Minimal Apple transaction identifiers (
          <code>originalTransactionId</code>, subscription status, and webhook deduplication logs)
          may be retained after deletion only as needed to honor Restore Purchases, handle Apple
          refunds/notifications, or meet legal/accounting obligations.
        </li>
        <li>
          <strong>Product interaction events:</strong> Unlinked funnel events cannot be tied back to
          your account, so they are not removed by account deletion. They are automatically deleted
          after 90 days.
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>6. Your Privacy Rights &amp; Contact</h2>
      <p>
        Depending on where you live (including the EEA, UK, or US states such as California), you
        may have the right to access, correct, export, or delete your personal information, or
        object to certain processing. To exercise any of these rights or ask a privacy question,
        email{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
        .
      </p>

      <h2 style={sectionTitleStyle}>7. Non-Medical Notice</h2>
      <p>
        Lull is a sleep planning and tracking tool, not medical advice. Please do not submit
        sensitive medical records beyond everyday sleep and feeding notes, and always consult your
        pediatrician for medical concerns.
      </p>
    </SiteShell>
  );
}
