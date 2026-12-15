/**
 * The server's copy of OpenRouter's model list. The picker shows only the newest copy, so a
 * copy must be written whole or not at all, also when two requests refresh it at once.
 */
import { asc } from "drizzle-orm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import type { Db } from "../db/client";
import { modelPrice } from "../db/schema";
import { createTestDb, type TestDb } from "../../test/harness";

import {
  estimateCostUsd,
  pickerModels,
  refreshModelsIfStale,
  type CachedModel,
} from "./models";
import type { ModelInfo, OpenRouterClient } from "./openrouter";

/** More models than one write holds (200), as OpenRouter has. */
const MANY = 254;
const list = (count = MANY): ModelInfo[] =>
  Array.from({ length: count }, (_, index) => ({
    id: `p/m-${String(index).padStart(3, "0")}`,
    name: `P: M ${String(index).padStart(3, "0")}`,
    contextLength: 100_000,
    supportsTools: true,
    reasoningMandatory: false,
    promptPrice: "0.000001",
    completionPrice: "0.000002",
    reasoningPrice: null,
  }));
const openrouter = (models: ModelInfo[]) =>
  ({ models: async () => models }) as unknown as OpenRouterClient;

const T0 = new Date("2026-12-08T10:00:00.000Z");
const later = (ms: number) => new Date(T0.getTime() + ms);
const DAY = 25 * 3_600_000;

