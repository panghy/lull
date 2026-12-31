/**
 * The tool schemas in `shared/schemas/` are written from `lib/tools/schemas.ts`.
 *
 *   pnpm schemas:generate    writes the files
 *   pnpm test                fails when a file and the code differ
 */
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";

import { describe, expect, it } from "vitest";

import {
  supportedTools,
  toolDefinitions,
  toolsForTurn,
  WIRE_TOOL_DESCRIPTIONS,
  wireJsonSchemaOf,
} from "./registry";
import {
  DECISION_CHOICES,
  FULL_MANIFEST,
  jsonSchemaOf,
  TOOL_ARGS,
  TOOL_DESCRIPTIONS,
  TOOL_NAMES,
  toolRef,
  type ToolName,
} from "./schemas";

const SHARED = path.resolve(import.meta.dirname, "../../../shared/schemas");
const update = process.env.UPDATE_SCHEMAS === "1";

function fileFor(name: ToolName): { file: string; text: string } {
  const document = {
    $schema: "https://json-schema.org/draft/2020-12/schema",
    $id: `https://lull.family/schemas/tools/${toolRef(name)}.json`,
    title: name,
    description: TOOL_DESCRIPTIONS[name],
    ...jsonSchemaOf(name),
  };
  return {
    file: path.join(SHARED, "tools", `${toolRef(name)}.json`),
    text: `${JSON.stringify(document, null, 2)}\n`,
  };
}

const manifest = {
  file: path.join(SHARED, "manifest.json"),
  text: `${JSON.stringify(
    {
      about:
        "Every tool of the server's registry. An app build sends the ones it supports as " +
        "toolManifest (PATCH /api/device); the model gets only those. Written by " +
        "`pnpm schemas:generate` in server/.",
      tools: FULL_MANIFEST,
      decisionChoices: DECISION_CHOICES,
    },
    null,
    2,
  )}\n`,
};

describe("shared/schemas", () => {
  if (update) {
    it("writes the files", () => {
      rmSync(path.join(SHARED, "tools"), { recursive: true, force: true });
      mkdirSync(path.join(SHARED, "tools"), { recursive: true });
      for (const name of TOOL_NAMES) writeFileSync(fileFor(name).file, fileFor(name).text);
      writeFileSync(manifest.file, manifest.text);
    });
    return;
  }

  it.each(TOOL_NAMES)("has the schema of %s as the server defines it", (name) => {
    const { file, text } = fileFor(name);
    const onDisk = existsSync(file) ? readFileSync(file, "utf8") : "(missing)";

    expect(onDisk, "run `pnpm schemas:generate` in server/ and commit the result").toBe(text);
  });

  it("has the manifest, and no schema of a tool the server does not know", () => {
    expect(readFileSync(manifest.file, "utf8"), "run `pnpm schemas:generate`").toBe(manifest.text);
    expect(readdirSync(path.join(SHARED, "tools")).sort()).toEqual(
      TOOL_NAMES.map((name) => `${toolRef(name)}.json`).sort(),
    );
  });
});

