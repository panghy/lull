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
};

export default function TermsPage() {
  return (
    <SiteShell>
      <h1 style={headingStyle}>Terms of Use</h1>
      <p style={{ ...mutedStyle, marginTop: 0 }}>Effective date: December 15, 2026 · Operator: Lull</p>

      <div style={{ ...cardStyle, borderColor: "rgba(252, 212, 102, 0.45)", marginBottom: 24 }}>
        <strong>Important — Not Medical Advice:</strong> Lull is a sleep planning and tracking
        tool, not medical advice, diagnosis, or treatment. AI-generated sleep windows and chat
        responses are informational only and may be inaccurate. Always consult a qualified
        pediatrician or healthcare professional regarding your baby&apos;s health, feeding, fever,
        or medical concerns.
      </div>

      <h2 style={sectionTitleStyle}>1. Free manual logging &amp; paid AI plans</h2>
      <p>
        Lull is free to download. Manual logging of sleep, feeds, diapers, and notes, full history,
        the Today timeline, and caregiver sync remain free forever, even if a paid subscription
        lapses or is canceled.
      </p>

      <h2 style={sectionTitleStyle}>2. Auto-renewing App Store subscriptions</h2>
      <p>
        AI sleep planning, proactive nudges, and Ask Lull chat require an active Lull subscription
        purchased through Apple&apos;s App Store:
      </p>
      <ul>
        <li>
          <strong>Standard:</strong> $12.99/month or $119.99/year (7-day free trial for eligible
          new subscribers).
        </li>
        <li>
          <strong>Pro:</strong> $24.99/month or $239.99/year (no free trial; upgrade anytime).
        </li>
        <li>
          <strong>BYOK (Bring Your Own Key):</strong> $1.99/month or $19.99/year (7-day free trial
          for eligible new subscribers).
        </li>
      </ul>
      <ul>
        <li>
          Payment is charged to your Apple Account at confirmation of purchase (or after any
          applicable free trial ends).
        </li>
        <li>
          Subscriptions automatically renew for the same duration unless canceled at least{" "}
          <strong>24 hours before the end of the current period</strong>.
        </li>
        <li>
          You can manage or cancel your subscription anytime in your Apple Account Settings.
          Leaving a family or deleting your Lull account does not automatically cancel an active
          Apple subscription.
        </li>
        <li>
          Apple Family Sharing is not enabled on Lull subscriptions because one Lull subscription
          already covers your whole Lull family (up to 6 caregivers invited inside the app).
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>3. Managed AI models &amp; fair use</h2>
      <p>
        On Standard and Pro plans, Lull selects and continuously upgrades the underlying AI models
        without promising any specific model name or third-party vendor. To keep plans sustainable
        for all families, unusually heavy usage may temporarily step down to a faster model until
        your rolling usage window refreshes. Manual logging is never affected.
      </p>

      <h2 style={sectionTitleStyle}>4. Grace periods &amp; family changes</h2>
      <ul>
        <li>
          <strong>Billing Grace Period:</strong> If an Apple renewal payment fails, AI planning
          remains active for up to 16 days while Apple retries payment.
        </li>
        <li>
          <strong>Family Transition Grace:</strong> If the paying member leaves or is removed from
          a shared family, their subscription detaches immediately and remaining family members
          receive 7 days of uninterrupted AI planning so a remaining owner can subscribe.
        </li>
      </ul>

      <h2 style={sectionTitleStyle}>5. BYOK tier terms</h2>
      <p>
        The BYOK tier requires both an active Lull BYOK subscription and your own OpenRouter API
        key. You are responsible for your OpenRouter account, usage charges, and compliance with
        OpenRouter&apos;s terms.
      </p>

      <h2 style={sectionTitleStyle}>6. Acceptable use &amp; liability</h2>
      <p>
        Lull is provided &ldquo;as is&rdquo; without warranties of any kind. To the maximum extent
        permitted by law, Lull is not liable for indirect, incidental, or consequential damages
        arising from use of the app. We may suspend accounts that attempt to abuse or circumvent
        service limits.
      </p>

      <h2 style={sectionTitleStyle}>7. Contact</h2>
      <p>
        Questions about these terms? Email{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
        .
      </p>
    </SiteShell>
  );
}
