#!/usr/bin/env python3
"""Daily read-only pull of App Store reviews + TestFlight feedback for Lull.

Uses only GET requests against the App Store Connect API. Credentials are
resolved exactly like ios/fastlane/asc_signing_helpers.rb (ASC_* env vars, else
~/.appstoreconnect/fastlane_api_key.json). The key is never printed; JWTs are
signed with the system `openssl` CLI so the script stays stdlib-only.

State (seen IDs) and digests live outside the repo, by default in
~/Library/Application Support/Lull/asc-feedback-pull/. Stdout is one JSON line
of counts plus the digest paths, never review or feedback text.

Usage: asc_feedback_pull.py [--dry-run] [--state-dir DIR] [--app-id ID]
"""
import argparse
import base64
import datetime as dt
import http.client
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlencode, urlparse

APP_ID = "6844405353"
API_HOST = "api.appstoreconnect.apple.com"
BASE_URL = "https://" + API_HOST
DEFAULT_JSON_PATH = os.path.join(os.path.expanduser("~"), ".appstoreconnect", "fastlane_api_key.json")
DEFAULT_STATE_DIR = Path.home() / "Library" / "Application Support" / "Lull" / "asc-feedback-pull"
FIRST_RUN_DAYS = 14
OVERLAP_DAYS = 3
MAX_TEXT = 600
MAX_SEEN = 5000
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")


class CredentialError(Exception):
    pass


class AscError(Exception):
    pass


class AscHttpError(AscError):
    def __init__(self, status, message=""):
        super().__init__(f"App Store Connect returned HTTP {status}{(': ' + message) if message else ''}")
        self.status = status


# ---------------------------------------------------------------- credentials

def _expand(path, env):
    home = env.get("HOME") or os.path.expanduser("~")
    return os.path.abspath(re.sub(r"^~(?=/|$)", home, path))


def _pem_from(content):
    text = (content or "").strip()
    if "PRIVATE KEY-----" in text:
        return text + "\n"
    try:
        decoded = base64.b64decode(text).decode("utf-8", "replace")
    except Exception:
        decoded = ""
    if "PRIVATE KEY-----" not in decoded:
        raise CredentialError("App Store Connect key content is neither a PEM nor base64-encoded PEM")
    return decoded.strip() + "\n"


def _checked_file(path, env, label):
    p = _expand(path, env)
    if not os.path.isfile(p):
        raise CredentialError(f"{label} does not exist")
    return p


def resolve_credentials(env=None, default_json_path=DEFAULT_JSON_PATH):
    """Mirror of AscSigningHelpers.resolve_credentials. Never echoes values."""
    env = os.environ if env is None else env
    key_id = env.get("ASC_KEY_ID", "").strip()
    issuer = env.get("ASC_ISSUER_ID", "").strip()
    path = env.get("ASC_KEY_FILEPATH", "").strip()
    content = env.get("ASC_KEY_CONTENT", "").strip()

    if any([key_id, issuer, path, content]):
        missing = []
        if not key_id:
            missing.append("ASC_KEY_ID")
        if not issuer:
            missing.append("ASC_ISSUER_ID")
        if not path and not content:
            missing.append("ASC_KEY_FILEPATH or ASC_KEY_CONTENT")
        if missing:
            raise CredentialError("Incomplete ASC_* environment credentials; missing: " + ", ".join(missing))
        if path:
            return {"key_id": key_id, "issuer_id": issuer, "key_filepath": _checked_file(path, env, "ASC_KEY_FILEPATH")}
        return {"key_id": key_id, "issuer_id": issuer, "key_content": _pem_from(content)}

    explicit = env.get("ASC_API_KEY_JSON_PATH", "").strip()
    json_path = _expand(explicit, env) if explicit else default_json_path
    if not json_path or not os.path.isfile(json_path):
        if explicit:
            raise CredentialError("ASC_API_KEY_JSON_PATH does not exist")
        return None
    try:
        data = json.loads(Path(json_path).read_text())
    except ValueError:
        raise CredentialError("App Store Connect API key JSON is not valid JSON") from None
    if not isinstance(data, dict):
        raise CredentialError("App Store Connect API key JSON must be a JSON object")
    key_id = str(data.get("key_id") or "").strip()
    issuer = str(data.get("issuer_id") or "").strip()
    fp = str(data.get("key_filepath") or "").strip()
    key = str(data.get("key") or "").strip()
    if not key_id or not issuer or (not fp and not key):
        raise CredentialError("App Store Connect API key JSON needs key_id, issuer_id, and key or key_filepath")
    if fp:
        return {"key_id": key_id, "issuer_id": issuer, "key_filepath": _checked_file(fp, env, "key_filepath")}
    return {"key_id": key_id, "issuer_id": issuer, "key_content": _pem_from(key)}


