import type { Metadata } from "next";
import { notFound } from "next/navigation";

import { formatPostDate, getAllPosts, getPost } from "@/lib/blog/posts";

import { SiteShell, accentLinkStyle, headingStyle, mutedStyle } from "../../_components/SiteShell";
import { Markdown } from "../_components/Markdown";

// Every post is built ahead of time; unknown slugs are a plain 404.
export const dynamicParams = false;

export function generateStaticParams() {
  return getAllPosts().map((post) => ({ slug: post.slug }));
}

export async function generateMetadata({ params }: PageProps<"/blog/[slug]">): Promise<Metadata> {
  const { slug } = await params;
  const post = getPost(slug);
  if (!post) return {};

  const url = `/blog/${post.slug}`;
  return {
    title: post.title,
    description: post.description,
    alternates: { canonical: url },
    openGraph: {
      type: "article",
      locale: "en_US",
      url,
      siteName: "Lull",
      title: post.title,
      description: post.description,
      publishedTime: post.date,
    },
    twitter: {
      card: "summary_large_image",
      title: post.title,
      description: post.description,
    },
  };
}

export default async function BlogPostPage({ params }: PageProps<"/blog/[slug]">) {
  const { slug } = await params;
  const post = getPost(slug);
  if (!post) notFound();

  return (
    <SiteShell>
      <p style={{ margin: "24px 0 0", fontSize: 14 }}>
        <a href="/blog" style={accentLinkStyle}>
          ← Blog
        </a>
      </p>
      <article>
        <h1 style={{ ...headingStyle, margin: "16px 0 8px" }}>{post.title}</h1>
        <p style={{ ...mutedStyle, marginTop: 0, fontSize: 14 }}>
          <time dateTime={post.date}>{formatPostDate(post.date)}</time>
        </p>
        <Markdown blocks={post.blocks} />
      </article>
    </SiteShell>
  );
}