describe("the tool registry", () => {
  it("has the tools of the MVP, version 1 of each", () => {
    expect(FULL_MANIFEST).toEqual([
      "update_plan@1",
      "edit_plan_rows@1",
      "set_sleep_gradient@1",
      "show_decision@1",
      "ask_question@1",
      "set_profile_fact@1",
      "reply@1",
      "log_event@1",
      "edit_event@1",
      "delete_event@1",
      "get_events@1",
      "get_daily_summaries@1",
      "get_profile@1",
      "get_age_reference@1",
    ]);
  });

  it("does not have the tools that are not in the MVP", () => {
    for (const name of [
      "schedule_nudge",
      "show_playbook",
      "show_norms",
      "get_trends",
      "get_attachment",
      "propose_event",
      "propose_edit",
    ]) {
      expect(TOOL_NAMES).not.toContain(name);
    }
  });

  it("gives every tool a description and a closed object schema a model can be sent", () => {
    for (const name of TOOL_NAMES) {
      const schema = jsonSchemaOf(name);
      expect(TOOL_DESCRIPTIONS[name].length, name).toBeGreaterThan(20);
      expect(schema, name).toMatchObject({ type: "object", additionalProperties: false });
      expect(schema.$schema, name).toBeUndefined();
    }
    expect(toolDefinitions(["reply"])).toEqual([
      {
        type: "function",
        function: {
          name: "reply",
          description: WIRE_TOOL_DESCRIPTIONS.reply,
          parameters: wireJsonSchemaOf("reply"),
        },
      },
    ]);
  });

  it("offers only tools that are in the manifest at the version the server has", () => {
    expect(
      supportedTools(["reply@1", "update_plan@2", "nope@1", "REPLY@1", "get_profile"]),
    ).toEqual(["reply"]);
    expect(supportedTools([])).toEqual([]);
    expect(supportedTools(FULL_MANIFEST)).toEqual(TOOL_NAMES);
  });

  it("offers edit_plan_rows with update_plan@1 only, whether or not the app lists it (LUL-68)", () => {
    expect(supportedTools(["update_plan@1", "reply@1"])).toEqual([
      "update_plan",
      "edit_plan_rows",
      "reply",
    ]);
    expect(supportedTools(["edit_plan_rows@1", "reply@1"])).toEqual(["reply"]);
    expect(supportedTools(["update_plan@2", "edit_plan_rows@1"])).toEqual([]);
  });

  it("narrows the tools by the kind of turn", () => {
    expect(toolsForTurn(FULL_MANIFEST, "onboarding_questions")).toEqual(["ask_question"]);
    expect(toolsForTurn(FULL_MANIFEST, "onboarding_answers")).toEqual([
      "set_profile_fact",
      "reply",
    ]);
    expect(toolsForTurn(FULL_MANIFEST, "plan")).not.toContain("log_event");
    expect(toolsForTurn(FULL_MANIFEST, "plan")).toContain("reply");
    expect(toolsForTurn(FULL_MANIFEST, "chat")).toEqual(
      TOOL_NAMES.filter((name) => name !== "reply"),
    );
    expect(toolsForTurn(FULL_MANIFEST, "chat")).not.toContain("reply");
    expect(toolsForTurn(["log_event@1"], "plan")).toEqual([]);
  });
});

