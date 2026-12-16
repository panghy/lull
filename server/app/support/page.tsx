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
  title: "Support",
  description: "Help with Lull subscriptions, caregivers, and account management.",
  alternates: {
    canonical: "/support",
  },
  openGraph: {
    type: "website",
    locale: "en_US",
    url: "/support",
    siteName: "Lull",
    title: "Support — Lull",
    description: "Help with Lull subscriptions, caregivers, and account management.",
  },
  twitter: {
    card: "summary",
    title: "Support — Lull",
    description: "Help with Lull subscriptions, caregivers, and account management.",
  },
};

export default function SupportPage() {
  return (
    <SiteShell>
      <h1 style={headingStyle}>Support</h1>
      <p style={{ ...mutedStyle, marginTop: 0 }}>
        Need help with Lull? Email us anytime at{" "}
        <a href="mailto:hello@lull.family" style={accentLinkStyle}>
          hello@lull.family
        </a>
        .
      </p>

      <div style={{ display: "flex", flexDirection: "column", gap: 14, marginTop: 24 }}>
        <div style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Manage or cancel a subscription</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            Open Lull → <strong>Settings → Subscription → Manage Subscription</strong>, or open
            Apple&apos;s iOS Settings → your Apple Account → Subscriptions. If you cancel, AI
            planning continues until the end of your current billing period and manual logging stays
            free forever.
          </p>
        </div>

        <div style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Restore Purchases</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            If you reinstalled Lull, signed in on a new device, or started a new family, open{" "}
            <strong>Settings → Subscription</strong> and tap <strong>Restore Purchases</strong>{" "}
            while signed in with the Apple Account that purchased the plan.
          </p>
        </div>

        <div style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Share Lull with caregivers</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            A family can include up to 6 caregivers total. A family owner can add caregivers under{" "}
            <strong>Settings → Caregivers → Add a caregiver</strong>, and everyone in the family
            shares one subscription automatically.
          </p>
        </div>

        <div style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Delete your account</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            Open <strong>Settings → Account → Delete account</strong> in Lull. Remember to cancel
            any active Apple subscription separately in Apple Account Settings if you no longer wish
            to renew.
          </p>
        </div>
      </div>

      <h2 style={sectionTitleStyle}>Medical questions</h2>
      <p style={mutedStyle}>
        Lull is a sleep planning and tracking tool, not medical advice. For medical questions or
        urgent concerns about your baby, please contact your pediatrician or local medical services.
      </p>
    </SiteShell>
  );
}
