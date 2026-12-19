#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEB_DIR="$ROOT_DIR/AuthPlatform/web"
OUTPUT_DIR="$ROOT_DIR/.amplify"

assets=(
  index.html
  app.css
  app.js
  sw.js
  manifest.json
  manifest.webmanifest
  icon.svg
  icon-180.png
  vault-crypto.js
  workos.bundle.js
  msal.bundle.js
)

rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"

for asset in "${assets[@]}"; do
  source="$WEB_DIR/$asset"
  if [[ ! -s "$source" ]]; then
    echo "Missing required AuthPlatform PWA asset: $source" >&2
    exit 1
  fi
  cp "$source" "$OUTPUT_DIR/$asset"
done

node --check "$OUTPUT_DIR/app.js"
node --check "$OUTPUT_DIR/workos.bundle.js"
node --check "$OUTPUT_DIR/msal.bundle.js"
python3 -m json.tool "$OUTPUT_DIR/manifest.json" >/dev/null

printf 'Prepared %s static AuthPlatform PWA assets in %s\n' "${#assets[@]}" "$OUTPUT_DIR"