# ---------------------------------------------------------------------- JWT

def _b64url(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _der_len(buf, i):
    n = buf[i]
    i += 1
    if n & 0x80:
        count = n & 0x7F
        n = int.from_bytes(buf[i:i + count], "big")
        i += count
    return n, i


def der_to_raw(der, size=32):
    """ECDSA DER (SEQUENCE{INTEGER r, INTEGER s}) -> r||s as used by JWS ES256."""
    if der[0] != 0x30:
        raise ValueError("not a DER sequence")
    _, i = _der_len(der, 1)
    out = b""
    for _ in range(2):
        if der[i] != 0x02:
            raise ValueError("expected DER integer")
        n, i = _der_len(der, i + 1)
        val = der[i:i + n].lstrip(b"\x00")
        i += n
        if len(val) > size:
            raise ValueError("integer too large")
        out += val.rjust(size, b"\x00")
    return out


def raw_to_der(raw):
    half = len(raw) // 2

    def integer(b):
        b = b.lstrip(b"\x00") or b"\x00"
        if b[0] & 0x80:
            b = b"\x00" + b
        return b"\x02" + bytes([len(b)]) + b

    body = integer(raw[:half]) + integer(raw[half:])
    return b"\x30" + bytes([len(body)]) + body


def _openssl_sign(creds, message):
    tmp = None
    try:
        if creds.get("key_filepath"):
            key_path = creds["key_filepath"]
        else:
            fd, tmp = tempfile.mkstemp(prefix="lull-asc-")  # created 0600
            with os.fdopen(fd, "w") as fh:
                fh.write(creds["key_content"])
            key_path = tmp
        try:
            proc = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path],
                                  input=message, capture_output=True)
        except OSError:
            raise CredentialError("openssl is not available to sign the App Store Connect token") from None
        if proc.returncode != 0:
            raise CredentialError("openssl could not sign the App Store Connect token")
        return der_to_raw(proc.stdout)
    finally:
        if tmp and os.path.exists(tmp):
            os.unlink(tmp)


def make_jwt(creds, now=None, lifetime_s=19 * 60):
    now = now or dt.datetime.now(dt.timezone.utc)
    iat = int(now.timestamp())
    header = {"alg": "ES256", "kid": creds["key_id"], "typ": "JWT"}
    claims = {"iss": creds["issuer_id"], "iat": iat, "exp": iat + lifetime_s, "aud": "appstoreconnect-v1"}
    signing_input = (_b64url(json.dumps(header, separators=(",", ":")).encode()) + "." +
                     _b64url(json.dumps(claims, separators=(",", ":")).encode()))
    sig = _openssl_sign(creds, signing_input.encode("ascii"))
    return signing_input + "." + _b64url(sig)


# ------------------------------------------------------------------- client

class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow redirects: urllib would forward the Authorization header to the new host."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise AscError(f"refusing to follow an HTTP {code} redirect")


_OPENER = urllib.request.build_opener(_NoRedirect)


def urllib_get(url, headers, opener=None):
    """The only network call in this script: an HTTPS GET that never follows redirects."""
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with (opener or _OPENER).open(req, timeout=60) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        detail = ""
        try:
            errs = json.loads(e.read().decode("utf-8")).get("errors") or []
            detail = "; ".join(scrub(str(x.get("detail") or x.get("title") or ""), 200) for x in errs[:3])
        except Exception:
            pass
        raise AscHttpError(e.code, detail) from None
    except urllib.error.URLError as e:
        raise AscError(f"network error: {e.reason}") from None
    except (OSError, http.client.HTTPException, ValueError) as e:
        # timeouts, dropped connections, truncated or non-JSON bodies
        raise AscError(f"network error: {type(e).__name__}") from None


def parse_date(s):
    if not s:
        return None
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00")).astimezone(dt.timezone.utc)


