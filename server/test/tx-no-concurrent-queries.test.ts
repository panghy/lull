/**
 * Static guard (LUL-76): no `Promise.all` or `Promise.allSettled` in `server/lib/` or
 * `server/app/` may run queries concurrently on a Drizzle transaction client (`tx`).
 *
 * A Drizzle transaction shares a single `pg` client; overlapping queries warn on pg 8 and
 * fail on pg 9. This test tokenizes every non-test TypeScript file under `lib/` and `app/`
 * (ignoring comments and string literals) and fails if any `Promise.all` / `Promise.allSettled`
 * invokes a method on a transaction handle or passes one to a helper function.
 */
import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";

import { describe, expect, it } from "vitest";

const SERVER = path.resolve(import.meta.dirname, "..");

type TokenKind = "ident" | "punct" | "other";
interface Token {
  kind: TokenKind;
  text: string;
  line: number;
}

function sourceFiles(dir: string): string[] {
  return readdirSync(path.join(SERVER, dir), { withFileTypes: true }).flatMap((entry) => {
    const relative = `${dir}/${entry.name}`;
    if (entry.isDirectory()) return sourceFiles(relative);
    return /\.(?:tsx?|mts)$/.test(entry.name) && !/\.(?:test|spec)\.(?:tsx?|mts)$/.test(entry.name)
      ? [relative]
      : [];
  });
}

/** Tokenizes TypeScript source into identifiers and punctuation, stripping comments and strings. */
function tokenize(source: string): Token[] {
  const tokens: Token[] = [];
  let i = 0;
  let line = 1;
  const len = source.length;

  const advance = () => {
    if (source[i] === "\n") line += 1;
    i += 1;
  };

  while (i < len) {
    const ch = source[i]!;
    const next = source[i + 1];

    if (/\s/.test(ch)) {
      advance();
      continue;
    }

    // Single-line comment
    if (ch === "/" && next === "/") {
      while (i < len && source[i] !== "\n") advance();
      continue;
    }

    // Block comment
    if (ch === "/" && next === "*") {
      advance();
      advance();
      while (i < len && !(source[i] === "*" && source[i + 1] === "/")) advance();
      if (i < len) {
        advance();
        advance();
      }
      continue;
    }

    // String or template literal (skip literal body cleanly)
    if (ch === "'" || ch === '"' || ch === "`") {
      const quote = ch;
      const startLine = line;
      advance();
      while (i < len && source[i] !== quote) {
        if (source[i] === "\\") {
          advance();
          if (i < len) advance();
        } else {
          advance();
        }
      }
      if (i < len) advance();
      tokens.push({ kind: "other", text: quote, line: startLine });
      continue;
    }

    // Identifier
    if (/[A-Za-z_$]/.test(ch)) {
      const start = i;
      const startLine = line;
      while (i < len && /[A-Za-z0-9_$]/.test(source[i]!)) advance();
      tokens.push({ kind: "ident", text: source.slice(start, i), line: startLine });
      continue;
    }

    // Punctuation
    if ("()[]{}.,:|;".includes(ch)) {
      tokens.push({ kind: "punct", text: ch, line });
      advance();
      continue;
    }

    advance();
  }

  return tokens;
}

/** Returns the index of the closing delimiter matching `tokens[openIndex]`, or `-1`. */
function matchClosing(tokens: Token[], openIndex: number, open: string, close: string): number {
  let depth = 0;
  for (let i = openIndex; i < tokens.length; i += 1) {
    const t = tokens[i]!;
    if (t.kind === "punct" && t.text === open) depth += 1;
    else if (t.kind === "punct" && t.text === close) {
      depth -= 1;
      if (depth === 0) return i;
    }
  }
  return -1;
}

interface TxScope {
  name: string;
  start: number;
  end: number;
}

