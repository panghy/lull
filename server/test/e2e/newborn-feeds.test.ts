/**
 * LUL-114: a baby of up to 8 weeks (56 days, by corrected age) has feeds planned day and night
 * from the first plan, before any feed is logged, at the spacing of the age band:
 *
 *   0-14 days   2 to 3 h      longest gap 3 h by day, 3 h at night
 *   15-28 days  2 to 3 h      longest gap 3 h by day, 3 h 30 at night
 *   29-56 days  2 h 30 to 3 h 30   longest gap 3 h 30 by day, 4 h at night
 *
 * Breast or mixed: the lower end. Formula only: the upper end. From three logged feeds on, the
 * baby's own median interval, kept inside the band. From 57 days: as before.
 *
 * The model is the scripted stub. Unless a test says otherwise it plans sleeps only and, asked
 * by the server check to add feeds, still sends none: every feed asserted is the server's.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { llmCall } from "@/lib/db/schema";

import { request, setupApi, type ApiTestContext } from "../harness";
import { calls, tool, type Step } from "../openrouter-mock";
import { at, DAY, event, gradient, plan, push, reply, row, TIME_ZONE, utc } from "../planner-helpers";

const HOUR = 3_600_000;
const MIN = 60_000;
const CUE_LINE = "Feed whenever he shows hunger cues; these times are a guide.";

interface Row {
  id: string;
  kind: string;
  earliest: string;
  likely: string;
  latest: string;
  dueNow?: boolean;
}
interface PlanDto {
  status: string;
  note?: string | null;
  rows: Row[];
}

/** A birth date that makes the baby `days` old on the scenario day. */
const bornDaysAgo = (days: number): string =>
  new Date(Date.parse(`${DAY}T00:00:00Z`) - days * 86_400_000).toISOString().slice(0, 10);

const local = (iso: string): string =>
  new Intl.DateTimeFormat("en-GB", {
    timeZone: TIME_ZONE,
    weekday: "short",
    hour: "2-digit",
    minute: "2-digit",
  }).format(new Date(iso));

const ms = (iso: string) => Date.parse(iso);
const feedsOf = (rows: Row[]): Row[] =>
  rows.filter((r) => r.kind === "feed").sort((a, b) => ms(a.likely) - ms(b.likely));
/** The gaps between the planned feeds, in minutes, each with the time its later feed is at. */
const gapsOf = (rows: Row[], fromIso: string): { min: number; to: string }[] => {
  const times = [fromIso, ...feedsOf(rows).map((r) => r.likely)];
  return times.slice(1).map((to, i) => ({ min: (ms(to) - ms(times[i]!)) / MIN, to }));
};

/** An evening planned at 19:00: two naps, then the night from 22:30 to 07:00. */
const NIGHT_FROM = "22:30";
const EVENING = [
  row("nap-5", "nap", at("19:30"), at("19:40"), at("19:55"), "A short evening nap.", { durationMin: 60 }),
  row("nap-6", "nap", at("21:00"), at("21:10"), at("21:25"), "A last catnap.", { durationMin: 45 }),
  row("bedtime", "bedtime", at("22:15"), at(NIGHT_FROM), at("23:00"), "Usual for this age.", {
    durationMin: 510,
  }),
];
const EVENING_ZONE = gradient("nap-5", {
  cueFrom: at("19:30"),
  idealDown: at("19:40"),
  mustDownBy: at("19:55"),
});
/** True for a feed in the night of EVENING: after bedtime, up to 07:00. */
const inNight = (iso: string) => ms(iso) > ms(utc(NIGHT_FROM)) && ms(iso) <= ms(utc("07:00", 1));

/** The model plans the sleeps and no feed; asked once by the server check, it sends none. */
const sleepsOnly = (rows: unknown[] = EVENING, line = "Next nap around 7:40 PM."): Step[] => [
  calls(plan(rows, line), EVENING_ZONE, reply("Planned.")),
  calls(reply(line)),
];
/** The same for a baby the check does not apply to: one call. */
const sleepsOnlyOnce = (rows: unknown[] = EVENING, line = "Next nap around 7:40 PM."): Step[] => [
  calls(plan(rows, line), EVENING_ZONE, reply("Planned.")),
];

