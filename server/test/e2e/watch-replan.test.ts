/**
 * LUL-27: a Watch never lists tools (its token may only change `appBuild`), so the planner must
 * borrow the manifest of its paired iPhone, or of the family's newest device that has one.
 */
import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { device } from "@/lib/db/schema";
import { manifestOf } from "@/lib/planner/turn";
import { FULL_MANIFEST } from "@/lib/tools/schemas";

import { request, setupApi } from "../harness";
import { calls } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];

describe("the tool manifest of a Watch turn (LUL-27)", () => {
  const ctx = setupApi();

  async function pairedWatch() {
    const phone = await ctx.signInReady();
    const res = await request("POST", "/api/device/watch", { token: phone.token });
    expect(res.status).toBe(201);
    return { phone, watch: res.body as { token: string; device: { id: string } } };
  }
  const familyOf = (phone: any): string => phone.family.id;

  it("falls back from a Watch with no manifest to its paired iPhone", async () => {
    const { phone, watch } = await pairedWatch();
    expect(await manifestOf(ctx.db, familyOf(phone), watch.device.id)).toEqual(FULL_MANIFEST);
  });

  it("prefers the paired iPhone over a newer sibling device with another manifest", async () => {
    const { phone, watch } = await pairedWatch();
    await ctx.db.insert(device).values({
      memberId: phone.member.id,
      tokenHash: `sibling-${randomUUID()}`,
      platform: "iphone",
      toolManifest: ["reply@1"],
      lastSeenAt: new Date(ctx.now().getTime() + 3_600_000),
    });
    expect(await manifestOf(ctx.db, familyOf(phone), watch.device.id)).toEqual(FULL_MANIFEST);
    // with no device named, the newest one that lists tools wins
    expect(await manifestOf(ctx.db, familyOf(phone), undefined)).toEqual(["reply@1"]);
  });

  it("never borrows a manifest from another family", async () => {
    const { phone, watch } = await pairedWatch();
    await ctx.signInReady({ sub: "other-family", toolManifest: ["reply@1"] });
    expect(await manifestOf(ctx.db, familyOf(phone), watch.device.id)).toEqual(FULL_MANIFEST);
    const lone = await ctx.signInReady({ sub: "lone-family", toolManifest: [] });
    expect(await manifestOf(ctx.db, familyOf(lone), undefined)).toEqual([]);
  });

  it("uses the requested device's own manifest when it has one", async () => {
    const { phone } = await pairedWatch();
    await ctx.db
      .update(device)
      .set({ toolManifest: ["reply@1"] })
      .where(eq(device.id, phone.device.id));
    expect(await manifestOf(ctx.db, familyOf(phone), phone.device.id)).toEqual(["reply@1"]);
  });

  it("falls back to the newest device with a manifest when no device is named, even if a Watch was seen last", async () => {
    const { phone, watch } = await pairedWatch();
    await ctx.db
      .update(device)
      .set({ lastSeenAt: new Date(ctx.now().getTime() + 60_000) })
      .where(eq(device.id, watch.device.id));
    expect(await manifestOf(ctx.db, familyOf(phone), undefined)).toEqual(FULL_MANIFEST);
  });

  it("is empty only when no device in the family lists a tool", async () => {
    const phone = await ctx.signInReady({ toolManifest: [] });
    expect(await manifestOf(ctx.db, familyOf(phone), undefined)).toEqual([]);
  });

  it("replans when the Watch ends a sleep, instead of answering tools_missing", async () => {
    const { phone, watch } = await pairedWatch();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP, "Midday nap around 12:45."), reply("All set.")));
    const nap = event("sleep", at("09:30"));
    await push(phone.token, [event("sleep", at("19:30", -1), {}, at("07:00")), nap]);
    const before = ctx.openrouter.chats.length;

    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(calls(plan(NAP, "Woke up, midday nap around 12:45."), reply("Done.")));
    const res = await request("PATCH", `/api/events/${nap.id}`, {
      token: watch.token,
      body: { endAt: at("11:05"), updatedAt: at("11:05") },
    });

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats.length).toBeGreaterThan(before);
    expect(res.body.update?.plan?.status).toBe("fresh");
    expect(res.body.update?.statusLine).toBe("Woke up, midday nap around 12:45.");
  });
});
