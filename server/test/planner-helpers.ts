/**
 * Helpers for the planner tests: local times, events, plan rows in the words the model uses,
 * and the recorder that writes a JSON transcript and a plan timeline per scenario.
 */
import { randomUUID } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";

import { messageText } from "@/lib/llm/cache";

import { request, type ApiTestContext, type RequestOptions } from "./harness";
import { tool, type MockToolCall } from "./openrouter-mock";

/** The scenarios run in New York in December: five hours behind UTC, no clock change. */
export const TIME_ZONE = "America/New_York";
export const DAY = "2026-12-08";

function addDay(date: string, days: number): string {
  return new Date(Date.parse(`${date}T00:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10);
}

/** "15:10" on the scenario day (or `dayOffset` days later) as the model writes it. */
export function at(time: string, dayOffset = 0): string {
  return `${addDay(DAY, dayOffset)}T${time}:00-05:00`;
}

/** The same moment as the server stores and returns it. */
export function utc(time: string, dayOffset = 0): string {
  return new Date(at(time, dayOffset)).toISOString();
}

export interface TestEvent {
  id: string;
  type: string;
  startAt: string;
  endAt?: string | null;
  payload: Record<string, unknown>;
  updatedAt?: string;
}

export function event(
  type: string,
  start: string,
  payload: Record<string, unknown> = {},
  end?: string | null,
): TestEvent {
  return {
    id: randomUUID(),
    type,
    startAt: start,
    ...(end === undefined ? {} : { endAt: end }),
    payload,
  };
}

/** A plan row as the model sends it to update_plan. */
export function row(
  id: string,
  kind: "nap" | "bedtime" | "dream_feed" | "feed",
  earliest: string,
  likely: string,
  latest: string,
  why: string,
  extra: Record<string, unknown> = {},
) {
  return { id, kind, earliest, likely, latest, why, ...extra };
}

export const plan = (rows: unknown[], statusLine?: string): MockToolCall =>
  tool("update_plan", { rows, ...(statusLine ? { statusLine } : {}) });
export const gradient = (rowId: string, zones: Record<string, unknown>): MockToolCall =>
  tool("set_sleep_gradient", { rowId, ...zones });
export const reply = (text: string): MockToolCall => tool("reply", { text });

/** The stir ladder of spec 5.6.3, for a nap of a three-month-old. */
export const LADDER = [
  {
    fromMin: 0,
    toMin: 50,
    effort: "real",
    steps: ["Pause 1 to 2 min", "Pacifier", "Hand on chest", "Shush"],
    limitMin: 15,
    then: "Get him up. Next wake window shorter, about 60 to 75 min.",
  },
  {
    fromMin: 50,
    toMin: 85,
    effort: "light",
    steps: ["Pacifier", "Hand on chest"],
    limitMin: 10,
    then: "Accept it. Next wake window about 75 min.",
  },
  { fromMin: 85, effort: "none", steps: [], then: "Get him up. It was a full nap." },
];

/* ---- The recorder -------------------------------------------------------------------------- */

interface Step {
  at: string;
  what: string;
  /** Something the test read from the server and wants on record, for example prompt points. */
  noted?: unknown;
  request?: { method: string; path: string; body?: unknown };
  response?: { status: number; body: unknown };
  model: { tools: string[]; trigger: string | null; reasoning?: unknown; answer: unknown }[];
}

interface TimelineEntry {
  at: string;
  after: string;
  status: string;
  note?: string;
  statusLine?: string;
  rows: { id: string; kind: string; likely: string; window: string; zones?: string }[];
}

const hhmm = (iso: string | undefined): string =>
  iso
    ? new Intl.DateTimeFormat("en-GB", {
        timeZone: TIME_ZONE,
        hour: "2-digit",
        minute: "2-digit",
      }).format(new Date(iso))
    : "";

export const ARTIFACTS_DIR =
  process.env.LULL_ARTIFACTS_DIR ?? path.resolve(import.meta.dirname, "../test-artifacts/planner");

/**
 * Records a scenario: every request, what the model was asked and what it answered, and the
 * plan after each step. `finish()` writes `<name>.transcript.json` and `<name>.timeline.md`
 * into `server/test-artifacts/planner/`.
 */
export function recorder(ctx: ApiTestContext, name: string) {
  const steps: Step[] = [];
  const timeline: TimelineEntry[] = [];
  // Model calls made before the recording began (the test's setup) are not part of it.
  let seenChats = ctx.openrouter.chats.length;
  let lastPlanId: string | undefined;
  const notes: { at: string; what: string; noted: unknown }[] = [];

  const modelSince = (): Step["model"] => {
    const fresh = ctx.openrouter.chats.slice(seenChats);
    seenChats = ctx.openrouter.chats.length;
    return fresh.map((call) => {
      const opening = [...call.body.messages]
        .reverse()
        .find(
          (message) =>
            message.role === "user" && messageText(message.content).startsWith("Context (JSON):"),
        );
      const trigger = opening ? (messageText(opening.content).split("\n\n").at(-1) ?? null) : null;
      const response = call.response as { choices?: { message: unknown }[] } | { fail: unknown };
      return {
        tools: call.tools,
        trigger,
        ...(call.body.reasoning ? { reasoning: call.body.reasoning } : {}),
        answer:
          typeof response === "object" && "choices" in response
            ? response.choices?.[0]?.message
            : response,
      };
    });
  };

  const notePlan = (what: string, update: any) => {
    const current = update?.plan;
    if (!current || current.id === lastPlanId) return;
    lastPlanId = current.id;
    timeline.push({
      at: ctx.now().toISOString(),
      after: what,
      status: current.status,
      ...(current.note ? { note: current.note } : {}),
      ...(update.statusLine ? { statusLine: update.statusLine } : {}),
      rows: current.rows.map((planRow: any) => {
        const g = planRow.gradient;
        const zones = g
          ? [
              g.idealDown || g.mustDownBy
                ? `down ${hhmm(g.idealDown)}/must ${hhmm(g.mustDownBy)}`
                : "",
              g.shouldWakeBy || g.mustWakeBy
                ? `wake by ${hhmm(g.shouldWakeBy)}/must ${hhmm(g.mustWakeBy)}`
                : "",
            ]
              .filter(Boolean)
              .join(", ")
          : undefined;
        return {
          id: planRow.id,
          kind: planRow.kind,
          likely: hhmm(planRow.likely),
          window: `${hhmm(planRow.earliest)}–${hhmm(planRow.latest)}`,
          ...(zones ? { zones } : {}),
        };
      }),
    });
  };

  return {
    steps,
    timeline,
    /** Sends a request and records it with the model calls it caused. */
    async send(
      what: string,
      method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE",
      pathAndQuery: string,
      options: RequestOptions = {},
    ) {
      const response = await request(method, pathAndQuery, options);
      steps.push({
        at: ctx.now().toISOString(),
        what,
        request: {
          method,
          path: pathAndQuery,
          ...(options.body === undefined ? {} : { body: options.body }),
        },
        response: { status: response.status, body: response.body },
        model: modelSince(),
      });
      notePlan(what, response.body?.update ?? response.body);
      return response;
    },
    /** Records something the server did without a request, for example a hard-limit re-plan. */
    async server<T>(
      what: string,
      work: () => Promise<T>,
      update?: (result: T) => unknown,
    ): Promise<T> {
      const result = await work();
      steps.push({ at: ctx.now().toISOString(), what, model: modelSince() });
      if (update) notePlan(what, update(result));
      return result;
    },
    /** Puts a fact on record, in the transcript and under the timeline. */
    note(what: string, noted: unknown) {
      const entry = { at: ctx.now().toISOString(), what, noted };
      steps.push({ ...entry, model: [] });
      notes.push(entry);
    },
    finish() {
      mkdirSync(ARTIFACTS_DIR, { recursive: true });
      writeFileSync(
        path.join(ARTIFACTS_DIR, `${name}.transcript.json`),
        `${JSON.stringify({ scenario: name, timeZone: TIME_ZONE, steps, timeline, notes }, null, 2)}\n`,
      );
      const lines = [
        `# Plan timeline: ${name}`,
        "",
        `Times are local (${TIME_ZONE}). One block per new plan the app received.`,
        "",
      ];
      for (const entry of timeline) {
        lines.push(`## ${hhmm(entry.at)} after: ${entry.after}`, "");
        lines.push(`Status: **${entry.status}**${entry.note ? ` (${entry.note})` : ""}`);
        if (entry.statusLine) lines.push(`Status line: ${entry.statusLine}`);
        lines.push("", "| Row | Kind | Likely | Window | Zones |", "|---|---|---|---|---|");
        for (const planRow of entry.rows) {
          lines.push(
            `| ${planRow.id} | ${planRow.kind} | ${planRow.likely} | ${planRow.window} | ${planRow.zones ?? ""} |`,
          );
        }
        lines.push("");
      }
      if (notes.length > 0) {
        lines.push("## On record", "");
        for (const entry of notes) {
          lines.push(`- ${hhmm(entry.at)} ${entry.what}: \`${JSON.stringify(entry.noted)}\``);
        }
        lines.push("");
      }
      writeFileSync(path.join(ARTIFACTS_DIR, `${name}.timeline.md`), `${lines.join("\n")}\n`);
    },
  };
}

/** Pushes events the way the app does and returns the answer. */
export async function push(token: string, events: TestEvent[]) {
  return request("POST", "/api/events", { token, body: { events } });
}
