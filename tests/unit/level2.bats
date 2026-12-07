#!/usr/bin/env bats
# Pure helpers of verification level 2 (no docker).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$(mktemp -d "${TMPDIR:-/tmp}/l2.XXXXXX")"
}

teardown() { rm -rf "$T"; }

load_host() { source "$ROOT/tests/level2-stack.sh"; }
load_container() { source "$ROOT/tests/lib/level2-container.sh"; }

@test "normalize_majors accepts spaces and commas, sorts and dedups" {
  load_host
  [ "$(normalize_majors '17,14 17')" = "14 17" ]
  [ "$(normalize_majors '16')" = "16" ]
}

@test "normalize_majors rejects non-numeric majors" {
  load_host
  run normalize_majors '17,abc'
  [ "$status" -ne 0 ]
}

@test "level2_ports gives distinct non-overlapping ports per major" {
  load_container
  local all="" nn
  for nn in 14 15 16 17 18; do all+=" $(level2_ports "$nn")"; done
  [ "$(tr ' ' '\n' <<<"$all" | grep -c .)" -eq 30 ]
  [ "$(tr ' ' '\n' <<<"$all" | grep . | sort -u | wc -l)" -eq 30 ]
}

@test "expected cases cover the stack and every step per major" {
  load_container
  run expected_cases "14 17"
  [[ "$output" == install$'\n'stack:init$'\n'stack:start$'\n'* ]]
  [[ "$output" == *$'\n'v14:branch-read$'\n'* ]]
  [[ "$output" == *$'\n'v17:endpoint-stop$'\n'stack:stop ]]
  [ "$(grep -c '^v17:' <<<"$output")" -eq 9 ]
}

@test "step reports pass, then fail, then skips the rest of the chain" {
  load_container
  CHAIN_FAILED="" ANY_FAILED=0
  run_steps() {
    step a true
    step b sh -c 'echo boom; exit 4'
    step c true
  }
  run run_steps
  [[ "$output" == *$'@@CASE@@\ta\tpass\t'* ]]
  [[ "$output" == *$'@@CASE@@\tb\tfail\t'*boom* ]]
  [[ "$output" == *$'@@CASE@@\tc\tskip\t'*"after b failed"* ]]
}

@test "step records any failure for the log copy" {
  load_container
  CHAIN_FAILED="" ANY_FAILED=0
  step b false >/dev/null
  [ "$ANY_FAILED" -eq 1 ]
  [ "$CHAIN_FAILED" = b ]
}

@test "collect_logs copies .log files with their relative paths and chowns them" {
  load_container
  mkdir -p "$T/neon/pageserver_1" "$T/neon/endpoints/ep-17" "$T/out"
  echo ps >"$T/neon/pageserver_1/pageserver.log"
  echo ep >"$T/neon/endpoints/ep-17/compute.log"
  echo no >"$T/neon/endpoints/ep-17/postgresql.conf"
  HOST_UID="$(id -u)" HOST_GID="$(id -g)" collect_logs "$T/neon" "$T/out"
  [ "$(cat "$T/out/pageserver_1/pageserver.log")" = ps ]
  [ "$(cat "$T/out/endpoints/ep-17/compute.log")" = ep ]
  [ ! -e "$T/out/endpoints/ep-17/postgresql.conf" ]
}

@test "collect_logs on a missing repo dir writes a note instead of failing" {
  load_container
  mkdir -p "$T/out"
  collect_logs "$T/nope" "$T/out"
  grep -q "no neon repo dir" "$T/out/README"
}
