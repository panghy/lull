/**
 * Normalizes Postgres connection strings so `pg` does not emit deprecation warnings for legacy
 * `sslmode` aliases (`require`, `prefer`, `verify-ca`) when neither `uselibpqcompat=true` nor a
 * custom `sslrootcert` is configured.
 */
export declare function normalizeDatabaseUrl(raw: string): string;
