#!/usr/bin/env bash
# Deploy one immutable API release to this Docker host.
#
#   bash scripts/deploy.sh --initialize ghcr.io/<owner>/<repo>/<name>@sha256:<64 hex>
#       one-time: record the currently running, already verified release as P
#   bash scripts/deploy.sh ghcr.io/<owner>/<repo>/<name>@sha256:<64 hex>
#       pull D (never build), replace only delivery-api, verify identity,
#       behavior and host publication; on failure recover to the recorded P.
#
# State (deploy/state/, ignored by Git): current-image, previous-image,
# history.log, and pending-operation while an operation runs. A leftover
# pending-operation means an interrupted or unrecovered operation: review it,
# never retry blindly. The PostgreSQL data and secret volumes are never touched.
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
PROJECT="${COMPOSE_PROJECT:-docker-delivery}"
STATE=deploy/state
DIGEST_RE='^ghcr\.io/[a-z0-9][a-z0-9._/-]*@sha256:[a-f0-9]{64}$'

die() { echo "ERROR: $*" >&2; exit 1; }
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$STATE/history.log"; }
write_state() { printf '%s\n' "$2" > "$STATE/.$1.tmp" && mv -f "$STATE/.$1.tmp" "$STATE/$1"; }
active_image() { docker inspect --format '{{.Config.Image}}' "$(docker compose -p "$PROJECT" ps -q delivery-api)" 2>/dev/null; }
revision_of() { docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$1"; }

initialize=false
if [ "${1:-}" = "--initialize" ]; then initialize=true; shift; fi
[ "$#" -eq 1 ] || die "usage: deploy.sh [--initialize] ghcr.io/...@sha256:<digest>"
image="$1"
[[ "$image" =~ $DIGEST_RE ]] || die "refusing '$image': only an immutable ghcr.io/...@sha256:<64 hex> coordinate is accepted"

mkdir -p "$STATE"
[ ! -e "$STATE/pending-operation" ] || die "a previous operation did not finish: review $STATE/pending-operation first"

# Activate one image on delivery-api only, then verify identity and behavior.
activate_and_verify() {
  local ref="$1" rev
  docker pull --quiet "$ref" >/dev/null || return 1
  rev="$(revision_of "$ref")"
  [[ "$rev" =~ ^[a-f0-9]{40}$ ]] || { echo "image has no full 40-character OCI revision" >&2; return 1; }
  DELIVERY_API_IMAGE="$ref" docker compose -p "$PROJECT" up --detach --no-build --no-deps \
    --force-recreate --wait --wait-timeout 120 delivery-api || return 1
  [ "$(active_image)" = "$ref" ] || { echo "active image is not $ref" >&2; return 1; }
  EXPECTED_GIT_SHA="$rev" bash scripts/smoke.sh || return 1
  bash scripts/verify_runtime_contract.sh >/dev/null || { echo "runtime contract violated" >&2; return 1; }
  echo "verified: $ref (revision $rev)"
}

if $initialize; then
  [ ! -e "$STATE/current-image" ] || die "state already initialized (current-image exists)"
  [ "$(active_image)" = "$image" ] || die "--initialize records the running release only; running: $(active_image)"
  rev="$(revision_of "$image")"
  [[ "$rev" =~ ^[a-f0-9]{40}$ ]] || die "image has no full 40-character OCI revision"
  EXPECTED_GIT_SHA="$rev" bash scripts/smoke.sh
  write_state current-image "$image"
  log "initialize current=$image revision=$rev"
  exit 0
fi

[ -s "$STATE/current-image" ] || die "no recorded current release: run --initialize with the verified running digest first"
previous="$(cat "$STATE/current-image")"
[ "$image" != "$previous" ] || die "$image is already the current release"
[ "$(active_image)" = "$previous" ] || die "running image $(active_image) differs from recorded current $previous"

printf 'operation=deploy\ncandidate=%s\nprevious=%s\nstarted_at_utc=%s\n' \
  "$image" "$previous" "$(date -u +%FT%TZ)" > "$STATE/pending-operation"
log "deploy start candidate=$image previous=$previous"

if activate_and_verify "$image"; then
  write_state previous-image "$previous"
  write_state current-image "$image"
  rm -f "$STATE/pending-operation"
  log "deploy success current=$image previous=$previous"
  exit 0
fi

log "deploy FAILED for $image: recovering to $previous"
if activate_and_verify "$previous"; then
  rm -f "$STATE/pending-operation"
  log "recovered: current remains $previous; candidate $image rejected"
else
  printf 'status=recovery-failed\n' >> "$STATE/pending-operation"
  log "RECOVERY FAILED: manual review required, see $STATE/pending-operation"
fi
exit 1
