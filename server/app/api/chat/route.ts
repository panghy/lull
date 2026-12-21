import { after } from "next/server";
import { z } from "zod";

import { resolveBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { listChat } from "@/lib/chat/store";
import {
  acceptsEventStream,
  encodeSseEvent,
  SSE_HEADERS,
  SSE_HEARTBEAT_FRAME,
  SSE_HEARTBEAT_MS,
  SSE_OPEN_FRAME,
  type ChatStreamEvent,
} from "@/lib/chat/stream";
import { bodyInHourCycle } from "@/lib/hour-cycle";
import { json, parse, readJson, sseErrorPayload } from "@/lib/http";
import { assertChatReady, chatTurn } from "@/lib/planner";
import { isStorableText, UNSTORABLE_TEXT } from "@/lib/text";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 120;

const bodySchema = z.strictObject({
  text: z.string().trim().min(1).max(4000).refine(isStorableText, UNSTORABLE_TEXT),
});

/** The thread as the parent sees it: hidden work collapsed, receipts kept. */
export const GET = authedRoute(async (_request, { db, session, now }) => {
  const baby = await resolveBaby(db, session.familyId, { babyHeader: session.babyHeader });
  return json(await listChat(db, baby.id, now, session.hourCycle));
});

/**
 * A parent message. Without `Accept: text/event-stream`, answers with one `ChatTurn` JSON.
 * With `Accept: text/event-stream`, streams SSE (`delta`, `work`, `reset`, `done`, `error`).
 * A client disconnect stops writing SSE frames but lets the turn finish and save.
 */
export const POST = authedRoute(async (request, { db, session }) => {
  const { text } = parse(bodySchema, await readJson(request));
  const baby = await resolveBaby(db, session.familyId, {
    babyHeader: session.babyHeader,
    write: true,
  });
  if (!acceptsEventStream(request)) {
    return json(
      bodyInHourCycle(
        await chatTurn(
          session.familyId,
          baby.id,
          session.deviceId,
          session.memberId,
          text,
          session.deviceHeader,
          { hourCycle: session.hourCycle, openSleepAsk: session.openSleepAsk },
        ),
        session.hourCycle,
      ),
    );
  }

  // Validate readiness before opening the stream so 404/409 errors keep their HTTP status.
  await assertChatReady(session.familyId, baby.id, session.deviceId);

  const encoder = new TextEncoder();
  let closed = false;
  let controllerRef: ReadableStreamDefaultController<Uint8Array> | undefined;
  let heartbeat: ReturnType<typeof setInterval> | undefined;

  const clearHeartbeat = () => {
    if (heartbeat !== undefined) {
      clearInterval(heartbeat);
      heartbeat = undefined;
    }
  };

  const enqueueFrame = (frame: string) => {
    if (closed || !controllerRef) return;
    try {
      controllerRef.enqueue(encoder.encode(frame));
    } catch {
      closed = true;
      clearHeartbeat();
    }
  };

  const send = (event: ChatStreamEvent) => {
    enqueueFrame(encodeSseEvent(event));
  };

  const finish = () => {
    clearHeartbeat();
    if (closed || !controllerRef) return;
    closed = true;
    try {
      controllerRef.close();
    } catch {
      // Stream was already closed or cancelled.
    }
  };

  let workPromise!: Promise<void>;
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      controllerRef = controller;
      // Flush HTTP 200 SSE headers immediately so proxies and URLSession don't wait for the first token.
      enqueueFrame(SSE_OPEN_FRAME);
      heartbeat = setInterval(() => {
        enqueueFrame(SSE_HEARTBEAT_FRAME);
      }, SSE_HEARTBEAT_MS);
      workPromise = (async () => {
        try {
          const turn = await chatTurn(
            session.familyId,
            baby.id,
            session.deviceId,
            session.memberId,
            text,
            session.deviceHeader,
            {
              onStreamEvent: send,
              hourCycle: session.hourCycle,
              openSleepAsk: session.openSleepAsk,
            },
          );
          // LUL-75: the deltas are the reply only; the card and the status line come in `done`.
          send({ type: "done", turn: bodyInHourCycle(turn, session.hourCycle) });
        } catch (error) {
          send({ type: "error", ...sseErrorPayload(error, request) });
        } finally {
          finish();
        }
      })();
    },
    cancel() {
      // Client disconnected: stop writing to the stream, but let the turn finish and save.
      closed = true;
      clearHeartbeat();
    },
  });

  // Keep the Vercel Node function alive until the turn finishes even if the client disconnects.
  try {
    after(() => workPromise);
  } catch {
    // Outside a Next.js request context (e.g. direct route calls in tests): `workPromise` is
    // already running in-process.
  }

  return new Response(stream, { status: 200, headers: SSE_HEADERS });
});
