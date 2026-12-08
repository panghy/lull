# Shared

The contract between the app and the server.

`schemas/` holds the tool schemas as JSON Schema files. They are the single source for
the generated Swift and TypeScript types. The folder is empty until the planner tools
are defined.

CI checks that every `schemas/**/*.json` file is valid JSON:

```bash
scripts/check-schemas.sh
```
