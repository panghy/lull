import { createHash, randomBytes } from "node:crypto";

import { and, eq, lt, sql } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import { device, member, type DevicePlatform, type MemberRole } from "../db/schema";
import { capsOf, LULL_CAPS_HEADER, OPEN_SLEEP_ASK_CAP } from "../events/open-sleep";
import { getDeps } from "../deps";
import {
  hourCycleOf,
  hourCycleSent,
  LULL_HOUR_CYCLE_HEADER,
  type HourCycle,
} from "../hour-cycle";
import { HttpError, ownerRequired, route, unauthorized } from "../http";

/**
 * Device tokens are opaque: a prefix and 32 random bytes. The server stores only the
 * SHA-256, so a database leak does not leak sessions. Deleting the Device row ends the
 * session at once.
 */
export const DEVICE_TOKEN_PREFIX = "lull_dt_";
/** Optional header naming the sending device (registered device id or APNs push token). */
export const LULL_DEVICE_HEADER = "x-lull-device";
/** Optional header selecting which baby a baby-scoped request targets. */
export const LULL_BABY_HEADER = "x-lull-baby";
/** Optional header marking Lock Screen LiveActivityIntent mutations (`commit` or `undo`). */
export const LULL_WIDGET_ACTION_HEADER = "x-lull-widget-action";
export type WidgetAction = "commit" | "undo";
const DEVICE_TOKEN_PATTERN = /^lull_dt_[A-Za-z0-9_-]{43}$/;
const LAST_SEEN_STEP_MS = 3_600_000;

export interface Session {
  deviceId: string;
  memberId: string;
  familyId: string;
  role: MemberRole;
  /** "watch" for a token minted by an iPhone for its paired Apple Watch (least-privilege scope). */
  platform: DevicePlatform;
  /** Value of `X-Lull-Device`, when present (registered device id or APNs push token). */
  deviceHeader?: string;
  /** Value of `X-Lull-Baby`, when present (target baby UUID). */
  babyHeader?: string;
  /** Value of `X-Lull-Widget-Action`, when `commit` or `undo`. */
  widgetAction?: WidgetAction;
  /** `X-Lull-Hour-Cycle` (LUL-75): how the app writes a clock; "h12" when not sent (older apps). */
  hourCycle?: HourCycle;
  /**
   * `X-Lull-Caps` lists `open-sleep-ask` (LUL-112): this build asks the parent itself when a
   * sleep is started while one is open. Absent for older builds, widgets and the Watch.
   */
  openSleepAsk?: boolean;
}

export function newDeviceToken(): { token: string; tokenHash: string } {
  const token = DEVICE_TOKEN_PREFIX + randomBytes(32).toString("base64url");
  return { token, tokenHash: hashDeviceToken(token) };
}

export function hashDeviceToken(token: string): string {
  return createHash("sha256").update(token).digest("hex");
}

