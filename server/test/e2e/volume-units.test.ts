/**
 * LUL-34 Part 1 (Server): Family-level, owner-only `volume_unit` ("ml" | "oz")
 * across auth bootstrap, PATCH/GET /api/settings (CISO Edit #2), GET /api/sync
 * (including Watch allowlist), caregiver invites, planner context/prompt/tools/totals
 * (CISO Edit #4), and historical chat_message immutability.
 */
import { randomUUID } from "node:crypto";

import { asc, eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { chatMessage, event as eventTable, family } from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import { volumeUnitPrompt } from "@/lib/planner/prompt";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const liveActivitySync = vi.hoisted(() => vi.fn());
vi.mock("@/lib/live-activities/sync", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/live-activities/sync")>()),
  scheduleLiveActivitySync: liveActivitySync,
}));

describe("LUL-34 volume units (server)", () => {
  const ctx = setupApi();

  const getSettings = (token: string) => request("GET", "/api/settings", { token });
  const patchSettings = (token: string, body: unknown) =>
    request("PATCH", "/api/settings", { token, body });
  const sync = (token: string) => request("GET", "/api/sync", { token });
  const chat = (token: string, text: string) =>
    request("POST", "/api/chat", { token, body: { text } });

  async function addCaregiver(ownerToken: string, sub = "apple-caregiver-vol") {
    const inviteRes = await request("POST", "/api/invites", { token: ownerToken });
    expect(inviteRes.status).toBe(201);
    const caregiver = await ctx.signIn(sub, { displayName: "Sam" });
    const acceptRes = await request("POST", `/api/invites/${inviteRes.body.invite.token}/accept`, {
      token: caregiver.token,
      body: {},
    });
    expect(acceptRes.status).toBe(200);
    return { caregiver, acceptRes };
  }

  async function pairWatch(ownerToken: string) {
    const res = await request("POST", "/api/device/watch", {
      token: ownerToken,
      body: { appBuild: "1.1 (38)" },
    });
    expect(res.status).toBe(201);
    return res.body as { token: string; device: { id: string } };
  }

  describe("POST /api/auth/apple initial default & returning sign-in invariance", () => {
    it("initializes volumeUnit only for brand-new families and ignores it on returning sign-in", async () => {
      const us = await ctx.signIn("apple-us-new", {
        timeZone: "America/New_York",
        volumeUnit: "oz",
      });
      expect(us.created).toBe(true);
      expect(us.family.volumeUnit).toBe("oz");

      // Returning sign-in with "ml" MUST NOT flip the existing family.
      const usReturning = await ctx.signIn("apple-us-new", {
        timeZone: "Europe/Paris",
        volumeUnit: "ml",
      });
      expect(usReturning.created).toBe(false);
      expect(usReturning.family.volumeUnit).toBe("oz");

      // Brand-new family without volumeUnit defaults to "ml".
      const eu = await ctx.signIn("apple-eu-new", { timeZone: "Europe/Amsterdam" });
      expect(eu.created).toBe(true);
      expect(eu.family.volumeUnit).toBe("ml");

      // Returning sign-in with "oz" MUST NOT flip an existing "ml" family.
      const euReturning = await ctx.signIn("apple-eu-new", { volumeUnit: "oz" });
      expect(euReturning.created).toBe(false);
      expect(euReturning.family.volumeUnit).toBe("ml");

      // Invalid volumeUnit rejected with 400.
      const identityToken = await ctx.apple.token({ sub: "apple-bad-unit" });
      const bad = await request("POST", "/api/auth/apple", {
        body: { identityToken, volumeUnit: "cups" },
      });
      expect(bad.status).toBe(400);
      expect(bad.body.error.code).toBe("invalid_request");
    });
  });

  describe("PATCH /api/settings AuthZ, strict schema, all tiers & both settingsJson branches (CISO Edit #2)", () => {
    it("blocks Watch tokens (403 watch_scope_forbidden) and non-owner caregivers (403 owner_required)", async () => {
      const owner = await ctx.signInReady({ sub: "owner-authz", tier: "standard", key: false });
      const watch = await pairWatch(owner.token);
      const { caregiver, acceptRes } = await addCaregiver(owner.token, "caregiver-authz");
      expect(acceptRes.body.family.volumeUnit).toBe("ml");

      const watchRes = await patchSettings(watch.token, { volumeUnit: "oz" });
      expect(watchRes.status).toBe(403);
      expect(watchRes.body.error.code).toBe("watch_scope_forbidden");

      const caregiverRes = await patchSettings(caregiver.token, { volumeUnit: "oz" });
      expect(caregiverRes.status).toBe(403);
      expect(caregiverRes.body.error.code).toBe("owner_required");

      const [rowDb] = await ctx.db.select().from(family).where(eq(family.id, owner.family.id));
      expect(rowDb!.volumeUnit).toBe("ml");
    });

    it("keeps z.strictObject on settingsPatchSchema and rejects unknown keys or invalid units", async () => {
      const owner = await ctx.signIn("owner-strict");

      const extraKey = await patchSettings(owner.token, { volumeUnit: "oz", role: "owner" });
      expect(extraKey.status).toBe(400);
      expect(extraKey.body.error.code).toBe("invalid_request");

      const invalidUnit = await patchSettings(owner.token, { volumeUnit: "fl_oz" });
      expect(invalidUnit.status).toBe(400);
      expect(invalidUnit.body.error.code).toBe("invalid_request");
    });

    it("allows owners on Free, Standard (managed), Pro (managed), Standard+BYOK, and BYOK tiers to toggle volumeUnit and returns it in BOTH settingsJson branches", async () => {
      const tiers = [
        { sub: "owner-free", tier: "free" as const, key: false, managedBranch: false },
        { sub: "owner-standard", tier: "standard" as const, key: false, managedBranch: true },
        { sub: "owner-pro", tier: "pro" as const, key: false, managedBranch: true },
        { sub: "owner-byok", tier: "byok" as const, key: true, managedBranch: false },
      ];

      for (const spec of tiers) {
        const owner = await ctx.signInReady({ sub: spec.sub, tier: spec.tier, key: spec.key });

        const initial = await getSettings(owner.token);
        expect(initial.status, spec.sub).toBe(200);
        expect(initial.body.volumeUnit, spec.sub).toBe("ml");
        expect(initial.body.model === null, spec.sub).toBe(spec.managedBranch);

        const toOz = await patchSettings(owner.token, { volumeUnit: "oz" });
        expect(toOz.status, spec.sub).toBe(200);
        expect(toOz.body.volumeUnit, spec.sub).toBe("oz");
        expect(toOz.body.model === null, spec.sub).toBe(spec.managedBranch);

        const toMl = await patchSettings(owner.token, { volumeUnit: "ml" });
        expect(toMl.status, spec.sub).toBe(200);
        expect(toMl.body.volumeUnit, spec.sub).toBe("ml");
      }

      // Managed tier with optional BYOK enabled (second settingsJson branch).
      const optByok = await ctx.signInReady({ sub: "owner-std-byok", tier: "standard", key: false });
      expect((await patchSettings(optByok.token, { preferByok: true })).status).toBe(200);
      const res = await patchSettings(optByok.token, { volumeUnit: "oz" });
      expect(res.status).toBe(200);
      expect(res.body).toMatchObject({ preferByok: true, volumeUnit: "oz" });
      expect(res.body.model).not.toBeNull();
    });

    it("refreshes every baby's Live Activity when the unit changes, and only then (S1)", async () => {
      const owner = await ctx.signInReady({ sub: "owner-la-sync", tier: "standard", key: false });
      liveActivitySync.mockClear();
      expect((await patchSettings(owner.token, { preferByok: false })).status).toBe(200);
      expect(liveActivitySync).not.toHaveBeenCalled();
      expect((await patchSettings(owner.token, { volumeUnit: "oz" })).status).toBe(200);
      expect(liveActivitySync).toHaveBeenCalledTimes(1);
      expect(liveActivitySync.mock.calls[0]?.[0]).toBe(owner.baby.id);
    });

    it("converges across caregiver GET /api/sync, invite acceptance, and Watch allowlist", async () => {
      const owner = await ctx.signInReady({ sub: "owner-sync", tier: "standard", key: false });
      const watch = await pairWatch(owner.token);

      expect((await patchSettings(owner.token, { volumeUnit: "oz" })).status).toBe(200);

      // New caregiver accepting invite immediately receives volumeUnit: "oz".
      const { caregiver, acceptRes } = await addCaregiver(owner.token, "caregiver-sync");
      expect(acceptRes.body.family.volumeUnit).toBe("oz");

      // Caregiver sync receives volumeUnit: "oz".
      const cgSync = await sync(caregiver.token);
      expect(cgSync.status).toBe(200);
      expect(cgSync.body.family.volumeUnit).toBe("oz");

      // Watch sync receives STRICT allowlist { id, timeZone, volumeUnit }.
      const watchSync = await sync(watch.token);
      expect(watchSync.status).toBe(200);
      expect(Object.keys(watchSync.body.family).sort()).toEqual(["id", "timeZone", "volumeUnit"]);
      expect(watchSync.body.family).toEqual({
        id: owner.family.id,
        timeZone: owner.family.timeZone,
        volumeUnit: "oz",
      });

      // Switching back to ml converges everywhere.
      expect((await patchSettings(owner.token, { volumeUnit: "ml" })).status).toBe(200);
      expect((await sync(caregiver.token)).body.family.volumeUnit).toBe("ml");
      expect((await sync(watch.token)).body.family.volumeUnit).toBe("ml");
    });
  });

  describe("Planner, tools, totals, post-snap clamp & chat immutability", () => {
    it("gives oz families oz summaries, oz context, oz tool results, snapped+clamped planned volumes, and oz prompt directive while keeping SYSTEM_PROMPT invariant", async () => {
      const mlFam = await ctx.signInReady({ sub: "planner-ml", tier: "byok" });
      const ozFam = await ctx.signInReady({ sub: "planner-oz", tier: "byok" });
      expect((await patchSettings(ozFam.token, { volumeUnit: "oz" })).status).toBe(200);

      ctx.setNow(utc("14:00"));
      // Seed 2 prior-week bottles (4–5 days ago, outside today/24h/66h, inside 7d) to satisfy the
      // LUL-137 3-bottles-in-7d gate alongside today's 4 oz bottle.
      await ctx.db.insert(eventTable).values(
        [4, 5].map((daysAgo) => {
          const ts = new Date(utc("10:00", -daysAgo));
          return {
            id: randomUUID(),
            babyId: ozFam.baby.id,
            type: "feed_bottle" as const,
            startAt: ts,
            payload: { milk: "formula", offeredMl: 148, takenMl: 118 },
            updatedAt: ts,
            rev: 0,
          };
        }),
      );
      // Seed night sleep, morning naps (so wake window is in bounds), and a 4 oz (118 ml) bottle.
      ctx.openrouter.script(say("Looks good."));
      await push(ozFam.token, [
        event("sleep", at("19:30", -1), {}, at("06:30")),
        event("sleep", at("08:15"), {}, at("09:30")),
        event("sleep", at("11:15"), {}, at("12:45")),
        event("feed_bottle", at("07:00"), { milk: "formula", offeredMl: 148, takenMl: 118 }),
      ]);

      // Verify trigger line and context sent to model on the event turn.
      const triggerCall = ctx.openrouter.chats.at(-1)!;
      expect(messageText(triggerCall.body.messages[1]!.content)).toContain(volumeUnitPrompt("oz"));
      const triggerText = messageText(triggerCall.last.content);
      expect(triggerText).toContain("bottle 4 oz at 07:00");
      const jsonStart = triggerText.indexOf("{");
      const jsonEnd = triggerText.indexOf("\n\nTrigger:");
      const parsedCtx = JSON.parse(triggerText.slice(jsonStart, jsonEnd));
      expect(parsedCtx.volumeUnit).toBe("oz");
      expect(parsedCtx.today.summarySoFar).toMatchObject({
        bottleMl: 118,
        bottleOz: 4,
        bottleVolume: "4 oz",
      });
      const bottleCtx = parsedCtx.eventsLast24h.find((e: any) => e.type === "feed_bottle");
      expect(bottleCtx.payload).toMatchObject({
        takenMl: 118,
        takenOz: 4,
        taken: "4 oz",
        offeredMl: 148,
        offeredOz: 5,
        offered: "5 oz",
      });

      // Run a chat turn that calls get_events, get_daily_summaries, and update_plan (with both a
      // regular 120-135 ml bottle and a 500 ml upper-bound bottle to exercise CISO Edit #4 clamp).
      ctx.openrouter.script(
        calls(
          tool("get_events", { from: at("00:00"), to: at("14:00"), types: ["feed_bottle"] }),
          tool("get_daily_summaries", { fromDate: "2026-12-08", toDate: "2026-12-08" }),
          plan([
            row("nap-2", "nap", at("14:15"), at("14:30"), at("14:45"), "Afternoon nap.", {
              durationMin: 60,
            }),
            row(
              "feed-2",
              "feed",
              at("15:30"),
              at("15:45"),
              at("16:00"),
              "Around 4 to 4.5 oz after waking.",
              {
                method: "bottle",
                volumeMl: { min: 120, max: 135 },
              },
            ),
            row(
              "feed-max",
              "feed",
              at("18:00"),
              at("18:15"),
              at("18:30"),
              "Upper-bound test feed.",
              {
                method: "bottle",
                volumeMl: { min: 480, max: 500 },
              },
            ),
            row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime.", {
              durationMin: 660,
            }),
          ]),
        ),
        say("Next bottle is about 4 to 4.5 oz around 3:45.\nSuggest: Log a 4 oz bottle"),
      );
      const chatRes = await chat(ozFam.token, "How much should the next bottle be?");
      expect(chatRes.status).toBe(200);

      // Inspect the tool results sent back to the model in step 2.
      const step2Call = ctx.openrouter.chats.at(-1)!;
      const toolResults = step2Call.body.messages
        .filter((m: any) => m.role === "tool")
        .map((m: any) => JSON.parse(m.content));

      const eventsRes = toolResults.find((r: any) => Array.isArray(r.events));
      expect(eventsRes.events[0].payload).toMatchObject({
        takenMl: 118,
        takenOz: 4,
        taken: "4 oz",
      });

      const summariesRes = toolResults.find((r: any) => Array.isArray(r.days));
      expect(summariesRes.days[0]).toMatchObject({
        bottleMl: 118,
        bottleOz: 4,
        bottleVolume: "4 oz",
      });

      const planRes = toolResults.find((r: any) => r.saved === true);
      expect(planRes.totals.calendarDay.feeds.bottle).toMatchObject({
        loggedMl: 118,
        loggedOz: 4,
        loggedVolume: "4 oz",
        plannedMlRange: { min: 591, max: 633 },
        plannedOzRange: { min: 20, max: 21.4 },
        plannedVolume: "20–21.4 oz",
      });

      // Verify persisted plan rows have snapped 0.5 oz values and 500 ml clamped <= 500.
      const synced = await sync(ozFam.token);
      const savedFeed2 = synced.body.update.plan.rows.find((r: any) => r.id === "feed-2");
      const savedFeedMax = synced.body.update.plan.rows.find((r: any) => r.id === "feed-max");
      expect(savedFeed2.volumeMl).toEqual({ min: 118, max: 133 });
      expect(savedFeedMax.volumeMl).toEqual({ min: 473, max: 500 });

      // Cross-family SYSTEM_PROMPT (`messages[0]`) remains byte-identical between ml and oz families.
      ctx.openrouter.script(say("Next nap around 2:30.\nSuggest: How is today going?"));
      await chat(mlFam.token, "When is the next nap?");
      const mlCall = ctx.openrouter.chats.at(-1)!;
      expect(JSON.stringify(mlCall.body.messages[0])).toBe(
        JSON.stringify(triggerCall.body.messages[0]),
      );
      expect(messageText(mlCall.body.messages[1]!.content)).toContain(volumeUnitPrompt("ml"));
    });

    it("never rewrites or mutates historical chat_message rows when volumeUnit changes", async () => {
      const owner = await ctx.signInReady({ sub: "owner-immutable-chat", tier: "byok" });
      ctx.setNow(utc("11:00"));

      ctx.openrouter.script(
        calls(
          tool("log_event", {
            type: "feed_bottle",
            startAt: at("10:45"),
            payload: { milk: "formula", takenMl: 120 },
          }),
          reply("Logged 120 ml."),
        ),
        say("Logged Milo's 120 ml bottle.\nSuggest: When is the next nap?"),
      );
      const res = await chat(owner.token, "Milo just had a 120 ml bottle at 10:45");
      expect(res.status).toBe(200);

      const before = await ctx.db
        .select()
        .from(chatMessage)
        .where(eq(chatMessage.babyId, owner.baby.id))
        .orderBy(asc(chatMessage.seq));
      expect(before.length).toBeGreaterThan(0);
      expect(JSON.stringify(before)).toContain("120 ml");

      // Owner flips family volumeUnit to "oz" and back to "ml".
      expect((await patchSettings(owner.token, { volumeUnit: "oz" })).status).toBe(200);

      const after = await ctx.db
        .select()
        .from(chatMessage)
        .where(eq(chatMessage.babyId, owner.baby.id))
        .orderBy(asc(chatMessage.seq));
      expect(after).toEqual(before);
    });
  });
});
