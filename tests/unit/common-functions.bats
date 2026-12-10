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
  [ "$BRANCH" = neon-packaging-v0.5.0 ]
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
  [ "$PG_MAJORS" = "14 15 16 17 18 19" ]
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

# mkbin DIR PACKAGE VERSION -> a real binary deb in DIR
mkbin() {
  local pkg="$T/pkg-$2"
  mkdir -p "$pkg/DEBIAN" "$1"
  printf 'Package: %s\nVersion: %s\nArchitecture: all\nMaintainer: T <t@localhost>\nDescription: test\n' \
    "$2" "$3" >"$pkg/DEBIAN/control"
  dpkg-deb --build "$pkg" "$1/${2}_${3#*:}_all.deb" >/dev/null
}

# mksrc DIR SOURCE VERSION BINARY... -> SOURCE_VERSION.dsc listing a real orig
# and debian tarball in DIR (Binary: folded over two lines when there are several)
mksrc() {
  local dir="$1" src="$2" ver="$3" up f
  shift 3
  up="${ver%-*}"
  mkdir -p "$dir"
  echo "orig $src" >"$dir/${src}_${up}.orig.tar.gz"
  echo "deb $src" >"$dir/${src}_${ver}.debian.tar.xz"
  {
    printf 'Format: 3.0 (quilt)\nSource: %s\n' "$src"
    if (($# > 1)); then printf 'Binary: %s,\n %s\n' "$1" "${*:2}"; else printf 'Binary: %s\n' "$1"; fi
    printf 'Architecture: any\nVersion: %s\n' "$ver"
    printf 'Maintainer: T <t@localhost>\nFiles:\n'
    for f in "${src}_${up}.orig.tar.gz" "${src}_${ver}.debian.tar.xz"; do
      printf ' %s %s %s\n' "$(md5sum <"$dir/$f" | cut -d' ' -f1)" "$(stat -c %s "$dir/$f")" "$f"
    done
  } >"$dir/${src}_${ver}.dsc"
}

@test "refresh_local_repo publishes the source package of each shipped binary" {
  mkbin "$T/deb" neon-tools 1:0.5-1.trixie
  mkbin "$T/deb" neon-other 1:0.5-1.trixie
  mksrc "$T/source_deb" neon 0.5-1 neon-other neon-tools
  refresh_local_repo "$T/deb" "$T/repo"
  [ -f "$T/repo/neon_0.5-1.dsc" ]
  [ -f "$T/repo/neon_0.5.orig.tar.gz" ]
  [ -f "$T/repo/neon_0.5-1.debian.tar.xz" ]
  zcat "$T/repo/Sources.gz" | grep -q '^Package: neon$'
}

@test "refresh_local_repo defaults the source dir to source_deb next to the deb dir, or takes one" {
  mkbin "$T/b/deb" neon-tools 0.5-1.trixie
  mksrc "$T/elsewhere" neon 0.5-1 neon-tools
  refresh_local_repo "$T/b/deb" "$T/b/repo" 2>/dev/null
  [ ! -e "$T/b/repo/neon_0.5-1.dsc" ]
  refresh_local_repo "$T/b/deb" "$T/b/repo" "$T/elsewhere"
  [ -f "$T/b/repo/neon_0.5-1.dsc" ]
}

@test "refresh_local_repo leaves out and prunes source packages no shipped binary comes from" {
  mkbin "$T/deb" neon-tools 1:0.5-1.trixie
  mksrc "$T/source_deb" neon 0.5-1 neon-tools
  mksrc "$T/source_deb" dropped 2.0-1 dropped-bin
  mksrc "$T/repo" gone 3.0-1 gone-bin
  refresh_local_repo "$T/deb" "$T/repo"
  [ -f "$T/repo/neon_0.5-1.dsc" ]
  [ ! -e "$T/repo/dropped_2.0-1.dsc" ]
  [ ! -e "$T/repo/dropped_2.0.orig.tar.gz" ]
  [ ! -e "$T/repo/gone_3.0-1.dsc" ]
  [ ! -e "$T/repo/gone_3.0.orig.tar.gz" ]
  [ ! -e "$T/repo/gone_3.0-1.debian.tar.xz" ]
  ! zcat "$T/repo/Sources.gz" | grep -q '^Package: \(dropped\|gone\)$'
}

@test "refresh_local_repo skips a source package whose version is not the binary's" {
  mkbin "$T/deb" neon-tools 1:0.5-10.trixie
  mksrc "$T/source_deb" neon 0.5-1 neon-tools
  run refresh_local_repo "$T/deb" "$T/repo"
  [ "$status" -eq 0 ]
  [ ! -e "$T/repo/neon_0.5-1.dsc" ]
  [[ "$output" == *"no source package for neon-tools 1:0.5-10.trixie"* ]]
}

@test "refresh_local_repo warns per version of a binary, not per binary" {
  mkbin "$T/deb" neon-tools 1:0.4-1.trixie
  mkbin "$T/deb" neon-tools 1:0.5-1.trixie
  mksrc "$T/source_deb" neon 0.5-1 neon-tools
  run refresh_local_repo "$T/deb" "$T/repo"
  [ "$status" -eq 0 ]
  [ -f "$T/repo/neon_0.5-1.dsc" ]
  [[ "$output" == *"no source package for neon-tools 1:0.4-1.trixie"* ]]
  [[ "$output" != *"no source package for neon-tools 1:0.5-1.trixie"* ]]
}

@test "refresh_local_repo keeps the repo's source package of a repo-only binary" {
  mkbin "$T/repo" hand-dev 1.0-1.trixie
  mksrc "$T/repo" hand 1.0-1 hand-dev
  mkdir -p "$T/deb"
  run refresh_local_repo "$T/deb" "$T/repo"
  [ "$status" -eq 0 ]
  [ -f "$T/repo/hand_1.0-1.dsc" ]
  [ -f "$T/repo/hand_1.0.orig.tar.gz" ]
  [[ "$output" != *"no source package"* ]]
}

@test "refresh_local_repo fails when a dsc lists a file that is missing" {
  mkbin "$T/deb" neon-tools 0.5-1.trixie
  mksrc "$T/source_deb" neon 0.5-1 neon-tools
  rm "$T/source_deb/neon_0.5.orig.tar.gz"
  run refresh_local_repo "$T/deb" "$T/repo"
  [ "$status" -ne 0 ]
}

@test "refresh_local_repo fails and keeps the repo's sources when the Packages index fails" {
  mkbin "$T/deb" neon-tools 0.5-1.trixie
  mksrc "$T/source_deb" neon 0.5-1 neon-tools
  refresh_local_repo "$T/deb" "$T/repo"
  apt-ftparchive() { [[ "$1" != packages ]]; }
  run refresh_local_repo "$T/deb" "$T/repo"
  [ "$status" -ne 0 ]
  [ -f "$T/repo/neon_0.5-1.dsc" ]
}
