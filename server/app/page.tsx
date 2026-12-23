import type { Metadata } from "next";

import { getPost } from "@/lib/blog/posts";

import { APP_STORE_URL, getAppStoreCta, isAppStoreLive } from "./_components/appStore";
import { PricingSection } from "./_components/landing/PricingSection";
import { PhoneFrame } from "./_components/landing/mockups/PhoneFrame";

const SITE_URL = "https://lull.family";
const ORGANIZATION_ID = `${SITE_URL}/#organization`;
const LANDING_TITLE = "Lull — Calm baby sleep tracker & nap planner for iPhone";
const LANDING_DESCRIPTION =
  "Lull is an iPhone, iPad & Apple Watch baby sleep planner and manual log. Live day ring, gentle nap and bedtime windows, caregiver sync, and Ask Lull chat.";
const JSON_LD_DESCRIPTION =
  "Log sleep, feeds and diapers in seconds and get a gentle plan for naps and bedtime that the whole family can share.";

const COMPARISON_POST_SLUGS = [
  "best-free-baby-sleep-trackers-for-i-phone-which-include-nap-advice",
  "best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter",
] as const;

const COMPARISON_POSTS = COMPARISON_POST_SLUGS.map((slug) => {
  const post = getPost(slug);
  if (!post) {
    throw new Error(`Missing comparison blog post: ${slug}`);
  }
  return post;
});

function buildHomepageJsonLd(appStoreLive: boolean) {
  return {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "Organization",
        "@id": ORGANIZATION_ID,
        name: "Lull",
        url: SITE_URL,
        logo: `${SITE_URL}/lull-icon.png`,
        ...(appStoreLive ? { sameAs: [APP_STORE_URL] } : {}),
      },
      {
        "@type": "SoftwareApplication",
        name: "Lull: Baby Sleep & Nap Tracker",
        operatingSystem: "iOS, iPadOS, watchOS",
        applicationCategory: "LifestyleApplication",
        url: appStoreLive ? APP_STORE_URL : SITE_URL,
        ...(appStoreLive ? { downloadUrl: APP_STORE_URL } : {}),
        description: JSON_LD_DESCRIPTION,
        offers: {
          "@type": "Offer",
          price: "0",
          priceCurrency: "USD",
        },
        publisher: {
          "@id": ORGANIZATION_ID,
        },
      },
    ],
  };
}

function serializeJsonLd(data: unknown): string {
  return JSON.stringify(data).replace(/</g, "\\u003c");
}

