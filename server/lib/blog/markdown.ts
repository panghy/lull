// A deliberately small Markdown reader for blog posts on lull.family.
//
// Blog articles can come from outside writers, so this never produces HTML strings.
// It returns a plain tree that React renders, which escapes all text. Raw HTML,
// images, and links that are not http(s) or site-relative are dropped.
// Supported: front matter, `##`/`###` headings, paragraphs, `-` and `1.` lists,
// pipe tables, `**bold**`, and `[text](url)` links.

export type Inline =
  | { type: "text"; text: string }
  | { type: "strong"; children: Inline[] }
  | { type: "link"; href: string; children: Inline[] };

export type Block =
  | { type: "heading"; level: 2 | 3; children: Inline[] }
  | { type: "paragraph"; children: Inline[] }
  | { type: "list"; ordered: boolean; items: Inline[][] }
  | { type: "table"; header: Inline[][]; rows: Inline[][][] };

export type FrontMatter = Record<string, string>;

export function splitFrontMatter(source: string): { data: FrontMatter; body: string } {
  const text = source.replace(/\r\n?/g, "\n");
  const match = /^---\n([\s\S]*?)\n---\n?/.exec(text);
  if (!match) return { data: {}, body: text };

  const data: FrontMatter = {};
  for (const line of (match[1] ?? "").split("\n")) {
    const kv = /^([A-Za-z][\w-]*):\s*(.*)$/.exec(line.trim());
    if (!kv?.[1]) continue;
    let value = (kv[2] ?? "").trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.slice(1, -1).replace(/\\"/g, '"');
    }
    data[kv[1]] = value;
  }
  return { data, body: text.slice(match[0].length) };
}

const SITE_ORIGIN = "https://lull.family";

/** Accepts only `https:`/`http:` URLs and site-relative paths; anything else is not a link. */
export function safeHref(raw: string): string | null {
  const href = raw.trim();
  if (href.startsWith("/") || href.startsWith("\\")) {
    // Browsers read `\` as `/`, so `/\evil.example` would leave the site. A relative link
    // must resolve to lull.family and contain no backslash at all.
    if (href.includes("\\")) return null;
    try {
      return new URL(href, SITE_ORIGIN).origin === SITE_ORIGIN ? href : null;
    } catch {
      return null;
    }
  }
  try {
    const url = new URL(href);
    return url.protocol === "https:" || url.protocol === "http:" ? url.toString() : null;
  } catch {
    return null;
  }
}

/** True when the link leaves lull.family. */
export function isExternalHref(href: string): boolean {
  if (href.startsWith("/")) return false;
  const host = new URL(href).hostname;
  return host !== "lull.family" && host !== "www.lull.family";
}