class AscClient:
    def __init__(self, token_provider, http_get=urllib_get, max_pages=10):
        self.token_provider = token_provider
        self.http_get = http_get
        self.max_pages = max_pages
        self._token = None
        self.truncated = False

    def get(self, url):
        u = urlparse(url)
        if u.scheme != "https" or u.hostname != API_HOST:
            raise AscError("refusing to send credentials to a non-ASC host")
        if self._token is None:
            self._token = self.token_provider()
        return self.http_get(url, {"Authorization": "Bearer " + self._token, "Accept": "application/json"})

    def list_all(self, path, params, cutoff, ordered=True):
        """GET a collection, following links.next.

        When `ordered` (newest first), stop at the first page that reaches `cutoff`.
        Unordered collections are read up to `max_pages`. Hitting that cap sets `truncated`.
        """
        url = BASE_URL + path + ("?" + urlencode(params) if params else "")
        items, included = [], []
        for _ in range(self.max_pages):
            page = self.get(url)
            data = page.get("data") or []
            items.extend(data)
            included.extend(page.get("included") or [])
            if ordered:
                dates = [parse_date((d.get("attributes") or {}).get("createdDate")) for d in data]
                if any(d is not None and d < cutoff for d in dates):
                    return items, included
            url = (page.get("links") or {}).get("next")
            if not url or not data:
                return items, included
        self.truncated = True
        return items, included


# ------------------------------------------------------------ normalization

def scrub(text, limit=MAX_TEXT):
    text = EMAIL_RE.sub("[email removed]", (text or "").strip())
    text = re.sub(r"\s+\n", "\n", text)
    if len(text) > limit:
        text = text[:limit - 1].rstrip() + "…"
    return text


def normalize_reviews(data):
    out = []
    for d in data:
        a = d.get("attributes") or {}
        out.append({
            "kind": "review", "id": d["id"], "date": a.get("createdDate"),
            "rating": a.get("rating"), "title": scrub(a.get("title"), 200), "text": scrub(a.get("body")),
            "territory": a.get("territory"), "who": scrub(a.get("reviewerNickname"), 60) or "reviewer",
        })
    return out


def _first_name(value):
    name = EMAIL_RE.sub("", (value or "")).strip().split()
    return name[0][:40] if name else ""


def normalize_feedback(data, included, kind):
    lookup = {(i.get("type"), i.get("id")): i.get("attributes") or {} for i in included or []}
    out = []
    for d in data:
        a = d.get("attributes") or {}
        rel = d.get("relationships") or {}
        tester_ref = ((rel.get("tester") or {}).get("data")) or {}
        build_ref = ((rel.get("build") or {}).get("data")) or {}
        tester = lookup.get(("betaTesters", tester_ref.get("id")), {})
        build = lookup.get(("builds", build_ref.get("id")), {})
        out.append({
            "kind": kind, "id": d["id"], "date": a.get("createdDate"),
            "text": scrub(a.get("comment")), "build": build.get("version"),
            "device": a.get("deviceModel"), "os": a.get("osVersion"),
            "who": _first_name(tester.get("firstName")) or "tester",
            "screenshots": len(a.get("screenshots") or []) if kind == "screenshot" else 0,
        })
    return out


def _priority(item):
    if item["kind"] == "crash":
        return 0
    if item["kind"] == "review" and (item.get("rating") or 5) <= 2:
        return 0
    return 1


def order_items(items):
    items = sorted(items, key=lambda i: parse_date(i["date"]) or dt.datetime.min.replace(tzinfo=dt.timezone.utc), reverse=True)
    return sorted(items, key=_priority)


def render_markdown(items, now):
    reviews = sum(1 for i in items if i["kind"] == "review")
    lines = [f"# Lull feedback digest — {now.date().isoformat()}", "",
             f"{reviews} new App Store review(s), {len(items) - reviews} new TestFlight feedback item(s). "
             "Low ratings and crashes first. Tester emails removed; screenshots stay on the Mac.", ""]
    for i in items:
        day = (i.get("date") or "")[:10]
        if i["kind"] == "review":
            r = int(i.get("rating") or 0)
            head = f"- {'★' * r}{'☆' * (5 - r)} **{i['title'] or '(no title)'}** — {i.get('territory') or '?'} · {day} · {i['who']}"
        else:
            label = "Crash" if i["kind"] == "crash" else "TestFlight feedback"
            shots = f" · {i['screenshots']} screenshot(s) on the Mac" if i.get("screenshots") else ""
            head = (f"- {label} · build {i.get('build') or '?'} · {i.get('device') or '?'} / iOS {i.get('os') or '?'}"
                    f" · {day} · {i['who']}{shots}")
        lines.append(head)
        text = i.get("text") or "(no comment)"
        lines.extend("  > " + ln for ln in text.splitlines())
    return "\n".join(lines) + "\n"


# --------------------------------------------------------------------- state

