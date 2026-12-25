const LEGACY_VERIFY_FULL_SSLMODES = new Set(["require", "prefer", "verify-ca"]);

/**
 * Normalizes Postgres connection strings so `pg` does not emit deprecation warnings for legacy
 * `sslmode` aliases (`require`, `prefer`, `verify-ca`) when neither `uselibpqcompat=true` nor a
 * custom `sslrootcert` is configured. Never throws and never logs any database URL.
 */
export function normalizeDatabaseUrl(raw) {
  let url;
  try {
    url = new URL(raw);
  } catch {
    return raw;
  }

  if (url.searchParams.get("uselibpqcompat")?.toLowerCase() === "true") {
    return raw;
  }

  const sslrootcert = url.searchParams.get("sslrootcert");
  if (sslrootcert !== null && sslrootcert.trim() !== "") {
    return raw;
  }

  const sslmode = url.searchParams.get("sslmode")?.toLowerCase();
  if (!sslmode || !LEGACY_VERIFY_FULL_SSLMODES.has(sslmode)) {
    return raw;
  }

  url.searchParams.set("sslmode", "verify-full");
  return url.toString();
}
