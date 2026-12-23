/**
 * LUL-114: a baby of up to 8 weeks (56 days, by corrected age) has feeds planned day and night
 * from the first plan, before any feed is logged, at the spacing of the age band:
 *
 *   0-14 days   2 to 3 h      longest gap 3 h by day, 3 h at night
 *   15-28 days  2 to 3 h      longest gap 3 h by day, 3 h 30 at night
 *   29-56 days  2 h 30 to 3 h 30   longest gap 3 h 30 by day, 4 h at night
 *
 * By day, breast or mixed: the lower end; formula only: the upper end. At night every baby
 * is planned at the upper end, so a sleeping newborn is not woken more than needed. From three
 * logged feeds on, the baby's own median interval, kept inside the band by day and up to the
 * night's longest gap at night. From 57 days: as before.
 *
 * The model is the scripted stub. Unless a test says otherwise it plans sleeps only: every
 * feed asserted is the server's. A plan that misses feeds is not sent back to the model.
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

/** The model plans the sleeps and no feed: one call. */
const sleepsOnly = (rows: unknown[] = EVENING, line = "Next nap around 7:40 PM."): Step[] => [
  calls(plan(rows, line), EVENING_ZONE, reply("Planned.")),
];
const sleepsOnlyOnce = sleepsOnly;
/**
 * The same with a feed logged: the check that is on main too (`missing_feeds`, any age) asks
 * the model once for feeds, and it still sends none.
 */
