import { eq } from "drizzle-orm";
import { afterEach, describe, expect, it, vi } from "vitest";

import { createSecretBox } from "@/lib/crypto";
import { family, member } from "@/lib/db/schema";

import { countRows, refreshTokenFor, request, setupApi, TEST_AUDIENCE } from "../harness";

const CODE = "c.one-time-authorization-code";

/** Everything the server wrote to its log, as one text. */
function logged(...spies: { mock: { calls: unknown[][] } }[]): string {
  return JSON.stringify(spies.flatMap((spy) => spy.mock.calls));
}

describe("Sign in with Apple: the authorization code", () => {
  const ctx = setupApi();

  afterEach(() => {
    vi.restoreAllMocks();
  });

  const stored = async () => (await ctx.db.select().from(member))[0]!.appleRefreshTokenEncrypted;
  const signIn = (body: Record<string, unknown> = { authorizationCode: CODE }) =>
    ctx.signIn("apple-sub-1", body);

  it("trades the code for a refresh token and stores it encrypted", async () => {
    const session = await signIn();

    expect(ctx.appleTokens.exchanges).toEqual([{ code: CODE, clientId: TEST_AUDIENCE }]);
    const sealed = (await stored())!;
    expect(sealed).toMatch(/^v1\./);
    expect(sealed).not.toContain(refreshTokenFor(CODE));
    expect(sealed).not.toContain(CODE);
    const opened = ctx.secrets.decrypt(sealed, `member:${session.member.id}:apple_refresh_token`);
    expect(JSON.parse(opened)).toEqual({
      refreshToken: refreshTokenFor(CODE),
      clientId: TEST_AUDIENCE,
    });
  });

  it("never sends the refresh token, the code or the stored value back to the app", async () => {
    await signIn();
    // The second sign-in reads a member row that already holds a stored value.
    const session = await signIn({ authorizationCode: "c.second-code" });
    const sync = await request("GET", "/api/sync", { token: session.token });

    const sent = JSON.stringify([session, sync.body]);
    expect(sent).not.toContain(refreshTokenFor(CODE));
    expect(sent).not.toContain(refreshTokenFor("c.second-code"));
    expect(sent).not.toContain("c.second-code");
    expect(sent).not.toContain((await stored())!);
    expect(sent).not.toMatch(/refreshToken|appleRefresh|v1\./i);
  });

  it("asks Apple for nothing when the app sends no code", async () => {
    const session = await signIn({});

    expect(session.token).toBeDefined();
    expect(ctx.appleTokens.exchanges).toEqual([]);
    expect(await stored()).toBeNull();
  });

  it("replaces the stored token on a later sign-in, without revoking the first", async () => {
    // Revoking any token ends the user's whole authorization for the app, so it must not happen
    // at sign-in.
    await signIn({ authorizationCode: "c.first" });
    const first = await stored();

    const again = await signIn({ authorizationCode: "c.second" });

    const sealed = (await stored())!;
    expect(sealed).not.toBe(first);
    const opened = ctx.secrets.decrypt(sealed, `member:${again.member.id}:apple_refresh_token`);
    expect(JSON.parse(opened).refreshToken).toBe(refreshTokenFor("c.second"));
    expect(ctx.appleTokens.revokes).toEqual([]);
  });

  it("keeps the stored token when a later sign-in sends no code", async () => {
    await signIn({ authorizationCode: "c.first" });
    const first = await stored();

    await signIn({});

    expect(await stored()).toBe(first);
  });

  describe("still signs in, and stores nothing", () => {
    it("when the server has no Apple key", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ctx.useDeps({ appleTokens: undefined });

      const session = await signIn();

      expect(session.token).toBeDefined();
      expect(session.created).toBe(true);
      expect(await stored()).toBeNull();
      expect(warn).toHaveBeenCalledOnce();
      expect(logged(warn)).toContain("APPLE_TEAM_ID");
      expect(logged(warn)).not.toContain(CODE);
    });

    it("when the server has no encryption key, and then does not ask Apple at all", async () => {
      // A token that cannot be stored could never be revoked, so none is made.
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ctx.useDeps({ secrets: undefined });

      const session = await signIn();

      expect(session.token).toBeDefined();
      expect(ctx.appleTokens.exchanges).toEqual([]);
      expect(await stored()).toBeNull();
      expect(warn).toHaveBeenCalledOnce();
      expect(logged(warn)).toContain("ENCRYPTION_KEY");
      expect(logged(warn)).not.toContain(CODE);
    });

    it("when Apple refuses the code", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ctx.appleTokens.failExchange = true;

      const session = await signIn();

      expect(session.token).toBeDefined();
      expect(ctx.appleTokens.exchanges).toHaveLength(1);
      expect(await stored()).toBeNull();
      expect(warn).toHaveBeenCalledOnce();
      expect(logged(warn)).toContain("invalid_grant");
      expect(logged(warn)).not.toContain(CODE);
      expect((await request("GET", "/api/sync", { token: session.token })).status).toBe(200);
    });

    it("when the Apple call throws something unexpected", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ctx.useDeps({
        appleTokens: {
          exchangeCode: () => Promise.reject(new Error(`boom with ${CODE} inside`)),
          revoke: () => Promise.resolve(),
        },
      });

      const session = await signIn();

      expect(session.token).toBeDefined();
      expect(await stored()).toBeNull();
      expect(logged(warn)).not.toContain(CODE);
    });
  });

  describe("when a fresh token cannot be kept", () => {
    it("gives it straight back to Apple if the account was deleted during the exchange", async () => {
      // Otherwise the token would be neither stored nor revoked, and could never be revoked.
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ctx.appleTokens.onExchange = async () => {
        await ctx.db.delete(family);
      };

      const session = await signIn();

      expect(session.token).toBeDefined();
      expect(await countRows(ctx.db)).toMatchObject({ family: 0, member: 0 });
      expect(ctx.appleTokens.revokes).toEqual([
        { refreshToken: refreshTokenFor(CODE), clientId: TEST_AUDIENCE },
      ]);
      expect(warn).toHaveBeenCalledOnce();
      expect(logged(warn)).toContain("the account no longer exists");
      expect(logged(warn)).not.toContain(CODE);
      expect(logged(warn)).not.toContain(refreshTokenFor(CODE));
    });

    it("still signs in when that revoke fails too", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ctx.appleTokens.onExchange = async () => {
        await ctx.db.delete(family);
      };
      ctx.appleTokens.failRevoke = true;

      const session = await signIn();

      expect(session.token).toBeDefined();
      expect(ctx.appleTokens.revokes).toHaveLength(1);
      expect(logged(warn)).not.toContain(refreshTokenFor(CODE));
    });

    it("does not revoke if storing failed while the account is alive", async () => {
      // Revoking would end the authorization of a user who is signed in, and would also spoil
      // a token stored at an earlier sign-in. The next sign-in stores a new one.
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ctx.useDeps({
        secrets: {
          encrypt: () => {
            throw new Error(`cannot seal ${refreshTokenFor(CODE)}`);
          },
          decrypt: ctx.secrets.decrypt,
        },
      });

      const session = await signIn();

      expect(session.token).toBeDefined();
      expect(await stored()).toBeNull();
      expect(ctx.appleTokens.revokes).toEqual([]);
      expect(warn).toHaveBeenCalledOnce();
      expect(logged(warn)).toContain("could not be stored");
      expect(logged(warn)).not.toContain("the code exchange failed");
      expect(logged(warn)).not.toContain(refreshTokenFor(CODE));
    });
  });

  it("keeps an older stored token when a new exchange fails", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => {});
    await signIn({ authorizationCode: "c.first" });
    const first = await stored();
    ctx.appleTokens.failExchange = true;

    await signIn({ authorizationCode: "c.second" });

    expect(await stored()).toBe(first);
  });

  it.each([
    ["a code that is not text", { authorizationCode: 12345 }],
    ["an empty code", { authorizationCode: "" }],
    ["a code longer than 4096 characters", { authorizationCode: "c".repeat(4097) }],
  ])("answers 400 for %s and signs nobody in", async (_name, body) => {
    const identityToken = await ctx.apple.token();

    const res = await request("POST", "/api/auth/apple", { body: { identityToken, ...body } });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
    expect(res.body.error.message).toContain("authorizationCode");
    expect(await countRows(ctx.db)).toMatchObject({ family: 0, member: 0 });
    expect(ctx.appleTokens.exchanges).toEqual([]);
  });

  it("accepts a code of 4096 characters", async () => {
    const session = await signIn({ authorizationCode: "c".repeat(4096) });

    expect(session.token).toBeDefined();
    expect(await stored()).not.toBeNull();
  });

  it("uses the nonce and the code together", async () => {
    const identityToken = await ctx.apple.token({ nonce: "raw-nonce" });

    const res = await request("POST", "/api/auth/apple", {
      body: { identityToken, nonce: "raw-nonce", authorizationCode: CODE },
    });

    expect(res.status).toBe(200);
    expect(ctx.appleTokens.exchanges).toEqual([{ code: CODE, clientId: TEST_AUDIENCE }]);
  });

  it("does not ask Apple when the identity token is refused", async () => {
    const identityToken = await ctx.apple.token({ aud: "com.other.app" });

    const res = await request("POST", "/api/auth/apple", {
      body: { identityToken, authorizationCode: CODE },
    });

    expect(res.status).toBe(401);
    expect(ctx.appleTokens.exchanges).toEqual([]);
  });
});