interface BabyOptions {
  days: number;
  /** Days old by the due date, for a baby born early. */
  correctedDays?: number;
  feedingTypes?: string[];
  dreamFeed?: "open" | "off";
}

async function signIn(ctx: ApiTestContext, baby: BabyOptions) {
  const session = await ctx.signInReady({
    birthDate: bornDaysAgo(baby.days),
    ...(baby.correctedDays === undefined ? {} : { dueDate: bornDaysAgo(baby.correctedDays) }),
  });
  const token = session.token as string;
  if (baby.feedingTypes || baby.dreamFeed) {
    const patched = await request("PATCH", "/api/baby", {
      token,
      body: {
        ...(baby.feedingTypes ? { feedingTypes: baby.feedingTypes } : {}),
        ...(baby.dreamFeed ? { dreamFeed: baby.dreamFeed } : {}),
      },
    });
    expect(patched.status).toBe(200);
  }
  return { session, token };
}

/** The first plan, asked for at 19:00 with nothing logged (`POST /api/plan`, onboarding). */
async function firstPlanAt7pm(ctx: ApiTestContext, baby: BabyOptions, steps: Step[] = sleepsOnly()) {
  const { session, token } = await signIn(ctx, baby);
  ctx.setNow(utc("19:00"));
  ctx.openrouter.script(...steps);
  const first = await request("POST", "/api/plan", { token, body: { reason: "onboarding" } });
  expect(first.status).toBe(200);
  return { session, token, first, plan: first.body.plan as PlanDto, statusLine: first.body.statusLine as string | null };
}

/** The checks the server ran on the model's calls: "bounds: …", "feed_dropped: …" or nothing. */
async function validations(ctx: ApiTestContext, familyId: string): Promise<string[]> {
  const logged = await ctx.db
    .select({ validation: llmCall.validation })
    .from(llmCall)
    .where(eq(llmCall.familyId, familyId));
  return logged.map((entry) => entry.validation ?? "").filter((text) => text !== "");
}

/** A readable list of a plan's rows, for product and design (LUL114_DUMP_DIR). */
function dumpShape(name: string, title: string, rows: Row[]): void {
  const dir = process.env.LUL114_DUMP_DIR;
  if (!dir) return;
  const feeds = feedsOf(rows);
  const gapBefore = new Map(feeds.slice(1).map((feed, i) => [feed.id, (ms(feed.likely) - ms(feeds[i]!.likely)) / MIN]));
  const span = (min: number) => `${Math.floor(min / 60)} h ${String(Math.round(min % 60)).padStart(2, "0")}`;
  const label = (r: Row) =>
    r.kind === "feed" ? (r.id.startsWith("feed-n") ? "night feed" : "feed") : r.kind === "dream_feed" ? "dream feed" : r.kind;
  const lines = [
    `### ${title}`,
    "",
    "| Time (likely) | Kind | Since the feed before | Window | Row |",
    "|---|---|---|---|---|",
    ...[...rows]
      .sort((a, b) => ms(a.likely) - ms(b.likely))
      .map(
        (r) =>
          `| ${local(r.likely)} | ${label(r)} | ${gapBefore.has(r.id) ? span(gapBefore.get(r.id)!) : ""} | ${local(r.earliest)} – ${local(r.latest)} | ${r.id} |`,
      ),
    "",
    `Feeds: ${feeds.length}, of them ${feeds.filter((r) => r.id.startsWith("feed-n")).length} in the night. Sleeps: ${rows.filter((r) => r.kind === "nap").length} naps + ${rows.some((r) => r.kind === "bedtime") ? "bedtime" : "no bedtime"}.`,
    "",
  ];
  mkdirSync(dir, { recursive: true });
  writeFileSync(path.join(dir, `${name}.md`), `${lines.join("\n")}\n`);
}

/**
 * Feeds from `from` to 24 h after `now`: every gap inside the band's spacing, none longer than
 * the longest gap by day or at night, and the last feed that close to the end of the 24 h.
 */