export const metadata: Metadata = {
  title: {
    absolute: LANDING_TITLE,
  },
  description: LANDING_DESCRIPTION,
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

type FaqItem = {
  id?: string;
  q: string;
  a: string;
};

const FAQ_ITEMS: readonly FaqItem[] = [
  {
    q: "Which AI does Lull use?",
    a: "On Standard and Pro, Lull chooses and upgrades the models automatically. On Your own key, you pick.",
  },
  {
    q: "Does every caregiver need to pay?",
    a: "No. One subscription covers up to 6 caregivers in your family.",
  },
  {
    q: "What happens if I cancel?",
    a: "Nothing is deleted. Manual logging, history, and family sync stay free forever.",
  },
  {
    q: "Can I use Apple Family Sharing?",
    a: "No. Lull shares through its own QR invites so one plan stays with one family.",
  },
  {
    q: "I already have an OpenRouter key. Do I need Standard?",
    a: "No. Your own key (BYOK) is $1.99/mo for the app and sync; AI usage bills to your key.",
  },
  {
    id: "watch-setup",
    q: "How do I get Lull on Apple Watch?",
    a: "Lull for Apple Watch comes with the iPhone app and needs watchOS 26 or later. If Automatic App Install is on, it appears on your watch by itself. Otherwise open the Watch app on your iPhone, go to Available Apps and tap Install. With your iPhone nearby, the watch signs in on its own. Then add a Lull complication to your watch face.",
  },
  {
    q: "Does Lull detect sleep automatically on Apple Watch?",
    a: "No. You log sleep yourself with a press and hold on Asleep or Woke up. Apple Watch is not a baby sleep sensor or a medical monitor.",
  },
  {
    q: "Is there an Android version?",
    a: "Not yet. Lull runs on iPhone and iPad (iOS/iPadOS 26), with an Apple Watch companion (watchOS 26 or later, paired with an iPhone).",
  },
  {
    q: "Does Lull follow a specific sleep-training method?",
    a: "No. Lull never pushes cry-it-out or rigid schedules — it adapts to whatever works for your baby.",
  },
];

const WATCH_FEATURES = [
  {
    title: "Glance, then get back to your day.",
    body: "Watch face complications show awake or asleep time at a glance.",
  },
  {
    title: "A little room to undo.",
    body: "Every log from your wrist can be undone for 10 seconds.",
  },
  {
    title: "One shared family log.",
    body: "Logs sync through your paired iPhone, and queue offline until it's back in reach.",
  },
] as const;

export default function HomePage() {
  const appStoreLive = isAppStoreLive();
  const navCta = getAppStoreCta("Get Lull", appStoreLive, "#pricing");
  const heroCta = getAppStoreCta("Download free", appStoreLive, "#pricing");
  const watchCta = getAppStoreCta("Get Lull on the App Store", appStoreLive, "#pricing");
  const footerCta = getAppStoreCta("Download free", appStoreLive, "#pricing");

  const jsonLdHtml = serializeJsonLd(buildHomepageJsonLd(appStoreLive));

  return (
    <div className="lull-page">
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: jsonLdHtml }}
      />

      {/* NAV */}
      <header style={{ background: "var(--night-bg-top)" }}>
        <nav className="lull-nav" aria-label="Primary">
          <a className="lull-nav-brand" href="#top">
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

          <div className="lull-nav-links">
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
            className="lull-btn lull-btn-muted lull-nav-cta"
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
      </header>

      <main>
        {/* HERO */}
        <section
          id="top"
          style={{
            position: "relative",
            background:
              "linear-gradient(180deg, var(--night-bg-top) 0%, var(--night-bg) 62%, var(--night-bg) 100%)",
            overflow: "hidden",
          }}
        >
          <div className="stars" aria-hidden="true" />

          <div className="lull-hero">
            <div className="lull-hero-copy">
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
                  ? "iPhone, iPad & Apple Watch · iOS/iPadOS 26 · watchOS 26 or later"
                  : "Coming soon · iPhone, iPad & Apple Watch"}
              </p>
              <h1
                style={{
                  margin: 0,
                  fontFamily: "var(--font-display)",
                  fontWeight: 600,
                  fontSize: "clamp(40px, 5.2vw, 64px)",
                  lineHeight: 1.05,
                  color: "var(--night-text)",
                  letterSpacing: "-0.5px",
                  maxWidth: "13ch",
                }}
              >
                Restful nights, calmer days.
              </h1>
              <p
                style={{
                  margin: 0,
                  maxWidth: "28em",
                  fontWeight: 400,
                  fontSize: 19,
                  lineHeight: 1.5,
                  color: "var(--night-dim)",
                }}
              >
                Log naps, feeds, and stirs in seconds. Lull quietly adapts the rest of the day.
              </p>
              <div style={{ display: "flex", flexWrap: "wrap", gap: 12, alignItems: "center" }}>
                <a
                  className="lull-btn lull-btn-primary"
                  href={heroCta.href}
                  {...(heroCta.isExternal ? { rel: "noopener noreferrer" } : {})}
                  style={{
                    gap: 10,
                    minHeight: 60,
                    padding: "0 28px",
                    borderRadius: 20,
                    fontWeight: 600,
                    fontSize: appStoreLive ? 18 : 17,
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
              </div>
              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 15,
                  lineHeight: 1.45,
                  color: "var(--night-dim)",
                }}
              >
                Free manual logging forever · Up to 6 caregivers
              </p>
            </div>

            <div className="lull-hero-phones" aria-hidden="true">
              <PhoneFrame
                src="/screenshots/chat.webp"
                alt="Ask Lull chat screen logging a 120 ml bottle in plain words with one-tap Undo and an updated nap and bedtime plan"
                className="lull-phone-back"
                loading="lazy"
              />
              <PhoneFrame
                src="/screenshots/home.webp"
                alt="Lull live day ring showing 5 minutes until the next nap, ideal put-down window, and one-tap Asleep and Feeding buttons"
                style={{ zIndex: 1 }}
                priority
              />
            </div>
          </div>
        </section>

        {/* HOW IT WORKS */}
        <section
          id="how"
          className="lull-section"
          style={{ background: "var(--night-bg)", borderTop: "1px solid var(--night-line)" }}
        >
          <div className="lull-container" style={{ display: "flex", flexDirection: "column", gap: 56 }}>
            <div style={{ display: "flex", flexDirection: "column", gap: 12, maxWidth: 680 }}>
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
                Built for 3 AM, one-handed.
              </h2>
              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 18,
                  lineHeight: 1.5,
                  color: "var(--night-dim)",
                }}
              >
                The screen shifts color for sleep, keeps Lock Screen Live Activities at a glance,
                and gives every tap a 10-second Undo.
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
                  className="lull-how-visual"
                  style={{ gap: 10 }}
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
                <p
                  style={{
                    margin: 0,
                    fontWeight: 400,
                    fontSize: 16,
                    lineHeight: 1.5,
                    color: "var(--night-dim)",
                  }}
                >
                  Type or dictate a line. Lull logs feeds, sleeps, diapers, and stirs with one-tap
                  Undo.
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
                  className="lull-how-visual"
                  style={{ gap: 12 }}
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
                <p
                  style={{
                    margin: 0,
                    fontWeight: 400,
                    fontSize: 16,
                    lineHeight: 1.5,
                    color: "var(--night-dim)",
                  }}
                >
                  Naps, feeds, and bedtime adapt to today — and every card says why.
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
                  className="lull-how-visual"
                  style={{ gap: 12 }}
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
                  It asks, briefly, when unsure
                </h3>
                <p
                  style={{
                    margin: 0,
                    fontWeight: 400,
                    fontSize: 16,
                    lineHeight: 1.5,
                    color: "var(--night-dim)",
                  }}
                >
                  One-tap questions that vanish if you&apos;re busy, making tomorrow&apos;s plan
                  fit better.
                </p>
              </article>
            </div>
          </div>
        </section>

        {/* APPLE WATCH */}
        <section
          id="apple-watch"
          className="lull-section"
          style={{ background: "var(--night-bg)", borderTop: "1px solid var(--night-line)" }}
        >
          <div className="lull-container lull-watch-layout">
            <div
              style={{
                flex: "1 1 480px",
                display: "flex",
                flexDirection: "column",
                gap: 24,
                minWidth: 0,
              }}
            >
              <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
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
                  Baby logging, right from your wrist.
                </h2>
                <p
                  style={{
                    margin: 0,
                    fontWeight: 400,
                    fontSize: 18,
                    lineHeight: 1.5,
                    color: "var(--night-dim)",
                    maxWidth: "36em",
                  }}
                >
                  Check how long your baby has been awake or asleep. Press and hold Asleep or Woke
                  up to log sleep, or record bottles, breastfeeding and diaper changes on Apple
                  Watch.
                </p>
              </div>

              <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
                {WATCH_FEATURES.map((feature) => (
                  <div
                    key={feature.title}
                    style={{
                      padding: "18px 20px",
                      borderRadius: 18,
                      background: "var(--night-card)",
                      border: "1px solid var(--night-line)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 4,
                    }}
                  >
                    <h3
                      style={{
                        margin: 0,
                        fontWeight: 600,
                        fontSize: 17,
                        lineHeight: 1.3,
                        color: "var(--night-text)",
                      }}
                    >
                      {feature.title}
                    </h3>
                    <p
                      style={{
                        margin: 0,
                        fontWeight: 400,
                        fontSize: 15,
                        lineHeight: 1.45,
                        color: "var(--night-dim)",
                      }}
                    >
                      {feature.body}
                    </p>
                  </div>
                ))}
              </div>

              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 15,
                  lineHeight: 1.5,
                  color: "var(--night-dim)",
                  maxWidth: "38em",
                }}
              >
                Manual logging, history and sync for up to 6 caregivers stay free. Adaptive AI
                planning and Ask Lull chat require a paid plan.
              </p>

              <div
                style={{
                  display: "flex",
                  flexWrap: "wrap",
                  gap: "12px 20px",
                  alignItems: "center",
                }}
              >
                <a
                  className="lull-btn lull-btn-primary"
                  href={watchCta.href}
                  {...(watchCta.isExternal ? { rel: "noopener noreferrer" } : {})}
                  style={{
                    minHeight: 56,
                    padding: "0 24px",
                    borderRadius: 20,
                    fontWeight: 600,
                    fontSize: appStoreLive ? 17 : 15,
                    lineHeight: 1.2,
                  }}
                >
                  {watchCta.label}
                </a>
                <a className="lull-watch-link" href="#watch-setup">
                  Already have Lull? Set up Apple Watch
                </a>
              </div>

              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 14,
                  lineHeight: 1.5,
                  color: "var(--night-dim)",
                  maxWidth: "40em",
                }}
              >
                Included with Lull 1.1. Requires a paired iPhone and Apple Watch running watchOS 26
                or later; the iPhone app requires iOS 26.
              </p>
            </div>

            <div className="lull-watch-visual" aria-hidden="true">
              <div className="lull-watch-case">
                <div className="lull-watch-screen">
                  <div
                    style={{
                      width: "100%",
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "space-between",
                      fontSize: 12,
                      fontWeight: 600,
                      color: "var(--night-dim)",
                      fontVariantNumeric: "tabular-nums",
                    }}
                  >
                    <span style={{ color: "var(--accent)" }}>Lull</span>
                    <span>2:40</span>
                  </div>

                  <div
                    style={{
                      position: "relative",
                      width: 144,
                      height: 144,
                      maxWidth: "100%",
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "center",
                    }}
                  >
                    <svg
                      viewBox="0 0 144 144"
                      width="144"
                      height="144"
                      style={{ position: "absolute", inset: 0, width: "100%", height: "100%" }}
                    >
                      <circle
                        cx="72"
                        cy="72"
                        r="56"
                        fill="none"
                        stroke="rgba(255, 255, 255, 0.08)"
                        strokeWidth="12"
                      />
                      <circle
                        cx="72"
                        cy="72"
                        r="56"
                        fill="none"
                        stroke="var(--ring-night)"
                        strokeWidth="12"
                        strokeLinecap="round"
                        strokeDasharray="132 220"
                        transform="rotate(-90 72 72)"
                      />
                      <circle
                        cx="72"
                        cy="72"
                        r="56"
                        fill="none"
                        stroke="var(--accent)"
                        strokeWidth="12"
                        strokeLinecap="round"
                        strokeDasharray="68 284"
                        transform="rotate(42 72 72)"
                      />
                      <circle cx="112" cy="34" r="4.5" fill="var(--ring-feed)" />
                      <circle cx="30" cy="108" r="4" fill="var(--ring-diaper)" />
                    </svg>
                    <div
                      style={{
                        display: "flex",
                        flexDirection: "column",
                        alignItems: "center",
                        gap: 2,
                      }}
                    >
                      <span
                        style={{
                          fontSize: 11,
                          fontWeight: 600,
                          letterSpacing: 0.8,
                          textTransform: "uppercase",
                          color: "var(--night-dim)",
                        }}
                      >
                        Asleep
                      </span>
                      <span
                        style={{
                          fontFamily: "var(--font-display)",
                          fontWeight: 600,
                          fontSize: 22,
                          lineHeight: 1.1,
                          color: "var(--night-text)",
                          fontVariantNumeric: "tabular-nums",
                        }}
                      >
                        1h 42m
                      </span>
                    </div>
                  </div>

                  <div
                    style={{
                      width: "100%",
                      display: "flex",
                      gap: 8,
                      justifyContent: "center",
                    }}
                  >
                    <span
                      style={{
                        flex: 1,
                        textAlign: "center",
                        padding: "8px 10px",
                        borderRadius: 9999,
                        background: "var(--lavender-solid)",
                        color: "#ffffff",
                        fontWeight: 600,
                        fontSize: 12,
                        lineHeight: 1,
                      }}
                    >
                      Woke up
                    </span>
                    <span
                      style={{
                        padding: "8px 12px",
                        borderRadius: 9999,
                        background: "var(--night-card-hi)",
                        border: "1px solid var(--night-line-strong)",
                        color: "var(--night-text)",
                        fontWeight: 500,
                        fontSize: 12,
                        lineHeight: 1,
                      }}
                    >
                      Log
                    </span>
                  </div>
                </div>
              </div>

              <div className="lull-watch-complications">
                <div
                  style={{
                    display: "inline-flex",
                    alignItems: "center",
                    gap: 8,
                    padding: "8px 12px",
                    borderRadius: 9999,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    fontSize: 13,
                    color: "var(--night-text)",
                    fontVariantNumeric: "tabular-nums",
                  }}
                >
                  <span
                    style={{
                      width: 10,
                      height: 10,
                      borderRadius: 9999,
                      background: "var(--accent)",
                      display: "inline-block",
                    }}
                  />
                  <span>Awake · 1h 18m</span>
                </div>
                <div
                  style={{
                    display: "inline-flex",
                    alignItems: "center",
                    gap: 8,
                    padding: "8px 12px",
                    borderRadius: 9999,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    fontSize: 13,
                    color: "var(--night-dim)",
                  }}
                >
                  <span style={{ color: "var(--sun)" }}>✓</span>
                  <span>Logged</span>
                  <span style={{ fontWeight: 600, color: "var(--accent)" }}>Undo</span>
                </div>
              </div>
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
            <div
              aria-hidden="true"
              style={{ flex: "1 1 330px", display: "flex", justifyContent: "center", minWidth: 0 }}
            >
              <PhoneFrame
                src="/screenshots/subscription.webp"
                alt="Lull Settings screen showing one Lull Standard subscription covering up to 6 family caregivers, manual logging free forever, and Live Activities"
                loading="lazy"
              />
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
                  lineHeight: 1.5,
                  color: "var(--night-dim)",
                  maxWidth: "32em",
                }}
              >
                Invite partners, grandparents, or a nanny by QR code — everyone sees the same live
                day and nobody else pays.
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
                      lineHeight: 1.4,
                      color: "var(--night-dim)",
                    }}
                  >
                    caregivers total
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
                      lineHeight: 1.4,
                      color: "var(--night-dim)",
                    }}
                  >
                    babies per family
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
                      lineHeight: 1.4,
                      color: "var(--night-dim)",
                    }}
                  >
                    person pays
                  </p>
                </div>
              </div>

              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 14,
                  lineHeight: 1.5,
                  color: "var(--night-dim)",
                  maxWidth: "38em",
                }}
              >
                7-day transition grace if the payer leaves · Shares by QR invite (Apple Family
                Sharing not used).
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
                <div aria-hidden="true" style={{ maxWidth: "100%" }}>
                  <PhoneFrame
                    src="/screenshots/plans.webp"
                    alt="In-app Lull plan picker comparing Standard, Pro, bring your own OpenRouter key (BYOK), and free manual logging"
                    loading="lazy"
                  />
                </div>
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
                  Same choice in the app.
                </p>
              </div>

              <div
                style={{
                  flex: "999 1 460px",
                  display: "flex",
                  flexDirection: "column",
                  gap: 14,
                  minWidth: 0,
                }}
              >
                <h3
                  style={{
                    margin: "0 0 6px",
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
                    padding: 20,
                    borderRadius: 20,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 6,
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
                      lineHeight: 1.45,
                      color: "var(--night-dim)",
                    }}
                  >
                    Heavy months step down to our faster planner until your allowance refreshes.
                  </p>
                </div>

                <div
                  style={{
                    padding: 20,
                    borderRadius: 20,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 6,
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
                      lineHeight: 1.45,
                      color: "var(--night-dim)",
                    }}
                  >
                    Planning runs for 16 days while Apple retries, with a quiet payer-only note.
                  </p>
                </div>

                <div
                  style={{
                    padding: 20,
                    borderRadius: 20,
                    background: "var(--night-card)",
                    border: "1px solid var(--night-line)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 6,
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
                    If you cancel
                  </h4>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.45,
                      color: "var(--night-dim)",
                    }}
                  >
                    AI pauses; manual logging, history, and family sync stay free forever.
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
              USD. 7-day free trial for eligible new subscribers. Auto-renews until canceled in
              Apple Settings 24 hours before renewal · Restore Purchases in Settings.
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
                  Lull is a sleep and feeding planner, not medical advice. Call your pediatrician
                  if your baby seems unwell.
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
                  Apple ID, purchases, baby logs/chat, push token, and (on BYOK) your encrypted
                  OpenRouter key. Never sold, no ads, no tracking.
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
              {FAQ_ITEMS.map((item) => (
                <details
                  key={item.q}
                  {...(item.id ? { id: item.id } : {})}
                  className="lull-faq-item"
                >
                  <summary className="lull-faq-summary">{item.q}</summary>
                  <p className="lull-faq-answer">{item.a}</p>
                </details>
              ))}
            </div>
          </div>
        </section>

        {/* COMPARING BABY TRACKERS */}
        <section
          id="comparing"
          className="lull-section lull-section-compact"
          style={{ background: "var(--night-bg)", borderTop: "1px solid var(--night-line)" }}
        >
          <div className="lull-container" style={{ display: "flex", flexDirection: "column", gap: 24 }}>
            <h2
              style={{
                margin: 0,
                fontFamily: "var(--font-display)",
                fontWeight: 600,
                fontSize: "clamp(26px, 3vw, 34px)",
                lineHeight: 1.15,
                color: "var(--night-text)",
              }}
            >
              Comparing baby trackers?
            </h2>

            <div className="lull-compare-grid">
              {COMPARISON_POSTS.map((post) => (
                <a key={post.slug} className="lull-compare-card" href={`/blog/${post.slug}`}>
                  <h3
                    className="lull-compare-title"
                    style={{
                      margin: 0,
                      fontFamily: "var(--font-display)",
                      fontWeight: 600,
                      fontSize: 21,
                      lineHeight: 1.3,
                      color: "var(--accent)",
                    }}
                  >
                    {post.title}
                  </h3>
                  <p
                    style={{
                      margin: 0,
                      fontWeight: 400,
                      fontSize: 15,
                      lineHeight: 1.5,
                      color: "var(--night-dim)",
                    }}
                  >
                    {post.description}
                  </p>
                </a>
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
                  Calm baby sleep &amp; feeding log.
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
              gap: "4px 28px",
              fontWeight: 500,
              fontSize: 15,
              alignItems: "center",
            }}
          >
            <a className="lull-footer-link" href="/privacy">
              Privacy
            </a>
            <a className="lull-footer-link" href="/terms">
              Terms
            </a>
            <a className="lull-footer-link" href="/support">
              Support
            </a>
            <a className="lull-footer-link" href="/blog">
              Blog
            </a>
            <a
              className="lull-footer-link"
              href="https://github.com/panghy/lull"
              rel="noopener noreferrer"
            >
              Source code
            </a>
            <a className="lull-footer-link" href="mailto:hello@lull.family">
              hello@lull.family
            </a>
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
            Lull is not medical advice ·{" "}
            {appStoreLive
              ? "iPhone, iPad & Apple Watch (iOS 26, watchOS 26)"
              : "Coming soon for iPhone, iPad & Apple Watch (iOS 26, watchOS 26)"}
            .
          </p>
        </div>
      </footer>
    </div>
  );
}