const sleepsOnlyAfterLoggedFeed = (rows: unknown[] = EVENING, line = "Next nap around 7:40 PM."): Step[] => [
  calls(plan(rows, line), EVENING_ZONE, reply("Planned.")),
  calls(reply(line)),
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

    // Three model calls, as on main (questions, answers, plan): the server planned the feeds.
    expect(ctx.openrouter.pending()).toBe(0);
    expect(ctx.openrouter.chats).toHaveLength(3);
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
    // The night (from 22:30) is planned at the upper end, 3 h, whatever the feeding type: three
    // feeds, not one every 2 h. The day goes on at 2 h.
    expect(feedsOf(made.rows).map((feed) => local(feed.likely)).slice(0, 6)).toEqual([
      "Tue 21:00",
      "Wed 00:00",
      "Wed 03:00",
      "Wed 06:00",
      "Wed 08:00",
      "Wed 10:00",
    ]);
    expect(feedsOf(made.rows).filter((feed) => inNight(feed.likely))).toHaveLength(3);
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
    ctx.openrouter.script(calls(plan(moved, "Asleep since 7:45 PM."), reply("Noted.")));
    const pushed = await push(token, [event("sleep", at("19:45"), { location: "crib" }, null)]);
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(pushed.body.update.statusLine).toBe("Asleep since 7:45 PM.");
    // No feed is logged yet: the planned feeds stay where they were.
    expect(feedsOf(pushed.body.update.plan.rows)[0]).toEqual(feedsOf(made.rows)[0]);
    expectFeeds(pushed.body.update.plan.rows, BAND_0_14, utc("19:45"), utc("19:00"));
  });

  it.each([
    ["they", "Feed whenever they show hunger cues; these times are a guide."],
    ["she", "Feed whenever she shows hunger cues; these times are a guide."],
    [null, "Feed whenever they show hunger cues; these times are a guide."],
  ] as const)("writes the hunger-cue line with the baby's pronoun (%s)", async (pronoun, line) => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(5), pronoun });
    ctx.setNow(utc("19:00"));
    ctx.openrouter.script(...sleepsOnly());
    const first = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });
    expect(first.body.statusLine).toBe(`Next nap around 7:40 PM. ${line}`);
    // No other pronoun for the baby, and no placeholder, anywhere in the line.
    expect(first.body.statusLine).not.toMatch(pronoun === "she" ? /\b(he|they)\b/ : /\b(he|she)\b/);
    expect(first.body.statusLine).not.toContain("<name>");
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
    // Breastfed: the lower end, 2 h 30, by day. At night the upper end, 3 h 30.
    expect(gaps.map((gap) => gap.min)).toEqual([150, 210, 210, 210, 150, 150, 150]);
    expect(feedsOf(made.rows).map((feed) => local(feed.likely)).slice(0, 5)).toEqual([
      "Tue 21:30",
      "Wed 01:00",
      "Wed 04:30",
      "Wed 08:00",
      "Wed 10:30",
    ]);
  });

  it("a 6-week-old on formula only: 3 h 30 apart", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 42, feedingTypes: ["formula"] });
    const gaps = expectFeeds(made.rows, BAND_29_56, utc("19:00"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 210));
  });

  it("mixed feeding counts as breast: the lower end by day, the upper end at night", async () => {
    const { plan: made } = await firstPlanAt7pm(ctx, { days: 21, feedingTypes: ["breast", "formula"] });
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("19:00"));
    expect(gaps.map((gap) => gap.min).slice(0, 6)).toEqual([120, 180, 180, 180, 120, 120]);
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
    ctx.openrouter.script(...sleepsOnlyAfterLoggedFeed(EVENING, "Next nap around 7:40 PM."));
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
    // 5 h is held to 3 h by day, and to the night's longest gap, 3 h 30, at night.
    expect(gaps.map((gap) => gap.min)).toEqual([180, 210, 210, 210, 180, 180, 180]);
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
    expect(gaps.map((gap) => gap.min).slice(0, 6)).toEqual([120, 120, 180, 180, 180, 120]);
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

  it("a model plan with a 5 h night gap at 3 weeks is saved without the gap: one model call, fresh", async () => {
    const { session, plan: made, statusLine } = await firstPlanAt7pm(ctx, { days: 21 }, [
      calls(plan([...EVENING, ...withNightGap], "Next feed around 9:00 PM."), EVENING_ZONE, reply("Planned.")),
    ]);
    // The same model-call count as on main: the plan is not sent back to the model.
    expect(ctx.openrouter.pending()).toBe(0);
    expect(ctx.openrouter.chats).toHaveLength(1);
    // Not flagged, and no note.
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    expect(statusLine).toContain("Next feed around 9:00 PM.");
    // The model's four feeds are all still there, and one is added between 23:30 and 04:30.
    for (const own of withNightGap) {
      expect(made.rows.find((r) => r.id === own.id)?.likely).toBe(new Date(own.likely).toISOString());
    }
    const between = feedsOf(made.rows).filter(
      (r) => ms(r.likely) > ms(utc("23:30")) && ms(r.likely) < ms(utc("04:30", 1)),
    );
    expect(between).toHaveLength(1);
    const gaps = expectFeeds(made.rows, BAND_15_28, utc("19:00"));
    expect(Math.max(...gaps.filter((gap) => inNight(gap.to)).map((gap) => gap.min))).toBeLessThanOrEqual(210);
    // The gap is on record with the model call, as a kind of its own, and nothing was dropped.
    const logged = await validations(ctx, session.family.id);
    expect(logged.some((v) => /feed_gap: 1 filled/.test(v))).toBe(true);
    expect(logged.some((v) => /bounds:|feed_dropped/.test(v))).toBe(false);
    const calls114 = await ctx.db.select().from(llmCall).where(eq(llmCall.familyId, session.family.id));
    expect(calls114.map((call) => call.retryReason)).toEqual([null]);
  });

  it("records nothing when the night gap is within 3 h 30", async () => {
    const fine = [feed("feed-1", "21:00"), feed("feed-n1", "00:00", 1), feed("feed-n2", "03:30", 1), feed("feed-n3", "06:15", 1)];
    const { session, plan: made } = await firstPlanAt7pm(ctx, { days: 21 }, [
      calls(plan([...EVENING, ...fine], "Next feed around 9:00 PM."), EVENING_ZONE, reply("Planned.")),
    ]);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(feedsOf(made.rows).slice(0, 4).map((r) => r.id)).toEqual(["feed-1", "feed-n1", "feed-n2", "feed-n3"]);
    expect((await validations(ctx, session.family.id)).some((v) => /feed_gap/.test(v))).toBe(false);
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
    // The feeds after it keep their places: the next is in the night, 3 h after the feed that
    // is due.
    expect(feedsOf(pushed.body.update.plan.rows)[1]!.likely).toBe(utc("01:10", 1));
  });
});

