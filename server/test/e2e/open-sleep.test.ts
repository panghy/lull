/**
 * LUL-112 (server half): starting a sleep while the same baby has an open sleep.
 *
 * - A build that sends `X-Lull-Caps: open-sleep-ask` is refused with `409 open_sleep` and
 *   nothing is saved: the app asks the parent when the baby woke.
 * - Every other caller (older builds, widgets and App Intents, the Watch) is accepted, and the
 *   server closes the earlier sleep itself, marked `endedBy: "auto"`.
 */
import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { newDeviceToken } from "@/lib/auth/session";
import { device, event as eventTable, family, member, plan as planTable } from "@/lib/db/schema";
import { upsertEvents } from "@/lib/events/store";
import { referenceRow } from "@/lib/planner/age";
import { eventForModel } from "@/lib/planner/context";
import { eventJson, type EventRow } from "@/lib/serialize";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, plan, reply, row, TIME_ZONE, utc } from "../planner-helpers";

const CAP = { "x-lull-caps": "open-sleep-ask" };
const MINUTE = 60_000;
/** The payload of a sleep the server closed: the mark, and when the server set it. */
const AUTO = { endedBy: "auto", endedByAt: expect.any(String) };

/** The test baby is born on 2026-09-01: 98 days old on the scenario day ("3 months"). */
const AGE_DAYS = 98;
const NAP_TOP_MIN = referenceRow(AGE_DAYS).napLengthMin[1];
const NIGHT_TOP_MIN = referenceRow(AGE_DAYS).nightSleepHours[1] * 60;
const plusMin = (iso: string, minutes: number) =>
  new Date(Date.parse(iso) + minutes * MINUTE).toISOString();

function sleepStart(start: string, over: Record<string, unknown> = {}) {
  return { id: randomUUID(), type: "sleep", startAt: start, payload: {}, source: "tap", ...over };
}