function expectFeeds(
  rows: Row[],
  band: { minGap: number; dayMax: number; nightMax: number },
  nowIso: string,
  fromIso: string = nowIso,
): { min: number; to: string }[] {
  const gaps = gapsOf(rows, fromIso);
  expect(gaps.length).toBeGreaterThanOrEqual(6);
  expect(ms(feedsOf(rows)[0]!.likely)).toBeGreaterThan(ms(nowIso));
  for (const gap of gaps) {
    const max = inNight(gap.to) ? band.nightMax : band.dayMax;
    expect(gap.min, `gap before ${local(gap.to)}`).toBeLessThanOrEqual(max);
    expect(gap.min, `gap before ${local(gap.to)}`).toBeGreaterThanOrEqual(band.minGap);
  }
  expect((ms(nowIso) + 24 * HOUR - ms(feedsOf(rows).at(-1)!.likely)) / MIN).toBeLessThanOrEqual(band.dayMax);
  expect(ms(feedsOf(rows).at(-1)!.likely)).toBeLessThanOrEqual(ms(nowIso) + 24 * HOUR);
  for (const feed of feedsOf(rows)) {
    expect(ms(feed.earliest)).toBeLessThanOrEqual(ms(feed.likely));
    expect(ms(feed.likely)).toBeLessThanOrEqual(ms(feed.latest));
    // Approximate: a window, never a single minute.
    expect(ms(feed.latest) - ms(feed.earliest)).toBeGreaterThanOrEqual(30 * MIN);
  }
  expect(new Set(rows.map((r) => r.id)).size).toBe(rows.length);
  return gaps;
}

const BAND_0_14 = { minGap: 120, dayMax: 180, nightMax: 180 };
const BAND_15_28 = { minGap: 120, dayMax: 180, nightMax: 210 };
const BAND_29_56 = { minGap: 150, dayMax: 210, nightMax: 240 };

const QUESTIONS = [
  { text: "When does the day usually start?", options: ["Before 6", "6 to 7", "After 7"] },
  { text: "Are you open to a dream feed?", options: ["Open to it", "No dream feed"] },
  { text: "Where do naps happen?", options: ["Crib", "On me", "Stroller"] },
];

