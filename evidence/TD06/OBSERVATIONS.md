
#---------- Step 1 — Record the known-good release and finish safe runbooks ----------#

Evidence: previous-release.txt, before-smoke.txt, before-regression.txt, mutable-rejected.txt
On 2026-12-01T16:25:12Z (Docker 28.0.4), the running API is P =
ghcr.io/theodoreroussard/project_starter/delivery-api@sha256:8549e96b3464a06a7077a9f85a0dc65014803e6a5bcf4676fcf39b05cfcd87b1
(source 349fab97..., the TD2/TD5 release). smoke.sh and the new regression.sh pass: regression now also creates an
item, recreates the API container and checks the item survives (item 5, new container ID). deploy.sh and rollback.sh
accept only ghcr.io/...@sha256:<64 hex>, keep current-image, previous-image, history.log and a pending-operation
marker in deploy/state/ (ignored by Git), pull and never build, touch only delivery-api and never the volumes.
deploy.sh delivery-api:mutable-tag is refused ("only an immutable ghcr.io/...@sha256 coordinate is accepted",
exit_code=1) and the running image is still P.

#---------- Step 2 — CI validates and publishes one candidate ----------#

Evidence: local-checks.txt, release-source.txt
Locally: 9 pytest tests pass, bash -n and compileall pass, compose config with .env.example is valid, and
check_delivery_policy.py passes. The policy rejects each deliberate violation of its self-test (postgres published,
proxy on 0.0.0.0, writable API root, Docker socket, password as a value) and a real copy of compose.yaml where postgres
publishes 5432 (exit 1). The workflow has 4 jobs: validate (tests, policy, self-test, also on pull requests),
build-publish (the only job with packages:write, tags the image with the full SHA, no provenance index so D is one
manifest), supply-chain (pulls D, exports a tar, Trivy SBOM and filtered scan without the Docker socket, release gate)
and release-candidate (release.env and checksums). All actions are pinned to SHAs that I checked against their tags,
and there is no SSH or deploy step. The gate fails on fixed HIGH/CRITICAL unless a dated exception from the TD05 triage
exists in .trivyignore.yaml: locally on P it exits 1 without exceptions (8 HIGH) and 0 with them. Release commit:
release_sha=b5ce5673a150c1b084f2cb96c511cc6bbc2be802, pushed to coursework.

#---------- Step 3 — CI artifact and digest-specific approval ----------#