/** Finds the signed-in device for `Authorization: Bearer <device token>`. Throws a 401. */
export async function authenticate(db: Db, request: Request, now: Date): Promise<Session> {
  const header = request.headers.get("authorization") ?? "";
  const [scheme, token, ...rest] = header.trim().split(/\s+/);
  if (scheme?.toLowerCase() !== "bearer" || !token || rest.length > 0) throw unauthorized();
  if (!DEVICE_TOKEN_PATTERN.test(token)) throw unauthorized();

  const [row] = await db
    .select({
      deviceId: device.id,
      memberId: member.id,
      familyId: member.familyId,
      role: member.role,
      platform: device.platform,
      lastSeenAt: device.lastSeenAt,
      hourCycle: device.hourCycle,
    })
    .from(device)
    .innerJoin(member, eq(member.id, device.memberId))
    .where(eq(device.tokenHash, hashDeviceToken(token)))
    .limit(1);
  if (!row) throw unauthorized();

  // Kept coarse on purpose: one small write an hour, not one per request.
  const stale = new Date(now.getTime() - LAST_SEEN_STEP_MS);
  if (row.lastSeenAt <= stale) {
    await db
      .update(device)
      .set({ lastSeenAt: now })
      .where(and(eq(device.id, row.deviceId), lt(device.lastSeenAt, now)));
  }

  // LUL-93: pushes to this device follow its 12/24-hour setting. One write when the setting
  // changes, none while it stays the same, and none for a request that names no cycle (older
  // apps, the Watch): that one never clears what the device said before.
  const hourCycleHeader = request.headers.get(LULL_HOUR_CYCLE_HEADER);
  const sentCycle = hourCycleSent(hourCycleHeader);
  if (sentCycle && sentCycle !== row.hourCycle) {
    // IS DISTINCT FROM: of a burst of parallel requests that all read the old value (the
    // first launch after the deploy), only the first one writes.
    await db
      .update(device)
      .set({ hourCycle: sentCycle })
      .where(
        and(eq(device.id, row.deviceId), sql`${device.hourCycle} IS DISTINCT FROM ${sentCycle}`),
      );
  }

  const rawDeviceHeader = request.headers.get(LULL_DEVICE_HEADER)?.trim();
  const deviceHeader = rawDeviceHeader ? rawDeviceHeader.slice(0, 256) : undefined;
  const rawBabyHeader = request.headers.get(LULL_BABY_HEADER)?.trim();
  const babyHeader = rawBabyHeader ? rawBabyHeader.slice(0, 128) : undefined;
  const rawWidgetAction = request.headers.get(LULL_WIDGET_ACTION_HEADER)?.trim().toLowerCase();
  const widgetAction: WidgetAction | undefined =
    rawWidgetAction === "commit" || rawWidgetAction === "undo" ? rawWidgetAction : undefined;
  return {
    deviceId: row.deviceId,
    memberId: row.memberId,
    familyId: row.familyId,
    role: row.role,
    platform: row.platform,
    ...(deviceHeader ? { deviceHeader } : {}),
    ...(babyHeader ? { babyHeader } : {}),
    ...(widgetAction ? { widgetAction } : {}),
    hourCycle: hourCycleOf(hourCycleHeader),
    ...(capsOf(request.headers.get(LULL_CAPS_HEADER)).has(OPEN_SLEEP_ASK_CAP)
      ? { openSleepAsk: true }
      : {}),
  };
}

/** Verifies the signed-in caller still belongs to the family and holds the `owner` role. */
export async function requireOwner(db: Db | Tx, session: Session): Promise<void> {
  const [caller] = await db
    .select({ id: member.id, role: member.role })
    .from(member)
    .where(and(eq(member.id, session.memberId), eq(member.familyId, session.familyId)))
    .limit(1);
  if (!caller) throw unauthorized();
  if (caller.role !== "owner") throw ownerRequired();
}

export interface AuthedContext {
  db: Db;
  session: Session;
  /** One "now" for the whole request. */
  now: Date;
}

export function watchScopeForbidden(): HttpError {
  return new HttpError(
    403,
    "watch_scope_forbidden",
    "This action must be performed on iPhone or iPad.",
  );
}

export interface AuthedRouteOptions {
  /**
   * Whether a paired Apple Watch token may call this route. Fail-closed: the default is
   * `false`, so every route a Watch should not reach (chat, settings, billing, account,
   * invites, export, debug) refuses it unless it opts in here.
   */
  allowWatch?: boolean;
}

/** A route that needs a signed-in device. */
export function authedRoute<P = Record<string, never>>(
  handler: (request: Request, context: AuthedContext, params: P) => Promise<Response>,
  options: AuthedRouteOptions = {},
) {
  return route<P>(async (request, params) => {
    const deps = getDeps();
    const now = deps.now();
    const db = deps.db;
    const session = await authenticate(db, request, now);
    if (session.platform === "watch" && options.allowWatch !== true) throw watchScopeForbidden();
    return handler(request, { db, session, now }, params);
  });
}
