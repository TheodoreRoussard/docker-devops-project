
#---------- Use case — Tamper-evident journal of AI trading agent decisions ----------#

Goal: record every decision of a (simulated) AI trading agent so that an auditor can see which code wrote it and
detect any later edit, on top of the TD1-TD6 stack. Synthetic data only: no market data is read and no order is placed.

Definition (commit 45f661e):
- app/journal.py: validation, canonical form and hash chain. entry_hash = sha256(canonical JSON of id, decided_at,
  agent, model, asset, side, quantity, price, reason, prev_hash). The first entry chains to 64 zeros. Quantities and
  prices are exact decimals (max 8 places, floats refused) and timestamps are normalised to UTC, so the same value
  always gives the same bytes.
- app/database.py: new table decisions, additive only (CREATE TABLE IF NOT EXISTS, created by the API because
  db/init only runs on an empty volume). Appends take a PostgreSQL advisory lock so two writers cannot chain to the
  same previous hash.
- app/__init__.py: POST /api/decisions (201, or 400 without storing), GET /api/decisions, GET /api/decisions/<id>,
  GET /api/decisions/verify (200 status ok, or 409 with broken_at and the reason).
- scripts/simulate_agent.py: synthetic agent (stdlib only) that posts decisions through the proxy and calls verify.
- scripts/journal_integration.sh: replayable test on a disposable stack labelled course.lab=usecase-journal.
- Unchanged: proxy, networks, volumes, Compose hardening, CI gate, deploy by digest and rollback. CI now also checks
  the syntax of the integration script, and APP_VERSION is 0.4.0.

Unit tests (unit-tests.txt): 30 pass (9 original + 21 journal). They cover a deterministic hash that changes with
every field, equal values spelled differently giving the same hash, an intact chain, an edited row (broken at that
row), a deleted row (broken at the next row), an edited row whose hash was recomputed (still broken at the next row),
10 invalid inputs refused, and the HTTP codes 201/400/200/409/404. They mock the database.

Integration test (integration.txt), 2026-12-14T19:50Z, Docker 28.0.4, git 45f661e, result PASS (11 checks):
image built from the commit, PostgreSQL without host port, API hardened (read-only root, cap_drop ALL,
no-new-privileges, file secret). 5 synthetic decisions recorded, verify 200 with 5 entries. A checksummed pg_dump
(3316 bytes, sha256 0be2bb29...) was taken. Then row 3 was rewritten directly with psql: verify returned 409,
broken_at 3, "entry_hash does not match the content (row edited)". The dump checksum was verified, the dump restored
into a fresh database, and the restored copy verifies again (200, 5 entries, same last hash as before tampering).
Every object labelled course.lab=usecase-journal and the test image were removed at the end (0 left).

--- Limitations and residual risk ---

1. Tamper-evident, not tamper-proof: someone with full database access can recompute the whole chain. Fix in real
   life: publish the last hash outside the database (auditor, timestamping service) and keep backups on write-once
   storage. Deleting the last entry is only visible against such an external copy of the last hash.
2. No signature: entries are not signed with a key the database does not hold (key vault).
3. verify loads the whole table in memory: fine for a prototype, a real journal would verify by pages or keep
   checkpoints.
4. The table is created on first use by the API, not by a migration tool. It is never altered or dropped, so a
   rollback to P (which ignores the table) is safe.
5. Not yet released: the release of this commit goes through the TD6 flow (CI candidate, written approval of its
   exact digest by my partner, deploy.sh, smoke and regression). Until then the running API is still P.
6. Integration images are linux/amd64 emulated on Apple silicon, like the rest of the course.

--- CI release of the use case (scan gate) ---

The first CI run of the use case (run 49377553235, 2026-12-14T19:51Z) built the candidate but the gate failed with
exit 1: 8 fixed HIGH published after the TD05 triage, in the frozen Debian base (not in our code):
- glibc CVE-2026-136270 (libc6, libc-bin 2.41-12+deb13u4, fixed in deb13u6): privilege escalation through AT_SECURE.
  It needs a setuid program; no-new-privileges, the non-root uid 10001 and cap_drop ALL block that path.
- OpenSSL CVE-2026-107494 and CVE-2026-124709 (openssl, libssl3t64, openssl-provider-legacy 3.5.7, fixed in 3.5.10):
  QUIC denial of service. The API serves plain HTTP behind the proxy, with no TLS and no QUIC.
Team decision: accept them, dated, in .trivyignore.yaml until 2026-12-31. The 5 TD05 exceptions, which were due to expire on
2026-12-15, were renewed to the same date so the gate stays replayable during review. Residual risk: these packages
stay vulnerable in the image until the base is rebuilt on a newer python:3.12-slim digest (a change of the frozen
versions.env, to be documented).
Second run 49379007551 (2026-12-14T20:00Z, head 277b237): the 4 jobs succeed and the gate exits 0 with the dated
exceptions. The release artifact (ci/) passes shasum -a 256 --check for its 5 files. Candidate:
ghcr.io/theodoreroussard/docker-devops-project/delivery-api@sha256:343d4a023036a0c79a58885e08f32d55050f0ac4f4e5656ed23e130cb4668aa3
(git_sha 277b2373..., version 0.4.0). The GitHub repository was renamed, so the package path changed from
project_starter to docker-devops-project. This candidate is NOT deployed: deploying it needs the written approval of
this exact digest by my partner (TD6 flow), which does not exist yet. The running API is still P.
