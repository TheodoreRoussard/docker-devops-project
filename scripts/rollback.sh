#!/usr/bin/env bash
# Roll the API back to the recorded previous release P.
#
#   bash scripts/rollback.sh
#
# Requires deploy/state/current-image (D) and previous-image (P), both
# immutable ghcr.io digests. Pulls and activates P on delivery-api only,
# verifies its OCI revision against /version, runs smoke and regression with
# P, and only then exchanges the state (current=P, previous=D). A restart of D
# is not a rollback. PostgreSQL data is not restored: an image rollback does
# not undo data or schema changes.
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
PROJECT="${COMPOSE_PROJECT:-docker-delivery}"
STATE=deploy/state
DIGEST_RE='^ghcr\.io/[a-z0-9][a-z0-9._/-]*@sha256:[a-f0-9]{64}$'

die() { echo "ERROR: $*" >&2; exit 1; }
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$STATE/history.log"; }
write_state() { printf '%s\n' "$2" > "$STATE/.$1.tmp" && mv -f "$STATE/.$1.tmp" "$STATE/$1"; }
active_image() { docker inspect --format '{{.Config.Image}}' "$(docker compose -p "$PROJECT" ps -q delivery-api)" 2>/dev/null; }

[ ! -e "$STATE/pending-operation" ] || die "a previous operation did not finish: review $STATE/pending-operation first"
[ -s "$STATE/current-image" ] && [ -s "$STATE/previous-image" ] || die "current-image and previous-image must both be recorded"
current="$(cat "$STATE/current-image")"
target="$(cat "$STATE/previous-image")"
for ref in "$current" "$target"; do
  [[ "$ref" =~ $DIGEST_RE ]] || die "recorded state '$ref' is not an immutable ghcr.io digest"
done
[ "$current" != "$target" ] || die "previous and current are the same image: nothing to roll back to"

printf 'operation=rollback\nfrom=%s\nto=%s\nstarted_at_utc=%s\n' \
  "$current" "$target" "$(date -u +%FT%TZ)" > "$STATE/pending-operation"
log "rollback start from=$current to=$target"

docker pull --quiet "$target" >/dev/null
revision="$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$target")"
[[ "$revision" =~ ^[a-f0-9]{40}$ ]] || die "rollback target has no full OCI revision (pending-operation kept)"

DELIVERY_API_IMAGE="$target" docker compose -p "$PROJECT" up --detach --no-build --no-deps \
  --force-recreate --wait --wait-timeout 120 delivery-api
[ "$(active_image)" = "$target" ] || die "active image is not the rollback target (pending-operation kept)"
EXPECTED_GIT_SHA="$revision" bash scripts/smoke.sh
DELIVERY_API_IMAGE="$target" EXPECTED_GIT_SHA="$revision" bash scripts/regression.sh
[ "$(active_image)" = "$target" ] || die "regression left another image active (pending-operation kept)"

# Recovery verified: exchange the state.
write_state previous-image "$current"
write_state current-image "$target"
rm -f "$STATE/pending-operation"
log "rollback success current=$target previous=$current revision=$revision"
