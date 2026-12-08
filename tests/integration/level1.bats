#!/usr/bin/env bats
# Runs verification level 1 on the build dir produced by the neon integration
# test (debs for every major already in repo/, nothing is rebuilt) and on a
# corrupted COPY of its repo. The original repo/ is never modified.

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  B="${LEVEL1_IT_BUILDDIR:-$ROOT/build/it-neon}"
  compgen -G "$B/repo/neon-storage_*.deb" >/dev/null ||
    skip "no debs in $B/repo; run tests/integration/neon.bats first"
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/level1.XXXXXX")"
  export ROOT B OUT
  local rc=0
  "$ROOT/tests/level1-packages.sh" "$B" >&3 2>&1 || rc=$?
  echo "$rc" >"$OUT/rc"
  cp "$B/test-results/level1.xml" "$OUT/level1.xml" 2>/dev/null || true
}

teardown_file() { rm -rf "$OUT"; }

@test "level1 passes on the good build dir and writes JUnit XML" {
  [ "$(cat "$OUT/rc")" -eq 0 ]
  [ -s "$OUT/level1.xml" ]
  grep -q 'failures="0"' "$OUT/level1.xml"
}

@test "level1.xml has at least one case of each kind" {
  local kind
  for kind in lintian install version ldd create-extension; do
    grep -q "<testcase [^>]*name=\"$kind:" "$OUT/level1.xml"
  done
}

@test "every major has version, ldd and create-extension cases" {
  local nn
  for nn in $PG_MAJORS; do
    grep -q "name=\"version:v$nn\"" "$OUT/level1.xml"
    grep -q "name=\"ldd:v$nn\"" "$OUT/level1.xml"
    grep -q "name=\"create-extension:v$nn:neon_utils\"" "$OUT/level1.xml"
    grep -q "name=\"create-extension:v$nn:neon_test_utils\"" "$OUT/level1.xml"
  done
}

@test "a deb with an unsatisfiable dependency fails its install case and the run" {
  local copy="$OUT/copy" tmpdeb="$OUT/bad" f
  mkdir -p "$copy" "$tmpdeb/pkg/DEBIAN"
  # debs are hard-linked (cheap); the index is regenerated as new files, so
  # nothing shared with the original repo is ever written.
  mkdir "$copy/repo"
  cp -al "$B"/repo/*.deb "$copy/repo/" 2>/dev/null || cp -a "$B"/repo/*.deb "$copy/repo/"
  cp "$B"/*.properties "$copy/"
  cat >"$tmpdeb/pkg/DEBIAN/control" <<CTL
Package: neon-bad-dep
Version: 1.0
Architecture: all
Maintainer: Test <test@example.org>
Section: misc
Priority: optional
Depends: does-not-exist
Description: deliberately uninstallable
CTL
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  docker run --rm --user "$(id -u):$(id -g)" -v "$tmpdeb:/w" -v "$copy/repo:/repo" "$(builder_image_tag)" sh -c '
    dpkg-deb --root-owner-group -b /w/pkg /repo/neon-bad-dep_1.0_all.deb >/dev/null &&
    cd /repo && apt-ftparchive packages . >Packages && gzip -kf Packages'
  run "$ROOT/tests/level1-packages.sh" "$copy"
  [ "$status" -eq 1 ]
  f="$copy/test-results/level1.xml"
  [ -s "$f" ]
  # the bad package fails its install case
  run grep -A1 'name="install:neon-bad-dep"' "$f"
  [[ "$output" == *"<failure"* ]]
  run grep -c '<failure' "$f"
  [ "$output" -ge 1 ]
  # the good original repo is untouched
  [ ! -e "$B/repo/neon-bad-dep_1.0_all.deb" ]
}
