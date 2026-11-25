#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURES="$BATS_TEST_DIRNAME/fixtures"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  # shellcheck source=../../common/common-functions.sh
  source "$ROOT/common/common-functions.sh"
  T="$(mktemp -d "${TMPDIR:-/tmp}/cf.XXXXXX")"
}

teardown() { rm -rf "$T"; }

@test "deb_version formats epoch/version/release/codename" {
  run deb_version "17.5+neon8475" 1 trixie
  [ "$status" -eq 0 ]
  [ "$output" = "1:17.5+neon8475-1.trixie" ]
}

@test "neon_upstream_version" {
  run neon_upstream_version 8475
  [ "$output" = "0.8475" ]
}

@test "pg_upstream_version" {
  run pg_upstream_version 17.5 8475
  [ "$output" = "17.5+neon8475" ]
}

@test "get_system reads codename from os-release" {
  OS_RELEASE_FILE="$FIXTURES/os-release-trixie" get_system
  [ "$OS_NAME" = trixie ]
  [ -n "$ARCH" ]
}

@test "parse_builder_args sets variables and defaults" {
  parse_builder_args --builddir=/tmp/b --pg_major=17 --get_sources=1
  [ "$WORKDIR" = /tmp/b ]
  [ "$PG_MAJOR" = 17 ]
  [ "$SOURCE" = 1 ]
  [ "$SDEB" = 0 ]
  [ "$DEB" = 0 ]
  [ "$INSTALL" = 0 ]
  [ "$BRANCH" = main ]
  [ "$REPO" = "$NEON_REPO" ]
}

@test "parse_builder_args rejects relative builddir" {
  run parse_builder_args --builddir=rel
  [ "$status" -eq 2 ]
  [[ "$output" == *absolute* ]]
}

@test "parse_builder_args rejects missing builddir" {
  run parse_builder_args --pg_major=17
  [ "$status" -eq 2 ]
}

@test "parse_builder_args rejects bad pg_major" {
  run parse_builder_args --builddir=/tmp/b --pg_major=13
  [ "$status" -eq 2 ]
}

@test "parse_builder_args rejects unknown option" {
  run parse_builder_args --builddir=/tmp/b --bogus=1
  [ "$status" -eq 2 ]
}

@test "parse_builder_args --help exits 0 with usage" {
  run parse_builder_args --help
  [ "$status" -eq 0 ]
  [[ "$output" == *Usage* ]]
}

@test "prop_set replaces, prop_get reads, missing key fails" {
  f="$T/p.properties"
  prop_set "$f" K v1
  prop_set "$f" K v2
  prop_set "$f" OTHER x
  [ "$(prop_get "$f" K)" = v2 ]
  [ "$(grep -c '^K=' "$f")" -eq 1 ]
  run prop_get "$f" MISSING
  [ "$status" -eq 1 ]
}

@test "inputs_hash is stable and input-sensitive" {
  h1="$(inputs_hash a b)"
  h2="$(inputs_hash a b)"
  h3="$(inputs_hash a c)"
  [ "$h1" = "$h2" ]
  [ "$h1" != "$h3" ]
  [ "${#h1}" -eq 64 ]
}

@test "inputs_hash uses file contents" {
  echo one > "$T/f"
  h1="$(inputs_hash "$T/f")"
  echo two > "$T/f"
  [ "$h1" != "$(inputs_hash "$T/f")" ]
}

@test "stage stamps track hash and outputs" {
  out="$T/out.txt"; echo x > "$out"
  stage_mark_done "$T/stamps" s h "$out"
  stage_is_current "$T/stamps" s h
  run stage_is_current "$T/stamps" s other
  [ "$status" -eq 1 ]
  rm "$out"
  run stage_is_current "$T/stamps" s h
  [ "$status" -eq 1 ]
  run stage_is_current "$T/stamps" nostage h
  [ "$status" -eq 1 ]
}

@test "render_template substitutes contents and file names" {
  mkdir -p "$T/src/sub"
  echo 'opt/neon/v@PG_MAJOR@' > "$T/src/__PG_MAJOR__.install"
  echo 'x @PG_MAJOR@ y' > "$T/src/sub/plain"
  render_template "$T/src" "$T/dest" PG_MAJOR=17
  [ -f "$T/dest/17.install" ]
  [ "$(cat "$T/dest/17.install")" = "opt/neon/v17" ]
  [ "$(cat "$T/dest/sub/plain")" = "x 17 y" ]
}

@test "refresh_local_repo indexes debs" {
  pkg="$T/pkg"; mkdir -p "$pkg/DEBIAN" "$T/debs"
  cat > "$pkg/DEBIAN/control" <<CTL
Package: neon-test
Version: 1.0
Architecture: all
Maintainer: T <t@localhost>
Description: test package
CTL
  dpkg-deb --build "$pkg" "$T/debs/neon-test_1.0_all.deb" >/dev/null
  refresh_local_repo "$T/debs" "$T/repo"
  [ -f "$T/repo/Packages.gz" ]
  zcat "$T/repo/Packages.gz" | grep -q '^Package: neon-test'
}

