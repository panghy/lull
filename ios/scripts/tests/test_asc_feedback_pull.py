"""Fixture-based unit tests for ios/scripts/asc_feedback_pull.py (no network)."""
import base64
import http.server
import threading
import urllib.request
import datetime as dt
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "asc_feedback_pull.py"
FIXTURES = HERE / "fixtures" / "asc-feedback"

spec = importlib.util.spec_from_file_location("asc_feedback_pull", SCRIPT)
afp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(afp)

EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
NOW = dt.datetime(2026, 12, 20, 0, 30, tzinfo=dt.timezone.utc)
BASE = "https://api.appstoreconnect.apple.com"


def fixture(name):
    return json.loads((FIXTURES / name).read_text())


class FakeHttp:
    """Routes GETs to fixtures by path + cursor; records every call."""

    def __init__(self, routes=None, empty=False):
        self.calls = []
        self.empty = empty
        self.routes = routes or {
            ("/v1/apps/6844405353/customerReviews", None): "reviews_page1.json",
            ("/v1/apps/6844405353/customerReviews", "Mg"): "reviews_page2.json",
            ("/v1/apps/6844405353/betaFeedbackScreenshotSubmissions", None): "screenshots.json",
            ("/v1/apps/6844405353/betaFeedbackCrashSubmissions", None): "crashes.json",
        }

    def __call__(self, url, headers):
        self.calls.append((url, dict(headers)))
        u = urlparse(url)
        if self.empty:
            return fixture("empty.json")
        cursor = parse_qs(u.query).get("cursor", [None])[0]
        return fixture(self.routes[(u.path, cursor)])


def fake_token():
    return "test-token"


class CredentialTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.key = self.tmp / "AuthKey_TEST.p8"
        self.key.write_text("not-a-real-key")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_env_credentials_with_filepath(self):
        env = {"ASC_KEY_ID": "K", "ASC_ISSUER_ID": "I", "ASC_KEY_FILEPATH": str(self.key)}
        creds = afp.resolve_credentials(env, default_json_path=str(self.tmp / "none.json"))
        self.assertEqual(creds, {"key_id": "K", "issuer_id": "I", "key_filepath": str(self.key)})

    def test_incomplete_env_raises_without_values(self):
        env = {"ASC_KEY_ID": "SECRETKEYID"}
        with self.assertRaises(afp.CredentialError) as cm:
            afp.resolve_credentials(env, default_json_path=str(self.tmp / "none.json"))
        self.assertIn("ASC_ISSUER_ID", str(cm.exception))
        self.assertNotIn("SECRETKEYID", str(cm.exception))

    def test_json_file_like_fastlane(self):
        j = self.tmp / "fastlane_api_key.json"
        j.write_text(json.dumps({"key_id": "K", "issuer_id": "I", "key_filepath": str(self.key)}))
        creds = afp.resolve_credentials({}, default_json_path=str(j))
        self.assertEqual(creds["key_filepath"], str(self.key))

    def test_json_inline_key_content_base64(self):
        pem = "-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----"
        j = self.tmp / "k.json"
        j.write_text(json.dumps({"key_id": "K", "issuer_id": "I", "key": base64.b64encode(pem.encode()).decode()}))
        creds = afp.resolve_credentials({}, default_json_path=str(j))
        self.assertTrue(creds["key_content"].startswith("-----BEGIN PRIVATE KEY-----"))

    def test_nothing_configured_returns_none(self):
        self.assertIsNone(afp.resolve_credentials({}, default_json_path=str(self.tmp / "none.json")))


