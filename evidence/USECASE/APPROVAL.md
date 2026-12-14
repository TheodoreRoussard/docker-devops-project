# Use case release approval — to be completed by the reviewer (not the deployer)
#
# Review before deciding (all files in evidence/USECASE/):
#  - OBSERVATIONS.md: design, unit tests (30 PASS), integration test (PASS), scan gate history
#  - ci/release.env: image = candidate below, git_sha = source_sha, run 49379007551
#  - ci/artifact-checksums.sha256: (cd evidence/USECASE/ci && shasum -a 256 --check artifact-checksums.sha256)
#  - ci/scan-policy.txt: gate_exit_code=0, only because of the 8 dated exceptions in .trivyignore.yaml (expire 2026-12-31)
#  - .trivyignore.yaml: 3 new accepted CVEs (glibc CVE-2026-136270, OpenSSL CVE-2026-107494 and CVE-2026-124709)
# Then replace the four <...> values below with your own decision. Do not leave the template as an approval.

candidate=ghcr.io/theodoreroussard/docker-devops-project/delivery-api@sha256:343d4a023036a0c79a58885e08f32d55050f0ac4f4e5656ed23e130cb4668aa3
source_sha=277b23739d634f3d02ba38e72cfcef34eaaf1e96
run_url=https://github.com/TheodoreRoussard/docker-devops-project/actions/runs/49379007551
previous=ghcr.io/theodoreroussard/project_starter/delivery-api@sha256:8549e96b3464a06a7077a9f85a0dc65014803e6a5bcf4676fcf39b05cfcd87b1
reviewer=Matthias
decided_at_utc=2026-12-14-21h54
decision=APPROVED
scan_disposition=8 fixed HIGH in the frozen Debian base accepted until 2026-12-31 (5 from TD05 + glibc and OpenSSL QUIC, see OBSERVATIONS.md); 0 CRITICAL
rollback_trigger=failed smoke, /version git_sha mismatch, failed CRUD/persistence regression, runtime contract violation, or /api/decisions/verify not 200
reason=Use case works and is coherent with project architecture 
