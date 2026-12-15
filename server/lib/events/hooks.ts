/**
 * A hook for code that must react to event writes without being part of the event store:
 * the nudges cancel and snooze prompts when a `decision` event arrives.
 */
import type { WidgetAction } from "../auth/session";
import type { EventRow } from "../serialize";

export interface EventsWritten {
  familyId: string;
  /** The stored rows that this request created or changed, deleted ones included. */
  events: EventRow[];
  /** Optional `X-Lull-Device` header (device id or APNs push token) from the request. */
  sourceDevice?: string;
  /** The device that sent the write, when known (so silent sync pushes skip it). */
  sourceDeviceId?: string;
  /** Optional `X-Lull-Widget-Action` header (`commit` or `undo`) from a Lock Screen intent. */
  widgetAction?: WidgetAction;
}

export type EventsWrittenListener = (written: EventsWritten) => Promise<void>;

// On `globalThis`, so every bundle of the server shares one list.
const globalForEvents = globalThis as typeof globalThis & {
  __lullEventsWrittenListeners?: Set<EventsWrittenListener>;
};
const listeners = (globalForEvents.__lullEventsWrittenListeners ??= new Set());

/** Calls `listener` after event writes are committed. Returns a function that removes it. */
export function onEventsWritten(listener: EventsWrittenListener): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/**
 * For the event routes: tells the listeners what was written. Listeners run one after the
 * other and are awaited. An error in one is logged and does not fail the request: the events
 * are stored, and the app must not send them again because a side effect failed.
 */
export async function emitEventsWritten(written: EventsWritten): Promise<void> {
  if (written.events.length === 0) return;
  for (const listener of [...listeners]) {
    try {
      await listener(written);
    } catch (error) {
      console.error("an events-written listener failed", error);
    }
  }
}
