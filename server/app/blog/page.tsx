import type { Metadata } from "next";

import { formatPostDate, getAllPosts } from "@/lib/blog/posts";

import { SiteShell, cardStyle, headingStyle, mutedStyle } from "../_components/SiteShell";

// A page's `openGraph` replaces the root layout's, so the site share image must be restated.
const SHARE_IMAGE = { url: "/opengraph-image.png", width: 1200, height: 630, alt: "Lull" };
const description = "Calm, practical reading on baby sleep, naps, and tracking for tired parents.";

export const metadata: Metadata = {
  title: "Blog",
  description,
  alternates: {
    canonical: "/blog",
  },
  openGraph: {
    type: "website",
    locale: "en_US",
    url: "/blog",
    siteName: "Lull",
    title: "Blog — Lull",
    description,
    images: [SHARE_IMAGE],
  },
  twitter: {
    card: "summary",
    title: "Blog — Lull",
    description,
  },
};

export default function BlogIndexPage() {
  const posts = getAllPosts();

  return (
    <SiteShell>
      <h1 style={headingStyle}>Blog</h1>
      <p style={{ ...mutedStyle, marginTop: 0 }}>{description}</p>

      <ul style={{ listStyle: "none", padding: 0, margin: "24px 0 0", display: "flex", flexDirection: "column", gap: 16 }}>
        {posts.map((post) => (
          <li key={post.slug}>
            <a href={`/blog/${post.slug}`} style={{ textDecoration: "none", color: "inherit", display: "block" }}>
              <article style={cardStyle}>
                <time dateTime={post.date} style={{ ...mutedStyle, fontSize: 13 }}>
                  {formatPostDate(post.date)}
                </time>
                <h2
                  style={{
                    fontFamily: 'var(--font-fraunces), "New York", Georgia, serif',
                    fontSize: 21,
                    lineHeight: 1.3,
                    fontWeight: 600,
                    margin: "6px 0 8px",
                    color: "#b5abf7",
                  }}
                >
                  {post.title}
                </h2>
                <p style={{ margin: 0, lineHeight: 1.55 }}>{post.description}</p>
              </article>
            </a>
          </li>
        ))}
      </ul>
    </SiteShell>
  );
}
