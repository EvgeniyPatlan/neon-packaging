#!/usr/bin/env bats
# Real docker: pruning a re-run stage and regenerating repo/Packages in the
# builder image (apt-ftparchive), with the files owned by the host user.

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  # shellcheck source=../../common/common-functions.sh
  source "$ROOT/common/common-functions.sh"
  build_builder_image >&3 2>&1
}

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  mkdir -p "${TMPDIR:-/tmp}"
  T="$(mktemp -d "${TMPDIR:-/tmp}/prune.XXXXXX")"
}

teardown() { rm -rf "$T"; }

mkdeb() {
  local d="$T/mk/$1_$2"
  mkdir -p "$d/DEBIAN" "$T/deb"
  printf 'Package: %s\nVersion: %s\nArchitecture: amd64\nMaintainer: x <x@y>\nDescription: t\n' "$1" "$2" >"$d/DEBIAN/control"
  dpkg-deb --build "$d" "$T/deb/$1_$2_amd64.deb" >/dev/null
}

@test "re-run stage prunes the stale deb from deb/ and repo/ and reindexes in docker" {
  mkdeb neon-storage 0.1-1.trixie
  mkdeb neon-compute-tools 0.1-1.trixie
  mkdir -p "$T/repo" "$T/.stamps" "$T/logs"
  cp "$T"/deb/*.deb "$T/repo/"
  printf '%s\n' oldhash "$T/deb/neon-storage_0.1-1.trixie_amd64.deb" \
    "$T/deb/neon-compute-tools_0.1-1.trixie_amd64.deb" >"$T/.stamps/neon"
  mkdeb neon-storage 0.2-1.trixie
  cp "$T/deb/neon-storage_0.2-1.trixie_amd64.deb" "$T/repo/"

  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"
    stage_neon() { add_output "$BUILDDIR/deb/neon-storage_0.2-1.trixie_amd64.deb"
      add_output "$BUILDDIR/deb/neon-compute-tools_0.1-1.trixie_amd64.deb"; }
    run_stage neon newhash' _ "$ROOT" "$T"
  echo "$output" >&3
  [ "$status" -eq 0 ]

  [ ! -e "$T/deb/neon-storage_0.1-1.trixie_amd64.deb" ]
  [ ! -e "$T/repo/neon-storage_0.1-1.trixie_amd64.deb" ]
  [ -e "$T/deb/neon-storage_0.2-1.trixie_amd64.deb" ]
  [ -e "$T/repo/neon-storage_0.2-1.trixie_amd64.deb" ]
  [ "$(ls "$T/deb")" = "$(ls "$T"/repo | grep '\.deb$')" ]

  # Packages (plain and gz) list exactly the two remaining packages
  [ "$(grep -c '^Package:' "$T/repo/Packages")" -eq 2 ]
  grep -q '^Version: 0.2-1.trixie' "$T/repo/Packages"
  if grep -q '^Version: 0.1-1.trixie' <(grep -A3 'Package: neon-storage' "$T/repo/Packages"); then false; fi
  [ "$(zcat "$T/repo/Packages.gz" | grep -c '^Package:')" -eq 2 ]

  # everything is owned by the host user, not root
  me="$(id -u)"
  [ "$(find "$T" -not -user "$me" | wc -l)" -eq 0 ]
}
