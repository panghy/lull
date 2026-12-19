import { POST_SOURCES } from "@/content/blog";

import { type Block, parseMarkdown, splitFrontMatter } from "./markdown";

export type BlogPost = {
  slug: string;
  title: string;
  description: string;
  /** `YYYY-MM-DD` */
  date: string;
  blocks: Block[];
};

const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

/** Parses one post; `slug` is its key in the registry and its URL. */
export function parsePost(slug: string, source: string): BlogPost {
  const { data, body } = splitFrontMatter(source);

  if (!SLUG.test(slug)) throw new Error(`Blog post ${slug}: invalid slug`);
  if (data.slug && data.slug !== slug) {
    throw new Error(`Blog post ${slug}: front matter slug "${data.slug}" does not match its registry key`);
  }
  if (!data.title) throw new Error(`Blog post ${slug}: missing title`);
  if (!data.description) throw new Error(`Blog post ${slug}: missing description`);
  if (!data.date || !DATE.test(data.date)) {
    throw new Error(`Blog post ${slug}: date must be YYYY-MM-DD`);
  }

  return {
    slug,
    title: data.title,
    description: data.description,
    date: data.date,
    blocks: parseMarkdown(body),
  };
}

/** All posts, newest first. */
export function getAllPosts(sources: Readonly<Record<string, string>> = POST_SOURCES): BlogPost[] {
  return Object.entries(sources)
    .map(([slug, source]) => parsePost(slug, source))
    .sort((a, b) => (a.date === b.date ? a.slug.localeCompare(b.slug) : b.date.localeCompare(a.date)));
}

export function getPost(
  slug: string,
  sources: Readonly<Record<string, string>> = POST_SOURCES,
): BlogPost | undefined {
  return getAllPosts(sources).find((post) => post.slug === slug);
}

/** `2026-12-19` → `December 19, 2026` (fixed to UTC so the build machine's zone never shifts it). */
export function formatPostDate(date: string): string {
  return new Date(`${date}T00:00:00Z`).toLocaleDateString("en-US", {
    year: "numeric",
    month: "long",
    day: "numeric",
    timeZone: "UTC",
  });
}