describe("DELETE /api/account: revoking the Apple authorization", () => {
  const ctx = setupApi();

  afterEach(() => {
    vi.restoreAllMocks();
  });

  const remove = (token: string) => request("DELETE", "/api/account", { token });
  const allGone = async () =>
    expect(await countRows(ctx.db)).toMatchObject({ family: 0, member: 0, baby: 0, device: 0 });

  it("revokes the stored refresh token, and only then removes the data", async () => {
    const session = await ctx.signIn("apple-sub-1", { authorizationCode: CODE });
    let rowsAtRevoke: Record<string, number> | undefined;
    ctx.appleTokens.onRevoke = async () => {
      rowsAtRevoke = await countRows(ctx.db);
    };

    const res = await remove(session.token);

    expect(res.status).toBe(204);
    expect(ctx.appleTokens.revokes).toEqual([
      { refreshToken: refreshTokenFor(CODE), clientId: TEST_AUDIENCE },
    ]);
    expect(rowsAtRevoke).toMatchObject({ family: 1, member: 1, baby: 1, device: 1 });
    await allGone();
  });

  it("still deletes the account when Apple refuses the revoke", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const session = await ctx.signIn("apple-sub-1", { authorizationCode: CODE });
    ctx.appleTokens.failRevoke = true;

    const res = await remove(session.token);

    expect(res.status).toBe(204);
    expect(ctx.appleTokens.revokes).toHaveLength(1);
    await allGone();
    expect(warn).toHaveBeenCalledOnce();
    expect(JSON.stringify(warn.mock.calls)).toContain("revoke");
    expect(JSON.stringify(warn.mock.calls)).not.toContain(refreshTokenFor(CODE));
    expect((await request("GET", "/api/sync", { token: session.token })).status).toBe(401);
  });

  it("still deletes the account when the Apple call throws something unexpected", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const session = await ctx.signIn("apple-sub-1", { authorizationCode: CODE });
    ctx.useDeps({
      appleTokens: {
        exchangeCode: () => Promise.reject(new Error("unused")),
        revoke: (token) => Promise.reject(new Error(`boom with ${token} inside`)),
      },
    });

    const res = await remove(session.token);

    expect(res.status).toBe(204);
    await allGone();
    expect(JSON.stringify(warn.mock.calls)).not.toContain(refreshTokenFor(CODE));
  });

  it("goes on to the next member when one revoke fails", async () => {
    // One member per family today. This pins the rule for when a family has more.
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const session = await ctx.signIn("apple-sub-1", { authorizationCode: CODE });
    const [second] = await ctx.db
      .insert(member)
      .values({ familyId: session.family.id, appleSub: "apple-sub-2" })
      .returning();
    await ctx.db
      .update(member)
      .set({
        appleRefreshTokenEncrypted: ctx.secrets.encrypt(
          JSON.stringify({ refreshToken: "r.second-member", clientId: TEST_AUDIENCE }),
          `member:${second!.id}:apple_refresh_token`,
        ),
      })
      .where(eq(member.id, second!.id));
    let calls = 0;
    ctx.appleTokens.onRevoke = async () => {
      calls += 1;
      if (calls === 1) throw new Error("the first revoke fails");
    };

    const res = await remove(session.token);

    expect(res.status).toBe(204);
    expect(ctx.appleTokens.revokes.map((r) => r.refreshToken).sort()).toEqual(
      [refreshTokenFor(CODE), "r.second-member"].sort(),
    );
    expect(warn).toHaveBeenCalledOnce();
    await allGone();
  });

  it("asks Apple for nothing when no refresh token is stored", async () => {
    const session = await ctx.signIn("apple-sub-1");

    const res = await remove(session.token);

    expect(res.status).toBe(204);
    expect(ctx.appleTokens.revokes).toEqual([]);
    await allGone();
  });

  it("still deletes the account when the Apple key is gone since sign-in", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const session = await ctx.signIn("apple-sub-1", { authorizationCode: CODE });
    ctx.useDeps({ appleTokens: undefined });

    const res = await remove(session.token);

    expect(res.status).toBe(204);
    await allGone();
    expect(warn).toHaveBeenCalledOnce();
    expect(JSON.stringify(warn.mock.calls)).not.toContain(refreshTokenFor(CODE));
  });

  it.each([
    ["is gone", undefined],
    ["has changed", createSecretBox(Buffer.alloc(32, 9))],
  ])(
    "still deletes the account when the encryption key %s since sign-in",
    async (_name, secrets) => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      const session = await ctx.signIn("apple-sub-1", { authorizationCode: CODE });
      ctx.useDeps({ secrets });

      const res = await remove(session.token);

      expect(res.status).toBe(204);
      expect(ctx.appleTokens.revokes).toEqual([]);
      await allGone();
      expect(warn).toHaveBeenCalledOnce();
    },
  );

  it("revokes only the tokens of the family that is deleted", async () => {
    const leave = await ctx.signIn("sub-leave", { authorizationCode: "c.leave" });
    const keep = await ctx.signIn("sub-keep", { authorizationCode: "c.keep" });

    await remove(leave.token);

    expect(ctx.appleTokens.revokes).toEqual([
      { refreshToken: refreshTokenFor("c.leave"), clientId: TEST_AUDIENCE },
    ]);
    const rows = await ctx.db.select().from(member);
    expect(rows).toHaveLength(1);
    expect(rows[0]!.id).toBe(keep.member.id);
    expect(rows[0]!.appleRefreshTokenEncrypted).not.toBeNull();
  });

  it("does not revoke on sign out", async () => {
    const session = await ctx.signIn("apple-sub-1", { authorizationCode: CODE });

    await request("POST", "/api/auth/signout", { token: session.token });

    expect(ctx.appleTokens.revokes).toEqual([]);
    expect((await ctx.db.select().from(member))[0]!.appleRefreshTokenEncrypted).not.toBeNull();
  });
});
