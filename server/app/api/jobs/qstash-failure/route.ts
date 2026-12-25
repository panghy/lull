import { getDeps } from "@/lib/deps";
import { HttpError, json, route } from "@/lib/http";
import { failureCallbackUrl } from "@/lib/qstash";

export const maxDuration = 15;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_ID_LENGTH = 200;

function safeId(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 && trimmed.length <= MAX_ID_LENGTH ? trimmed : null;
}

function safeNumber(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

function safePathname(rawUrl: unknown): string | null {
  if (typeof rawUrl !== "string" || rawUrl.trim() === "") return null;
  try {
    return new URL(rawUrl).pathname;
  } catch {
    return null;
  }
}

function extractSourceIds(sourceBody: unknown): { jobId?: string; nudgeId?: string } {
  if (typeof sourceBody !== "string" || sourceBody.length === 0) return {};
  try {
    const decoded = Buffer.from(sourceBody, "base64").toString("utf8");
    const parsed: unknown = JSON.parse(decoded);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return {};
    const record = parsed as Record<string, unknown>;
    const out: { jobId?: string; nudgeId?: string } = {};
    if (typeof record.jobId === "string" && UUID_RE.test(record.jobId)) {
      out.jobId = record.jobId.toLowerCase();
    }
    if (typeof record.nudgeId === "string" && UUID_RE.test(record.nudgeId)) {
      out.nudgeId = record.nudgeId.toLowerCase();
    }
    return out;
  } catch {
    return {};
  }
}

/**
 * QStash failure callback invoked when a scheduled job exhausts all retries.
 * Authenticated strictly via QStash's `Upstash-Signature`, performs zero database I/O,
 * logs only allowlisted non-PII metadata, and always answers 200 after a valid signature.
 */
export const POST = route(async (request) => {
  const { qstash, publicBaseUrl } = getDeps();
  if (!qstash || !publicBaseUrl) {
    throw new HttpError(
      503,
      "push_unavailable",
      "The server is not set up for QStash failure callbacks.",
    );
  }

  const rawBody = await request.text();
  const signed = await qstash.verify({
    signature: request.headers.get("upstash-signature"),
    body: rawBody,
    url: failureCallbackUrl(publicBaseUrl),
  });
  if (!signed) {
    throw new HttpError(401, "invalid_signature", "The request is not from QStash.");
  }

  let record: Record<string, unknown> | null = null;
  try {
    const parsed: unknown = JSON.parse(rawBody);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      record = parsed as Record<string, unknown>;
    }
  } catch {
    record = null;
  }

  const sourceIds = extractSourceIds(record?.sourceBody);
  console.error("qstash job failed permanently", {
    event: "qstash_job_failed",
    sourceMessageId: safeId(record?.sourceMessageId),
    dlqId: safeId(record?.dlqId),
    jobPath: safePathname(record?.url),
    status: safeNumber(record?.status),
    retried: safeNumber(record?.retried),
    maxRetries: safeNumber(record?.maxRetries),
    ...(sourceIds.jobId ? { jobId: sourceIds.jobId } : {}),
    ...(sourceIds.nudgeId ? { nudgeId: sourceIds.nudgeId } : {}),
  });

  return json({ ok: true }, 200);
});
