import { describe, expect, it } from "vitest";

import { isExternalHref, parseInline, parseMarkdown, safeHref, splitFrontMatter } from "./markdown";

describe("splitFrontMatter", () => {
  it("reads quoted and bare values and returns the remaining body", () => {
    const { data, body } = splitFrontMatter('---\ntitle: "A: B"\ndate: 2026-12-19\n---\n\nHello\n');
    expect(data).toEqual({ title: "A: B", date: "2026-12-19" });
    expect(body).toBe("\nHello\n");
  });

  it("treats a file without front matter as all body", () => {
    expect(splitFrontMatter("Hello")).toEqual({ data: {}, body: "Hello" });
  });
});

describe("safeHref", () => {
  it("keeps http(s) and site-relative links", () => {
    expect(safeHref("https://napper.app/en/pricing/")).toBe("https://napper.app/en/pricing/");
    expect(safeHref("/blog")).toBe("/blog");
  });

  it("rejects script, data, protocol-relative, and malformed links", () => {
    expect(safeHref("javascript:alert(1)")).toBeNull();
    expect(safeHref("JavaScript:alert(1)")).toBeNull();
    expect(safeHref("data:text/html,<script>x</script>")).toBeNull();
    expect(safeHref("//evil.example")).toBeNull();
    // Browsers treat a backslash like a slash, so these would leave the site while looking internal.
    expect(safeHref("/\\evil.example/phish")).toBeNull();
    expect(safeHref("/\\/evil.example")).toBeNull();
    expect(safeHref("\\\\evil.example")).toBeNull();
    expect(safeHref("not a url")).toBeNull();
  });
});

describe("isExternalHref", () => {
  it("treats lull.family and relative links as internal", () => {
    expect(isExternalHref("https://lull.family/")).toBe(false);
    expect(isExternalHref("/blog")).toBe(false);
    expect(isExternalHref("https://apps.apple.com/us/app/x/id1")).toBe(true);
    expect(isExternalHref("https://lull.family.evil.example/")).toBe(true);
  });
});

describe("parseInline", () => {
  it("parses bold text and links, keeping the exact wording", () => {
    expect(parseInline("See **Sofi and Napper** at [Napper’s page](https://napper.app/en/pricing/).")).toEqual([
      { type: "text", text: "See " },
      { type: "strong", children: [{ type: "text", text: "Sofi and Napper" }] },
      { type: "text", text: " at " },
      {
        type: "link",
        href: "https://napper.app/en/pricing/",
        children: [{ type: "text", text: "Napper’s page" }],
      },
      { type: "text", text: "." },
    ]);
  });

  it("keeps the text of an unsafe link but drops the link itself", () => {
    expect(parseInline("[click](javascript:alert(1))")).toEqual([{ type: "text", text: "click" }]);
  });

  it("keeps balanced parentheses inside a link URL", () => {
    expect(parseInline("[w](https://en.wikipedia.org/wiki/Nap_(sleep)).")).toEqual([
      { type: "link", href: "https://en.wikipedia.org/wiki/Nap_(sleep)", children: [{ type: "text", text: "w" }] },
      { type: "text", text: "." },
    ]);
  });

  it("leaves unmatched markers as plain text", () => {
    expect(parseInline("a ** b [c] d")).toEqual([{ type: "text", text: "a ** b [c] d" }]);
  });
});

describe("parseMarkdown", () => {
  it("parses headings, paragraphs, lists, and tables", () => {
    const blocks = parseMarkdown(
      [
        "## Heading two",
        "",
        "Line one",
        "line two.",
        "",
        "- first",
        "- second",
        "",
        "1. **One.** text",
        "2. Two",
        "",
        "| App | Free? |",
        "|---|---|",
        "| **Sofi** | Yes |",
        "",
        "### Heading three",
      ].join("\n"),
    );

    expect(blocks.map((block) => block.type)).toEqual([
      "heading",
      "paragraph",
      "list",
      "list",
      "table",
      "heading",
    ]);
    expect(blocks[1]).toEqual({ type: "paragraph", children: [{ type: "text", text: "Line one line two." }] });
    expect(blocks[2]).toMatchObject({ type: "list", ordered: false });
    expect(blocks[3]).toMatchObject({ type: "list", ordered: true });
    expect(blocks[4]).toEqual({
      type: "table",
      header: [[{ type: "text", text: "App" }], [{ type: "text", text: "Free?" }]],
      rows: [
        [
          [{ type: "strong", children: [{ type: "text", text: "Sofi" }] }],
          [{ type: "text", text: "Yes" }],
        ],
      ],
    });
    expect(blocks[5]).toMatchObject({ type: "heading", level: 3 });
  });

  it("drops raw HTML, scripts, iframes, and comments", () => {
    const blocks = parseMarkdown(
      [
        "Safe text.",
        "",
        "<script>alert(1)</script>",
        '<iframe src="https://evil.example"></iframe>',
        '<img src=x onerror="alert(1)">',
        "<!-- hidden -->",
        "",
        "More safe text.",
      ].join("\n"),
    );

    expect(blocks).toEqual([
      { type: "paragraph", children: [{ type: "text", text: "Safe text." }] },
      { type: "paragraph", children: [{ type: "text", text: "More safe text." }] },
    ]);
  });

  it("drops every line of multi-line script, style, iframe, and comment blocks", () => {
    const blocks = parseMarkdown(
      [
        "Before.",
        "",
        "<script>",
        "window.x = 1;",
        "</script>",
        "<style>",
        "body { display: none }",
        "</style>",
        "<iframe",
        '  src="https://evil.example">',
        "</iframe>",
        "<!--",
        "hidden note",
        "-->",
        "<div>",
        "block html text",
        "</div>",
        "",
        "After.",
      ].join("\n"),
    );

    expect(blocks).toEqual([
      { type: "paragraph", children: [{ type: "text", text: "Before." }] },
      { type: "paragraph", children: [{ type: "text", text: "After." }] },
    ]);
  });

  it("strips inline HTML tags but keeps their text and ordinary < signs", () => {
    const blocks = parseMarkdown('Hi <b onclick="x">there</b><!-- c --> at < 12 months');
    expect(blocks).toEqual([
      { type: "paragraph", children: [{ type: "text", text: "Hi there at < 12 months" }] },
    ]);
  });

  it("drops multi-line HTML comments closed with --!> without swallowing following text", () => {
    const blocks = parseMarkdown(
      [
        "Before.",
        "",
        "<!--",
        "hidden bang note",
        "--!>",
        "",
        "After.",
      ].join("\n"),
    );

    expect(blocks).toEqual([
      { type: "paragraph", children: [{ type: "text", text: "Before." }] },
      { type: "paragraph", children: [{ type: "text", text: "After." }] },
    ]);
  });

  it("strips inline --!> comments and nested inline HTML tags while keeping ordinary < signs", () => {
    const blocks = parseMarkdown(
      "Hi <scr<script>ipt>there<!-- c --!> and <<script>script>ok at < 12 months",
    );
    expect(blocks).toEqual([
      { type: "paragraph", children: [{ type: "text", text: "Hi there and ok at < 12 months" }] },
    ]);
  });

  it("keeps the text of headings it does not style (h1, h4)", () => {
    expect(parseMarkdown("# Top\n\n#### Deep")).toEqual([
      { type: "paragraph", children: [{ type: "text", text: "Top" }] },
      { type: "paragraph", children: [{ type: "text", text: "Deep" }] },
    ]);
  });
});
