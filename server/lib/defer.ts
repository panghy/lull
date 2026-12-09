import { after } from "next/server";

/**
 * Runs `task` after the current answer is sent, and not before `delayMs` have passed.
 * A failure is logged; it has no request left to fail.
 */
export type Defer = (task: () => Promise<unknown>, delayMs: number) => void;

/**
 * Production: Next.js keeps the function alive for the task (`after`). The planner uses this
 * for the trailing call of the debounce window (20 s at most) and for chat compaction. If the
 * platform stops the function early, the next request that reads the plan runs the task.
 */
export const deferAfterResponse: Defer = (task, delayMs) => {
  const run = async () => {
    if (delayMs > 0) await new Promise((resolve) => setTimeout(resolve, delayMs));
    try {
      await task();
    } catch (error) {
      console.error("a deferred task failed", error);
    }
  };
  try {
    after(run);
  } catch {
    // Outside a request (a script, a job): there is no answer to wait for.
    void run();
  }
};
