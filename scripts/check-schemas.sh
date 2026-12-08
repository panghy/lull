#!/usr/bin/env bash
# Fails when a file under shared/schemas is not valid JSON.
set -euo pipefail

dir="${1:-$(cd "$(dirname "$0")/.." && pwd)/shared/schemas}"
count=0
failed=0

while IFS= read -r -d '' file; do
  count=$((count + 1))
  if ! node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$file" 2>/dev/null; then
    echo "invalid JSON: $file" >&2
    failed=1
  fi
done < <(find "$dir" -type f -name '*.json' -print0)

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "checked $count schema file(s) in $dir"
