#!/usr/bin/env bash
# Runtime contract of the docker-delivery stack, checked on the live
# containers (docker inspect / docker exec), not on the YAML:
#  - private API and database, proxy published on host loopback only
#  - password delivered as a read-only file, never as an environment value
#  - bounded memory, CPU and process count for every service
#  - hardening: non-root processes, read-only roots for API/proxy, seccomp, all
#    capabilities dropped, no-new-privileges, no Docker socket mount
# Exit 0 only if every check passes; exit 1 on any violation.
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
PROJECT="${COMPOSE_PROJECT:-docker-delivery}"
HTTP_PORT="${COURSE_HTTP_PORT:-8080}"
SECRET_PATH=/run/secrets/postgres_password.txt

failures=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }
cid() { docker compose -p "$PROJECT" ps -q "$1"; }
inspect() { docker inspect --format "$2" "$1"; }

api="$(cid delivery-api)"; proxy="$(cid proxy)"; db="$(cid postgres)"
for pair in "delivery-api:$api" "proxy:$proxy" "postgres:$db"; do
  [ -n "${pair#*:}" ] || { echo "FAIL  service ${pair%%:*} is not running" >&2; exit 1; }
done

# --- Exposure ----------------------------------------------------------------
check "proxy bound to 127.0.0.1:${HTTP_PORT} only" \
  test "$(inspect "$proxy" '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}}:{{.HostPort}} {{end}}{{end}}')" = "127.0.0.1:${HTTP_PORT} "
for svc in delivery-api postgres; do
  b="$(inspect "$(cid "$svc")" '{{json .HostConfig.PortBindings}}')"
  check "$svc has no host port" test "$b" = "{}" -o "$b" = "null"
done
check "postgres reachable only on the internal data network" \
  test "$(inspect "$db" '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}')" = "${PROJECT}_data "
check "data network is internal" \
  test "$(docker network inspect --format '{{.Internal}}' "${PROJECT}_data")" = true

# --- File secret -------------------------------------------------------------
for svc in delivery-api postgres; do
  c="$(cid "$svc")"
  env_names="$(inspect "$c" '{{range .Config.Env}}{{println .}}{{end}}' | cut -d= -f1)"
  check "$svc uses POSTGRES_PASSWORD_FILE" grep -qx POSTGRES_PASSWORD_FILE <<<"$env_names"
  check "$svc has no POSTGRES_PASSWORD value in its environment" bash -c '! grep -qx POSTGRES_PASSWORD <<<"$1"' _ "$env_names"
  check "$svc mounts the secret read-only" \
    test "$(inspect "$c" '{{range .Mounts}}{{if eq .Destination "/run/secrets"}}{{.RW}}{{end}}{{end}}')" = false
done
check "proxy has no secret mount" \
  test -z "$(inspect "$proxy" '{{range .Mounts}}{{if eq .Destination "/run/secrets"}}x{{end}}{{end}}')"
check "API process can read the password file" docker exec "$api" test -r "$SECRET_PATH"

# --- Bounded resources -------------------------------------------------------
for svc in delivery-api proxy postgres; do
  c="$(cid "$svc")"
  check "$svc memory limit set" test "$(inspect "$c" '{{.HostConfig.Memory}}')" -gt 0
  check "$svc CPU limit set" test "$(inspect "$c" '{{.HostConfig.NanoCpus}}')" -gt 0
  check "$svc pids limit set" test "$(inspect "$c" '{{if .HostConfig.PidsLimit}}{{.HostConfig.PidsLimit}}{{else}}0{{end}}')" -gt 0
done

# --- Hardening ---------------------------------------------------------------
for svc in delivery-api proxy postgres; do
  c="$(cid "$svc")"
  check "$svc drops ALL capabilities" grep -q '"ALL"' <<<"$(inspect "$c" '{{json .HostConfig.CapDrop}}')"
  check "$svc sets no-new-privileges" grep -q 'no-new-privileges' <<<"$(inspect "$c" '{{json .HostConfig.SecurityOpt}}')"
  check "$svc is not privileged" test "$(inspect "$c" '{{.HostConfig.Privileged}}')" = false
  check "$svc does not mount the Docker socket" \
    bash -c '! grep -q docker.sock <<<"$1"' _ "$(inspect "$c" '{{range .Mounts}}{{.Source}} {{end}}')"
  check "$svc PID 1 is not root" test "$(docker exec "$c" sh -c "awk '/^Uid:/{print \$2}' /proc/1/status")" != 0
  check "$svc PID 1 has no effective capabilities" \
    test "$(docker exec "$c" sh -c "awk '/^CapEff:/{print \$2}' /proc/1/status")" = 0000000000000000
  check "$svc PID 1 runs under a seccomp filter" \
    test "$(docker exec "$c" sh -c "awk '/^Seccomp:/{print \$2}' /proc/1/status")" = 2
done
for svc in delivery-api proxy; do
  check "$svc root filesystem is read-only" test "$(inspect "$(cid "$svc")" '{{.HostConfig.ReadonlyRootfs}}')" = true
done
check "API runs as uid 10001" test "$(docker exec "$api" id -u)" = 10001
check "postgres data volume is the only writable persistent mount" \
  test "$(inspect "$db" '{{range .Mounts}}{{if and .RW (eq .Type "volume")}}{{.Destination}} {{end}}{{end}}')" = "/var/lib/postgresql/data "

if [ "$failures" -gt 0 ]; then
  echo "RUNTIME CONTRACT VIOLATED: $failures check(s)" >&2
  exit 1
fi
echo "PASS: runtime contract (exposure, file secret, resources, hardening)"
