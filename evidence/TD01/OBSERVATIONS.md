
#---------- Step 3 ----------#

Evidence: inspect.txt, ps-all.txt, top.txt, port.txt, curl-response.txt (first session), ps.txt, logs.txt
Commands used (rewritten from the saved outputs, I did not keep the exact first-session history):
bash scripts/td01-run.sh
docker inspect --format 'id={{.Id}} state={{.State.Status}} image={{.Config.Image}}' td01-web > evidence/TD01/inspect.txt
docker ps -a --filter name=td01-web > evidence/TD01/ps-all.txt
docker top td01-web > evidence/TD01/top.txt
docker port td01-web > evidence/TD01/port.txt
curl -sS -i http://127.0.0.1:8080/ > evidence/TD01/curl-response.txt
docker logs td01-web > evidence/TD01/logs.txt 2>&1

Two containers appear in this TD, because I did the lab in two sessions. inspect.txt, ps-all.txt, top.txt, port.txt
and curl-response.txt were saved on 2026-10-02 around 09:15Z (file times and the curl Date header) from a first
td01-web container, 0a158eac7988... I came back on 2026-11-02: td01-run.sh created a new td01-web, a76eeae04e62...
(ps.txt), and steps 4 and 5 use this second container. Both were created by the same script with the same pinned
image. inspect.txt shows the full reference
nginxinc/nginx-unprivileged:1.29-alpine@sha256:8059701048a6cc7d64e8ab2812a44be70161bfa9ecfc01d69e95b8ff2a648705,
the NGINX_IMAGE of versions.env. docker ps only prints the tag, so inspect is the proof of the digest.

Because I work on a macbook, top shows the emulator in front of the nginx process. 

To prove that a process runs, we look at the outputs of inspect and ps, if the container is running, we should see UP and running in both command outputs. We also see the existing process with top
UID                 PID                 PPID                C                   STIME               TTY                 TIME                CMD
statd               764                 742                 0                   08:41               ?                   00:00:00            /run/rosetta/rosetta /usr/sbin/nginx nginx -g daemon off;
statd               807                 764                 0                   08:41               ?                   00:00:00            /run/rosetta/rosetta /usr/sbin/nginx nginx -g daemon off;
CONTAINER ID   IMAGE                                     COMMAND                  CREATED          STATUS          PORTS                      NAMES
0a158eac7988   nginxinc/nginx-unprivileged:1.29-alpine   "/docker-entrypoint.…"   33 minutes ago   Up 33 minutes   127.0.0.1:8080->8080/tcp   td01-web
The host binding is verifiable with port, we see which port is used and the protocol (TCP here). We know that we have a loopback adress with our connexion being only available on address 127. If we had a wildcard, we would have zeros instead of 127.
8080/tcp -> 127.0.0.1:8080
We see that HTTP request succeed with the following line in the logs and the OK syntax in our curl response
HTTP/1.1 200 OK
172.17.0.1 - - [02/Nov/2026:15:02:15 +0000] "GET / HTTP/1.1" 200 896 "-" "curl/8.7.1" "-"


#---------- Step 4 ----------#

Commands used for save stop start remove recreate in order (+ saving the evidence into a txt for each)

This command was used to save the initial state of our container to compare with later states. 
ORIG_ID=$(docker inspect --format '{{.Id}}' td01-web)
docker ps -a --filter name=td01-web | tee evidence/TD01/step4-1-ps.txt

docker stop td01-web
docker ps -a --filter name=td01-web | tee evidence/TD01/step4-2-ps-stopped.txt
curl -sS -i --max-time 5 http://127.0.0.1:8080/ > evidence/TD01/step4-2-curl-failed.txt 2>&1; echo "curl exit code: $?" >> evidence/TD01/step4-2-curl-failed.txt
cat evidence/TD01/step4-2-curl-failed.txt

docker start td01-web
docker inspect --format 'id={{.Id}} state={{.State.Status}}' td01-web | tee evidence/TD01/step4-3-after-start.txt
echo "original: $ORIG_ID" | tee -a evidence/TD01/step4-3-after-start.txt
curl -sS -i --max-time 5 http://127.0.0.1:8080/ | tee evidence/TD01/step4-3-curl.txt

