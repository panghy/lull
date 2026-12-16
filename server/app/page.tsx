import type { Metadata } from "next";

import { getAppStoreCta, isAppStoreLive } from "./_components/appStore";
import { PricingSection } from "./_components/landing/PricingSection";
import { AskLullMockup } from "./_components/landing/mockups/AskLullMockup";
import { HomeNightMockup } from "./_components/landing/mockups/HomeNightMockup";
import { PlanPickerMockup } from "./_components/landing/mockups/PlanPickerMockup";
import { SubscriptionMockup } from "./_components/landing/mockups/SubscriptionMockup";

const LANDING_TITLE = "Lull — Calm baby sleep tracker & nap planner for iPhone";
const LANDING_DESCRIPTION =
  "Lull is an iOS baby sleep planner and manual log for families. Live day ring, gentle nap and bedtime windows, caregiver sync, and Ask Lull chat.";

export const metadata: Metadata = {
  title: {
    absolute: LANDING_TITLE,
  },
  openGraph: {
    type: "website",
    locale: "en_US",
    url: "/",
    siteName: "Lull",
    title: LANDING_TITLE,
    description: LANDING_DESCRIPTION,
  },
  twitter: {
    card: "summary_large_image",
    title: LANDING_TITLE,
    description: LANDING_DESCRIPTION,
  },
};

function getFaqItems(appStoreLive: boolean) {
  return [
    {
      q: "Which AI does Lull use?",
      a: "On Standard and Pro, Lull chooses the models and keeps upgrading them as better ones arrive. Standard is tuned for fast everyday planning; Pro spends more thought on the morning plan and on your questions. On Your own key, you pick.",
    },
    {
      q: "Does every caregiver need to pay?",
      a: "No. One subscription covers the whole family, up to 6 caregivers. Anyone who joins with your invite is covered at once.",
    },
    {
      q: "What happens to my data if I cancel?",
      a: "Nothing is deleted. Manual logging, history, edits and family sync keep working for free. Only AI planning, chat answers and nudges pause, and they come back the moment you resubscribe.",
    },
    {
      q: "Can I use Apple Family Sharing?",
      a: "No. Lull shares through its own QR invites instead, so one plan always stays with one family.",
    },
    {
      q: "I already have an OpenRouter key. Do I need Standard?",
      a: "No. Your own key (BYOK) costs $1.99 a month for the app, sync and reminders, and the AI usage is billed to your key.",
    },
    {
      q: "Is there an Android version?",
      a: appStoreLive
        ? "Not yet. Lull is on iPhone and iPad (iOS 26), and is free to download from the App Store."
        : "Not yet. Lull is coming soon to iPhone and iPad (iOS 26), and will be free to download from the App Store.",
    },
    {
      q: "Does Lull follow a specific sleep-training method?",
      a: "No. Lull adapts to your family's routine and never pushes rigid schedules or cry-it-out. Whether you contact nap, feed to sleep, or put your baby down awake, Lull plans around what actually works for your baby.",
    },
  ] as const;
}

