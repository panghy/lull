import type { baby, device, event, family, member } from "./db/schema";

/** How rows look in API responses. Keep these in step with the tables in server/README.md. */

export function familyJson(
  row: typeof family.$inferSelect,
  options: { managed?: boolean } = {},
) {
  return {
    id: row.id,
    timeZone: row.timeZone,
    volumeUnit: row.volumeUnit,
    model: options.managed ? null : row.model,
    reasoningLevel: options.managed ? null : row.reasoningLevel,
    /** The key itself never leaves the server. */
    hasOpenRouterKey: row.openrouterKeyEncrypted !== null,
    /** Owner opt-in (Standard / Pro) to the family's own OpenRouter key. */
    preferByok: row.preferByok,
  };
}

export function memberJson(row: typeof member.$inferSelect) {
  return { id: row.id, displayName: row.displayName, role: row.role };
}

/** Caller's own member representation: adds private per-caregiver feed prep preferences. */
export function selfMemberJson(row: typeof member.$inferSelect) {
  return {
    id: row.id,
    displayName: row.displayName,
    role: row.role,
    feedPrepEnabled: row.feedPrepEnabled,
    feedPrepLeadMin: row.feedPrepLeadMin,
  };
}

export function deviceJson(row: typeof device.$inferSelect) {
  return {
    id: row.id,
    platform: row.platform,
    appBuild: row.appBuild,
    toolManifest: row.toolManifest,
    apnsToken: row.apnsToken,
    apnsEnvironment: row.apnsEnvironment,
  };
}

export function babyJson(row: typeof baby.$inferSelect) {
  return {
    id: row.id,
    name: row.name,
    /** "he", "she" or "they"; null while the parent has not chosen. */
    pronoun: row.pronoun,
    birthDate: row.birthDate,
    dueDate: row.dueDate,
    feedingTypes: row.feedingTypes,
    /** "open" (willing if helpful), "off" (don't plan), or null (unset). */
    dreamFeed: row.dreamFeed,
    /** Stable palette slot (0–7), assigned at creation and never shifted when siblings are removed. */
    colorIndex: row.colorIndex,
  };
}

export type EventRow = typeof event.$inferSelect;

export function eventJson(row: EventRow) {
  return {
    id: row.id,
    babyId: row.babyId,
    memberId: row.memberId,
    type: row.type,
    startAt: row.startAt.toISOString(),
    endAt: row.endAt?.toISOString() ?? null,
    payload: row.payload,
    source: row.source,
    rev: row.rev,
    createdAt: row.createdAt.toISOString(),
    updatedAt: row.updatedAt.toISOString(),
    deletedAt: row.deletedAt?.toISOString() ?? null,
    ...(row.plannedRow ? { plannedRow: row.plannedRow } : {}),
    // LUL-112: the server closed this sleep when a new one started; the end is a guess. Also
    // in `payload.endedBy`, where it is stored. Absent on every other event.
    ...(row.type === "sleep" && row.endAt !== null && row.payload.endedBy === "auto"
      ? { endedBy: "auto" as const }
      : {}),
  };
}
