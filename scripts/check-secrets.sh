#!/usr/bin/env bash
# Scans tracked repository files (or a target directory) for accidentally committed
# secrets, private keys, database credentials, managed model IDs, or personal phone numbers.
# Never prints matched secret values to stdout/stderr.
set -euo pipefail

target="${1:-$(cd "$(dirname "$0")/.." && pwd)}"

node - "$target" <<'NODE'
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve(process.argv[2]);

function listFiles(dir) {
  // When scanning a git checkout root, inspect git-tracked files only so build artifacts,
  // node_modules, and untracked local .env files do not cause false positives.
  if (fs.existsSync(path.join(dir, ".git"))) {
    const out = execFileSync("git", ["-C", dir, "ls-files", "-z"], {
      encoding: "buffer",
      maxBuffer: 64 * 1024 * 1024,
    });
    return out
      .toString("utf8")
      .split("\0")
      .filter(Boolean)
      .filter((rel) => fs.existsSync(path.join(dir, rel)) && fs.statSync(path.join(dir, rel)).isFile());
  }

  const out = [];
  const skipDirs = new Set([".git", "node_modules", ".next", "build", "DerivedData"]);
  function walk(cur, prefix) {
    for (const entry of fs.readdirSync(cur, { withFileTypes: true })) {
      const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
      const full = path.join(cur, entry.name);
      if (entry.isDirectory()) {
        if (!skipDirs.has(entry.name)) walk(full, rel);
      } else if (entry.isFile()) {
        out.push(rel);
      }
    }
  }
  walk(dir, "");
  return out.sort();
}

const BINARY_EXTS = new Set([
  ".png", ".jpg", ".jpeg", ".webp", ".gif", ".ico", ".icns", ".pdf",
  ".ttf", ".otf", ".woff", ".woff2", ".mp4", ".mov", ".zip", ".gz",
  ".tgz", ".ipa", ".xcarchive", ".car", ".sqlite", ".db",
]);

function isTestOrMockFile(rel) {
  return (
    /(?:^|\/)(?:test|tests|__tests__|LullTests|LullUITests|LullWatchTests|LullWatchUITests)\//.test(rel) ||
    /\.(?:test|spec)\.[a-z0-9]+$/i.test(rel) ||
    /_test\.[a-z0-9]+$/i.test(rel) ||
    /(?:^|\/)Mock[A-Za-z0-9_]*\.swift$/.test(rel) ||
    rel === "scripts/check-secrets.test.sh" ||
    rel === "scripts/check-secrets.sh"
  );
}

function isPhoneSensitiveFile(rel) {
  return (
    rel.startsWith("ios/fastlane/metadata/") ||
    rel === "ios/APP_STORE_REVIEW_NOTES.md" ||
    rel.startsWith("server/app/") ||
    /(?:^|\/)README\.md$/i.test(rel) ||
    rel.startsWith("docs/")
  );
}

function isForbiddenSecretFile(rel) {
  const base = path.basename(rel);
  if (rel === "ios/fastlane/metadata/review_information/phone_number.txt") return true;
  if (/^\.env(?:\..+)?$/.test(base) && !/^\.env\.(?:example|sample|template)$/.test(base)) return true;
  if (/\.(?:p8|p12|pfx|mobileprovision|key|pem)$/i.test(base)) return true;
  if (/^fastlane_api_key\.json$/i.test(base)) return true;
  if (/^AuthKey_[A-Za-z0-9]+\.p8$/i.test(base)) return true;
  if (/^id_(?:rsa|ed25519|ecdsa)$/i.test(base)) return true;
  return false;
}

const findings = [];
function report(rel, line, rule) {
  findings.push(`${rel}:${line}: ${rule}`);
}

const files = listFiles(root);

