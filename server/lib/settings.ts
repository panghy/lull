/**
 * Settings (spec 5.2, MVP cut E11): the family's OpenRouter key, model and reasoning level.
 *
 * The key is stored sealed (lib/crypto.ts) and never sent back: the app sees "sk-or-…abcd".
 */
import { eq } from "drizzle-orm";
import { z } from "zod";

import { findFamily } from "./account";
import { requireOwner, type Session } from "./auth/session";
import { resolveEntitlement, type ResolvedEntitlement } from "./billing/entitlement";
import { isManagedTier } from "./billing/products";
import { usesByokExecution } from "./billing/routing";
import type { Db } from "./db/client";
import { baby, family, type ReasoningLevel } from "./db/schema";
import { getDeps } from "./deps";
import { HttpError, unauthorized } from "./http";
import { scheduleLiveActivitySync } from "./live-activities/sync";
import { todayCostUsd } from "./llm/calls";
import {
  defaultModel,
  droppedModels,
  listedModel,
  modelListKnown,
  refreshModelsIfStale,
  SHORTLIST,
} from "./llm/models";
import { OpenRouterError } from "./llm/openrouter";
import { VOLUME_UNITS } from "./planner/volume";
import { isStorableText, UNSTORABLE_TEXT } from "./text";

export const REASONING_LEVELS = [
  "off",
  "low",
  "medium",
  "high",
] as const satisfies readonly ReasoningLevel[];

export const settingsPatchSchema = z
  .strictObject({
    model: z.string().trim().min(1).max(200).refine(isStorableText, UNSTORABLE_TEXT).optional(),
    reasoning: z.enum(REASONING_LEVELS).optional(),
    /** Owner opt-in (Standard / Pro) to the family's own OpenRouter key. */
    preferByok: z.boolean().optional(),
    /** Family-level bottle/feed display unit ("ml" or "oz"). */
    volumeUnit: z.enum(VOLUME_UNITS).optional(),
  })
  .refine(
    (fields) =>
      fields.model !== undefined ||
      fields.reasoning !== undefined ||
      fields.preferByok !== undefined ||
      fields.volumeUnit !== undefined,
    { message: "send model, reasoning, preferByok or volumeUnit" },
  );

export const keyBodySchema = z.strictObject({ key: z.string() });

/** The place a family's key is sealed for. A sealed key cannot be moved to another family. */
export const keyContext = (familyId: string) => `family:${familyId}:openrouter_key`;

/** "sk-or-…abcd": the only form of the key the app ever sees. */
export function maskKey(key: string): string {
  return `sk-or-…${key.slice(-4)}`;
}

/** The family's key, or undefined when none is stored or it cannot be opened. */
export function openFamilyKey(row: typeof family.$inferSelect): string | undefined {
  if (!row.openrouterKeyEncrypted) return undefined;
  const secrets = getDeps().secrets;
  if (!secrets) {
    console.error("a family has an OpenRouter key but the server has no ENCRYPTION_KEY");
    return undefined;
  }
  try {
    return secrets.decrypt(row.openrouterKeyEncrypted, keyContext(row.id));
  } catch (error) {
    console.error("a stored OpenRouter key could not be opened", (error as Error).message);
    return undefined;
  }
}

async function creditLeft(key: string): Promise<number | undefined> {
  const { openrouter } = getDeps();
  try {
    const info = await openrouter.keyInfo(key);
    const left = info.limitRemainingUsd ?? (await openrouter.creditsLeftUsd(key));
    return left ?? undefined;
  } catch (error) {
    if (error instanceof OpenRouterError) return undefined;
    throw error;
  }
}

