#!/usr/bin/env bash
# TD03: run PostgreSQL and the delivery API on the private td03-private bridge.
# Repeatable: replaces only the TD03-labelled postgres and delivery-api
# containers; never touches the named data and secret volumes.
# Prerequisites (TD03 step 1): network td03-private, volumes
# docker-delivery_pgdata and docker-delivery_postgres-secret, all labelled
# course.lab=TD03. No service is published to a host port.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
. scripts/course-env.sh >/dev/null
. ./release.env

: "${POSTGRES_IMAGE:?POSTGRES_IMAGE is not set}"
: "${DELIVERY_API_IMAGE:?DELIVERY_API_IMAGE is not set (release.env)}"
case "$DELIVERY_API_IMAGE" in
  *@sha256:*) ;;
  *) echo "DELIVERY_API_IMAGE must be an @sha256 digest reference" >&2; exit 1 ;;
esac

LAB=TD03
NETWORK=td03-private
PGDATA_VOLUME=docker-delivery_pgdata
SECRET_VOLUME=docker-delivery_postgres-secret
SECRET_FILE=/run/secrets/postgres_password.txt
DB_NAME=delivery
DB_USER=delivery
LABELS=(--label "course.lab=$LAB" --label "course.environment=${COURSE_ENVIRONMENT_LABEL}")
PLATFORM=(--platform "${COURSE_IMAGE_PLATFORM}")

label_of() { docker "$1" inspect --format '{{ index .Labels "course.lab" }}' "$2" 2>/dev/null; }
container_label_of() { docker container inspect --format '{{ index .Config.Labels "course.lab" }}' "$1" 2>/dev/null; }

# Required resources must exist and be ours.
for kind_name in "network $NETWORK" "volume $PGDATA_VOLUME" "volume $SECRET_VOLUME"; do
  set -- $kind_name
  found=$(label_of "$1" "$2") || { echo "Missing $1 $2: run TD03 step 1 first." >&2; exit 1; }
  [ "$found" = "$LAB" ] || { echo "$1 $2 is not labelled course.lab=$LAB (found: $found). Stop." >&2; exit 1; }
done

# Replace only our own containers, by exact name, after checking the label.
for name in delivery-api postgres; do
  if docker container inspect "$name" >/dev/null 2>&1; then
    found=$(container_label_of "$name")
    if [ "$found" != "$LAB" ]; then
      echo "Container $name exists but is not labelled course.lab=$LAB (found: $found). Inspect it." >&2
      exit 1
    fi
    docker stop --time 30 "$name" >/dev/null
    docker rm "$name" >/dev/null
  fi
done

# PostgreSQL: persistent data volume, supplied schema (read-only), password
# file (read-only), private network only, explicit limits.
docker run --detach --name postgres "${PLATFORM[@]}" "${LABELS[@]}" \
  --network "$NETWORK" \
  --restart no --stop-timeout 30 \
  --memory 512m --memory-swap 512m --cpus 1.0 --pids-limit 200 \
  --env POSTGRES_DB="$DB_NAME" \
  --env POSTGRES_USER="$DB_USER" \
  --env POSTGRES_PASSWORD_FILE="$SECRET_FILE" \
  --volume "$PGDATA_VOLUME:/var/lib/postgresql/data" \
  --volume "$PWD/db/init/001-schema.sql:/docker-entrypoint-initdb.d/001-schema.sql:ro" \
  --volume "$SECRET_VOLUME:/run/secrets:ro" \
  --health-cmd "pg_isready -h 127.0.0.1 -U $DB_USER -d $DB_NAME" \
  --health-interval 10s --health-timeout 5s --health-retries 5 --health-start-period 30s \
  "$POSTGRES_IMAGE" >/dev/null

# Wait for the real server: TCP on 127.0.0.1 is only opened after the
# first-start initialisation (the init server listens on the socket only).
for _ in $(seq 1 60); do
  if docker exec postgres pg_isready -q -h 127.0.0.1 -U "$DB_USER" -d "$DB_NAME"; then break; fi
  sleep 1
done
docker exec postgres pg_isready -h 127.0.0.1 -U "$DB_USER" -d "$DB_NAME"

# API: TD2 digest, reaches postgres:5432 by Docker DNS, reads the same
# password file read-only, no published port.
docker run --detach --name delivery-api "${PLATFORM[@]}" "${LABELS[@]}" \
  --network "$NETWORK" \
  --restart no --stop-timeout 30 \
  --memory 256m --memory-swap 256m --cpus 0.5 --pids-limit 100 \
  --env APP_ENVIRONMENT="${COURSE_ENVIRONMENT_LABEL}" \
  --env DATABASE_HOST=postgres \
  --env DATABASE_PORT="${COURSE_DATABASE_PRIVATE_PORT}" \
  --env POSTGRES_DB="$DB_NAME" \
  --env POSTGRES_USER="$DB_USER" \
  --env POSTGRES_PASSWORD_FILE="$SECRET_FILE" \
  --volume "$SECRET_VOLUME:/run/secrets:ro" \
  "$DELIVERY_API_IMAGE" >/dev/null

for _ in $(seq 1 60); do
  [ "$(docker inspect --format '{{.State.Health.Status}}' delivery-api)" = healthy ] && break
  sleep 1
done
docker ps --filter "label=course.lab=$LAB" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
