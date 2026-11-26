# syntax=docker/dockerfile:1
# Compute image for one Postgres major, built from the neon .debs. Build
# context: a copy of the flat apt repo as ./repo (see build-all.sh stage_images).
ARG DEBIAN_SLIM_IMAGE=debian:trixie-slim
FROM ${DEBIAN_SLIM_IMAGE}

ARG PG_MAJOR
# The extension packages built for this major (extensions/built-NN.list),
# space separated; empty for none.
ARG EXT_PACKAGES=""
ENV DEBIAN_FRONTEND=noninteractive

# The repo is bind-mounted, so no deb lands in a layer; at most the empty mount
# point is left behind; it is removed in the next step.
RUN --mount=type=bind,source=repo,target=/tmp/repo \
    test -n "${PG_MAJOR}" \
 && echo 'deb [trusted=yes] file:/tmp/repo ./' >/etc/apt/sources.list.d/neon-local.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      "neon-postgresql-${PG_MAJOR}" "neon-postgresql-${PG_MAJOR}-neon" \
      neon-compute-tools locales ca-certificates ${EXT_PACKAGES} \
 && rm -f /etc/apt/sources.list.d/neon-local.list \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*
RUN rm -rf /tmp/repo

RUN sed -i 's/^# *\(en_US.UTF-8 UTF-8\)/\1/' /etc/locale.gen && locale-gen
ENV LANG=en_US.utf8

RUN useradd -d /var/db/postgres -s /bin/bash postgres \
 && mkdir -p /var/db/postgres/compute /var/db/postgres/specs /var/db/postgres/pgbouncer \
      /neon/cache /usr/local/download_extensions /etc/local_proxy \
 && chmod 0777 /neon/cache \
 && chown -R postgres:postgres /var/db/postgres /usr/local/download_extensions /etc/local_proxy

# Binaries on PATH, as upstream's compute image has them. /usr/local/lib must
# stay first in the library search path (upstream compute.sh asserts it).
RUN for f in /opt/neon/v${PG_MAJOR}/bin/* /opt/neon/bin/compute_ctl \
             /opt/neon/bin/local_proxy /opt/neon/bin/fast_import; do \
      ln -s "$f" "/usr/local/bin/${f##*/}"; \
    done \
 && printf '%s\n' /usr/local/lib "/opt/neon/v${PG_MAJOR}/lib" >/etc/ld.so.conf.d/00-neon.conf \
 && ldconfig

USER postgres
ENTRYPOINT ["/usr/local/bin/compute_ctl"]
