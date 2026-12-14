import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { resolveBaby } from "@/lib/account";
import {
  baby,
  chatMessage,
  event,
  llmCall,
  nudge,
  plan,
  plannerState,
  profileFact,
  question,
} from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";

describe("multiple babies CRUD and X-Lull-Baby", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  it("lists the family's babies oldest first and isolates other families", async () => {
    const familyA = await ctx.signIn("sub-a");
    const familyB = await ctx.signIn("sub-b");

    await ctx.advance(1_000);
    const second = await request("POST", "/api/babies", {
      token: familyA.token,
      body: {
        name: "Mia",
        pronoun: "she",
        birthDate: "2026-08-15",
        dueDate: "2026-09-01",
        feedingTypes: ["breast", "formula"],
      },
    });
    expect(second.status).toBe(201);
    expect(second.body.baby).toMatchObject({
      name: "Mia",
      pronoun: "she",
      birthDate: "2026-08-15",
      dueDate: "2026-09-01",
      feedingTypes: ["breast", "formula"],
    });

    await ctx.advance(1_000);
    const third = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Leo", pronoun: "he" },
    });
    expect(third.status).toBe(201);

    const listA = await request("GET", "/api/babies", { token: familyA.token });
    expect(listA.status).toBe(200);
    expect(listA.body.babies.map((b: { id: string }) => b.id)).toEqual([
      familyA.baby.id,
      second.body.baby.id,
      third.body.baby.id,
    ]);

    const listB = await request("GET", "/api/babies", { token: familyB.token });
    expect(listB.status).toBe(200);
    expect(listB.body.babies.map((b: { id: string }) => b.id)).toEqual([familyB.baby.id]);
  });

  it("supports idempotent POST /api/babies with a client id and rejects foreign ids", async () => {
    const familyA = await ctx.signIn("sub-a");
    const familyB = await ctx.signIn("sub-b");
    const clientId = randomUUID();

    const first = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { id: clientId.toUpperCase(), name: "Mia", pronoun: "she" },
    });
    expect(first.status).toBe(201);
    expect(first.body.baby.id).toBe(clientId);

    // Retrying with the same id in the same family returns 200 and the existing baby.
    const retry = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { id: clientId, name: "Different Name" },
    });
    expect(retry.status).toBe(200);
    expect(retry.body.baby).toEqual(first.body.baby);

    // Another family trying to reuse that id gets 409 id_in_use.
    const foreign = await request("POST", "/api/babies", {
      token: familyB.token,
      body: { id: clientId, name: "Stole" },
    });
    expect(foreign.status).toBe(409);
    expect(foreign.body.error.code).toBe("id_in_use");
  });

  it("enforces the 8-baby limit atomically and still allows idempotent retries at 8", async () => {
    const session = await ctx.signIn();
    const lastId = randomUUID();

    // Sign-in created baby #1. Add #2 through #7.
    for (let i = 2; i <= 7; i += 1) {
      await ctx.advance(1_000);
      const res = await request("POST", "/api/babies", {
        token: session.token,
        body: { name: `Baby ${i}` },
      });
      expect(res.status).toBe(201);
    }

    // Two concurrent adds at 7: only one succeeds (8 total), the other gets 409 baby_limit.
    const [a, b] = await Promise.all([
      request("POST", "/api/babies", {
        token: session.token,
        body: { id: lastId, name: "Baby 8A" },
      }),
      request("POST", "/api/babies", {
        token: session.token,
        body: { name: "Baby 8B" },
      }),
    ]);
    const statuses = [a.status, b.status].sort();
    expect(statuses).toEqual([201, 409]);
    const rejected = a.status === 409 ? a : b;
    expect(rejected.body.error.code).toBe("baby_limit");

    const list = await request("GET", "/api/babies", { token: session.token });
    expect(list.body.babies).toHaveLength(8);

    // A 9th add gets 409 baby_limit, while retrying an existing id returns 200.
    const ninth = await request("POST", "/api/babies", {
      token: session.token,
      body: { name: "Baby 9" },
    });
    expect(ninth.status).toBe(409);
    expect(ninth.body.error.code).toBe("baby_limit");

    const existingId = list.body.babies[7].id as string;
    const retry = await request("POST", "/api/babies", {
      token: session.token,
      body: { id: existingId, name: "Retry" },
    });
    expect(retry.status).toBe(200);
    expect(retry.body.baby.id).toBe(existingId);
  });

  it("edits a baby by id and returns 404 baby_not_found for unknown or foreign ids", async () => {
    const familyA = await ctx.signIn("sub-a");
    const familyB = await ctx.signIn("sub-b");
    const created = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Mia", pronoun: "she", birthDate: "2026-09-01", dueDate: "2026-09-10" },
    });
    const miaId = created.body.baby.id as string;

    const updated = await request("PATCH", `/api/babies/${miaId}`, {
      token: familyA.token,
      body: { name: "  Mia Rose ", dueDate: null, feedingTypes: ["solids", "breast"] },
    });
    expect(updated.status).toBe(200);
    expect(updated.body.baby).toEqual({
      id: miaId,
      name: "Mia Rose",
      pronoun: "she",
      birthDate: "2026-09-01",
      dueDate: null,
      feedingTypes: ["solids", "breast"],
      dreamFeed: null,
      colorIndex: 1,
    });

    for (const badId of [randomUUID(), "not-a-uuid", familyB.baby.id]) {
      const missing = await request("PATCH", `/api/babies/${badId}`, {
        token: familyA.token,
        body: { name: "Nope" },
      });
      expect(missing.status).toBe(404);
      expect(missing.body.error.code).toBe("baby_not_found");
    }
  });

  it("enforces X-Lull-Baby on PATCH /api/baby once the family has 2+ babies", async () => {
    const session = await ctx.signIn();
    const second = await request("POST", "/api/babies", {
      token: session.token,
      body: { name: "Mia" },
    });
    const miaId = second.body.baby.id as string;

    // Header-less write at 2+ babies returns 409 app_update_required with a human message.
    const noHeader = await request("PATCH", "/api/baby", {
      token: session.token,
      body: { name: "Oops" },
    });
    expect(noHeader.status).toBe(409);
    expect(noHeader.body.error).toEqual({
      code: "app_update_required",
      message: "Update Lull to use more than one baby.",
    });

    // Valid X-Lull-Baby targets that baby.
    const withHeader = await request("PATCH", "/api/baby", {
      token: session.token,
      headers: { "X-Lull-Baby": miaId.toUpperCase() },
      body: { pronoun: "she" },
    });
    expect(withHeader.status).toBe(200);
    expect(withHeader.body.baby).toMatchObject({ id: miaId, name: "Mia", pronoun: "she" });

    // Unknown or invalid X-Lull-Baby returns 404 baby_not_found.
    for (const badHeader of [randomUUID(), "not-a-uuid"]) {
      const missing = await request("PATCH", "/api/baby", {
        token: session.token,
        headers: { "X-Lull-Baby": badHeader },
        body: { pronoun: "they" },
      });
      expect(missing.status).toBe(404);
      expect(missing.body.error.code).toBe("baby_not_found");
    }
  });

  it("refuses deleting the last baby, cascades all baby data while keeping llm_call, cancels QStash, and is idempotent", async () => {
    const familyA = await ctx.signIn("sub-a");
    const familyB = await ctx.signIn("sub-b");

    // Cannot remove the only baby in the family.
    const sole = await request("DELETE", `/api/babies/${familyA.baby.id}`, {
      token: familyA.token,
    });
    expect(sole.status).toBe(409);
    expect(sole.body.error.code).toBe("last_baby");

    // Non-UUID id returns 400 invalid_request.
    const invalid = await request("DELETE", "/api/babies/not-a-uuid", {
      token: familyA.token,
    });
    expect(invalid.status).toBe(400);
    expect(invalid.body.error.code).toBe("invalid_request");

    // Add a second baby (Mia) and seed data across every baby-owned table + llm_call.
    const created = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Mia", pronoun: "she" },
    });
    const miaId = created.body.baby.id as string;
    const firstId = familyA.baby.id as string;

    // Schedule a pending QStash message for Mia's nudge.
    const published = await nudges.qstash.fetch(
      "https://qstash.test/v2/publish/https://lull.test/api/jobs/nudge",
      {
        method: "POST",
        headers: {
          authorization: "Bearer qstash-test-token",
          "upstash-not-before": String(Math.floor(ctx.now().getTime() / 1000) + 600),
        },
        body: JSON.stringify({ nudgeId: "n1" }),
      },
    );
    const { messageId } = (await published.json()) as { messageId: string };

    await ctx.db.insert(event).values([
      {
        id: randomUUID(),
        babyId: firstId,
        type: "diaper",
        startAt: ctx.now(),
        payload: { kind: "wet" },
        updatedAt: ctx.now(),
        rev: 1,
      },
      {
        id: randomUUID(),
        babyId: miaId,
        type: "diaper",
        startAt: ctx.now(),
        payload: { kind: "dirty" },
        updatedAt: ctx.now(),
        rev: 2,
      },
    ]);
    await ctx.db.insert(profileFact).values({
      babyId: miaId,
      key: "bedtime",
      value: "19:30",
      source: "user",
    });
    await ctx.db.insert(plan).values({
      babyId: miaId,
      rows: [],
      trigger: "manual",
      status: "fresh",
    });
    await ctx.db.insert(plannerState).values({
      babyId: miaId,
      statusLine: "All set.",
    });
    await ctx.db.insert(question).values({
      babyId: miaId,
      questions: [],
      askedAt: ctx.now(),
      expiresAt: new Date(ctx.now().getTime() + 60_000),
      status: "open",
    });
    await ctx.db.insert(chatMessage).values({
      babyId: miaId,
      kind: "parent",
      visible: true,
      content: { text: "Hello" },
    });
    await ctx.db.insert(nudge).values({
      babyId: miaId,
      fireAt: new Date(ctx.now().getTime() + 600_000),
      kind: "should_wake",
      text: "Wake Mia",
      qstashId: messageId,
      status: "pending",
    });
    await ctx.db.insert(llmCall).values({
      familyId: familyA.family.id,
      purpose: "plan",
      model: "test/model",
      costUsd: "0.010000",
    });

    // Delete Mia -> 204, all Mia's baby rows gone, QStash cancelled, sibling + llm_call kept.
    const removed = await request("DELETE", `/api/babies/${miaId}`, {
      token: familyA.token,
    });
    expect(removed.status).toBe(204);

    expect(await ctx.db.select().from(baby).where(eq(baby.id, miaId))).toEqual([]);
    expect(await ctx.db.select().from(event).where(eq(event.babyId, miaId))).toEqual([]);
    expect(await ctx.db.select().from(profileFact).where(eq(profileFact.babyId, miaId))).toEqual(
      [],
    );
    expect(await ctx.db.select().from(plan).where(eq(plan.babyId, miaId))).toEqual([]);
    expect(await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, miaId))).toEqual(
      [],
    );
    expect(await ctx.db.select().from(question).where(eq(question.babyId, miaId))).toEqual([]);
    expect(await ctx.db.select().from(chatMessage).where(eq(chatMessage.babyId, miaId))).toEqual(
      [],
    );
    expect(await ctx.db.select().from(nudge).where(eq(nudge.babyId, miaId))).toEqual([]);

    // Sibling baby's event and the family's llm_call row stay intact.
    expect(await ctx.db.select().from(event).where(eq(event.babyId, firstId))).toHaveLength(1);
    expect(
      await ctx.db.select().from(llmCall).where(eq(llmCall.familyId, familyA.family.id)),
    ).toHaveLength(1);
    // Pending QStash job for Mia was cancelled.
    expect(nudges.qstash.messages.find((m) => m.id === messageId)!.state).toBe("cancelled");

    // Deleting Mia again is idempotent (204), and cannot delete another family's baby.
    const retryDelete = await request("DELETE", `/api/babies/${miaId}`, {
      token: familyA.token,
    });
    expect(retryDelete.status).toBe(204);

    const foreignDelete = await request("DELETE", `/api/babies/${familyB.baby.id}`, {
      token: familyA.token,
    });
    expect(foreignDelete.status).toBe(404);
    expect(foreignDelete.body.error.code).toBe("baby_not_found");
    expect(await ctx.db.select().from(baby).where(eq(baby.id, familyB.baby.id))).toHaveLength(1);
  });

  it("resolveBaby allows header-less reads at 2+ babies but refuses header-less writes with 409 app_update_required", async () => {
    const familyA = await ctx.signIn("sub-a");
    const familyB = await ctx.signIn("sub-b");

    // With 1 baby, both header-less read and header-less write resolve to that baby.
    expect((await resolveBaby(ctx.db, familyA.family.id, { write: false })).id).toBe(
      familyA.baby.id,
    );
    expect((await resolveBaby(ctx.db, familyA.family.id, { write: true })).id).toBe(
      familyA.baby.id,
    );

    // Add a second baby.
    await ctx.advance(1_000);
    const second = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Mia" },
    });
    const miaId = second.body.baby.id as string;

    // Header-less read still falls back to the oldest baby.
    expect((await resolveBaby(ctx.db, familyA.family.id, { write: false })).id).toBe(
      familyA.baby.id,
    );

    // Header-less write throws 409 app_update_required.
    await expect(resolveBaby(ctx.db, familyA.family.id, { write: true })).rejects.toMatchObject({
      status: 409,
      code: "app_update_required",
    });

    // With X-Lull-Baby header, both read and write resolve to Mia.
    expect(
      (await resolveBaby(ctx.db, familyA.family.id, { babyHeader: miaId, write: true })).id,
    ).toBe(miaId);

    // Foreign baby id throws 404 baby_not_found.
    await expect(
      resolveBaby(ctx.db, familyA.family.id, { babyHeader: familyB.baby.id }),
    ).rejects.toMatchObject({
      status: 404,
      code: "baby_not_found",
    });
  });

  it("allows empty POST /api/babies, validates fields, and still deletes when QStash is down", async () => {
    const session = await ctx.signIn();

    const empty = await request("POST", "/api/babies", {
      token: session.token,
      body: {},
    });
    expect(empty.status).toBe(201);
    expect(empty.body.baby).toMatchObject({
      name: null,
      pronoun: null,
      birthDate: null,
      dueDate: null,
      feedingTypes: [],
    });

    const badDate = await request("POST", "/api/babies", {
      token: session.token,
      body: { birthDate: "2026-12-20" },
    });
    expect(badDate.status).toBe(400);
    expect(badDate.body.error.code).toBe("invalid_request");

    const badId = await request("POST", "/api/babies", {
      token: session.token,
      body: { id: "not-a-uuid" },
    });
    expect(badId.status).toBe(400);
    expect(badId.body.error.code).toBe("invalid_request");

    // PATCH /api/babies/:id accepts dreamFeed ("open" | "off" | null), rejects invalid values,
    // and exposes dreamFeed on the babies list.
    const setOpen = await request("PATCH", `/api/babies/${empty.body.baby.id}`, {
      token: session.token,
      body: { dreamFeed: "open" },
    });
    expect(setOpen.status).toBe(200);
    expect(setOpen.body.baby.dreamFeed).toBe("open");

    const listedOpen = await request("GET", "/api/babies", { token: session.token });
    expect(
      listedOpen.body.babies.find((b: { id: string }) => b.id === empty.body.baby.id)?.dreamFeed,
    ).toBe("open");

    const setOff = await request("PATCH", `/api/babies/${empty.body.baby.id}`, {
      token: session.token,
      body: { dreamFeed: "off" },
    });
    expect(setOff.status).toBe(200);
    expect(setOff.body.baby.dreamFeed).toBe("off");

    const cleared = await request("PATCH", `/api/babies/${empty.body.baby.id}`, {
      token: session.token,
      body: { dreamFeed: null },
    });
    expect(cleared.status).toBe(200);
    expect(cleared.body.baby.dreamFeed).toBeNull();

    const badDreamFeed = await request("PATCH", `/api/babies/${empty.body.baby.id}`, {
      token: session.token,
      body: { dreamFeed: "always" },
    });
    expect(badDreamFeed.status).toBe(400);
    expect(badDreamFeed.body.error.code).toBe("invalid_request");

    // Seed a pending nudge and take QStash down: delete still returns 204 and logs.
    await ctx.db.insert(nudge).values({
      babyId: empty.body.baby.id,
      fireAt: new Date(ctx.now().getTime() + 600_000),
      kind: "should_wake",
      text: "Wake them",
      qstashId: "msg_down_1",
      status: "pending",
    });
    nudges.qstash.down = true;
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const removed = await request("DELETE", `/api/babies/${empty.body.baby.id}`, {
        token: session.token,
      });
      expect(removed.status).toBe(204);
      expect(errorSpy).toHaveBeenCalled();
    } finally {
      errorSpy.mockRestore();
      nudges.qstash.down = false;
    }
  });
});
