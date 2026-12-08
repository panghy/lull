# Lull server

One Next.js (App Router, TypeScript) project. It will hold the API under `/api/*` and,
later, the website pages.

Today it has one route:

| Route | What it does |
|---|---|
| `GET /api/health` | Returns `{ "ok": true, "service": "lull-server", "commit": "<sha or null>" }`. `commit` is the Git commit Vercel deployed. |

## Commands

```bash
pnpm install
pnpm dev         # local server on http://localhost:3000
pnpm typecheck
pnpm test        # Vitest; tests sit next to the code as *.test.ts
pnpm build
```

## Deploy

The Vercel project is linked to this GitHub repo with these settings:

| Setting | Value |
|---|---|
| Root Directory | `server` |
| Framework Preset | Next.js |
| Production Branch | `main` |
| Node.js Version | 24.x (from `engines` in `package.json`) |
| Install and build commands | Defaults (`pnpm install`, `next build`) |

Check a deploy after a push to `main`:

```bash
git rev-parse HEAD
curl -s https://<production-domain>/api/health
```

The `commit` in the response must equal the pushed commit.