describe("LUL-114 acceptance 1: a 5-day-old, no logs, first plan at 7 PM", () => {
  const ctx = setupApi();

  it("plans feeds every 2 to 3 h through to 7 PM tomorrow, through the real onboarding path", async () => {
    const { session, token } = await signIn(ctx, { days: 5 });
    ctx.setNow(utc("18:55"));
    ctx.openrouter.script(calls(tool("ask_question", { questions: QUESTIONS })));
    const asked = await request("POST", "/api/onboarding/questions", { token, body: {} });
    expect(asked.status).toBe(200);
    const set = asked.body.question;
    ctx.openrouter.script(
      calls(tool("set_profile_fact", { key: "usual_wake_time", value: "6 to 7" }), reply("Welcome.")),
    );
    const answered = await request("POST", `/api/questions/${set.id}/answers`, {
      token,
      body: {
        answers: set.items.map((item: { id: string; options: string[] }, i: number) => ({
          itemId: item.id,
          option: item.options[i === 1 ? 1 : 0],
          skipped: false,
        })),
      },
    });
    expect(answered.status).toBe(200);

    ctx.setNow(utc("19:00"));
    ctx.openrouter.script(...sleepsOnly());
    const first = await request("POST", "/api/plan", { token, body: { reason: "onboarding" } });
    expect(first.status).toBe(200);
    const made = first.body.plan as PlanDto;
    dumpShape("1-five-days", "Fixture 1: 5 days old, mixed feeding, no logs, first plan at 19:00", made.rows);

    // The model was asked once to add the feeds, and sent none: the server planned them.
    expect(ctx.openrouter.pending()).toBe(0);
    expect(ctx.openrouter.chats).toHaveLength(4);
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    expect((await validations(ctx, session.family.id)).filter((v) => /feed_dropped/.test(v))).toEqual([]);
    // The sleeps are the model's, untouched.
    expect(made.rows.filter((r) => r.kind !== "feed").map((r) => [r.id, r.likely])).toEqual(
      EVENING.map((r) => [r.id, new Date(r.likely).toISOString()]),
    );

    const gaps = expectFeeds(made.rows, BAND_0_14, utc("19:00"));
    expect(Math.max(...gaps.map((gap) => gap.min))).toBeLessThanOrEqual(180);
    // Mixed feeding: the lower end, 2 h, counted from now.
    expect(feedsOf(made.rows)[0]!.likely).toBe(utc("21:00"));
    // The night (22:30 to 07:00) has its feeds.
    expect(feedsOf(made.rows).filter((feed) => inNight(feed.likely)).length).toBeGreaterThanOrEqual(3);
    expect(made.rows.some((r) => r.dueNow)).toBe(false);

    // The model was told the spacing and the rule in its context, and its system prompt is
    // the one every baby has.
    const planCall = ctx.openrouter.chats[2]!;
    expect(planCall.context.newbornFeeds).toMatchObject({ spacingMin: 120, maxGapDayMin: 180, maxGapNightMin: 180 });
    expect(planCall.context.newbornFeeds.rule).toContain("always plan milk feeds");
    expect(planCall.body.messages[0]!.content).toEqual(ctx.openrouter.chats[0]!.body.messages[0]!.content);

    // Said once, on the first plan: the times are a guide.
    expect(first.body.statusLine).toContain(CUE_LINE);
    const pulled = await request("GET", "/api/plan", { token });
    expect(feedsOf(pulled.body.plan.rows)).toEqual(feedsOf(made.rows));
    expect(pulled.body.statusLine).toContain(CUE_LINE);
  });

  it("keeps a plan of the model that has the feeds, with one model call", async () => {
    const own = Array.from({ length: 6 }, (_, i) => {
      const start = ms(utc("21:00")) + i * 150 * MIN;
      const iso = (offset: number) => new Date(start + offset * MIN).toISOString();
      return row(i < 1 ? "feed-1" : `feed-n${i}`, "feed", iso(-20), iso(0), iso(20), "About every 2.5 hours.");
    });
    const { plan: made, statusLine } = await firstPlanAt7pm(ctx, { days: 5 }, [
      calls(plan([...EVENING, ...own], "Next feed around 9:00 PM."), EVENING_ZONE, reply("Planned.")),
    ]);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    // The model's six feeds are kept as sent; the server adds only the hours after them.
    expect(feedsOf(made.rows).slice(0, 6).map((r) => [r.id, r.likely])).toEqual(
      own.map((r) => [r.id, r.likely]),
    );
    expectFeeds(made.rows, BAND_0_14, utc("19:00"));
    expect(statusLine).toContain(CUE_LINE);
  });

  it("says the hunger-cue line once: the next plan's status line does not repeat it", async () => {
    const { token, plan: made } = await firstPlanAt7pm(ctx, { days: 5 });
    ctx.setNow(utc("19:45"));
    const moved = EVENING.map((r) => (r.id === "nap-5" ? { ...r, likely: at("19:45") } : r));
    // The model again plans no feed, and is asked once for them, as on every plan without feeds.
    ctx.openrouter.script(
      calls(plan(moved, "Asleep since 7:45 PM."), reply("Noted.")),
      calls(reply("Asleep since 7:45 PM.")),
    );
    const pushed = await push(token, [event("sleep", at("19:45"), { location: "crib" }, null)]);
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(pushed.body.update.statusLine).toBe("Asleep since 7:45 PM.");
    // No feed is logged yet: the planned feeds stay where they were.
    expect(feedsOf(pushed.body.update.plan.rows)[0]).toEqual(feedsOf(made.rows)[0]);
    expectFeeds(pushed.body.update.plan.rows, BAND_0_14, utc("19:45"), utc("19:00"));
  });

  it("uses the baby's pronoun in the hunger-cue line", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(5), pronoun: null });
    ctx.setNow(utc("19:00"));
    ctx.openrouter.script(...sleepsOnly());
    const first = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });
    expect(first.body.statusLine).toContain("Feed whenever they show hunger cues; these times are a guide.");
  });
});

describe("LUL-114 acceptance 2: the bands and the feeding type", () => {
  const ctx = setupApi();

  it("a 3-week-old on formula only: 3 h apart, no night gap over 3 h 30", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 21, feedingTypes: ["formula"] });
    dumpShape("2a-three-weeks-formula", "Fixture 2a: 3 weeks old, formula only, no logs, first plan at 19:00", made.rows);
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("19:00"));
    expect(Math.max(...gaps.filter((gap) => inNight(gap.to)).map((gap) => gap.min))).toBeLessThanOrEqual(210);
    // Formula only: the upper end of 2 to 3 h.
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 180));
  });

  it("a 6-week-old, breastfed: 2 h 30 apart by day, no night gap over 4 h", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 42, feedingTypes: ["breast"] });
    dumpShape("2b-six-weeks-breast", "Fixture 2b: 6 weeks old, breastfed, no logs, first plan at 19:00", made.rows);
    const gaps = expectFeeds(made.rows, BAND_29_56, utc("19:00"));
    // Breastfed: the lower end of 2 h 30 to 3 h 30.
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 150));
  });

  it("a 6-week-old on formula only: 3 h 30 apart", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 42, feedingTypes: ["formula"] });
    const gaps = expectFeeds(made.rows, BAND_29_56, utc("19:00"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 210));
  });

  it("mixed feeding counts as breast: the lower end", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 21, feedingTypes: ["breast", "formula"] });
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("19:00"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 120));
  });
});

