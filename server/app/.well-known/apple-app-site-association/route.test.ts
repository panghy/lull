import { afterEach, describe, expect, it } from "vitest";

import { DEFAULT_APPLE_APP_ID } from "@/lib/aasa";

import { GET as rootGet } from "../../apple-app-site-association/route";

import { GET } from "./route";

describe("GET /.well-known/apple-app-site-association", () => {
  const originalAppId = process.env.APPLE_APP_ID;

  afterEach(() => {
    if (originalAppId === undefined) delete process.env.APPLE_APP_ID;
    else process.env.APPLE_APP_ID = originalAppId;
  });

  it("serves valid AASA JSON with webcredentials and scoped applinks for Lull", async () => {
    delete process.env.APPLE_APP_ID;

    const res = await GET();
    expect(res.status).toBe(200);
    expect(res.headers.get("location")).toBeNull();
    expect(res.headers.get("content-type")).toBe("application/json; charset=utf-8");
    expect(res.headers.get("cache-control")).toBe("public, max-age=3600");
    expect(res.headers.get("x-content-type-options")).toBe("nosniff");

    const body = await res.json();
    expect(body).toEqual({
      webcredentials: {
        apps: [DEFAULT_APPLE_APP_ID],
      },
      applinks: {
        details: [
          {
            appIDs: [DEFAULT_APPLE_APP_ID],
            components: [
              {
                "/": "/openrouter/callback",
                comment: "OpenRouter OAuth PKCE callback",
              },
              {
                "/": "/join/*",
                comment: "Caregiver family invite universal link",
              },
            ],
          },
        ],
      },
    });
    expect(DEFAULT_APPLE_APP_ID).toBe("6947A73B2N.baby.lull.app");
  });

  it("serves the same AASA JSON from the root /apple-app-site-association fallback", async () => {
    delete process.env.APPLE_APP_ID;
    const wellKnown = await GET();
    const root = await rootGet();
    expect(root.status).toBe(200);
    expect(root.headers.get("content-type")).toBe("application/json; charset=utf-8");
    expect(await root.json()).toEqual(await wellKnown.json());
  });

  it("allows a valid APPLE_APP_ID override and ignores malformed values", async () => {
    process.env.APPLE_APP_ID = "ABCD123456.com.example.lull";
    const overridden = await (await GET()).json();
    expect(overridden.webcredentials.apps).toEqual(["ABCD123456.com.example.lull"]);
    expect(overridden.applinks.details[0].appIDs).toEqual(["ABCD123456.com.example.lull"]);

    process.env.APPLE_APP_ID = "not-a-valid-app-id";
    const fallback = await (await GET()).json();
    expect(fallback.webcredentials.apps).toEqual([DEFAULT_APPLE_APP_ID]);
  });
});
