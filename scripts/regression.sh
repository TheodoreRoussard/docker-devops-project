#!/usr/bin/env bash
# Regression check for the running docker-delivery stack: application,
# isolation, persistence and release identity. Read-only: it writes no data.
# Exit 0 only if every check passes; exit 1 otherwise.
#
# Persistence marker: the API item created in TD03 step 3 and kept across the
# container replacement. Taken from TD3_ITEM_ID/TD3_ITEM_NAME if set,
# otherwise from evidence/TD03/step3/persistence.txt.
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
PROJECT="${COMPOSE_PROJECT:-docker-delivery}"
BASE_URL="${BASE_URL:-http://127.0.0.1:${COURSE_HTTP_PORT:-8080}}"
[ -f release.env ] || { echo "FAIL: release.env missing" >&2; exit 1; }
. ./release.env
: "${DELIVERY_API_IMAGE:?DELIVERY_API_IMAGE missing from release.env}"

failures=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

json_field() { python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1], ""))' "$1"; }
get() { curl --fail --silent --show-error --max-time 5 "${BASE_URL}$1"; }
cid() { docker compose -p "$PROJECT" ps -q "$1"; }

# --- Application (through the proxy) ---------------------------------------
check "healthz status ok"   test "$(get /healthz | json_field status)" = ok
check "readyz status ready" test "$(get /readyz  | json_field status)" = ready

# --- Release identity --------------------------------------------------------
api="$(cid delivery-api)"
check "API container exists" test -n "$api"
running_ref="$(docker inspect --format '{{.Config.Image}}' "$api")"
check "API runs the release.env digest" test "$running_ref" = "$DELIVERY_API_IMAGE"
revision="$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$DELIVERY_API_IMAGE")"
check "/version git_sha equals image revision" test "$(get /version | json_field git_sha)" = "$revision"

# --- Isolation ---------------------------------------------------------------
proxy_bind="$(docker inspect --format '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}}:{{.HostPort}} {{end}}{{end}}' "$(cid proxy)")"
check "proxy published on loopback only" test "$proxy_bind" = "127.0.0.1:${COURSE_HTTP_PORT:-8080} "
for svc in delivery-api postgres; do
  bindings="$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$(cid "$svc")")"
  check "$svc has no host port binding" test "$bindings" = "{}" -o "$bindings" = "null"
done
check "data network is internal" \
  test "$(docker network inspect --format '{{.Internal}}' "${PROJECT}_data")" = true
pg_networks="$(docker inspect --format '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' "$(cid postgres)")"
check "postgres only on the data network" test "$pg_networks" = "${PROJECT}_data "

# --- Persistence (TD3 marker) -----------------------------------------------
td3_evidence=evidence/TD03/step3/persistence.txt
if [ -z "${TD3_ITEM_ID:-}" ] && [ -f "$td3_evidence" ]; then
  TD3_ITEM_ID="$(sed -n 's/^returned item ID: //p' "$td3_evidence" | head -1)"
  TD3_ITEM_NAME="$(sed -n 's/^API item: //p' "$td3_evidence" | head -1 | json_field name)"
fi
if [ -n "${TD3_ITEM_ID:-}" ] && [ -n "${TD3_ITEM_NAME:-}" ]; then
  check "TD3 item ${TD3_ITEM_ID} still served by the API" \
    test "$(get "/api/items/${TD3_ITEM_ID}" | json_field name)" = "$TD3_ITEM_NAME"
else
  fail "TD3 persistence marker unknown (set TD3_ITEM_ID and TD3_ITEM_NAME)"
fi

if [ "$failures" -gt 0 ]; then
  echo "REGRESSION FAILED: $failures check(s)" >&2
  exit 1
fi
echo "PASS: application, isolation, persistence and release identity"