export default function HomePage() {
  const appStoreLive = isAppStoreLive();
  const faqItems = getFaqItems(appStoreLive);
  const navCta = getAppStoreCta("Get Lull", appStoreLive, "#pricing");
  const heroCta = getAppStoreCta("Download free", appStoreLive, "#pricing");
  const footerCta = getAppStoreCta("Download free", appStoreLive, "#pricing");

  return (
    <div className="lull-page">
      {/* NAV + HERO */}
      <header
        style={{
          position: "relative",
          background:
            "linear-gradient(180deg, var(--night-bg-top) 0%, var(--night-bg) 62%, var(--night-bg) 100%)",
          overflow: "hidden",
        }}
      >
        <div className="stars" aria-hidden="true" />

        <nav className="lull-nav" aria-label="Primary">
          <a
            href="#top"
            style={{
              display: "flex",
              alignItems: "center",
              gap: 12,
              color: "var(--night-text)",
            }}
          >
            <img
              src="/lull-icon.png"
              alt=""
              width={40}
              height={40}
              style={{ width: 40, height: 40, borderRadius: 10 }}
            />
            <span
              style={{
                fontFamily: "var(--font-display)",
                fontWeight: 600,
                fontSize: 28,
                lineHeight: 1,
              }}
            >
              Lull
            </span>
          </a>

          <div
            style={{
              display: "flex",
              flexWrap: "wrap",
              gap: "4px 24px",
              flex: "1 1 auto",
              fontWeight: 500,
              fontSize: 15,
            }}
          >
            <a className="lull-nav-link" href="#how">
              How it works
            </a>
            <a className="lull-nav-link" href="#families">
              Families
            </a>
            <a className="lull-nav-link" href="#pricing">
              Pricing
            </a>
            <a className="lull-nav-link" href="#faq">
              Questions
            </a>
          </div>

          <a
            className="lull-btn lull-btn-muted"
            href={navCta.href}
            {...(navCta.isExternal ? { rel: "noopener noreferrer" } : {})}
            style={{
              minHeight: 44,
              padding: "0 20px",
              borderRadius: 9999,
              fontWeight: 600,
              fontSize: 15,
              lineHeight: 1,
            }}
          >
            {navCta.label}
          </a>
        </nav>

        <div id="top" className="lull-hero">
          <div
            style={{
              flex: "1 1 440px",
              display: "flex",
              flexDirection: "column",
              gap: 24,
              minWidth: 0,
            }}
          >
            <p
              style={{
                margin: 0,
                fontWeight: 500,
                fontSize: 15,
                lineHeight: 1.4,
                color: "var(--night-dim)",
              }}
            >
              {appStoreLive
                ? "On the App Store · iPhone & iPad (iOS 26)"
                : "Coming soon on the App Store · iPhone & iPad (iOS 26)"}
            </p>
            <h1
              style={{
                margin: 0,
                fontFamily: "var(--font-display)",
                fontWeight: 600,
                fontSize: "clamp(40px, 5.2vw, 64px)",
                lineHeight: 1.04,
                color: "var(--night-text)",
                letterSpacing: "-0.5px",
              }}
            >
              Log the night in plain words. Lull keeps the plan.
            </h1>
            <p
              style={{
                margin: 0,
                maxWidth: "34em",
                fontWeight: 400,
                fontSize: 19,
                lineHeight: 1.55,
                color: "var(--night-text)",
              }}
            >
              Tap a button or just say what happened: a bottle at 11:45, a stir at 2:15. Lull logs
              it, then quietly keeps the day&apos;s plan for your baby: the next nap, bedtime, the
              dream feed and the morning wake, each with the reason why.
            </p>
            <div style={{ display: "flex", flexWrap: "wrap", gap: 12, alignItems: "center" }}>
              <a
                className="lull-btn lull-btn-primary"
                href={heroCta.href}
                {...(heroCta.isExternal ? { rel: "noopener noreferrer" } : {})}
                style={{
                  gap: 10,
                  minHeight: 64,
                  padding: "0 28px",
                  borderRadius: 20,
                  fontWeight: 600,
                  fontSize: appStoreLive ? 19 : 17,
                  lineHeight: 1.2,
                }}
              >
                {heroCta.isExternal ? (
                  <svg
                    aria-hidden="true"
                    viewBox="0 0 24 24"
                    width="22"
                    height="22"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="2"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                  >
                    <path d="M12 3v12M7 10l5 5 5-5M5 21h14" />
                  </svg>
                ) : null}
                {heroCta.label}
              </a>
              <a
                className="lull-btn lull-btn-surface"
                href="#how"
                style={{
                  minHeight: 64,
                  padding: "0 24px",
                  borderRadius: 20,
                  fontWeight: 600,
                  fontSize: 17,
                  lineHeight: 1.2,
                }}
              >
                See how it works
              </a>
            </div>
            <p
              style={{
                margin: 0,
                fontWeight: 400,
                fontSize: 15,
                lineHeight: 1.5,
                color: "var(--night-dim)",
              }}
            >
              Free to download. Manual logging and 6-caregiver sync are free forever. Adaptive AI
              plans include a 7-day free trial (or $1.99/mo with your own key).
            </p>
          </div>

          <div className="lull-hero-phones">
            <AskLullMockup className="lull-phone-back" />
            <HomeNightMockup />
          </div>
        </div>
      </header>

      <main>
        {/* HOW IT WORKS */}
        <section
          id="how"
          className="lull-section"
          style={{ background: "var(--night-bg)", borderTop: "1px solid var(--night-line)" }}
        >
          <div className="lull-container" style={{ display: "flex", flexDirection: "column", gap: 56 }}>
            <div style={{ display: "flex", flexDirection: "column", gap: 16, maxWidth: 760 }}>
              <h2
                style={{
                  margin: 0,
                  fontFamily: "var(--font-display)",
                  fontWeight: 600,
                  fontSize: "clamp(34px, 4vw, 48px)",
                  lineHeight: 1.08,
                  color: "var(--night-text)",
                }}
              >
                Built for 3 AM, when you have one free hand.
              </h2>
              <p style={{ margin: 0, fontWeight: 400, fontSize: 18, lineHeight: 1.55 }}>
                The screen takes its color from what your baby is doing. After bedtime it goes
                near-black, dims its text and keeps the big buttons where your thumb already is.
                Lock Screen Live Activities keep the live timer visible at a glance, and every tap
                gives you a 10-second Undo.
              </p>
            </div>

            <div className="lull-how-grid">
              <article
                style={{
                  background: "var(--night-card)",
                  border: "1px solid var(--night-line)",
                  borderRadius: 24,
                  padding: 28,
                  display: "flex",
                  flexDirection: "column",
                  gap: 20,
                }}
              >
                <div
                  aria-hidden="true"
                  style={{
                    display: "flex",
                    flexDirection: "column",
                    gap: 10,
                    minHeight: 236,
                    justifyContent: "flex-end",
                  }}
                >
                  <div
                    style={{
                      alignSelf: "flex-end",
                      maxWidth: "85%",
                      padding: "11px 14px",
                      borderRadius: "20px 20px 6px 20px",
                      background: "var(--accent-muted)",
                      color: "var(--on-accent-muted)",
                      fontWeight: 500,
                      fontSize: 15.5,
                      lineHeight: "21px",
                    }}
                  >
                    Bottle at 11:45, 90 ml. Back down by 11:55
                  </div>
                  <div
                    style={{
                      display: "flex",
                      alignItems: "center",
                      gap: 8,
                      padding: "10px 14px",
                      borderRadius: 16,
                      background: "var(--night-card-hi)",
                      border: "1px solid var(--night-line)",
                      fontWeight: 400,
                      fontSize: 14,
                      lineHeight: 1.3,
                    }}
                  >
                    <span style={{ color: "var(--sun)" }}>✓</span>
                    <span>Bottle 90 ml · 11:45 PM</span>
                    <span
                      style={{ marginLeft: "auto", fontWeight: 600, color: "var(--accent)" }}
                    >
                      Undo
                    </span>
                  </div>
                  <div
                    style={{
                      display: "flex",
                      alignItems: "center",
                      gap: 8,
                      padding: "10px 14px",
                      borderRadius: 16,
                      background: "var(--night-card-hi)",
                      border: "1px solid var(--night-line)",
                      fontWeight: 400,
                      fontSize: 14,
                      lineHeight: 1.3,
                    }}
                  >
                    <span style={{ color: "var(--sun)" }}>✓</span>
                    <span>Asleep from 11:55 PM</span>
                    <span
                      style={{ marginLeft: "auto", fontWeight: 600, color: "var(--accent)" }}
                    >
                      Undo
                    </span>
                  </div>
                </div>
                <h3
                  style={{
                    margin: 0,
                    fontFamily: "var(--font-display)",
                    fontWeight: 600,
                    fontSize: 26,
                    lineHeight: 1.2,
                    color: "var(--night-text)",
                  }}
                >
                  Say it however it comes out
                </h3>
                <p style={{ margin: 0, fontWeight: 400, fontSize: 16, lineHeight: 1.55 }}>
                  Type or dictate a line. Lull turns it into feeds, sleeps, diapers and stirs, shows
                  a receipt for each, and lets you undo with one tap. Back-dating and edits work the
                  same way.
                </p>
              </article>

              <article
                style={{
                  background: "var(--night-card)",
                  border: "1px solid var(--night-line)",
                  borderRadius: 24,
                  padding: 28,
                  display: "flex",
                  flexDirection: "column",
                  gap: 20,
                }}
              >
                <div
                  aria-hidden="true"
                  style={{
                    display: "flex",
                    flexDirection: "column",
                    gap: 12,
                    minHeight: 236,
                    justifyContent: "flex-end",
                  }}
                >
                  <div
                    style={{
                      padding: 16,
                      borderRadius: 20,
                      background: "var(--night-status)",
                      border: "1px solid var(--night-line)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 6,
                    }}
                  >
                    <p
                      style={{
                        margin: 0,
                        fontWeight: 600,
                        fontSize: 13,
                        lineHeight: 1.3,
                        letterSpacing: 0.8,
                        textTransform: "uppercase",
                        color: "var(--night-dim)",
                      }}
                    >
                      Plan · 2:40 AM
                    </p>
                    <p
                      style={{
                        margin: 0,
                        fontWeight: 600,
                        fontSize: 17,
                        lineHeight: 1.3,
                        color: "var(--night-text)",
                      }}
                    >
                      Before 5:30 AM it&apos;s still night.
                    </p>
                    <p
                      style={{
                        margin: 0,
                        fontWeight: 400,
                        fontSize: 15,
                        lineHeight: 1.45,
                        color: "var(--night-dim)",
                      }}
                    >
                      Milo took a full bottle at 11:45, so a stir now is more likely light sleep
                      than hunger. Give it a few minutes before going in.
                    </p>
                  </div>
                  <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
                    <span
                      style={{
                        display: "inline-flex",
                        alignItems: "center",
                        minHeight: 32,
                        padding: "0 12px",
                        borderRadius: 9999,
                        background: "var(--night-card-hi)",
                        fontWeight: 500,
                        fontSize: 14,
                        lineHeight: 1,
                      }}
                    >
                      Morning window 6:00–7:00
                    </span>
                    <span
                      style={{
                        display: "inline-flex",
                        alignItems: "center",
                        minHeight: 32,
                        padding: "0 12px",
                        borderRadius: 9999,
                        background: "var(--night-card-hi)",
                        fontWeight: 500,
                        fontSize: 14,
                        lineHeight: 1,
                      }}
                    >
                      Up around 6:30 AM
                    </span>
                  </div>
                </div>
                <h3
                  style={{
                    margin: 0,
                    fontFamily: "var(--font-display)",
                    fontWeight: 600,
                    fontSize: 26,
                    lineHeight: 1.2,
                    color: "var(--night-text)",
                  }}
                >
                  A plan that explains itself
                </h3>
                <p style={{ margin: 0, fontWeight: 400, fontSize: 16, lineHeight: 1.55 }}>
                  Lull plans naps, bedtime, the dream feed and the morning around what actually
                  happened today, and every card says why. When the night changes, the plan changes
                  with it.
                </p>
              </article>

              <article
                style={{
                  background: "var(--night-card)",
                  border: "1px solid var(--night-line)",
                  borderRadius: 24,
                  padding: 28,
                  display: "flex",
                  flexDirection: "column",
                  gap: 20,
                }}
              >
                <div
                  aria-hidden="true"
                  style={{
                    display: "flex",
                    flexDirection: "column",
                    gap: 12,
                    minHeight: 236,
                    justifyContent: "flex-end",
                  }}
                >
                  <div
                    style={{
                      padding: 14,
                      borderRadius: 18,
                      background: "var(--lavender-solid)",
                      color: "#ffffff",
                      display: "flex",
                      flexDirection: "column",
                      gap: 10,
                    }}
                  >
                    <div
                      style={{
                        height: 4,
                        borderRadius: 2,
                        background: "#ffffff40",
                        overflow: "hidden",
                      }}
                    >
                      <i
                        style={{
                          display: "block",
                          width: "62%",
                          height: "100%",
                          background: "#ffffff",
                          borderRadius: 2,
                        }}
                      />
                    </div>
                    <div
                      style={{
                        display: "flex",
                        justifyContent: "space-between",
                        fontWeight: 400,
                        fontSize: 12,
                        lineHeight: 1.3,
                        color: "#ffffffd9",
                      }}
                    >
                      <b style={{ fontWeight: 600, textTransform: "uppercase" }}>Lull asks</b>
                      <span>goes away in 4 min</span>
                    </div>
                    <p style={{ margin: 0, fontWeight: 600, fontSize: 17, lineHeight: 1.3 }}>
                      Is Milo crying, or just stirring?
                    </p>
                    <div style={{ display: "flex", gap: 8, alignItems: "center", flexWrap: "wrap" }}>
                      <span
                        style={{
                          minHeight: 40,
                          padding: "0 12px",
                          display: "inline-flex",
                          alignItems: "center",
                          borderRadius: 9999,
                          background: "#ffffff",
                          color: "var(--lavender-solid)",
                          fontWeight: 500,
                          fontSize: 14,
                          lineHeight: 1,
                        }}
                      >
                        Crying
                      </span>
                      <span
                        style={{
                          minHeight: 40,
                          padding: "0 12px",
                          display: "inline-flex",
                          alignItems: "center",
                          borderRadius: 9999,
                          background: "#ffffff",
                          color: "var(--lavender-solid)",
                          fontWeight: 500,
                          fontSize: 14,
                          lineHeight: 1,
                        }}
                      >
                        Just stirring
                      </span>
                      <span
                        style={{
                          marginLeft: "auto",
                          fontWeight: 400,
                          fontSize: 13,
                          lineHeight: 1,
                          color: "#ffffffcc",
                        }}
                      >
                        Skip
                      </span>
                    </div>
                  </div>
                </div>
                <h3
                  style={{
                    margin: 0,
                    fontFamily: "var(--font-display)",
                    fontWeight: 600,
                    fontSize: 26,
                    lineHeight: 1.2,
                    color: "var(--night-text)",
                  }}
                >
                  It asks, briefly, when it isn&apos;t sure
                </h3>
                <p style={{ margin: 0, fontWeight: 400, fontSize: 16, lineHeight: 1.55 }}>
                  One question at a time, with one-tap answers, and it goes away on its own if you
                  are busy. Your answers make tomorrow&apos;s plan fit your baby better.
                </p>
              </article>
            </div>
          </div>
        </section>

        {/* FAMILIES */}
        <section
          id="families"
          className="lull-section"
          style={{ background: "var(--night-bg-top)" }}
        >
          <div
            className="lull-container"
            style={{ display: "flex", flexWrap: "wrap", gap: 64, alignItems: "center" }}
          >
            <div style={{ flex: "1 1 330px", display: "flex", justifyContent: "center", minWidth: 0 }}>
              <SubscriptionMockup />
            </div>

            <div
              style={{
                flex: "1 1 480px",
                display: "flex",
                flexDirection: "column",
                gap: 28,
                minWidth: 0,
              }}
            >
              <h2
                style={{
                  margin: 0,
                  fontFamily: "var(--font-display)",
                  fontWeight: 600,
                  fontSize: "clamp(34px, 4vw, 48px)",
                  lineHeight: 1.08,
                  color: "var(--night-text)",
                }}
              >
                One plan covers the whole family.
              </h2>
              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 18,
                  lineHeight: 1.55,
                  maxWidth: "34em",
                }}
              >
                Invite a partner, a grandparent or the nanny with a QR code. Everyone logs into the
                same day and sees the same plan, and nobody else pays. Your own entries carry no
                name; theirs carry just theirs.
              </p>

              <div className="lull-stats-grid">
                <div
                  style={{
                    padding: 20,
                    borderRadius: 16,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                  }}
                >
                  <p
                    style={{
                      margin: "0 0 4px",
                      fontFamily: "var(--font-display)",
                      fontWeight: 600,
                      fontSize: 40,
                      lineHeight: 1.1,
                      color: "var(--night-text)",
                    }}
                  >
                    6
                  </p>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.45,
                      color: "var(--night-dim)",
                    }}
                  >
                    caregivers on one subscription
                  </p>
                </div>

                <div
                  style={{
                    padding: 20,
                    borderRadius: 16,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                  }}
                >
                  <p
                    style={{
                      margin: "0 0 4px",
                      fontFamily: "var(--font-display)",
                      fontWeight: 600,
                      fontSize: 40,
                      lineHeight: 1.1,
                      color: "var(--night-text)",
                    }}
                  >
                    4
                  </p>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.45,
                      color: "var(--night-dim)",
                    }}
                  >
                    babies per family, twins included
                  </p>
                </div>

                <div
                  style={{
                    padding: 20,
                    borderRadius: 16,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                  }}
                >
                  <p
                    style={{
                      margin: "0 0 4px",
                      fontFamily: "var(--font-display)",
                      fontWeight: 600,
                      fontSize: 40,
                      lineHeight: 1.1,
                      color: "var(--night-text)",
                    }}
                  >
                    1
                  </p>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.45,
                      color: "var(--night-dim)",
                    }}
                  >
                    person pays, through Apple
                  </p>
                </div>
              </div>

              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 15,
                  lineHeight: 1.55,
                  color: "var(--night-dim)",
                  maxWidth: "38em",
                }}
              >
                If the person paying leaves the family, the rest keep AI planning for 7 more days
                and can pick up the plan themselves. Lull shares through its own invites, so Apple
                Family Sharing is not used.
              </p>
            </div>
          </div>
        </section>

        {/* PRICING */}
        <section id="pricing" className="lull-section" style={{ background: "var(--night-bg)" }}>
          <div className="lull-container" style={{ display: "flex", flexDirection: "column", gap: 40 }}>
            <PricingSection appStoreLive={appStoreLive} />

            <div style={{ display: "flex", flexWrap: "wrap", gap: 48, alignItems: "center" }}>
              <div
                style={{
                  flex: "1 1 330px",
                  display: "flex",
                  flexDirection: "column",
                  alignItems: "center",
                  gap: 16,
                  minWidth: 0,
                }}
              >
                <PlanPickerMockup />
                <p
                  style={{
                    margin: 0,
                    fontWeight: 400,
                    fontSize: 14,
                    lineHeight: 1.4,
                    color: "var(--night-dim)",
                    textAlign: "center",
                    maxWidth: 300,
                  }}
                >
                  The same choice in the app, right after your baby&apos;s profile.
                </p>
              </div>

              <div
                style={{
                  flex: "999 1 460px",
                  display: "flex",
                  flexDirection: "column",
                  gap: 16,
                  minWidth: 0,
                }}
              >
                <h3
                  style={{
                    margin: "0 0 8px",
                    fontFamily: "var(--font-display)",
                    fontWeight: 600,
                    fontSize: 32,
                    lineHeight: 1.15,
                    color: "var(--night-text)",
                  }}
                >
                  Calm about money, too.
                </h3>

                <div
                  style={{
                    padding: 24,
                    borderRadius: 20,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 8,
                  }}
                >
                  <h4
                    style={{
                      margin: 0,
                      fontWeight: 600,
                      fontSize: 17,
                      lineHeight: 1.3,
                      color: "var(--night-text)",
                    }}
                  >
                    Never locked out at 3 AM
                  </h4>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.5,
                      color: "var(--night-dim)",
                    }}
                  >
                    In an unusually heavy month, Lull moves to its faster planner until your
                    allowance refreshes. It never stops answering.
                  </p>
                </div>

                <div
                  style={{
                    padding: 24,
                    borderRadius: 20,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 8,
                  }}
                >
                  <h4
                    style={{
                      margin: 0,
                      fontWeight: 600,
                      fontSize: 17,
                      lineHeight: 1.3,
                      color: "var(--night-text)",
                    }}
                  >
                    If a payment fails
                  </h4>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.5,
                      color: "var(--night-dim)",
                    }}
                  >
                    Planning keeps running for 16 days while Apple retries, and only the person
                    paying sees a quiet note.
                  </p>
                </div>

                <div
                  style={{
                    padding: 24,
                    borderRadius: 20,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 8,
                  }}
                >
                  <h4
                    style={{
                      margin: 0,
                      fontWeight: 600,
                      fontSize: 17,
                      lineHeight: 1.3,
                      color: "var(--night-text)",
                    }}
                  >
                    If you stop paying
                  </h4>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.5,
                      color: "var(--night-dim)",
                    }}
                  >
                    AI planning pauses. Logging, history, edits and syncing with your family stay
                    free, and nothing is deleted.
                  </p>
                </div>
              </div>
            </div>

            <p
              style={{
                margin: 0,
                fontWeight: 400,
                fontSize: 14,
                lineHeight: 1.5,
                color: "var(--night-dim)",
              }}
            >
              Prices in US dollars. 7-day free trial for eligible new subscribers. Start, switch, or
              cancel plans anytime inside the iOS app. Subscriptions renew automatically until
              canceled in Apple Settings at least 24 hours before renewal. Upgrades take effect at
              once; downgrades at renewal. Restore Purchases is in Settings.
            </p>
          </div>
        </section>

        {/* TRUST + FAQ */}
        <section id="faq" className="lull-section" style={{ background: "var(--night-bg)" }}>
          <div className="lull-container" style={{ display: "flex", flexWrap: "wrap", gap: 56 }}>
            <div
              style={{
                flex: "1 1 340px",
                display: "flex",
                flexDirection: "column",
                gap: 24,
                minWidth: 0,
              }}
            >
              <h2
                style={{
                  margin: 0,
                  fontFamily: "var(--font-display)",
                  fontWeight: 600,
                  fontSize: "clamp(34px, 4vw, 48px)",
                  lineHeight: 1.08,
                  color: "var(--night-text)",
                }}
              >
                Plain answers.
              </h2>

              <div
                style={{
                  padding: 24,
                  borderRadius: 20,
                  background: "var(--night-card)",
                  border: "1px solid var(--night-line)",
                  display: "flex",
                  flexDirection: "column",
                  gap: 10,
                }}
              >
                <div
                  style={{
                    display: "flex",
                    gap: 10,
                    alignItems: "center",
                    color: "var(--sunset)",
                  }}
                >
                  <svg
                    aria-hidden="true"
                    viewBox="0 0 24 24"
                    width="20"
                    height="20"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="2"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                  >
                    <path d="M12 3l9 16H3z" />
                    <path d="M12 10v4M12 17h.01" />
                  </svg>
                  <span style={{ fontWeight: 600, fontSize: 15, lineHeight: 1 }}>
                    Not medical advice
                  </span>
                </div>
                <p style={{ margin: 0, fontWeight: 400, fontSize: 15, lineHeight: 1.5 }}>
                  Lull helps you keep track and plan around sleep and feeding. It is not a medical
                  device and does not give medical advice. If your baby seems unwell, call your
                  pediatrician or local emergency number.
                </p>
              </div>

              <div
                style={{
                  padding: 24,
                  borderRadius: 20,
                  background: "var(--night-card)",
                  border: "1px solid var(--night-line)",
                  display: "flex",
                  flexDirection: "column",
                  gap: 10,
                }}
              >
                <span
                  style={{
                    fontWeight: 600,
                    fontSize: 15,
                    lineHeight: 1,
                    color: "var(--accent)",
                  }}
                >
                  What Lull keeps
                </span>
                <p style={{ margin: 0, fontWeight: 400, fontSize: 15, lineHeight: 1.5 }}>
                  Your Sign in with Apple ID, purchase history, baby logs and chat, push token, and
                  (on BYOK) your encrypted OpenRouter key. Never sold, no ads, no cross-app tracking
                  — all listed in the App Store privacy label.
                </p>
              </div>
            </div>

            <div
              style={{
                flex: "999 1 560px",
                display: "flex",
                flexDirection: "column",
                minWidth: 0,
              }}
            >
              {faqItems.map((item) => (
                <div
                  key={item.q}
                  style={{
                    padding: "22px 0",
                    borderBottom: "1px solid var(--night-line)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 8,
                  }}
                >
                  <h3
                    style={{
                      margin: 0,
                      fontWeight: 600,
                      fontSize: 19,
                      lineHeight: 1.35,
                      color: "var(--night-text)",
                    }}
                  >
                    {item.q}
                  </h3>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 16,
                      lineHeight: 1.55,
                      color: "var(--night-dim)",
                      maxWidth: "44em",
                    }}
                  >
                    {item.a}
                  </p>
                </div>
              ))}
            </div>
          </div>
        </section>
      </main>

      {/* FOOTER */}
      <footer className="lull-footer">
        <div className="lull-container" style={{ display: "flex", flexDirection: "column", gap: 48 }}>
          <div
            style={{
              display: "flex",
              flexWrap: "wrap",
              gap: 24,
              alignItems: "center",
              justifyContent: "space-between",
            }}
          >
            <div style={{ display: "flex", alignItems: "center", gap: 16 }}>
              <img
                src="/lull-icon.png"
                alt="Lull app icon"
                width={64}
                height={64}
                style={{ width: 64, height: 64, borderRadius: 15 }}
              />
              <div>
                <p
                  style={{
                    margin: 0,
                    fontFamily: "var(--font-display)",
                    fontWeight: 600,
                    fontSize: 40,
                    lineHeight: 1,
                    color: "var(--night-text)",
                  }}
                >
                  Lull
                </p>
                <p
                  style={{
                    margin: "6px 0 0",
                    fontWeight: 400,
                    fontSize: 15,
                    lineHeight: 1.4,
                    color: "var(--night-dim)",
                  }}
                >
                  A calm baby log that keeps the plan.
                </p>
              </div>
            </div>

            <a
              className="lull-btn lull-btn-primary"
              href={footerCta.href}
              {...(footerCta.isExternal ? { rel: "noopener noreferrer" } : {})}
              style={{
                minHeight: 56,
                padding: "0 24px",
                borderRadius: 20,
                fontWeight: 600,
                fontSize: appStoreLive ? 17 : 15,
                lineHeight: 1,
              }}
            >
              {footerCta.label}
            </a>
          </div>

          <div
            style={{
              display: "flex",
              flexWrap: "wrap",
              gap: "8px 28px",
              fontWeight: 500,
              fontSize: 15,
              lineHeight: "44px",
              alignItems: "center",
            }}
          >
            <a href="/privacy">Privacy</a>
            <a href="/terms">Terms</a>
            <a href="/support">Support</a>
            <a href="https://github.com/panghy/lull" rel="noopener noreferrer">
              Source code
            </a>
            <a href="mailto:hello@lull.family">hello@lull.family</a>
            <span style={{ color: "var(--night-dim)", fontWeight: 400 }}>
              © 2026 Clement Pang (Lull)
            </span>
          </div>

          <p
            style={{
              margin: 0,
              fontWeight: 400,
              fontSize: 14,
              lineHeight: 1.5,
              color: "var(--night-dim)",
            }}
          >
            Lull is not medical advice.{" "}
            {appStoreLive
              ? "Available on the App Store for iPhone and iPad (iOS 26)."
              : "Coming soon on the App Store for iPhone and iPad (iOS 26)."}{" "}
            Screens show a sample night for a baby named Milo.
          </p>
        </div>
      </footer>
    </div>
  );
}