describe("the copy of OpenRouter's model list", () => {
  let testDb: TestDb;
  let db: Db;

  beforeAll(async () => {
    testDb = await createTestDb();
    db = testDb.db;
  }, 60_000);
  afterAll(async () => {
    await testDb.close();
  });
  beforeEach(async () => {
    await testDb.reset();
  });

  const times = async () => [
    ...new Set(
      (await db.select().from(modelPrice).orderBy(asc(modelPrice.modelId))).map((row) =>
        row.fetchedAt.toISOString(),
      ),
    ),
  ];
  const offered = async () =>
    (await pickerModels(db, "")).filter((model) => model.id.startsWith("p/")).length;

  /**
   * The database, with a hook before one of the writes to `model_price`. `before(n)` runs
   * ahead of the n-th write, whether the write goes to the database or to a transaction.
   */
  function hooked(real: Db, before: (write: number) => Promise<void>): Db {
    let writes = 0;
    const wrap = <T extends object>(target: T): T =>
      new Proxy(target, {
        get(inner, prop) {
          const value = Reflect.get(inner, prop);
          if (prop === "transaction") {
            return (work: (tx: object) => Promise<unknown>) =>
              (inner as unknown as Db).transaction((tx) => work(wrap(tx)) as Promise<never>);
          }
          if (prop !== "insert") return typeof value === "function" ? value.bind(inner) : value;
          return (table: unknown) => {
            writes += 1;
            const write = writes;
            const builder = (value as (table: unknown) => any).call(inner, table);
            // The builder is awaited at the end of its chain: the hook runs just before.
            const steps: [string, unknown[]][] = [];
            const chain: any = new Proxy(
              {},
              {
                get(_, method: string) {
                  if (method === "then") {
                    return (resolve: (value: unknown) => void, reject: (error: unknown) => void) =>
                      before(write)
                        .then(() =>
                          steps.reduce((built, [name, args]) => built[name](...args), builder),
                        )
                        .then(resolve, reject);
                  }
                  return (...args: unknown[]) => {
                    steps.push([method, args]);
                    return chain;
                  };
                },
              },
            );
            return chain;
          };
        },
      });
    return wrap(real);
  }

  it("is written whole when another refresh runs in the middle of it", async () => {
    // Review of #26, S1. Two requests find the copy stale and fetch the list. The first
    // writes its first 200 rows; the second, 0.7 s later, wants to write the whole list;
    // then the first writes its last 54. Without one transaction and one writer at a time,
    // 200 rows get the newer time and 54 the older, and the picker drops the 54.
    const models = list();
    const signal = () => {
      let fire!: () => void;
      const fired = new Promise<void>((resolve) => (fire = resolve));
      return { fire, fired };
    };
    const secondFoundItStale = signal();
    const firstWroteItsFirstRows = signal();
    let second!: Promise<void>;

    const secondOpenRouter = {
      models: async () => {
        // The second request has found the copy stale, and gets the list a moment later.
        secondFoundItStale.fire();
        await firstWroteItsFirstRows.fired;
        return models;
      },
    } as unknown as OpenRouterClient;
    const firstOpenRouter = {
      models: async () => {
        // The second request starts before the first has written anything.
        second = refreshModelsIfStale(db, secondOpenRouter, later(700));
        await secondFoundItStale.fired;
        return models;
      },
    } as unknown as OpenRouterClient;
    const firstDb = hooked(db, async (write) => {
      if (write !== 2) return;
      // Between the first request's two writes the second one gets its turn. When it has to
      // wait for the first to finish, the first goes on after a moment.
      firstWroteItsFirstRows.fire();
      await Promise.race([second, new Promise((resolve) => setTimeout(resolve, 300))]);
    });

    await refreshModelsIfStale(firstDb, firstOpenRouter, T0);
    await second;

    // One copy: every row has the same time, so the picker offers every model. It is the
    // first request's copy: the second found it fresh when its turn came, and wrote nothing.
    expect(await times()).toEqual([T0.toISOString()]);
    expect(await offered()).toBe(MANY);
  });

  it("is written whole by two refreshes that start at the same moment", async () => {
    const models = list();

    await Promise.all([
      refreshModelsIfStale(db, openrouter(models), T0),
      refreshModelsIfStale(db, openrouter(models), later(700)),
    ]);

    expect(await times()).toHaveLength(1);
    expect(await offered()).toBe(MANY);
  });

  it("keeps the copy it had when a refresh fails half-way", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    await refreshModelsIfStale(db, openrouter(list()), T0);
    expect(await offered()).toBe(MANY);

    // The next day's refresh: its second write fails.
    const failing = hooked(db, async (write) => {
      if (write === 2) throw new Error("the connection dropped");
    });
    const nextDay = [...list(), ...list(3).map((m) => ({ ...m, id: `p/new-${m.id.slice(-3)}` }))];
    await expect(
      refreshModelsIfStale(failing, openrouter(nextDay), later(DAY)),
    ).resolves.toBeUndefined();

    // Yesterday's copy is whole; nothing of the new one is there.
    expect(await times()).toEqual([T0.toISOString()]);
    expect(await offered()).toBe(MANY);
    expect(warn).toHaveBeenCalled();
    warn.mockRestore();

    // And the next call tries again.
    await refreshModelsIfStale(db, openrouter(nextDay), later(DAY + 60_000));
    expect(await offered()).toBe(MANY + 3);
    expect(await times()).toEqual([later(DAY + 60_000).toISOString()]);
  });

  it("logs why a copy could not be written in a few words, not the whole statement", async () => {
    // Review of #26, N7. The same id twice: Postgres refuses the write.
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const twice = [...list(40), ...list(1)];

    await expect(refreshModelsIfStale(db, openrouter(twice), T0)).resolves.toBeUndefined();

    expect(warn).toHaveBeenCalledTimes(1);
    const logged = warn.mock.calls[0]!.map(String).join(" ");
    expect(logged).toContain("the copy of the OpenRouter model list could not be written");
    expect(logged).not.toMatch(/insert into/i);
    expect(logged).not.toContain("p/m-000");
    expect(logged.length).toBeLessThan(300);
    // The cause is there.
    expect(logged).toMatch(/a second time|duplicate|ON CONFLICT/i);
    warn.mockRestore();
  });

  describe("a recommended model that OpenRouter no longer offers", () => {
    // Review of #26, N8: said in the log, so the shortlist in the code is renewed before a
    // parent runs into it.
    const recommended = (ids: string[], tools = true): ModelInfo[] =>
      ids.map((id) => ({ ...list(1)[0]!, id, name: id, supportsTools: tools }));
    const ALL = ["anthropic/claude-sonnet-5.5", "google/gemini-3.8-flash", "openai/gpt-6.1-sol"];
    const logs = (warn: { mock: { calls: unknown[][] } }) =>
      warn.mock.calls.map((call) => call.map(String).join(" "));

    it("is named in one warning per refresh", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      // Gemini is gone, and GPT is listed without tools.
      const models = [
        ...list(5),
        ...recommended(["anthropic/claude-sonnet-5.5"]),
        ...recommended(["openai/gpt-6.1-sol"], false),
      ];

      await refreshModelsIfStale(db, openrouter(models), T0);

      expect(logs(warn)).toEqual([
        "recommended models are no longer offered by OpenRouter with tools: " +
          "google/gemini-3.8-flash, openai/gpt-6.1-sol",
      ]);

      // Not again while the copy is fresh; once more with the next copy.
      await refreshModelsIfStale(db, openrouter(models), later(60_000));
      expect(warn).toHaveBeenCalledTimes(1);
      await refreshModelsIfStale(db, openrouter(models), later(DAY));
      expect(warn).toHaveBeenCalledTimes(2);
      warn.mockRestore();
    });

    it("is named once when two requests refresh at the same moment", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      const models = list(5);

      await Promise.all([
        refreshModelsIfStale(db, openrouter(models), T0),
        refreshModelsIfStale(db, openrouter(models), later(700)),
      ]);

      expect(logs(warn)).toHaveLength(1);
      expect(logs(warn)[0]).toContain(ALL.join(", "));
      warn.mockRestore();
    });

    it("says nothing while all three are offered", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

      await refreshModelsIfStale(db, openrouter([...list(5), ...recommended(ALL)]), T0);

      expect(warn).not.toHaveBeenCalled();
      warn.mockRestore();
    });

    it("says nothing when the copy could not be written", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

      await refreshModelsIfStale(db, openrouter([...list(40), ...list(1)]), T0);

      expect(logs(warn)).toHaveLength(1);
      expect(logs(warn)[0]).toContain("could not be written");
      warn.mockRestore();
    });
  });

  it("does not fetch or write again while the copy is fresh", async () => {
    await refreshModelsIfStale(db, openrouter(list()), T0);
    const asked = vi.fn(async () => list(3));

    await refreshModelsIfStale(
      db,
      { models: asked } as unknown as OpenRouterClient,
      later(3_600_000),
    );

    expect(asked).not.toHaveBeenCalled();
    expect(await offered()).toBe(MANY);
  });
});

