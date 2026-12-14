#!/usr/bin/env bash
# Use case integration test: AI trading audit journal on real containers.
#
# Runs on a disposable stack labelled course.lab=usecase-journal, separate from
# the docker-delivery project, and never touches its containers or volumes:
#   1. build the API image from the working tree (local tag, never pushed);
#   2. start PostgreSQL + API, send 5 synthetic decisions through the API;
#   3. verify the chain (expect OK), take a checksummed pg_dump;
#   4. rewrite one row directly in PostgreSQL, verify again (expect BROKEN at 3);
#   5. restore the dump into a fresh database, verify the copy (expect OK);
#   6. remove every object carrying the label.
# Exit 0 only if every check passes.
set -Eeuo pipefail

cd "$(dirname "$0")/.."
. ./versions.env

LABEL=course.lab=usecase-journal
NET=journal-test-net
IMAGE=delivery-api:journal-test
API_PORT=18080
COPY_PORT=18081
WORK=$(mktemp -d)
FAILED=0

ts() { date -u +%FT%TZ; }
pass() { echo "$(ts) PASS $*"; }
fail() { echo "$(ts) FAIL $*"; FAILED=1; }

cleanup() {
  ids=$(docker ps -aq --filter "label=$LABEL")
  [ -n "$ids" ] && docker rm -f -v $ids >/dev/null
  for n in $(docker network ls -q --filter "label=$LABEL"); do docker network rm "$n" >/dev/null; done
  docker image rm "$IMAGE" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

if [ -n "$(docker ps -aq --filter "label=$LABEL")" ]; then
  echo "objects labelled $LABEL already exist: inspect and remove them first"; exit 1
fi

echo "$(ts) docker $(docker version --format '{{.Server.Version}}') git $(git rev-parse --short HEAD)"
docker build --quiet --platform "$COURSE_IMAGE_PLATFORM" --label "$LABEL" \
  --build-arg "PYTHON_IMAGE=$PYTHON_IMAGE" --build-arg APP_VERSION=0.4.0-test \
  --build-arg "GIT_SHA=$(git rev-parse HEAD)" -t "$IMAGE" . >/dev/null
pass "image built from the working tree"

# Disposable secret: random, readable by postgres and uid 10001, deleted on exit.
python3 -c 'import secrets; print(secrets.token_urlsafe(24), end="")' > "$WORK/pw"
chmod 0644 "$WORK/pw"
docker network create --label "$LABEL" "$NET" >/dev/null

start_db() {  # name
  docker run -d --platform "$COURSE_IMAGE_PLATFORM" --name "$1" --label "$LABEL" --network "$NET" \
    -e POSTGRES_DB=delivery -e POSTGRES_USER=delivery -e POSTGRES_PASSWORD_FILE=/run/secrets/pw \
    -v "$WORK/pw:/run/secrets/pw:ro" "$POSTGRES_IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    docker exec "$1" pg_isready -h 127.0.0.1 -U delivery -d delivery >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

start_api() {  # name db-host port
  docker run -d --platform "$COURSE_IMAGE_PLATFORM" --name "$1" --label "$LABEL" --network "$NET" -p "127.0.0.1:$3:8000" \
    --read-only --tmpfs /tmp:rw,noexec,nosuid,nodev --cap-drop ALL \
    --security-opt no-new-privileges:true \
    -e DATABASE_HOST="$2" -e DATABASE_PORT=5432 -e POSTGRES_DB=delivery -e POSTGRES_USER=delivery \
    -e POSTGRES_PASSWORD_FILE=/run/secrets/pw -v "$WORK/pw:/run/secrets/pw:ro" "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    curl -fsS "http://127.0.0.1:$3/readyz" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

verify() {  # port -> prints "HTTP body"
  curl -sS -o "$WORK/verify.json" -w '%{http_code}' "http://127.0.0.1:$1/api/decisions/verify"
}

start_db journal-test-db && pass "PostgreSQL ready (no host port)" || { fail "PostgreSQL not ready"; exit 1; }
start_api journal-test-api journal-test-db "$API_PORT" && pass "API ready on 127.0.0.1:$API_PORT" \
  || { fail "API not ready"; docker logs journal-test-api | tail -20; exit 1; }

if python3 scripts/simulate_agent.py --url "http://127.0.0.1:$API_PORT" --count 5 --seed 42; then
  pass "5 synthetic decisions recorded and chain verified"
else
  fail "simulator or first verify"
fi

code=$(verify "$API_PORT")
[ "$code" = 200 ] && grep -q '"entries_checked":5' "$WORK/verify.json" \
  && pass "verify -> 200 $(cat "$WORK/verify.json")" || fail "verify before tampering -> $code $(cat "$WORK/verify.json")"

docker exec journal-test-db pg_dump -U delivery -d delivery --format=custom > "$WORK/journal.dump"
dump_sum=$(shasum -a 256 "$WORK/journal.dump" | cut -d' ' -f1)
pass "backup taken: $(wc -c < "$WORK/journal.dump" | tr -d ' ') bytes, sha256 $dump_sum"

docker exec journal-test-db psql -q -U delivery -d delivery -c \
  "UPDATE decisions SET reason = 'rewritten after the fact' WHERE id = 3" >/dev/null
code=$(verify "$API_PORT")
[ "$code" = 409 ] && grep -q '"broken_at":3' "$WORK/verify.json" \
  && pass "tampered row 3 detected -> 409 $(cat "$WORK/verify.json")" \
  || fail "tampering not detected -> $code $(cat "$WORK/verify.json")"

start_db journal-test-restore && pass "fresh restore database ready" || { fail "restore DB"; exit 1; }
echo "$dump_sum  $WORK/journal.dump" | shasum -a 256 --check --status \
  && pass "backup checksum verified before restore" || fail "backup checksum mismatch"
docker exec -i journal-test-restore pg_restore -U delivery -d delivery --no-owner --exit-on-error \
  < "$WORK/journal.dump"
start_api journal-test-api-copy journal-test-restore "$COPY_PORT" || { fail "API on restored copy"; exit 1; }
code=$(verify "$COPY_PORT")
[ "$code" = 200 ] && grep -q '"entries_checked":5' "$WORK/verify.json" \
  && pass "restored copy verifies -> 200 $(cat "$WORK/verify.json")" \
  || fail "restored copy -> $code $(cat "$WORK/verify.json")"

if [ "$FAILED" -eq 0 ]; then echo "$(ts) RESULT PASS"; else echo "$(ts) RESULT FAIL"; fi
exit "$FAILED"