/** The Settings answer. `creditLeftUsd` is passed in when the caller already knows it. */
export async function settingsJson(
  db: Db,
  familyId: string,
  now: Date,
  known?: { creditLeftUsd: number | undefined },
) {
  const [row, entitlement] = await Promise.all([
    findFamily(db, familyId),
    resolveEntitlement(db, familyId, now),
  ]);
  if (isManagedTier(entitlement.tier) && !row.preferByok) {
    // Managed tiers on Lull's included AI omit/null BYOK-only fields and never call
    // openrouter.keyInfo() / creditsLeftUsd(), even if a preserved openrouterKeyEncrypted exists
    // from a prior BYOK subscription or was pre-saved for a pending BYOK downgrade.
    return {
      model: null,
      reasoning: null,
      todayCostUsd: null,
      shortlist: [] as { id: string; name: string }[],
      hasOpenRouterKey: row.openrouterKeyEncrypted !== null,
      preferByok: false,
      volumeUnit: row.volumeUnit,
    };
  }
  const key = openFamilyKey(row);
  await refreshModelsIfStale(db, getDeps().openrouter, now);
  const model = row.model ?? (await defaultModel(db));
  // The model as OpenRouter lists it now. Without any copy of the list nothing is known.
  const hasCopy = await modelListKnown(db);
  const listed = hasCopy ? await listedModel(db, model) : undefined;
  const dropped = await droppedModels(
    db,
    SHORTLIST.map((entry) => entry.id),
  );
  const credit = known ? known.creditLeftUsd : key ? await creditLeft(key) : undefined;
  return {
    ...(key ? { keyMasked: maskKey(key) } : {}),
    ...(credit === undefined ? {} : { creditLeftUsd: Math.round(credit * 10_000) / 10_000 }),
    model,
    reasoning: row.reasoningLevel,
    todayCostUsd: await todayCostUsd(db, familyId, row.timeZone, now),
    // A model OpenRouter no longer lists cannot plan, whatever its old row says about tools.
    ...(!hasCopy
      ? {}
      : listed
        ? {
            ...(listed.supportsTools === null ? {} : { toolSupport: listed.supportsTools }),
            modelListed: true,
          }
        : { toolSupport: false, modelListed: false }),
    // The id and the name only, as before; `GET /api/models` has the full rows. A recommended
    // model that OpenRouter has dropped, or lists without tools, is left out: choosing it
    // would be refused.
    shortlist: SHORTLIST.filter((entry) => !dropped.includes(entry.id)).map(({ id, name }) => ({
      id,
      name,
    })),
    // Optional BYOK on Standard / Pro; false on the BYOK tier, whose plan always uses the key.
    preferByok: isManagedTier(entitlement.tier) && row.preferByok,
    ...(isManagedTier(entitlement.tier) ? { hasOpenRouterKey: key !== undefined } : {}),
    volumeUnit: row.volumeUnit,
  };
}

export async function patchSettings(
  db: Db,
  session: Session,
  patch: z.output<typeof settingsPatchSchema>,
  now: Date,
) {
  await requireOwner(db, session);
  const { familyId } = session;
  const entitlement = await resolveEntitlement(db, familyId, now);
  const row = await findFamily(db, familyId);
  if (patch.preferByok !== undefined) {
    if (!entitlement.isActive || entitlement.tier === "free") {
      throw new HttpError(
        403,
        "subscription_required",
        "Subscribe to Standard or Pro to use your own OpenRouter key.",
      );
    }
    if (!isManagedTier(entitlement.tier)) {
      throw new HttpError(
        400,
        "invalid_setting",
        "Your plan already uses your own OpenRouter key.",
      );
    }
  }
  const preferByok = patch.preferByok ?? row.preferByok;
  const changesModel = patch.model !== undefined || patch.reasoning !== undefined;
  if (changesModel && isManagedTier(entitlement.tier) && !usesByokExecution(entitlement, preferByok)) {
    throw new HttpError(
      403,
      "managed_tier_fixed_model",
      "Lull automatically selects and upgrades the AI model on your current plan.",
    );
  }
  // The model the family already has may be sent again (onboarding sends the model and the
  // reasoning level together), also when OpenRouter has dropped it or it has no tools.
  const chosen = row.model;
  const current = chosen ?? (await defaultModel(db));
  if (patch.model !== undefined && patch.model !== current) {
    await refreshModelsIfStale(db, getDeps().openrouter, now);
    // Any model OpenRouter lists now that can call tools is allowed (spec 5.2). A typo is not
    // a model, and the planner cannot work with a model that has no tools.
    const listed = await listedModel(db, patch.model);
    if ((await modelListKnown(db)) && !listed) {
      throw new HttpError(400, "unknown_model", "OpenRouter has no model with that id.");
    }
    if (listed?.supportsTools === false) {
      throw new HttpError(
        400,
        "model_without_tools",
        "This model cannot call tools, so Lull cannot plan with it. Choose another one.",
      );
    }
  }
  // A family that has not chosen and sends the default back has still not chosen (onboarding
  // sends the model it was shown): nothing is saved, so it goes on following the default
  // when OpenRouter drops that model.
  const followsDefault = chosen === null && patch.model === current;
  const changes: Partial<typeof family.$inferInsert> = {
    ...(patch.model === undefined || followsDefault ? {} : { model: patch.model }),
    ...(patch.reasoning === undefined ? {} : { reasoningLevel: patch.reasoning }),
    ...(patch.preferByok === undefined ? {} : { preferByok: patch.preferByok }),
    ...(patch.volumeUnit === undefined ? {} : { volumeUnit: patch.volumeUnit }),
    // Turning optional BYOK off leaves no idle key at rest, except one pre-saved for a pending
    // BYOK downgrade, which the family needs at renewal.
    ...(patch.preferByok === false && !entitlement.isPendingByokDowngrade
      ? { openrouterKeyEncrypted: null }
      : {}),
  };
  if (Object.keys(changes).length > 0) {
    await db.transaction(async (tx) => {
      const [fam] = await tx
        .select({ id: family.id })
        .from(family)
        .where(eq(family.id, familyId))
        .for("no key update");
      if (!fam) throw unauthorized();
      await requireOwner(tx, session);
      await tx.update(family).set(changes).where(eq(family.id, familyId));
    });
    if (changes.volumeUnit !== undefined) {
      // every caregiver's Lock Screen shows the new unit now, not at the next event (best effort)
      try {
        const babies = await db.select({ id: baby.id }).from(baby).where(eq(baby.familyId, familyId));
        for (const row of babies) {
          scheduleLiveActivitySync(row.id, { priority: 5, syncJobs: false, allowStart: false });
        }
      } catch {
        // the unit is saved; the activities catch up on the next event
      }
    }
  }
  return settingsJson(db, familyId, now);
}

