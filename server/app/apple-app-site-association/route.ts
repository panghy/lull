import { aasaResponse } from "@/lib/aasa";

export const dynamic = "force-dynamic";

/** Root fallback path Apple checks if `/.well-known/apple-app-site-association` is unavailable. */
export function GET(): Response {
  return aasaResponse();
}
