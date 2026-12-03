# TD06 release approval — to be completed by the reviewer (not the deployer)
#
# Review before deciding (all files in evidence/TD06/):
#  - ci-run.json: run https://github.com/TheodoreRoussard/project_starter/actions/runs/46691581755, headSha = source_sha, conclusion success; ci-jobs.txt: 4 jobs success
#  - ci/release.env: image = candidate below, git_sha = source_sha
#  - ci/artifact-checksums.sha256: (cd evidence/TD06/ci && sha256sum --check artifact-checksums.sha256)
#  - ci/scan-policy.txt: gate_exit_code=0, only because of the 5 dated exceptions in .trivyignore.yaml (expire 2026-12-15)
#  - ci/vulnerabilities.json: 8 fixed HIGH rows (apt, pcre2, openssl, zstd, zlib), 0 CRITICAL; full context in evidence/TD05/TRIAGE.md
#  - ci/sbom.cdx.json: CycloneDX 1.7, 102 components
#  - candidate-imagetools.txt: registry digest and OCI labels (revision = source_sha, version 0.3.0)
# Then replace the four <...> values below with your own decision. Do not leave the template as an approval.

candidate=ghcr.io/theodoreroussard/project_starter/delivery-api@sha256:49f169aae309bc8cd44bd0ddf208833a0058e9c9a1c7a57027aba4017126caa5
source_sha=b5ce5673a150c1b084f2cb96c511cc6bbc2be802
run_url=https://github.com/TheodoreRoussard/project_starter/actions/runs/46691581755
previous=ghcr.io/theodoreroussard/project_starter/delivery-api@sha256:8549e96b3464a06a7077a9f85a0dc65014803e6a5bcf4676fcf39b05cfcd87b1
reviewer=Matthias thibault
decided_at_utc=3/12/2026 - 19.39 UTC+1
decision=APPROVED
scan_disposition=8 fixed HIGH in the frozen Debian base accepted until 2026-12-15 per TD05 triage (not on the API request path); 0 CRITICAL
rollback_trigger=failed smoke, /version git_sha mismatch, failed CRUD/persistence regression, or runtime contract violation
reason=All the CI checks address pertinent issues 
