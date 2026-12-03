
#---------- Step 1 — Dockerfile and .dockerignore ----------#

--- 1.1 Base image ---

The base is pinned by digest (python:3.12-slim@sha256:44ff...), so every build starts from exactly the same image: a
tag can be moved to a new image, a digest cannot. The approved digest is a linux/amd64 image, so on my Mac (arm64) I
build and run with --platform linux/amd64, which uses emulation.

--- 1.2 Build context (.dockerignore) ---

Evidence (step1/): context-effective.txt, context-decoy-test.txt
The build context is everything Docker can read with COPY. The .dockerignore is an allowlist: everything is excluded
(*), then only requirements.txt, wsgi.py, gunicorn.conf.py and app/ are allowed back. Git metadata, .env, secrets,
local environments, caches, tests and evidence stay out, and a new file added to the repo stays out by default.
The two tests list the real context: only the allowed files are in it, and the decoy secret files I added are not.

--- 1.3 Builder stage (hash-locked dependencies) ---

Evidence (step1/): builder-stage.txt, builder-tampered-hash.txt
Commands used:
docker build --platform linux/amd64 --target builder -t delivery-api:td02-builder .
docker run --rm --platform linux/amd64 delivery-api:td02-builder /opt/venv/bin/pip check

pip installs with --require-hashes, so each package must match the SHA-256 of requirements.txt. With a fake hash for
flask, the build is refused. The install happens in a separate builder stage: only the last FROM is the final image,
so the build tools and files stay in the builder and only /opt/venv is copied to the runtime.

--- 1.4 Runtime stage ---

The runtime starts from the same pinned image and only copies /opt/venv and the API files (app/, wsgi.py,
gunicorn.conf.py). The OCI labels give the version, repository and commit of the image. It runs as UID/GID 10001,
not root, and the code is owned by root and read-only. EXPOSE 8000 only documents the port, it publishes nothing.
The CMD is in exec form, so gunicorn is PID 1 and receives SIGTERM directly on docker stop. The health check calls
/healthz (not /readyz, which depends on the database), bounded by a 3s request timeout, a 5s timeout and 3 retries.

--- 1.5 Build ---

Evidence (step1/): build.txt
Command used:
docker build --platform linux/amd64 --build-arg APP_VERSION=0.1.0-dev --build-arg GIT_SHA="$(git rev-parse HEAD)" \
  --build-arg SOURCE_URL=https://github.com/TheodoreRoussard/project_starter -t delivery-api:0.1.0-dev .

The builder stage came from the cache (requirements.txt did not change), only the runtime steps ran again, so a code
change never downloads the packages again. The image is 151MB: about 119MB of Python base, 31.7MB of /opt/venv and
20kB of code. GIT_SHA is the full 40-character hash, because a short hash can become ambiguous.

--- 1.6 Verification ---

Evidence (step1/): verify-image-config.txt, verify-runtime.txt, verify-health.txt, verify-sigterm.txt
Commands used:
docker image inspect delivery-api:0.1.0-dev
docker run -d --name td02-api --platform linux/amd64 -e POSTGRES_PASSWORD=<dummy> delivery-api:0.1.0-dev
docker exec td02-api id
docker exec td02-api python -c "open('/app/wsgi.py','a')"
docker stop --time 30 td02-api

docker inspect matches the Dockerfile (labels, user 10001, port 8000, health check, exec CMD), and /build,
requirements.txt, tests and .env are absent from the image. In the container, id gives uid=10001, gunicorn is PID 1
and writing to /app/wsgi.py gives "Permission denied". No host port is published. The container became healthy, and
docker stop took 0.26s with exit code 0 ("Handling signal: term"), so gunicorn stopped cleanly on SIGTERM.

--- Failed or blocked checks ---

