import { randomBytes } from "node:crypto";

import { afterEach, describe, expect, it, vi } from "vitest";

import { createSecretBox, SecretBoxError, secretBoxFromEnv } from "./crypto";

const KEY = Buffer.alloc(32, 7);
const CONTEXT = "member:1:apple_refresh_token";

describe("secret box (AES-256-GCM)", () => {
  const box = createSecretBox(KEY);

  it("gives back what was encrypted", () => {
    const sealed = box.encrypt("r.abc-123 — ünïcode", CONTEXT);

    expect(box.decrypt(sealed, CONTEXT)).toBe("r.abc-123 — ünïcode");
  });

  it("does not show the secret, and never gives the same text twice", () => {
    const one = box.encrypt("the-refresh-token", CONTEXT);
    const two = box.encrypt("the-refresh-token", CONTEXT);

    expect(one).not.toContain("the-refresh-token");
    expect(one).not.toContain(Buffer.from("the-refresh-token").toString("base64url"));
    expect(one).not.toBe(two);
    expect(one).toMatch(/^v1\.[A-Za-z0-9_-]{16}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{22}$/);
  });

  it("refuses a value that was changed", () => {
    const sealed = box.encrypt("the-refresh-token", CONTEXT);
    const parts = sealed.split(".");
    const flipped = Buffer.from(parts[2]!, "base64url");
    flipped[0] = flipped[0]! ^ 1;
    parts[2] = flipped.toString("base64url");

    expect(() => box.decrypt(parts.join("."), CONTEXT)).toThrow(SecretBoxError);
  });

  it.each([4, 8, 12, 15])("refuses a value whose check tag was cut to %i bytes", (bytes) => {
    // AES-GCM accepts short tags unless told not to, and a short tag is easy to forge.
    const parts = box.encrypt("the-refresh-token", CONTEXT).split(".");
    parts[3] = Buffer.from(parts[3]!, "base64url").subarray(0, bytes).toString("base64url");

    expect(() => box.decrypt(parts.join("."), CONTEXT)).toThrow(SecretBoxError);
  });

  it("refuses a value moved to another row or column", () => {
    const sealed = box.encrypt("the-refresh-token", CONTEXT);

    expect(() => box.decrypt(sealed, "member:2:apple_refresh_token")).toThrow(SecretBoxError);
    expect(() => box.decrypt(sealed, "family:1:openrouter_key")).toThrow(SecretBoxError);
  });

  it("refuses a value made with another key", () => {
    const sealed = createSecretBox(randomBytes(32)).encrypt("the-refresh-token", CONTEXT);

    expect(() => box.decrypt(sealed, CONTEXT)).toThrow(SecretBoxError);
  });

  it.each(["", "plain text", "v2.a.b.c", "v1.only.three", "v1.!!.??.**"])(
    "refuses %j, which is not a sealed value",
    (value) => {
      expect(() => box.decrypt(value, CONTEXT)).toThrow(SecretBoxError);
    },
  );

  it("never puts the secret or the key in an error", () => {
    const sealed = box.encrypt("the-refresh-token", CONTEXT);
    let message = "";
    try {
      box.decrypt(sealed, "other");
    } catch (error) {
      message = String(error);
    }

    expect(message).not.toBe("");
    expect(message).not.toContain("the-refresh-token");
    expect(message).not.toContain(KEY.toString("base64"));
  });

  it("needs a key of exactly 32 bytes", () => {
    expect(() => createSecretBox(Buffer.alloc(16))).toThrow(/32 bytes/);
  });
});

describe("secretBoxFromEnv", () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("is absent when ENCRYPTION_KEY is not set", () => {
    expect(secretBoxFromEnv(undefined)).toBeUndefined();
    expect(secretBoxFromEnv("  ")).toBeUndefined();
  });

  it.each([
    ["base64", KEY.toString("base64")],
    ["base64url", KEY.toString("base64url")],
    ["hex", KEY.toString("hex")],
  ])("reads a 32-byte key written as %s", (_name, value) => {
    const fromEnv = secretBoxFromEnv(value)!;

    expect(fromEnv.decrypt(createSecretBox(KEY).encrypt("x", CONTEXT), CONTEXT)).toBe("x");
  });

  it("is absent, and says why without showing the value, when the key is malformed", () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});

    expect(secretBoxFromEnv("not-a-key")).toBeUndefined();
    expect(secretBoxFromEnv(Buffer.alloc(16, 1).toString("base64"))).toBeUndefined();

    expect(log).toHaveBeenCalledTimes(2);
    expect(JSON.stringify(log.mock.calls)).toContain("ENCRYPTION_KEY");
    expect(JSON.stringify(log.mock.calls)).not.toContain("not-a-key");
  });
});
