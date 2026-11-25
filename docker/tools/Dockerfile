FROM debian:trixie
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      bats shellcheck git jq apt-utils dpkg-dev docker-cli docker-buildx docker-compose zstd netcat-openbsd ca-certificates curl \
 && apt-get clean

# yq is verified against the sha256 pinned in versions.sh.
ARG YQ_VERSION
ARG YQ_SHA256
RUN test -n "${YQ_VERSION}" && test -n "${YQ_SHA256}" \
 && curl -fsSL -o /usr/local/bin/yq \
      "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_amd64" \
 && echo "${YQ_SHA256}  /usr/local/bin/yq" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/yq
