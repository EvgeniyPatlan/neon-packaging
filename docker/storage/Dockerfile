# syntax=docker/dockerfile:1
# Storage image built from the neon .debs. Build context: a copy of the flat
# apt repo as ./repo (see build-all.sh stage_images).
ARG DEBIAN_SLIM_IMAGE=debian:trixie-slim
FROM ${DEBIAN_SLIM_IMAGE}

ARG PG_MAJORS="14 15 16 17 18 19"
ENV DEBIAN_FRONTEND=noninteractive

# The repo is bind-mounted, so no deb lands in a layer; at most the empty mount
# point is left behind; it is removed in the next step.
RUN --mount=type=bind,source=repo,target=/tmp/repo \
    echo 'deb [trusted=yes] file:/tmp/repo ./' >/etc/apt/sources.list.d/neon-local.list \
 && apt-get update \
 && pkgs="neon-storage" \
 && for nn in $PG_MAJORS; do pkgs="$pkgs neon-postgresql-$nn neon-postgresql-$nn-walredo"; done \
 && apt-get install -y --no-install-recommends $pkgs \
 && rm -f /etc/apt/sources.list.d/neon-local.list \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*
RUN rm -rf /tmp/repo

# Upstream layout: binaries in /usr/local/bin, Postgres in /usr/local/vNN.
RUN for f in $(dpkg -L neon-storage | grep '^/opt/neon/bin/[^/]*$'); do \
      ln -s "$f" "/usr/local/bin/${f##*/}"; \
    done \
 && for nn in $PG_MAJORS; do ln -s "/opt/neon/v$nn" "/usr/local/v$nn"; done

# The default dummy config of the upstream image, but pointing at /opt/neon.
WORKDIR /data
RUN mkdir -p /data/.neon \
 && echo "id=1234" >/data/.neon/identity.toml \
 && printf '%s\n' \
      "broker_endpoint='http://storage_broker:50051'" \
      "pg_distrib_dir='/opt/neon/'" \
      "listen_pg_addr='0.0.0.0:6400'" \
      "listen_http_addr='0.0.0.0:9898'" \
      "availability_zone='local'" \
    >/data/.neon/pageserver.toml \
 && chown -R neon:neon /data

VOLUME ["/data"]
USER neon
EXPOSE 6400
EXPOSE 9898

CMD ["/opt/neon/bin/pageserver", "-D", "/data/.neon"]
