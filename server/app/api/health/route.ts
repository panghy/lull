export const dynamic = "force-dynamic";

export function GET(): Response {
  return Response.json(
    {
      ok: true,
      service: "lull-server",
      commit: process.env.VERCEL_GIT_COMMIT_SHA || null,
    },
    { headers: { "cache-control": "no-store" } },
  );
}
