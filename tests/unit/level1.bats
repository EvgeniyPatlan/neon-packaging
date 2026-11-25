#!/usr/bin/env bats
# Drives the level 1 case logic with stub commands (no docker).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$(mktemp -d "${TMPDIR:-/tmp}/l1.XXXXXX")"
  mkdir -p "$T/bin" "$T/repo"
  : >"$T/repo/a_1_amd64.deb"
  printf '# c\nsuppressed-tag\n' >"$T/suppress.tags"
}

teardown() { rm -rf "$T"; }

# stub_lintian RC [OUTPUT]
stub_lintian() {
  printf '#!/bin/sh\n[ -n "%s" ] && echo "%s"\nexit %s\n' "${2:-}" "${2:-}" "$1" >"$T/bin/lintian"
  chmod +x "$T/bin/lintian"
}

run_lintian_case() {
  PATH="$T/bin:$PATH" LEVEL1_REPO="$T/repo" LEVEL1_SUPPRESS="$T/suppress.tags" \
    run "$ROOT/tests/lib/level1-container.sh" lintian
}

@test "lintian exiting 127 with no output is a failure, not a pass" {
  stub_lintian 127
  run_lintian_case
  [[ "$output" == *"lintian:a_1_amd64.deb"$'\t'fail$'\t'* ]]
  [[ "$output" == *"exited 127"* ]]
}

@test "lintian killed (137) is a failure" {
  stub_lintian 137
  run_lintian_case
  [[ "$output" == *$'\t'fail$'\t'*"exited 137"* ]]
}

@test "lintian exit 2 without an E: line is a failure" {
  stub_lintian 2 "x is not a readable file"
  run_lintian_case
  [[ "$output" == *$'\t'fail$'\t'*"without any E: tag"* ]]
}

@test "lintian clean run passes" {
  stub_lintian 0
  run_lintian_case
  [[ "$output" == *"lintian:a_1_amd64.deb"$'\t'pass$'\t'* ]]
}

@test "lintian E: with a suppressed tag passes, with another tag fails" {
  stub_lintian 2 "E: a: suppressed-tag [x]"
  run_lintian_case
  [[ "$output" == *$'\t'pass$'\t'* ]]
  stub_lintian 2 "E: a: real-problem [x]"
  run_lintian_case
  [[ "$output" == *$'\t'fail$'\t'*"real-problem"* ]]
}

# Loads run_group with a throwaway suite.
load_host() {
  source "$ROOT/tests/level1-packages.sh"
  LOG_DIR="$T"
  junit_begin t
}

@test "run_group fails an expected case a truncated container never reported" {
  load_host
  fake() { printf '@@CASE@@\tone\tpass\t\n'; }
  run_group g $'one\ntwo' fake
  [ "$JUNIT_TESTS" -eq 2 ]
  [ "$JUNIT_FAILURES" -eq 1 ]
  [[ "$JUNIT_BODY" == *'name="two"'*"not reported"* ]]
}

@test "run_group fails when the container exits non-zero even after reporting cases" {
  load_host
  fake() { printf '@@CASE@@\tone\tpass\t\n'; return 3; }
  run_group g one fake
  [ "$JUNIT_FAILURES" -eq 1 ]
  [[ "$JUNIT_BODY" == *'name="container:g"'* ]]
}

@test "run_group is quiet when everything expected is reported and exit is 0" {
  load_host
  fake() { printf '@@CASE@@\tone\tpass\t\n@@CASE@@\ttwo\tpass\t\n'; }
  run_group g $'one\ntwo' fake
  [ "$JUNIT_TESTS" -eq 2 ]
  [ "$JUNIT_FAILURES" -eq 0 ]
}