describe("LUL-112: a sleep starts while one is open", () => {
  const ctx = setupApi();

  /** A family with a three-month-old and no planner (no key, no subscription). */
  const ready = () => ctx.signInReady({ key: false, tier: "free" });
  const push = (token: string, events: unknown[], headers: Record<string, string> = {}) =>
    request("POST", "/api/events", { token, body: { events }, headers });
  const patch = (
    token: string,
    id: string,
    body: unknown,
    headers: Record<string, string> = {},
  ) => request("PATCH", `/api/events/${id}`, { token, body, headers });
  const sleeps = async (): Promise<EventRow[]> =>
    (await ctx.db.select().from(eventTable).where(eq(eventTable.type, "sleep"))).sort(
      (a, b) => a.startAt.getTime() - b.startAt.getTime(),
    );
  const stored = async (id: string) =>
    (await ctx.db.select().from(eventTable).where(eq(eventTable.id, id)))[0]!;
  const familyRev = async () => (await ctx.db.select().from(family))[0]!.rev;
  const openCount = async () =>
    (await sleeps()).filter((row) => row.endAt === null && row.deletedAt === null).length;

  /** A second caregiver of the same family, with a phone of their own. */
  async function caregiver(familyId: string, displayName: string) {
    const [row] = await ctx.db
      .insert(member)
      .values({
        familyId,
        appleSub: `caregiver-${randomUUID()}`,
        displayName,
        role: "caregiver",
        createdAt: ctx.now(),
      })
      .returning();
    const { token, tokenHash } = newDeviceToken();
    await ctx.db.insert(device).values({
      memberId: row!.id,
      tokenHash,
      platform: "iphone",
      createdAt: ctx.now(),
      lastSeenAt: ctx.now(),
    });
    return { member: row!, token };
  }

  /** Saves a plan the way the planner would, without a model call. */
  async function savePlan(babyId: string, rows: unknown[]) {
    await ctx.db.insert(planTable).values({
      babyId,
      rows,
      trigger: "manual",
      status: "fresh",
      createdAt: ctx.now(),
    });
  }
  const bedtimeRow = () => ({
    id: "bedtime",
    kind: "bedtime",
    earliest: utc("19:15"),
    likely: utc("19:30"),
    latest: utc("19:45"),
    why: "Bedtime.",
    gradient: { canWakeFrom: utc("06:00", 1), shouldWakeBy: utc("07:00", 1), ladder: [] },
  });
  const napRow = () => ({
    id: "nap-3",
    kind: "nap",
    earliest: utc("14:00"),
    likely: utc("14:10"),
    latest: utc("14:30"),
    why: "Afternoon nap.",
    gradient: { shouldWakeBy: utc("15:40"), ladder: [] },
  });

  describe("an older build (no X-Lull-Caps)", () => {
    it("closes a nap forgotten for hours at the top of the age's nap length, not at the new start", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap]);

      ctx.setNow(utc("18:00"));
      const next = sleepStart(at("18:00"));
      const res = await push(session.token, [next]);

      expect(res.status, JSON.stringify(res.body)).toBe(200);
      expect(res.body.results).toMatchObject([{ id: next.id, status: "created" }]);
      const closed = await stored(nap.id);
      expect(NAP_TOP_MIN).toBe(120);
      expect(closed.endAt?.toISOString()).toBe(plusMin(utc("14:10"), NAP_TOP_MIN));
      expect(closed.endAt?.toISOString()).not.toBe(utc("18:00"));
      expect(closed.payload).toEqual(AUTO);
      // The new sleep is the one in progress, and carries no mark.
      const fresh = await stored(next.id);
      expect(fresh.endAt).toBeNull();
      expect(fresh.payload).toEqual({});
      expect(await openCount()).toBe(1);
      // The sender sees the sleep the server closed without waiting for a sync.
      expect(res.body.autoClosed).toMatchObject([
        { id: nap.id, endAt: plusMin(utc("14:10"), NAP_TOP_MIN), endedBy: "auto" },
      ]);
      expect(res.body.results[0].event).not.toHaveProperty("endedBy");
    });

    it("closes the nap at the new start when that comes before the cap", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap]);

      ctx.setNow(utc("14:40"));
      const res = await push(session.token, [sleepStart(at("14:40"))]);

      expect(res.status).toBe(200);
      const closed = await stored(nap.id);
      expect(closed.endAt?.toISOString()).toBe(utc("14:40"));
      expect(closed.payload).toEqual(AUTO);
      expect(await openCount()).toBe(1);
    });

    it("closes a night at its planned morning wake", async () => {
      const session = await ready();
      await savePlan(session.baby.id, [bedtimeRow()]);
      ctx.setNow(utc("19:30"));
      const night = sleepStart(at("19:30"));
      await push(session.token, [night]);

      ctx.setNow(utc("09:30", 1));
      const res = await push(session.token, [sleepStart(at("09:30", 1))]);

      expect(res.status).toBe(200);
      const closed = await stored(night.id);
      expect(closed.endAt?.toISOString()).toBe(utc("07:00", 1));
      expect(closed.payload.endedBy).toBe("auto");
      expect(await openCount()).toBe(1);
    });

    it("closes a night at the new start when that is before the planned morning wake", async () => {
      const session = await ready();
      await savePlan(session.baby.id, [bedtimeRow()]);
      ctx.setNow(utc("19:30"));
      const night = sleepStart(at("19:30"));
      await push(session.token, [night]);

      ctx.setNow(utc("05:10", 1));
      await push(session.token, [sleepStart(at("05:10", 1))]);

      expect((await stored(night.id)).endAt?.toISOString()).toBe(utc("05:10", 1));
    });

    it("closes a night with no plan at the top of the age's night length", async () => {
      const session = await ready();
      ctx.setNow(utc("19:40"));
      const night = sleepStart(at("19:40"));
      await push(session.token, [night]);

      ctx.setNow(utc("10:00", 1));
      await push(session.token, [sleepStart(at("10:00", 1))]);

      expect((await stored(night.id)).endAt?.toISOString()).toBe(
        plusMin(utc("19:40"), NIGHT_TOP_MIN),
      );
    });

    it("judges a forgotten afternoon nap by its start: a bedtime logged at 8:30 PM does not make it the night", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap]);

      ctx.setNow(utc("20:30"));
      await push(session.token, [sleepStart(at("20:30"))]);

      expect((await stored(nap.id)).endAt?.toISOString()).toBe(plusMin(utc("14:10"), NAP_TOP_MIN));
    });

    it("never ends a sleep before its start", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap]);

      // A back-dated open sleep that starts before the one in progress.
      ctx.setNow(utc("14:30"));
      const res = await push(session.token, [sleepStart(at("13:00"))]);

      expect(res.status).toBe(200);
      const closed = await stored(nap.id);
      expect(closed.endAt?.toISOString()).toBe(utc("14:10"));
      expect(closed.payload.endedBy).toBe("auto");
      expect(await openCount()).toBe(1);
    });

    it("treats an unknown caps token, the Watch and a widget intent as an older build", async () => {
      const session = await ready();
      const watch = await request("POST", "/api/device/watch", { token: session.token });
      expect(watch.status).toBe(201);
      const senders: { token: string; headers: Record<string, string>; source: string }[] = [
        { token: session.token, headers: { "x-lull-caps": "future-cap, other" }, source: "tap" },
        { token: watch.body.token, headers: {}, source: "watch" },
        { token: session.token, headers: { "x-lull-widget-action": "commit" }, source: "widget" },
      ];
      let minute = 10;
      ctx.setNow(utc("14:10"));
      let previous = sleepStart(at("14:10"));
      await push(session.token, [previous]);
      for (const sender of senders) {
        minute += 10;
        ctx.setNow(utc(`14:${minute}`));
        const next = sleepStart(at(`14:${minute}`), { source: sender.source });
        const res = await push(sender.token, [next], sender.headers);

        expect(res.status, `${sender.source}: ${JSON.stringify(res.body)}`).toBe(200);
        expect(res.body.results[0].status).toBe("created");
        const closed = await stored(previous.id);
        expect(closed.endAt?.toISOString()).toBe(utc(`14:${minute}`));
        expect(closed.payload.endedBy).toBe("auto");
        expect(await openCount()).toBe(1);
        previous = next;
      }
    });
  });

  describe("a new build (X-Lull-Caps: open-sleep-ask)", () => {
    it("refuses with 409 open_sleep, names the caregiver who started it, and saves nothing", async () => {
      const session = await ready();
      const sam = await caregiver(session.family.id, "Sam");
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      expect((await push(sam.token, [nap])).status).toBe(200);
      const revBefore = await familyRev();
      const before = await stored(nap.id);

      ctx.setNow(utc("18:00"));
      const res = await push(session.token, [sleepStart(at("18:00"))], CAP);

      expect(res.status).toBe(409);
      expect(res.body).toEqual({
        error: {
          code: "open_sleep",
          message: "A sleep is already in progress. End it before starting a new one.",
        },
        openSleep: {
          id: nap.id,
          start: utc("14:10"),
          isNight: false,
          expectedWakeAt: null,
          startedBy: { memberId: sam.member.id, name: "Sam" },
        },
      });
      expect(await sleeps()).toHaveLength(1);
      expect(await stored(nap.id)).toEqual(before);
      expect(await familyRev()).toBe(revBefore);
    });

    it("says it is the night, with the planned morning wake", async () => {
      const session = await ready();
      await savePlan(session.baby.id, [bedtimeRow()]);
      ctx.setNow(utc("19:30"));
      const night = sleepStart(at("19:30"));
      await push(session.token, [night]);

      ctx.setNow(utc("02:00", 1));
      const res = await push(session.token, [sleepStart(at("02:00", 1))], CAP);

      expect(res.status).toBe(409);
      expect(res.body).toEqual({
        error: {
          code: "open_sleep",
          message: "A sleep is already in progress. End it before starting a new one.",
        },
        openSleep: {
          id: night.id,
          start: utc("19:30"),
          isNight: true,
          expectedWakeAt: utc("07:00", 1),
          startedBy: { memberId: session.member.id, name: session.member.displayName ?? null },
        },
      });
      expect(await sleeps()).toHaveLength(1);
    });

    it("gives a nap's expected wake from the plan when there is one", async () => {
      const session = await ready();
      await savePlan(session.baby.id, [napRow()]);
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap]);

      ctx.setNow(utc("14:50"));
      const res = await push(session.token, [sleepStart(at("14:50"))], CAP);

      expect(res.status).toBe(409);
      expect(res.body.openSleep).toMatchObject({
        id: nap.id,
        isNight: false,
        expectedWakeAt: utc("15:40"),
      });
    });

    it("matches the cap in a list and in any letter case", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      await push(session.token, [sleepStart(at("14:10"))]);

      ctx.setNow(utc("14:40"));
      const res = await push(session.token, [sleepStart(at("14:40"))], {
        "x-lull-caps": "future-cap , Open-Sleep-ASK",
      });

      expect(res.status).toBe(409);
      expect(res.body.error.code).toBe("open_sleep");
    });

    it("refuses the whole push, and takes a push that ends the open sleep first", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap]);

      ctx.setNow(utc("15:30"));
      const bottle = {
        id: randomUUID(),
        type: "feed_bottle",
        startAt: at("15:20"),
        payload: { takenMl: 120 },
      };
      const refused = await push(session.token, [bottle, sleepStart(at("15:30"))], CAP);
      expect(refused.status).toBe(409);
      expect(await ctx.db.select().from(eventTable)).toHaveLength(1);

      const next = sleepStart(at("15:30"));
      const taken = await push(
        session.token,
        [{ ...nap, endAt: at("15:00"), updatedAt: utc("15:30") }, next],
        CAP,
      );
      expect(taken.status, JSON.stringify(taken.body)).toBe(200);
      expect(taken.body.results.map((r: any) => r.status)).toEqual(["updated", "created"]);
      expect(taken.body).not.toHaveProperty("autoClosed");
      const ended = await stored(nap.id);
      expect(ended.endAt?.toISOString()).toBe(utc("15:00"));
      expect(ended.payload).toEqual({});
    });

    it("answers a repeat of a stored open sleep as unchanged, not with a 409", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      expect((await push(session.token, [nap], CAP)).status).toBe(200);

      const again = await push(session.token, [nap], CAP);

      expect(again.status).toBe(200);
      expect(again.body.results[0].status).toBe("unchanged");
    });

    it('"woke earlier": the open sleep is ended, then the new one starts back to back', async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap], CAP);
      ctx.setNow(utc("18:00"));

      const early = await patch(session.token, nap.id, { endAt: at("14:00") }, CAP);
      expect(early.status).toBe(400);
      expect(early.body.error.message).toBe("endAt: must not be before startAt");
      expect((await stored(nap.id)).endAt).toBeNull();

      const ended = await patch(session.token, nap.id, { endAt: at("18:00") }, CAP);
      expect(ended.status).toBe(200);
      expect(ended.body.event).not.toHaveProperty("endedBy");
      const next = await push(session.token, [sleepStart(at("18:00"))], CAP);
      expect(next.status).toBe(200);
      expect(next.body.results[0].status).toBe("created");
      expect((await stored(nap.id)).payload).toEqual({});
      expect(await openCount()).toBe(1);
    });
  });

  describe("two phones at once", () => {
    it("older builds never leave two open sleeps", async () => {
      const session = await ready();
      const sam = await caregiver(session.family.id, "Sam");
      ctx.setNow(utc("14:10"));
      const mine = sleepStart(at("14:10"));
      const theirs = sleepStart(at("14:09"));

      const [a, b] = await Promise.all([
        push(session.token, [mine]),
        push(sam.token, [theirs]),
      ]);

      expect([a.status, b.status]).toEqual([200, 200]);
      const rows = await sleeps();
      expect(rows).toHaveLength(2);
      expect(rows.filter((row) => row.endAt === null)).toHaveLength(1);
      const closed = rows.find((row) => row.endAt !== null)!;
      expect(closed.payload.endedBy).toBe("auto");
      expect(closed.endAt!.getTime()).toBeGreaterThanOrEqual(closed.startAt.getTime());
    });

    it("new builds: one starts the sleep, the other gets the 409", async () => {
      const session = await ready();
      const sam = await caregiver(session.family.id, "Sam");
      ctx.setNow(utc("14:10"));

      const answers = await Promise.all([
        push(session.token, [sleepStart(at("14:10"))], CAP),
        push(sam.token, [sleepStart(at("14:09"))], CAP),
      ]);

      expect(answers.map((res) => res.status).sort()).toEqual([200, 409]);
      const rows = await sleeps();
      expect(rows).toHaveLength(1);
      const refused = answers.find((res) => res.status === 409)!;
      expect(refused.body).toMatchObject({
        error: { code: "open_sleep" },
        openSleep: { id: rows[0]!.id },
      });
    });

    it("a mixed burst on top of an open sleep still ends with one open sleep", async () => {
      const session = await ready();
      const sam = await caregiver(session.family.id, "Sam");
      ctx.setNow(utc("14:10"));
      await push(session.token, [sleepStart(at("14:10"))]);
      ctx.setNow(utc("16:00"));

      await Promise.all([
        push(session.token, [sleepStart(at("16:00"))]),
        push(sam.token, [sleepStart(at("15:59"))]),
        push(session.token, [sleepStart(at("15:58"))], CAP),
        push(sam.token, [sleepStart(at("15:57"))]),
      ]);

      expect(await openCount()).toBe(1);
    });
  });

  describe("nothing else changes", () => {
    it("ending and editing a sleep, a back-dated closed sleep, and feeds and diapers while asleep", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap], CAP);
      ctx.setNow(utc("15:00"));

      // A closed sleep earlier in the day is not a second open sleep.
      const morning = sleepStart(at("09:00"), { endAt: at("10:00") });
      const during = [
        morning,
        { id: randomUUID(), type: "feed_bottle", startAt: at("14:50"), payload: { takenMl: 90 } },
        { id: randomUUID(), type: "diaper", startAt: at("14:55"), payload: { kind: "wet" } },
      ];
      for (const headers of [CAP, {}]) {
        const res = await push(
          session.token,
          during.map((item) => ({ ...item, id: randomUUID() })),
          headers,
        );
        expect(res.status).toBe(200);
        expect(res.body.results.map((r: any) => r.status)).toEqual([
          "created",
          "created",
          "created",
        ]);
        expect(res.body).not.toHaveProperty("autoClosed");
      }
      expect((await stored(nap.id)).endAt).toBeNull();

      const moved = await patch(session.token, nap.id, { startAt: at("14:05") }, CAP);
      expect(moved.status).toBe(200);
      const ended = await patch(session.token, nap.id, { endAt: at("15:00") });
      expect(ended.status).toBe(200);
      expect(ended.body.event).toMatchObject({ endAt: utc("15:00"), payload: {} });
      expect(ended.body.event).not.toHaveProperty("endedBy");
      expect(await openCount()).toBe(0);
    });
  });

  describe("a write that re-opens a sleep while another is open", () => {
    const OPEN_SLEEP = { code: "open_sleep" };

    /** A sleep nobody ended, from 1:00 PM, and a way to re-open another sleep from 2:10 PM. */
    const paths: {
      name: string;
      prepare(token: string): Promise<{ id: string }>;
      reopen(token: string, id: string, headers: Record<string, string>): Promise<any>;
    }[] = [
      {
        name: "(a) PATCH endAt: null on a closed sleep",
        async prepare(token) {
          const target = sleepStart(at("14:10"), { endAt: at("14:40") });
          await push(token, [target]);
          return target;
        },
        reopen: (token, id, headers) => patch(token, id, { endAt: null }, headers),
      },
      {
        name: "(b) POST that restores a deleted open sleep",
        async prepare(token) {
          const target = sleepStart(at("14:10"));
          await push(token, [target]);
          await request("DELETE", `/api/events/${target.id}`, { token });
          return target;
        },
        reopen: (token, id, headers) =>
          push(token, [sleepStart(at("14:10"), { id, deletedAt: null })], headers),
      },
      {
        name: "(c) POST of a stored closed sleep with endAt: null",
        async prepare(token) {
          const target = sleepStart(at("14:10"), { endAt: at("14:40") });
          await push(token, [target]);
          return target;
        },
        reopen: (token, id, headers) =>
          push(token, [sleepStart(at("14:10"), { id, endAt: null })], headers),
      },
      {
        name: "(d) PATCH that turns a feed with no end into a sleep",
        async prepare(token) {
          const target = { id: randomUUID(), type: "feed_breast", startAt: at("14:10"), payload: {} };
          await push(token, [target]);
          return target;
        },
        reopen: (token, id, headers) => patch(token, id, { type: "sleep", payload: {} }, headers),
      },
    ];

    for (const path of paths) {
      it(`${path.name}: 409 with the cap, and nothing changes`, async () => {
        const session = await ready();
        ctx.setNow(utc("14:50"));
        const target = await path.prepare(session.token);
        const forgotten = sleepStart(at("13:00"));
        expect((await push(session.token, [forgotten])).body.results[0].status).toBe("created");
        const before = await stored(target.id);
        const revBefore = await familyRev();
        ctx.setNow(utc("15:00"));

        const res = await path.reopen(session.token, target.id, CAP);

        expect(res.status, JSON.stringify(res.body)).toBe(409);
        expect(res.body).toMatchObject({ error: OPEN_SLEEP, openSleep: { id: forgotten.id } });
        expect(await stored(target.id)).toEqual(before);
        expect((await stored(forgotten.id)).endAt).toBeNull();
        expect(await familyRev()).toBe(revBefore);
        expect(await openCount()).toBe(1);
      });

      it(`${path.name}: without the cap the other sleep is closed`, async () => {
        const session = await ready();
        ctx.setNow(utc("14:50"));
        const target = await path.prepare(session.token);
        const forgotten = sleepStart(at("13:00"));
        await push(session.token, [forgotten]);
        ctx.setNow(utc("15:00"));

        const res = await path.reopen(session.token, target.id, {});

        expect(res.status, JSON.stringify(res.body)).toBe(200);
        const reopened = await stored(target.id);
        expect(reopened).toMatchObject({ type: "sleep", endAt: null, deletedAt: null });
        const closed = await stored(forgotten.id);
        expect(closed.endAt?.toISOString()).toBe(utc("14:10"));
        expect(closed.payload.endedBy).toBe("auto");
        expect(res.body.autoClosed).toMatchObject([
          { id: forgotten.id, endAt: utc("14:10"), endedBy: "auto" },
        ]);
        expect(await openCount()).toBe(1);
      });
    }

    it("leaves a write alone that keeps an open sleep open, or re-opens the only sleep", async () => {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"));
      await push(session.token, [nap], CAP);
      ctx.setNow(utc("15:00"));

      const moved = await patch(session.token, nap.id, { startAt: at("14:05") }, CAP);
      expect(moved.status).toBe(200);
      await patch(session.token, nap.id, { endAt: at("15:00") }, CAP);
      const again = await patch(session.token, nap.id, { endAt: null }, CAP);
      expect(again.status).toBe(200);
      expect(again.body).not.toHaveProperty("autoClosed");
      expect(await openCount()).toBe(1);
    });
  });

  describe("the rule is judged on what the push leaves behind", () => {
    for (const [label, headers] of [
      ["with the cap", CAP],
      ["without the cap", {}],
    ] as const) {
      for (const [clock, endedAt] of [
        ["the same clock time", "15:00"],
        ["an older clock time", "14:59"],
      ] as const) {
        it(`${label}: [a new sleep, the same sleep ended with ${clock}] leaves the new sleep open`, async () => {
          const session = await ready();
          ctx.setNow(utc("14:10"));
          const open = sleepStart(at("14:10"));
          await push(session.token, [open]);
          ctx.setNow(utc("15:30"));
          const fresh = sleepStart(at("15:00"), { updatedAt: utc("15:00") });

          const res = await push(
            session.token,
            [fresh, { ...fresh, endAt: at("15:20"), updatedAt: utc(endedAt) }],
            headers,
          );

          if ("x-lull-caps" in headers) {
            expect(res.status, JSON.stringify(res.body)).toBe(409);
            expect(res.body).toMatchObject({
              error: { code: "open_sleep" },
              openSleep: { id: open.id },
            });
            expect(await sleeps()).toHaveLength(1);
            expect((await stored(open.id)).endAt).toBeNull();
          } else {
            expect(res.status).toBe(200);
            expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "stale"]);
            expect((await stored(fresh.id)).endAt).toBeNull();
            const closed = await stored(open.id);
            expect(closed.endAt?.toISOString()).toBe(utc("15:00"));
            expect(closed.payload).toEqual(AUTO);
          }
          expect(await openCount()).toBe(1);
        });
      }

      it(`${label}: a stored sleep opened again, then ended by a stale version, counts as open`, async () => {
        const session = await ready();
        ctx.setNow(utc("14:50"));
        const target = sleepStart(at("14:10"), { endAt: at("14:40"), updatedAt: utc("14:40") });
        const forgotten = sleepStart(at("13:00"));
        await push(session.token, [target, forgotten]);
        ctx.setNow(utc("15:00"));

        const res = await push(
          session.token,
          [
            { ...target, endAt: null, updatedAt: utc("14:58") },
            { ...target, endAt: at("14:40"), updatedAt: utc("14:57") },
          ],
          headers,
        );

        if ("x-lull-caps" in headers) {
          expect(res.status).toBe(409);
          expect((await stored(target.id)).endAt).not.toBeNull();
          expect((await stored(forgotten.id)).endAt).toBeNull();
        } else {
          expect(res.status).toBe(200);
          expect(res.body.results.map((r: any) => r.status)).toEqual(["updated", "stale"]);
          expect((await stored(target.id)).endAt).toBeNull();
          expect((await stored(forgotten.id)).payload).toEqual(AUTO);
        }
        expect(await openCount()).toBe(1);
      });

      it(`${label}: [a new sleep, then the open sleep ended] is taken in that order too`, async () => {
        const session = await ready();
        ctx.setNow(utc("14:10"));
        const open = sleepStart(at("14:10"));
        await push(session.token, [open]);
        ctx.setNow(utc("15:00"));
        const next = sleepStart(at("15:00"));

        const res = await push(
          session.token,
          [next, { ...open, endAt: at("14:50"), updatedAt: utc("15:00") }],
          headers,
        );

        expect(res.status, JSON.stringify(res.body)).toBe(200);
        expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "updated"]);
        expect(res.body).not.toHaveProperty("autoClosed");
        const ended = await stored(open.id);
        expect(ended.endAt?.toISOString()).toBe(utc("14:50"));
        expect(ended.payload).toEqual({});
        expect(await openCount()).toBe(1);
      });
    }

    it("two new open sleeps in one push: the cap refuses, an older build keeps the later one", async () => {
      const session = await ready();
      ctx.setNow(utc("15:00"));
      const first = sleepStart(at("14:10"));
      const second = sleepStart(at("14:50"));

      const refused = await push(session.token, [first, second], CAP);
      expect(refused.status).toBe(409);
      expect(await sleeps()).toHaveLength(0);

      const taken = await push(session.token, [first, second]);
      expect(taken.status).toBe(200);
      expect((await stored(first.id)).endAt?.toISOString()).toBe(utc("14:50"));
      expect((await stored(first.id)).payload).toEqual(AUTO);
      expect((await stored(second.id)).endAt).toBeNull();
      expect(taken.body.results[0].event).toMatchObject({ endedBy: "auto" });
      expect(taken.body).not.toHaveProperty("autoClosed");
    });
  });

  describe("a real wake-up after the server's guess", () => {
    /** Nap at 2:10 PM; "woke at 3:00 PM" waits on a phone offline; a widget starts a sleep at 3:30 PM. */
    async function offlineStory() {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"), { updatedAt: utc("14:10") });
      await push(session.token, [nap]);
      ctx.setNow(utc("15:30"));
      await push(session.token, [sleepStart(at("15:30"), { source: "widget" })], {
        "x-lull-widget-action": "commit",
      });
      expect((await stored(nap.id)).endAt?.toISOString()).toBe(utc("15:30"));
      ctx.setNow(utc("15:35"));
      return { session, nap };
    }

    it("wins when the phone reconnects with its queued push, though its clock time is older", async () => {
      const { session, nap } = await offlineStory();

      const res = await push(session.token, [
        { ...nap, endAt: at("15:00"), updatedAt: utc("15:00") },
      ]);

      expect(res.body.results[0].status).toBe("updated");
      expect(res.body.results[0].event).not.toHaveProperty("endedBy");
      const fixed = await stored(nap.id);
      expect(fixed.endAt?.toISOString()).toBe(utc("15:00"));
      expect(fixed.payload).toEqual({});
    });

    it("wins as a queued PATCH too", async () => {
      const { session, nap } = await offlineStory();

      const res = await patch(session.token, nap.id, { endAt: at("15:00"), updatedAt: utc("15:00") });

      expect(res.status, JSON.stringify(res.body)).toBe(200);
      expect(res.body.event).toMatchObject({ endAt: utc("15:00"), payload: {} });
      expect(res.body.event).not.toHaveProperty("endedBy");
    });

    it("(a) does not bring back a sleep the parent deleted after the guess", async () => {
      const { session, nap } = await offlineStory();
      ctx.setNow(utc("15:40"));
      await request("DELETE", `/api/events/${nap.id}`, { token: session.token });

      const res = await push(session.token, [
        { ...nap, endAt: at("15:00"), updatedAt: utc("15:00") },
      ]);
      expect(res.body.results[0].status).toBe("stale");
      const late = await patch(session.token, nap.id, { endAt: at("15:00"), updatedAt: utc("15:00") });
      expect(late.status).toBe(404);
      expect((await stored(nap.id)).deletedAt).not.toBeNull();
    });

    it("(a) not even when the delete carries the very time of the server's close", async () => {
      const { session, nap } = await offlineStory();
      // The same server instant as the auto-close, so `updatedAt` does not move.
      ctx.setNow(utc("15:30"));
      await request("DELETE", `/api/events/${nap.id}`, { token: session.token });
      const row = await stored(nap.id);
      expect(row.payload.endedByAt).toBe(row.updatedAt.toISOString());

      const res = await push(session.token, [
        { ...nap, endAt: at("15:00"), updatedAt: utc("15:00") },
      ]);

      expect(res.body.results[0].status).toBe("stale");
      expect((await stored(nap.id)).deletedAt).not.toBeNull();
    });

    it("(b) is only for a write that brings a new end, and only while nobody has edited the sleep since", async () => {
      const { session, nap } = await offlineStory();

      // Older writes with no new end lose, as ever.
      const note = await patch(session.token, nap.id, {
        payload: { note: "old" },
        updatedAt: utc("15:00"),
      });
      expect(note.status).toBe(409);
      expect(note.body.error.code).toBe("stale");
      const start = await patch(session.token, nap.id, { startAt: at("14:00"), updatedAt: utc("15:00") });
      expect(start.status).toBe(409);
      const guess = await patch(session.token, nap.id, { endAt: at("15:30"), updatedAt: utc("15:00") });
      expect(guess.body.event).toMatchObject({ endedBy: "auto" });

      // The parent edits the sleep after the guess: from then on an older write is just stale.
      ctx.setNow(utc("15:40"));
      const edited = await patch(session.token, nap.id, { payload: { note: "in the car" } });
      expect(edited.body.event).toMatchObject({ endedBy: "auto", payload: { note: "in the car" } });
      const late = await patch(session.token, nap.id, { endAt: at("15:00"), updatedAt: utc("15:00") });
      expect(late.status).toBe(409);
      const pushed = await push(session.token, [
        { ...nap, endAt: at("15:00"), updatedAt: utc("15:00") },
      ]);
      expect(pushed.body.results[0].status).toBe("stale");
      const kept = await stored(nap.id);
      expect(kept.endAt?.toISOString()).toBe(utc("15:30"));
      expect(kept.payload).toMatchObject({ note: "in the car", endedBy: "auto" });
    });

    it("(c) takes only the end from the older write, never its other fields", async () => {
      const { session, nap } = await offlineStory();

      const res = await push(session.token, [
        {
          ...nap,
          startAt: at("14:00"),
          endAt: at("15:00"),
          payload: { location: "car" },
          updatedAt: utc("15:00"),
        },
      ]);

      expect(res.body.results[0].status).toBe("updated");
      const fixed = await stored(nap.id);
      expect(fixed.startAt.toISOString()).toBe(utc("14:10"));
      expect(fixed.endAt?.toISOString()).toBe(utc("15:00"));
      expect(fixed.payload).toEqual({});

      const { session: other, nap: second } = await (async () => {
        const again = await ctx.signInReady({ key: false, tier: "free", sub: "second-family" });
        ctx.setNow(utc("14:10"));
        const item = sleepStart(at("14:10"), { updatedAt: utc("14:10") });
        await push(again.token, [item]);
        ctx.setNow(utc("15:30"));
        await push(again.token, [sleepStart(at("15:30"))]);
        ctx.setNow(utc("15:35"));
        return { session: again, nap: item };
      })();
      const patched = await patch(other.token, second.id, {
        startAt: at("14:00"),
        endAt: at("15:00"),
        payload: { location: "car" },
        updatedAt: utc("15:00"),
      });
      expect(patched.status).toBe(200);
      expect(patched.body.event).toMatchObject({
        startAt: utc("14:10"),
        endAt: utc("15:00"),
        payload: {},
      });
      expect(patched.body.event).not.toHaveProperty("endedBy");
    });

    it("an offline delete of the sleep the server then closed goes through, by push and by DELETE", async () => {
      const first = await offlineStory();
      const pushed = await push(first.session.token, [
        { ...first.nap, deletedAt: utc("15:00"), updatedAt: utc("15:00") },
      ]);
      expect(pushed.body.results[0].status).toBe("updated");
      expect((await stored(first.nap.id)).deletedAt).not.toBeNull();

      const session = await ctx.signInReady({ key: false, tier: "free", sub: "delete-family" });
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"), { updatedAt: utc("14:10") });
      await push(session.token, [nap]);
      ctx.setNow(utc("15:30"));
      await push(session.token, [sleepStart(at("15:30"))]);
      ctx.setNow(utc("15:35"));
      const stamp = encodeURIComponent(utc("15:00"));
      const deleted = await request("DELETE", `/api/events/${nap.id}?updatedAt=${stamp}`, {
        token: session.token,
      });
      expect(deleted.status, JSON.stringify(deleted.body)).toBe(200);
      expect(deleted.body.event.deletedAt).not.toBeNull();

      // Once the parent has edited the closed sleep, an older delete is stale again.
      const third = await ctx.signInReady({ key: false, tier: "free", sub: "edited-family" });
      ctx.setNow(utc("14:10"));
      const kept = sleepStart(at("14:10"), { updatedAt: utc("14:10") });
      await push(third.token, [kept]);
      ctx.setNow(utc("15:30"));
      await push(third.token, [sleepStart(at("15:30"))]);
      ctx.setNow(utc("15:40"));
      await patch(third.token, kept.id, { payload: { note: "kept" } });
      const refused = await request("DELETE", `/api/events/${kept.id}?updatedAt=${stamp}`, {
        token: third.token,
      });
      expect(refused.status).toBe(409);
      expect((await stored(kept.id)).deletedAt).toBeNull();
    });

    it("an older write that sets no end still loses", async () => {
      const { session, nap } = await offlineStory();

      const res = await push(session.token, [
        { ...nap, payload: { location: "crib" }, updatedAt: utc("14:20") },
      ]);

      expect(res.body.results[0].status).toBe("stale");
      const kept = await stored(nap.id);
      expect(kept.endAt?.toISOString()).toBe(utc("15:30"));
      expect(kept.payload.endedBy).toBe("auto");
    });
  });

  describe("a push is judged by the last version of each sleep it holds", () => {
    for (const [label, headers] of [
      ["with the cap", CAP],
      ["without the cap", {}],
    ] as const) {
      it(`${label}: [a new sleep, the same sleep ended] leaves the open sleep alone`, async () => {
        const session = await ready();
        ctx.setNow(utc("14:10"));
        const open = sleepStart(at("14:10"));
        await push(session.token, [open]);
        ctx.setNow(utc("15:00"));
        const earlier = sleepStart(at("11:00"), { updatedAt: utc("14:58") });

        const res = await push(
          session.token,
          [earlier, { ...earlier, endAt: at("11:40"), updatedAt: utc("14:59") }],
          headers,
        );

        expect(res.status, JSON.stringify(res.body)).toBe(200);
        expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "updated"]);
        expect(res.body).not.toHaveProperty("autoClosed");
        expect((await stored(earlier.id)).endAt?.toISOString()).toBe(utc("11:40"));
        const kept = await stored(open.id);
        expect(kept.endAt).toBeNull();
        expect(kept.payload).toEqual({});
      });
    }
  });

  describe("real concurrency (Postgres only: PGlite runs one transaction at a time)", () => {
    it.skipIf(!process.env.TEST_DATABASE_URL)(
      "bursts from four connections never leave two open sleeps",
      async () => {
        const session = await ready();
        const sam = await caregiver(session.family.id, "Sam");
        ctx.setNow(utc("09:00"));
        for (let round = 0; round < 12; round += 1) {
          const minute = String(round * 4).padStart(2, "0");
          const answers = await Promise.all(
            [session.token, sam.token, session.token, sam.token].map((token, index) =>
              push(token, [sleepStart(at(`10:${minute}`))], index === 3 && round % 2 === 1 ? CAP : {}),
            ),
          );
          expect(answers.every((res) => res.status === 200 || res.status === 409)).toBe(true);
          expect(await openCount(), `round ${round}`).toBe(1);
        }
        // New builds only, from no open sleep: exactly one starts it.
        const [current] = (await sleeps()).filter((item) => item.endAt === null);
        await patch(session.token, current!.id, { endAt: at("10:50") });
        const capped = await Promise.all(
          [session.token, sam.token, session.token, sam.token].map((token) =>
            push(token, [sleepStart(at("10:55"))], CAP),
          ),
        );
        expect(capped.map((res) => res.status).sort()).toEqual([200, 409, 409, 409]);
        expect(await openCount()).toBe(1);
      },
    );
  });

  describe('the mark endedBy: "auto"', () => {
    async function autoClosed() {
      const session = await ready();
      ctx.setNow(utc("14:10"));
      const nap = sleepStart(at("14:10"), { payload: { location: "crib" } });
      await push(session.token, [nap]);
      ctx.setNow(utc("14:40"));
      const next = sleepStart(at("14:40"));
      await push(session.token, [next]);
      return { session, nap, next };
    }

    it("is in the event JSON of the closed sleep only, for every reader", async () => {
      const { session, nap, next } = await autoClosed();

      const sync = await request("GET", "/api/sync", { token: session.token });
      const byId = new Map<string, any>(sync.body.events.map((ev: any) => [ev.id, ev]));
      expect(byId.get(nap.id)).toMatchObject({
        endAt: utc("14:40"),
        endedBy: "auto",
        payload: { location: "crib", endedBy: "auto" },
      });
      expect(byId.get(next.id)).not.toHaveProperty("endedBy");
      expect(byId.get(next.id).payload).not.toHaveProperty("endedBy");
    });

    it("goes when the parent edits the end, and stays through other edits", async () => {
      const { session, nap } = await autoClosed();
      ctx.setNow(utc("15:00"));

      const noted = await patch(session.token, nap.id, {
        payload: { location: "crib", note: "short one" },
      });
      expect(noted.status).toBe(200);
      expect(noted.body.event).toMatchObject({
        endedBy: "auto",
        payload: { location: "crib", note: "short one", endedBy: "auto" },
      });

      const fixed = await patch(session.token, nap.id, { endAt: at("14:30") });
      expect(fixed.status).toBe(200);
      expect(fixed.body.event).not.toHaveProperty("endedBy");
      expect(fixed.body.event.payload).toEqual({ location: "crib", note: "short one" });
      expect((await stored(nap.id)).payload).toEqual({ location: "crib", note: "short one" });
    });

    it("goes when an older app pushes the sleep with another end, and stays when it pushes the same", async () => {
      const { session, nap } = await autoClosed();
      ctx.setNow(utc("15:00"));

      // An older app does not know the key: the same event without it changes nothing.
      const same = await push(session.token, [
        { ...nap, endAt: at("14:40"), updatedAt: utc("15:00") },
      ]);
      expect(same.body.results[0].status).toBe("unchanged");
      expect((await stored(nap.id)).payload.endedBy).toBe("auto");

      const fixed = await push(session.token, [
        { ...nap, endAt: at("14:35"), payload: { location: "crib", endedBy: "auto" }, updatedAt: utc("15:00") },
      ]);
      expect(fixed.body.results[0].status).toBe("updated");
      expect(fixed.body.results[0].event).not.toHaveProperty("endedBy");
      expect((await stored(nap.id)).payload).toEqual({ location: "crib" });
    });

    it("cannot be set by a client", async () => {
      const session = await ready();
      ctx.setNow(utc("15:00"));
      const nap = sleepStart(at("14:10"), { endAt: at("14:50"), payload: { endedBy: "auto" } });

      const res = await push(session.token, [nap]);

      expect(res.body.results[0].event).not.toHaveProperty("endedBy");
      expect((await stored(nap.id)).payload).toEqual({});
      const patched = await patch(session.token, nap.id, { payload: { endedBy: "auto" } });
      expect(patched.body.event).not.toHaveProperty("endedBy");
      expect((await stored(nap.id)).payload).toEqual({});
    });

    it("tells the planner that the end is approximate", async () => {
      const closed = {
        id: randomUUID(),
        type: "sleep",
        startAt: new Date(utc("14:10")),
        endAt: new Date(utc("16:10")),
        payload: { location: "crib", endedBy: "auto" },
        source: "tap",
        rev: 2,
        createdAt: new Date(utc("14:10")),
        updatedAt: new Date(utc("18:00")),
        deletedAt: null,
        plannedRow: null,
      } as unknown as EventRow;

      expect(eventForModel(closed, TIME_ZONE)).toMatchObject({
        endAt: "2026-12-08T16:10:00-05:00",
        endAtApproximate: true,
        payload: { location: "crib" },
      });
      expect(eventForModel({ ...closed, payload: { location: "crib" } }, TIME_ZONE)).not.toHaveProperty(
        "endAtApproximate",
      );
      expect(eventForModel(closed, TIME_ZONE).payload).not.toHaveProperty("endedBy");
      expect(eventJson(closed)).toMatchObject({ endedBy: "auto" });
      expect(eventJson({ ...closed, payload: {} } as EventRow)).not.toHaveProperty("endedBy");
      // An open sleep never carries the mark, whatever its payload holds.
      expect(eventJson({ ...closed, endAt: null } as EventRow)).not.toHaveProperty("endedBy");
    });
  });

  describe("the planner", () => {
    it("re-plans after an auto-close and reads the closed sleep's end as approximate", async () => {
      const session = await ctx.signInReady();
      const nap = sleepStart(at("14:10"));
      await upsertEvents(
        ctx.db,
        { familyId: session.family.id, babyId: session.baby.id, memberId: session.member.id },
        [nap],
        new Date(utc("14:10")),
      );
      ctx.setNow(utc("18:00"));
      ctx.openrouter.script(
        calls(
          plan([row("bedtime", "bedtime", at("19:45"), at("20:00"), at("20:15"), "Bedtime.")]),
          reply("ok"),
        ),
      );

      const res = await push(session.token, [sleepStart(at("18:00"))]);

      expect(res.status, JSON.stringify(res.body)).toBe(200);
      expect(res.body.autoClosed).toMatchObject([{ id: nap.id, endedBy: "auto" }]);
      expect(ctx.openrouter.chats).toHaveLength(1);
      const seen = ctx.openrouter.chats[0]!.context.eventsLast24h.find(
        (ev: any) => ev.id === nap.id,
      );
      expect(seen).toMatchObject({
        startAt: "2026-12-08T14:10:00-05:00",
        endAt: "2026-12-08T16:10:00-05:00",
        endAtApproximate: true,
      });
      expect(seen.endNote).toContain("its end is a guess");
      expect(seen).not.toHaveProperty("payload");
    });
  });

  describe("Ask Lull", () => {
    const chat = (token: string, text: string, headers: Record<string, string> = {}) =>
      request("POST", "/api/chat", { token, body: { text }, headers });

    /** An open nap from 2:10 PM, written without a planner call. */
    async function openNap(session: any) {
      const nap = sleepStart(at("14:10"));
      await upsertEvents(
        ctx.db,
        { familyId: session.family.id, babyId: session.baby.id, memberId: session.member.id },
        [nap],
        new Date(utc("14:10")),
      );
      return nap;
    }

    it('"he\'s asleep" from a new build: the tool reports the open sleep and the model asks when he woke', async () => {
      const session = await ctx.signInReady();
      const nap = await openNap(session);
      ctx.setNow(utc("18:00"));
      ctx.openrouter.script(
        calls(tool("log_event", { type: "sleep", startAt: at("18:00") })),
        say("He still has a nap running from 2:10 PM. When did he wake up from it?"),
      );

      const res = await chat(session.token, "he's asleep", CAP);

      expect(res.status, JSON.stringify(res.body)).toBe(200);
      const toolResult = JSON.parse(ctx.openrouter.chats[1]!.last.content!);
      expect(toolResult).toMatchObject({
        logged: false,
        error: "open_sleep",
        openSleep: {
          id: nap.id,
          start: "2026-12-08T14:10:00-05:00",
          isNight: false,
          expectedWakeAt: null,
        },
      });
      expect(toolResult.note).toContain("Ask the parent when");
      expect(await sleeps()).toHaveLength(1);
      expect((await stored(nap.id)).endAt).toBeNull();
      expect(res.body.messages.map((m: any) => m.kind)).toEqual(["model"]);
      expect(res.body.messages[0].text).toBe(
        "He still has a nap running from 2:10 PM. When did he wake up from it?",
      );
    });

    it("edit_event that re-opens a sleep while another is open: asks with the cap, closes the other without", async () => {
      for (const headers of [CAP, {}] as Record<string, string>[]) {
        const session = await ctx.signInReady({ sub: `reopen-${"x-lull-caps" in headers}` });
        const writer = {
          familyId: session.family.id,
          babyId: session.baby.id,
          memberId: session.member.id,
        };
        const closed = sleepStart(at("14:10"), { endAt: at("14:40") });
        const forgotten = sleepStart(at("13:00"));
        await upsertEvents(ctx.db, writer, [closed, forgotten], new Date(utc("14:40")));
        ctx.setNow(utc("15:00"));
        const before = ctx.openrouter.chats.length;
        ctx.openrouter.script(
          calls(tool("edit_event", { eventId: closed.id, endAt: null })),
          say("Done."),
        );

        const res = await chat(session.token, "he is still asleep actually", headers);

        expect(res.status, JSON.stringify(res.body)).toBe(200);
        const toolResult = JSON.parse(ctx.openrouter.chats[before + 1]!.last.content!);
        const receipts = res.body.messages.filter((m: any) => m.kind === "receipt");
        if ("x-lull-caps" in headers) {
          expect(toolResult).toMatchObject({
            changed: false,
            error: "open_sleep",
            openSleep: { id: forgotten.id },
          });
          expect((await stored(closed.id)).endAt).not.toBeNull();
          expect((await stored(forgotten.id)).endAt).toBeNull();
          expect(receipts).toEqual([]);
        } else {
          expect(toolResult).toMatchObject({
            changed: true,
            autoClosed: [{ eventId: forgotten.id, endAtApproximate: true }],
          });
          expect((await stored(closed.id)).endAt).toBeNull();
          expect((await stored(forgotten.id)).payload.endedBy).toBe("auto");
          expect(receipts.map((m: any) => m.text)[0]).toBe(
            "Ended nap 1:00–2:10 PM (the end is a guess)",
          );
          expect(receipts[0]).not.toHaveProperty("undo");
        }
      }
    });

    it("from an older build: the sleep is logged and the earlier one is closed, with a receipt for each", async () => {
      const session = await ctx.signInReady();
      const nap = await openNap(session);
      ctx.setNow(utc("18:00"));
      ctx.openrouter.script(
        calls(tool("log_event", { type: "sleep", startAt: at("18:00") })),
        say("Logged."),
      );

      const res = await chat(session.token, "he's asleep");

      expect(res.status, JSON.stringify(res.body)).toBe(200);
      const closed = await stored(nap.id);
      expect(closed.endAt?.toISOString()).toBe(plusMin(utc("14:10"), NAP_TOP_MIN));
      expect(closed.payload.endedBy).toBe("auto");
      expect(await openCount()).toBe(1);
      const toolResult = JSON.parse(ctx.openrouter.chats[1]!.last.content!);
      expect(toolResult).toMatchObject({
        logged: true,
        autoClosed: [{ eventId: nap.id, endAt: "2026-12-08T16:10:00-05:00", endAtApproximate: true }],
      });
      const receipts = res.body.messages.filter((m: any) => m.kind === "receipt");
      expect(receipts.map((m: any) => m.text)).toEqual([
        "Ended nap 2:10–4:10 PM (the end is a guess)",
        "Logged sleep from 6:00 PM",
      ]);
      // No Undo on the server's guess: the parent fixes the end in History.
      expect(receipts[0]).not.toHaveProperty("undo");
      expect(receipts[1].undo).toMatchObject({ op: "delete" });
    });
  });
});
