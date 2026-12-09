#!/usr/bin/env bats
# Runs verification level 2 (neon_local stack) on the build dir produced by
# the neon integration test, for pg 17. Nothing is rebuilt; the build dir's
# repo/ is only read. A second run asks for a major that has no debs and must
# fail with the XML still written.

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  B="${LEVEL2_IT_BUILDDIR:-$ROOT/build/it-neon}"
  compgen -G "$B/repo/neon-local-tools_*.deb" >/dev/null ||
    skip "no debs in $B/repo; run tests/integration/neon.bats first"
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/level2.XXXXXX")"
  export ROOT B OUT
  local rc=0
  "$ROOT/tests/level2-stack.sh" "$B" 17 >&3 2>&1 || rc=$?
  echo "$rc" >"$OUT/rc"
  cp "$B/test-results/level2.xml" "$OUT/level2.xml" 2>/dev/null || true
}

teardown_file() { rm -rf "$OUT"; }

@test "level2 on pg 17 exits 0 and writes JUnit XML without failures" {
  [ "$(cat "$OUT/rc")" -eq 0 ]
  [ -s "$OUT/level2.xml" ]
  grep -q 'failures="0"' "$OUT/level2.xml"
  grep -q 'skipped="0"' "$OUT/level2.xml"
}

@test "v17:branch-read passes" {
  run grep -A1 'name="v17:branch-read"' "$OUT/level2.xml"
  [ "$status" -eq 0 ]
  [[ "$output" != *"<failure"* && "$output" != *"<skipped"* ]]
}

@test "every v17 step and the stack init/start/stop are reported" {
  local c
  for c in install stack:init stack:start v17:tenant-create v17:endpoint-create \
    v17:endpoint-start v17:write v17:branch v17:branch-endpoint-create \
    v17:branch-endpoint-start v17:branch-read v17:restart-read v17:vm-check v17:endpoint-stop stack:stop; do
    grep -q "name=\"$c\"" "$OUT/level2.xml"
  done
}

@test "a passing run leaves no level2 logs behind" {
  [ ! -e "$B/logs/level2" ] || [ -z "$(ls -A "$B/logs/level2")" ]
}

@test "a major without debs fails the run, still writes the XML" {
  local copy="$OUT/copy"
  mkdir -p "$copy"
  ln -s "$B/repo" "$copy/repo"
  run "$ROOT/tests/level2-stack.sh" "$copy" 13
  [ "$status" -ne 0 ]
  [ -s "$copy/test-results/level2.xml" ]
  run grep -A1 'name="install"' "$copy/test-results/level2.xml"
  [[ "$output" == *"<failure"* ]]
  # every expected v13 case is reported (as failed or skipped), none vanish
  grep -q 'name="v13:branch-read"' "$copy/test-results/level2.xml"
}

@test "a missing repo dir still writes an XML with a failed setup case; stale XML is removed" {
  local d="$OUT/early2"
  mkdir -p "$d/test-results"
  echo stale >"$d/test-results/level2.xml"
  run "$ROOT/tests/level2-stack.sh" "$d" 17
  [ "$status" -eq 1 ]
  if grep -q stale "$d/test-results/level2.xml"; then false; fi
  run grep -A1 'name="setup"' "$d/test-results/level2.xml"
  [[ "$output" == *"<failure"* && "$output" == *"no repo dir"* ]]
}