function isAsciiLetter(code: number): boolean {
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

function stripInlineHtml(source: string): string {
  let current = source;
  for (;;) {
    let out = "";
    let i = 0;
    let changed = false;

    while (i < current.length) {
      if (current[i] === "<") {
        if (current.startsWith("<!--", i)) {
          const stdEnd = current.indexOf("-->", i + 4);
          const bangEnd = current.indexOf("--!>", i + 4);
          if (stdEnd !== -1 || bangEnd !== -1) {
            if (bangEnd !== -1 && (stdEnd === -1 || bangEnd < stdEnd)) {
              i = bangEnd + 4;
            } else {
              i = stdEnd + 3;
            }
            changed = true;
            continue;
          }
        }

        let tagStart = i + 1;
        if (current[tagStart] === "/") tagStart += 1;
        if (tagStart < current.length && isAsciiLetter(current.charCodeAt(tagStart))) {
          let j = tagStart + 1;
          while (j < current.length && current[j] !== ">" && current[j] !== "<") {
            j += 1;
          }
          if (j < current.length && current[j] === ">") {
            i = j + 1;
            changed = true;
            continue;
          }
        }
      }

      out += current[i];
      i += 1;
    }

    if (!changed) return out;
    current = out;
  }
}

export function parseInline(source: string): Inline[] {
  // Inline HTML tags are removed; their inner text stays as plain text.
  const text = stripInlineHtml(source);
  const out: Inline[] = [];
  let buffer = "";
  const flush = () => {
    if (buffer) out.push({ type: "text", text: buffer });
    buffer = "";
  };

  let i = 0;
  while (i < text.length) {
    if (text.startsWith("**", i)) {
      const end = text.indexOf("**", i + 2);
      if (end > i + 2) {
        flush();
        out.push({ type: "strong", children: parseInline(text.slice(i + 2, end)) });
        i = end + 2;
        continue;
      }
    }
    if (text[i] === "[") {
      const link = readLink(text, i);
      if (link) {
        flush();
        const href = safeHref(link.url);
        const children = parseInline(link.label);
        if (href) out.push({ type: "link", href, children });
        else out.push(...children);
        i = link.end;
        continue;
      }
    }
    buffer += text[i];
    i += 1;
  }
  flush();
  return out;
}

function readLink(text: string, start: number): { label: string; url: string; end: number } | null {
  let depth = 0;
  let close = -1;
  for (let j = start; j < text.length; j += 1) {
    if (text[j] === "[") depth += 1;
    else if (text[j] === "]") {
      depth -= 1;
      if (depth === 0) {
        close = j;
        break;
      }
    }
  }
  if (close < 0 || text[close + 1] !== "(") return null;
  // The URL ends at the `)` that balances the opening one, so `.../Foo_(bar)` stays whole.
  let urlEnd = -1;
  let parens = 0;
  for (let j = close + 1; j < text.length; j += 1) {
    if (text[j] === "(") parens += 1;
    else if (text[j] === ")") {
      parens -= 1;
      if (parens === 0) {
        urlEnd = j;
        break;
      }
    }
  }
  if (urlEnd < 0) return null;
  const url = text.slice(close + 2, urlEnd);
  if (/\s/.test(url.trim())) return null;
  return { label: text.slice(start + 1, close), url, end: urlEnd + 1 };
}

const HTML_LINE = /^\s*<\/?[A-Za-z!?]/;
const UL_ITEM = /^\s*[-*]\s+(.*)$/;
const OL_ITEM = /^\s*\d+\.\s+(.*)$/;
const TABLE_DIVIDER = /^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$/;

function splitRow(line: string): Inline[][] {
  let row = line.trim();
  if (row.startsWith("|")) row = row.slice(1);
  if (row.endsWith("|")) row = row.slice(0, -1);
  return row.split("|").map((cell) => parseInline(cell.trim()));
}

// Blocks whose contents may include blank lines run to their closing tag (CommonMark HTML
// block types 1–2); any other tag line runs to the next blank line (types 6–7).
const RAW_TEXT_TAGS = /^\s*<(script|style|pre|textarea|iframe|noscript|template|svg|math|object)\b/i;

/** Returns the index of the first line after the HTML block that starts at `start`. */
function skipHtmlBlock(lines: string[], start: number): number {
  const first = lines[start] ?? "";
  let closer: RegExp | null = null;
  if (/^\s*<!--/.test(first)) closer = /--!?>/;
  else {
    const tag = RAW_TEXT_TAGS.exec(first)?.[1];
    if (tag) closer = new RegExp(`</${tag}\\s*>`, "i");
  }

  let i = start;
  if (closer) {
    while (i < lines.length && !closer.test(lines[i] ?? "")) i += 1;
    return i + 1;
  }
  while (i < lines.length && (lines[i] ?? "").trim()) i += 1;
  return i;
}

export function parseMarkdown(body: string): Block[] {
  const all = body.replace(/\r\n?/g, "\n").split("\n");
  const lineAt = (index: number): string => all[index] ?? "";
  const blocks: Block[] = [];
  let i = 0;

  while (i < all.length) {
    const line = lineAt(i);

    if (!line.trim()) {
      i += 1;
      continue;
    }

    // Raw HTML (scripts, iframes, embeds, comments) is never rendered, including every
    // line inside a multi-line block.
    if (HTML_LINE.test(line)) {
      i = skipHtmlBlock(all, i);
      continue;
    }

    const heading = /^(#{2,3})\s+(.*)$/.exec(line);
    if (heading) {
      blocks.push({
        type: "heading",
        level: (heading[1] ?? "").length as 2 | 3,
        children: parseInline((heading[2] ?? "").trim()),
      });
      i += 1;
      continue;
    }

    if (line.trim().startsWith("|") && TABLE_DIVIDER.test(lineAt(i + 1))) {
      const header = splitRow(line);
      const rows: Inline[][][] = [];
      i += 2;
      while (i < all.length && lineAt(i).trim().startsWith("|")) {
        rows.push(splitRow(lineAt(i)));
        i += 1;
      }
      blocks.push({ type: "table", header, rows });
      continue;
    }

    const listMatcher = UL_ITEM.test(line) ? UL_ITEM : OL_ITEM.test(line) ? OL_ITEM : null;
    if (listMatcher) {
      const items: Inline[][] = [];
      while (i < all.length) {
        const item = listMatcher.exec(lineAt(i));
        if (!item) break;
        items.push(parseInline((item[1] ?? "").trim()));
        i += 1;
      }
      blocks.push({ type: "list", ordered: listMatcher === OL_ITEM, items });
      continue;
    }

    const paragraph: string[] = [];
    while (
      i < all.length &&
      lineAt(i).trim() &&
      !HTML_LINE.test(lineAt(i)) &&
      !/^#{1,6}\s/.test(lineAt(i)) &&
      !UL_ITEM.test(lineAt(i)) &&
      !OL_ITEM.test(lineAt(i)) &&
      !lineAt(i).trim().startsWith("|")
    ) {
      paragraph.push(lineAt(i).trim());
      i += 1;
    }
    if (paragraph.length === 0) {
      // A line no rule above accepts (for example `# Title` or `#### Deep`): keep its text.
      paragraph.push(line.replace(/^#+\s*/, "").trim());
      i += 1;
    }
    blocks.push({ type: "paragraph", children: parseInline(paragraph.join(" ")) });
  }

  return blocks;
}
