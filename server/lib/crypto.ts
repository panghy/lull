/**
 * Encryption for secrets the server must be able to read back: the Apple refresh token of a
 * member, and later the family's OpenRouter key.
 *
 * AES-256-GCM with one master key from `ENCRYPTION_KEY`. Each value is bound to a context
 * ("member:<id>:apple_refresh_token"), so a stored value cannot be moved to another row or
 * column and still open. A sealed value is text: `v1.<iv>.<data>.<tag>`, each part base64url.
 */
import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";

const VERSION = "v1";
const IV_BYTES = 12;
const TAG_BYTES = 16;
const KEY_BYTES = 32;
const SEALED = /^v1\.([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]*)\.([A-Za-z0-9_-]+)$/;

/** A sealed value could not be opened. The message never holds the secret or the key. */
export class SecretBoxError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SecretBoxError";
  }
}

export interface SecretBox {
  /** Seals a secret for one place. `context` names that place and must be the same to open it. */
  encrypt(plaintext: string, context: string): string;
  /** Opens a sealed value. Throws `SecretBoxError` when it was changed, moved or made with another key. */
  decrypt(sealed: string, context: string): string;
}

export function createSecretBox(key: Buffer): SecretBox {
  if (key.length !== KEY_BYTES) throw new Error("the encryption key must be 32 bytes");

  return {
    encrypt(plaintext, context) {
      const iv = randomBytes(IV_BYTES);
      const cipher = createCipheriv("aes-256-gcm", key, iv, { authTagLength: TAG_BYTES });
      cipher.setAAD(Buffer.from(context, "utf8"));
      const data = Buffer.concat([cipher.update(plaintext, "utf8"), cipher.final()]);
      return [
        VERSION,
        ...[iv, data, cipher.getAuthTag()].map((part) => part.toString("base64url")),
      ].join(".");
    },

    decrypt(sealed, context) {
      const match = SEALED.exec(sealed);
      if (!match) throw new SecretBoxError("not a sealed value");
      const [iv, data, tag] = match.slice(1).map((part) => Buffer.from(part, "base64url"));
      if (iv!.length !== IV_BYTES || tag!.length !== TAG_BYTES) {
        throw new SecretBoxError("not a sealed value");
      }
      try {
        // The tag length is fixed here too: without it Node accepts a tag as short as 4 bytes.
        const decipher = createDecipheriv("aes-256-gcm", key, iv!, { authTagLength: TAG_BYTES });
        decipher.setAAD(Buffer.from(context, "utf8"));
        decipher.setAuthTag(tag!);
        return Buffer.concat([decipher.update(data!), decipher.final()]).toString("utf8");
      } catch {
        throw new SecretBoxError("the sealed value could not be opened");
      }
    },
  };
}

function decodeKey(value: string): Buffer | undefined {
  if (/^[0-9a-fA-F]{64}$/.test(value)) return Buffer.from(value, "hex");
  if (!/^[A-Za-z0-9+/_-]+={0,2}$/.test(value)) return undefined;
  const key = Buffer.from(value.replaceAll("-", "+").replaceAll("_", "/"), "base64");
  return key.length === KEY_BYTES ? key : undefined;
}

/**
 * The secret box for `ENCRYPTION_KEY`: 32 random bytes as base64 or hex
 * (`openssl rand -base64 32`). Absent when the variable is not set or is not such a key; the
 * server then stores no secrets.
 */
export function secretBoxFromEnv(value: string | undefined): SecretBox | undefined {
  const trimmed = value?.trim();
  if (!trimmed) return undefined;
  const key = decodeKey(trimmed);
  if (!key) {
    console.error(
      "ENCRYPTION_KEY is set but is not 32 bytes as base64 or hex. Secrets cannot be stored or read.",
    );
    return undefined;
  }
  return createSecretBox(key);
}

let fromEnv: { box: SecretBox | undefined } | undefined;

/** The secret box of this server, read once from the environment. */
export function getDefaultSecretBox(): SecretBox | undefined {
  fromEnv ??= { box: secretBoxFromEnv(process.env.ENCRYPTION_KEY) };
  return fromEnv.box;
}
