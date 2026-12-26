import { beforeEach, describe, expect, it, vi } from "vitest";

import type { EventRow } from "@/lib/serialize";

const NOW = new Date("2026-12-08T15:00:00.000Z");
const ID = "0f4d2c1e-6a7b-4c8d-9e0f-1a2b3c4d5e6f";

const mocks = vi.hoisted(() => ({
  patchEventWithBefore: vi.fn(),
  planAfterEventChange: vi.fn(),
  emitEventsWritten: vi.fn(),
  reloadEvents: vi.fn(),
  resolveBaby: vi.fn(),
}));

vi.mock("@/lib/auth/session", () => ({
  authedRoute:
    (
      handler: (
        request: Request,
        context: unknown,
        params: unknown,
      ) => Promise<Response>,
    ) =>
    async (request: Request, context: { params: Promise<unknown> }) =>
      handler(
        request,
        {
          db: {},
          session: {
            familyId: "f1",
            deviceId: "d1",
            memberId: "m1",
            platform: "ios",
          },
          now: NOW,
        },
        await context.params,
      ),
}));
vi.mock("@/lib/account", () => ({ resolveBaby: mocks.resolveBaby }));
vi.mock("@/lib/events/hooks", () => ({
  emitEventsWritten: mocks.emitEventsWritten,
}));
vi.mock("@/lib/events/open-sleep", () => ({
  OpenSleepConflict: class OpenSleepConflict extends Error {},
}));
vi.mock("@/lib/events/store", () => ({
  patchEventWithBefore: mocks.patchEventWithBefore,
  deleteEventWithBefore: vi.fn(),
  reloadEvents: mocks.reloadEvents,
}));
vi.mock("@/lib/planner", () => ({
  planAfterEventChange: mocks.planAfterEventChange,
}));

import { PATCH } from "./route";

function dayStart(at: string, rev: number): EventRow {
  const t = new Date(at);
  return {
    id: ID,
    babyId: "b1",
    type: "day_start" as EventRow["type"],
    startAt: t,
    endAt: t,
    payload: {},
    source: "tap",
    importJobId: null,
    memberId: "m1",
    createdAt: t,
    updatedAt: t,
    clientUpdatedAt: null,
    deletedAt: null,
    plannedRow: null,
    rev,
  };
}

describe("LUL-186: PATCH /api/events/:id of a day_start", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.resolveBaby.mockResolvedValue({ id: "b1" });
    mocks.planAfterEventChange.mockResolvedValue({
      update: undefined,
      replanPending: false,
    });
  });

  it("re-plans the day (planAfterEventChange) with the moved day_start", async () => {
    const before = dayStart("2026-12-08T11:50:00.000Z", 7);
    const after = dayStart("2026-12-08T11:40:00.000Z", 8);
    mocks.patchEventWithBefore.mockResolvedValue({
      before,
      event: after,
      autoClosed: [],
    });

    const body = JSON.stringify({
      startAt: "2026-12-08T11:40:00.000Z",
      endAt: "2026-12-08T11:40:00.000Z",
      updatedAt: NOW.toISOString(),
    });
    const res = await PATCH(
      new Request(`https://lull.test/api/events/${ID}`, {
        method: "PATCH",
        headers: { "content-type": "application/json" },
        body,
      }),
      { params: Promise.resolve({ id: ID }) },
    );

    expect(res.status).toBe(200);
    expect(mocks.planAfterEventChange).toHaveBeenCalledTimes(1);
    const [familyId, babyId, , , changes, options] =
      mocks.planAfterEventChange.mock.calls[0] ?? [];
    expect([familyId, babyId]).toEqual(["f1", "b1"]);
    expect(changes).toEqual([
      { event: after, change: "updated", beforeEvent: before },
    ]);
    expect(options).toMatchObject({ beforeRev: 7, afterRev: 8 });
    expect(mocks.emitEventsWritten).toHaveBeenCalledTimes(1);
    // the sleep-only reload is not needed for a day_start
    expect(mocks.reloadEvents).not.toHaveBeenCalled();
    expect((await res.json()).event).toMatchObject({
      id: ID,
      type: "day_start",
    });
  });
});