@unittest.skipUnless(shutil.which("openssl"), "openssl CLI required")
class JwtTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.key = self.tmp / "ephemeral.p8"
        subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(self.key)],
                       check=True, capture_output=True)
        self.pub = self.tmp / "pub.pem"
        subprocess.run(["openssl", "ec", "-in", str(self.key), "-pubout", "-out", str(self.pub)],
                       check=True, capture_output=True)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def _b64d(self, s):
        return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))

    def _verify(self, token):
        head, payload, sig = token.split(".")
        raw = self._b64d(sig)
        self.assertEqual(len(raw), 64)
        der = afp.raw_to_der(raw)
        (self.tmp / "msg").write_bytes(f"{head}.{payload}".encode())
        (self.tmp / "sig").write_bytes(der)
        r = subprocess.run(["openssl", "dgst", "-sha256", "-verify", str(self.pub), "-signature",
                            str(self.tmp / "sig"), str(self.tmp / "msg")], capture_output=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return json.loads(self._b64d(head)), json.loads(self._b64d(payload))

    def test_es256_token_from_key_file_verifies(self):
        creds = {"key_id": "KID", "issuer_id": "ISS", "key_filepath": str(self.key)}
        header, claims = self._verify(afp.make_jwt(creds, NOW))
        self.assertEqual(header, {"alg": "ES256", "kid": "KID", "typ": "JWT"})
        self.assertEqual(claims["iss"], "ISS")
        self.assertEqual(claims["aud"], "appstoreconnect-v1")
        self.assertLessEqual(claims["exp"] - claims["iat"], 20 * 60)

    def test_es256_token_from_inline_content_leaves_no_temp_key(self):
        creds = {"key_id": "KID", "issuer_id": "ISS", "key_content": self.key.read_text()}
        before = set(os.listdir(tempfile.gettempdir()))
        self._verify(afp.make_jwt(creds, NOW))
        after = set(os.listdir(tempfile.gettempdir()))
        self.assertFalse([n for n in after - before if n.startswith("lull-asc-")])

    def test_missing_openssl_is_a_credential_error(self):
        creds = {"key_id": "KID", "issuer_id": "ISS", "key_content": self.key.read_text()}
        real = afp.subprocess.run

        def no_openssl(*a, **k):
            raise FileNotFoundError("openssl")
        afp.subprocess.run = no_openssl
        try:
            with self.assertRaises(afp.CredentialError):
                afp.make_jwt(creds, NOW)
        finally:
            afp.subprocess.run = real

    def test_openssl_failure_leaves_no_temp_key(self):
        creds = {"key_id": "KID", "issuer_id": "ISS", "key_content": "-----BEGIN " + "PRIVATE KEY-----\nbm90IGEga2V5\n-----END " + "PRIVATE KEY-----\n"}  # not a real key
        before = set(os.listdir(tempfile.gettempdir()))
        with self.assertRaises(afp.CredentialError):
            afp.make_jwt(creds, NOW)
        after = set(os.listdir(tempfile.gettempdir()))
        self.assertFalse([n for n in after - before if n.startswith("lull-asc-")])


class ClientTests(unittest.TestCase):
    def test_paging_follows_next_links_and_sends_bearer(self):
        http = FakeHttp()
        client = afp.AscClient(fake_token, http)
        items, _ = client.list_all("/v1/apps/6844405353/customerReviews", {"limit": "50"},
                                   cutoff=dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc))
        self.assertEqual([i["id"] for i in items], ["rev-new-1", "rev-new-2", "rev-seen", "rev-old"])
        self.assertEqual(len(http.calls), 2)
        for _, headers in http.calls:
            self.assertEqual(headers["Authorization"], "Bearer test-token")

    def test_paging_stops_at_the_first_page_that_reaches_cutoff(self):
        http = FakeHttp()
        client = afp.AscClient(fake_token, http)
        items, _ = client.list_all("/v1/apps/6844405353/customerReviews", {},
                                   cutoff=dt.datetime(2026, 12, 19, tzinfo=dt.timezone.utc))
        self.assertEqual(len(http.calls), 1)

    def test_refuses_next_link_to_foreign_host(self):
        def http(url, headers):
            return {"data": [{"id": "a", "attributes": {"createdDate": "2026-12-19T00:00:00Z"}}],
                    "links": {"next": "https://evil.example/steal"}}
        client = afp.AscClient(fake_token, http)
        with self.assertRaises(afp.AscError):
            client.list_all("/v1/apps/6844405353/customerReviews", {},
                            cutoff=dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc))

    def test_max_pages_cap_marks_truncated(self):
        def http(url, headers):
            return {"data": [{"id": url, "attributes": {"createdDate": "2026-12-19T00:00:00Z"}}],
                    "links": {"next": BASE + "/v1/x?cursor=" + str(len(url))}}
        client = afp.AscClient(fake_token, http, max_pages=3)
        items, _ = client.list_all("/v1/x", {}, cutoff=dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc))
        self.assertEqual(len(items), 3)
        self.assertTrue(client.truncated)

    def test_unordered_listing_does_not_stop_early_at_an_old_item(self):
        pages = {None: {"data": [{"id": "old", "attributes": {"createdDate": "2026-01-01T00:00:00Z"}},
                                 {"id": "new1", "attributes": {"createdDate": "2026-12-19T00:00:00Z"}}],
                        "links": {"next": BASE + "/v1/x?cursor=2"}},
                 "2": {"data": [{"id": "new2", "attributes": {"createdDate": "2026-12-19T01:00:00Z"}}], "links": {}}}

        def http(url, headers):
            return pages[parse_qs(urlparse(url).query).get("cursor", [None])[0]]
        client = afp.AscClient(fake_token, http)
        cutoff = dt.datetime(2026, 12, 1, tzinfo=dt.timezone.utc)
        items, _ = client.list_all("/v1/x", {}, cutoff, ordered=False)
        self.assertEqual([i["id"] for i in items], ["old", "new1", "new2"])
        self.assertFalse(client.truncated)

    def test_redirects_are_refused_and_the_token_never_reaches_another_host(self):
        seen = []

        class Target(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                seen.append(self.headers.get("Authorization"))
                self.send_response(200); self.end_headers(); self.wfile.write(b"{}")

            def log_message(self, *a):
                pass

        target = http.server.HTTPServer(("127.0.0.1", 0), Target)

        class Redirector(http.server.BaseHTTPRequestHandler):
            code = 302

            def do_GET(self):
                self.send_response(self.code)
                self.send_header("Location", "http://127.0.0.1:%d/steal" % target.server_port)
                self.end_headers()

            def log_message(self, *a):
                pass

        redirector = http.server.HTTPServer(("127.0.0.1", 0), Redirector)
        for srv in (target, redirector):
            threading.Thread(target=srv.serve_forever, daemon=True).start()
        try:
            for code in (301, 302, 303, 307, 308):
                Redirector.code = code
                with self.assertRaises(afp.AscError, msg=str(code)):
                    afp.urllib_get("http://127.0.0.1:%d/v1/x" % redirector.server_port,
                                   {"Authorization": "Bearer SECRET-JWT"})
        finally:
            target.shutdown(); redirector.shutdown()
        self.assertEqual(seen, [])

    def test_transport_failures_become_asc_errors(self):
        class Boom:
            def __init__(self, exc):
                self.exc = exc

            def open(self, req, timeout=None):
                raise self.exc
        for exc in (TimeoutError("read timed out"), ConnectionResetError(), ValueError("bad json")):
            with self.assertRaises(afp.AscError):
                afp.urllib_get(BASE + "/v1/x", {}, opener=Boom(exc))

    def test_script_is_read_only(self):
        src = SCRIPT.read_text()
        for word in ("POST", "PATCH", "DELETE", "PUT", "customerReviewResponses"):
            self.assertNotRegex(src, r"\b%s\b" % word, word)


class NormalizeAndScrubTests(unittest.TestCase):
    def test_scrub_removes_emails(self):
        self.assertEqual(afp.scrub("mail a.b+c@x.co now"), "mail [email removed] now")

    def test_trim_to_600(self):
        t = afp.scrub("x" * 1000)
        self.assertLessEqual(len(t), 600)
        self.assertTrue(t.endswith("…"))

    def test_feedback_shows_first_name_or_tester_only(self):
        shots = afp.normalize_feedback(fixture("screenshots.json")["data"], fixture("screenshots.json")["included"], "screenshot")
        crashes = afp.normalize_feedback(fixture("crashes.json")["data"], fixture("crashes.json")["included"], "crash")
        self.assertEqual(shots[0]["who"], "Jane")
        self.assertEqual(crashes[0]["who"], "tester")
        self.assertEqual(shots[0]["build"], "41")
        self.assertEqual(shots[0]["device"], "iPhone14,7")
        self.assertEqual(shots[0]["screenshots"], 1)
        blob = json.dumps(shots + crashes)
        self.assertIsNone(EMAIL_RE.search(blob))
        self.assertNotIn("Doe", blob)
        self.assertNotIn("example.invalid", blob)

    def test_review_normalized(self):
        r = afp.normalize_reviews(fixture("reviews_page1.json")["data"])[0]
        self.assertEqual((r["kind"], r["rating"], r["territory"], r["who"]), ("review", 1, "USA", "SleepyParent"))
        self.assertIsNone(EMAIL_RE.search(r["text"]))


class RunTests(unittest.TestCase):
    def setUp(self):
        self.state_dir = Path(tempfile.mkdtemp())

    def tearDown(self):
        shutil.rmtree(self.state_dir)

    def run_once(self, http, *extra, now=NOW):
        out = io.StringIO()
        with redirect_stdout(out):
            code = afp.main(["--state-dir", str(self.state_dir), *extra], http_get=http,
                            token_provider=fake_token, now=now)
        return code, out.getvalue()

    def test_first_run_seeds_14_days_and_orders_low_ratings_and_crashes_first(self):
        code, out = self.run_once(FakeHttp())
        self.assertEqual(code, 0)
        summary = json.loads(out.strip().splitlines()[-1])
        self.assertEqual(summary["new_reviews"], 3)
        self.assertEqual(summary["new_feedback"], 2)
        self.assertEqual(summary["new_total"], 5)
        digest = json.loads(Path(summary["digest_json"]).read_text())
        ids = [i["id"] for i in digest["items"]]
        self.assertNotIn("rev-old", ids)
        self.assertEqual(set(ids[:2]), {"crash-1", "rev-new-1"})
        md = Path(summary["digest_md"]).read_text()
        self.assertIn("★", md)
        self.assertIsNone(EMAIL_RE.search(md + out + json.dumps(digest)))
        self.assertFalse(str(summary["digest_md"]).startswith(str(SCRIPT.parent.parent.parent)))

    def test_stdout_is_counts_only(self):
        _, out = self.run_once(FakeHttp())
        self.assertNotIn("Stopped tracking", out)
        self.assertNotIn("Button overlaps", out)

    def test_second_run_reports_only_new_items(self):
        self.run_once(FakeHttp())
        code, out = self.run_once(FakeHttp(), now=NOW + dt.timedelta(days=1))
        summary = json.loads(out.strip().splitlines()[-1])
        self.assertEqual(summary["new_total"], 0)
        self.assertIsNone(summary["digest_md"])

    def test_seen_ids_from_state_are_filtered(self):
        (self.state_dir / "state.json").write_text(json.dumps(
            {"last_run": "2026-12-10T00:00:00+00:00", "seen": ["rev-seen", "shot-1"]}))
        _, out = self.run_once(FakeHttp())
        summary = json.loads(out.strip().splitlines()[-1])
        self.assertEqual(summary["new_reviews"], 2)
        self.assertEqual(summary["new_feedback"], 1)

    def test_empty_day(self):
        code, out = self.run_once(FakeHttp(empty=True))
        self.assertEqual(code, 0)
        summary = json.loads(out.strip().splitlines()[-1])
        self.assertEqual(summary["new_total"], 0)
        self.assertIsNone(summary["digest_md"])
        self.assertFalse(list((self.state_dir / "digests").glob("*.md")) if (self.state_dir / "digests").exists() else [])

    def _single_json_line(self, out):
        lines = out.strip().splitlines()
        self.assertEqual(len(lines), 1, out)
        payload = json.loads(lines[0])
        self.assertIsNone(EMAIL_RE.search(lines[0]))
        return payload

    def test_network_error_exits_2_with_one_json_line(self):
        def http(url, headers):
            raise afp.AscError("network error: TimeoutError")
        code, out = self.run_once(http)
        self.assertEqual(code, 2)
        self.assertIn("error", self._single_json_line(out))
        self.assertFalse((self.state_dir / "state.json").exists())

    def test_signing_failure_exits_3_with_one_json_line(self):
        def bad_token():
            raise afp.CredentialError("openssl could not sign the App Store Connect token")
        out = io.StringIO()
        with redirect_stdout(out):
            code = afp.main(["--state-dir", str(self.state_dir)], http_get=FakeHttp(), token_provider=bad_token, now=NOW)
        self.assertEqual(code, 3)
        self.assertIn("error", self._single_json_line(out.getvalue()))

    def test_missing_credentials_exits_3(self):
        out = io.StringIO()
        with redirect_stdout(out):
            code = afp.main(["--state-dir", str(self.state_dir)], http_get=FakeHttp(), now=NOW, env={"HOME": str(self.state_dir)})
        self.assertEqual(code, 3)
        self.assertIn("error", self._single_json_line(out.getvalue()))

    def test_summary_reports_truncation_flag(self):
        _, out = self.run_once(FakeHttp())
        self.assertIs(json.loads(out.strip().splitlines()[-1])["truncated"], False)

    def test_dry_run_does_not_update_state(self):
        self.run_once(FakeHttp(), "--dry-run")
        self.assertFalse((self.state_dir / "state.json").exists())
        _, out = self.run_once(FakeHttp(), "--dry-run")
        self.assertEqual(json.loads(out.strip().splitlines()[-1])["new_total"], 5)


if __name__ == "__main__":
    unittest.main()
