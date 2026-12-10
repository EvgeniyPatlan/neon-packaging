#!/usr/bin/env bash
# Pinned values and defaults for the Neon packaging pipeline.
# Every variable can be overridden from the environment.

: "${NEON_REPO:=https://github.com/EvgeniyPatlan/neon.git}"
: "${NEON_BRANCH:=neon-packaging-v0.5.0}"
: "${IMAGE_PREFIX:=neon-packaging}"
: "${DEB_RELEASE_NEON:=1}"
: "${DEB_RELEASE_PG:=1}"
: "${DEB_RELEASE_EXT:=1}"
: "${MAINTAINER:=Evgeniy Patlan <evgeniy.patlan@percona.com>}"

: "${PG_MAJORS:=14 15 16 17 18 19}"
: "${RUST_VERSION:=1.88.0}"

# mikefarah/yq, used inside the builder and tools images only. YQ_SHA256 is
# the SHA-256 of yq_linux_amd64 from the release's `checksums` file (column
# order given by `checksums_hashes_order`).
: "${YQ_VERSION:=v4.44.3}"
: "${YQ_SHA256:=a2c097180dd884a8d50c956ee16a9cec070f30a7947cf4ebf87d5f36213e9ed7}"
: "${PG_SUBMODULE_URL:=https://github.com/EvgeniyPatlan/postgres.git}"

# Base images pinned by manifest-list digest (resolved 2026-11-25).
: "${DEBIAN_IMAGE:=debian:trixie@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2}"
: "${DEBIAN_SLIM_IMAGE:=debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0}"

# Level 3 compose images (tests/level3.d/minio-override.yml), pinned by digest
# (resolved 2026-11-25). Upstream's minio/mc and quay.io minio are not
# pullable any more; bitnamilegacy is an archive, accepted for plan 1.
: "${L3_MINIO_IMAGE:=bitnamilegacy/minio@sha256:451fe6858cb770cc9d0e77ba811ce287420f781c7c1b806a386f6896471a349c}"
: "${L3_MC_IMAGE:=bitnamilegacy/minio-client@sha256:00dcc4e58ada0df45bb7d9ee435af98295f96c27c3c68292ce78ec700a87b511}"
: "${L3_POSTGRES_IMAGE:=postgres@sha256:aaa10f7ba7328b4a221a6c3184d83eef885bd16bf1f6de864757863156b0a4d1}"

# Neon's own CI image, used by tests/neon-checks.sh to run Neon's nextest and
# pytest suites against a source clone. Pinned by manifest-list digest
# (resolved 2026-12-03).
: "${NEON_BUILD_TOOLS_IMAGE:=ghcr.io/neondatabase/build-tools:pinned-bookworm@sha256:07e617fce699ae4d2fd9b6c46ee2583340fbce4a98c4cedccf04f12d30e63a62}"

export NEON_REPO NEON_BRANCH IMAGE_PREFIX DEB_RELEASE_NEON DEB_RELEASE_PG DEB_RELEASE_EXT MAINTAINER
export PG_MAJORS RUST_VERSION YQ_VERSION YQ_SHA256 PG_SUBMODULE_URL DEBIAN_IMAGE DEBIAN_SLIM_IMAGE
export L3_MINIO_IMAGE L3_MC_IMAGE L3_POSTGRES_IMAGE NEON_BUILD_TOOLS_IMAGE
