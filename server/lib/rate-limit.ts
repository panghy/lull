/**
 * Lightweight in-memory sliding-window rate limiter using the server's clock (`getDeps().now()`).
 *
 * Designed for low-volume sensitive endpoints (caregiver invite creation, preview, and accept).
 * Bounds map size so long-lived instances never leak memory.
 */
import { getDeps } from "./deps";
import { HttpError } from "./http";

const MAX_BUCKETS = 10_000;

const globalForRateLimit = globalThis as typeof globalThis & {
  __lullRateLimitBuckets?: Map<string, number[]>;
};
const buckets = (globalForRateLimit.__lullRateLimitBuckets ??= new Map<string, number[]>());

function pruneBuckets(nowMs: number, maxWindowMs: number): void {
  if (buckets.size <= MAX_BUCKETS) return;
  for (const [key, stamps] of buckets) {
    const fresh = stamps.filter((ts) => nowMs - ts < maxWindowMs && ts <= nowMs);
    if (fresh.length === 0) buckets.delete(key);
    else buckets.set(key, fresh);
  }
}

/** Extracts a coarse client IP identifier from proxy headers, falling back to `"unknown"`. */
export function clientIp(request: Request): string {
  const forwarded = request.headers.get("x-forwarded-for");
  if (forwarded) {
    const first = forwarded.split(",")[0]?.trim();
    if (first) return first.slice(0, 128);
  }
  const realIp = request.headers.get("x-real-ip")?.trim();
  if (realIp) return realIp.slice(0, 128);
  return "unknown";
}

/**
 * Records one attempt for `key` within `windowMs`. Throws `429 rate_limited` with a
 * `Retry-After` header (in whole seconds) when `limit` is exceeded.
 */
export function enforceRateLimit(key: string, limit: number, windowMs: number): void {
  const nowMs = getDeps().now().getTime();
  pruneBuckets(nowMs, windowMs);
  const existing = buckets.get(key) ?? [];
  const active = existing.filter((ts) => nowMs - ts < windowMs && ts <= nowMs);
  if (active.length >= limit) {
    const oldest = active[0]!;
    const retryAfterSec = Math.max(1, Math.ceil((oldest + windowMs - nowMs) / 1000));
    buckets.set(key, active);
    throw new HttpError(
      429,
      "rate_limited",
      "Too many requests. Try again in a moment.",
      {},
      { "retry-after": String(retryAfterSec) },
    );
  }
  active.push(nowMs);
  buckets.set(key, active);
}

/** Test-only hook to clear all rate-limit buckets between test cases. */
export function resetRateLimitsForTests(): void {
  buckets.clear();
}