for (const rel of files) {
  if (isForbiddenSecretFile(rel)) {
    report(rel, 1, "forbidden-secret-file");
    continue;
  }

  const ext = path.extname(rel).toLowerCase();
  if (BINARY_EXTS.has(ext) || path.basename(rel) === "pnpm-lock.yaml") continue;

  const full = path.join(root, rel);
  const buf = fs.readFileSync(full);
  // Skip binary files containing NUL bytes
  if (buf.includes(0)) continue;

  const text = buf.toString("utf8");
  const lines = text.split(/\r?\n/);
  const isTest = isTestOrMockFile(rel);

  // Multi-line PEM private key inspection
  const pemRe = /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----([\s\S]*?)-----END [A-Z0-9 ]*PRIVATE KEY-----/g;
  let pemMatch;
  while ((pemMatch = pemRe.exec(text)) !== null) {
    const bodyCompact = (pemMatch[1] || "").replace(/\\n|\s+/g, "");
    const lineNum = text.slice(0, pemMatch.index).split(/\r?\n/).length;
    if (!isTest || bodyCompact.length >= 64) {
      report(rel, lineNum, "private-key-pem");
    }
  }

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const lineNum = i + 1;

    // Skip single-line BEGIN PRIVATE KEY headers without END in non-test files
    if (!isTest && /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----/.test(line) && !/-----END [A-Z0-9 ]*PRIVATE KEY-----/.test(text)) {
      report(rel, lineNum, "private-key-pem");
    }

    // 1. Real OpenRouter hex API keys (blocked EVERYWHERE, including tests)
    if (/\bsk-or-v1-[0-9a-f]{32,}\b/i.test(line)) {
      report(rel, lineNum, "openrouter-live-key");
    }

    // 2. Non-test OpenRouter keys (skip masked "sk-or-…" / "sk-or-..." and obvious mock tokens)
    if (
      !isTest &&
      /\bsk-or-(?:v\d+-)?[A-Za-z0-9_-]{16,}\b/.test(line) &&
      !/sk-or-(?:…|\.\.\.)/.test(line) &&
      !/sk-or-mock-/i.test(line)
    ) {
      report(rel, lineNum, "openrouter-key");
    }

    // 3. Anthropic API keys (checked per matched token)
    for (const m of line.matchAll(/\bsk-ant-[A-Za-z0-9_-]{20,}\b/g)) {
      if (!isTest || !/test|fake|dummy|example/i.test(m[0])) {
        report(rel, lineNum, "anthropic-key");
      }
    }

    // 4. OpenAI API keys (non-test files, checked per matched token so sk-or- on same line never masks it)
    if (!isTest) {
      for (const m of line.matchAll(/\bsk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{32,}\b/g)) {
        if (!/^sk-or-/i.test(m[0]) && !/^sk-ant-/i.test(m[0])) {
          report(rel, lineNum, "openai-key");
        }
      }
    }

    // 5. AWS Access Key IDs
    if (/\bAKIA[0-9A-Z]{16}\b/.test(line)) {
      report(rel, lineNum, "aws-access-key");
    }

    // 6. GitHub tokens
    if (/\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})\b/.test(line)) {
      report(rel, lineNum, "github-token");
    }

    // 7. Slack tokens
    if (/\bxox[baprs]-[0-9A-Za-z-]{10,}\b/.test(line)) {
      report(rel, lineNum, "slack-token");
    }

    // 7b. Live Lull device tokens & QStash signing keys (non-test files)
    if (!isTest && /\blull_dt_[A-Za-z0-9_-]{32,}\b/.test(line)) {
      report(rel, lineNum, "lull-device-token");
    }
    if (!isTest && /\bsig_[A-Za-z0-9_-]{24,}\b/.test(line)) {
      report(rel, lineNum, "qstash-signing-key");
    }

    // 8. Database URLs with non-local credentials
    const dbMatch = line.match(/postgres(?:ql)?:\/\/([^/\s:@]+):([^/\s@]+)@([^/\s:?#]+)/i);
    if (dbMatch) {
      const host = dbMatch[3].toLowerCase();
      const allowedHosts = new Set(["localhost", "127.0.0.1", "host", "example.com", "db", "postgres"]);
      if (!allowedHosts.has(host) && !host.includes("…") && !host.includes("...")) {
        report(rel, lineNum, "postgres-url-with-password");
      }
    }

    // 9. Hardcoded managed model IDs (env var values must live only in Vercel, never git)
    if (
      !isTest &&
      /\bLULL_MANAGED_MODEL_(?:FAST|STANDARD|PRO)\b\s*[:=]\s*["']?[a-z0-9-]+\/[a-z0-9._-]+/i.test(line)
    ) {
      report(rel, lineNum, "managed-model-id");
    }

    // 10. Personal phone numbers in metadata, review notes, public pages, and docs
    if (!isTest && isPhoneSensitiveFile(rel)) {
      const scrubbed = line
        .replace(/1-833-852-6262/g, "")
        .replace(/833-852-6262/g, "")
        .replace(/\b555[-.\s]?\d{3}[-.\s]?\d{4}\b/g, "")
        .replace(/\b000[-.\s]?000[-.\s]?0000\b/g, "");
      if (
        /(?:\+\d{1,3}[-.\s]?)?\(?\d{3}\)?[-.\s]\d{3}[-.\s]\d{4}\b/.test(scrubbed) ||
        /\+\d{1,3}[-.\s]?\d{2,4}[-.\s]?\d{3,4}[-.\s]?\d{3,4}\b/.test(scrubbed)
      ) {
        report(rel, lineNum, "personal-phone-number");
      }
    }
  }
}

if (findings.length > 0) {
  for (const f of findings) {
    process.stderr.write(`secret scan failed: ${f}\n`);
  }
  process.exit(1);
}

process.stdout.write(`checked ${files.length} file(s) in ${root}: 0 secret findings\n`);
NODE
