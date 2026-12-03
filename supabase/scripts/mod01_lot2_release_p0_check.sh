#!/usr/bin/env bash
# MOD-01 LOT 2 — P0 isolation + cohérence Kong/PostgREST/DB (sans afficher de secrets).
set -euo pipefail
PROD_REF='ainzxommczlyjhymuwgu'
ANON='eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9.CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0'
fail=0

check_url() {
  local label="$1" url="$2"
  if echo "$url" | rg -q "$PROD_REF"; then
    echo "P0 FAIL: $label pointe PROD"
    fail=1
  else
    echo "P0 OK: $label sans ref PROD"
  fi
}

for f in \
  "/Users/tommy/APP TESKA/YOUMBIA/Youmbia-web/.env.mod01-qa" \
  "/Users/tommy/APP TESKA/YOUMBIA/Youmbia-web/.env.local" \
  "/Users/tommy/APP TESKA/YOUMBIA/Youmbia-web/.env.local.mod01"; do
  if [[ -f "$f" ]]; then
    u=$(grep -E '^NEXT_PUBLIC_SUPABASE_URL=' "$f" | head -1 | cut -d= -f2- || true)
    [[ -n "$u" ]] && check_url "$(basename "$f")" "$u"
  fi
done
legacy="/Users/tommy/APP TESKA/YOUMBIA/Youmbia-web/.env"
if [[ -f "$legacy" ]]; then
  u=$(grep -E '^NEXT_PUBLIC_SUPABASE_URL=' "$legacy" | head -1 | cut -d= -f2- || true)
  if [[ -n "$u" ]] && echo "$u" | rg -q "$PROD_REF"; then
    echo "P0 WARN: .env legacy PROD — session Next.js doit utiliser .env.local QA"
  fi
fi

rpc_code=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
  "http://127.0.0.1:56001/rest/v1/rpc/is_listing_moderator" \
  -H "apikey: $ANON" -H "Authorization: Bearer $ANON" \
  -H "Content-Type: application/json" -d '{}' || echo "000")
if [[ "$rpc_code" == "404" ]]; then
  echo "P0 WARN: Kong 56001 — RPC MOD-01 absente (base Kong ≠ 55432 métier)"
  fail=1
elif [[ "$rpc_code" == "401" || "$rpc_code" == "200" ]]; then
  echo "P0 OK: Kong 56001 expose is_listing_moderator (HTTP $rpc_code)"
else
  echo "P0 WARN: Kong 56001 réponse inattendue HTTP $rpc_code"
fi

bridge_code=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
  "http://127.0.0.1:56099/rest/v1/rpc/is_listing_moderator" \
  -H "apikey: $ANON" -H "Authorization: Bearer $ANON" \
  -H "Content-Type: application/json" -d '{}' || echo "000")
if [[ "$bridge_code" == "404" ]]; then
  echo "P0 WARN: Bridge 56099 — recharger schéma PostgREST"
else
  echo "P0 OK: Bridge 56099 HTTP $bridge_code"
fi

docker exec youmbia-v5-02a-qa-20261101 psql -U postgres -d postgres -tA -c \
  "SELECT CASE WHEN to_regprocedure('public.is_listing_moderator()') IS NOT NULL THEN 't' ELSE 'f' END" | rg -q '^t$' \
  && echo "P0 OK: PostgreSQL 55432 contient is_listing_moderator" \
  || { echo "P0 FAIL: 55432 sans MOD-01"; fail=1; }

exit "$fail"