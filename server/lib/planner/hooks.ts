/**
 * Listeners for "a plan was saved". This file imports nothing from the app, so any module can
 * register at load time without an import cycle.
 */
import type { PlanSavedEvent } from "./types";

type Listener = (saved: PlanSavedEvent) => void | Promise<void>;

// On `globalThis`: with Next.js each route is its own bundle, and a module-level set is
// shared only when the chunk is.
const shared = globalThis as typeof globalThis & { __lullPlanSavedListeners?: Set<Listener> };
const listeners = (shared.__lullPlanSavedListeners ??= new Set<Listener>());

/**
 * Calls `callback` after every saved plan (fresh, shifted or flagged), once the save is
 * committed. The callback is awaited. A throw is logged and does not fail the save.
 * Returns a function that removes the listener.
 */
export function onPlanSaved(callback: Listener): () => void {
  listeners.add(callback);
  return () => {
    listeners.delete(callback);
  };
}

export async function emitPlanSaved(saved: PlanSavedEvent): Promise<void> {
  for (const listener of [...listeners]) {
    try {
      await listener(saved);
    } catch (error) {
      console.error("a plan-saved listener failed", error);
    }
  }
}
