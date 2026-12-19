import type { CSSProperties, ReactNode } from "react";

import { getAppStoreCta } from "./appStore";

const shellStyle: CSSProperties = {
  minHeight: "100vh",
  background: "linear-gradient(180deg, #0a0a18 0%, #05060e 52%, #05060e 100%)",
  color: "#bdb6cc",
  fontFamily: "var(--font-ui)",
};

const containerStyle: CSSProperties = {
  maxWidth: 780,
  margin: "0 auto",
  padding: "24px 20px 64px",
};

const headerStyle: CSSProperties = {
  display: "flex",
  alignItems: "center",
  justifyContent: "space-between",
  gap: 16,
  paddingBottom: 20,
  borderBottom: "1px solid #ffffff0f",
  flexWrap: "wrap",
};

const brandStyle: CSSProperties = {
  display: "inline-flex",
  alignItems: "center",
  minHeight: 44,
  gap: 12,
  color: "#bdb6cc",
  textDecoration: "none",
  fontFamily: 'var(--font-fraunces), "New York", Georgia, serif',
  fontSize: 24,
  fontWeight: 600,
  letterSpacing: "-0.02em",
};

const navStyle: CSSProperties = {
  display: "flex",
  alignItems: "center",
  gap: "4px 18px",
  flexWrap: "wrap",
  fontSize: 15,
  fontWeight: 500,
};

const linkStyle: CSSProperties = {
  display: "inline-flex",
  alignItems: "center",
  minHeight: 44,
  color: "#b5abf7",
  textDecoration: "none",
};

const pillCtaStyle: CSSProperties = {
  display: "inline-flex",
  alignItems: "center",
  minHeight: 44,
  padding: "0 16px",
  borderRadius: 9999,
  background: "#7a70b8",
  color: "#05060e",
  fontSize: 14,
  fontWeight: 600,
  textDecoration: "none",
};

const footerStyle: CSSProperties = {
  marginTop: 56,
  paddingTop: 24,
  borderTop: "1px solid #ffffff0f",
  color: "#8a85a6",
  fontSize: 13,
  display: "flex",
  flexDirection: "column",
  gap: 12,
};

export const cardStyle: CSSProperties = {
  background: "#11111f",
  border: "1px solid #ffffff0f",
  borderRadius: 20,
  padding: 20,
};

export const headingStyle: CSSProperties = {
  fontFamily: 'var(--font-fraunces), "New York", Georgia, serif',
  fontSize: 36,
  lineHeight: 1.15,
  fontWeight: 600,
  letterSpacing: "-0.02em",
  margin: "32px 0 12px",
  color: "#bdb6cc",
};

export const sectionTitleStyle: CSSProperties = {
  fontFamily: 'var(--font-fraunces), "New York", Georgia, serif',
  fontSize: 22,
  lineHeight: 1.3,
  fontWeight: 600,
  margin: "32px 0 10px",
  color: "#bdb6cc",
};

export const mutedStyle: CSSProperties = {
  color: "#8a85a6",
};

export const accentLinkStyle: CSSProperties = {
  color: "#b5abf7",
  textDecoration: "underline",
  textUnderlineOffset: 3,
};

export function SiteShell({ children }: { children: ReactNode }) {
  const navCta = getAppStoreCta("Get Lull", undefined, "/#pricing");

  return (
    <div style={shellStyle}>
      <div style={containerStyle}>
        <header style={headerStyle}>
          <a href="/" style={brandStyle}>
            <img
              src="/lull-icon.png"
              alt=""
              width={40}
              height={40}
              style={{ width: 40, height: 40, borderRadius: 10 }}
            />
            <span>Lull</span>
          </a>
          <nav aria-label="Primary" style={navStyle}>
            <a href="/privacy" style={linkStyle}>
              Privacy
            </a>
            <a href="/terms" style={linkStyle}>
              Terms
            </a>
            <a href="/support" style={linkStyle}>
              Support
            </a>
            <a
              className="lull-btn lull-btn-muted"
              href={navCta.href}
              style={pillCtaStyle}
              {...(navCta.isExternal ? { rel: "noopener noreferrer" } : {})}
            >
              {navCta.label}
            </a>
          </nav>
        </header>

        <main>{children}</main>

        <footer style={footerStyle}>
          <p style={{ margin: 0 }}>
            Lull is a sleep planning and tracking tool, not medical advice. Always consult your
            pediatrician for medical concerns.
          </p>
          <div style={{ display: "flex", gap: "10px 18px", flexWrap: "wrap", alignItems: "center" }}>
            <span>© 2026 Clement Pang (Lull)</span>
            <a href="/privacy" style={linkStyle}>
              Privacy Policy
            </a>
            <a href="/terms" style={linkStyle}>
              Terms of Use
            </a>
            <a href="/support" style={linkStyle}>
              Support
            </a>
            <a href="/blog" style={linkStyle}>
              Blog
            </a>
            <a
              href="https://github.com/panghy/lull"
              style={linkStyle}
              rel="noopener noreferrer"
            >
              Source code
            </a>
            <a href="mailto:hello@lull.family" style={linkStyle}>
              hello@lull.family
            </a>
          </div>
        </footer>
      </div>
    </div>
  );
}
