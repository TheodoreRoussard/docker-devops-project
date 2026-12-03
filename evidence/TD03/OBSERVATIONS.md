
#---------- Step 1 — Prepare private resources and a file secret ----------#

Evidence (step1/): resources.txt, secret.txt
Commands used:
docker network create --driver bridge --internal --label course.lab=TD03 --label course.environment=course-lab td03-private
docker volume create --label course.lab=TD03 ... docker-delivery_pgdata             (PostgreSQL data)
docker volume create --label course.lab=TD03 ... docker-delivery_postgres-secret    (password file)
python3 -c 'import secrets; print(secrets.token_urlsafe(32), end="")' > secrets/postgres_password.txt   (umask 077)
docker run -i --rm --network none -v docker-delivery_postgres-secret:/run/secrets "$POSTGRES_IMAGE" sh -c '...' < secrets/postgres_password.txt

Before creating anything, I checked that no network or volume with the same name existed, and a same-named object
without the TD03 label would have stopped the script. The network td03-private is a user-defined bridge with
--internal, so it has no route out, and its Docker DNS lets containers find each other by name. The password is 32
random bytes generated into secrets/postgres_password.txt (mode 0600, folder 0700, ignored by Git) and never printed.
It was copied into the secret volume through stdin, as uid 70 (postgres) and gid 10001 (the API group) with mode 0440.
Through read-only mounts, postgres (70) and the API (10001) can read it, another user (65534) is denied, and even root
cannot write. A named volume survives container removal, while a container's writable layer is deleted with it.


#---------- Step 2 — Connect PostgreSQL and the API privately ----------#

Evidence (step2/): run.txt, private-checks.txt
Commands used:
bash scripts/td03-run.sh
docker inspect --format '{{json .HostConfig.PortBindings}}' postgres / delivery-api
docker run --rm --network td03-private "$CURL_IMAGE" -i http://delivery-api:8000/readyz

scripts/td03-run.sh checks that the network and volumes exist with the TD03 label, replaces only our labelled
containers by exact name, starts PostgreSQL, waits until it accepts TCP connections, then starts the API. PostgreSQL
uses the pinned postgres:16-alpine digest, the data volume, the supplied schema (read-only) and the password file.
The API uses the TD2 digest from release.env, reaches postgres:5432 by Docker DNS and reads the same file read-only.
Both have limits (postgres 512MB, 1 CPU, 200 pids; API 256MB, 0.5 CPU, 100 pids) and no published port:
PortBindings is {} for both. On the new volume, the logs show the schema file running and CREATE TABLE. From a
temporary curl peer on td03-private, /readyz returns 200 ready in 0.12s, while a peer outside the network cannot even
resolve delivery-api. Only the path POSTGRES_PASSWORD_FILE appears in docker inspect, never the password.

--- Failed or blocked checks (step 2) ---

1. curl on 127.0.0.1:5432 from my Mac got "Empty reply from server": another project's container
(rust_project-postgres-1, no TD03 label) publishes 5432 on my machine. I did not touch it. Our postgres has
PortBindings {} and no published port, so this host test proves nothing here, docker inspect is the real proof.
Fixed before the final checkpoint: I stopped that container, and curl on 127.0.0.1:5432 is now refused.


#---------- Step 3 — Prove data survives container replacement ----------#

Evidence (step3/): persistence.txt
I inserted one row with SQL (id 1, td03-sql-marker-...) and created one item through the API from a private peer
(POST /api/items returned 201 and id 2, td03-api-marker-...). Then I stopped and removed only the two TD03 containers,
checked that both volumes were still there, and ran scripts/td03-run.sh again. The new containers have new IDs
(postgres 3415b9200f7f -> fdd591a5777b, API db2f5dfa8ac5 -> 9aa0477ccbd4), and the SQL row, the API item (GET
/api/items/2) and the item count (2) are exactly the same as before. The postgres logs show "Skipping initialization":
the new container found the existing database in the volume. A simple restart keeps the same container and its
writable layer, so it proves nothing. A new container ID with the same records proves that the data lives in the
named volume, not in the container.


#---------- Step 4 — Make and test a backup on disposable data ----------#

Evidence (step4/): backup-restore.txt
Commands used:
docker exec postgres pg_dump -U delivery -d delivery --format=custom > backups/td03.dump
docker exec -i postgres pg_restore --list < backups/td03.dump
shasum -a 256 backups/td03.dump                (sha256sum on Linux)
docker run -d --name td03-restore --network none -v td03-restore-pgdata:/var/lib/postgresql/data ... postgres
docker exec -i td03-restore pg_restore -U delivery -d delivery --no-owner --exit-on-error < backups/td03.dump

The dump is 2749 bytes, mode 0600, in backups/ which is ignored by Git. pg_restore --list shows the items table, its
sequence, the primary key and the table data, and its SHA-256 is 88437a25.... The restore target is a separate
labelled container on a new empty volume, with no network and no host port, and the items table did not exist in it
before. The checksum was verified again (OK) before pg_restore, which took 0.17s with exit 0. The restored database
contains exactly the same two records and count as the original (MATCH). The working postgres kept the same
container ID and start time, its records did not change and it accepted connections during the test. Only after
these checks I removed the restore container and its volume, after checking their restore-test label.


#---------- Step 5 — Three distinct claims ----------#

Evidence (step5/): checkpoint.txt
Private reachability: postgres and delivery-api are the only members of td03-private (internal bridge), a peer on
this network resolves postgres and delivery-api by name and gets /readyz 200 ready, a peer outside cannot resolve
them, and PortBindings is {} for both containers, so nothing is reachable from the host or the network.
Persistence: the same SQL row and API item are read back after both containers were removed and recreated with new
IDs, because the data is in the named volume docker-delivery_pgdata.
Recovery: the dump is checked (non-empty, listed, SHA-256 verified before use) and restored in 0.17s into a separate
empty volume, where the same two records are found.
Limit: this backup only proves the recovery of the records captured at dump time. Rows written after the dump are not
in it, the dump is on the same machine as the database, and there is no schedule or offsite copy, so it is not a
complete disaster recovery plan. The password stays in secrets/ and the dump in backups/, both ignored by Git, and
neither appears in the evidence.

--- Failed or blocked checks (step 5) ---

1. The 0.17s only measures pg_restore itself. The full recovery (creating the volume, starting PostgreSQL, restoring
and checking) took a few more seconds, mostly the first-start initialisation of the new database.


#---------- Live checkpoint ----------#

Evidence (step5/): engine-restart.txt, checkpoint-final.txt
Before the checkpoint, Docker Desktop had stopped: all containers were "Exited (255)", so the engine stopped without a
clean shutdown. I started it again and ran scripts/td03-run.sh, which created new containers. PostgreSQL logged "was
not properly shut down; automatic recovery in progress" then "ready", and both markers were still there: the volume
also survives an unclean stop, thanks to PostgreSQL's write-ahead log. In the final checkpoint, PortBindings is {} for
both services and curl from the host on 5432 and 8000 is refused. A peer on td03-private resolves postgres and
delivery-api and gets /readyz 200, a peer outside cannot resolve them. The SQL row and the API item are the same as in
step 3 and as in the restored copy of step 4. The dump checksum is OK and the listing shows the items table and data.
The working postgres kept the same container during the restore test, and no restore object is left. The password and
the dump are not tracked by Git and do not appear in the evidence.

--- Failed or blocked checks (checkpoint) ---

1. The engine is Docker 28.0.4, while versions.env expects 29.7.2. Every TD03 check passed on 28.0.4, but this is not
the version frozen by the course.