describe("LUL-114 acceptance 3: preterm, by corrected age", () => {
  const ctx = setupApi();

  it("12 weeks old, born 8 weeks early (28 days corrected): the 15-28-day band", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 84, correctedDays: 28, feedingTypes: ["formula"] });
    dumpShape(
      "3-preterm",
      "Fixture 3: 12 weeks old, born 8 weeks early (28 days corrected), formula only, no logs, first plan at 19:00",
      made.rows,
    );
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("19:00"));
    expect(Math.max(...gaps.filter((gap) => inNight(gap.to)).map((gap) => gap.min))).toBeLessThanOrEqual(210);
    // 3 h, the 15-28-day band on formula. The 29-56-day band would be 3 h 30.
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 180));
  });

  it("12 weeks old, born 3 weeks and 6 days early (57 days corrected): as before, no feed", async () => {
    const { plan: made } = await firstPlanAt7pm(
      ctx,
      { days: 84, correctedDays: 57 },
      sleepsOnlyOnce(),
    );
    expect(feedsOf(made.rows)).toEqual([]);
    expect(ctx.openrouter.pending()).toBe(0);
  });
});

describe("LUL-114 acceptance 4: handover to the baby's own rhythm", () => {
  const ctx = setupApi();

  /** Three feeds are logged at 17:00, then the first plan is made from that push. */
  async function afterThreeFeeds(feedTimes: string[]) {
    const { token } = await signIn(ctx, { days: 21 });
    ctx.setNow(utc("17:00"));
    ctx.openrouter.script(...sleepsOnly(EVENING, "Next nap around 7:40 PM."));
    const pushed = await push(
      token,
      feedTimes.map((time) => event("feed_bottle", at(time), { volumeMl: 70 })),
    );
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    return pushed.body.update.plan as PlanDto;
  }

  it("feeds logged every 2 h 20: the plan is 2 h 20 apart, from the last one", async () => {
    const made = await afterThreeFeeds(["12:00", "14:20", "16:40"]);
    dumpShape("4a-handover-2h20", "Fixture 4a: 3 weeks old, feeds logged at 12:00, 14:20 and 16:40, plan at 17:00", made.rows);
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("17:00"), utc("16:40"));
    expect(feedsOf(made.rows)[0]!.likely).toBe(utc("19:00"));
    // 2 h 20 each, but for the feed due at 21:20, inside the nap planned from 21:10: it is
    // planned on waking, at 21:30.
    expect(feedsOf(made.rows)[1]!.likely).toBe(utc("21:30"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map((_, i) => (i === 1 ? 150 : 140)));
  });

  it("feeds logged every 5 h at 3 weeks: the plan is held to 3 h", async () => {
    const made = await afterThreeFeeds(["06:40", "11:40", "16:40"]);
    dumpShape("4b-handover-5h", "Fixture 4b: 3 weeks old, feeds logged at 06:40, 11:40 and 16:40, plan at 17:00", made.rows);
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("17:00"), utc("16:40"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 180));
    expect(feedsOf(made.rows)[0]!.likely).toBe(utc("19:40"));
  });

  it("feeds logged every hour: the plan is held to 2 h", async () => {
    const made = await afterThreeFeeds(["14:40", "15:40", "16:40"]);
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("17:00"), utc("16:40"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 120));
  });

  it("two logged feeds are not a rhythm yet: the band's spacing, from the last one", async () => {
    const made = await afterThreeFeeds(["13:40", "16:40"]);
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("17:00"), utc("16:40"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 120));
  });
});

