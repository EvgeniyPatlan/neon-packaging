#!/usr/bin/env bash
# Pinned values and defaults for the Neon packaging pipeline.
# Every variable can be overridden from the environment.

: "${NEON_REPO:=https://github.com/EvgeniyPatlan/neon.git}"
: "${NEON_BRANCH:=main}"
: "${IMAGE_PREFIX:=neon-packaging}"
: "${DEB_RELEASE_NEON:=1}"
: "${DEB_RELEASE_PG:=1}"
: "${MAINTAINER:=Neon Packaging <neon-packaging@localhost>}"

: "${PG_MAJORS:=14 15 16 17}"
: "${RUST_VERSION:=1.88.0}"
: "${PG_SUBMODULE_URL:=https://github.com/neondatabase/postgres.git}"

# Base images pinned by manifest-list digest (resolved 2026-11-25).
: "${DEBIAN_IMAGE:=debian:trixie@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2}"
: "${DEBIAN_SLIM_IMAGE:=debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0}"

export NEON_REPO NEON_BRANCH IMAGE_PREFIX DEB_RELEASE_NEON DEB_RELEASE_PG MAINTAINER
export PG_MAJORS RUST_VERSION PG_SUBMODULE_URL DEBIAN_IMAGE DEBIAN_SLIM_IMAGE
