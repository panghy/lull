/**
 * Apple App Site Association (AASA) payload for `lull.family`.
 *
 * Served at `/.well-known/apple-app-site-association` (and the `/apple-app-site-association`
 * fallback) with HTTP 200 and `application/json` so iOS can verify Associated Domains for
 * `ASWebAuthenticationSession.Callback.https(host: "lull.family", path: "/openrouter/callback")`.
 */

/** `<DEVELOPMENT_TEAM>.<PRODUCT_BUNDLE_IDENTIFIER>` from `ios/project.yml`. */
export const DEFAULT_APPLE_APP_ID = "6947A73B2N.baby.lull.app";
export const OPENROUTER_CALLBACK_PATH = "/openrouter/callback";
export const INVITE_JOIN_PATH = "/join/*";

const APPLE_APP_ID_RE = /^[A-Z0-9]{10}\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/;

export function appleAppId(): string {
  const configured = process.env.APPLE_APP_ID?.trim();
  if (configured && APPLE_APP_ID_RE.test(configured)) return configured;
  return DEFAULT_APPLE_APP_ID;
}

export function aasaDocument() {
  const appId = appleAppId();
  return {
    webcredentials: {
      apps: [appId],
    },
    applinks: {
      details: [
        {
          appIDs: [appId],
          components: [
            {
              "/": OPENROUTER_CALLBACK_PATH,
              comment: "OpenRouter OAuth PKCE callback",
            },
            {
              "/": INVITE_JOIN_PATH,
              comment: "Caregiver family invite universal link",
            },
          ],
        },
      ],
    },
  };
}

export function aasaResponse(): Response {
  return new Response(JSON.stringify(aasaDocument()), {
    status: 200,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "public, max-age=3600",
      "x-content-type-options": "nosniff",
    },
  });
}
