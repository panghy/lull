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
};

export default function PrivacyPage() {
  return (
    <SiteShell>
      <h1 style={headingStyle}>Privacy Policy</h1>
      <p style={{ ...mutedStyle, marginTop: 0 }}>Effective date: December 15, 2026 · Operator: Lull</p>

      <p>
        Lull is built for parents and caregivers. We collect only the information required to sync
        your family&apos;s baby log across devices, deliver sleep planning and notifications, and
        verify App Store subscriptions. We never sell your personal data, we run no third-party
        advertising, and we perform no cross-app tracking.
      </p>

      <h2 style={sectionTitleStyle}>1. Data we collect</h2>
      <div style={cardStyle}>
        <ul style={{ margin: 0, paddingLeft: 20, display: "flex", flexDirection: "column", gap: 10 }}>
          <li>
            <strong>Sign in with Apple User ID:</strong> Used strictly to authenticate your account
            and link you to your Lull family (along with an optional caregiver display name you
            choose).
          </li>
          <li>
            <strong>Purchase History:</strong> App Store StoreKit 2 transaction and renewal records
            used to verify and activate your family&apos;s Lull subscription tier. Payment details
            are handled exclusively by Apple; Lull never receives your payment card information.
          </li>
          <li>
            <strong>User Content:</strong> Baby profiles (name, birth date, optional due date,
            pronouns, feeding preferences), logged events (sleep, feeds, diapers, stirs, cues,
            notes), AI-generated sleep plans, and Ask Lull chat messages.
          </li>
          <li>
            <strong>Device &amp; Push Identifiers:</strong> Apple Push Notification service (APNs)
            device tokens, app build version, and supported tool manifest used to deliver real-time
            family sync and sleep/feeding reminders.
          </li>
        </ul>
      </div>

      <h2 style={sectionTitleStyle}>2. How we use your data</h2>
      <ul>
        <li>To sync baby logs, profiles, and sleep plans across invited caregivers in your family.</li>
        <li>
          To generate adaptive daily sleep plans and answer your Ask Lull chat questions when an
          active AI subscription is enabled.
        </li>
        <li>To schedule and deliver push notifications and reminders you opt into.</li>
        <li>To verify subscription status, prevent abuse, and maintain service reliability.</li>
      </ul>

      <h2 style={sectionTitleStyle}>3. Infrastructure &amp; AI processing</h2>
      <p>
        Lull uses trusted cloud infrastructure providers to host our API, Postgres database, push
        queue, and Apple Push Notification delivery. On active AI plans (Standard, Pro, or BYOK),
        relevant baby log context and chat prompts are sent over encrypted connections to AI model
        inference providers solely to generate your sleep plan and replies. On BYOK plans, your
        OpenRouter API key is encrypted at rest on Lull&apos;s server and never stored in plaintext
        on your phone.
      </p>

      <h2 style={sectionTitleStyle}>4. Retention &amp; account deletion</h2>
      <p>
        You can delete your account at any time directly inside the app under{" "}
        <strong>Settings → Account → Delete account</strong>. If you are the only member of your
        family, deleting your account permanently removes your babies, events, plans, and chat
        history. In a shared family, deleting your account removes your member record while leaving
        shared family logs intact for the remaining caregivers. You may also request data deletion
        by emailing{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
        .
      </p>

      <h2 style={sectionTitleStyle}>5. Non-medical notice</h2>
      <p>
        Lull is a sleep planning and tracking tool, not medical advice. Please do not submit
        sensitive medical records beyond everyday sleep and feeding notes, and always consult your
        pediatrician for medical concerns.
      </p>

      <h2 style={sectionTitleStyle}>6. Contact</h2>
      <p>
        Questions about privacy? Email{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
        .
      </p>
    </SiteShell>
  );
}