describe("LUL-114 with LUL-110: a newborn's nap that was not logged", () => {
  const ctx = setupApi();
  const breast = (time: string) => event("feed_breast", at(time), { sides: ["left"] });
  /** A feed and the one logged nap, 8:00 to 8:40. Nothing is logged after it until 11:00. */
  const morning = () => [breast("07:45"), event("sleep", at("08:00"), { location: "crib" }, at("08:40"))];
  const napAt = (id: string, time: string) => row(id, "nap", at(time), at(time), at(time), "Next nap.");
  const feedAt = (id: string, time: string) =>
    row(id, "feed", at(time), at(time), at(time), "Next feed.", { method: "breast" });

  it("the plan has the likelyUnloggedSleep hint and the feeds, with one model call and no flag", async () => {
    const { session, token } = await signIn(ctx, { days: 14 });
    // 11:00: the last logged wake (8:40) is past the 2 h limit of this age. The wake window
    // before the next nap is measured from now, so a nap at 11:30 passes.
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(plan([napAt("nap-2", "11:30"), feedAt("feed-2", "13:00")]), reply("Next nap 11:30.")),
    );
    const res = await push(token, [...morning(), breast("11:00")]);
    expect(res.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(ctx.openrouter.chats).toHaveLength(1);
    const made = res.body.update.plan;
    expect(made).toMatchObject({ status: "fresh", likelyUnloggedSleep: { lastWakeAt: utc("08:40") } });
    expect(made.note).toBeUndefined();
    // The model's nap and feed are as sent; the server's feeds follow, 2 h apart, for 24 h.
    expect(made.rows.find((r: Row) => r.id === "nap-2").likely).toBe(utc("11:30"));
    expect(feedsOf(made.rows)[0]).toMatchObject({ id: "feed-2", likely: utc("13:00") });
    const gaps = gapsOf(made.rows, utc("11:00"));
    expect(gaps.map((gap) => gap.min)).toEqual(gaps.map(() => 120));
    expect((ms(utc("11:00")) + 24 * HOUR - ms(feedsOf(made.rows).at(-1)!.likely)) / MIN).toBeLessThanOrEqual(180);
    const logged = await ctx.db.select().from(llmCall).where(eq(llmCall.familyId, session.family.id));
    expect(logged.map((call) => call.retryReason)).toEqual([null]);

    // A pull later shows the same plan, the hint and the same feeds, with no model call.
    ctx.setNow(utc("11:20"));
    const pulled = await request("GET", "/api/plan", { token });
    expect(pulled.body.plan.likelyUnloggedSleep).toEqual({ lastWakeAt: utc("08:40") });
    expect(feedsOf(pulled.body.plan.rows)).toEqual(feedsOf(made.rows));
    expect(ctx.openrouter.chats).toHaveLength(1);
  });

  it("a nap the model plans too far from now still gets its one correction, and the feeds add none", async () => {
    const { session, token } = await signIn(ctx, { days: 14 });
    ctx.setNow(utc("11:00"));
    // 14:00 is 3 h from now, the limit is 2 h: the wake-window check sends the plan back once.
    ctx.openrouter.script(
      calls(plan([napAt("nap-2", "14:00")]), reply("Next nap 2:00.")),
      calls(plan([napAt("nap-2", "11:30")]), reply("Next nap 11:30.")),
    );
    const res = await push(token, [...morning(), breast("11:00")]);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(ctx.openrouter.chats).toHaveLength(2);
    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt, llmCall.step);
    expect(logged.map((call) => call.retryReason)).toEqual([null, "bounds"]);
    // What the model was told is the wake window (and, as on main, that feeds are logged but
    // none is planned), not a feed gap.
    expect(logged[0]!.validation).toMatch(/bounds: /);
    expect(logged[0]!.validation).not.toMatch(/feed_gap/);
    const made = res.body.update.plan;
    expect(made).toMatchObject({ status: "fresh", likelyUnloggedSleep: { lastWakeAt: utc("08:40") } });
    expect(made.rows.find((r: Row) => r.id === "nap-2").likely).toBe(utc("11:30"));
    // The feeds are the server's: 2 h apart from the feed logged at 11:00.
    expect(feedsOf(made.rows)[0]!.likely).toBe(utc("13:00"));
    const gaps = gapsOf(made.rows, utc("11:00"));
    expect(Math.max(...gaps.map((gap) => gap.min))).toBeLessThanOrEqual(180);
  });
});

