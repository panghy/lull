import { MockupTabBar } from "./HomeNightMockup";
import { PhoneFrame } from "./PhoneFrame";

export function SubscriptionMockup() {
  return (
    <PhoneFrame label="Lull Subscription settings screen showing one Lull Standard Annual plan covering 3 of 6 family caregivers: You, Sam, and Grandma Jo">
      <div
        style={{
          position: "relative",
          width: 390,
          height: 844,
          overflow: "hidden",
          boxSizing: "border-box",
          fontFamily: "var(--font-ui)",
          color: "#bdb6cc",
          background: "linear-gradient(180deg, #0a0a18 0%, #05060e 62%, #05060e 100%)",
          WebkitFontSmoothing: "antialiased",
        }}
      >
        <div
          style={{
            padding: "58px 16px 0",
            display: "flex",
            flexDirection: "column",
            gap: 14,
          }}
        >
          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: 4,
              height: 32,
              fontWeight: 500,
              fontSize: 16,
              lineHeight: 1,
              color: "#b5abf7",
            }}
          >
            <svg
              aria-hidden="true"
              width="18"
              height="18"
              viewBox="0 0 24 24"
              fill="none"
              stroke="currentColor"
              strokeWidth="2.4"
              strokeLinecap="round"
              strokeLinejoin="round"
            >
              <path d="M15 5l-7 7 7 7" />
            </svg>
            Settings
          </div>

          <p
            style={{
              margin: "0 0 2px 4px",
              fontFamily: "var(--font-display)",
              fontWeight: 600,
              fontSize: 32,
              lineHeight: 1.1,
            }}
          >
            Subscription
          </p>

          <div
            style={{
              padding: "18px 16px",
              borderRadius: 20,
              background: "#7a70b817",
              border: "1px solid #ffffff0f",
              display: "flex",
              gap: 14,
              alignItems: "center",
            }}
          >
            <img
              src="/lull-icon.png"
              alt=""
              width={52}
              height={52}
              style={{ width: 52, height: 52, borderRadius: 12 }}
            />
            <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
              <span
                style={{
                  fontFamily: "var(--font-display)",
                  fontWeight: 600,
                  fontSize: 22,
                  lineHeight: 1.1,
                }}
              >
                Lull Standard
              </span>
              <span style={{ fontWeight: 400, fontSize: 15, lineHeight: 1.3, color: "#77728f" }}>
                Annual · renews Mar 2, 2027
              </span>
              <span style={{ fontWeight: 500, fontSize: 14, lineHeight: 1.3, color: "#b5abf7" }}>
                Paid by you
              </span>
            </div>
          </div>

          <p
            style={{
              margin: "0 0 -4px 4px",
              fontWeight: 600,
              fontSize: 13,
              lineHeight: 1.3,
              letterSpacing: 0.8,
              textTransform: "uppercase",
              color: "#77728f",
            }}
          >
            Covers your family · 3 of 6
          </p>

          <div
            style={{
              padding: "4px 16px",
              borderRadius: 16,
              background: "#11111f",
              border: "1px solid #ffffff0f",
            }}
          >
            <div style={{ display: "flex", alignItems: "center", gap: 12, minHeight: 48 }}>
              <span
                style={{
                  width: 32,
                  height: 32,
                  borderRadius: 16,
                  background: "#b5abf7",
                  color: "#05060e",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                  fontWeight: 600,
                  fontSize: 14,
                  lineHeight: 1,
                }}
              >
                Y
              </span>
              <span style={{ fontWeight: 500, fontSize: 16, lineHeight: 1 }}>You</span>
              <span
                style={{
                  marginLeft: "auto",
                  fontWeight: 400,
                  fontSize: 14,
                  lineHeight: 1,
                  color: "#77728f",
                }}
              >
                Paying
              </span>
            </div>

            <div style={{ display: "flex", alignItems: "center", gap: 12, minHeight: 48 }}>
              <span
                style={{
                  width: 32,
                  height: 32,
                  borderRadius: 16,
                  background: "#93dcc4",
                  color: "#05060e",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                  fontWeight: 600,
                  fontSize: 14,
                  lineHeight: 1,
                }}
              >
                S
              </span>
              <span style={{ fontWeight: 500, fontSize: 16, lineHeight: 1 }}>Sam</span>
              <span
                style={{
                  marginLeft: "auto",
                  fontWeight: 400,
                  fontSize: 14,
                  lineHeight: 1,
                  color: "#77728f",
                }}
              >
                Covered
              </span>
            </div>

            <div style={{ display: "flex", alignItems: "center", gap: 12, minHeight: 48 }}>
              <span
                style={{
                  width: 32,
                  height: 32,
                  borderRadius: 16,
                  background: "#f2b48c",
                  color: "#05060e",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                  fontWeight: 600,
                  fontSize: 14,
                  lineHeight: 1,
                }}
              >
                J
              </span>
              <span style={{ fontWeight: 500, fontSize: 16, lineHeight: 1 }}>Grandma Jo</span>
              <span
                style={{
                  marginLeft: "auto",
                  fontWeight: 400,
                  fontSize: 14,
                  lineHeight: 1,
                  color: "#77728f",
                }}
              >
                Covered
              </span>
            </div>
          </div>

          <div
            style={{
              padding: "4px 16px",
              borderRadius: 16,
              background: "#11111f",
              border: "1px solid #ffffff0f",
            }}
          >
            <div
              style={{
                display: "flex",
                alignItems: "center",
                gap: 8,
                minHeight: 50,
                borderBottom: "1px solid #ffffff0f",
              }}
            >
              <span style={{ fontWeight: 500, fontSize: 16, lineHeight: 1.2, color: "#bdb6cc" }}>
                Change plan
              </span>
              <span
                style={{
                  marginLeft: "auto",
                  fontWeight: 400,
                  fontSize: 15,
                  lineHeight: 1,
                  color: "#77728f",
                }}
              >
                Pro, Your own key
              </span>
              <svg
                aria-hidden="true"
                width="14"
                height="14"
                viewBox="0 0 24 24"
                fill="none"
                stroke="#55516b"
                strokeWidth="2.4"
                strokeLinecap="round"
                strokeLinejoin="round"
              >
                <path d="M9 5l7 7-7 7" />
              </svg>
            </div>

            <div
              style={{
                display: "flex",
                alignItems: "center",
                gap: 8,
                minHeight: 50,
                borderBottom: "1px solid #ffffff0f",
              }}
            >
              <span style={{ fontWeight: 500, fontSize: 16, lineHeight: 1.2, color: "#bdb6cc" }}>
                Manage in Apple Settings
              </span>
              <svg
                aria-hidden="true"
                width="14"
                height="14"
                viewBox="0 0 24 24"
                fill="none"
                stroke="#55516b"
                strokeWidth="2.4"
                strokeLinecap="round"
                strokeLinejoin="round"
                style={{ marginLeft: "auto" }}
              >
                <path d="M9 5l7 7-7 7" />
              </svg>
            </div>

            <div style={{ display: "flex", alignItems: "center", gap: 8, minHeight: 50 }}>
              <span style={{ fontWeight: 500, fontSize: 16, lineHeight: 1.2, color: "#b5abf7" }}>
                Restore Purchases
              </span>
              <svg
                aria-hidden="true"
                width="14"
                height="14"
                viewBox="0 0 24 24"
                fill="none"
                stroke="#55516b"
                strokeWidth="2.4"
                strokeLinecap="round"
                strokeLinejoin="round"
                style={{ marginLeft: "auto" }}
              >
                <path d="M9 5l7 7-7 7" />
              </svg>
            </div>
          </div>

          <p style={{ margin: "0 4px", fontWeight: 400, fontSize: 13, lineHeight: 1.45, color: "#77728f" }}>
            Lull picks and upgrades the AI behind your plan. If you cancel, logging, history and
            family sync stay free. Lull is not medical advice.
          </p>
        </div>

        <MockupTabBar active="settings" />
      </div>
    </PhoneFrame>
  );
}
