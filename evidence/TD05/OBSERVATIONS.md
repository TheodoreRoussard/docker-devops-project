
#---------- Step 1 — Name the threat and exact artifact ----------#

Evidence: image-under-review.txt, before-ps.txt, before-smoke.txt, before-regression.txt, host-observations.txt,
THREAT_MODEL.md
On 2026-12-01 (Docker 28.0.4, Docker Desktop VM), the image under review is
ghcr.io/theodoreroussard/project_starter/delivery-api@sha256:8549e96b3464a06a7077a9f85a0dc65014803e6a5bcf4676fcf39b05cfcd87b1,
and the running API container uses exactly this reference (MATCH). Before any change, smoke.sh and regression.sh
passed on the TD4 stack. THREAT_MODEL.md covers the Docker daemon, the database network, the password file, the
API/proxy filesystem, the image identity and OpenSSL as a runtime dependency, each with an attacker path, a control
and a test that could disprove it. The host observation that changed my plan: docker info shows the daemon runs
containers with "seccomp, profile=unconfined", and /proc/1/status showed Seccomp: 0 in the TD4 containers.

#---------- Step 2 — SBOM and scan without a daemon socket ----------#

Evidence: sbom.cdx.json, vulnerabilities.json, scanned-digest.txt, scanner-artifacts.sha256, scanner-stderr-sbom.txt,
scanner-stderr-vuln.txt, scan-summary.txt
I exported the digest with docker image save (149MB tar) and gave it to Trivy 0.73.0 through a read-only bind mount,
never the Docker socket. Trivy downloaded a fresh vulnerability DB at 2026-12-01T15:42:11Z (stderr: "Need to update
DB", then "Downloading vulnerability DB"), and the scan finished at 15:42:44Z. It also noticed that Trivy 0.77.0
exists, I kept the pinned 0.73.0. The SBOM is CycloneDX 1.7 with 102 components, and the scan found Debian 13.7 with
304 findings plus 14 in Python packages: 0 CRITICAL, 61 HIGH, 148 MEDIUM, 95 LOW, 14 UNKNOWN. Both JSON files parse,
scanned-digest.txt equals the running digest and sha256sum -c passes (OK for both files).
SHA-256: sbom.cdx.json b8229222987... and vulnerabilities.json 9d2b4af4cf6... (full values in scanner-artifacts.sha256).

#---------- Step 3 — Hardening and the permitted path ----------#

Evidence: smoke-hardened.txt, regression-hardened.txt, hardened-ps.txt, runtime-contract.txt
The image was not rebuilt: a new image would mean a new digest and a new scan, and it already runs as uid 10001.
All controls are in compose.yaml and nginx.conf. API: user 10001, read-only root, /tmp tmpfs (noexec, nosuid, nodev),
cap_drop ALL, no-new-privileges, seccomp=builtin. Proxy: same controls as uid 101, and all nginx temp paths moved to
/tmp in nginx.conf. PostgreSQL: runs directly as uid 70 so it needs no capability, read-only root with tmpfs for its
socket directory and /tmp, and one documented exception: the named data volume stays writable. I added seccomp=builtin
because the daemon default was unconfined, and the containers now show Seccomp: 2. The proxy is still the only port
(127.0.0.1:8080) and only postgres and the API mount the password file, read-only. After recreation, smoke.sh,
regression.sh and the new verify_runtime_contract.sh (47 checks) pass, and POST /api/items still returns 201.

#---------- Step 4 — A forbidden action fails for the intended reason ----------#

Evidence: runtime-controls.txt, api-identity.txt, proxy-identity.txt, postgres-process.txt, root-write-denied.txt,
allowed-after-denial.txt, evidence-leak-scan.txt
The API runs as uid=10001 and the proxy as uid=101, both with CapEff 0000000000000000, NoNewPrivs 1 and Seccomp 2.
All PostgreSQL processes run as user 70 with CapEff 0, its data volume is writable and /usr is read-only. As root
(docker exec --user 0), touch /app/td05-denied fails with "Read-only file system" and exit_code=1. This is the
intended reason and not file ownership: /app is root:root 755, so root could write there on a writable filesystem,
and /proc/mounts shows / mounted ro. Right after the denial, smoke.sh passes and POST /api/items returns 201, so the
permitted path still works. The password scan of all evidence files passes. I adapted the course command to my
TD3 volume name (docker-delivery_postgres-secret) and its group 10001 instead of course-secret and group 20001.

#---------- Step 5 — Triage, recovery and remaining limits ----------#

Evidence: TRIAGE.md, replay.txt, known-good-smoke.txt, returned-hardened-smoke.txt, returned-hardened-regression.txt,
api-loaded-libs.txt, checkpoint.txt
Triage decision: the OpenSSL HIGH findings (3.5.7-1~deb13u2, part fixed in deb13u3) are loaded in the API but not
exercised, because the API uses no TLS. Disposition: rebuild on the next approved base, time-bounded accept until
2026-12-15. The util-linux and apt findings are not reachable with no capabilities, seccomp and a read-only root.
Recovery: from a git worktree of the known-good commit 06c4061, the TD4 definition started and smoke.sh passed.
verify_runtime_contract.sh then failed with exit 1 and 11 FAIL (no cap_drop, no-new-privileges or seccomp), which
proves the check rejects a weaker definition. Back on the hardened definition, smoke, regression and the contract all
pass. The difference is only the TD05 hardening (compose.yaml +50 lines, nginx.conf +8 temp paths). This was a
definition replay, not an image rollback (TD6). Limits: the daemon is rootful and my user controls it, and the
bundled libssl/libpq of psycopg-binary are not in the scan inventory.

--- Failed or blocked checks ---

1. The engine is Docker 28.0.4 with Compose 2.34.0, while versions.env expects Docker 29.7.2 and Compose 5.5.0.
2. Trivy reported that 0.77.0 is available, I kept the pinned 0.73.0 of versions.env. The DB itself was fresh.
3. The checkpoint and step 4 commands use sha256sum and a secret volume named docker-delivery_course-secret with
group 20001. My secret volume from TD3 is docker-delivery_postgres-secret with group 10001, so I adapted the command.
4. During the tests I created two synthetic items through the API (td05-hardened-write-check, ids 3 and 4).
