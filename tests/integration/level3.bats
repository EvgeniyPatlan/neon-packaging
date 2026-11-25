#!/usr/bin/env bats
# Runs verification level 3 (images via upstream docker-compose) on the build
# dir with images (pg 17). A second run with host port 9898 held must fail the
# `ports` case and leave no compose containers.

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  B="${LEVEL3_IT_BUILDDIR:-$ROOT/build/it-neon}"
  compgen -G "$B/images/neon_*.tar.zst" >/dev/null ||
    skip "no images in $B/images; run the images stage first"
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/level3.XXXXXX")"
  export ROOT B OUT BUILD_ID=test
  local rc=0
  "$ROOT/tests/level3-images.sh" "$B" 17 >&3 2>&1 || rc=$?
  echo "$rc" >"$OUT/rc"
  cp "$B/test-results/level3.xml" "$OUT/level3.xml" 2>/dev/null || true
}

teardown_file() { rm -rf "$OUT"; }

@test "level3 on pg 17 exits 0 and writes JUnit XML without failures" {
  [ "$(cat "$OUT/rc")" -eq 0 ]
  [ -s "$OUT/level3.xml" ]
  grep -q 'failures="0"' "$OUT/level3.xml"
  grep -q 'skipped="0"' "$OUT/level3.xml"
}

@test "ports, v17:up, v17:write-read and v17:extension pass" {
  local c
  for c in ports v17:up v17:write-read v17:extension; do
    run grep -A1 "name=\"$c\"" "$OUT/level3.xml"
    [ "$status" -eq 0 ]
    [[ "$output" != *"<failure"* && "$output" != *"<skipped"* ]]
  done
}

@test "a passing run leaves no compose containers behind" {
  [ -z "$(docker ps -aq --filter label=com.docker.compose.project=neonpkg-test-17)" ]
}

@test "a busy host port fails the ports case, exit 1, nothing left running" {
  local holder="neonpkg-l3-port-holder-$$"
  docker run -d --rm --name "$holder" --network host --entrypoint nc \
    neon-packaging-tools:latest -l 9898 >/dev/null
  run "$ROOT/tests/level3-images.sh" "$B" 17
  docker rm -f "$holder" >/dev/null 2>&1 || true
  [ "$status" -eq 1 ]
  [[ "$output" == *9898* ]]
  run grep -A1 'name="ports"' "$B/test-results/level3.xml"
  [[ "$output" == *"<failure"* && "$output" == *9898* ]]
  [ -z "$(docker ps -aq --filter label=com.docker.compose.project=neonpkg-test-17)" ]
}

@test "a missing images dir still writes an XML with a failed setup case; stale XML is removed" {
  local d="$OUT/early"
  mkdir -p "$d/test-results"
  echo stale >"$d/test-results/level3.xml"
  run "$ROOT/tests/level3-images.sh" "$d" 17
  [ "$status" -eq 1 ]
  if grep -q stale "$d/test-results/level3.xml"; then false; fi
  run grep -A1 'name="setup"' "$d/test-results/level3.xml"
  [[ "$output" == *"<failure"* && "$output" == *"no images dir"* ]]
}
