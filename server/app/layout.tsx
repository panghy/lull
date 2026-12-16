import { Analytics } from "@vercel/analytics/next";
import type { Metadata, Viewport } from "next";
import type { ReactNode } from "react";

const DEFAULT_TITLE = "Lull — Calm AI baby sleep planner";
const DEFAULT_DESCRIPTION =
  "Lull is an iOS baby sleep planner and manual log for families. Live day ring, gentle nap and bedtime windows, caregiver sync, and Ask Lull chat.";

export const metadata: Metadata = {
  metadataBase: new URL("https://lull.family"),
  title: {
    default: DEFAULT_TITLE,
    template: "%s — Lull",
  },
  description: DEFAULT_DESCRIPTION,
  alternates: {
    canonical: "/",
  },
  itunes: {
    appId: "6844405353",
  },
  openGraph: {
    type: "website",
    locale: "en_US",
    url: "/",
    siteName: "Lull",
    title: DEFAULT_TITLE,
    description: DEFAULT_DESCRIPTION,
  },
  twitter: {
    card: "summary",
    title: DEFAULT_TITLE,
    description: DEFAULT_DESCRIPTION,
  },
};

export const viewport: Viewport = {
  themeColor: "#0a0b2c",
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
        <Analytics />
      </body>
    </html>
  );
}
