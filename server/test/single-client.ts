/**
 * Watches a transaction for queries that overlap. A transaction runs on one database client,
 * and node-postgres only queues a second query sent while one is running (deprecated; pg 9
 * will refuse it). PGlite serializes everything, so tests never fail on it by themselves:
 * this wrapper counts the queries in flight at once instead.
 *
 * Limits (what it does not see):
 * - Relational queries (`tx.query.<table>.findMany()` and the like) are not counted: the
 *   `query` member is an object of tables, and the watch counts only a `then` reached by
 *   calling methods on the wrapped handle.
 * - A nested `tx.transaction(...)` (a savepoint) passes a fresh, unwrapped handle to its
 *   callback, so queries inside it are not counted.
 * - It counts when a query is awaited (its `then` is called), not when the driver sends it.
 *   A query built but awaited later counts later; one never awaited is never counted.
 * - Queries sent on the driver client directly, or through a handle other than the wrapped
 *   one (a `db` captured before the transaction), are outside its view.
 */
export interface OverlapSpy<T> {
  /** The wrapped handle: use it in place of the transaction. */
  handle: T;
  /** The most queries that were running at the same time. */
  maxInFlight(): number;
}

export function watchOverlap<T extends object>(target: T): OverlapSpy<T> {
  let inFlight = 0;
  let max = 0;

  const wrap = <V extends object>(value: V): V =>
    new Proxy(value, {
      get(object, prop) {
        const member = Reflect.get(object, prop, object) as unknown;
        if (typeof member !== "function") return member;
        if (prop === "then") {
          // A Drizzle query runs when it is awaited, through its `then`.
          return (onFulfilled?: (v: unknown) => unknown, onRejected?: (e: unknown) => unknown) => {
            inFlight += 1;
            max = Math.max(max, inFlight);
            return (member as PromiseLike<unknown>["then"])
              .call(
                object,
                (result) => {
                  inFlight -= 1;
                  return result;
                },
                (error: unknown) => {
                  inFlight -= 1;
                  throw error;
                },
              )
              .then(onFulfilled, onRejected);
          };
        }
        return (...args: unknown[]) => {
          const result = (member as (...a: unknown[]) => unknown).apply(object, args);
          return result !== null && typeof result === "object" ? wrap(result) : result;
        };
      },
    });

  return { handle: wrap(target), maxInFlight: () => max };
}
