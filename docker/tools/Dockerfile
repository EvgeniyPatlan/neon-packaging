FROM debian:trixie
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      bats shellcheck git jq apt-utils dpkg-dev docker-cli docker-buildx docker-compose zstd netcat-openbsd ca-certificates \
 && apt-get clean
