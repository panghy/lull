// Cross-check: what the iOS app sends, run through the server's own schemas.
//
// 1. Run the iOS unit tests with the output path set (a debug build in the simulator):
//      cd ios && TEST_RUNNER_LULL_WIRE_OUT=/tmp/lull-wire.json xcodebuild test -scheme Lull \
//        -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:LullTests/ServerContractTests/testWireFixturesForTheServerCheck
// 2. Copy this file to server/test/ios-wire.test.ts and run it (the server is not changed):
//      cd server && LULL_WIRE_FILE=/tmp/lull-wire.json pnpm vitest run test/ios-wire.test.ts
//
// It is a check on the app, so it is not part of the server's test run.
import { readFileSync } from "node:fs";

import { describe, expect, it } from "vitest";

import { babyPatchSchema, devicePatchSchema, signInSchema } from "@/lib/account";
import { parseEventInput, parseEventPatch, parseInstant } from "@/lib/events/validation";

const file = process.env.LULL_WIRE_FILE;
const wire = file ? JSON.parse(readFileSync(file, "utf8")) : undefined;

describe.skipIf(!wire)("what the iOS app sends", () => {
  it("sends events the server accepts", () => {
    expect(wire.events.length).toBeGreaterThan(10);
    for (const raw of wire.events) {
      const parsed = parseEventInput(raw);
      expect(parsed, JSON.stringify(raw)).toMatchObject({ ok: true });
    }
  });

  it("covers every event type of the MVP", () => {
    const types = new Set(wire.events.map((e: { type: string }) => e.type));
    for (const t of ["sleep", "feed_breast", "feed_bottle", "diaper", "cue", "stir", "decision", "note", "status"]) {
      expect(types.has(t), t).toBe(true);
    }
  });

  it("sends edits the server's PATCH accepts", () => {
    expect(wire.patches.length).toBeGreaterThan(0);
    for (const raw of wire.patches) {
      expect(parseEventPatch(raw), JSON.stringify(raw)).toMatchObject({ ok: true });
    }
  });

  it("sends a baby body the server accepts", () => {
    expect(wire.babies.length).toBeGreaterThan(0);
    for (const raw of wire.babies) {
      const parsed = babyPatchSchema.safeParse(raw);
      expect(parsed.success, JSON.stringify(parsed)).toBe(true);
    }
  });

  it("clears a due date with null", () => {
    const parsed = babyPatchSchema.safeParse({ name: "Mika", birthDate: "2026-10-01", dueDate: null, feedingTypes: ["breast"] });
    expect(parsed.success, JSON.stringify(parsed)).toBe(true);
  });

  it("sends lower-case ids and times with milliseconds", () => {
    for (const e of wire.events) {
      expect(e.id).toBe(e.id.toLowerCase());
      expect(e.updatedAt).toMatch(/\.\d{3}Z$/);
    }
  });

  it("sends a sign-in body the server accepts", () => {
    const parsed = signInSchema.safeParse(wire.signIn);
    expect(parsed.success, JSON.stringify(parsed)).toBe(true);
    expect(wire.signIn.device.toolManifest).toContain("update_plan@1");
  });

  it("accepts the time zone names the app falls back to", () => {
    for (const timeZone of ["Europe/Amsterdam", "Etc/GMT-1", "Etc/GMT+5", "UTC"]) {
      expect(signInSchema.safeParse({ identityToken: "x", timeZone }).success, timeZone).toBe(true);
    }
    // what the app used to send for a phone set to a plain offset
    expect(signInSchema.safeParse({ identityToken: "x", timeZone: "GMT+0100" }).success).toBe(false);
  });

  it("sends a device body the server accepts", () => {
    const parsed = devicePatchSchema.safeParse(wire.device);
    expect(parsed.success, JSON.stringify(parsed)).toBe(true);
  });

  it("sends the tool manifest alone, before there is a push token", () => {
    const parsed = devicePatchSchema.safeParse(wire.deviceNoToken);
    expect(parsed.success, JSON.stringify(parsed)).toBe(true);
    expect(wire.deviceNoToken.toolManifest).toContain("ask_question@1");
    expect(wire.deviceNoToken.toolManifest).toContain("update_plan@1");
    expect(Object.keys(wire.deviceNoToken).sort()).toEqual(["appBuild", "platform", "toolManifest"]);
  });

  it("sends a delete clock the server can read", () => {
    expect(parseInstant(wire.deleteQuery)).toBeInstanceOf(Date);
  });
});
