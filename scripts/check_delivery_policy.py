#!/usr/bin/env python3
"""Reject dangerous delivery definitions before anything is built or published.

Usage:
  docker compose --env-file .env.example -p docker-delivery config --format json \
    | python3 scripts/check_delivery_policy.py
  python3 scripts/check_delivery_policy.py --self-test < model.json

The Compose model is read as resolved JSON on stdin; the Dockerfile is read from
the repository. Exit 0 when every rule holds, 1 with the list of violations
otherwise. --self-test applies deliberate violations to the valid model and
fails unless each one is rejected.
"""
from __future__ import annotations

import copy
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIGEST = re.compile(r"@sha256:[a-f0-9]{64}$")


def compose_violations(model: dict) -> list[str]:
    errors: list[str] = []
    services = model.get("services", {})
    for required in ("proxy", "delivery-api", "postgres"):
        if required not in services:
            errors.append(f"service {required} is missing")
    for name, svc in services.items():
        ports = svc.get("ports", [])
        if name != "proxy" and ports:
            errors.append(f"{name} publishes a host port (only the proxy may)")
        for port in ports:
            if port.get("host_ip") != "127.0.0.1":
                errors.append(f"{name} publishes on {port.get('host_ip') or '0.0.0.0'}, not 127.0.0.1")
        if svc.get("privileged"):
            errors.append(f"{name} is privileged")
        if svc.get("cap_add"):
            errors.append(f"{name} adds capabilities {svc['cap_add']}")
        for key in ("network_mode", "pid", "ipc"):
            if svc.get(key) == "host":
                errors.append(f"{name} shares the host {key}")
        for vol in svc.get("volumes", []):
            if "docker.sock" in str(vol.get("source", "")):
                errors.append(f"{name} mounts the Docker socket")
        if "ALL" not in svc.get("cap_drop", []):
            errors.append(f"{name} does not drop ALL capabilities")
        if not any(str(o).startswith("no-new-privileges") for o in svc.get("security_opt", [])):
            errors.append(f"{name} lacks no-new-privileges")
        limits = svc.get("deploy", {}).get("resources", {}).get("limits", {})
        for limit in ("memory", "cpus", "pids"):
            if not limits.get(limit):
                errors.append(f"{name} has no {limit} limit")
        env = svc.get("environment") or {}
        if "POSTGRES_PASSWORD" in env:
            errors.append(f"{name} receives POSTGRES_PASSWORD as a value (use POSTGRES_PASSWORD_FILE)")
    for name in ("delivery-api", "proxy"):
        if name in services and not services[name].get("read_only"):
            errors.append(f"{name} root filesystem is not read-only")
    for name in ("postgres", "proxy"):
        if name in services and not DIGEST.search(services[name].get("image", "")):
            errors.append(f"{name} image is not pinned by digest")
    if "postgres" in services:
        nets = set(services["postgres"].get("networks", {}))
        if nets != {"data"}:
            errors.append(f"postgres networks are {sorted(nets)}, expected only data")
    if not model.get("networks", {}).get("data", {}).get("internal"):
        errors.append("data network is not internal")
    return errors


def dockerfile_violations(text: str) -> list[str]:
    errors: list[str] = []
    arg = re.search(r"^ARG PYTHON_IMAGE=(\S+)", text, re.M)
    if not arg or not DIGEST.search(arg.group(1)):
        errors.append("Dockerfile base (ARG PYTHON_IMAGE) is not pinned by digest")
    for line in re.findall(r"^FROM\s+(\S+)", text, re.M):
        if line != "${PYTHON_IMAGE}":
            errors.append(f"Dockerfile FROM {line} bypasses the pinned base")
    users = re.findall(r"^USER\s+(\S+)", text, re.M)
    if not users or users[-1].split(":")[0] in ("0", "root"):
        errors.append("Dockerfile final USER is missing or root")
    if "--require-hashes" not in text:
        errors.append("Dockerfile installs dependencies without --require-hashes")
    return errors


def marker_violations() -> list[str]:
    errors = []
    for rel in ("Dockerfile", "compose.yaml", "nginx/nginx.conf", "scripts/deploy.sh",
                "scripts/rollback.sh", "scripts/regression.sh",
                "scripts/verify_runtime_contract.sh", ".github/workflows/container-delivery.yml"):
        path = ROOT / rel
        if path.exists() and "STUDENT-TASK" in path.read_text(encoding="utf-8"):
            errors.append(f"{rel} still contains a STUDENT-TASK marker")
    return errors


def self_test(model: dict) -> int:
    mutations = {
        "postgres published on the host": lambda m: m["services"]["postgres"].setdefault("ports", []).append(
            {"host_ip": "127.0.0.1", "published": "5432", "target": 5432}),
        "proxy published on 0.0.0.0": lambda m: m["services"]["proxy"]["ports"][0].update(host_ip=""),
        "API root writable": lambda m: m["services"]["delivery-api"].update(read_only=False),
        "Docker socket mounted": lambda m: m["services"]["delivery-api"].setdefault("volumes", []).append(
            {"type": "bind", "source": "/var/run/docker.sock", "target": "/var/run/docker.sock"}),
        "password as a value": lambda m: m["services"]["postgres"]["environment"].update(POSTGRES_PASSWORD="x"),
    }
    failed = 0
    for label, mutate in mutations.items():
        broken = copy.deepcopy(model)
        mutate(broken)
        rejected = bool(compose_violations(broken))
        print(f"{'REJECTED' if rejected else 'ACCEPTED'}  deliberate violation: {label}")
        failed += 0 if rejected else 1
    if failed:
        print(f"SELF-TEST FAILED: {failed} violation(s) were accepted")
        return 1
    print("SELF-TEST PASS: every deliberate violation was rejected")
    return 0


def main() -> int:
    model = json.load(sys.stdin)
    if "--self-test" in sys.argv[1:]:
        return self_test(model)
    errors = compose_violations(model)
    errors += dockerfile_violations((ROOT / "Dockerfile").read_text(encoding="utf-8"))
    errors += marker_violations()
    for error in errors:
        print(f"POLICY VIOLATION: {error}")
    if errors:
        return 1
    print("POLICY PASS: compose, Dockerfile and markers meet the delivery rules")
    return 0


if __name__ == "__main__":
    sys.exit(main())