docker stop td01-web
docker rm td01-web
docker ps -a --filter name=td01-web | tee evidence/TD01/step4-4-ps-removed.txt
docker image ls --digests | tee evidence/TD01/step4-4-images.txt
docker image inspect --format 'image present: {{.Id}}' "$NGINX_IMAGE" | tee -a evidence/TD01/step4-4-images.txt

bash scripts/td01-run.sh
NEW_ID=$(docker inspect --format '{{.Id}}' td01-web)
printf 'original: %s\nnew:      %s\n' "$ORIG_ID" "$NEW_ID" | tee evidence/TD01/step4-5-id-comparison.txt
curl -sS -i --max-time 5 http://127.0.0.1:8080/ | tee evidence/TD01/step4-5-curl.txt


Predictions :
After stop : ID = a76eeae04e62, state = exited, HTTP = Failed, image = available
After restart : ID = a76eeae04e62, state = running, HTTP = OK, image = available
After removing object : ID = null, state = null, HTTP = Failed, image = available
After new object : ID = new, state = running, HTTP = OK, image = available

ID comparison : the ID changed because removing the object and creating a new one allocates a new ID
for our new container, wheras stopping it and restarting doesn't, it keeps the same ID. First comparison is after restarting, and the other after recreating. 
id:       a76eeae04e627e47652f2528be7344acebfbc1ff84ab1d73cd16707d8bc64725
original: a76eeae04e627e47652f2528be7344acebfbc1ff84ab1d73cd16707d8bc64725
original: a76eeae04e627e47652f2528be7344acebfbc1ff84ab1d73cd16707d8bc64725
new:      60373b3a0c39a3d055778ed25813050016a69cf7e01329b9cd99fb75727a242f

Failed checks : 
- The labelled-objects listing of step 4 is in my command list, but its output was not saved: there is no
step4-4-labelled.txt. The label check before removal is saved in step 5 (step5-2-cleanup.txt).
- our checks for curl do not succeed when we stop and delete the container (expected)
curl: (7) Failed to connect to 127.0.0.1 port 8080 after 0 ms: Couldn't connect to server
curl exit code: 7

HTTP results : our HTTP connexion is successful when the container is running and recreated. We can also check connexions with docker logs. 
HTTP/1.1 200 OK
Server: nginx/1.29.8
Date: Mon, 02 Nov 2026 15:34:47 GMT
Content-Type: text/html
Content-Length: 896
Last-Modified: Tue, 07 Apr 2026 12:09:53 GMT
Connection: keep-alive
ETag: "69d4f411-380"
Accept-Ranges: bytes
HTTP/1.1 200 OK
Server: nginx/1.29.8
Date: Mon, 02 Nov 2026 15:48:26 GMT
Content-Type: text/html
Content-Length: 896
Last-Modified: Tue, 07 Apr 2026 12:09:53 GMT
Connection: keep-alive
ETag: "69d4f411-380"
Accept-Ranges: bytes


#---------- Step 5 ----------#

Evidence: step5-1-check.txt, step5-2-cleanup.txt
Pinned image check (step5-1-check.txt, before cleanup): the recreated container 60373b3a0c39 uses exactly the
expected reference nginxinc/nginx-unprivileged:1.29-alpine@sha256:80597010... and the same image ID
sha256:7312fa98... as the expected one, and it answers HTTP/1.1 200 OK. So the recreation used the pinned image, not
another image with the same tag.
Cleanup: I listed the objects with the label course.lab=TD01 (only td01-web), then stopped and removed only td01-web.
The image is still present, and lsof on port 8080 returns exit code 1, which means no process listens on 8080
anymore: the port is free for TD2.

before cleanup
CONTAINER ID   IMAGE                                     COMMAND                  CREATED          STATUS          PORTS                      NAMES
60373b3a0c39   nginxinc/nginx-unprivileged:1.29-alpine   "/docker-entrypoint.…"   43 minutes ago   Up 43 minutes   127.0.0.1:8080->8080/tcp   td01-web

stop + rm
td01-web
td01-web

after cleanup 
CONTAINER ID   IMAGE     COMMAND   CREATED   STATUS    PORTS     NAMES
present: sha256:7312fa98595737958df41e20f21a2880dd9775f455c6bf76e638024dc755d201
lsof exit code: 1