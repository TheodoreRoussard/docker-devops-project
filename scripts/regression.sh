#!/usr/bin/env bash
# Regression check for the running docker-delivery stack: application,
# isolation, release identity, critical CRUD and persistence.
# Exit 0 only if every check passes; exit 1 otherwise.
#
# Image under test: DELIVERY_API_IMAGE if set, else deploy/state/current-image,
# else release.env. The running API must already be that image before the
# API container is recreated, so a stale value can never silently swap images.
# EXPECTED_GIT_SHA (optional): /version.git_sha must equal it.
# Writes one synthetic item and recreates only the API container (data and
# secret volumes are untouched).
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
PROJECT="${COMPOSE_PROJECT:-docker-delivery}"
BASE_URL="${BASE_URL:-http://127.0.0.1:${COURSE_HTTP_PORT:-8080}}"

if [ -z "${DELIVERY_API_IMAGE:-}" ]; then
  if [ -s deploy/state/current-image ]; then
    DELIVERY_API_IMAGE="$(cat deploy/state/current-image)"
  elif [ -f release.env ]; then
    DELIVERY_API_IMAGE="$(sed -n 's/^DELIVERY_API_IMAGE=//p' release.env)"
  fi
fi
: "${DELIVERY_API_IMAGE:?no image under test (DELIVERY_API_IMAGE, deploy state or release.env)}"
export DELIVERY_API_IMAGE

failures=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }
finish() {
  if [ "$failures" -gt 0 ]; then echo "REGRESSION FAILED: $failures check(s)" >&2; exit 1; fi
  echo "PASS: application, isolation, release identity, CRUD and persistence"
}

json_field() { python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1], ""))' "$1"; }
get() { curl --fail --silent --show-error --max-time 5 "${BASE_URL}$1"; }
cid() { docker compose -p "$PROJECT" ps -q "$1"; }

# --- Application (through the proxy) ---------------------------------------
check "healthz status ok"   test "$(get /healthz | json_field status)" = ok
check "readyz status ready" test "$(get /readyz  | json_field status)" = ready

# --- Release identity --------------------------------------------------------
api="$(cid delivery-api)"
running_ref="$(docker inspect --format '{{.Config.Image}}' "$api" 2>/dev/null || true)"
if [ "$running_ref" = "$DELIVERY_API_IMAGE" ]; then
  pass "API runs the image under test"
else
  fail "API runs the image under test (expected $DELIVERY_API_IMAGE, observed ${running_ref:-none})"
  finish   # never recreate the API from a mismatched coordinate
fi
revision="$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$DELIVERY_API_IMAGE")"
observed_sha="$(get /version | json_field git_sha)"
check "/version git_sha equals the image revision" test "$observed_sha" = "$revision"
if [ -n "${EXPECTED_GIT_SHA:-}" ]; then
  if [ "$observed_sha" = "$EXPECTED_GIT_SHA" ]; then
    pass "/version git_sha equals EXPECTED_GIT_SHA"
  else
    fail "/version git_sha equals EXPECTED_GIT_SHA (expected $EXPECTED_GIT_SHA, observed $observed_sha)"
  fi
fi

# --- Isolation ---------------------------------------------------------------
proxy_bind="$(docker inspect --format '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}}:{{.HostPort}} {{end}}{{end}}' "$(cid proxy)")"
check "proxy published on loopback only" test "$proxy_bind" = "127.0.0.1:${COURSE_HTTP_PORT:-8080} "
for svc in delivery-api postgres; do
  bindings="$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$(cid "$svc")")"
  check "$svc has no host port binding" test "$bindings" = "{}" -o "$bindings" = "null"
done
check "data network is internal" \
  test "$(docker network inspect --format '{{.Internal}}' "${PROJECT}_data")" = true

# --- Persistence of the TD3 marker -------------------------------------------
td3_evidence=evidence/TD03/step3/persistence.txt
if [ -z "${TD3_ITEM_ID:-}" ] && [ -f "$td3_evidence" ]; then
  TD3_ITEM_ID="$(sed -n 's/^returned item ID: //p' "$td3_evidence" | head -1)"
  TD3_ITEM_NAME="$(sed -n 's/^API item: //p' "$td3_evidence" | head -1 | json_field name)"
fi
if [ -n "${TD3_ITEM_ID:-}" ] && [ -n "${TD3_ITEM_NAME:-}" ]; then
  check "TD3 item ${TD3_ITEM_ID} still served" \
    test "$(get "/api/items/${TD3_ITEM_ID}" | json_field name)" = "$TD3_ITEM_NAME"
else
  fail "TD3 persistence marker unknown (set TD3_ITEM_ID and TD3_ITEM_NAME)"
fi

# --- Critical CRUD across an API container replacement -----------------------
marker="regression-$(date -u +%Y%m%dT%H%M%SZ)-$$"
created="$(curl --fail --silent --show-error --max-time 5 -X POST -H 'Content-Type: application/json' \
  -d "{\"name\":\"$marker\"}" "${BASE_URL}/api/items" || true)"
item_id="$(printf '%s' "$created" | json_field id 2>/dev/null || true)"
check "POST /api/items creates an item" test -n "$item_id"
if [ -n "$item_id" ]; then
  check "GET /api/items/$item_id returns it" test "$(get "/api/items/$item_id" | json_field name)" = "$marker"
  before_id="$(cid delivery-api)"
  docker compose -p "$PROJECT" up --detach --no-build --no-deps --force-recreate \
    --wait --wait-timeout 120 delivery-api >/dev/null 2>&1 || true
  after_id="$(cid delivery-api)"
  check "API container replaced (new ID)" test -n "$after_id" -a "$after_id" != "$before_id"
  check "replaced API still runs the image under test" \
    test "$(docker inspect --format '{{.Config.Image}}' "$after_id" 2>/dev/null)" = "$DELIVERY_API_IMAGE"
  ok=false
  for _ in $(seq 1 15); do
    if [ "$(get "/api/items/$item_id" 2>/dev/null | json_field name 2>/dev/null)" = "$marker" ]; then ok=true; break; fi
    sleep 1
  done
  check "item $item_id survives the API replacement" $ok
fi

finish
