import { Analytics } from "@vercel/analytics/next";
import { SpeedInsights } from "@vercel/speed-insights/next";
import type { Metadata, Viewport } from "next";
import { Fraunces, Inter } from "next/font/google";
import type { ReactNode } from "react";

import { APP_STORE_APP_ID, isAppStoreLive } from "./_components/appStore";
import "./globals.css";

const fraunces = Fraunces({
  subsets: ["latin"],
  weight: ["600"],
  variable: "--font-fraunces",
  display: "swap",
});

const inter = Inter({
  subsets: ["latin"],
  weight: ["400", "500", "600", "700", "800"],
  variable: "--font-inter",
  display: "swap",
});

const DEFAULT_TITLE = "Lull — Calm AI baby sleep planner";
const DEFAULT_DESCRIPTION =
  "Lull is an iOS baby sleep planner and manual log for families. Live day ring, gentle nap and bedtime windows, caregiver sync, and Ask Lull chat.";

export function buildRootMetadata(appStoreLive: boolean = isAppStoreLive()): Metadata {
  return {
    metadataBase: new URL("https://lull.family"),
    title: {
      default: DEFAULT_TITLE,
      template: "%s — Lull",
    },
    description: DEFAULT_DESCRIPTION,
    alternates: {
      canonical: "/",
    },
    ...(appStoreLive
      ? {
          itunes: {
            appId: APP_STORE_APP_ID,
          },
        }
      : {}),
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
}

export function generateMetadata(): Metadata {
  return buildRootMetadata();
}

export const viewport: Viewport = {
  themeColor: "#05060e",
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en" className={`${fraunces.variable} ${inter.variable}`}>
      <body
        style={{
          margin: 0,
          backgroundColor: "#05060e",
          color: "#bdb6cc",
          fontFamily: "var(--font-ui)",
          lineHeight: 1.55,
          WebkitFontSmoothing: "antialiased",
        }}
      >
        {children}
        <Analytics />
        <SpeedInsights />
      </body>
    </html>
  );
}
