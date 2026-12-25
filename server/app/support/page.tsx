import type { Metadata } from "next";

import {
  SiteShell,
  accentLinkStyle,
  cardStyle,
  headingStyle,
  mutedStyle,
  sectionTitleStyle,
} from "../_components/SiteShell";

const SUPPORT_DESCRIPTION =
  "Help with Lull on iPhone, iPad, and Apple Watch: setup, subscriptions, billing grace periods, caregiver sharing, Live Activities, and account management.";

export const metadata: Metadata = {
  title: "Support",
  description: SUPPORT_DESCRIPTION,
  alternates: {
    canonical: "/support",
  },
  openGraph: {
    type: "website",
    locale: "en_US",
    url: "/support",
    siteName: "Lull",
    title: "Support — Lull",
    description: SUPPORT_DESCRIPTION,
  },
  twitter: {
    card: "summary",
    title: "Support — Lull",
    description: SUPPORT_DESCRIPTION,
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
        <div id="apple-watch" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Apple Watch app &amp; complications</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            Requires <strong>watchOS 26 or later</strong>. With{" "}
            <strong>Automatic App Install</strong> on, Lull installs on your Apple Watch
            automatically; otherwise install it from the <strong>Watch</strong> app on your iPhone (
            <strong>Available Apps → Lull</strong>). Open Lull on your Watch once while signed in on
            your iPhone to connect. Add Lull to your Watch face with{" "}
            <strong>circular, corner, or rectangular</strong> complications, and your Live Activity
            appears in the <strong>Smart Stack</strong>, including the Always-On ring when your
            wrist is down. If Watch times or complications stop updating after an update, make sure
            both your iPhone and Apple Watch apps are on the latest version and open Lull on your
            iPhone once.
          </p>
        </div>

        <div id="subscription" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Manage or cancel a subscription</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            Open Lull → <strong>Settings → Subscription → Manage Subscription</strong>, or
            Apple&apos;s <strong>iOS Settings → Apple Account → Subscriptions</strong>. If you
            cancel, AI planning continues until the end of your current billing period and manual
            logging stays free forever.
          </p>
        </div>

        <div id="restore" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Restore Purchases</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            If you reinstalled Lull or switched devices, the family <strong>owner</strong> can open{" "}
            <strong>Settings → Subscription</strong> and tap <strong>Restore Purchases</strong>{" "}
            while signed into the Apple Account that purchased the plan. Invited caregivers do not
            need to restore — they inherit the family&apos;s plan automatically.
          </p>
        </div>

        <div id="billing" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>
            Payment issues, grace periods &amp; free mode
          </h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            If a renewal payment fails, Lull keeps AI planning active during a{" "}
            <strong>16-day Billing Grace Period</strong> while Apple retries — tap{" "}
            <strong>Update</strong> on the banner or update your payment method in{" "}
            <strong>iOS Settings → Apple Account → Subscriptions</strong>. If the subscribing
            caregiver leaves or deletes their account, remaining caregivers have a{" "}
            <strong>7-day grace period</strong> for another owner to subscribe. Even without an
            active subscription, manual logging, full history, past chats, and caregiver sync remain{" "}
            <strong>free forever</strong>. Apple processes all App Store billing and refunds at{" "}
            <a
              href="https://reportaproblem.apple.com"
              style={accentLinkStyle}
              rel="noopener noreferrer"
            >
              reportaproblem.apple.com
            </a>
            .
          </p>
        </div>

        <div id="caregivers" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Share Lull with caregivers</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            One Lull subscription covers <strong>up to 6 caregivers total</strong> in the same
            family — Apple Family Sharing is not needed. A family owner can invite caregivers under{" "}
            <strong>Settings → Caregivers → Add a caregiver</strong> (QR code or share link; each
            invite is single-use and valid for 24 hours).
          </p>
        </div>

        <div id="notifications" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Live Activities &amp; reminders</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            Manage notifications and Lock Screen / Dynamic Island updates under{" "}
            <strong>Settings → Notifications</strong> (including the{" "}
            <strong>Live Activities</strong> toggle). If Lull shows <em>Off in iOS Settings</em>,
            tap <strong>Open Settings</strong> to allow Live Activities and Notifications for Lull.
          </p>
        </div>

        <div id="byok" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>
            Using your own OpenRouter key (optional BYOK)
          </h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            On the BYOK plan (<strong>Settings → Model &amp; key</strong>), or optionally on
            Standard/Pro (<strong>Settings → Subscription → Use my own OpenRouter key</strong>), a
            family owner can connect an OpenRouter key. Your key is encrypted on Lull&apos;s server
            and never stored on your phone. When enabled, AI calls use your OpenRouter account and
            OpenRouter privacy settings instead of Lull&apos;s managed zero-data-retention routing.
            You can return anytime via{" "}
            <strong>Switch back to Lull&apos;s included AI</strong>, which permanently deletes your
            saved key.
          </p>
        </div>

        <div id="delete-account" style={cardStyle}>
          <h2 style={{ fontSize: 17, margin: "0 0 6px" }}>Delete your account</h2>
          <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
            Open <strong>Settings → Account → Delete account</strong> in Lull. Deleting your account
            does not cancel an Apple subscription — cancel separately in Apple Account Settings if
            you no longer wish to renew.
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
