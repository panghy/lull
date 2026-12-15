/**
 * Settings (spec 5.2, MVP cut E11): the family's OpenRouter key, model and reasoning level.
 *
 * The key is stored sealed (lib/crypto.ts) and never sent back: the app sees "sk-or-…abcd".
 */
import { eq } from "drizzle-orm";
import { z } from "zod";

import { findFamily } from "./account";
import { requireOwner, type Session } from "./auth/session";
import { resolveEntitlement } from "./billing/entitlement";
import { isManagedTier } from "./billing/products";
import type { Db } from "./db/client";
import { family, type ReasoningLevel } from "./db/schema";
import { getDeps } from "./deps";
import { HttpError, unauthorized } from "./http";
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
  })
  .refine((fields) => fields.model !== undefined || fields.reasoning !== undefined, {
    message: "send model or reasoning",
  });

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
  if (isManagedTier(entitlement.tier)) {
    // Managed tiers omit/null BYOK-only fields and never call openrouter.keyInfo() / creditsLeftUsd(),
    // even if a preserved openrouterKeyEncrypted exists from a prior BYOK subscription.
    return {
      model: null,
      reasoning: null,
      todayCostUsd: null,
      shortlist: [] as { id: string; name: string }[],
      hasOpenRouterKey: row.openrouterKeyEncrypted !== null,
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
  if (isManagedTier(entitlement.tier)) {
    throw new HttpError(
      403,
      "managed_tier_fixed_model",
      "Lull automatically selects and upgrades the AI model on your current plan.",
    );
  }
  // The model the family already has may be sent again (onboarding sends the model and the
  // reasoning level together), also when OpenRouter has dropped it or it has no tools.
  const chosen = (await findFamily(db, familyId)).model;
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
  const changes = {
    ...(patch.model === undefined || followsDefault ? {} : { model: patch.model }),
    ...(patch.reasoning === undefined ? {} : { reasoningLevel: patch.reasoning }),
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
  }
  return settingsJson(db, familyId, now);
}

/** Checks a key with OpenRouter, then stores it sealed (owner only). Nothing is stored for a refused key. */
export async function saveKey(db: Db, session: Session, rawKey: string, now: Date) {
  await requireOwner(db, session);
  const { familyId } = session;
  const entitlement = await resolveEntitlement(db, familyId, now);
  if (isManagedTier(entitlement.tier) && !entitlement.isPendingByokDowngrade) {
    throw new HttpError(
      403,
      "managed_tier_no_byok_key",
      "Your current plan includes managed AI and does not use a personal OpenRouter key.",
    );
  }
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
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, familyId))
      .for("no key update");
    if (!fam) throw unauthorized();
    await requireOwner(tx, session);
    await tx
      .update(family)
      .set({ openrouterKeyEncrypted: secrets.encrypt(key, keyContext(familyId)) })
      .where(eq(family.id, familyId));
  });
  return settingsJson(db, familyId, now, { creditLeftUsd });
}
