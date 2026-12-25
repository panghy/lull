import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

import BlogPostPage, { generateMetadata, generateStaticParams } from "./[slug]/page";
import BlogIndexPage, { metadata as indexMetadata } from "./page";

const SLUG = "best-free-baby-sleep-trackers-for-i-phone-which-include-nap-advice";
const params = (slug: string) => ({ params: Promise.resolve({ slug }) }) as PageProps<"/blog/[slug]">;

function imageUrls(images: unknown): string[] {
  const list = Array.isArray(images) ? images : images ? [images] : [];
  return list.map((image) => (typeof image === "string" ? image : String((image as { url: unknown }).url)));
}

describe("/blog pages", () => {
  it("prerenders exactly the published posts", () => {
    expect(generateStaticParams()).toEqual(
      expect.arrayContaining([
        { slug: SLUG },
        { slug: "best-i-phone-baby-sleep-planners-under-15-a-month-naps-and-bedtime-compared" },
        { slug: "best-baby-nap-and-bedtime-planners-for-i-pad-with-free-trials" },
        { slug: "best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter" },
        { slug: "best-shared-baby-care-apps-for-six-caregivers-under-15-a-month-total" },
      ]),
    );
    expect(generateStaticParams()).toHaveLength(5);
  });

  it("gives the post a share image for its large-image card (child openGraph replaces the root's)", async () => {
    const metadata = await generateMetadata(params(SLUG));
    expect(metadata.alternates?.canonical).toBe(`/blog/${SLUG}`);
    expect(imageUrls(metadata.openGraph?.images)).toEqual(["/opengraph-image.png"]);
    expect(imageUrls(metadata.twitter?.images)).toEqual(["/opengraph-image.png"]);
    expect(metadata.twitter).toMatchObject({ card: "summary_large_image" });
  });

  it("gives the /blog index a share image too", () => {
    expect(imageUrls(indexMetadata.openGraph?.images)).toEqual(["/opengraph-image.png"]);
  });

  it("renders the post with safe external links and no raw HTML", async () => {
    const html = renderToStaticMarkup(await BlogPostPage(params(SLUG)));
    expect(html).toContain("<h1");
    expect(html).toContain("Best Free Baby Sleep Trackers for iPhone: Which Include Nap Advice?");
    expect(html).toContain("<table");
    expect(html).not.toMatch(/<script|<iframe|\son[a-z]+=/i);

    // Only the article body: the site header and footer have their own link rules.
    const article = /<article>([\s\S]*)<\/article>/.exec(html)?.[1] ?? "";
    const anchors = [...article.matchAll(/<a\s[^>]*href="(https?:[^"]+)"[^>]*>/g)];
    expect(anchors.length).toBeGreaterThan(10);
    for (const [tag, href] of anchors) {
      if (new URL(href!).hostname === "lull.family") {
        expect(tag).not.toContain("nofollow");
      } else {
        expect(tag).toContain('rel="nofollow noopener"');
        expect(tag).toContain('target="_blank"');
      }
    }
  });

  it("lists the post on the /blog index", () => {
    const html = renderToStaticMarkup(BlogIndexPage());
    expect(html).toContain(`href="/blog/${SLUG}"`);
    expect(html).toContain('href="/blog/best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter"');
    expect(html).toContain('href="/blog/best-shared-baby-care-apps-for-six-caregivers-under-15-a-month-total"');
  });

  it("renders the babysitter shared-tracker post with safe links and its comparison table", async () => {
    const slug = "best-free-shared-baby-tracker-apps-for-parents-and-a-babysitter";
    const metadata = await generateMetadata(params(slug));
    expect(metadata.alternates?.canonical).toBe(`/blog/${slug}`);

    const html = renderToStaticMarkup(await BlogPostPage(params(slug)));
    expect(html).toContain("Best Free Shared Baby Tracker Apps for Parents and a Babysitter");
    expect(html).toContain("<table");
    expect(html).not.toMatch(/<script|<iframe|\son[a-z]+=/i);
    expect(html).not.toContain("utm_source=openai");
  });

  it("renders the six-caregivers under-$15 post with table, ordered list, and safe external links", async () => {
    const slug = "best-shared-baby-care-apps-for-six-caregivers-under-15-a-month-total";
    const metadata = await generateMetadata(params(slug));
    expect(metadata.alternates?.canonical).toBe(`/blog/${slug}`);

    const html = renderToStaticMarkup(await BlogPostPage(params(slug)));
    expect(html).toContain("<h1");
    expect(html).toContain("Best Shared Baby Care Apps for Six Caregivers Under $15 a Month Total");
    expect(html).toContain("<table");
    expect(html).toContain("<ol");
    expect(html).not.toMatch(/<script|<iframe|\son[a-z]+=/i);
    expect(html).not.toMatch(/utm_/i);

    const article = /<article>([\s\S]*)<\/article>/.exec(html)?.[1] ?? "";
    const anchors = [...article.matchAll(/<a\s[^>]*href="(https?:[^"]+)"[^>]*>/g)];
    expect(anchors.length).toBeGreaterThan(15);
    for (const [tag, href] of anchors) {
      if (new URL(href!).hostname === "lull.family") {
        expect(tag).not.toContain("nofollow");
      } else {
        expect(tag).toContain('rel="nofollow noopener"');
        expect(tag).toContain('target="_blank"');
      }
    }
  });
});
