"use client";

import { useState } from "react";

import { getAppStoreCta, isAppStoreLive } from "../appStore";
import { type BillingPeriod, getPricingCards } from "./pricing";

interface PricingSectionProps {
  appStoreLive?: boolean;
  initialPeriod?: BillingPeriod;
}

export function PricingSection({
  appStoreLive = isAppStoreLive(),
  initialPeriod = "monthly",
}: PricingSectionProps) {
  const [period, setPeriod] = useState<BillingPeriod>(initialPeriod);
  const annual = period === "annual";
  const cards = getPricingCards(period);

  return (
    <>
      <div
        style={{
          display: "flex",
          flexWrap: "wrap",
          gap: 24,
          alignItems: "flex-end",
          justifyContent: "space-between",
        }}
      >
        <div style={{ display: "flex", flexDirection: "column", gap: 12, maxWidth: 640 }}>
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
            Free to log. Pay only for planning.
          </h2>
          <p style={{ margin: 0, fontWeight: 400, fontSize: 18, lineHeight: 1.5, color: "var(--night-dim)" }}>
            One Apple subscription covers your whole family. Lull automatically upgrades the AI
            behind Standard and Pro.
          </p>
        </div>

        <div
          role="group"
          aria-label="Billing period"
          style={{
            display: "inline-flex",
            padding: 4,
            borderRadius: 9999,
            background: "var(--night-card)",
            border: "1px solid var(--night-line-strong)",
          }}
        >
          <button
            type="button"
            className="lull-toggle-btn"
            onClick={() => setPeriod("monthly")}
            aria-pressed={!annual}
            style={{
              background: !annual ? "var(--accent-muted)" : "transparent",
              color: !annual ? "var(--on-accent-muted)" : "var(--night-text)",
            }}
          >
            Monthly
          </button>
          <button
            type="button"
            className="lull-toggle-btn"
            onClick={() => setPeriod("annual")}
            aria-pressed={annual}
            style={{
              background: annual ? "var(--accent-muted)" : "transparent",
              color: annual ? "var(--on-accent-muted)" : "var(--night-text)",
            }}
          >
            Annual · save up to 23%
          </button>
        </div>
      </div>

      <div className="lull-pricing-grid">
        {cards.map((card) => {
          const cta = getAppStoreCta(card.ctaLabel, appStoreLive, "#pricing");
          return (
            <article
              key={card.id}
              className={`lull-pricing-card lull-pricing-card-${card.id}`}
              style={{
                position: "relative",
                display: "flex",
                flexDirection: "column",
                gap: 14,
                padding: 24,
                borderRadius: 24,
                background: card.recommended ? "var(--night-card-hi)" : "var(--night-card)",
                border: card.recommended
                  ? "1.5px solid var(--accent)"
                  : "1px solid var(--night-line)",
              }}
            >
              <div
                style={{
                  display: "flex",
                  justifyContent: "space-between",
                  alignItems: "center",
                  gap: 8,
                  minHeight: 28,
                  flexWrap: "wrap",
                }}
              >
                <h3
                  style={{
                    margin: 0,
                    fontFamily: "var(--font-display)",
                    fontWeight: 600,
                    fontSize: 24,
                    lineHeight: 1.2,
                    color: "var(--night-text)",
                  }}
                >
                  {card.name}
                  {card.tag ? (
                    <span
                      style={{
                        marginLeft: 6,
                        fontFamily: "var(--font-ui)",
                        fontWeight: 500,
                        fontSize: 13,
                        color: "var(--night-dim)",
                      }}
                    >
                      {card.tag}
                    </span>
                  ) : null}
                </h3>
                {card.recommended ? (
                  <span
                    style={{
                      padding: "5px 10px",
                      borderRadius: 9999,
                      background: "var(--accent)",
                      color: "var(--on-accent)",
                      fontWeight: 600,
                      fontSize: 12,
                      lineHeight: 1,
                    }}
                  >
                    Recommended
                  </span>
                ) : null}
              </div>

              <p
                style={{
                  margin: 0,
                  fontWeight: 400,
                  fontSize: 15,
                  lineHeight: 1.4,
                  color: "var(--night-dim)",
                  minHeight: 24,
                }}
              >
                {card.blurb}
              </p>

              <div style={{ display: "flex", alignItems: "baseline", gap: 6, flexWrap: "wrap" }}>
                <span
                  style={{
                    fontFamily: "var(--font-display)",
                    fontWeight: 600,
                    fontSize: 40,
                    lineHeight: 1,
                    color: "var(--night-text)",
                    fontVariantNumeric: "tabular-nums",
                  }}
                >
                  {card.price}
                </span>
                <span
                  style={{
                    fontWeight: 500,
                    fontSize: 15,
                    lineHeight: 1,
                    color: "var(--night-dim)",
                  }}
                >
                  {card.per}
                </span>
              </div>

              <p
                style={{
                  margin: 0,
                  fontWeight: 500,
                  fontSize: 14,
                  lineHeight: 1.45,
                  color: card.hasTrial ? "var(--sand)" : "var(--night-dim)",
                  minHeight: 42,
                }}
              >
                {card.note}
              </p>

              <ul
                style={{
                  margin: 0,
                  padding: 0,
                  listStyle: "none",
                  display: "flex",
                  flexDirection: "column",
                  gap: 8,
                  fontWeight: 400,
                  fontSize: 15,
                  lineHeight: 1.4,
                  flex: 1,
                }}
              >
                {card.items.map((item) => (
                  <li key={item} style={{ display: "flex", gap: 8 }}>
                    <span aria-hidden="true" style={{ color: "var(--accent)" }}>
                      ✓
                    </span>
                    <span>{item}</span>
                  </li>
                ))}
              </ul>

              <a
                className={
                  card.recommended
                    ? "lull-btn lull-btn-primary"
                    : "lull-btn lull-btn-surface-hi"
                }
                href={cta.href}
                {...(cta.isExternal ? { rel: "noopener noreferrer" } : {})}
                style={{
                  minHeight: 56,
                  padding: "0 16px",
                  borderRadius: 20,
                  fontWeight: 600,
                  fontSize: appStoreLive ? 17 : 15,
                  lineHeight: 1.2,
                  textAlign: "center",
                }}
              >
                {cta.label}
              </a>
            </article>
          );
        })}
      </div>
    </>
  );
}