describe("LUL-114 acceptance 5: from 57 days it is as before", () => {
  const ctx = setupApi();

  it("a 9-week-old's first plan is the model's plan", async () => {
    const { plan: made, statusLine } = await firstPlanAt7pm(ctx, { days: 63 }, sleepsOnlyOnce());
    expect({ status: made.status, note: made.note ?? null, statusLine, rows: made.rows }).toMatchSnapshot();
    expect(feedsOf(made.rows)).toEqual([]);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.openrouter.pending()).toBe(0);
  });

  it("a 6-month-old's first plan is the model's plan", async () => {
    const { plan: made, statusLine } = await firstPlanAt7pm(ctx, { days: 183 }, sleepsOnlyOnce());
    expect({ status: made.status, note: made.note ?? null, statusLine, rows: made.rows }).toMatchSnapshot();
    expect(ctx.openrouter.chats).toHaveLength(1);
  });

  it("the edge: 56 days has the feeds of the 29-56-day band", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 56 });
    expectFeeds(made.rows, BAND_29_56, utc("19:00"));
  });

  it("the edge: 57 days is as before, with no feed added and one model call", async () => {
    const { plan: made, statusLine } = await firstPlanAt7pm(ctx, { days: 57 }, sleepsOnlyOnce());
    expect(feedsOf(made.rows)).toEqual([]);
    expect(made.rows.map((r) => r.id)).toEqual(EVENING.map((r) => r.id));
    expect(ctx.openrouter.chats[0]!.context).not.toHaveProperty("newbornFeeds");
    expect(statusLine).toBe("Next nap around 7:40 PM.");
    expect(ctx.openrouter.chats).toHaveLength(1);
  });
});

describe("LUL-114 acceptance 6: dream feed off does not remove a newborn's night feeds", () => {
  const ctx = setupApi();

  it("plans the night feeds of a 4-week-old whose dream feed is off", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 28, dreamFeed: "off" });
    expectFeeds(made.rows, BAND_15_28, utc("19:00"));
    expect(feedsOf(made.rows).filter((feed) => inNight(feed.likely)).length).toBeGreaterThanOrEqual(3);
    expect(made.rows.some((r) => r.kind === "dream_feed")).toBe(false);
    expect(made.status).toBe("fresh");
  });
});

describe("LUL-114 acceptance 7: the bounds check holds the longest gap", () => {
  const ctx = setupApi();
  const feed = (id: string, time: string, dayOffset = 0) =>
    row(
      id,
      "feed",
      new Date(ms(at(time, dayOffset)) - 20 * MIN).toISOString(),
      at(time, dayOffset),
      new Date(ms(at(time, dayOffset)) + 20 * MIN).toISOString(),
      "About every 2.5 hours.",
    );
  /** Feeds to the morning, with nothing between 23:30 and 04:30. */
  const withNightGap = [feed("feed-1", "21:00"), feed("feed-n1", "23:30"), feed("feed-n2", "04:30", 1), feed("feed-2", "07:00", 1)];

  it("asks the model to correct a plan with a 5 h night gap at 3 weeks, and saves the corrected plan", async () => {
    const fixed = [...withNightGap, feed("feed-n3", "02:00", 1)];
    const { session, plan: made } = await firstPlanAt7pm(ctx, { days: 21 }, [
      calls(plan([...EVENING, ...withNightGap], "Next feed around 9:00 PM."), EVENING_ZONE, reply("Planned.")),
      calls(plan([...EVENING, ...fixed], "Next feed around 9:00 PM."), EVENING_ZONE, reply("Planned.")),
    ]);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(ctx.openrouter.chats).toHaveLength(2);
    // What the model was told: the gap, in local times, and the longest gap of this age.
    const told = JSON.stringify(ctx.openrouter.chats[1]!.body.messages.slice(-4));
    expect(told).toContain("23:30");
    expect(told).toContain("4:30");
    expect(told).toContain("3 h 30 min");
    expect((await validations(ctx, session.family.id)).some((v) => /bounds: .*feed_gap/.test(v))).toBe(true);
    // The corrected plan is saved as the model sent it.
    expect(made.status).toBe("fresh");
    expect(feedsOf(made.rows).slice(0, 5).map((r) => [r.id, r.likely])).toEqual(
      [...fixed].sort((a, b) => ms(a.likely) - ms(b.likely)).map((r) => [r.id, new Date(r.likely).toISOString()]),
    );
    expectFeeds(made.rows, BAND_15_28, utc("19:00"));
  });

  it("fills the gap itself when the model does not correct it", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 21 }, [
      calls(plan([...EVENING, ...withNightGap], "Next feed around 9:00 PM."), EVENING_ZONE, reply("Planned.")),
      calls(reply("Next feed around 9:00 PM.")),
    ]);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    // The model's four feeds are all still there, and one is added between 23:30 and 04:30.
    for (const own of withNightGap) {
      expect(made.rows.find((r) => r.id === own.id)?.likely).toBe(new Date(own.likely).toISOString());
    }
    const between = feedsOf(made.rows).filter(
      (r) => ms(r.likely) > ms(utc("23:30")) && ms(r.likely) < ms(utc("04:30", 1)),
    );
    expect(between).toHaveLength(1);
    expectFeeds(made.rows, BAND_15_28, utc("19:00"));
  });

  it("does not ask for a correction when the night gap is within 3 h 30", async () => {
    const fine = [feed("feed-1", "21:00"), feed("feed-n1", "00:00", 1), feed("feed-n2", "03:30", 1), feed("feed-n3", "06:15", 1)];
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 21 }, [
      calls(plan([...EVENING, ...fine], "Next feed around 9:00 PM."), EVENING_ZONE, reply("Planned.")),
    ]);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(feedsOf(made.rows).slice(0, 4).map((r) => r.id)).toEqual(["feed-1", "feed-n1", "feed-n2", "feed-n3"]);
  });
});