@test "versions.sh honours environment override" {
  NEON_BRANCH=feature-x bash -c "source '$ROOT/common/versions.sh'; [ \"\$NEON_BRANCH\" = feature-x ]"
}

@test "versions.sh defaults and digests" {
  [ "$PG_MAJORS" = "14 15 16 17" ]
  [ "$RUST_VERSION" = 1.88.0 ]
  [[ "$DEBIAN_IMAGE" == debian:trixie@sha256:* ]]
  [[ "$DEBIAN_SLIM_IMAGE" == debian:trixie-slim@sha256:* ]]
  [ "$IMAGE_PREFIX" = neon-packaging ]
}

@test "sourcing common-functions.sh is silent under strict mode" {
  run bash -c "set -euo pipefail; source '$ROOT/common/versions.sh'; source '$ROOT/common/common-functions.sh'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "stage_mark_done with no outputs is safe under strict mode" {
  run bash -c "set -euo pipefail; source '$ROOT/common/versions.sh'; source '$ROOT/common/common-functions.sh'; stage_mark_done '$T/st' a h; stage_is_current '$T/st' a h"
  [ "$status" -eq 0 ]
}

@test "parse_builder_args accepts --ref_sha and defaults it to empty" {
  parse_builder_args --builddir=/tmp/b
  [ -z "$REF_SHA" ]
  parse_builder_args --builddir=/tmp/b --branch=main --ref_sha=0123456789abcdef0123456789abcdef01234567
  [ "$BRANCH" = main ]
  [ "$REF_SHA" = 0123456789abcdef0123456789abcdef01234567 ]
}

@test "parse_builder_args rejects a malformed --ref_sha" {
  run parse_builder_args --builddir=/tmp/b --ref_sha=notasha
  [ "$status" -eq 2 ]
}

@test "refresh_local_repo keeps debs that exist only in repo/" {
  mkdir -p "$T/deb" "$T/repo"
  echo a >"$T/deb/a_1_amd64.deb"
  echo d >"$T/repo/dev-only_1_amd64.deb"
  apt-ftparchive() { :; }
  gzip() { :; }
  refresh_local_repo "$T/deb" "$T/repo"
  [ -e "$T/repo/dev-only_1_amd64.deb" ]
  [ -e "$T/repo/a_1_amd64.deb" ]
}

@test "prune_repo_to_match does nothing when the deb dir is missing" {
  mkdir -p "$T/repo"
  echo d >"$T/repo/x_1_amd64.deb"
  run prune_repo_to_match "$T/nodeb" "$T/repo"
  [ "$status" -eq 0 ]
  [ -e "$T/repo/x_1_amd64.deb" ]
}

@test "versions.sh pins the extension release and yq" {
  [ "$DEB_RELEASE_EXT" = 1 ]
  [ "$YQ_VERSION" = v4.44.3 ]
  [[ "$YQ_SHA256" =~ ^[0-9a-f]{64}$ ]]
  YQ_VERSION=v9 bash -c "source '$ROOT/common/versions.sh'; [ \"\$YQ_VERSION\" = v9 ]"
}

@test "builder and tools Dockerfiles install yq verified by sha256" {
  local f
  for f in docker/builder/Dockerfile docker/tools/Dockerfile; do
    grep -q '^ARG YQ_VERSION' "$ROOT/$f"
    grep -q '^ARG YQ_SHA256' "$ROOT/$f"
    grep -q 'sha256sum -c' "$ROOT/$f"
    grep -q '/usr/local/bin/yq' "$ROOT/$f"
  done
}

@test "Makefile passes the yq pins from versions.sh to the tools image" {
  grep -q -- '--build-arg YQ_VERSION' "$ROOT/Makefile"
  grep -q -- '--build-arg YQ_SHA256' "$ROOT/Makefile"
  grep -q 'common/versions.sh' "$ROOT/Makefile"
}

@test "build_builder_image passes the yq build args" {
  docker() { printf '%s\n' "$*" >"$T/docker.args"; }
  build_builder_image
  grep -q -- "--build-arg YQ_VERSION=$YQ_VERSION" "$T/docker.args"
  grep -q -- "--build-arg YQ_SHA256=$YQ_SHA256" "$T/docker.args"
}

@test "parse_builder_args accepts --name and defaults EXT_NAME to empty" {
  parse_builder_args --builddir=/b
  [ -z "$EXT_NAME" ]
  parse_builder_args --builddir=/b --name=pg_cron
  [ "$EXT_NAME" = pg_cron ]
}

@test "parse_builder_args rejects a malformed --name" {
  local n
  for n in 'bad name' 'Upper' '-lead' '_lead' 'a/b' ''; do
    run parse_builder_args --builddir=/b "--name=$n"
    [ "$status" -eq 2 ]
  done
}

@test "builder_usage documents --name" {
  run builder_usage
  [[ "$output" == *--name=* ]]
}
