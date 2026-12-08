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

import { devicePatchSchema, signInSchema } from "@/lib/account";
import { parseEventInput, parseInstant } from "@/lib/events/validation";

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

  it("sends lower-case ids and times with milliseconds", () => {
    for (const e of wire.events) {
      expect(e.id).toBe(e.id.toLowerCase());
      expect(e.updatedAt).toMatch(/\.\d{3}Z$/);
    }
  });

  it("sends a sign-in body the server accepts", () => {
    expect(signInSchema.safeParse(wire.signIn).success).toBe(true);
  });

  it("sends a device body the server accepts", () => {
    const parsed = devicePatchSchema.safeParse(wire.device);
    expect(parsed.success, JSON.stringify(parsed)).toBe(true);
  });

  it("sends a delete clock the server can read", () => {
    expect(parseInstant(wire.deleteQuery)).toBeInstanceOf(Date);
  });
});