Evidence: ci-run.json, ci-jobs.txt, ci-audit.txt, ci/ (release artifact), candidate.txt, candidate-imagetools.txt,
APPROVAL.md
Run https://github.com/TheodoreRoussard/project_starter/actions/runs/46691581755 (push) is for headSha b5ce5673...
with conclusion success, and the 4 jobs succeeded. The downloaded release artifact passes sha256sum --check for its 5
files. Its release.env gives D =
ghcr.io/theodoreroussard/project_starter/delivery-api@sha256:49f169aae309bc8cd44bd0ddf208833a0058e9c9a1c7a57027aba4017126caa5
with git_sha equal to release_sha, and D is different from P. The SBOM is CycloneDX 1.7 with 102 components, the
scanner downloaded a fresh DB at 16:29:49Z, the filtered scan has 8 fixed HIGH rows and 0 CRITICAL, and the gate exit
code is 0 because of the 5 dated exceptions. docker buildx imagetools inspect on the registry shows the same digest,
one OCI manifest, revision b5ce5673... and version 0.3.0. A zero in a filtered file would not mean zero risk: the
full inventory is the TD05 scan.
Approval: my partner (not the deployer) reviewed the files and wrote the decision in APPROVAL.md on my computer:
decision=APPROVED for exactly D, P, release_sha and the run URL, decided at 2026-12-03T18:39Z (written as
"3/12/2026 - 19.39 UTC+1"; I did not edit the reviewer's record), with the scan disposition and rollback trigger.
Before deploying, grep -Fx found the exact candidate, source_sha, previous and decision=APPROVED lines.

#---------- Step 4 — Deploy that digest and test the live service ----------#

Evidence: initialize-previous.txt, deploy.txt, after-smoke.txt, after-regression.txt, active-release.txt
Commands used:
docker login ghcr.io --username TheodoreRoussard      (read:packages token typed at the prompt, in my own terminal)
bash scripts/deploy.sh --initialize "$previous_image"
bash scripts/deploy.sh "$candidate_image"
EXPECTED_GIT_SHA="$release_sha" bash scripts/smoke.sh
DELIVERY_API_IMAGE="$candidate_image" EXPECTED_GIT_SHA="$release_sha" bash scripts/regression.sh

At 2026-12-03T18:31:53Z the active image was P. The first pull of D was refused ("unauthorized"): access to the
repository is not access to the private package. I logged in with a short-lived token limited to read:packages.
deploy/state did not exist, so --initialize recorded P once (smoke PASS, revision 349fab97...). deploy.sh D then
pulled D without building, recreated only delivery-api and waited for healthy, checked that /version returns D's OCI
revision and that the runtime contract holds, and ended at 18:32:14Z with exit 0: current-image=D, previous-image=P.
The running container reports D, /version gives git_sha b5ce5673... and version 0.3.0. smoke.sh passes, and
regression.sh with DELIVERY_API_IMAGE=D passes all 15 checks: it created item 6, recreated the API (new container
ID, still D) and read item 6 back. PostgreSQL and the two volumes (pgdata, postgres-secret) were not touched.

#---------- Step 5 — Inject a safe regression and execute rollback ----------#

Evidence: regression-before-rollback.txt, rollback.txt, after-rollback-smoke.txt, regression-after-rollback.txt,
rolled-back-release.txt, checkpoint.txt, deploy/state/history.log (host only, ignored by Git)
Safe fault: with D active, I ran the same regression.sh with EXPECTED_GIT_SHA set to P's revision (349fab97...). It
failed on exactly one check, "FAIL /version git_sha equals EXPECTED_GIT_SHA (expected 349fab97..., observed
b5ce5673...)", 14 other checks passed, exit_code=1, and D was still active. This is the rollback trigger
"/version git_sha mismatch" of APPROVAL.md. No data, port or file was changed to create it.
rollback.sh (18:32:54Z -> 18:33:09Z) wrote the pending-operation marker, pulled P, checked its revision, recreated only
delivery-api, ran smoke and regression with P, and only then swapped the state: current-image=P, previous-image=D,
no pending-operation left. After the rollback, smoke.sh passes and the same regression.sh with P's SHA passes all 15
checks (item 9 created and kept after an API recreation). The active image is P again
(rolled-back-release.txt), and /version gives git_sha 349fab97... and version 0.2.0.
Two SHAs, both true: the running image is built from 349fab97... (P's source), while the definition and evidence
are at b5ce5673... or later.
Live checkpoint (checkpoint.txt): exit 0, "PASS: active rollback target and recorded CI/release checks agree"
(smoke, regression, runtime contract, artifact checksums OK, decision=APPROVED, nonzero exit before rollback, run SHA).
Release artifact checksums (ci/artifact-checksums.sha256): sbom.cdx.json 1c96e524427a1880...,
vulnerabilities.json d90dafcc5347647b..., scan-policy.txt e73062a1d9a09ba7..., release.env 8bbd710ea16a87da...
Remaining limitation: an image rollback does not roll back data. Items 6 to 9 created during these tests are still in
PostgreSQL, and a release that changed the schema would need its own backup and migration plan. Here D and P use the
same schema, so the rollback was safe.

--- Failed or blocked checks ---

1. The engine is Docker 28.0.4 with Compose 2.34.0, while versions.env expects Docker 29.7.2 and Compose 5.5.0.
2. actions/download-artifact is not in versions.env: I pinned v4.3.0 to its commit d3f86a10..., checked with the GitHub
API, because the release job needs the files of the supply-chain job.
3. GHCR login: the course uses a temporary DOCKER_CONFIG in one shell. My deploy commands ran in other shells, so I
logged in with docker login in my own terminal: the token was typed at a hidden prompt and stored in the macOS
keychain (credsStore osxkeychain), never in a file, argument or evidence. I log out and delete the token after TD6.
4. scripts/course-env.sh cannot be sourced from zsh (BASH_SOURCE not set): I ran the checks under bash. macOS has no
sha256sum, so the checkpoint used shasum -a 256 --check (same SHA-256 check).
5. The reviewer's decided_at_utc is not in the requested UTC format (local time "UTC+1"); converted above, not edited.
6. The Trivy exceptions expire on 2026-12-15: a new CI build after that date fails the gate until the base is
rebuilt or the triage is renewed.