/**
 * Three example days in plain words, for review (LUL114_DUMP_DIR): what the server saved, one
 * line per row, with who planned it. They are checked like every other plan here.
 */
describe("LUL-114: example timelines", () => {
  const ctx = setupApi();
  const SERVER_WHY = "Newborns feed often, day and night. The time is a guide.";
  const time12 = (iso: string, nowIso: string) => {
    const format = (value: string, options: Intl.DateTimeFormatOptions) =>
      new Intl.DateTimeFormat("en-US", { timeZone: TIME_ZONE, ...options }).format(new Date(value));
    const clock = format(iso, { hour: "numeric", minute: "2-digit" });
    return format(iso, { day: "numeric" }) === format(nowIso, { day: "numeric" }) ? clock : `${clock} (next day)`;
  };

  function writeTimeline(
    name: string,
    intro: string[],
    nowIso: string,
    rows: (Row & { why?: string })[],
    statusLine: string | null,
    movedByServer: string[] = [],
  ) {
    const dir = process.env.LUL114_DUMP_DIR;
    if (!dir) return;
    const kind = (r: Row) =>
      r.kind === "nap"
        ? "Nap"
        : r.kind === "bedtime"
          ? "Bedtime"
          : r.id.startsWith("feed-n")
            ? "Night feed"
            : "Feed";
    const lines = [
      ...intro,
      "",
      `Line shown on the Home screen: "${statusLine ?? ""}"`,
      "",
      ...[...rows]
        .sort((a, b) => ms(a.likely) - ms(b.likely))
        .map((r) => {
          const who =
            r.kind === "feed" && r.why === SERVER_WHY
              ? "added by the server"
              : movedByServer.includes(r.id)
                ? "planned by the model, brought earlier by the server"
                : "planned by the model";
          return `- **About ${time12(r.likely, nowIso)}** — ${kind(r)}. ${r.why ?? ""} _(${who})_`;
        }),
      "",
    ];
    mkdirSync(dir, { recursive: true });
    writeFileSync(path.join(dir, `${name}.md`), `${lines.join("\n")}\n`);
  }
  const modelFeed = (id: string, time: string, why: string, method: string, dayOffset = 0) =>
    row(
      id,
      "feed",
      new Date(ms(at(time, dayOffset)) - 20 * MIN).toISOString(),
      at(time, dayOffset),
      new Date(ms(at(time, dayOffset)) + 20 * MIN).toISOString(),
      why,
      { method },
    );

  it("(a) a 2-week-old with nothing logged, first plan at 7:00 PM", async () => {
    const { plan: made, statusLine } = await firstPlanAt7pm(ctx, { days: 14 });
    expectFeeds(made.rows, BAND_0_14, utc("19:00"));
    expect(ctx.openrouter.chats).toHaveLength(1);
    writeTimeline(
      "timeline-a",
      [
        "## (a) A 2-week-old, nothing logged yet, first plan at 7:00 PM",
        "",
        "Mixed feeding (breast and formula). No feed and no sleep is logged. The model planned the two evening naps and bedtime and no feed. At this age (0–14 days) feeds are 2 to 3 hours apart and never more than 3 hours, day or night; by day, breast or mixed feeding uses the short end, so the server planned a feed every 2 hours, counted from the moment the plan was made. At night every baby is planned at the long end, every 3 hours, so a sleeping newborn is not woken more than needed.",
      ],
      utc("19:00"),
      made.rows,
      statusLine,
    );
  });

  it("(b) a breastfed 5-week-old with three feeds logged", async () => {
    const { token } = await signIn(ctx, { days: 35, feedingTypes: ["breast"] });
    ctx.setNow(utc("16:00"));
    const sleeps = [
      row("nap-4", "nap", at("16:35"), at("16:45"), at("17:00"), "About an hour awake since the last feed.", { durationMin: 60 }),
      row("nap-5", "nap", at("18:50"), at("19:00"), at("19:15"), "A short evening nap before bedtime.", { durationMin: 40 }),
      row("bedtime", "bedtime", at("21:15"), at("21:30"), at("22:00"), "A usual bedtime at five weeks.", { durationMin: 540 }),
    ];
    const own = [
      modelFeed("feed-1", "17:55", "About two and a half hours after the 3:20 PM feed, once the nap is over.", "breast"),
      modelFeed("feed-2", "20:30", "A feed before the bedtime routine.", "breast"),
    ];
    ctx.openrouter.script(calls(plan([...sleeps, ...own], "Next nap around 4:45 PM, next feed around 5:55 PM."), reply("Planned.")));
    const pushed = await push(token, ["10:10", "12:45", "15:20"].map((time) => event("feed_breast", at(time), { sides: ["left"] })));
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(1);
    const made = pushed.body.update.plan as PlanDto;
    expect(made.status).toBe("fresh");
    // The model's two feeds are kept as sent.
    expect(feedsOf(made.rows).slice(0, 2).map((r) => [r.id, r.likely])).toEqual([
      ["feed-1", utc("17:55")],
      ["feed-2", utc("20:30")],
    ]);
    const gaps = gapsOf(made.rows, utc("15:20"));
    for (const gap of gaps) expect(gap.min).toBeLessThanOrEqual(240);
    expect(Math.max(...gaps.filter((gap) => ms(gap.to) <= ms(utc("21:30"))).map((gap) => gap.min))).toBeLessThanOrEqual(210);
    // Logged 2 h 35 apart: the server's feeds are 2 h 35 apart.
    expect(gaps.slice(2).map((gap) => gap.min)).toEqual(gaps.slice(2).map(() => 155));
    writeTimeline(
      "timeline-b",
      [
        "## (b) A breastfed 5-week-old with three feeds logged, plan made at 4:00 PM",
        "",
        "Feeds were logged at 10:10 AM, 12:45 PM and 3:20 PM, which is 2 hours 35 minutes apart. The model planned the sleeps and the next two feeds. At this age (29–56 days) feeds are 2 hours 30 to 3 hours 30 apart, with at most 3 hours 30 between feeds by day and 4 hours at night. Three feeds are logged, so the server follows the baby's own rhythm (2 hours 35), day and night, for the feeds it adds after the model's.",
      ],
      utc("16:00"),
      made.rows,
      pushed.body.update.statusLine,
    );
  });

  it("(c) a 7-week-old on formula with three feeds logged", async () => {
    const { token } = await signIn(ctx, { days: 49, feedingTypes: ["formula"] });
    ctx.setNow(utc("16:30"));
    const sleeps = [
      row("nap-4", "nap", at("17:05"), at("17:15"), at("17:30"), "About an hour and a quarter awake.", { durationMin: 60 }),
      row("bedtime", "bedtime", at("20:45"), at("21:00"), at("21:30"), "A usual bedtime at seven weeks.", { durationMin: 570 }),
    ];
    const own = [modelFeed("feed-1", "19:45", "The bottles have been about four hours apart.", "bottle")];
    ctx.openrouter.script(calls(plan([...sleeps, ...own], "Next nap around 5:15 PM, next bottle around 7:45 PM."), reply("Planned.")));
    const pushed = await push(token, ["08:00", "12:00", "16:00"].map((time) => event("feed_bottle", at(time), { volumeMl: 110 })));
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(1);
    const made = pushed.body.update.plan as PlanDto;
    expect(made.status).toBe("fresh");
    // The model planned 3 h 45 after the last bottle: over the 3 h 30 of this age by day, and
    // too close to it for a feed before. Its bottle is brought to 3 h 30, with its method.
    expect(made.rows.find((r) => r.id === "feed-1")).toMatchObject({
      likely: utc("19:30"),
      method: "bottle",
      // The row says why it is not where the model put it, with the longest gap of this age.
      why: "A little earlier: at this age feeds are no more than 3½ hours apart.",
    });
    // The status line names the new time, not the one the model wrote.
    expect(pushed.body.update.statusLine).toBe(
      "Next nap around 5:15 PM, next bottle around 7:30 PM. Feed whenever he shows hunger cues; these times are a guide.",
    );
    expect(pushed.body.update.statusLine).not.toContain("7:45");
    // The night: the baby's own 4 h, which is the night's longest gap.
    expect(feedsOf(made.rows).map((feed) => local(feed.likely)).slice(1, 4)).toEqual([
      "Tue 23:30",
      "Wed 03:30",
      "Wed 07:00",
    ]);
    const gaps = gapsOf(made.rows, utc("16:00"));
    for (const gap of gaps) expect(gap.min, `gap before ${local(gap.to)}`).toBeLessThanOrEqual(240);
    expect(gaps[0]!.min).toBeLessThanOrEqual(210);
    writeTimeline(
      "timeline-c",
      [
        "## (c) A 7-week-old on formula with three feeds logged, plan made at 4:30 PM",
        "",
        "Bottles were logged at 8:00 AM, 12:00 PM and 4:00 PM, which is 4 hours apart. The model planned one nap, bedtime and one bottle at 7:45 PM, 3 hours 45 after the last one. At this age (29–56 days) the longest gap is 3 hours 30 by day and 4 hours at night, and the baby's own 4-hour rhythm is held to 3 hours 30. So the server brought the model's bottle 15 minutes earlier, to 7:30 PM (the line on the Home screen and the reason on the item say so), and added the feeds after it: 4 hours apart in the night, 3 hours 30 by day.",
      ],
      utc("16:30"),
      made.rows,
      pushed.body.update.statusLine,
      ["feed-1"],
    );
  });
});

