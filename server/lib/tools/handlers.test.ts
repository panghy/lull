import { describe, expect, it } from "vitest";

import { OVERDUE_WINDOW_MS } from "../live-activities/project";
import type { PlanRow } from "../planner/types";

import { runTool, type TurnDraft } from "./handlers";

const NOW = new Date("2026-12-16T21:00:00.000Z");

const dreamFeed: PlanRow = {
  id: "dream-feed",
  kind: "dream_feed",
  earliest: "2026-12-16T22:15:00.000Z",
  likely: "2026-12-16T22:30:00.000Z",
  latest: "2026-12-16T23:00:00.000Z",
};
const nap: PlanRow = {
  id: "nap-2",
  kind: "nap",
  earliest: "2026-12-16T21:30:00.000Z",
  likely: "2026-12-16T21:45:00.000Z",
  latest: "2026-12-16T22:00:00.000Z",
};

function draft(rows: PlanRow[] = [dreamFeed, nap]): TurnDraft {
  return {
    context: { now: NOW, baby: { pronoun: "she" } },
    rows,
  } as unknown as TurnDraft;
}

const actions = [{ choice: "feeding" }, { choice: "skip" }];
const overdueEnd = new Date(Date.parse(dreamFeed.latest) + OVERDUE_WINDOW_MS).toISOString();

describe("show_decision for the dream feed", () => {
  it("sets the deadline to the end of the overdue window when the model omits it", async () => {
    const d = draft();
    const out = await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
    });
    expect(out.ok).toBe(true);
    expect(d.decision).toMatchObject({ id: "dream-feed:dream_feed", deadline: overdueEnd });
  });

  it("moves a deadline at row.latest out to the end of the overdue window", async () => {
    const d = draft();
    await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
      deadline: dreamFeed.latest,
    });
    expect(d.decision?.deadline).toBe(overdueEnd);
  });

  it("caps a deadline later than the overdue window", async () => {
    const d = draft();
    await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
      deadline: "2026-12-17T05:00:00.000Z",
    });
    expect(d.decision?.deadline).toBe(overdueEnd);
  });

  it("uses likely when it is after latest", async () => {
    const odd = { ...dreamFeed, likely: "2026-12-16T23:30:00.000Z" };
    const d = draft([odd]);
    await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
    });
    expect(d.decision?.deadline).toBe(
      new Date(Date.parse(odd.likely) + OVERDUE_WINDOW_MS).toISOString(),
    );
  });

  it("leaves other decisions' deadlines alone", async () => {
    const d = draft();
    await runTool(d, "show_decision", {
      text: "Wake Mia by 22:00",
      actions: [{ choice: "waking_now" }, { choice: "let_sleep" }],
      rowId: "nap-2",
      point: "should_wake_by",
      deadline: "2026-12-16T22:00:00.000Z",
    });
    expect(d.decision?.deadline).toBe("2026-12-16T22:00:00.000Z");
  });
});