1. docker build --check reports 2 "InvalidBaseImagePlatform" warnings (exit 1): the approved base is amd64 and my Mac
is arm64. This is expected, so I did not hide the warning. 2. The first image was built before the commit, so its
revision label pointed to the initial commit (d8e4f1b). Fixed in step 2: rebuilt from commit 349fab9, label matches.
3. I expected healthy after 30s, but it was about 4s: Docker probes more often during the start period. 4. The event
"worker_shutdown_requested" never appeared on docker stop: the worker_int hook only runs on SIGINT/SIGQUIT, not on
SIGTERM, so the comment in gunicorn.conf.py is misleading. The stop itself was clean.


#---------- Step 2 — Build twice and inspect source identity ----------#

Evidence (step2/): source-sha.txt, build-first.txt, build-second.txt, image-ids.txt, build-cache-comparison.txt,
inspect-identity.txt
Commands used:
git rev-parse HEAD
docker build --platform "$COURSE_IMAGE_PLATFORM" --progress=plain \
  --build-arg "PYTHON_IMAGE=$PYTHON_IMAGE" --build-arg "GIT_SHA=$release_sha" \
  --build-arg APP_VERSION=0.2.0 --build-arg "SOURCE_URL=$source_url" \
  --tag "delivery-api:$release_sha" .            (run twice: build-first.txt, then build-second.txt)
docker image inspect "delivery-api:$release_sha"

I built commit 349fab97cd4997be6a1544714252641c3080eb92 with a clean tree (only .idea/ untracked, excluded from the
context). First build: the builder is CACHED, but the runtime steps are rebuilt because GIT_SHA and APP_VERSION
changed, and a changed ARG invalidates the following steps. The ARG are in the runtime, after pip install, so a new
commit never reinstalls the packages. Second build: everything is CACHED. Both builds give the same image ID
(7c0c427b9ee0), so the build is reproducible. The image runs as 10001:10001, has the health check, and its revision
label matches the recorded SHA. The tag is only a name that can be moved, the label inside the image proves the commit.

--- Failed or blocked checks (step 2) ---

1. In my first attempt the source label was "mkdir -p evidence/TD02": read took the next pasted line as the URL. The
build succeeded anyway, only the inspection showed it. I deleted the image and log, then built again with the right
URL. 2. The second build shows the runtime FROM as "DONE 0.0s": it is not a rebuild, both FROM share BuildKit step #6
and the base was only found locally.


#---------- Step 3 — Run the candidate and test its HTTP contract ----------#

Evidence (step3/): run.txt, http-contract.txt, http-status.txt, logs.txt, readyz-latency.txt
Commands used:
docker run --detach --name td02-api --platform "$COURSE_IMAGE_PLATFORM" \
  --label course.lab=TD02 --label course.environment=course-lab \
  --publish 127.0.0.1:8080:8000 --env POSTGRES_PASSWORD=unused-td02-placeholder \
  "delivery-api:$release_sha"
curl --include http://127.0.0.1:8080/{healthz,version,readyz}

td02-api runs as uid=10001 and is healthy. The port is published on 127.0.0.1:8080 only: curl works on 127.0.0.1 and
is refused on my LAN address, so nobody on the network can reach the API. The TD02 label lets the cleanup target only
this TD's containers. The password is the unused placeholder: a value in --env is visible in docker inspect, which is
why TD3 uses a file secret. /healthz returns 200 (ok), /version returns 200 with git_sha 349fab97..., the same as the
commit and the revision label. /readyz returns 503 not_ready, because PostgreSQL does not exist until TD3, and the
logs show "readiness_failed". The container stays healthy because the health check uses /healthz: a missing database
means "not ready for traffic", not "restart the process".

--- Failed or blocked checks (step 3) ---

1. The first /readyz request saved nothing: it took 10.03s and curl stopped at its 10s limit. I kept it and added a
retry with --max-time 20, which returned the 503 answer. 2. The /readyz time varies (10.03s, 3.09s, 0.01s, always
503). The delay comes from the lookup of the name "postgres", which first times out in Docker Desktop's resolver
(10.05s, "Temporary failure in name resolution"). The 503 contract is respected, but the latency is not bounded.