describe("LUL-114: a feed of the model that the server brings earlier", () => {
  const ctx = setupApi();

  async function movedBottle(statusLine: string) {
    const { token } = await signIn(ctx, { days: 49, feedingTypes: ["formula"] });
    ctx.setNow(utc("16:30"));
    const bottle = row("feed-1", "feed", at("19:25"), at("19:45"), at("20:05"), "The bottles have been about four hours apart.", {
      method: "bottle",
      volumeMl: { min: 100, max: 120 },
    });
    const bedtime = row("bedtime", "bedtime", at("20:45"), at("21:00"), at("21:30"), "Usual bedtime.", { durationMin: 570 });
    ctx.openrouter.script(calls(plan([row("nap-4", "nap", at("17:05"), at("17:15"), at("17:30"), "Nap."), bedtime, bottle], statusLine), reply("Planned.")));
    const pushed = await push(token, ["08:00", "12:00", "16:00"].map((time) => event("feed_bottle", at(time), { volumeMl: 110 })));
    expect(pushed.status).toBe(200);
    return pushed.body.update as { statusLine: string; plan: { status: string; rows: (Row & { why?: string; volumeMl?: unknown })[] } };
  }
  const CUE = ` ${CUE_LINE}`;

  it("keeps the row's amount and window, and gives it a reason of its own", async () => {
    const update = await movedBottle("Next bottle around 7:45 PM.");
    expect(update.plan.status).toBe("fresh");
    expect(update.plan.rows.find((r) => r.id === "feed-1")).toMatchObject({
      earliest: utc("19:10"),
      likely: utc("19:30"),
      latest: utc("19:50"),
      volumeMl: { min: 100, max: 120 },
      why: "A little earlier: at this age feeds are no more than 3½ hours apart.",
    });
    expect(update.statusLine).toBe(`Next bottle around 7:30 PM.${CUE}`);
  });

  it("replaces the old time as it is written: 24-hour (the app's answer is then put in AM/PM, as every line)", async () => {
    expect((await movedBottle("Next bottle around 19:45, nap at 17:15.")).statusLine).toBe(
      `Next bottle around 7:30 PM, nap at 5:15 PM.${CUE}`,
    );
  });

  it("leaves a line that does not hold the old time verbatim", async () => {
    expect((await movedBottle("Next bottle at a quarter to eight; nap at 5:15 PM.")).statusLine).toBe(
      `Next bottle at a quarter to eight; nap at 5:15 PM.${CUE}`,
    );
  });

  it("does not take another time for the old one: 17:45 is not 7:45", async () => {
    expect((await movedBottle("Wake by 17:45.")).statusLine).toBe(`Wake by 5:45 PM.${CUE}`);
  });
});

