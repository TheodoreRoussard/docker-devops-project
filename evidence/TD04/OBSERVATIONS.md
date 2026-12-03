
#---------- Step 1 — Turn the TD3 runtime into one Compose model ----------#

Evidence: step1-migration.txt, resolved-compose.yaml
Commands used:
docker inspect delivery-api postgres --format '{{.Name}} {{json .Config.Labels}}'
docker network inspect td03-private --format '{{json .Labels}}'
docker stop / docker rm delivery-api postgres ; docker network rm td03-private      (after the label check)
docker compose -p docker-delivery config --quiet
docker compose -p docker-delivery config > evidence/TD04/resolved-compose.yaml

Before removing anything, I checked that both TD3 containers, the network and the two volumes had the label
course.lab=TD03, then removed the API, PostgreSQL and the old network, and kept the volumes. compose.yaml defines three
services: postgres (data network only), delivery-api (edge and data, expose 8000) and proxy (edge only). The proxy is
the only service with a host port, 127.0.0.1:8080. The data network is internal, the edge network is not because the
proxy publishes on it. The TD3 volumes are declared external, so Compose attaches them but can never create or delete
them, even with down --volumes. The API has no build section and takes DELIVERY_API_IMAGE from release.env, so it
always runs the recorded digest. Both services read the password from the secret volume file: the resolved model
contains only the path, the password value appears 0 times.

#---------- Step 2 — Validate, start and record known-good behavior ----------#

Evidence: known-good-sha.txt, step2-known-good.txt, ps-healthy.txt, known-good-proxy-logs.txt,
known-good-api-logs.txt, known-good-regression.txt
Commands used:
git commit -m 'td4: define Compose stack' ; git rev-parse HEAD
set -a; . ./release.env; set +a
docker compose -p docker-delivery up --detach --no-build --wait --wait-timeout 120
curl --fail http://127.0.0.1:8080/{healthz,readyz,version}

The known-good definition is commit 06c4061488c6db2a0c602ecb6b6b0394a8afa908. up --wait started postgres, then the
API once postgres was healthy, then the proxy once the API was healthy, in 16.5s. Through the proxy, /healthz is ok,
/readyz is ready and /version gives git_sha 349fab97.... The API runs ghcr.io/.../delivery-api@sha256:8549e96b...,
the same digest as release.env (image ID 7c0c427b9ee0). PostgreSQL logged "Skipping initialization" and the two TD3
markers (id 1 SQL, id 2 API) are still there. Only the proxy has a port binding, 127.0.0.1:8080. The proxy log shows
each request with its upstream (172.21.0.2:8000) and status. I implemented scripts/regression.sh (application,
isolation, persistence with the TD3 item 2, release identity): 11 PASS, and it returns 1 when the marker is wrong.

#---------- Step 3 — Reproduce and diagnose the proxy incident ----------#

Evidence: incident-start.txt, incident-status.txt, incident-body.txt, incident-ps.txt, incident-proxy-logs.txt,
incident-api-logs.txt, proxy-diff.txt, incident-diagnosis.txt

I worked without my partner, so I introduced the course's wrong-upstream fault myself: the proxy target became
delivery-api:8001. The diagnosis was therefore not blind, but all outputs below are real. First observation at
2026-12-01T15:02:37Z: GET http://127.0.0.1:8080/healthz returned 502 Bad Gateway, 3 more times in a row. The proxy
log says "connect() failed (111: Connection refused) while connecting to upstream ... upstream: 172.21.0.2:8001".
Before any repair: inside its container, the API answers /healthz 200, /readyz 200 ready and /version 200, and
pg_isready accepts connections. From the proxy container, delivery-api resolves to 172.21.0.2, port 8000 answers
{"status":"ok"} and port 8001 is refused. None of the 4 proxy request IDs appears in the API logs.
Hypotheses: API or database down (ruled out: internal checks pass), DNS or network problem (ruled out: the name
resolves and port 8000 works from the proxy), wrong upstream port in the proxy (supported: the API only listens on
8000, the proxy tries 8001, and git diff shows exactly this line changed from the known-good revision).
docker ps still showed the proxy as healthy, because its health check only tests nginx itself.

#---------- Step 4 — Repair the smallest justified part and replay ----------#

Evidence: repair-replay.txt, repaired-status.txt, repaired-body.json, repaired-ready.json, repaired-version.json,
proxy-port.txt, api-recreate-dns.txt, ps-final.txt
Commands used:
docker compose -p docker-delivery up --detach --no-build --no-deps --force-recreate --wait --wait-timeout 120 proxy
bash scripts/smoke.sh ; bash scripts/regression.sh

I changed only nginx/nginx.conf line 39 back to "set $api_upstream http://delivery-api:8000;", so the file is again
identical to the known-good commit, and recreated only the proxy. The proxy got a new container ID, while the API and
PostgreSQL kept theirs. The same request GET /healthz now returns 200 {"status":"ok"}, /readyz is ready, /version
gives the same SHA, and the proxy log shows upstream 172.21.0.2:8000 with status 200. smoke.sh and regression.sh
pass: same digest, TD3 item 2 still served, proxy only on 127.0.0.1:8080. I also recreated the API alone: the proxy
kept answering 200 without restart, but the new container got the same IP, so this does not prove the DNS refresh.

#---------- Step 5 — Incident record ----------#

Cause: a wrong upstream port in the proxy definition (8001 instead of 8000), proven by the refused connection in the
proxy log, the healthy API and database, port 8000 working from the proxy, and the one-line git diff. Repair: one
line in one file, one service recreated, data and API untouched. What this exercise did not test: a blind diagnosis
(I introduced the fault myself), an API or database failure behind the proxy, a DNS change after recreation (same IP
was reused), and a slow upstream reaching the 15s proxy timeout. The proxy health check does not detect a broken
upstream: the proxy stayed "healthy" while every request returned 502.

--- Failed or blocked checks ---

1. The incident was not introduced blindly by my partner or Badr: I injected the documented wrong-upstream fault
myself, so I knew the cause before the diagnosis. The evidence is real, but the diagnosis skill was not tested blind.
2. The engine is Docker 28.0.4 with Compose 2.34.0, while versions.env expects Docker 29.7.2 and Compose 5.5.0.