def load_state(state_dir):
    p = state_dir / "state.json"
    if not p.exists():
        return {"last_run": None, "seen": []}
    data = json.loads(p.read_text())
    return {"last_run": data.get("last_run"), "seen": list(data.get("seen") or [])}


def _write_private(path, text):
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


# ---------------------------------------------------------------------- main

def fetch_feedback(client, app_id, kind, cutoff):
    resource = "betaFeedbackScreenshotSubmissions" if kind == "screenshot" else "betaFeedbackCrashSubmissions"
    params = {"include": "tester,build", "fields[betaTesters]": "firstName", "fields[builds]": "version",
              "sort": "-createdDate", "limit": "50"}
    path = f"/v1/apps/{app_id}/{resource}"
    try:
        data, included = client.list_all(path, params, cutoff)
    except AscHttpError as e:
        if e.status != 400:
            raise
        params.pop("sort")
        data, included = client.list_all(path, params, cutoff, ordered=False)
    return normalize_feedback(data, included, kind)


def main(argv=None, http_get=urllib_get, token_provider=None, now=None, env=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dry-run", action="store_true", help="fetch and write a digest, but do not update the seen-ID state")
    ap.add_argument("--state-dir", default=str(DEFAULT_STATE_DIR))
    ap.add_argument("--app-id", default=APP_ID)
    args = ap.parse_args(argv)
    now = now or dt.datetime.now(dt.timezone.utc)
    state_dir = Path(args.state_dir).expanduser()

    if token_provider is None:
        try:
            creds = resolve_credentials(env)
        except CredentialError as e:
            print(json.dumps({"error": str(e)}))
            return 3
        if creds is None:
            print(json.dumps({"error": "no App Store Connect API key configured (see ios/fastlane/README.md)"}))
            return 3
        token_provider = lambda: make_jwt(creds)  # noqa: E731

    state = load_state(state_dir)
    last_run = parse_date(state["last_run"])
    cutoff = (last_run - dt.timedelta(days=OVERLAP_DAYS)) if last_run else (now - dt.timedelta(days=FIRST_RUN_DAYS))
    seen = set(state["seen"])

    client = AscClient(token_provider, http_get)
    try:
        r_data, _ = client.list_all(f"/v1/apps/{args.app_id}/customerReviews",
                                    {"sort": "-createdDate", "limit": "50"}, cutoff)
        reviews = normalize_reviews(r_data)
        feedback = fetch_feedback(client, args.app_id, "screenshot", cutoff) + \
            fetch_feedback(client, args.app_id, "crash", cutoff)
    except CredentialError as e:
        print(json.dumps({"error": scrub(str(e), 300)}))
        return 3
    except AscError as e:
        print(json.dumps({"error": scrub(str(e), 300)}))
        return 2

    def fresh(i):
        d = parse_date(i["date"])
        return i["id"] not in seen and (d is None or d >= cutoff)

    new_items = order_items([i for i in reviews + feedback if fresh(i)])
    new_reviews = sum(1 for i in new_items if i["kind"] == "review")
    summary = {
        "new_reviews": new_reviews, "new_feedback": len(new_items) - new_reviews, "new_total": len(new_items),
        "crashes": sum(1 for i in new_items if i["kind"] == "crash"),
        "low_ratings": sum(1 for i in new_items if i["kind"] == "review" and (i.get("rating") or 5) <= 2),
        "dry_run": args.dry_run, "truncated": client.truncated, "digest_md": None, "digest_json": None,
    }

    state_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(state_dir, 0o700)
    if new_items:
        digests = state_dir / "digests"
        digests.mkdir(exist_ok=True)
        os.chmod(digests, 0o700)
        stem = now.strftime("%Y-%m-%dT%H%MZ") + ("-dryrun" if args.dry_run else "")
        md_path, json_path = digests / (stem + ".md"), digests / (stem + ".json")
        _write_private(md_path, render_markdown(new_items, now))
        _write_private(json_path, json.dumps({"generated_at": now.isoformat(), "app_id": args.app_id,
                                              "items": new_items}, ensure_ascii=False, indent=2))
        summary["digest_md"], summary["digest_json"] = str(md_path), str(json_path)

    if not args.dry_run:
        all_seen = state["seen"] + [i["id"] for i in new_items if i["id"] not in seen]
        _write_private(state_dir / "state.json",
                       json.dumps({"last_run": now.isoformat(), "seen": all_seen[-MAX_SEEN:]}, indent=2))

    print(json.dumps(summary))
    return 0


if __name__ == "__main__":
    sys.exit(main())
