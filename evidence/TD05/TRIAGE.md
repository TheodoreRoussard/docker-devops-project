
#---------- TD05 Triage — scan of delivery-api@sha256:8549e96b... ----------#

Source: vulnerabilities.json (Trivy 0.73.0, DB downloaded 2026-12-01T15:42:11Z), scan-summary.txt, api-loaded-libs.txt.
Observed: 0 CRITICAL, 61 HIGH, 148 MEDIUM, 95 LOW, 14 UNKNOWN. All HIGH are Debian 13.7 packages of the base image;
the Python packages have only MEDIUM/LOW findings. Owner of every decision: Théo Roussard (project owner).
Review date for every accepted item: 2026-12-15, or earlier if the course approves a new python:3.12-slim digest.
The base and the dependency lock are frozen by the course, so a "rebuild" means a new approved base digest or lock,
then a new image digest, a new scan and new tests before promotion.

--- H1. OpenSSL: openssl, libssl3t64, openssl-provider-legacy 3.5.7-1~deb13u2 ---
CVE-2026-107494, CVE-2026-124709, CVE-2026-84782 (fix 3.5.7-1~deb13u3 for part of them).
Reach: libssl is loaded in the Gunicorn workers (Python _ssl), but the API serves plain HTTP behind the proxy and
opens no TLS connection; PostgreSQL traffic goes through psycopg's own bundled libssl on the internal network.
Attacker path: none from the request path; would need the API to parse attacker TLS or certificates.
Disposition: rebuild on the next approved base with deb13u3, time-bounded accept until 2026-12-15.
Residual risk: low; becomes high if the API ever terminates or initiates TLS.

--- H2. util-linux family: bsdutils, mount, util-linux, login, libmount1, libblkid1, libuuid1, libsmartcols1,
liblastlog2-2 2.41.5-0+deb13u1 ---
CVE-2026-76642, CVE-2026-78408, CVE-2026-78409, CVE-2026-78410 (mount helpers, nsenter). No fix.
Reach: not reachable. These need mount or namespace operations: the API runs as uid 10001 with CapEff 0,
no-new-privileges and seccomp=builtin (which blocks mount). libuuid is loaded (Python _uuid) but the CVEs concern the
mount/nsenter tools, not UUID generation.
Disposition: time-bounded accept until 2026-12-15, re-scan when Debian publishes a fix. Residual risk: very low.

--- H3. apt, libapt-pkg7.0 3.0.3 ---
CVE-2026-109518 (fix 3.0.4). Reach: apt is never run; it needs root and a package download, while the root
filesystem is read-only, no process runs as root and the data network has no route out.
Disposition: accept until the base update; longer term, a runtime image without a package manager.

--- Other HIGH, not on the request path ---
zlib1g (CVE-2026-85091, fix available, libz loaded but the API does not decompress client input), libzstd1
(CVE-2026-124851, fix available), libpcre2-8-0 (CVE-2026-103111, fix available), libsqlite3-0, libsystemd0, libudev1,
ncurses, perl-base, libacl1 (no fix, not loaded by the API). Disposition: picked up by the same base rebuild.

--- Python request path (MEDIUM, noted because it is reachable code) ---
Werkzeug 3.1.8, CVE-2026-102598, fix 3.1.9: denial of service via safe_join() with Windows device names. The API
does not serve files and runs on Linux, so the vulnerable path is not used. Disposition: update the lock in the next
release (new digest, new scan, TD6 gate). pip 25.0.1 (several MEDIUM): only used at build time, never at runtime.

--- Limit of this scan ---
psycopg-binary ships its own libssl, libcrypto, libpq and krb5 in psycopg_binary.libs (api-loaded-libs.txt). Trivy
reports the psycopg-binary package, not these bundled libraries, so their CVEs are not in this inventory.
