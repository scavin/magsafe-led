#!/usr/bin/env bash
set -euo pipefail

# Load token from ~/.config/magsafe-led/api-token or MAGSAFE_API_TOKEN env var
TOKEN="${MAGSAFE_API_TOKEN:-$(cat "${HOME}/.config/magsafe-led/api-token")}"
BASE_URL="${MAGSAFE_API_URL:-http://127.0.0.1:8765}"

echo "=== 1. Query status ==="
curl -sS "${BASE_URL}/v1/status" \
  -H "Authorization: Bearer ${TOKEN}"
echo ""

echo "=== 2. Query capabilities ==="
curl -sS "${BASE_URL}/v1/capabilities" \
  -H "Authorization: Bearer ${TOKEN}"
echo ""

echo "=== 3. Green for 3s ==="
curl -sS -X POST "${BASE_URL}/v1/led" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"mode":"green","duration_ms":3000}'
echo ""

echo "=== 4. Green/Amber alternate blink (5s, high priority, coalesced) ==="
curl -sS -X POST "${BASE_URL}/v1/blink" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"colors":["green","amber"],"interval_ms":500,"duration_ms":5000,"priority":"high","policy":"coalesce","dedupe_key":"demo-alert"}'
echo ""

echo "=== 5. Custom pattern ==="
curl -sS -X POST "${BASE_URL}/v1/pattern" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"steps":[{"color":"green","duration_ms":500},{"color":"amber","duration_ms":500},{"color":"off","duration_ms":250}],"repeat":2}'
echo ""

echo "=== 6. Query queue ==="
curl -sS "${BASE_URL}/v1/queue" \
  -H "Authorization: Bearer ${TOKEN}"
echo ""

echo "=== 7. Reset back to macOS system control ==="
curl -sS -X POST "${BASE_URL}/v1/reset" \
  -H "Authorization: Bearer ${TOKEN}"
echo ""
