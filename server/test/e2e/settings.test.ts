/**
 * Settings (spec 5.2): the family's OpenRouter key, credit left, the model with its
 * tool-support check, the reasoning level, today's cost and the call log.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { family, llmCall, modelPrice } from "@/lib/db/schema";

import { countRows, GLOBAL_TABLES, request, setupApi, TEST_MANAGED_CONFIG } from "../harness";
import { calls, say, VALID_KEY } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const SHORTLIST = [
  { id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5" },
  { id: "google/gemini-3.8-flash", name: "Gemini 3.8 Flash" },
  { id: "openai/gpt-6.1-sol", name: "GPT-6.1 Sol" },
];

describe("settings", () => {
  const ctx = setupApi();
  const get = (token: string) => request("GET", "/api/settings", { token });
  const putKey = (token: string, key: unknown) =>
    request("PUT", "/api/settings/key", { token, body: { key } });
  const patch = (token: string, body: unknown) =>
    request("PATCH", "/api/settings", { token, body });

  it("starts with the default model, medium reasoning and no key", async () => {
    const session = await ctx.signIn();

    const res = await get(session.token);

    expect(res.status).toBe(200);
    expect(res.body).toEqual({
      model: "anthropic/claude-sonnet-5.5",
      reasoning: "medium",
      todayCostUsd: 0,
      toolSupport: true,
      modelListed: true,
      shortlist: SHORTLIST,
      preferByok: false,
      volumeUnit: "ml",
    });
    // No key: nothing to ask OpenRouter about.
    expect(ctx.openrouter.requests).toEqual(["GET /models"]);
  });

  it("checks a key with OpenRouter, stores it encrypted and shows only its end", async () => {
    const session = await ctx.signIn();

    const res = await putKey(session.token, `  ${VALID_KEY}\n`);

    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ keyMasked: "sk-or-…abcd", creditLeftUsd: 4.37 });
    expect(JSON.stringify(res.body)).not.toContain(VALID_KEY);
    const [row] = await ctx.db.select().from(family).where(eq(family.id, session.family.id));
    expect(row!.openrouterKeyEncrypted).toMatch(/^v1\./);
    expect(row!.openrouterKeyEncrypted).not.toContain("sk-or");
    // Sealed for this family: it opens with this family's context only.
    expect(
      ctx.secrets.decrypt(
        row!.openrouterKeyEncrypted!,
        `family:${session.family.id}:openrouter_key`,
      ),
    ).toBe(VALID_KEY);
    expect(() =>
      ctx.secrets.decrypt(row!.openrouterKeyEncrypted!, "family:other:openrouter_key"),
    ).toThrow();
    // No route sends the key back.
    for (const path of ["/api/settings", "/api/sync", "/api/debug/calls", "/api/plan"]) {
      const body = JSON.stringify((await request("GET", path, { token: session.token })).body);
      expect(body, path).not.toContain(VALID_KEY);
    }
    expect(
      (await request("GET", "/api/sync", { token: session.token })).body.family.hasOpenRouterKey,
    ).toBe(true);
  });

  it("refuses a key OpenRouter does not accept, and stores nothing", async () => {
    const session = await ctx.signIn();

    const res = await putKey(session.token, "sk-or-v1-wrong-000000000000000000000000000000000");

    expect(res.status).toBe(400);
    expect(res.body.error).toEqual({
      code: "invalid_key",
      message: "OpenRouter does not accept this key.",
    });
    const [row] = await ctx.db.select().from(family);
    expect(row!.openrouterKeyEncrypted).toBeNull();
  });

  it("refuses text that cannot be a key without asking OpenRouter", async () => {
    const session = await ctx.signIn();

    for (const key of ["", "short", "has spaces in the middle of the key", "x".repeat(301)]) {
      expect((await putKey(session.token, key)).body.error.code, key).toBe("invalid_key");
    }
    expect((await putKey(session.token, 42)).status).toBe(400);
    expect(ctx.openrouter.requests).toEqual([]);
  });

  it("answers 503 when OpenRouter cannot be reached, and keeps the old key", async () => {
    const session = await ctx.signIn();
    await putKey(session.token, VALID_KEY);
    const [before] = await ctx.db.select().from(family);
    ctx.openrouter.keys.set("sk-or-v1-other-0000000000000000000000000000wxyz", {
      limitRemaining: 1,
    });

    ctx.openrouter.lookupsFail = "network";
    const down = await putKey(session.token, "sk-or-v1-other-0000000000000000000000000000wxyz");
    ctx.openrouter.lookupsFail = 500;
    const error = await putKey(session.token, "sk-or-v1-other-0000000000000000000000000000wxyz");

    expect(down.status).toBe(503);
    expect(down.body.error.code).toBe("openrouter_unavailable");
    expect(error.body.error.code).toBe("openrouter_unavailable");
    const [after] = await ctx.db.select().from(family);
    expect(after!.openrouterKeyEncrypted).toBe(before!.openrouterKeyEncrypted);
  });

  it("answers 503 when the server has no encryption key", async () => {
    const session = await ctx.signIn();
    ctx.useDeps({ secrets: undefined });

    const res = await putKey(session.token, VALID_KEY);

    expect(res.status).toBe(503);
    expect(res.body.error.code).toBe("encryption_unavailable");
    expect((await ctx.db.select().from(family))[0]!.openrouterKeyEncrypted).toBeNull();
  });

  it("shows the account's credit for a key without a limit of its own", async () => {
    const session = await ctx.signIn();
    ctx.openrouter.keys.set(VALID_KEY, { limitRemaining: null });

    const res = await putKey(session.token, VALID_KEY);

    expect(res.body.creditLeftUsd).toBe(7.5);
    // When OpenRouter will not say, the field is left out.
    ctx.openrouter.credits = null;
    expect((await get(session.token)).body.creditLeftUsd).toBeUndefined();
    expect((await get(session.token)).body.keyMasked).toBe("sk-or-…abcd");
  });

  it("still answers when OpenRouter is down: the credit is left out", async () => {
    const session = await ctx.signIn();
    await putKey(session.token, VALID_KEY);
    ctx.openrouter.lookupsFail = "network";

    const res = await get(session.token);

    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({
      keyMasked: "sk-or-…abcd",
      model: "anthropic/claude-sonnet-5.5",
      toolSupport: true,
    });
    expect(res.body.creditLeftUsd).toBeUndefined();
  });

  it("changes the model and the reasoning level", async () => {
    const session = await ctx.signIn();

    const res = await patch(session.token, { model: "google/gemini-3.8-flash", reasoning: "off" });

    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({
      model: "google/gemini-3.8-flash",
      reasoning: "off",
      toolSupport: true,
    });
    expect((await get(session.token)).body).toMatchObject({
      model: "google/gemini-3.8-flash",
      reasoning: "off",
    });
    expect((await patch(session.token, { reasoning: "high" })).body).toMatchObject({
      model: "google/gemini-3.8-flash",
      reasoning: "high",
    });
  });

  it("allows any OpenRouter model that can call tools, not only the recommended ones", async () => {
    const session = await ctx.signIn();

    const res = await patch(session.token, { model: "test/must-reason" });

    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ model: "test/must-reason", toolSupport: true });
  });

  it("refuses a model that cannot call tools: the planner could not use it", async () => {
    const session = await ctx.signIn();

    const res = await patch(session.token, { model: "test/no-tools" });

    expect(res.status).toBe(400);
    expect(res.body.error).toEqual({
      code: "model_without_tools",
      message: "This model cannot call tools, so Lull cannot plan with it. Choose another one.",
    });
    expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-5.5");
    // The reasoning level sent with it is not saved either.
    await patch(session.token, { model: "test/no-tools", reasoning: "high" });
    expect((await get(session.token)).body.reasoning).toBe("medium");
  });

  it("lets a family send the model it already has again, with a reasoning level", async () => {
    // Review of #26, N2: onboarding sends both. The family's model has no tools.
    const session = await ctx.signIn();
    await get(session.token);
    await ctx.db
      .update(family)
      .set({ model: "test/no-tools" })
      .where(eq(family.id, session.family.id));

    const res = await patch(session.token, { model: "test/no-tools", reasoning: "high" });

    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({
      model: "test/no-tools",
      reasoning: "high",
      toolSupport: false,
    });
    // Another model without tools is still refused.
    ctx.openrouter.models.push({ id: "test/no-tools-2", tools: false });
    await ctx.advance(25 * 3_600_000);
    expect((await patch(session.token, { model: "test/no-tools-2" })).status).toBe(400);
  });

  it("refuses a model that OpenRouter no longer lists, recommended or not", async () => {
    // Review of #26, N1: its old row is still in the table.
    const session = await ctx.signIn();
    ctx.openrouter.models.push({ id: "mistral/mistral-large", name: "Mistral: Mistral Large" });
    await get(session.token);
    ctx.openrouter.models = ctx.openrouter.models.filter(
      (m) => m.id !== "openai/gpt-6.1-sol" && m.id !== "mistral/mistral-large",
    );
    await ctx.advance(25 * 3_600_000);

    for (const model of ["openai/gpt-6.1-sol", "mistral/mistral-large"]) {
      const res = await patch(session.token, { model });
      expect(res.status).toBe(400);
      expect(res.body.error.code).toBe("unknown_model");
    }
    expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-5.5");
  });

  it("keeps a family's saved choice working after OpenRouter drops that model", async () => {
    const session = await ctx.signIn();
    await patch(session.token, { model: "openai/gpt-6.1-sol" });
    ctx.openrouter.models = ctx.openrouter.models.filter((m) => m.id !== "openai/gpt-6.1-sol");
    await ctx.advance(25 * 3_600_000);

    // Settings still open, the reasoning level can change, and the same model can be sent again.
    const settings = (await get(session.token)).body;
    expect(settings.model).toBe("openai/gpt-6.1-sol");
    // Review of #26, N5: the app is told at once, not by the next failed plan. The old row
    // said the model has tools; a model that is gone cannot plan.
    expect(settings).toMatchObject({ modelListed: false, toolSupport: false });
    // N6: the dropped model is not among the recommended ones any more.
    expect(settings.shortlist).toEqual(SHORTLIST.filter((m) => m.id !== "openai/gpt-6.1-sol"));
    expect((await patch(session.token, { reasoning: "low" })).status).toBe(200);
    const again = await patch(session.token, { model: "openai/gpt-6.1-sol", reasoning: "high" });
    expect(again.status).toBe(200);
    expect(again.body).toMatchObject({ model: "openai/gpt-6.1-sol", reasoning: "high" });
  });

  describe("the model of a family that never chose", () => {
    // Review of #26, N8. The default is the first recommended model. When OpenRouter drops
    // it, such a family must not be left with a model that cannot plan.
    const without = (...ids: string[]) =>
      ctx.openrouter.models.filter((model) => !ids.includes(model.id));
    const RECOMMENDED = SHORTLIST.map((model) => model.id);

    it("is the first recommended model that OpenRouter still lists with tools", async () => {
      const session = await ctx.signInReady();
      ctx.openrouter.models = without("anthropic/claude-sonnet-5.5");
      await ctx.advance(25 * 3_600_000);

      const settings = (await get(session.token)).body;

      expect(settings).toMatchObject({
        model: "google/gemini-3.8-flash",
        modelListed: true,
        toolSupport: true,
        shortlist: SHORTLIST.slice(1),
      });
      // The planner plans with it too.
      ctx.setNow(utc("09:00"));
      ctx.openrouter.script(say("Good morning."));
      await push(session.token, [event("sleep", at("19:30", -1), {}, at("07:00"))]);
      expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("google/gemini-3.8-flash");
    });

    it("skips a recommended model that is listed without tools", async () => {
      const session = await ctx.signIn();
      ctx.openrouter.models = ctx.openrouter.models.map((model) =>
        model.id === "anthropic/claude-sonnet-5.5" ? { ...model, tools: false } : model,
      );

      const settings = (await get(session.token)).body;

      expect(settings.model).toBe("google/gemini-3.8-flash");
      // Review of #33, F2: nor is it among the recommended ones, where choosing it would be
      // refused.
      expect(settings.shortlist).toEqual(SHORTLIST.slice(1));
      const chosen = await patch(session.token, { model: "anthropic/claude-sonnet-5.5" });
      expect(chosen.status).toBe(400);
      expect(chosen.body.error.code).toBe("model_without_tools");
    });

    it("takes the later version by its numbers: 5.10 comes after 5.6", async () => {
      // Review of #33, F3.
      const session = await ctx.signIn();
      ctx.openrouter.models = [
        ...without(...RECOMMENDED),
        { id: "anthropic/claude-sonnet-5.6", name: "Anthropic: Claude Sonnet 5.6" },
        { id: "anthropic/claude-sonnet-5.10", name: "Anthropic: Claude Sonnet 5.10" },
        { id: "anthropic/claude-sonnet-5.4", name: "Anthropic: Claude Sonnet 5.4" },
        // The same family counts before a higher number elsewhere.
        { id: "anthropic/claude-opus-9", name: "Anthropic: Claude Opus 9" },
      ];

      expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-5.10");
    });

    it("does not take a variant of the dropped model for the nearest one", async () => {
      // "anthropic/claude-sonnet-5.5:thinking" only adds to the dropped id.
      const session = await ctx.signIn();
      const variant = {
        id: "anthropic/claude-sonnet-5.5:thinking",
        name: "Anthropic: Claude Sonnet 5.5 (thinking)",
      };
      const others = without(...RECOMMENDED);
      ctx.openrouter.models = [
        ...others,
        variant,
        { id: "anthropic/claude-sonnet-5.4", name: "Anthropic: Claude Sonnet 5.4" },
        { id: "anthropic/claude-sonnet-5.6:beta", name: "Anthropic: Claude Sonnet 5.6 (beta)" },
      ];

      expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-5.4");

      // A variant is still better than another provider's model.
      ctx.openrouter.models = [
        ...others,
        variant,
        { id: "google/gemini-4-flash", name: "Google: Gemini 4 Flash" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-5.5:thinking");
    });

    it("ranks dash suffixes (-mini, -lite, -beta, dates) after the plain model", async () => {
      // Review of #39, nice-to-have 1.
      const session = await ctx.signIn();
      const others = without(...RECOMMENDED);

      // Anthropic: -beta and dated snapshots lose to a plain Sonnet.
      ctx.openrouter.models = [
        ...others,
        { id: "anthropic/claude-sonnet-5.5-beta", name: "Anthropic: Claude Sonnet 5.5 Beta" },
        { id: "anthropic/claude-sonnet-5.5-20261201", name: "Anthropic: Claude Sonnet 5.5 (Dec)" },
        {
          id: "anthropic/claude-sonnet-5.6-2026-12-01",
          name: "Anthropic: Claude Sonnet 5.6 (Dec)",
        },
        { id: "anthropic/claude-sonnet-5.4", name: "Anthropic: Claude Sonnet 5.4" },
      ];
      expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-5.4");

      // Google: -lite loses to a plain Flash.
      ctx.openrouter.models = [
        ...others,
        { id: "google/gemini-3.8-flash-lite", name: "Google: Gemini 3.8 Flash Lite" },
        { id: "google/gemini-3.9-flash", name: "Google: Gemini 3.9 Flash" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("google/gemini-3.9-flash");

      // OpenAI: -mini loses to a plain Sol, even when -mini shares the dropped version number.
      ctx.openrouter.models = [
        ...others,
        { id: "openai/gpt-6.1-mini", name: "OpenAI: GPT-6.1 Mini" },
        { id: "openai/gpt-6.2-sol", name: "OpenAI: GPT-6.2 Sol" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("openai/gpt-6.2-sol");

      // A dash-suffix model is still taken when no plain model from that provider is listed.
      ctx.openrouter.models = [
        ...others,
        { id: "openai/gpt-6.1-mini", name: "OpenAI: GPT-6.1 Mini" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("openai/gpt-6.1-mini");
    });

    it("keeps a dated or preview model of the same family ahead of another family", async () => {
      // Review of #41, nice-to-have 2.
      const session = await ctx.signIn();
      const others = without(...RECOMMENDED);

      ctx.openrouter.models = [
        ...others,
        {
          id: "anthropic/claude-3-5-sonnet-20241022",
          name: "Anthropic: Claude 3.5 Sonnet (2024-10-22)",
        },
        { id: "anthropic/claude-3.5-haiku", name: "Anthropic: Claude 3.5 Haiku" },
      ];
      expect((await get(session.token)).body.model).toBe("anthropic/claude-3-5-sonnet-20241022");

      ctx.openrouter.models = [
        ...others,
        { id: "google/gemini-3-flash-preview", name: "Google: Gemini 3 Flash Preview" },
        { id: "google/gemini-2.5-pro", name: "Google: Gemini 2.5 Pro" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("google/gemini-3-flash-preview");

      ctx.openrouter.models = [
        ...others,
        { id: "google/gemini-4-pro-preview", name: "Google: Gemini 4 Pro Preview" },
        { id: "google/gemma-3-27b-it", name: "Google: Gemma 3 27B" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("google/gemini-4-pro-preview");
    });

    it("picks sensible fallbacks from real Anthropic, Google, and OpenAI model ids", async () => {
      // Review of #41, nice-to-haves 1 and 4.
      const session = await ctx.signIn();
      const others = without(...RECOMMENDED);

      // Anthropic: latest plain Sonnet beats older Sonnet, :thinking, dated snapshots, Opus, Haiku.
      ctx.openrouter.models = [
        ...others,
        { id: "anthropic/claude-sonnet-4.5", name: "Anthropic: Claude Sonnet 4.5" },
        { id: "anthropic/claude-opus-4.1", name: "Anthropic: Claude Opus 4.1" },
        { id: "anthropic/claude-haiku-4.5", name: "Anthropic: Claude Haiku 4.5" },
        { id: "anthropic/claude-3.7-sonnet", name: "Anthropic: Claude 3.7 Sonnet" },
        {
          id: "anthropic/claude-3.7-sonnet:thinking",
          name: "Anthropic: Claude 3.7 Sonnet (thinking)",
        },
        {
          id: "anthropic/claude-3-5-sonnet-20241022",
          name: "Anthropic: Claude 3.5 Sonnet (2024-10-22)",
        },
      ];
      expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-4.5");

      // Google: latest plain Flash beats Flash Lite, Flash Preview, Flash Image, -001, Pro, Gemma.
      ctx.openrouter.models = [
        ...others,
        { id: "google/gemini-2.5-flash", name: "Google: Gemini 2.5 Flash" },
        { id: "google/gemini-2.5-flash-lite", name: "Google: Gemini 2.5 Flash Lite" },
        { id: "google/gemini-2.5-pro", name: "Google: Gemini 2.5 Pro" },
        { id: "google/gemini-2.0-flash-001", name: "Google: Gemini 2.0 Flash 001" },
        {
          id: "google/gemini-2.5-flash-preview-09-2025",
          name: "Google: Gemini 2.5 Flash Preview",
        },
        { id: "google/gemini-2.5-flash-image", name: "Google: Gemini 2.5 Flash Image" },
        { id: "google/gemma-3-27b-it", name: "Google: Gemma 3 27B" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("google/gemini-2.5-flash");

      // OpenAI: plain gpt-5 beats gpt-5-pro / gpt-5-codex / gpt-5-chat (fewer extra words),
      // gpt-5-mini, older gpt-4.1 / gpt-4o, and o-series models.
      ctx.openrouter.models = [
        ...others,
        { id: "openai/gpt-5", name: "OpenAI: GPT-5" },
        { id: "openai/gpt-5-chat", name: "OpenAI: GPT-5 Chat" },
        { id: "openai/gpt-5-codex", name: "OpenAI: GPT-5 Codex" },
        { id: "openai/gpt-5-pro", name: "OpenAI: GPT-5 Pro" },
        { id: "openai/gpt-5-mini", name: "OpenAI: GPT-5 Mini" },
        { id: "openai/gpt-oss-120b", name: "OpenAI: GPT-OSS 120B" },
        { id: "openai/gpt-4.1", name: "OpenAI: GPT-4.1" },
        { id: "openai/gpt-4o", name: "OpenAI: GPT-4o" },
        { id: "openai/gpt-4o-2024-11-20", name: "OpenAI: GPT-4o (2024-11-20)" },
        { id: "openai/gpt-4o-mini", name: "OpenAI: GPT-4o Mini" },
        { id: "openai/o3", name: "OpenAI: o3" },
        { id: "openai/o4-mini-high", name: "OpenAI: o4-mini High" },
      ];
      await ctx.advance(25 * 3_600_000);
      expect((await get(session.token)).body.model).toBe("openai/gpt-5");
    });

    it("is the listed model most like a recommended one when all three are gone", async () => {
      const session = await ctx.signIn();
      ctx.openrouter.models = [
        ...without(...RECOMMENDED),
        { id: "anthropic/claude-opus-5", name: "Anthropic: Claude Opus 5" },
        // Later in the alphabet, but less like "claude-sonnet-5.5".
        { id: "anthropic/claude-tiny-1", name: "Anthropic: Claude Tiny 1" },
        { id: "anthropic/claude-sonnet-5.4", name: "Anthropic: Claude Sonnet 5.4" },
        { id: "anthropic/claude-sonnet-5.6", name: "Anthropic: Claude Sonnet 5.6" },
        { id: "anthropic/claude-sonnet-5.7", name: "Anthropic: Claude Sonnet 5.7", tools: false },
        { id: "google/gemini-4-flash", name: "Google: Gemini 4 Flash" },
      ];

      const settings = (await get(session.token)).body;

      // Of the first recommended model's provider, with tools, the nearest name; of two that
      // are as near, the later one.
      expect(settings).toMatchObject({
        model: "anthropic/claude-sonnet-5.6",
        modelListed: true,
        toolSupport: true,
        shortlist: [],
      });
    });

    it("goes on to the provider of the next recommended model when the first has nothing", async () => {
      const session = await ctx.signIn();
      ctx.openrouter.models = [
        ...without(...RECOMMENDED),
        { id: "openai/gpt-7", name: "OpenAI: GPT-7" },
        { id: "google/gemini-4-flash", name: "Google: Gemini 4 Flash" },
      ];

      expect((await get(session.token)).body.model).toBe("google/gemini-4-flash");
    });

    it("is the first model of the picker when no provider of the three is left", async () => {
      const session = await ctx.signIn();
      ctx.openrouter.models = without(...RECOMMENDED);

      const settings = (await get(session.token)).body;

      const picker = await request("GET", "/api/models", { token: session.token });
      expect(picker.body.models[0].id).toBe("test/must-reason");
      expect(settings).toMatchObject({ model: "test/must-reason", modelListed: true });
    });

    it("stays the first recommended model when OpenRouter lists nothing with tools", async () => {
      const session = await ctx.signIn();
      ctx.openrouter.models = [{ id: "test/no-tools", name: "Test: No Tools", tools: false }];

      expect((await get(session.token)).body).toMatchObject({
        model: "anthropic/claude-sonnet-5.5",
        modelListed: false,
        toolSupport: false,
        shortlist: [],
      });
    });

    it("does not touch the choice of a family that made one", async () => {
      const session = await ctx.signIn();
      await patch(session.token, { model: "google/gemini-3.8-flash" });
      ctx.openrouter.models = without("google/gemini-3.8-flash");
      await ctx.advance(25 * 3_600_000);

      expect((await get(session.token)).body).toMatchObject({
        model: "google/gemini-3.8-flash",
        modelListed: false,
      });
    });

    describe("sending the default back, as onboarding does", () => {
      // Review of #33, F1. Onboarding sends settings.model together with the reasoning
      // level. That is not a choice: the family must go on following the default.
      const stored = async (familyId: string) =>
        (await ctx.db.select().from(family).where(eq(family.id, familyId)))[0]!;

      it("saves no model, so the family moves on when that model is dropped", async () => {
        const session = await ctx.signIn();
        const sent = await patch(session.token, {
          model: "anthropic/claude-sonnet-5.5",
          reasoning: "low",
        });

        expect(sent.status).toBe(200);
        expect(sent.body).toMatchObject({ model: "anthropic/claude-sonnet-5.5", reasoning: "low" });
        expect(await stored(session.family.id)).toMatchObject({
          model: null,
          reasoningLevel: "low",
        });

        ctx.openrouter.models = without("anthropic/claude-sonnet-5.5");
        await ctx.advance(25 * 3_600_000);
        expect((await get(session.token)).body).toMatchObject({
          model: "google/gemini-3.8-flash",
          modelListed: true,
          toolSupport: true,
        });
      });

      it("saves nothing at all when only the default is sent", async () => {
        const session = await ctx.signIn();

        const sent = await patch(session.token, { model: "anthropic/claude-sonnet-5.5" });

        expect(sent.status).toBe(200);
        expect(sent.body.model).toBe("anthropic/claude-sonnet-5.5");
        expect((await stored(session.family.id)).model).toBeNull();
      });

      it("holds for the default of the day, not for the first recommended model", async () => {
        const session = await ctx.signIn();
        ctx.openrouter.models = without("anthropic/claude-sonnet-5.5");
        expect((await get(session.token)).body.model).toBe("google/gemini-3.8-flash");

        await patch(session.token, { model: "google/gemini-3.8-flash", reasoning: "high" });

        expect((await stored(session.family.id)).model).toBeNull();
      });

      it("still saves another model, and the same model for a family that chose it", async () => {
        const session = await ctx.signIn();
        await patch(session.token, { model: "openai/gpt-6.1-sol" });
        expect((await stored(session.family.id)).model).toBe("openai/gpt-6.1-sol");

        // Now the default is sent: for this family it is a choice, a change of model.
        await patch(session.token, { model: "anthropic/claude-sonnet-5.5" });
        expect((await stored(session.family.id)).model).toBe("anthropic/claude-sonnet-5.5");
        await patch(session.token, { model: "anthropic/claude-sonnet-5.5", reasoning: "low" });
        expect((await stored(session.family.id)).model).toBe("anthropic/claude-sonnet-5.5");
      });
    });

    it("lets such a family send the model it is shown again, and choose another", async () => {
      const session = await ctx.signIn();
      ctx.openrouter.models = without("anthropic/claude-sonnet-5.5");
      expect((await get(session.token)).body.model).toBe("google/gemini-3.8-flash");

      // The dropped model is not "the model it already has": it is checked, and refused.
      const gone = await patch(session.token, { model: "anthropic/claude-sonnet-5.5" });
      expect(gone.status).toBe(400);
      expect(gone.body.error.code).toBe("unknown_model");
      const same = await patch(session.token, { model: "google/gemini-3.8-flash" });
      expect(same.status).toBe(200);
    });
  });

  it("says whether OpenRouter lists the family's model", async () => {
    const session = await ctx.signIn();

    expect((await get(session.token)).body).toMatchObject({ modelListed: true, toolSupport: true });
    await ctx.db
      .update(family)
      .set({ model: "test/no-tools" })
      .where(eq(family.id, session.family.id));
    // Listed, but without tools.
    expect((await get(session.token)).body).toMatchObject({
      modelListed: true,
      toolSupport: false,
    });
  });

  it("leaves both out, and keeps the three recommended models, while it has no copy of the list", async () => {
    const session = await ctx.signIn();
    ctx.openrouter.lookupsFail = "network";

    const res = await get(session.token);

    expect(res.body.modelListed).toBeUndefined();
    expect(res.body.toolSupport).toBeUndefined();
    expect(res.body.shortlist).toEqual(SHORTLIST);
  });

  it("still shows the warning for a family that chose such a model before", async () => {
    const session = await ctx.signIn();
    await get(session.token);
    await ctx.db
      .update(family)
      .set({ model: "test/no-tools" })
      .where(eq(family.id, session.family.id));

    const res = await get(session.token);

    expect(res.body).toMatchObject({ model: "test/no-tools", toolSupport: false });
    // Changing only the reasoning level is not refused because of the old choice.
    const changed = await patch(session.token, { reasoning: "low" });
    expect(changed.status).toBe(200);
    expect(changed.body).toMatchObject({ model: "test/no-tools", reasoning: "low" });
  });

  it("refuses a model id OpenRouter does not have, and bad values", async () => {
    const session = await ctx.signIn();

    const typo = await patch(session.token, { model: "anthropic/claude-sonet" });

    expect(typo.status).toBe(400);
    expect(typo.body.error.code).toBe("unknown_model");
    expect((await patch(session.token, { reasoning: "extreme" })).status).toBe(400);
    expect((await patch(session.token, {})).status).toBe(400);
    expect((await patch(session.token, { model: "x", key: "y" })).status).toBe(400);
    expect((await get(session.token)).body.model).toBe("anthropic/claude-sonnet-5.5");
  });

  it("accepts a model it cannot check while the model list is unknown", async () => {
    const session = await ctx.signIn();
    ctx.openrouter.lookupsFail = 503;

    const res = await patch(session.token, { model: "someone/new-model" });

    expect(res.status).toBe(200);
    expect(res.body.model).toBe("someone/new-model");
    expect(res.body.toolSupport).toBeUndefined();
  });

  it("fetches the model list at most once a day", async () => {
    const session = await ctx.signIn();
    await get(session.token);
    await get(session.token);
    await patch(session.token, { model: "openai/gpt-6.1-sol" });
    expect(ctx.openrouter.requests.filter((r) => r === "GET /models")).toHaveLength(1);
    expect(await ctx.db.select().from(modelPrice)).toHaveLength(5);

    await ctx.advance(25 * 3_600_000);
    ctx.openrouter.models.push({ id: "new/model" });
    await get(session.token);

    expect(ctx.openrouter.requests.filter((r) => r === "GET /models")).toHaveLength(2);
    expect(await ctx.db.select().from(modelPrice)).toHaveLength(6);
  });

  it("needs a signed-in device", async () => {
    expect((await request("GET", "/api/settings")).status).toBe(401);
    expect((await request("PUT", "/api/settings/key", { body: { key: VALID_KEY } })).status).toBe(
      401,
    );
    expect((await request("GET", "/api/debug/calls")).status).toBe(401);
  });

  it("refuses key and settings changes from a non-owner caregiver, while still allowing read access", async () => {
    const owner = await ctx.signIn("apple-settings-owner", { displayName: "Owner" });
    expect((await putKey(owner.token, VALID_KEY)).status).toBe(200);
    const [beforeFamily] = await ctx.db
      .select()
      .from(family)
      .where(eq(family.id, owner.family.id));

    const inv = (await request("POST", "/api/invites", { token: owner.token })).body.invite;
    const caregiver = await ctx.signIn("apple-settings-caregiver", { displayName: "Caregiver" });
    expect(
      (await request("POST", `/api/invites/${inv.token}/accept`, { token: caregiver.token }))
        .status,
    ).toBe(200);

    // Caregiver can still read settings (masked key, model, reasoning, cost).
    const read = await get(caregiver.token);
    expect(read.status).toBe(200);
    expect(read.body).toMatchObject({ keyMasked: "sk-or-…abcd", reasoning: "medium" });

    // Caregiver cannot replace the family's OpenRouter key (nor trigger outbound OpenRouter checks).
    const attackerKey = "sk-or-v1-attacker-00000000000000000000000000009999";
    ctx.openrouter.keys.set(attackerKey, { limitRemaining: 5 });
    ctx.openrouter.requests.length = 0;

    const swapKey = await putKey(caregiver.token, attackerKey);
    expect(swapKey.status).toBe(403);
    expect(swapKey.body.error.code).toBe("owner_required");
    expect(ctx.openrouter.requests).toEqual([]);

    const [afterSwapAttempt] = await ctx.db
      .select()
      .from(family)
      .where(eq(family.id, owner.family.id));
    expect(afterSwapAttempt!.openrouterKeyEncrypted).toBe(beforeFamily!.openrouterKeyEncrypted);

    // Caregiver cannot change model or reasoning level.
    const changeSettings = await patch(caregiver.token, {
      model: "openai/gpt-6.1-sol",
      reasoning: "high",
    });
    expect(changeSettings.status).toBe(403);
    expect(changeSettings.body.error.code).toBe("owner_required");
    expect((await get(owner.token)).body).toMatchObject({
      model: "anthropic/claude-sonnet-5.5",
      reasoning: "medium",
    });

    // Once promoted to owner, the member can update settings and replace the key.
    expect(
      (await request("POST", `/api/members/${caregiver.member.id}/owner`, { token: owner.token }))
        .status,
    ).toBe(200);
    const promotedPatch = await patch(caregiver.token, {
      model: "openai/gpt-6.1-sol",
      reasoning: "low",
    });
    expect(promotedPatch.status).toBe(200);
    expect(promotedPatch.body).toMatchObject({ model: "openai/gpt-6.1-sol", reasoning: "low" });
    const promotedKey = await putKey(caregiver.token, attackerKey);
    expect(promotedKey.status).toBe(200);
    expect(promotedKey.body.keyMasked).toBe("sk-or-…9999");
  });
});

describe("the call log", () => {
  const ctx = setupApi();
  const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];

  it("saves tokens, cost, latency, tools and the outcome of every call", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script({
      calls: [plan(NAP), reply("ok")],
      usage: { prompt_tokens: 2100, completion_tokens: 320, reasoning_tokens: 96, cost: 0.0123 },
    });
    await push(session.token, [event("sleep", at("09:30"), {}, at("11:00"))]);

    const [call] = await ctx.db.select().from(llmCall);
    expect(call).toMatchObject({
      familyId: session.family.id,
      memberId: session.member.id,
      purpose: "plan",
      model: "anthropic/claude-sonnet-5.5",
      reasoning: "medium",
      promptTokens: 2100,
      completionTokens: 320,
      reasoningTokens: 96,
      costUsd: "0.012300",
      estimated: false,
      outcome: "ok",
      generationId: "gen-1",
      toolCalls: ["update_plan", "reply"],
      validation: "ok",
    });
    expect(call!.latencyMs).toBeGreaterThanOrEqual(0);
  });

  it("estimates the cost from the cached prices when the answer has none", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script({
      text: "Hello.",
      usage: { prompt_tokens: 1000, completion_tokens: 200, cost: null },
    });

    await request("POST", "/api/chat", { token: session.token, body: { text: "hi" } });

    const [call] = await ctx.db.select().from(llmCall);
    // 1000 x 0.000002 + 200 x 0.00001
    expect(call).toMatchObject({ costUsd: "0.004000", estimated: true, purpose: "chat" });
  });

  it("adds up today's cost in the family's time zone", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    const hello = async () => {
      ctx.openrouter.script({ text: "Hello.", usage: { cost: 0.01 } });
      await request("POST", "/api/chat", { token, body: { text: "hi" } });
    };

    // 23:30 in New York on the 7th, then 00:30 and 09:00 on the 8th.
    ctx.setNow(utc("23:30", -1));
    await hello();
    expect((await request("GET", "/api/settings", { token })).body.todayCostUsd).toBe(0.01);
    ctx.setNow(utc("00:30"));
    await hello();
    ctx.setNow(utc("09:00"));
    await hello();

    expect((await request("GET", "/api/settings", { token })).body.todayCostUsd).toBe(0.02);
  });

  it("lists the last 50 calls, newest first, without the key or the messages", async () => {
    const session = await ctx.signInReady();
    const other = await ctx.signInReady({ sub: "apple-sub-2" });
    ctx.useDeps({
      managedConfig: {
        ...TEST_MANAGED_CONFIG,
        thresholds: { ...TEST_MANAGED_CONFIG.thresholds, chatBurstHourlyCap: 200, chatBurstDailyCap: 200 },
      },
    });
    ctx.setNow(utc("08:00"));
    ctx.openrouter.respond = () => say("Hello.");
    for (let i = 0; i < 52; i += 1) {
      await ctx.advance(1_000);
      await request("POST", "/api/chat", {
        token: session.token,
        body: { text: `secret message ${i}` },
      });
    }
    ctx.openrouter.respond = undefined;
    ctx.openrouter.script({ fail: "timeout" });
    await ctx.advance(1_000);
    await request("POST", "/api/chat", { token: session.token, body: { text: "one more" } });

    const res = await request("GET", "/api/debug/calls", { token: session.token });

    expect(res.status).toBe(200);
    expect(res.body).toHaveLength(50);
    expect(res.body[0]).toEqual({
      id: expect.any(String),
      createdAt: ctx.now().toISOString(),
      purpose: "chat",
      model: "anthropic/claude-sonnet-5.5",
      reasoning: "medium",
      promptTokens: null,
      completionTokens: null,
      reasoningTokens: null,
      cachedTokens: null,
      cacheWriteTokens: null,
      totalTokens: null,
      costUsd: null,
      estimated: false,
      latencyMs: expect.any(Number),
      outcome: "timeout",
      tools: [],
      validation: "total_timeout",
      // LUL-68: the turn the call belongs to.
      turnId: expect.stringMatching(/^[0-9a-f-]{36}$/),
      step: 1,
      retryReason: null,
    });
    expect(
      res.body.find((call: any) => call.purpose === "chat" && call.outcome === "ok"),
    ).toMatchObject({
      totalTokens: 1350,
      costUsd: 0.0039,
      tools: [],
      validation: "ok",
    });
    // The extra calls that folded old chat turns away are in the log too (at turn 31 and 42 under VERBATIM_TURNS=20).
    expect(res.body.filter((call: any) => call.purpose === "compact")).toHaveLength(2);
    const text = JSON.stringify(res.body);
    expect(text).not.toContain("sk-or");
    expect(text).not.toContain("secret message");
    // Another family sees only its own calls.
    expect((await request("GET", "/api/debug/calls", { token: other.token })).body).toEqual([]);
  }, 60_000);

  it("removes the calls and the planner's state with the account", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));
    await push(session.token, [event("sleep", at("09:30"), {}, at("11:00"))]);
    expect(await countRows(ctx.db)).toMatchObject({
      llm_call: 1,
      plan: 1,
      planner_state: 1,
      chat_message: 6,
    });

    await request("DELETE", "/api/account", { token: session.token });

    const counts = await countRows(ctx.db);
    for (const table of GLOBAL_TABLES) delete counts[table];
    expect(
      Object.values(counts).every((n) => n === 0),
      JSON.stringify(counts),
    ).toBe(true);
  });
});
