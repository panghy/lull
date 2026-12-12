/**
 * GET /api/models: the model picker's list. Every OpenRouter model that can call tools, from
 * the server's daily copy of OpenRouter's list, with the three recommended models first.
 */
import { describe, expect, it } from "vitest";

import { modelPrice } from "@/lib/db/schema";

import { request, setupApi } from "../harness";

describe("GET /api/models", () => {
  const ctx = setupApi();
  const models = (token: string, query = "") => request("GET", `/api/models${query}`, { token });
  const ids = (res: { body: any }) => res.body.models.map((model: any) => model.id);

  /** A few more models than the stand-in has by default. */
  function moreModels() {
    ctx.openrouter.models.push(
      {
        id: "anthropic/claude-opus-5",
        name: "Anthropic: Claude Opus 5",
        prompt: "0.000015",
        completion: "0.000075",
        contextLength: 500_000,
      },
      { id: "mistral/mistral-large", name: "Mistral: Mistral Large", prompt: "0", completion: "0" },
      { id: "zeta/alpha-1", name: "alpha one", prompt: "-1", completion: "-1" },
      { id: "meta/llama-chat", name: "Meta: Llama Chat", tools: false },
    );
  }

  it("needs a signed-in device", async () => {
    expect((await request("GET", "/api/models")).status).toBe(401);
  });

  it("lists the models that can call tools, the recommended ones first, then by name", async () => {
    const session = await ctx.signIn();
    moreModels();

    const res = await models(session.token);

    expect(res.status).toBe(200);
    expect(ids(res)).toEqual([
      // The shortlist, in its own order.
      "anthropic/claude-sonnet-5.5",
      "google/gemini-3.8-flash",
      "openai/gpt-6.1-sol",
      // Then by name, whatever the case of its first letter.
      "zeta/alpha-1",
      "anthropic/claude-opus-5",
      "mistral/mistral-large",
      "test/must-reason",
    ]);
    // Models that cannot call tools are not offered: the planner cannot use them.
    expect(ids(res)).not.toContain("test/no-tools");
    expect(ids(res)).not.toContain("meta/llama-chat");
  });

  it("gives each model its name, provider, context length and prices per million tokens", async () => {
    const session = await ctx.signIn();
    moreModels();

    const res = await models(session.token);

    expect(res.body.models[0]).toEqual({
      id: "anthropic/claude-sonnet-5.5",
      name: "Claude Sonnet 5.5",
      provider: "Anthropic",
      contextLength: 1_000_000,
      promptUsdPerMillion: 2,
      completionUsdPerMillion: 10,
      recommended: true,
    });
    expect(res.body.models[1]).toMatchObject({
      id: "google/gemini-3.8-flash",
      name: "Gemini 3.8 Flash",
      provider: "Google",
      promptUsdPerMillion: 0.825,
      completionUsdPerMillion: 4.125,
      recommended: true,
    });
    const byId = (id: string) => res.body.models.find((model: any) => model.id === id);
    expect(byId("anthropic/claude-opus-5")).toEqual({
      id: "anthropic/claude-opus-5",
      name: "Claude Opus 5",
      provider: "Anthropic",
      contextLength: 500_000,
      promptUsdPerMillion: 15,
      completionUsdPerMillion: 75,
      recommended: false,
    });
    // A free model costs 0; a price OpenRouter does not give is null, and so is a context
    // length it does not give.
    expect(byId("mistral/mistral-large")).toMatchObject({
      promptUsdPerMillion: 0,
      completionUsdPerMillion: 0,
      contextLength: null,
    });
    expect(byId("zeta/alpha-1")).toMatchObject({
      name: "alpha one",
      // No "Provider: " in OpenRouter's name: the first part of the id stands in.
      provider: "zeta",
      promptUsdPerMillion: null,
      completionUsdPerMillion: null,
    });
  });

  it("filters by what the parent types, in the id, the name and the provider", async () => {
    const session = await ctx.signIn();
    moreModels();
    const found = async (q: string) =>
      ids(await models(session.token, `?q=${encodeURIComponent(q)}`));

    // In any case, and anywhere in the text.
    expect(await found("CLAUDE")).toEqual([
      "anthropic/claude-sonnet-5.5",
      "anthropic/claude-opus-5",
    ]);
    expect(await found("opus")).toEqual(["anthropic/claude-opus-5"]);
    // By the id only, and by the provider.
    expect(await found("zeta/")).toEqual(["zeta/alpha-1"]);
    expect(await found("mistral")).toEqual(["mistral/mistral-large"]);
    // Several words: all of them, in any order.
    expect(await found("sonnet anthropic")).toEqual(["anthropic/claude-sonnet-5.5"]);
    expect(await found("  flash   gemini ")).toEqual(["google/gemini-3.8-flash"]);
    expect(await found("claude flash")).toEqual([]);
    // Nothing typed yet: everything. A model without tools is never found.
    expect(await found("")).toHaveLength(7);
    expect(await found("llama")).toEqual([]);
    // A word that is only in the name, and one that is only in the provider.
    expect(await found("one")).toEqual(["zeta/alpha-1"]);
    ctx.openrouter.models.push({ id: "x-ai/grok-5", name: "xAI: Grok 5" });
    await ctx.advance(25 * 3_600_000);
    expect(await found("xai")).toEqual(["x-ai/grok-5"]);
    // Signs that mean something in a pattern are plain text here.
    expect(await found("3.8")).toEqual(["google/gemini-3.8-flash"]);
    expect(await found(".*")).toEqual([]);
    expect(await found("%")).toEqual([]);
  });

  it("refuses a search text that is too long", async () => {
    const session = await ctx.signIn();

    const res = await models(session.token, `?q=${"x".repeat(101)}`);

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
    expect((await models(session.token, `?q=${"x".repeat(100)}`)).status).toBe(200);
  });

  it("answers from the server's copy: OpenRouter is asked once a day at most", async () => {
    const session = await ctx.signIn();
    await models(session.token);
    await models(session.token, "?q=claude");
    await request("GET", "/api/settings", { token: session.token });
    expect(ctx.openrouter.requests.filter((r) => r === "GET /models")).toHaveLength(1);

    // A model that is new at OpenRouter shows the next day.
    ctx.openrouter.models.push({ id: "new/model", name: "New: Model" });
    expect(ids(await models(session.token))).not.toContain("new/model");
    await ctx.advance(25 * 3_600_000);
    expect(ids(await models(session.token))).toContain("new/model");
    expect(ctx.openrouter.requests.filter((r) => r === "GET /models")).toHaveLength(2);
  });

  it("drops a model that OpenRouter no longer lists, with the next day's copy", async () => {
    const session = await ctx.signIn();
    moreModels();
    expect(ids(await models(session.token))).toContain("mistral/mistral-large");

    ctx.openrouter.models = ctx.openrouter.models.filter((m) => m.id !== "mistral/mistral-large");
    await ctx.advance(25 * 3_600_000);

    expect(ids(await models(session.token))).not.toContain("mistral/mistral-large");
    expect(ids(await models(session.token))).toContain("anthropic/claude-opus-5");
  });

  it("follows a change of a model's context length and price with the next day's copy", async () => {
    const session = await ctx.signIn();
    moreModels();
    await models(session.token);

    const opus = ctx.openrouter.models.find((m) => m.id === "anthropic/claude-opus-5")!;
    opus.contextLength = 800_000;
    opus.prompt = "0.00001";
    await ctx.advance(25 * 3_600_000);

    const res = await models(session.token, "?q=opus");
    expect(res.body.models[0]).toMatchObject({ contextLength: 800_000, promptUsdPerMillion: 10 });
  });

  it("keeps the short name of a recommended model, whatever OpenRouter calls it", async () => {
    const session = await ctx.signIn();
    ctx.openrouter.models[0]!.name = "Anthropic: Claude Sonnet 5.5 (2026-11-20)";

    const res = await models(session.token);

    // The same name as in the shortlist of the settings.
    expect(res.body.models[0]).toMatchObject({
      id: "anthropic/claude-sonnet-5.5",
      name: "Claude Sonnet 5.5",
      provider: "Anthropic",
    });
  });

  it("shows the ids when its copy has no names and OpenRouter is down", async () => {
    // A copy from before names were kept, and no way to fetch a new one.
    const session = await ctx.signIn();
    await ctx.db
      .insert(modelPrice)
      .values([{ modelId: "anthropic/claude-opus-5", supportsTools: true, fetchedAt: ctx.now() }]);
    ctx.openrouter.lookupsFail = 503;

    const res = await models(session.token, "?q=opus");

    expect(res.body.models).toEqual([
      expect.objectContaining({
        id: "anthropic/claude-opus-5",
        name: "anthropic/claude-opus-5",
        provider: "anthropic",
      }),
    ]);
  });

  it("does not offer a recommended model that OpenRouter no longer lists", async () => {
    // Review of #26, N1.
    const session = await ctx.signIn();
    await models(session.token);
    ctx.openrouter.models = ctx.openrouter.models.filter((m) => m.id !== "openai/gpt-6.1-sol");
    await ctx.advance(25 * 3_600_000);

    const res = await models(session.token);

    expect(ids(res)).toEqual([
      "anthropic/claude-sonnet-5.5",
      "google/gemini-3.8-flash",
      "test/must-reason",
    ]);
  });

  it("ignores a query value it does not know", async () => {
    // Review of #26, N3: the app may add one later.
    const session = await ctx.signIn();
    moreModels();

    const res = await models(session.token, "?q=opus&limit=20&v=3");

    expect(res.status).toBe(200);
    expect(ids(res)).toEqual(["anthropic/claude-opus-5"]);
  });

  it("still answers with yesterday's copy when OpenRouter is down", async () => {
    const session = await ctx.signIn();
    moreModels();
    await models(session.token);
    await ctx.advance(25 * 3_600_000);
    ctx.openrouter.lookupsFail = 503;

    const res = await models(session.token);

    expect(res.status).toBe(200);
    expect(res.body.models).toHaveLength(7);
  });

  it("offers the recommended models when it has no copy of the list at all", async () => {
    const session = await ctx.signIn();
    ctx.openrouter.lookupsFail = "network";

    const res = await models(session.token);

    expect(res.status).toBe(200);
    expect(res.body.models).toEqual([
      {
        id: "anthropic/claude-sonnet-5.5",
        name: "Claude Sonnet 5.5",
        provider: "Anthropic",
        contextLength: null,
        promptUsdPerMillion: null,
        completionUsdPerMillion: null,
        recommended: true,
      },
      expect.objectContaining({ id: "google/gemini-3.8-flash", provider: "Google" }),
      expect.objectContaining({ id: "openai/gpt-6.1-sol", provider: "OpenAI" }),
    ]);
    expect(ids(await models(session.token, "?q=gemini"))).toEqual(["google/gemini-3.8-flash"]);
  });

  it("fetches the list again at once when its copy is from before names were kept", async () => {
    // A copy made by the server before this change: fresh, but without names.
    const session = await ctx.signIn();
    await ctx.db.insert(modelPrice).values([
      {
        modelId: "anthropic/claude-opus-5",
        promptPrice: "0.000015",
        completionPrice: "0.000075",
        supportsTools: true,
        fetchedAt: ctx.now(),
      },
    ]);
    ctx.openrouter.models.push({ id: "anthropic/claude-opus-5", name: "Anthropic: Claude Opus 5" });

    const res = await models(session.token);

    expect(ctx.openrouter.requests.filter((r) => r === "GET /models")).toHaveLength(1);
    expect(
      res.body.models.find((model: any) => model.id === "anthropic/claude-opus-5"),
    ).toMatchObject({ name: "Claude Opus 5", provider: "Anthropic" });
    // And not again on the next call.
    await models(session.token);
    expect(ctx.openrouter.requests.filter((r) => r === "GET /models")).toHaveLength(1);
  });

  it("shows a model whose name OpenRouter does not give by its id", async () => {
    const session = await ctx.signIn();
    ctx.openrouter.models.push({ id: "plain/no-name" });

    const res = await models(session.token, "?q=plain");

    expect(res.body.models).toEqual([
      expect.objectContaining({ id: "plain/no-name", name: "plain/no-name", provider: "plain" }),
    ]);
  });
});
