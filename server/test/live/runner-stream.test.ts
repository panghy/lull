/**
 * The live runner's recording `fetch` must pass a streamed answer through as it arrives.
 *
 * The client (lib/llm/openrouter.ts) gives up when no byte arrives for 20 s
 * (STREAM_IDLE_TIMEOUT_MS), and starts that count again at the headers and at every chunk. A
 * wrapper that reads the whole answer before it hands anything on turns that into a cap of
 * 20 s on the whole call: every answer that streams for longer fails as `idle_timeout`, which
 * production would have taken.
 *
 * These tests use the real clock and a server on 127.0.0.1, because the point is what the
 * client sees over a real connection. They run side by side and take about 36 s.
 */
import http from "node:http";
import type { AddressInfo } from "node:net";

import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import { OpenRouterError, STREAM_IDLE_TIMEOUT_MS } from "@/lib/llm/openrouter";

import type { ApiTestContext } from "../harness";

import { LiveRun, type LiveScenario } from "./runner";

const KEY = "sk-or-v1-test-stream-0000000000000000000000000000";
const SECOND = 1000;

const sse = (data: unknown) => `data: ${JSON.stringify(data)}\n\n`;
const ANSWER = [
  sse({
    id: "gen-stream-1",
    model: "test/slow-model",
    choices: [{ delta: { role: "assistant", content: "Nap around 3:15 PM. " } }],
  }),
  // A multi-byte character, so a chunk cut in the middle of it would show.
  sse({ id: "gen-stream-1", choices: [{ delta: { content: "Schläft gut – 😴." }, finish_reason: "stop" }] }),
  sse({ id: "gen-stream-1", choices: [], usage: { prompt_tokens: 1000, completion_tokens: 20, cost: 0.002 } }),
  "data: [DONE]\n\n",
];
const ANSWER_TEXT = "Nap around 3:15 PM. Schläft gut – 😴.";

/** What the server sent on each path, byte for byte. */
const sent = new Map<string, Buffer[]>();

const server = http.createServer((req, res) => {
  const route = (req.url ?? "").split("/")[1] ?? "";
  req.resume();
  const write = (text: string | Buffer) => {
    const bytes = typeof text === "string" ? Buffer.from(text, "utf8") : text;
    sent.set(route, [...(sent.get(route) ?? []), bytes]);
    res.write(bytes);
  };
  const open = () => {
    res.writeHead(200, { "content-type": "text/event-stream; charset=utf-8" });
    res.flushHeaders();
  };
  const timers: NodeJS.Timeout[] = [];
  res.on("close", () => timers.forEach((timer) => clearTimeout(timer)));

  if (route === "steady") {
    // Headers at once, a keep-alive every 5 s, the answer at 35 s.
    open();
    for (let at = 5; at < 35; at += 5) {
      timers.push(setTimeout(() => write(": OPENROUTER PROCESSING\n\n"), at * SECOND));
    }
    timers.push(
      setTimeout(() => {
        for (const chunk of ANSWER) write(chunk);
        res.end();
      }, 35 * SECOND),
    );
  } else if (route === "silent") {
    // Nothing at all: no headers, no bytes.
  } else if (route === "headers") {
    // The headers, then nothing.
    open();
  } else if (route === "bytes") {
    // The answer cut into pieces that do not respect lines or characters.
    open();
    const all = Buffer.from(ANSWER.join(""), "utf8");
    let offset = 0;
    const next = () => {
      if (offset >= all.length) {
        res.end();
        return;
      }
      write(all.subarray(offset, offset + 7));
      offset += 7;
      timers.push(setTimeout(next, 2));
    };
    next();
  } else {
    res.writeHead(404).end();
  }
});

const scenario = { name: "stream", plannedSteps: 0, timeZone: "UTC" } as unknown as LiveScenario;

function liveRun(route: string) {
  const { port } = server.address() as AddressInfo;
  return new LiveRun({ now: () => new Date() } as unknown as ApiTestContext, scenario, {
    key: KEY,
    model: "test/slow-model",
    reasoning: "medium",
    outDir: "unused",
    maxCalls: 5,
    maxUsd: 1,
    baseUrl: `http://127.0.0.1:${port}/${route}`,
    // The real `fetch`: test/setup.ts replaces the global one, and it is restored below.
    fetch: (input, init) => fetch(input, init),
    log: () => {},
  });
}

const chat = (run: LiveRun) =>
  run.client.chat(KEY, { model: "test/slow-model", messages: [{ role: "user", content: "plan" }] });