describe("tool arguments", () => {
  const ok = (name: ToolName, args: unknown) => TOOL_ARGS[name].safeParse(args).success;
  const row = {
    id: "nap-1",
    kind: "nap",
    earliest: "2026-12-08T12:30:00-05:00",
    likely: "2026-12-08T12:45:00-05:00",
    latest: "2026-12-08T13:00:00-05:00",
    why: "Midday nap.",
  };

  it("accepts a plan row (including feed rows) and refuses unknown fields, bad ids, bad kinds and times without an offset", () => {
    expect(ok("update_plan", { rows: [row] })).toBe(true);
    expect(ok("update_plan", { rows: [{ ...row, durationMin: 60 }] })).toBe(true);
    expect(ok("update_plan", { rows: [{ ...row, durationMin: 15 }] })).toBe(true);
    expect(ok("update_plan", { rows: [{ ...row, durationMin: 900 }] })).toBe(true);
    expect(ok("update_plan", { rows: [{ ...row, durationMin: 14 }] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, durationMin: 901 }] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, durationMin: 45.5 }] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, likely: "2026-12-08T17:45:00Z" }] })).toBe(true);
    expect(
      ok("update_plan", {
        rows: [
          {
            ...row,
            id: "feed-1",
            kind: "feed",
            method: "bottle",
            volumeMl: { min: 100, max: 130 },
            confidence: "high",
            why: "Usually feeds every 3 hours.",
          },
        ],
      }),
    ).toBe(true);
    expect(
      ok("update_plan", {
        rows: [
          {
            ...row,
            id: "feed-n1",
            kind: "feed",
            method: "breast",
            dueNow: true,
            why: "Usual night feed.",
          },
        ],
      }),
    ).toBe(true);
    expect(ok("update_plan", { rows: [{ ...row, kind: "feed", dueNow: "yes" }] })).toBe(false);
    expect(ok("update_plan", { rows: [] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, extra: 1 }] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, id: "Nap 1" }] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, kind: "meal" }] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, kind: "feed", method: "solids" }] })).toBe(false);
    expect(
      ok("update_plan", { rows: [{ ...row, kind: "feed", volumeMl: { min: -1, max: 120 } }] }),
    ).toBe(false);
    expect(
      ok("update_plan", { rows: [{ ...row, kind: "feed", volumeMl: { min: 100, max: 501 } }] }),
    ).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, kind: "feed", why: "x".repeat(201) }] })).toBe(
      false,
    );
    expect(ok("update_plan", { rows: [{ ...row, likely: "2026-12-08T12:45:00" }] })).toBe(false);
    expect(ok("update_plan", { rows: [{ ...row, likely: "12:45" }] })).toBe(false);
    expect(
      ok("update_plan", {
        rows: Array.from({ length: 24 }, (_, i) => ({ ...row, id: `row-${i}` })),
      }),
    ).toBe(true);
    expect(
      ok("update_plan", {
        rows: Array.from({ length: 25 }, (_, i) => ({ ...row, id: `row-${i}` })),
      }),
    ).toBe(false);
  });

  it("limits a decision to two or three actions with known choices", () => {
    const action = (choice: string) => ({ label: "x", choice });
    expect(
      ok("show_decision", {
        text: "Wake him?",
        actions: [action("waking_now"), action("let_sleep")],
      }),
    ).toBe(true);
    expect(ok("show_decision", { text: "Wake him?", actions: [action("waking_now")] })).toBe(false);
    expect(
      ok("show_decision", {
        text: "Wake him?",
        actions: [action("waking_now"), action("wake_now")],
      }),
    ).toBe(false);
    expect(
      ok("show_decision", {
        text: "Wake him?",
        actions: ["waking_now", "ten_more", "let_sleep", "skip"].map(action),
      }),
    ).toBe(false);
  });

  it("limits a question to two to four options and expiresInMin to 5..15", () => {
    const question = (options: string[], expiresInMin?: number) => ({
      questions: [{ text: "Hungry?", options }],
      ...(expiresInMin === undefined ? {} : { expiresInMin }),
    });
    expect(ok("ask_question", question(["Yes", "No"]))).toBe(true);
    expect(ok("ask_question", question(["Yes", "No"], 5))).toBe(true);
    expect(ok("ask_question", question(["Yes", "No"], 15))).toBe(true);
    expect(ok("ask_question", question(["Yes", "No"], 4))).toBe(false);
    expect(ok("ask_question", question(["Yes", "No"], 16))).toBe(false);
    expect(ok("ask_question", question(["Yes"]))).toBe(false);
    expect(ok("ask_question", question(["1", "2", "3", "4", "5"]))).toBe(false);
    expect(ok("ask_question", { questions: [] })).toBe(false);
    expect(TOOL_DESCRIPTIONS.reply).toBe(
      "Say one short plain-text line to the parent on a re-plan or onboarding turn.",
    );
  });

  it("names the allowed values of a decision, in the schema and in the tool description", () => {
    // A real model sent these two with an extra pair of quotes on its first try.
    const schema = jsonSchemaOf("show_decision") as any;
    const { recommended, point, actions } = schema.properties;

    expect(recommended.enum).toEqual([...DECISION_CHOICES]);
    expect(point.enum).toEqual(["must_down_by", "should_wake_by", "must_wake_by", "dream_feed"]);
    expect(actions.items.properties.choice.enum).toEqual([...DECISION_CHOICES]);
    for (const field of [recommended, point, actions.items.properties.choice]) {
      expect(field.description).toContain("without extra quotes");
    }
    expect(recommended.description).toContain("one of the choices of your actions");
    for (const value of point.enum) expect(point.description).toContain(value);
    for (const value of [...DECISION_CHOICES, ...point.enum]) {
      expect(TOOL_DESCRIPTIONS.show_decision).toContain(value);
    }
  });

  it("LUL-99: asks for AM/PM in the card text and the status line, and for the card's row and point", () => {
    const card = jsonSchemaOf("show_decision") as any;
    expect(card.properties.text.description).toContain('Clock times with AM/PM ("4:00 PM")');
    expect(card.properties.rowId.description).toContain(
      "Set it, with point, whenever the card states a time of that row",
    );
    expect(TOOL_DESCRIPTIONS.show_decision).toContain(
      'Write clock times with AM/PM ("4:00 PM"), and set rowId and point when the card is ' +
        "about a time of a plan row.",
    );
    for (const name of ["update_plan", "edit_plan_rows"] as const) {
      const schema = jsonSchemaOf(name) as any;
      expect(schema.properties.statusLine.description).toContain('Clock times with AM/PM ("7:00 PM")');
    }
  });

  it("says that the three times of a plan row are when the sleep starts", () => {
    const row = (jsonSchemaOf("update_plan") as any).properties.rows.items.properties;

    expect(row.earliest.description).toContain("The earliest the baby may fall asleep");
    expect(row.likely.description).toContain("When the baby most likely falls asleep");
    expect(row.latest.description).toContain("The latest the baby should fall asleep");
    expect(row.sleepEventId.description).toContain(
      "the server keeps the times this row was planned with",
    );
    expect(TOOL_DESCRIPTIONS.update_plan).toContain("when a sleep or feed starts");
  });

  it("does not let the model log a decision: that is the parent's tap", () => {
    const logged = (type: string) => ({ type, startAt: "2026-12-08T12:45:00-05:00" });
    expect(ok("log_event", logged("sleep"))).toBe(true);
    expect(ok("log_event", logged("settled"))).toBe(true);
    expect(ok("log_event", logged("day_start"))).toBe(true);
    expect(ok("log_event", logged("status"))).toBe(true);
    expect(ok("log_event", logged("decision"))).toBe(false);
    expect(ok("log_event", logged("bath"))).toBe(false);
    expect(
      ok("edit_event", {
        eventId: "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11",
        type: "settled",
        payload: { sleepId: "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11" },
      }),
    ).toBe(true);
    expect(
      ok("edit_event", {
        eventId: "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11",
        type: "day_start",
      }),
    ).toBe(true);
    expect(
      ok("get_events", {
        from: "2026-12-07T00:00:00Z",
        to: "2026-12-08T00:00:00Z",
        types: [
          "sleep",
          "feed_breast",
          "feed_bottle",
          "diaper",
          "cue",
          "stir",
          "settled",
          "day_start",
          "decision",
          "note",
          "status",
        ],
      }),
    ).toBe(true);
  });

  it("documents optional note, settled, and day_start in log_event and edit_event schemas", () => {
    const logSchema = jsonSchemaOf("log_event") as { properties: { payload: { description: string } } };
    const editSchema = jsonSchemaOf("edit_event") as {
      properties: { payload: { description: string } };
    };
    expect(logSchema.properties.payload.description).toMatch(/sleep:.*note/);
    expect(logSchema.properties.payload.description).toMatch(/feed_breast:.*note/);
    expect(logSchema.properties.payload.description).toMatch(/feed_bottle:.*note/);
    expect(logSchema.properties.payload.description).toMatch(/diaper:.*note/);
    expect(logSchema.properties.payload.description).toMatch(/settled:/);
    expect(logSchema.properties.payload.description).toMatch(/day_start:/);
    expect(editSchema.properties.payload.description).toMatch(/note/);
  });

  it("takes no arguments for get_profile", () => {
    expect(ok("get_profile", {})).toBe(true);
    expect(ok("get_profile", { anything: 1 })).toBe(false);
  });

  it("LUL-177: describes edit_plan_rows for small changes to an existing plan and update_plan when shifted or missing", () => {
    expect(TOOL_DESCRIPTIONS.edit_plan_rows).toContain(
      "Use it for small changes to the plan as it is now, or to fix the rows a server check " +
        "names. If the day has shifted, or there is no plan yet, send update_plan with the whole " +
        "plan.",
    );
    expect(TOOL_DESCRIPTIONS.edit_plan_rows).not.toContain("a re-plan sends update_plan first");
  });
});
