import { PhoneFrame } from "./PhoneFrame";

export function PlanPickerMockup() {
  return (
    <PhoneFrame label="In-app Lull plan picker screen comparing Annual Standard ($119.99 per year with 7-day free trial), Pro ($239.99 per year), Your own key ($1.99 per month), and free logging only">
      <div
        style={{
          position: "relative",
          width: 390,
          height: 844,
          overflow: "hidden",
          boxSizing: "border-box",
          padding: "62px 24px 0",
          fontFamily: "var(--font-ui)",
          color: "#bdb6cc",
          background: "linear-gradient(180deg, #0a0a18 0%, #05060e 62%, #05060e 100%)",
          WebkitFontSmoothing: "antialiased",
          display: "flex",
          flexDirection: "column",
          gap: 14,
        }}
      >
        <div style={{ display: "flex", gap: 6, justifyContent: "center" }}>
          <i style={{ width: 6, height: 6, borderRadius: 3, background: "#bdb6cc" }} />
          <i style={{ width: 6, height: 6, borderRadius: 3, background: "#bdb6cc" }} />
          <i style={{ width: 18, height: 6, borderRadius: 3, background: "#bdb6cc" }} />
          <i style={{ width: 6, height: 6, borderRadius: 3, background: "#55516b" }} />
          <i style={{ width: 6, height: 6, borderRadius: 3, background: "#55516b" }} />
          <i style={{ width: 6, height: 6, borderRadius: 3, background: "#55516b" }} />
          <i style={{ width: 6, height: 6, borderRadius: 3, background: "#55516b" }} />
        </div>

        <div style={{ display: "flex", flexDirection: "column", gap: 6, marginTop: 8 }}>
          <p
            style={{
              margin: 0,
              fontFamily: "var(--font-display)",
              fontWeight: 600,
              fontSize: 28,
              lineHeight: 1.15,
            }}
          >
            How should Lull plan for Milo?
          </p>
          <p style={{ margin: 0, fontWeight: 400, fontSize: 15, lineHeight: 1.4, color: "#77728f" }}>
            One plan covers everyone you invite, up to 6 caregivers.
          </p>
        </div>

        <div
          style={{
            display: "flex",
            padding: 4,
            borderRadius: 9999,
            background: "#11111f",
            border: "1px solid #ffffff1a",
          }}
        >
          <span
            style={{
              flex: 1,
              minHeight: 38,
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              borderRadius: 9999,
              fontWeight: 600,
              fontSize: 14,
              lineHeight: 1,
              color: "#77728f",
            }}
          >
            Monthly
          </span>
          <span
            style={{
              flex: 1,
              minHeight: 38,
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              borderRadius: 9999,
              background: "#7a70b8",
              color: "#05060e",
              fontWeight: 600,
              fontSize: 14,
              lineHeight: 1,
            }}
          >
            Annual
          </span>
        </div>

        <div
          style={{
            padding: 16,
            borderRadius: 20,
            background: "#191930",
            border: "1.5px solid #b5abf7",
            display: "flex",
            flexDirection: "column",
            gap: 6,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
            <span
              style={{
                width: 22,
                height: 22,
                borderRadius: 11,
                background: "#b5abf7",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
              }}
            >
              <svg
                aria-hidden="true"
                width="12"
                height="12"
                viewBox="0 0 24 24"
                fill="none"
                stroke="#0e1030"
                strokeWidth="3.5"
                strokeLinecap="round"
                strokeLinejoin="round"
              >
                <path d="M5 12l5 5 9-10" />
              </svg>
            </span>
            <span
              style={{
                fontFamily: "var(--font-display)",
                fontWeight: 600,
                fontSize: 22,
                lineHeight: 1,
              }}
            >
              Standard
            </span>
            <span style={{ marginLeft: "auto", textAlign: "right" }}>
              <span
                style={{
                  display: "block",
                  fontWeight: 600,
                  fontSize: 17,
                  lineHeight: 1.2,
                  fontVariantNumeric: "tabular-nums",
                }}
              >
                $119.99/yr
              </span>
              <span
                style={{
                  display: "block",
                  fontWeight: 400,
                  fontSize: 12,
                  lineHeight: 1.3,
                  color: "#77728f",
                }}
              >
                $10.00/mo · save 23%
              </span>
            </span>
          </div>
          <p
            style={{
              margin: "0 0 0 32px",
              fontWeight: 400,
              fontSize: 15,
              lineHeight: 1.4,
              color: "#77728f",
            }}
          >
            <span
              style={{
                display: "inline-block",
                margin: "2px 0 6px",
                padding: "4px 8px",
                borderRadius: 9999,
                background: "#b5abf7",
                color: "#0e1030",
                fontWeight: 600,
                fontSize: 11,
                lineHeight: 1,
              }}
            >
              Recommended
            </span>
            <br />
            Fast, reliable everyday planning and chat. 7 days free.
          </p>
        </div>

        <div
          style={{
            padding: 16,
            borderRadius: 20,
            background: "#11111f",
            border: "1px solid #ffffff0f",
            display: "flex",
            flexDirection: "column",
            gap: 6,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
            <span
              style={{
                width: 22,
                height: 22,
                borderRadius: 11,
                border: "1.5px solid #55516b",
                boxSizing: "border-box",
              }}
            />
            <span
              style={{
                fontFamily: "var(--font-display)",
                fontWeight: 600,
                fontSize: 22,
                lineHeight: 1,
              }}
            >
              Pro
            </span>
            <span style={{ marginLeft: "auto", textAlign: "right" }}>
              <span
                style={{
                  display: "block",
                  fontWeight: 600,
                  fontSize: 17,
                  lineHeight: 1.2,
                  fontVariantNumeric: "tabular-nums",
                }}
              >
                $239.99/yr
              </span>
              <span
                style={{
                  display: "block",
                  fontWeight: 400,
                  fontSize: 12,
                  lineHeight: 1.3,
                  color: "#77728f",
                }}
              >
                $20.00/mo · save 20%
              </span>
            </span>
          </div>
          <p
            style={{
              margin: "0 0 0 32px",
              fontWeight: 400,
              fontSize: 15,
              lineHeight: 1.4,
              color: "#77728f",
            }}
          >
            Deeper reasoning for tough nights, transitions and chat.
          </p>
        </div>

        <div
          style={{
            marginTop: "auto",
            display: "flex",
            flexDirection: "column",
            gap: 6,
            paddingBottom: 34,
          }}
        >
          <div
            style={{
              minHeight: 64,
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              borderRadius: 20,
              background: "#b5abf7",
              color: "#0e1030",
              fontWeight: 600,
              fontSize: 19,
              lineHeight: 1.2,
            }}
          >
            Start 7-day free trial
          </div>
          <p
            style={{
              margin: "4px 0 2px",
              textAlign: "center",
              fontWeight: 400,
              fontSize: 12,
              lineHeight: 1.4,
              color: "#77728f",
            }}
          >
            Then $119.99 a year. Cancel anytime in Apple Settings, at least 24 hours before renewal.
          </p>
          <div
            style={{
              display: "flex",
              justifyContent: "center",
              minHeight: 40,
              alignItems: "center",
              fontWeight: 600,
              fontSize: 15,
              lineHeight: 1,
              color: "#b5abf7",
            }}
          >
            Use your own key · $1.99/mo
          </div>
          <div
            style={{
              display: "flex",
              justifyContent: "center",
              minHeight: 40,
              alignItems: "center",
              fontWeight: 600,
              fontSize: 15,
              lineHeight: 1,
              color: "#b5abf7",
            }}
          >
            Continue free, logging only
          </div>
          <p
            style={{
              margin: "2px 0 0",
              textAlign: "center",
              fontWeight: 400,
              fontSize: 12,
              lineHeight: 1.4,
              color: "#77728f",
            }}
          >
            Restore Purchases · Terms · Privacy · Lull is not medical advice.
          </p>
        </div>
      </div>
    </PhoneFrame>
  );
}
