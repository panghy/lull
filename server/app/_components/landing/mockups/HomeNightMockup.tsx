import { PhoneFrame } from "./PhoneFrame";

interface HomeNightMockupProps {
  className?: string;
}

function MockupTabBar({ active }: { active: "home" | "chat" | "settings" }) {
  return (
    <div
      style={{
        position: "absolute",
        left: 0,
        right: 0,
        bottom: 26,
        display: "flex",
        gap: 12,
        alignItems: "center",
        justifyContent: "center",
      }}
    >
      <div
        style={{
          display: "flex",
          height: 56,
          padding: "0 6px",
          borderRadius: 9999,
          alignItems: "center",
          background: "#ffffff1a",
          border: "1px solid #ffffff29",
        }}
      >
        <span
          style={{
            width: 56,
            display: "flex",
            justifyContent: "center",
            color: active === "home" ? "#7a70b8" : "#77728f",
          }}
        >
          <svg
            aria-hidden="true"
            width="24"
            height="24"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth="2"
            strokeLinecap="round"
            strokeLinejoin="round"
          >
            <path d="M3 11l9-7 9 7v9a1 1 0 0 1-1 1h-5v-6h-6v6H4a1 1 0 0 1-1-1z" />
          </svg>
        </span>
        <span
          style={{
            width: 56,
            display: "flex",
            justifyContent: "center",
            color: active === "chat" ? "#7a70b8" : "#77728f",
          }}
        >
          <svg
            aria-hidden="true"
            width="24"
            height="24"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth="2"
            strokeLinecap="round"
            strokeLinejoin="round"
          >
            <path d="M4 5h16v11H9l-5 4z" />
          </svg>
        </span>
      </div>
      <div
        style={{
          width: 56,
          height: 56,
          borderRadius: 9999,
          background: "#7a70b8",
          color: "#05060e",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
        }}
      >
        <svg
          aria-hidden="true"
          width="26"
          height="26"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          strokeWidth="2.6"
          strokeLinecap="round"
        >
          <path d="M12 5v14M5 12h14" />
        </svg>
      </div>
      <div
        style={{
          display: "flex",
          height: 56,
          padding: "0 6px",
          borderRadius: 9999,
          alignItems: "center",
          background: "#ffffff1a",
          border: "1px solid #ffffff29",
        }}
      >
        <span
          style={{
            width: 56,
            display: "flex",
            justifyContent: "center",
            color: "#77728f",
          }}
        >
          <svg
            aria-hidden="true"
            width="24"
            height="24"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth="2"
            strokeLinecap="round"
            strokeLinejoin="round"
          >
            <path d="M3 12a9 9 0 1 0 3-6.7L3 8" />
            <path d="M3 3v5h5" />
            <path d="M12 7v5l3 2" />
          </svg>
        </span>
        <span
          style={{
            width: 56,
            display: "flex",
            justifyContent: "center",
            color: active === "settings" ? "#7a70b8" : "#77728f",
          }}
        >
          <svg
            aria-hidden="true"
            width="24"
            height="24"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth="2"
            strokeLinecap="round"
          >
            <circle cx="12" cy="12" r="3" />
            <path d="M12 2v3M12 19v3M2 12h3M19 12h3M4.9 4.9l2.1 2.1M17 17l2.1 2.1M4.9 19.1L7 17M17 7l2.1-2.1" />
          </svg>
        </span>
      </div>
    </div>
  );
}

export { MockupTabBar };

