#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
. scripts/course-env.sh

: "${NGINX_IMAGE:?NGINX_IMAGE is not set}"
NAME=td01-web

if docker container inspect "$NAME" >/dev/null 2>&1; then
  LAB=$(docker container inspect --format '{{ index .Config.Labels "course.lab" }}' "$NAME")
  if [ "$LAB" != "TD01" ]; then
    echo "Container $NAME exists but is not labelled course.lab=TD01 (found: $LAB). Inspect it before removing." >&2
    exit 1
  fi
  docker rm -f "$NAME"
fi

docker run -d \
  --name "$NAME" \
  --label course.lab=TD01 \
  --label course.environment=course-lab \
  --restart no \
  -p 127.0.0.1:8080:8080 \
  "$NGINX_IMAGE"