describe("the live runner's recording fetch, with a streamed answer", () => {
  beforeAll(async () => {
    vi.unstubAllGlobals();
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  });
  afterAll(async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  });

  it.concurrent(
    "a chunk every 5 s for 35 s is an answer, as it is in production",
    { timeout: 60 * SECOND },
    async () => {
      const run = liveRun("steady");
      const result = await chat(run);

      expect(result.message.content).toBe(ANSWER_TEXT);
      expect(run.calls).toHaveLength(1);
      const call = run.calls[0]!;
      expect(call.error).toBeUndefined();
      expect(call.latencyMs).toBeGreaterThanOrEqual(35 * SECOND - 500);
      expect(call.latencyMs).toBeGreaterThan(STREAM_IDLE_TIMEOUT_MS);
      expect(call.response).toMatchObject({
        status: 200,
        id: "gen-stream-1",
        finishReason: "stop",
        message: { role: "assistant", content: ANSWER_TEXT },
      });
      expect(call).toMatchObject({ costUsd: 0.002, costEstimated: false });
      expect(run.stop).toBeUndefined();
    },
  );

  it.concurrent(
    "21 s without headers or bytes is an idle timeout, recorded as a timeout",
    { timeout: 60 * SECOND },
    async () => {
      const run = liveRun("silent");
      const started = Date.now();
      const error = await chat(run).then(
        () => undefined,
        (reason: unknown) => reason,
      );

      expect(error).toBeInstanceOf(OpenRouterError);
      expect(error).toMatchObject({ kind: "timeout", reason: "idle_timeout" });
      expect(Date.now() - started).toBeGreaterThanOrEqual(STREAM_IDLE_TIMEOUT_MS - 500);
      expect(Date.now() - started).toBeLessThan(STREAM_IDLE_TIMEOUT_MS + 5 * SECOND);
      expect(run.calls).toHaveLength(1);
      expect(run.calls[0]!.error?.kind).toBe("timeout");
      // The request may have been worked on: it counts by an estimate.
      expect(run.calls[0]).toMatchObject({ costEstimated: true });
      expect(run.calls[0]!.costUsd).toBeGreaterThan(0);
    },
  );

  it.concurrent(
    "headers and then 21 s of silence is an idle timeout, recorded as a timeout",
    { timeout: 60 * SECOND },
    async () => {
      const run = liveRun("headers");
      const started = Date.now();
      const error = await chat(run).then(
        () => undefined,
        (reason: unknown) => reason,
      );

      expect(error).toBeInstanceOf(OpenRouterError);
      expect(error).toMatchObject({ kind: "timeout", reason: "idle_timeout" });
      expect(Date.now() - started).toBeGreaterThanOrEqual(STREAM_IDLE_TIMEOUT_MS - 500);
      expect(Date.now() - started).toBeLessThan(STREAM_IDLE_TIMEOUT_MS + 5 * SECOND);
      expect(run.calls).toHaveLength(1);
      expect(run.calls[0]!.error?.kind).toBe("timeout");
      expect(run.calls[0]).toMatchObject({ costEstimated: true });
      expect(run.calls[0]!.latencyMs).toBeGreaterThanOrEqual(STREAM_IDLE_TIMEOUT_MS - 500);
    },
  );

  it.concurrent("hands on the bytes as they were sent, and records the same text", async () => {
    const run = liveRun("bytes");
    const { port } = server.address() as AddressInfo;
    // The wrapper itself, as the client calls it.
    const recordingFetch = (
      run as unknown as { recordingFetch(input: string, init: RequestInit): Promise<Response> }
    ).recordingFetch.bind(run);
    const response = await recordingFetch(`http://127.0.0.1:${port}/bytes/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${KEY}`, "content-type": "application/json" },
      body: JSON.stringify({ model: "test/slow-model", messages: [{ role: "user", content: "plan" }] }),
    });

    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toContain("text/event-stream");
    // More than one piece arrives: the answer was not held back until its end.
    const pieces: Buffer[] = [];
    const reader = response.body!.getReader();
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      pieces.push(Buffer.from(value));
    }
    expect(pieces.length).toBeGreaterThan(1);
    const got = Buffer.concat(pieces);
    expect(got.equals(Buffer.concat(sent.get("bytes")!))).toBe(true);
    expect(got.toString("utf8")).toBe(ANSWER.join(""));

    // What the transcript holds is what those bytes say.
    expect(run.calls).toHaveLength(1);
    expect(run.calls[0]!.error).toBeUndefined();
    expect(run.calls[0]!.response).toMatchObject({
      status: 200,
      id: "gen-stream-1",
      model: "test/slow-model",
      finishReason: "stop",
      message: { role: "assistant", content: ANSWER_TEXT },
      usage: { prompt_tokens: 1000, completion_tokens: 20, cost: 0.002 },
    });
    expect(run.calls[0]).toMatchObject({ costUsd: 0.002, costEstimated: false });
  });
});
