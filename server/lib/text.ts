/**
 * Postgres cannot store a NUL character in text or jsonb, and jsonb also refuses half of a
 * surrogate pair. Such input is checked here and refused with a clear answer, instead of
 * failing in the database with a 500.
 */
export const UNSTORABLE_TEXT = "must not contain a NUL character or a broken Unicode character";

export function isStorableText(value: string): boolean {
  return !value.includes("\u0000") && value.isWellFormed();
}

/**
 * Looks through a JSON value for a text or field name Postgres cannot store.
 * Returns where it is ("extra.0.deep"), or undefined when all is fine.
 */
export function findUnstorableText(value: unknown, path = ""): string | undefined {
  if (typeof value === "string") return isStorableText(value) ? undefined : path;
  if (Array.isArray(value)) {
    for (const [index, item] of value.entries()) {
      const found = findUnstorableText(item, join(path, String(index)));
      if (found !== undefined) return found;
    }
    return undefined;
  }
  if (value && typeof value === "object") {
    for (const [key, item] of Object.entries(value)) {
      if (!isStorableText(key)) return join(path, "(field name)");
      const found = findUnstorableText(item, join(path, key));
      if (found !== undefined) return found;
    }
  }
  return undefined;
}

function join(path: string, part: string): string {
  return path === "" ? part : `${path}.${part}`;
}