#---------- Step 4 — Publish and test an immutable registry reference ----------#

Evidence (step4/): push.txt (first attempt, denied), push-second.txt, pull-digest.txt, run-digest.txt
Commands used:
registry_image="ghcr.io/theodoreroussard/project_starter/delivery-api"
export DOCKER_CONFIG="$(mktemp -d)"        (temporary login, deleted on exit by a trap)
gh auth token | docker login ghcr.io --username TheodoreRoussard --password-stdin
docker tag "delivery-api:$release_sha" "$registry_image:$release_sha"
docker push "$registry_image:$release_sha"
docker image inspect "$registry_image:$release_sha" --format '{{json .RepoDigests}}'
docker pull "$digest_ref"
printf 'DELIVERY_API_IMAGE=%s\n' "$digest_ref" > release.env
docker run ... --publish 127.0.0.1:8080:8000 "$digest_ref"     (same options as step 3)

I pushed the tested image to my private GHCR package, with the token only on stdin and a temporary login folder, so
the token is in no argument, file or evidence. The registry returned the digest sha256:8549e96b..., the pull by digest
gives the same digest, and release.env stores this exact reference. The container run by digest has the same image ID
as my local builds (7c0c427b9ee0), so the registry image is the tested one. It runs as uid=10001 on 127.0.0.1:8080,
is healthy, and gives the same HTTP results: /healthz 200, /version 200 with git_sha 349fab97..., /readyz 503.
The image ID is the hash of the local config, the digest is the hash of the registry manifest: only the digest lets
another machine pull exactly this image. Status: PASS.

--- Failed or blocked checks (step 4) ---

1. The first push was denied ("The token provided does not match expected scopes"): the gh token had no
write:packages scope, even though the login succeeded. I added the scope with gh auth refresh and pushed again.
2. The pull by digest said "Image is up to date": the layers were already local, so only the manifest was checked.
3. /readyz took 10.02s again in the new container, same 503: this confirms the name lookup delay of step 3.


#---------- Step 5 — Check and hand off to TD3 ----------#

Evidence (step5/): handoff-checks.txt, secret-scan.txt, SHA256SUMS
Commands used:
docker ps -aq --filter label=course.lab=TD02 --filter name=^td02-api$ | xargs docker stop --time 30
docker rm td02-api
git add release.env && git commit
shasum -a 256 (every evidence file) > step5/SHA256SUMS

For both the local run and the digest run, the recorded SHA, the revision label and /version all give 349fab97...
(MATCH). No TD02 task marker is left, the base is pinned and the install is hash-locked. I removed only td02-api,
filtered on the TD02 label and the name: it stopped with exit code 0 and no TD02 container is left. The tested image
and its GHCR copy are kept for TD3. release.env only contains the image digest, no secret, so I committed it. No
credential is in the evidence, and SHA256SUMS keeps a checksum of each evidence file to detect later changes.

--- Failed or blocked checks (step 5) ---

1. scripts/scan_submission.sh stops on macOS with "realpath: illegal option -- e" (GNU option missing on macOS). I ran
the same credential pattern with grep on every evidence file instead (secret-scan.txt): 0 matches.


#---------- Live checkpoint ----------#

Evidence (step5/): checkpoint.txt
No TD02 marker is left, the base is pinned by digest, pip is hash-locked and the user is 10001:10001. A throwaway
COPY . build shows only 8 files in the context (app/, wsgi.py, gunicorn.conf.py, requirements.txt) and 0 forbidden
entries (.git, .env, secrets, evidence, tests...). docker image inspect matches the Dockerfile: user, revision
349fab97..., source, health check and CMD. HEAD is now cd18fac, but this commit only adds release.env, which is not
in the build context: a rebuild of the current tree gives the same image ID 7c0c427b9ee0. The saved results are
/healthz 200, /version 200 with the right SHA, /readyz 503 not_ready, for the local and the digest run. td02-api is
removed, release.env is committed, and with a fresh login the registry still serves the digest sha256:8549e96b....
