import { MockupTabBar } from "./HomeNightMockup";
import { PhoneFrame } from "./PhoneFrame";

interface AskLullMockupProps {
  className?: string;
}

export function AskLullMockup({ className }: AskLullMockupProps) {
  return (
    <PhoneFrame
      className={className}
      label="Ask Lull chat screen showing plain-language logging of a bottle at 11:45 PM, automatic event receipts with Undo, a calm plan note, and a one-tap follow-up question"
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
            position: "relative",
            padding: "58px 20px 0",
            display: "flex",
            flexDirection: "column",
            gap: 10,
          }}
        >
          <div
            style={{
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              height: 40,
              marginBottom: 4,
            }}
          >
            <span
              style={{
                fontFamily: "var(--font-display)",
                fontWeight: 600,
                fontSize: 26,
                lineHeight: 1,
              }}
            >
              Ask Lull
            </span>
            <span style={{ fontWeight: 400, fontSize: 13, lineHeight: 1, color: "#77728f" }}>
              Milo
            </span>
          </div>

          <div
            style={{
              textAlign: "center",
              fontWeight: 400,
              fontSize: 12,
              lineHeight: 1.3,
              color: "#77728f",
            }}
          >
            Yesterday, 11:47 PM
          </div>

          <div
            style={{
              alignSelf: "flex-end",
              maxWidth: "80%",
              padding: "11px 14px",
              borderRadius: "20px 20px 6px 20px",
              background: "#7a70b8",
              color: "#05060e",
              fontWeight: 500,
              fontSize: 15.5,
              lineHeight: "21px",
            }}
          >
            Bottle at 11:45, 90 ml. Back down by 11:55
          </div>

          <div
            style={{
              textAlign: "center",
              fontWeight: 400,
              fontSize: 12,
              lineHeight: 1.3,
              color: "#77728f",
            }}
          >
            Logged a bottle and a sleep
          </div>

          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: 8,
              padding: "10px 14px",
              borderRadius: 16,
              background: "#11111f",
              border: "1px solid #ffffff0f",
              fontWeight: 400,
              fontSize: 14,
              lineHeight: 1.3,
            }}
          >
            <span style={{ color: "#fcd466" }}>✓</span>
            <span>Bottle 90 ml · 11:45 PM</span>
            <span style={{ marginLeft: "auto", fontWeight: 600, color: "#7a70b8" }}>Undo</span>
          </div>

          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: 8,
              padding: "10px 14px",
              borderRadius: 16,
              background: "#11111f",
              border: "1px solid #ffffff0f",
              fontWeight: 400,
              fontSize: 14,
              lineHeight: 1.3,
            }}
          >
            <span style={{ color: "#fcd466" }}>✓</span>
            <span>Asleep from 11:55 PM</span>
            <span style={{ marginLeft: "auto", fontWeight: 600, color: "#7a70b8" }}>Undo</span>
          </div>

          <div
            style={{
              alignSelf: "flex-start",
              maxWidth: "80%",
              padding: "11px 14px",
              borderRadius: "20px 20px 20px 6px",
              background: "#11111f",
              border: "1px solid #ffffff0f",
              fontWeight: 400,
              fontSize: 15.5,
              lineHeight: "21px",
            }}
          >
            Got it. That was a full feed, so if Milo stirs before 4, give it a few minutes before
            going in. The morning stays around 6:30.
          </div>

          <div
            style={{
              textAlign: "center",
              fontWeight: 400,
              fontSize: 12,
              lineHeight: 1.3,
              color: "#77728f",
            }}
          >
            2:16 AM
          </div>

          <div
            style={{
              alignSelf: "flex-end",
              maxWidth: "80%",
              padding: "11px 14px",
              borderRadius: "20px 20px 6px 20px",
              background: "#7a70b8",
              color: "#05060e",
              fontWeight: 500,
              fontSize: 15.5,
              lineHeight: "21px",
            }}
          >
            Fussing a bit, eyes open
          </div>

          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: 8,
              padding: "10px 14px",
              borderRadius: 16,
              background: "#11111f",
              border: "1px solid #ffffff0f",
              fontWeight: 400,
              fontSize: 14,
              lineHeight: 1.3,
            }}
          >
            <span style={{ color: "#e6d1a8" }}>●</span>
            <span>Stir · 2:15 AM · Fussing, Eyes open</span>
            <span style={{ marginLeft: "auto", fontWeight: 600, color: "#7a70b8" }}>Undo</span>
          </div>

          <div
            style={{
              alignSelf: "flex-start",
              maxWidth: "80%",
              padding: "12px 14px",
              borderRadius: "20px 20px 20px 6px",
              background: "#6e61cc",
              color: "#ffffff",
              fontWeight: 400,
              fontSize: 15.5,
              lineHeight: "21px",
            }}
          >
            Is Milo crying, or just stirring?
          </div>

          <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
            <span
              style={{
                display: "inline-flex",
                alignItems: "center",
                minHeight: 40,
                padding: "0 14px",
                borderRadius: 9999,
                background: "#11111f",
                border: "1px solid #ffffff0f",
                fontWeight: 500,
                fontSize: 15,
                lineHeight: 1,
              }}
            >
              Just stirring
            </span>
            <span
              style={{
                display: "inline-flex",
                alignItems: "center",
                minHeight: 40,
                padding: "0 14px",
                borderRadius: 9999,
                background: "#11111f",
                border: "1px solid #ffffff0f",
                fontWeight: 500,
                fontSize: 15,
                lineHeight: 1,
              }}
            >
              Crying
            </span>
          </div>
        </div>

        <div
          style={{
            position: "absolute",
            left: 16,
            right: 16,
            bottom: 98,
            display: "flex",
            alignItems: "center",
            gap: 8,
            padding: "6px 6px 6px 18px",
            minHeight: 52,
            boxSizing: "border-box",
            borderRadius: 9999,
            background: "#ffffff1a",
            border: "1px solid #ffffff29",
          }}
        >
          <span style={{ flex: 1, fontWeight: 400, fontSize: 16, lineHeight: 1, color: "#77728f" }}>
            Tell Lull what happened
          </span>
          <span
            style={{
              width: 40,
              height: 40,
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
              width="20"
              height="20"
              viewBox="0 0 24 24"
              fill="none"
              stroke="currentColor"
              strokeWidth="2.4"
              strokeLinecap="round"
              strokeLinejoin="round"
            >
              <path d="M12 19V5M6 11l6-6 6 6" />
            </svg>
          </span>
        </div>

        <MockupTabBar active="chat" />
      </div>
    </PhoneFrame>
  );
}