/** Checks a key with OpenRouter, then stores it sealed (owner only). Nothing is stored for a refused key. */
export async function saveKey(db: Db, session: Session, rawKey: string, now: Date) {
  await requireOwner(db, session);
  const { familyId } = session;
  const entitlement = await resolveEntitlement(db, familyId, now);
  const { preferByok } = await findFamily(db, familyId);
  if (!mayHoldKey(entitlement, preferByok)) throw managedTierNoKey();
  const key = rawKey.trim();
  if (key.length < 20 || key.length > 300 || /\s/.test(key) || !isStorableText(key)) {
    throw new HttpError(400, "invalid_key", "That does not look like an OpenRouter key.");
  }
  const { secrets, openrouter } = getDeps();
  if (!secrets) {
    throw new HttpError(
      503,
      "encryption_unavailable",
      "The server cannot store keys yet. Its ENCRYPTION_KEY is not set.",
    );
  }

  let creditLeftUsd: number | undefined;
  try {
    const info = await openrouter.keyInfo(key);
    creditLeftUsd = info.limitRemainingUsd ?? (await openrouter.creditsLeftUsd(key)) ?? undefined;
  } catch (error) {
    if (!(error instanceof OpenRouterError)) throw error;
    if (error.kind === "invalid_key") {
      throw new HttpError(400, "invalid_key", "OpenRouter does not accept this key.");
    }
    throw new HttpError(
      503,
      "openrouter_unavailable",
      "OpenRouter could not be reached to check the key. Try again.",
    );
  }

  await db.transaction(async (tx) => {
    const [fam] = await tx
      .select({ id: family.id, preferByok: family.preferByok })
      .from(family)
      .where(eq(family.id, familyId))
      .for("no key update");
    if (!fam) throw unauthorized();
    await requireOwner(tx, session);
    // Checked again under the lock: optional BYOK may have been turned off (and the key deleted)
    // while OpenRouter was checking this key. Storing it then would leave an idle key at rest.
    const lockedEntitlement = await resolveEntitlement(tx, familyId, now);
    if (!mayHoldKey(lockedEntitlement, fam.preferByok)) throw managedTierNoKey();
    await tx
      .update(family)
      .set({ openrouterKeyEncrypted: secrets.encrypt(key, keyContext(familyId)) })
      .where(eq(family.id, familyId));
  });
  return settingsJson(db, familyId, now, { creditLeftUsd });
}

/**
 * Whether the family may store an OpenRouter key: any plan that is not managed, a managed plan
 * renewing into BYOK (the key is pre-saved for renewal), or a managed plan with optional BYOK on.
 */
function mayHoldKey(entitlement: ResolvedEntitlement, preferByok: boolean): boolean {
  return !isManagedTier(entitlement.tier) || entitlement.isPendingByokDowngrade || preferByok;
}

function managedTierNoKey(): HttpError {
  return new HttpError(
    403,
    "managed_tier_no_byok_key",
    "Your current plan includes managed AI and does not use a personal OpenRouter key.",
  );
}

/**
 * Removes the family's OpenRouter key and turns optional BYOK off in one locked update (owner
 * only), so no idle key stays at rest. A Standard / Pro family goes back to Lull's included AI.
 */
export async function deleteKey(db: Db, session: Session, now: Date) {
  await requireOwner(db, session);
  const { familyId } = session;
  await db.transaction(async (tx) => {
    const [fam] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, familyId))
      .for("no key update");
    if (!fam) throw unauthorized();
    await requireOwner(tx, session);
    await tx
      .update(family)
      .set({ openrouterKeyEncrypted: null, preferByok: false })
      .where(eq(family.id, familyId));
  });
  return settingsJson(db, familyId, now);
}
