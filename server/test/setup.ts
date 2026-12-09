import { vi } from "vitest";

// Tests must not depend on the network. The one thing that would call out is the default
// Apple verifier (it fetches Apple's keys); tests use the local key set in harness.ts.
vi.stubGlobal("fetch", (input: unknown) => {
  throw new Error(`tests must not use the network (fetch ${String(input)})`);
});
