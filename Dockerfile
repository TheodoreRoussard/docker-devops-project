# syntax=docker/dockerfile:1.7

# Frozen by the semester version manifest. Students may override this build
# argument only with another instructor-approved digest.
ARG PYTHON_IMAGE=python:3.12-slim@sha256:44ff437bba879d4941b710a369a8f19266aea34b29002807f0c487fabc9eec9b

FROM ${PYTHON_IMAGE} AS builder
ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PYTHONDONTWRITEBYTECODE=1
WORKDIR /build
COPY requirements.txt ./

# Dependencies are installed before any application source is copied, so a
# code change reuses this cached layer. The virtual environment in /opt/venv
# is the single artifact handed to the runtime stage (same path, same base).
# --require-hashes: every download must match a SHA-256 from the lock file.
# --no-deps:        nothing outside the fully resolved lock can be installed.
# --only-binary:    wheels only, so no compiler and no setup.py run at build.
RUN python -m venv /opt/venv \
 && /opt/venv/bin/pip install --require-hashes --no-deps --only-binary=:all: \
      --requirement requirements.txt

# Runtime stage: starts from the same locked base, so the copied virtual
# environment runs on the exact Python it was built for.
FROM ${PYTHON_IMAGE} AS runtime

# Build-time metadata. Defaults match app/config.py; real values are passed
# with --build-arg (GIT_SHA must be the full 40-character commit hash).
ARG APP_VERSION=0.0.0-dev
ARG GIT_SHA=unknown
ARG SOURCE_URL=unknown
LABEL org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.source="${SOURCE_URL}" \
      org.opencontainers.image.revision="${GIT_SHA}"

# ARG values vanish after the build; ENV keeps them so /version reports the
# same version and revision as the labels.
ENV PATH="/opt/venv/bin:${PATH}" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    APP_VERSION="${APP_VERSION}" \
    GIT_SHA="${GIT_SHA}"

# Dedicated unprivileged identity: no home, no login shell.
RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid 10001 --no-create-home \
      --home-dir /nonexistent --shell /usr/sbin/nologin app

# Only the dependency artifact and the supplied API files. Code stays owned
# by root and read-only for the runtime user; permissions are set here so the
# image does not depend on the builder host's umask.
WORKDIR /app
COPY --from=builder /opt/venv /opt/venv
COPY app/ ./app/
COPY wsgi.py gunicorn.conf.py ./
RUN chmod -R u=rwX,go=rX /app

USER 10001:10001

# Documentation only: Gunicorn binds 0.0.0.0:8000 (gunicorn.conf.py). No host
# port is published by the image.
EXPOSE 8000

# docker stop sends SIGTERM. Gunicorn (PID 1) stops accepting connections,
# lets workers finish within graceful_timeout (25 s), then exits. Docker sends
# SIGKILL after its own stop timeout (10 s by default), so callers should
# allow at least 30 s (docker stop --time 30 / Compose stop_grace_period).
STOPSIGNAL SIGTERM

# Liveness only (/healthz does not query PostgreSQL). Bounded: 3 s request
# timeout inside a 5 s probe timeout; unhealthy after 3 consecutive failures.
# The slim base has no curl, so the probe uses the image's own Python.
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=3)"]

# Exec form: Gunicorn is PID 1 and receives SIGTERM directly (no shell).
CMD ["gunicorn", "--config", "/app/gunicorn.conf.py", "wsgi:application"]
