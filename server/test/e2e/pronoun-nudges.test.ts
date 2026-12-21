/**
 * The words of a push lead with the baby's name: "Put Mila down now", "Wake Sam by 3:00 PM".
 * A baby without a name gets the pronoun: "Put her down now", "Wake them by 3:00 PM".
 * The planner is scripted, as in nudges.test.ts: these tests are about the alert.
 */
import { randomUUID } from "node:crypto";

import { asc } from "drizzle-orm";
import { beforeEach, describe, expect, it, vi } from "vitest";

import { nudge } from "@/lib/db/schema";

import { fakePlanner, savePlan } from "../fake-planner";
import { grantTestSubscription, request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";

vi.mock("@/lib/planner", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/planner")>()),
  ...(await import("../fake-planner")),
}));

const APNS_TOKEN = "ab".repeat(32);
/** A time on the test day, in UTC (the family's zone here). */
const t = (clock: string) => `2026-12-08T${clock}:00.000Z`;

function nap(id: string, likely: string, gradient: Record<string, string>) {
  const at = new Date(t(likely)).getTime();
  return {
    id,
    kind: "nap",
    earliest: new Date(at - 15 * 60_000).toISOString(),
    likely: t(likely),
    latest: new Date(at + 15 * 60_000).toISOString(),
    why: "From today's wake windows.",
    gradient: {
      ...Object.fromEntries(Object.entries(gradient).map(([name, clock]) => [name, t(clock)])),
      ladder: [],
    },
  };
}

describe("the words of a push: the baby's name, or else the pronoun", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  beforeEach(() => fakePlanner.reset());

  /** A signed-in parent whose phone takes pushes, and what they said about the baby. */
  async function parent(pronoun: "he" | "she" | "they" | null, name: string | null = null) {
    const session = await ctx.signIn("apple-sub-1");
    await grantTestSubscription(ctx, session, "byok", "apple-sub-1");
    const token = session.token as string;
    await request("PATCH", "/api/device", { token, body: { apnsToken: APNS_TOKEN } });
    const baby = { ...(name ? { name } : {}), ...(pronoun ? { pronoun } : {}) };
    if (name || pronoun) await request("PATCH", "/api/baby", { token, body: baby });
    return { token, familyId: session.family.id as string };
  }
  async function log(token: string, type: string, startAt: string, payload = {}) {
    const id = randomUUID();
    const res = await request("POST", "/api/events", {
      token,
      body: { events: [{ id, type, startAt, payload }] },
    });
    expect(res.body.results[0].status).toBe("created");
    return id;
  }
  const alerts = () =>
    nudges.apns.pushes.map((sent) => [sent.payload.aps.alert.title, sent.payload.aps.alert.body]);

  it.each([
    ["Milo", "he", "Milo", "Milo is"],
    ["Mila", "she", "Mila", "Mila is"],
    ["Sam", "they", "Sam", "Sam is"],
    ["Sam", null, "Sam", "Sam is"],
    [null, "he", "him", "He is"],
    [null, "she", "her", "She is"],
    [null, "they", "them", "They are"],
    [null, null, "them", "They are"],
  ] as const)("name %s, pronoun %s: put %s down", async (name, pronoun, object, subjectIs) => {
    const { token, familyId } = await parent(pronoun, name);

    // Awake, and past the time he, she or they must be down.
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    // The alert that is waiting is already kept with these words.
    expect(await ctx.db.select().from(nudge)).toMatchObject([
      {
        status: "pending",
        title: `Put ${object} down now`,
        text: `${subjectIs} past the ideal window.`,
      },
    ]);
    await nudges.advanceTo(t("13:30"));

    // Asleep: the two wake alerts of that nap.
    ctx.setNow(t("13:40"));
    await log(token, "sleep", t("13:40"));
    await savePlan(familyId, [
      nap("nap-2", "13:40", { shouldWakeBy: "15:00", mustWakeBy: "15:15" }),
    ]);
    await nudges.advanceTo(t("15:15"));

    expect(alerts()).toEqual([
      [`Put ${object} down now`, `${subjectIs} past the ideal window.`],
      [`Wake ${object} by 3:00 PM`, "This protects the next nap and bedtime."],
      [`Wake ${object} now`, "Lights up, sleep sack off, diaper, talk."],
    ]);
    // What the server keeps of each alert says the same.
    const sent = await ctx.db.select().from(nudge).orderBy(asc(nudge.fireAt));
    expect(sent.map((row) => row.title)).toEqual(alerts().map(([title]) => title));
    expect(sent.map((row) => row.text)).toEqual(alerts().map(([, body]) => body));
  });

  it("uses the pronoun of the moment the push goes, not of when it was scheduled", async () => {
    const { token, familyId } = await parent(null);
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);

    // The parent chooses "she" on the Home card while the alert is waiting.
    ctx.setNow(t("13:00"));
    await request("PATCH", "/api/baby", { token, body: { pronoun: "she" } });
    await nudges.advanceTo(t("13:30"));

    expect(alerts()).toEqual([["Put her down now", "She is past the ideal window."]]);
  });

  it("uses the name of the moment the push goes, too", async () => {
    const { token, familyId } = await parent("she");
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);

    ctx.setNow(t("13:00"));
    await request("PATCH", "/api/baby", { token, body: { name: "Mila" } });
    await nudges.advanceTo(t("13:30"));

    expect(alerts()).toEqual([["Put Mila down now", "Mila is past the ideal window."]]);
  });

  it("says the pronoun for a name too long for an alert", async () => {
    const { familyId } = await parent("she", "Wilhelmina-Alexandra Rose");
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);

    await nudges.advanceTo(t("13:30"));

    expect(alerts()).toEqual([["Put her down now", "She is past the ideal window."]]);
  });

  it('says it again the same way after "10 more min"', async () => {
    const { token, familyId } = await parent("she");
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    await nudges.advanceTo(t("13:30"));
    const [first] = nudges.apns.pushes;

    ctx.setNow("2026-12-08T13:30:40.000Z");
    await log(token, "decision", ctx.now().toISOString(), {
      choice: "ten_more",
      promptId: first!.payload.decisionId,
      category: first!.payload.aps.category,
    });
    // The second alert is kept with the same words while it waits.
    const waiting = (await ctx.db.select().from(nudge)).find((row) => row.origin === "snooze");
    expect(waiting).toMatchObject({
      status: "pending",
      title: "Put her down now",
      text: "She is past the ideal window.",
    });
    await nudges.advanceTo(t("13:45"));

    expect(alerts().map(([title]) => title)).toEqual(["Put her down now", "Put her down now"]);
  });
});