/** Collects lexical token ranges where an identifier is known to be a transaction handle. */
function collectTxScopes(tokens: Token[]): TxScope[] {
  const scopes: TxScope[] = [];

  for (let i = 0; i < tokens.length; i += 1) {
    const tok = tokens[i]!;

    // Pattern 1: `.transaction((trx) => { ... })` or `.transaction(async function(trx) { ... })`
    if (
      tok.kind === "punct" &&
      tok.text === "." &&
      tokens[i + 1]?.kind === "ident" &&
      tokens[i + 1]?.text === "transaction" &&
      tokens[i + 2]?.kind === "punct" &&
      tokens[i + 2]?.text === "("
    ) {
      const callEnd = matchClosing(tokens, i + 2, "(", ")");
      if (callEnd === -1) continue;
      let j = i + 3;
      if (tokens[j]?.kind === "ident" && tokens[j]?.text === "async") j += 1;
      if (tokens[j]?.kind === "ident" && tokens[j]?.text === "function") j += 1;
      if (tokens[j]?.kind === "punct" && tokens[j]?.text === "(") {
        const param = tokens[j + 1];
        if (param?.kind === "ident") {
          scopes.push({ name: param.text, start: j, end: callEnd });
        }
      } else if (tokens[j]?.kind === "ident") {
        // Single unparenthesized arrow parameter: `tx => ...`
        scopes.push({ name: tokens[j]!.text, start: j, end: callEnd });
      }
      continue;
    }

    // Pattern 2: Function parameter typed with `Tx` (e.g. `tx: Tx` or `db: Db | Tx`)
    if (tok.kind === "punct" && tok.text === "(") {
      const closeParen = matchClosing(tokens, i, "(", ")");
      if (closeParen === -1) continue;

      const typedTxParams: string[] = [];
      for (let p = i + 1; p < closeParen; p += 1) {
        if (tokens[p]?.kind === "ident" && tokens[p + 1]?.kind === "punct" && tokens[p + 1]?.text === ":") {
          const paramName = tokens[p]!.text;
          let q = p + 2;
          let nested = 0;
          let hasTxType = false;
          while (q < closeParen) {
            const qt = tokens[q]!;
            if (qt.kind === "punct" && (qt.text === "(" || qt.text === "[" || qt.text === "{")) {
              nested += 1;
            } else if (qt.kind === "punct" && (qt.text === ")" || qt.text === "]" || qt.text === "}")) {
              nested -= 1;
            } else if (nested === 0 && qt.kind === "punct" && qt.text === ",") {
              break;
            } else if (qt.kind === "ident" && qt.text === "Tx") {
              hasTxType = true;
            }
            q += 1;
          }
          if (hasTxType) typedTxParams.push(paramName);
          p = q;
        }
      }

      if (typedTxParams.length > 0) {
        // Find the function body `{ ... }` following the parameter list / return type.
        let b = closeParen + 1;
        while (b < tokens.length && !(tokens[b]?.kind === "punct" && tokens[b]?.text === "{") && !(tokens[b]?.kind === "punct" && tokens[b]?.text === ";")) {
          b += 1;
        }
        if (tokens[b]?.kind === "punct" && tokens[b]?.text === "{") {
          const bodyEnd = matchClosing(tokens, b, "{", "}");
          if (bodyEnd !== -1) {
            for (const name of typedTxParams) {
              scopes.push({ name, start: b, end: bodyEnd });
            }
          }
        }
      }
    }
  }

  return scopes;
}

function findTxUsageInSlice(
  tokens: Token[],
  start: number,
  end: number,
  txNames: ReadonlySet<string>,
): string | undefined {
  for (let i = start; i <= end; i += 1) {
    const t = tokens[i]!;
    if (t.kind !== "ident" || !txNames.has(t.text)) continue;

    // Property access on tx handle: `tx.select(...)`, `tx.update(...)`, etc.
    if (
      tokens[i + 1]?.kind === "punct" &&
      tokens[i + 1]?.text === "." &&
      tokens[i + 2]?.kind === "ident"
    ) {
      return `${t.text}.${tokens[i + 2]!.text}`;
    }

    // Passing tx handle as an argument to a call: `helper(tx, ...)` or `helper(a, tx)`
    const prev = tokens[i - 1];
    const next = tokens[i + 1];
    if (
      prev?.kind === "punct" &&
      (prev.text === "(" || prev.text === ",") &&
      next?.kind === "punct" &&
      (next.text === "," || next.text === ")")
    ) {
      return `arg(${t.text})`;
    }
  }
  return undefined;
}

