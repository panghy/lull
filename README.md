# Lull

Lull is an iOS app that logs a baby's day and keeps a flexible AI sleep plan for the rest of it.
Manual logging, history, and caregiver sync stay free forever; AI planning and Ask Lull chat are
backed by a single family-wide App Store subscription (Standard, Pro, or BYOK with your own
OpenRouter key).

- Website: [lull.family](https://lull.family) ([Privacy Policy](https://lull.family/privacy) · [Terms of Use](https://lull.family/terms) · [Support](https://lull.family/support))
- License: Source-available, All Rights Reserved — see [`LICENSE`](LICENSE).

## Layout

| Folder | What lives there |
|---|---|
| [`ios/`](ios/README.md) | The iPhone app (Swift 6, SwiftUI, iOS 26). |
| [`server/`](server/README.md) | The backend: one Next.js (TypeScript) project on Vercel. |
| [`shared/`](shared/README.md) | The tools the model can call, as JSON Schema, and the tool manifest. Written from the server's definitions. |
| `scripts/` | Small repo checks that CI runs. |

## Names

| Thing | Value |
|---|---|
| App name | Lull |
| Domain | lull.family |
| Bundle id | `baby.lull.app` (prefix `baby.lull`) |

## Run the server

You need Node 24 and pnpm 10.

```bash
cd server
pnpm install
pnpm dev        # http://localhost:3000/api/health
```

The tests need nothing else: they run on an in-process Postgres. To run the API itself you
need a Postgres database; see [`server/README.md`](server/README.md#database).

Before you push:

```bash
cd server
pnpm typecheck
pnpm test
pnpm build
```

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every push:

1. `server`: install, typecheck, test, build. The tests run twice: on the in-process
   Postgres, and on a Postgres 18 service through `pg`, the driver production uses.
2. `shared`: every file in `shared/schemas/` must be valid JSON. (The `server` tests check
   that those files match the server's tool definitions.)

There is no iOS job yet. iOS builds are local Xcode archives for now.

## Deploy

Vercel builds `server/` on every push. A push to `main` goes to production; any other
branch gets a preview URL. See [`server/README.md`](server/README.md#deploy) for the
project settings and how to check a deploy.

## Conventions

1. Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `chore:`, `docs:`, `test:`, `ci:`).
2. Write the test first.
3. Never commit secrets. Keys go in Vercel environment variables.
