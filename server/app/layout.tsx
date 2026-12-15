import type { Metadata } from "next";
import type { ReactNode } from "react";

export const metadata: Metadata = {
  metadataBase: new URL("https://lull.family"),
  title: {
    default: "Lull — Calm AI baby sleep planner",
    template: "%s — Lull",
  },
  description:
    "Lull is an iOS baby sleep planner and manual log for families. Live day ring, gentle nap and bedtime windows, caregiver sync, and Ask Lull chat.",
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body
        style={{
          margin: 0,
          backgroundColor: "#0a0b2c",
          color: "#f0f0fc",
          fontFamily:
            '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif',
          lineHeight: 1.6,
          WebkitFontSmoothing: "antialiased",
        }}
      >
        {children}
      </body>
    </html>
  );
}
