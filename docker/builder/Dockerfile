ARG DEBIAN_IMAGE=debian:trixie
FROM ${DEBIAN_IMAGE}

ARG RUST_VERSION
ENV DEBIAN_FRONTEND=noninteractive \
    RUSTUP_HOME=/opt/rust \
    CARGO_HOME=/opt/cargo \
    PATH=/opt/cargo/bin:$PATH

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential devscripts debhelper dh-exec equivs fakeroot lintian \
      apt-utils lsb-release git jq wget curl ca-certificates zstd clang \
      libclang-dev pkg-config protobuf-compiler \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

# rustup-init is verified against the sha256 published next to it.
RUN test -n "${RUST_VERSION}" \
 && base=https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu \
 && cd /tmp \
 && curl -fsSL -o rustup-init "$base/rustup-init" \
 && curl -fsSL -o rustup-init.sha256 "$base/rustup-init.sha256" \
 && echo "$(cut -d' ' -f1 rustup-init.sha256)  rustup-init" | sha256sum -c - \
 && chmod +x rustup-init \
 && ./rustup-init -y --no-modify-path --profile minimal \
      --default-toolchain "${RUST_VERSION}" \
 && rustup component add rustfmt clippy \
 && rm -f rustup-init rustup-init.sha256 \
 && chmod -R a+rX /opt/rust /opt/cargo

# yq is verified against the sha256 pinned in versions.sh.
ARG YQ_VERSION
ARG YQ_SHA256
RUN test -n "${YQ_VERSION}" && test -n "${YQ_SHA256}" \
 && curl -fsSL -o /usr/local/bin/yq \
      "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_amd64" \
 && echo "${YQ_SHA256}  /usr/local/bin/yq" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/yq

WORKDIR /build