export function HomeNightMockup({ className }: HomeNightMockupProps) {
  return (
    <PhoneFrame
      className={className}
      style={{ zIndex: 1 }}
      label="Lull night home screen for Milo showing an overnight sleep ring from 7:05 PM to about 6:30 AM, asleep for 2 hours 45 minutes since 11:55 PM, morning wake window 6:00 to 7:00 AM, and Feeding and Awake buttons"
    >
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
            position: "absolute",
            inset: "0 0 38% 0",
            opacity: 0.35,
            backgroundImage:
              "radial-gradient(1.2px 1.2px at 12% 18%, #fff9 99%, transparent), radial-gradient(1px 1px at 44% 9%, #fff8 99%, transparent), radial-gradient(1.3px 1.3px at 83% 11%, #fff9 99%, transparent), radial-gradient(1px 1px at 88% 48%, #fff7 99%, transparent), radial-gradient(1.1px 1.1px at 6% 52%, #fff8 99%, transparent)",
          }}
        />

        <div
          style={{
            position: "relative",
            padding: "58px 20px 0",
            display: "flex",
            flexDirection: "column",
            gap: 6,
          }}
        >
          <div
            style={{
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              height: 40,
            }}
          >
            <div style={{ display: "flex", alignItems: "baseline", gap: 10 }}>
              <span
                style={{
                  fontFamily: "var(--font-display)",
                  fontWeight: 600,
                  fontSize: 26,
                  lineHeight: 1,
                }}
              >
                Milo
              </span>
              <span style={{ fontWeight: 400, fontSize: 14, lineHeight: 1, color: "#77728f" }}>
                Tonight · Tue Dec 15
              </span>
            </div>
            <span style={{ display: "flex", gap: 5 }}>
              <i style={{ width: 6, height: 6, borderRadius: 3, background: "#55516b" }} />
              <i style={{ width: 6, height: 6, borderRadius: 3, background: "#bdb6cc" }} />
            </span>
          </div>

          <div style={{ position: "relative", width: 350, height: 330 }}>
            <svg
              width="350"
              height="330"
              viewBox="0 0 350 330"
              style={{ position: "absolute", inset: 0 }}
            >
              <path
                d="M93.6 291.3A142 142 0 1 1 256.4 291.3"
                fill="none"
                stroke="#7a70b81a"
                strokeWidth="27"
                strokeLinecap="round"
              />
              <path
                d="M93.6 291.3A142 142 0 1 1 279.9 79.3"
                fill="none"
                stroke="#b5abf710"
                strokeWidth="27"
                strokeLinecap="round"
              />
              <path
                d="M81.8 282.1A142 142 0 0 1 97.0 56.4"
                fill="none"
                stroke="#4f4790"
                strokeWidth="19.4"
                strokeLinecap="round"
              />
              <path
                d="M130.4 40.2A142 142 0 0 1 273.1 72.4"
                fill="none"
                stroke="#7f74c4"
                strokeWidth="22"
                strokeLinecap="round"
                opacity=".25"
              />
              <path
                d="M130.4 40.2A142 142 0 0 1 273.1 72.4"
                fill="none"
                stroke="#7f74c480"
                strokeWidth="19.4"
                strokeLinecap="round"
              />
              <circle cx="111.7" cy="47.9" r="12.6" fill="#05060e" stroke="#5e9484" strokeWidth="1.6" />
              <path
                d="M109.7 42.4h4M110.2 44.4h3v9h-3z"
                fill="none"
                stroke="#5e9484"
                strokeWidth="1.5"
                strokeLinejoin="round"
                strokeLinecap="round"
              />
              <circle cx="260.5" cy="61.7" r="12.6" fill="#05060e" stroke="#e6d1a8" strokeWidth="1.6" />
              <path
                d="M254.5 61.7q1.5-4 3 0t3 0 3 0"
                fill="none"
                stroke="#e6d1a8"
                strokeWidth="1.6"
                strokeLinecap="round"
              />
              <circle
                cx="316.6"
                cy="185.4"
                r="12.6"
                fill="none"
                stroke="#5e9484"
                strokeWidth="1.4"
                strokeDasharray="3 3"
                opacity=".7"
              />
              <path
                d="M314.6 179.9h4M315.1 181.9h3v9h-3z"
                fill="none"
                stroke="#5e9484"
                strokeWidth="1.4"
                strokeLinejoin="round"
                opacity=".7"
              />
              <circle cx="93.6" cy="291.3" r="14.6" fill="#191930" stroke="#ffffff1a" />
              <path
                d="M96.6 285.8a6 6 0 1 0 3 8.6a4.6 4.6 0 0 1 -3 -8.6z"
                fill="#b5abf7"
              />
              <circle cx="256.4" cy="291.3" r="14.6" fill="#191930" stroke="#ffffff1a" />
              <circle cx="256.4" cy="291.3" r="3.6" fill="#fcd466" />
              <path
                d="M256.4 283.3v2M256.4 297.3v2M248.4 291.3h2M262.4 291.3h2M250.7 285.6l1.4 1.4M260.7 295.6l1.4 1.4M250.7 297l1.4-1.4M260.7 287l1.4-1.4"
                stroke="#fcd466"
                strokeWidth="1.5"
                strokeLinecap="round"
              />
              <text
                x="101"
                y="22"
                fontFamily="var(--font-ui)"
                fontSize="11"
                fill="#77728f"
                textAnchor="middle"
              >
                11:45
              </text>
              <text
                x="292"
                y="44"
                fontFamily="var(--font-ui)"
                fontSize="11"
                fill="#77728f"
                textAnchor="middle"
              >
                2:15
              </text>
              <text
                x="349"
                y="161"
                fontFamily="var(--font-ui)"
                fontSize="11"
                fill="#55516b"
                textAnchor="end"
              >
                ~4:30
              </text>
              <text
                x="93.6"
                y="324"
                fontFamily="var(--font-ui)"
                fontSize="13"
                fontWeight="600"
                fill="#bdb6cc"
                textAnchor="middle"
              >
                7:05 PM
              </text>
              <text
                x="256.4"
                y="324"
                fontFamily="var(--font-ui)"
                fontSize="13"
                fontWeight="600"
                fill="#bdb6cc"
                textAnchor="middle"
              >
                ~6:30 AM
              </text>
            </svg>
            <div
              style={{
                position: "absolute",
                left: 66,
                top: 110,
                width: 218,
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                gap: 4,
                textAlign: "center",
              }}
            >
              <span style={{ fontWeight: 500, fontSize: 16, lineHeight: 1.2, color: "#77728f" }}>
                Asleep for
              </span>
              <span
                style={{
                  fontWeight: 800,
                  fontSize: 56,
                  lineHeight: 1,
                  letterSpacing: -1,
                  fontVariantNumeric: "tabular-nums",
                  color: "#bdb6cc",
                }}
              >
                2h 45<span style={{ fontSize: 24, fontWeight: 700 }}>m</span>
              </span>
              <span
                style={{
                  marginTop: 8,
                  padding: "7px 12px",
                  borderRadius: 9999,
                  background: "#11111f",
                  border: "1px solid #ffffff0f",
                  fontWeight: 500,
                  fontSize: 13,
                  lineHeight: 1,
                  color: "#bdb6cc",
                }}
              >
                since 11:55 PM
              </span>
            </div>
          </div>

          <div style={{ display: "flex", flexDirection: "column", gap: 6, marginTop: 4 }}>
            <div style={{ display: "flex", justifyContent: "flex-end", fontWeight: 600, fontSize: 15, lineHeight: 1 }}>
              opens in 3h 20m
            </div>
            <div style={{ position: "relative", height: 20 }}>
              <div
                style={{
                  position: "absolute",
                  left: 0,
                  right: 0,
                  top: 5,
                  height: 10,
                  opacity: 0.85,
                  background: "linear-gradient(90deg, #4f4790, #7a70b8, #a8946f)",
                }}
              />
              <i style={{ position: "absolute", left: 0, top: 2, width: 1.5, height: 16, background: "#bdb6cc80" }} />
              <i style={{ position: "absolute", left: "50%", top: 2, width: 1.5, height: 16, background: "#bdb6cc80" }} />
              <i style={{ position: "absolute", right: 0, top: 2, width: 1.5, height: 16, background: "#bdb6cc80" }} />
              <i
                style={{
                  position: "absolute",
                  left: 0,
                  top: 0,
                  width: 14,
                  height: 14,
                  borderRadius: 10,
                  background: "#ffffff",
                  border: "3px solid #05060e",
                }}
              />
            </div>
            <div style={{ display: "flex", justifyContent: "space-between" }}>
              <div>
                <div style={{ fontWeight: 400, fontSize: 12, lineHeight: 1.2, color: "#77728f" }}>
                  Earliest
                </div>
                <div style={{ fontWeight: 600, fontSize: 16, lineHeight: 1.2 }}>
                  6:00 <small style={{ fontSize: 10 }}>AM</small>
                </div>
              </div>
              <div style={{ textAlign: "center" }}>
                <div style={{ fontWeight: 400, fontSize: 12, lineHeight: 1.2, color: "#77728f" }}>
                  Ideal wake
                </div>
                <div style={{ fontWeight: 600, fontSize: 16, lineHeight: 1.2 }}>
                  6:30 <small style={{ fontSize: 10 }}>AM</small>
                </div>
              </div>
              <div style={{ textAlign: "right" }}>
                <div style={{ fontWeight: 400, fontSize: 12, lineHeight: 1.2, color: "#77728f" }}>
                  Latest
                </div>
                <div style={{ fontWeight: 600, fontSize: 16, lineHeight: 1.2 }}>
                  7:00 <small style={{ fontSize: 10 }}>AM</small>
                </div>
              </div>
            </div>
          </div>

          <div
            style={{
              marginTop: 10,
              padding: "14px 16px",
              borderRadius: 20,
              background: "#7a70b817",
              border: "1px solid #ffffff0f",
              display: "flex",
              flexDirection: "column",
              gap: 10,
            }}
          >
            <p style={{ margin: 0, fontWeight: 600, fontSize: 17, lineHeight: 1.3 }}>
              Before 5:30 AM it&apos;s still night.
            </p>
            <div style={{ height: 0.5, background: "#ffffff0f" }} />
            <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
              <svg
                aria-hidden="true"
                width="14"
                height="14"
                viewBox="0 0 24 24"
                fill="none"
                stroke="#e6d1a8"
                strokeWidth="2.4"
                strokeLinecap="round"
              >
                <path d="M3 12h2M7 8v8M11 5v14M15 9v6M19 11v2" />
              </svg>
              <span style={{ fontWeight: 400, fontSize: 14, lineHeight: 1.2, color: "#77728f" }}>
                Stirred at 2:15 AM
              </span>
              <span
                style={{
                  marginLeft: "auto",
                  display: "inline-flex",
                  alignItems: "center",
                  minHeight: 34,
                  padding: "0 12px",
                  borderRadius: 9999,
                  background: "#ffffff1a",
                  border: "1px solid #ffffff29",
                  fontWeight: 600,
                  fontSize: 14,
                  lineHeight: 1,
                }}
              >
                Back asleep
              </span>
            </div>
          </div>

          <div style={{ display: "flex", gap: 12, marginTop: 12 }}>
            <div
              style={{
                flex: 1,
                minHeight: 56,
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
                borderRadius: 22,
                background: "#ffffff1a",
                border: "1px solid #ffffff29",
                fontWeight: 600,
                fontSize: 19,
                lineHeight: 1,
              }}
            >
              Feeding
            </div>
            <div
              style={{
                flex: 1,
                minHeight: 56,
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
                borderRadius: 22,
                background: "#fcd466",
                color: "#0e1030",
                fontWeight: 600,
                fontSize: 19,
                lineHeight: 1,
              }}
            >
              Awake
            </div>
          </div>
        </div>

        <MockupTabBar active="home" />
      </div>
    </PhoneFrame>
  );
}
