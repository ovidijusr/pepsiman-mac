#!/usr/bin/env bash
# Deploy web/dist/ to Cloudflare Pages ("pepsiman" project → https://pepsiman.ovi.lt).
# Replaces pepsi-core.*.bin and pepsi_wasm.*.wasm with their pre-compressed q11 .br
# siblings and emits _headers so Cloudflare serves them as Brotli q11 to browsers
# (and transparently decompresses for clients without Accept-Encoding: br).
set -euo pipefail

cd "$(dirname "$0")/.."
DIST="web/dist"
[[ -f "$DIST/index.html" ]] || { echo "Run 'bun run web/build.ts' first." >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

rsync -a --exclude='*.br' --exclude='*.gz' "$DIST/" "$STAGE/"

# Swap in q11 Brotli for large binary assets that Cloudflare doesn't auto-compress (or compresses weakly).
for f in "$DIST"/pepsi-core.*.bin "$DIST"/pepsi_wasm.*.wasm; do
  [[ -f "$f.br" ]] && cp "$f.br" "$STAGE/$(basename "$f")"
done

cat > "$STAGE/_headers" <<'EOF'
/*
  X-Content-Type-Options: nosniff
  Referrer-Policy: strict-origin-when-cross-origin
  Strict-Transport-Security: max-age=31536000; includeSubDomains

/
  Cache-Control: public, max-age=60, stale-while-revalidate=600

/index.html
  Cache-Control: public, max-age=60, stale-while-revalidate=600

/robots.txt
  Cache-Control: public, max-age=60, stale-while-revalidate=600

/sitemap.xml
  Cache-Control: public, max-age=60, stale-while-revalidate=600

/main-*.js
  Cache-Control: public, max-age=31536000, immutable

/pepsi-core.*.bin
  Content-Type: application/octet-stream
  Content-Encoding: br
  Cache-Control: public, max-age=31536000, immutable

/pepsi-audio.*.bin
  Content-Type: application/octet-stream
  Cache-Control: public, max-age=31536000, immutable

/pepsi_wasm.*.wasm
  Content-Type: application/wasm
  Content-Encoding: br
  Cache-Control: public, max-age=31536000, immutable

/assets/menu/palette-sheet.*.png
  Cache-Control: public, max-age=31536000, immutable
EOF

WRANGLER_HIDE_BANNER=true bunx wrangler pages deploy "$STAGE" \
  --project-name=pepsiman \
  --branch=main \
  --commit-dirty=true
