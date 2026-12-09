import { z } from "zod";

import { AppleTokenError, AppleUnavailableError } from "./auth/apple";
import { DbUnconfiguredError } from "./db/client";

/** Larger bodies are refused. Vercel's own limit is 4.5 MB. */
export const MAX_BODY_BYTES = 4_000_000;

/**
 * An error the API reports to the app as `{ "error": { "code", "message" } }`.
 * `extra` adds fields next to `error` (for example the stored event on a 409).
 */
export class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly extra: Record<string, unknown> = {},
    readonly headers: Record<string, string> = {},
  ) {
    super(message);
    this.name = "HttpError";
  }
}

export const badRequest = (message: string) => new HttpError(400, "invalid_request", message);
export const notFound = (message: string) => new HttpError(404, "not_found", message);
export const unauthorized = (message = "A valid device token is required.") =>
  new HttpError(401, "unauthorized", message, {}, { "www-authenticate": "Bearer" });

/** A JSON response that is never cached: every answer depends on the caller. */
export function json(body: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return Response.json(body, { status, headers: { "cache-control": "no-store", ...headers } });
}

export function noContent(): Response {
  return new Response(null, { status: 204, headers: { "cache-control": "no-store" } });
}

/** Reads a JSON body. Throws a 400 for anything that is not JSON, and a 413 for a huge body. */
export async function readJson(request: Request): Promise<unknown> {
  const text = await request.text();
  if (Buffer.byteLength(text) > MAX_BODY_BYTES) {
    throw new HttpError(413, "payload_too_large", "The request body is too large.");
  }
  try {
    return JSON.parse(text);
  } catch {
    throw badRequest("The request body must be JSON.");
  }
}

/** The first problem in a failed parse, as "path: message". */
export function describeIssue(error: z.ZodError): string {
  const issue = error.issues[0];
  if (!issue) return "Invalid value.";
  const path = issue.path.join(".");
  return path ? `${path}: ${issue.message}` : issue.message;
}

/** Parses with a zod schema. Throws a 400 that names the first bad field. */
export function parse<T extends z.ZodType>(schema: T, value: unknown): z.output<T> {
  const result = schema.safeParse(value);
  if (!result.success) throw badRequest(describeIssue(result.error));
  return result.data;
}

type RouteContext<P> = { params: Promise<P> };

/**
 * Wraps a route handler: awaits the path params and turns thrown errors into JSON answers.
 * An unexpected error is logged and answered with a 500 that says nothing about the cause.
 */
export function route<P = Record<string, never>>(
  handler: (request: Request, params: P) => Promise<Response>,
): (request: Request, context: RouteContext<P>) => Promise<Response> {
  return async (request, context) => {
    try {
      return await handler(request, await context.params);
    } catch (error) {
      return errorResponse(error);
    }
  };
}

export function errorResponse(error: unknown): Response {
  if (error instanceof HttpError) {
    return json(
      { error: { code: error.code, message: error.message }, ...error.extra },
      error.status,
      error.headers,
    );
  }
  if (error instanceof AppleTokenError) {
    return json({ error: { code: "invalid_token", message: error.message } }, 401);
  }
  if (error instanceof AppleUnavailableError) {
    console.error("Apple's keys could not be fetched", error.cause);
    return json(
      { error: { code: "apple_unavailable", message: `${error.message} Try again.` } },
      503,
    );
  }
  if (error instanceof DbUnconfiguredError) {
    return json(
      { error: { code: "db_unavailable", message: "The server has no database yet." } },
      503,
    );
  }
  console.error("unexpected error in an API route", error);
  return json({ error: { code: "internal", message: "Something went wrong." } }, 500);
}
