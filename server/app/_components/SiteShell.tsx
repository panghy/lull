import type { CSSProperties, ReactNode } from "react";

const shellStyle: CSSProperties = {
  minHeight: "100vh",
  background: "linear-gradient(180deg, #1b1d52 0%, #0a0b2c 42%, #080922 100%)",
  color: "#f0f0fc",
};

const containerStyle: CSSProperties = {
  maxWidth: 760,
  margin: "0 auto",
  padding: "28px 20px 64px",
};

const headerStyle: CSSProperties = {
  display: "flex",
  alignItems: "center",
  justifyContent: "space-between",
  gap: 16,
  paddingBottom: 24,
  borderBottom: "1px solid rgba(255, 255, 255, 0.1)",
  flexWrap: "wrap",
};

const brandStyle: CSSProperties = {
  color: "#f0f0fc",
  textDecoration: "none",
  fontSize: 22,
  fontWeight: 600,
  letterSpacing: "-0.02em",
};

const navStyle: CSSProperties = {
  display: "flex",
  gap: 18,
  flexWrap: "wrap",
  fontSize: 14,
};

const linkStyle: CSSProperties = {
  color: "#b5abf7",
  textDecoration: "none",
};

const footerStyle: CSSProperties = {
  marginTop: 56,
  paddingTop: 24,
  borderTop: "1px solid rgba(255, 255, 255, 0.1)",
  color: "#a8abd6",
  fontSize: 13,
  display: "flex",
  flexDirection: "column",
  gap: 10,
};

export const cardStyle: CSSProperties = {
  background: "rgba(29, 31, 85, 0.65)",
  border: "1px solid rgba(255, 255, 255, 0.1)",
  borderRadius: 16,
  padding: 20,
};

export const headingStyle: CSSProperties = {
  fontSize: 34,
  lineHeight: 1.2,
  fontWeight: 600,
  letterSpacing: "-0.02em",
  margin: "32px 0 12px",
  color: "#f0f0fc",
};

export const sectionTitleStyle: CSSProperties = {
  fontSize: 20,
  lineHeight: 1.3,
  fontWeight: 600,
  margin: "32px 0 10px",
  color: "#f0f0fc",
};

export const mutedStyle: CSSProperties = {
  color: "#a8abd6",
};

export const accentLinkStyle: CSSProperties = {
  color: "#b5abf7",
  textDecoration: "underline",
  textUnderlineOffset: 3,
};

export function SiteShell({ children }: { children: ReactNode }) {
  return (
    <div style={shellStyle}>
      <div style={containerStyle}>
        <header style={headerStyle}>
          <a href="/" style={brandStyle}>
            Lull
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
          </nav>
        </header>

        <main>{children}</main>

        <footer style={footerStyle}>
          <p style={{ margin: 0 }}>
            Lull is a sleep planning and tracking tool, not medical advice. Always consult your
            pediatrician for medical concerns.
          </p>
          <div style={{ display: "flex", gap: 16, flexWrap: "wrap" }}>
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
            <a href="mailto:hello@lull.family" style={linkStyle}>
              hello@lull.family
            </a>
          </div>
        </footer>
      </div>
    </div>
  );
}
