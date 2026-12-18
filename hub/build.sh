#!/bin/bash
# Deploys the pairing hub. This is the one operator step — it runs on your
# machine, once. Friends never touch it.
set -euo pipefail
cd "$(dirname "$0")"

if grep -q "REPLACE_WITH_YOUR_KV_NAMESPACE_ID" wrangler.toml; then
  echo "create the KV namespace first and put its id in wrangler.toml:" >&2
  echo "  npx wrangler kv namespace create PAIRS" >&2
  exit 1
fi

# The hub installs this script into other accounts, so it is imported as text
# rather than executed. Copied from the single source of truth.
cp ../worker/index.js worker-script.txt
echo "worker-script.txt refreshed from ../worker/index.js"

npx --yes wrangler@latest deploy