describe("estimateCostUsd with prompt cache tokens", () => {
  const model = (
    id: string,
    promptPrice = "0.000002",
    completionPrice = "0.00001",
  ): CachedModel => ({
    modelId: id,
    name: id,
    contextLength: 200_000,
    promptPrice,
    completionPrice,
    reasoningPrice: null,
    supportsTools: true,
    reasoningMandatory: false,
    fetchedAt: T0,
  });

  it("matches uncached pricing when cached and cache-write tokens are absent", () => {
    expect(estimateCostUsd(model("anthropic/claude-sonnet-5.5"), 10_000, 1_000)).toBeCloseTo(
      0.03,
      8,
    );
  });

  it("discounts cached read tokens (90% off Anthropic/Gemini, 50% off OpenAI) and accounts for cache writes (1.25x)", () => {
    // 10_000 prompt total: 2_000 uncached + 7_000 cached read (0.1x) + 1_000 cache write (1.25x)
    // = (2000 + 700 + 1250) * 0.000002 = 0.0079; plus 500 completion * 0.00001 = 0.005 => 0.0129
    expect(
      estimateCostUsd(model("anthropic/claude-sonnet-5.5"), 10_000, 500, {
        cachedTokens: 7_000,
        cacheWriteTokens: 1_000,
      }),
    ).toBeCloseTo(0.0129, 8);

    // OpenAI: 50% cached read discount.
    // 10_000 prompt total: 2_000 uncached + 8_000 cached (0.5x = 4_000) = 6_000 * 0.000002 = 0.012
    expect(
      estimateCostUsd(model("openai/gpt-6.1-sol"), 10_000, 0, {
        cachedTokens: 8_000,
        cacheWriteTokens: null,
      }),
    ).toBeCloseTo(0.012, 8);
  });
});
