FROM debian:trixie
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      bats shellcheck git jq apt-utils dpkg-dev docker.io zstd netcat-openbsd ca-certificates \
 && apt-get clean