describe("LUL-114: logged feeds anchor the next planned feed", () => {
  const ctx = setupApi();

  it("plans the next feed one spacing after a logged feed", async () => {
    const { token } = await firstPlanAt7pm(ctx, { days: 5 });
    // A bottle at 20:10, logged at 20:15 (the planned feed was 21:00).
    ctx.setNow(utc("20:15"));
    ctx.openrouter.script(
      calls(plan(EVENING.slice(1), "Next nap around 9:10 PM."), reply("Noted.")),
      calls(reply("Next nap around 9:10 PM.")),
    );
    const pushed = await push(token, [
      event("sleep", at("19:40"), { location: "crib" }, at("20:05")),
      event("feed_bottle", at("20:10"), { volumeMl: 60 }),
    ]);
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    const after = pushed.body.update.plan as PlanDto;
    expect(after.status).toBe("fresh");
    expect(feedsOf(after.rows)[0]!.likely).toBe(utc("22:10"));
    expectFeeds(after.rows, BAND_0_14, utc("20:15"), utc("20:10"));
    expect(pushed.body.update.statusLine).not.toContain(CUE_LINE);
  });

  it("shows a feed that came due as due now, and keeps it so over a re-plan", async () => {
    const { token } = await firstPlanAt7pm(ctx, { days: 5 });
    ctx.setNow(utc("20:15"));
    ctx.openrouter.script(
      calls(plan(EVENING.slice(1), "Next nap around 9:10 PM."), reply("Noted.")),
      calls(reply("Next nap around 9:10 PM.")),
    );
    await push(token, [
      event("sleep", at("19:40"), { location: "crib" }, at("20:05")),
      event("feed_bottle", at("20:10"), { volumeMl: 60 }),
    ]);
    // 22:20: the feed of 22:10 is due and not logged. A diaper is logged; the model re-plans.
    ctx.setNow(utc("22:20"));
    ctx.openrouter.script(
      calls(plan(EVENING.slice(2), "Bedtime around 10:30 PM."), reply("Noted.")),
      calls(reply("Bedtime around 10:30 PM.")),
    );
    const pushed = await push(token, [
      event("sleep", at("21:10"), { location: "crib" }, at("21:50")),
      event("diaper", at("22:15"), { kind: "wet" }),
    ]);
    expect(pushed.status).toBe(200);
    const due = feedsOf(pushed.body.update.plan.rows)[0] as Row & { dueAt?: string };
    expect(due).toMatchObject({ dueNow: true, dueAt: utc("22:10") });
    // The feeds after it keep their places, 2 h apart from the feed that is due.
    expect(feedsOf(pushed.body.update.plan.rows)[1]!.likely).toBe(utc("00:10", 1));
  });
});
