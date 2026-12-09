# Shared

The contract between the app and the server.

`schemas/` holds the tools the model can call (spec 5.3):

| File | What it is |
|---|---|
| [`schemas/manifest.json`](schemas/manifest.json) | Every tool of the server's registry as `name@version`, and the decision choices. An app build sends the tools it supports as `toolManifest`; the model gets only those. |
| `schemas/tools/<name>@<version>.json` | The arguments of one tool as JSON Schema (draft 2020-12). |

The files are written from the server's definitions in
[`server/lib/tools/schemas.ts`](../server/lib/tools/schemas.ts), so the server never reads
this folder at run time (Vercel builds only `server/`):

```bash
cd server && pnpm schemas:generate
```

A server test fails when a file here and the code differ. Do not edit the files by hand.

A tool the app renders changes only with a new version (`update_plan@2`): an installed app
keeps getting the versions its manifest lists.

CI checks that every `schemas/**/*.json` file is valid JSON:

```bash
scripts/check-schemas.sh
```
