import {
  SiteShell,
  accentLinkStyle,
  cardStyle,
  headingStyle,
  mutedStyle,
  sectionTitleStyle,
} from "./_components/SiteShell";

export default function HomePage() {
  return (
    <SiteShell>
      <section style={{ paddingTop: 12 }}>
        <h1 style={headingStyle}>A calm baby sleep plan that adapts with your day.</h1>
        <p style={{ ...mutedStyle, fontSize: 18, margin: "0 0 24px", maxWidth: 620 }}>
          Lull logs naps, nights, feeds, and diapers on iPhone and iPad, shares them across your
          whole family, and keeps a flexible AI plan for the rest of the day as things actually
          happen.
        </p>

        <div
          style={{
            display: "grid",
            gridTemplateColumns: "repeat(auto-fit, minmax(210px, 1fr))",
            gap: 14,
            marginTop: 24,
          }}
        >
          <div style={cardStyle}>
            <h2 style={{ fontSize: 16, margin: "0 0 6px" }}>Live day ring</h2>
            <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
              See elapsed awake or sleep time, gentle put-down and wake windows, and what is coming
              up next at a glance.
            </p>
          </div>
          <div style={cardStyle}>
            <h2 style={{ fontSize: 16, margin: "0 0 6px" }}>Whole-family sync</h2>
            <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
              Invite up to 6 caregivers by QR code so parents, partners, and grandparents stay in
              sync in real time.
            </p>
          </div>
          <div style={cardStyle}>
            <h2 style={{ fontSize: 16, margin: "0 0 6px" }}>Free manual logging</h2>
            <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
              Sleep, feed, and diaper logging, full history, Today timeline, and caregiver sync stay
              free forever even without an AI plan.
            </p>
          </div>
        </div>
      </section>

      <section style={{ marginTop: 40 }}>
        <h2 style={sectionTitleStyle}>Simple family-wide plans</h2>
        <p style={{ ...mutedStyle, margin: "0 0 18px" }}>
          One App Store subscription covers your whole family (up to 6 caregivers). On Standard and
          Pro, Lull selects and continuously upgrades the underlying AI models automatically.
        </p>

        <div
          style={{
            display: "grid",
            gridTemplateColumns: "repeat(auto-fit, minmax(210px, 1fr))",
            gap: 14,
          }}
        >
          <div style={{ ...cardStyle, borderColor: "rgba(181, 171, 247, 0.55)" }}>
            <div style={{ fontSize: 12, color: "#b5abf7", fontWeight: 600, marginBottom: 4 }}>
              RECOMMENDED
            </div>
            <h3 style={{ fontSize: 18, margin: "0 0 6px" }}>Standard</h3>
            <p style={{ fontSize: 16, fontWeight: 600, margin: "0 0 6px" }}>
              $12.99/mo · $119.99/yr
            </p>
            <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
              Fast, reliable everyday AI planning, proactive nudges, and Ask Lull chat. Includes a
              7-day free trial for eligible subscribers.
            </p>
          </div>

          <div style={cardStyle}>
            <div style={{ fontSize: 12, color: "#fcd466", fontWeight: 600, marginBottom: 4 }}>
              DEEPER REASONING
            </div>
            <h3 style={{ fontSize: 18, margin: "0 0 6px" }}>Pro</h3>
            <p style={{ fontSize: 16, fontWeight: 600, margin: "0 0 6px" }}>
              $24.99/mo · $239.99/yr
            </p>
            <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
              Deeper reasoning for tough nights, nap transitions, and detailed Ask Lull
              conversations. Upgrade anytime.
            </p>
          </div>

          <div style={cardStyle}>
            <div style={{ fontSize: 12, color: "#a8abd6", fontWeight: 600, marginBottom: 4 }}>
              ADVANCED
            </div>
            <h3 style={{ fontSize: 18, margin: "0 0 6px" }}>BYOK</h3>
            <p style={{ fontSize: 16, fontWeight: 600, margin: "0 0 6px" }}>
              $1.99/mo · $19.99/yr
            </p>
            <p style={{ ...mutedStyle, fontSize: 14, margin: 0 }}>
              Connect your own OpenRouter API key and choose your own model and reasoning level.
              Includes a 7-day free trial for eligible subscribers.
            </p>
          </div>
        </div>

        <p style={{ ...mutedStyle, fontSize: 13, marginTop: 14 }}>
          Need help or have questions? Visit{" "}
          <a href="/support" style={accentLinkStyle}>
            Support
          </a>{" "}
          or email{" "}
          <a href="mailto:hello@lull.family" style={accentLinkStyle}>
            hello@lull.family
          </a>
          .
        </p>
      </section>
    </SiteShell>
  );
}
