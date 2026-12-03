
#---------- TD05 Threat model — docker-delivery stack ----------#

Scope: the running stack on my laptop (Docker Desktop, macOS), image
ghcr.io/theodoreroussard/project_starter/delivery-api@sha256:8549e96b... (see image-under-review.txt).
Host observations (host-observations.txt): Docker 28.0.4 in the Docker Desktop Linux VM, rootful daemon reached
through the user socket ~/.docker/run/docker.sock (owned by my macOS user), daemon security options
"seccomp, profile=unconfined", no container mounts docker.sock, only the proxy publishes a port (127.0.0.1:8080).

--- 1. Docker daemon ---
Attacker path: code running as my macOS user, or a container given the Docker socket.
Abuse: start a privileged container, mount the VM root, read every volume (data and password).
Control: no service or scanner mounts docker.sock; Trivy reads an exported image tar through a read-only bind mount.
Test that could disprove it: verify_runtime_contract.sh fails if any service mounts docker.sock; the Trivy commands
contain no /var/run/docker.sock mount. Residual risk: the daemon is rootful, anyone with my user session controls it.

--- 2. Database network ---
Attacker path: a device on my Wi-Fi or another container trying to reach PostgreSQL on 5432.
Abuse: brute-force or use the delivery role, read or delete items.
Control: postgres is only on docker-delivery_data (internal network), no host port binding.
Test: verify_runtime_contract.sh checks PortBindings {} and the network list of postgres; in TD3 a peer outside the
network could not even resolve the name. It fails if a "ports:" line is added to postgres.

--- 3. Password file ---
Attacker path: docker inspect, shell history, Git, evidence files, or the proxy container if compromised.
Abuse: log in to PostgreSQL with the delivery role.
Control: value only in the secret volume (0440, owner 70, group 10001) mounted read-only in postgres and API only;
only POSTGRES_PASSWORD_FILE (a path) in the environment; secrets/ ignored by Git; no secret mount in the proxy.
Test: evidence-leak-scan.txt (value searched in every evidence file), verify_runtime_contract.sh (no POSTGRES_PASSWORD
env, read-only mount, proxy without mount), TD3 test where uid 65534 was denied.

--- 4. API and proxy filesystem ---
Attacker path: a code-execution bug in Flask/Werkzeug/Gunicorn or in nginx.
Abuse: modify /app code or nginx config to persist, plant a binary, escalate with setuid or capabilities.
Control: read-only root filesystem, only /tmp tmpfs (noexec, nosuid, nodev), non-root users 10001 and 101,
cap_drop ALL, no-new-privileges, seccomp=builtin.
Test: root-write-denied.txt (even uid 0 gets "Read-only file system", exit 1), CapEff 0, NoNewPrivs 1, Seccomp 2.

--- 5. Image identity ---
Attacker path: someone pushes another image under the same tag, or a local rebuild replaces the tested image.
Abuse: run untested or malicious code under a trusted name.
Control: the API is referenced only by its digest from release.env, Compose has no build section for it.
Test: regression.sh fails if the running image differs from release.env or if /version differs from the revision label.

--- 6. Runtime dependency: OpenSSL in the API image ---
Attacker path: TLS or certificate parsing with attacker-controlled input.
Abuse: exploit the OpenSSL HIGH findings of the scan (see TRIAGE.md).
Control: the API serves plain HTTP behind the proxy and makes no outgoing TLS connection; the PostgreSQL connection
is on the internal network. Test: api-loaded-libs.txt shows libssl is loaded (Python _ssl), so the claim is
"loaded but not exercised", which a TLS connection from the API would disprove.

--- Tradeoffs ---
PostgreSQL keeps a writable data volume (required) and runs as uid 70 directly: this lets me drop all capabilities,
but a fresh empty volume would need the root entrypoint step (chown) to initialise it, so recovery onto a new volume
must use the TD3 restore path. The read-only roots make debugging harder (no package install inside a container),
which I accept because a running container should not change.
Non-assessed example: a public documentation page should have an owner and a review date, and a test that its link
still resolves.