export function findConcurrentTxCalls(source: string, file: string): string[] {
  const tokens = tokenize(source);
  const scopes = collectTxScopes(tokens);
  const violations: string[] = [];

  for (let i = 0; i < tokens.length - 3; i += 1) {
    if (
      tokens[i]?.kind === "ident" &&
      tokens[i]?.text === "Promise" &&
      tokens[i + 1]?.kind === "punct" &&
      tokens[i + 1]?.text === "." &&
      tokens[i + 2]?.kind === "ident" &&
      (tokens[i + 2]?.text === "all" || tokens[i + 2]?.text === "allSettled") &&
      tokens[i + 3]?.kind === "punct" &&
      tokens[i + 3]?.text === "("
    ) {
      const closeIndex = matchClosing(tokens, i + 3, "(", ")");
      if (closeIndex === -1) continue;

      const activeTxNames = new Set<string>(["tx"]);
      for (const scope of scopes) {
        if (i >= scope.start && i <= scope.end) {
          activeTxNames.add(scope.name);
        }
      }

      const hit = findTxUsageInSlice(tokens, i + 4, closeIndex - 1, activeTxNames);
      if (hit) {
        violations.push(
          `${file}:${tokens[i]!.line}: Promise.${tokens[i + 2]!.text} uses transaction client (${hit})`,
        );
      }
    }
  }

  return violations;
}

describe("static guard: no Promise.all / Promise.allSettled over a tx client (LUL-76)", () => {
  it("flags direct tx queries, helper calls with tx, Db | Tx parameters, and custom tx callback names", () => {
    expect(
      findConcurrentTxCalls(
        `async function f(tx: Tx) { return Promise.all([tx.select(), tx.select()]); }`,
        "sample.ts",
      ),
    ).toHaveLength(1);

    expect(
      findConcurrentTxCalls(
        `async function f(tx: Tx) { return Promise.allSettled([tx.update(), tx.delete()]); }`,
        "sample.ts",
      ),
    ).toHaveLength(1);

    expect(
      findConcurrentTxCalls(
        `async function f(tx: Tx) { return Promise.all([listMembers(tx, id), listBabies(tx, id)]); }`,
        "sample.ts",
      ),
    ).toHaveLength(1);

    expect(
      findConcurrentTxCalls(
        `async function f(db: Db | Tx) { return Promise.all([db.select(), db.select()]); }`,
        "sample.ts",
      ),
    ).toHaveLength(1);

    expect(
      findConcurrentTxCalls(
        `async function f(db: Db) { return db.transaction(async (trx) => Promise.all([trx.select(), trx.select()])); }`,
        "sample.ts",
      ),
    ).toHaveLength(1);

    // Pool queries (`db: Db`) and comments/strings mentioning `tx.` are allowed.
    expect(
      findConcurrentTxCalls(
        `// Promise.all([tx.select(), tx.select()])
         async function f(db: Db) {
           const note = "tx.select()";
           return Promise.all([db.select(), db.select()]);
         }`,
        "sample.ts",
      ),
    ).toEqual([]);
  });

  it("finds no concurrent tx queries across server/lib and server/app", () => {
    const files = [...sourceFiles("lib"), ...sourceFiles("app")];
    expect(files.length).toBeGreaterThan(0);

    const violations = files.flatMap((file) =>
      findConcurrentTxCalls(readFileSync(path.join(SERVER, file), "utf8"), file),
    );
    expect(violations).toEqual([]);
  });
});