describe("LUL-114 review: a baby last fed longer ago than the longest gap", () => {
  const ctx = setupApi();

  it("shows a feed as due now, keeps it over a re-plan, and clears it when a feed is logged", async () => {
    const { token } = await signIn(ctx, { days: 5, feedingTypes: ["formula"] });
    // 19:00: the one logged bottle was at 14:59, 4 h 01 ago. On 3 h it came due at 17:59 and
    // its hour is over: nothing would be shown as due.
    ctx.setNow(utc("19:00"));
    ctx.openrouter.script(...sleepsOnlyAfterLoggedFeed());
    const pushed = await push(token, [event("feed_bottle", at("14:59"), { volumeMl: 60 })]);
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    const made = pushed.body.update.plan as PlanDto;
    expect(made.status).toBe("fresh");
    const due = feedsOf(made.rows)[0] as Row & { dueAt?: string; why?: string };
    expect(due).toMatchObject({
      dueNow: true,
      dueAt: utc("19:00"),
      why: "No feed logged since 2:59 PM. If Milo hasn't fed, offer a feed now; newborns need a feed at least every 3 hours.",
    });
    expect(feedsOf(made.rows)[1]!.likely).toBe(utc("22:00"));

    // 19:30: a diaper is logged and the model plans again. The same row, due since 19:00.
    ctx.setNow(utc("19:30"));
    ctx.openrouter.script(...sleepsOnlyAfterLoggedFeed());
    const again = await push(token, [event("diaper", at("19:28"), { kind: "wet" })]);
    expect(again.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    const kept = again.body.update.plan as PlanDto;
    expect(feedsOf(kept.rows)[0]).toMatchObject({ id: due.id, dueNow: true, dueAt: utc("19:00"), why: due.why });
    expect(feedsOf(kept.rows)[1]!.likely).toBe(utc("22:00"));
    expect(kept.rows.filter((row) => (row as { why?: string }).why === due.why)).toHaveLength(1);

    // 19:40: the bottle is given and logged. The row is gone and the plan counts from the bottle.
    ctx.setNow(utc("19:45"));
    ctx.openrouter.script(...sleepsOnlyAfterLoggedFeed());
    const fed = await push(token, [event("feed_bottle", at("19:40"), { volumeMl: 60 })]);
    expect(fed.status).toBe(200);
    const after = fed.body.update.plan as PlanDto;
    expect(after.rows.filter((row) => (row as { why?: string }).why === due.why)).toEqual([]);
    expect(after.rows.filter((row) => row.dueNow)).toEqual([]);
    expect(feedsOf(after.rows)[0]!.likely).toBe(utc("22:40"));
  });
});

describe("LUL-137 e2e: pumped spacing, 7-day bottle volume gate across loadContext, breast stripping, and mixed pattern", () => {
  const ctx = setupApi();

  it("pumped-only newborn uses breast-milk spacing + bottle method, unlocks rounded volumeMl from 3 bottles spanning 6 days, and strips volumeMl on nursing rows", async () => {
    const { token } = await signIn(ctx, { days: 21, feedingTypes: ["pumped"] });
    // Seed 2 bottles from 6 days ago and 4 days ago (beyond LOAD_HOURS = 66h, inside 7d).
    ctx.setNow(utc("12:00", -6));
    ctx.openrouter.script(...sleepsOnlyAfterLoggedFeed());
    await push(token, [event("feed_bottle", at("11:30", -6), { milk: "breast_milk", takenMl: 112 })]);

    ctx.setNow(utc("12:00", -4));
    ctx.openrouter.script(...sleepsOnlyAfterLoggedFeed());
    await push(token, [event("feed_bottle", at("11:30", -4), { milk: "breast_milk", takenMl: 118 })]);

    // Still only 2 bottles in last 7 days -> no volumeMl on synthesized or model-sent bottle rows.
    ctx.setNow(utc("18:00"));
    ctx.openrouter.script(
      calls(
        plan([
          ...EVENING,
          row("feed-model", "feed", at("19:45"), at("20:00"), at("20:15"), "Next bottle.", {
            method: "bottle",
            volumeMl: { min: 112, max: 128 },
          }),
        ]),
        reply("Planned."),
      ),
    );
    const under = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(under.status).toBe(200);
    const underFeeds = feedsOf(under.body.plan.rows) as (Row & { method?: string; volumeMl?: unknown })[];
    expect(underFeeds.find((r) => r.id === "feed-model")?.volumeMl).toBeUndefined();
    for (const r of underFeeds) {
      expect(r.method).toBe("bottle");
      expect(r.volumeMl).toBeUndefined();
    }

    // Log 3rd bottle today -> 3 bottles in [now - 7d, now] unlocks bottle volumes across loadContext!
    ctx.setNow(utc("19:00"));
    ctx.openrouter.script(
      calls(
        plan([
          ...EVENING,
          row("feed-model-bottle", "feed", at("20:45"), at("21:00"), at("21:15"), "Next bottle.", {
            method: "bottle",
            volumeMl: { min: 112, max: 128 },
          }),
          row("feed-model-breast", "feed", at("23:45"), at("00:00", 1), at("00:15", 1), "Nursing row.", {
            method: "breast",
            volumeMl: { min: 110, max: 130 },
          }),
        ]),
        reply("Planned."),
      ),
    );
    const unlocked = await push(token, [
      event("feed_bottle", at("18:50"), { milk: "breast_milk", takenMl: 123 }),
    ]);
    expect(unlocked.status).toBe(200);
    // Context exposes 7-day bottle count & rounded estimate.
    expect(ctx.openrouter.chats.at(-1)!.context.bottleHistoryLast7d).toMatchObject({
      count: 3,
      estimatedVolumeMl: { min: 115, max: 120 },
    });
    // Breast-milk spacing for pumped-only newborn (120 min at 21 days).
    expect(ctx.openrouter.chats.at(-1)!.context.newbornFeeds).toMatchObject({ spacingMin: 120 });

    const unlockedRows = unlocked.body.update.plan.rows as (Row & {
      method?: string;
      volumeMl?: { min: number; max: number };
      why?: string;
    })[];
    // Model bottle row rounded to nearest 5 ml.
    expect(unlockedRows.find((r) => r.id === "feed-model-bottle")?.volumeMl).toEqual({
      min: 110,
      max: 130,
    });
    // Nursing row ALWAYS stripped of volumeMl even with >= 3 bottles in 7d.
    expect(unlockedRows.find((r) => r.id === "feed-model-breast")?.volumeMl).toBeUndefined();
    // Server-synthesized newborn rows get method: "bottle" + rounded 7d estimate {115, 120}.
    const serverRows = unlockedRows.filter(
      (r) => r.kind === "feed" && r.id !== "feed-model-bottle" && r.id !== "feed-model-breast",
    );
    expect(serverRows.length).toBeGreaterThan(0);
    for (const r of serverRows) {
      expect(r.method).toBe("bottle");
      expect(r.volumeMl).toEqual({ min: 115, max: 120 });
      expect(r.why ?? "").not.toMatch(/breast milk|formula/i);
    }
  });
});
