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
  for nn in 14 15 16 17 18 19; do all+=" $(level2_ports "$nn")"; done
  [ "$(tr ' ' '\n' <<<"$all" | grep -c .)" -eq 36 ]
  [ "$(tr ' ' '\n' <<<"$all" | grep . | sort -u | wc -l)" -eq 36 ]
}

@test "expected cases cover the stack and every step per major" {
  load_container
  run expected_cases "14 17"
  [[ "$output" == install$'\n'stack:init$'\n'stack:start$'\n'* ]]
  [[ "$output" == *$'\n'v14:branch-read$'\n'* ]]
  [[ "$output" == *$'\n'v17:branch-read$'\n'v17:restart-read$'\n'v17:vm-check$'\n'v17:endpoint-stop$'\n'stack:stop ]]
  [ "$(grep -c '^v17:' <<<"$output")" -eq 11 ]
  run expected_cases "14 15 16 17 18 19"
  [ "$(grep -c '^v19:' <<<"$output")" -eq 11 ]
  [[ "$output" == *$'\nv19:restart-read\nv19:vm-check\nv19:endpoint-stop\n'* ]]
}

@test "a failed vm-check skips endpoint-stop" {
  load_container
  CHAIN_FAILED="" ANY_FAILED=0
  nl() { return 0; }
  sql() {
    case "$3" in
      *pg_visibility_map_summary*) echo "no such function" >&2; return 1 ;;
      *LSN*|*lsn*) echo 0/1 ;;
      *) echo 1000 ;;
    esac
  }
  run run_major 19 ""
  [[ "$output" == *$'@@CASE@@\tv19:restart-read\tpass'* ]]
  [[ "$output" == *$'@@CASE@@\tv19:vm-check\tfail\t'*"no such function"* ]]
  [[ "$output" == *$'@@CASE@@\tv19:endpoint-stop\tskip\t'*"after v19:vm-check failed"* ]]
}

@test "a passing vm-check compares the summary across a compute restart" {
  load_container
  CALLS="$T/calls"
  nl() { echo "nl $*" >>"$CALLS"; }
  sql() {
    echo "sql $2 $3" >>"$CALLS"
    case "$3" in
      *pg_visibility_map_summary*) echo "2|3" ;;
      *) echo 0 ;;
    esac
  }
  run vm_check 17 55170
  [ "$status" -eq 0 ]
  grep -q 'sql 55170 CREATE EXTENSION IF NOT EXISTS pg_visibility' "$CALLS"
  grep -q 'VACUUM (FREEZE) vm_t' "$CALLS"
  grep -q 'pg_check_visible' "$CALLS"
  grep -q 'pg_check_frozen' "$CALLS"
  [ "$(grep -n 'nl endpoint' "$CALLS" | cut -d: -f2)" = "$(printf '%s\n' 'nl endpoint stop ep-17' 'nl endpoint start ep-17')" ]
}

@test "vm-check fails when the summary changes after the restart" {
  load_container
  nl() { return 0; }
  sql() {
    case "$3" in
      *pg_visibility_map_summary*)
        if [[ -e "$T/seen" ]]; then echo "0|0"; else touch "$T/seen"; echo "2|3"; fi ;;
      *) echo 0 ;;
    esac
  }
  run vm_check 17 55170
  [ "$status" -ne 0 ]
  [[ "$output" == *"summary"* ]]
}

@test "vm-check fails when pg_check_visible reports rows" {
  load_container
  nl() { return 0; }
  sql() {
    case "$3" in
      *pg_visibility_map_summary*) echo "2|3" ;;
      *pg_check_visible*) echo 4 ;;
      *) echo 0 ;;
    esac
  }
  run vm_check 17 55170
  [ "$status" -ne 0 ]
  [[ "$output" == *"pg_check_visible"* ]]
}

@test "vm-check fails when nothing is all-visible" {
  load_container
  nl() { return 0; }
  sql() {
    case "$3" in
      *pg_visibility_map_summary*) echo "0|0" ;;
      *) echo 0 ;;
    esac
  }
  run vm_check 17 55170
  [ "$status" -ne 0 ]
  [[ "$output" == *"all_visible"* ]]
}

@test "a failed restart-read skips endpoint-stop" {
  load_container
  CHAIN_FAILED="" ANY_FAILED=0
  nl() { return 0; }
  sql() {
    case "$3" in
      CHECKPOINT) echo "checkpoint refused" >&2; return 1 ;;
      *LSN*|*lsn*) echo 0/1 ;;
      *) echo 1000 ;;
    esac
  }
  run run_major 17 ""
  [[ "$output" == *$'@@CASE@@\tv17:branch-read\tpass'* ]]
  [[ "$output" == *$'@@CASE@@\tv17:restart-read\tfail\t'*"checkpoint refused"* ]]
  [[ "$output" == *$'@@CASE@@\tv17:endpoint-stop\tskip\t'*"after v17:restart-read failed"* ]]
}

@test "a passing restart-read checkpoints, restarts ep-NN and recounts" {
  load_container
  CALLS="$T/calls"
  nl() { echo "nl $*" >>"$CALLS"; }
  sql() { echo "sql $2 $3" >>"$CALLS"; echo 1000; }
  run restart_read 17 55170
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' 'sql 55170 CHECKPOINT' 'nl endpoint stop ep-17' 'nl endpoint start ep-17' 'sql 55170 SELECT count(*) FROM t')" ]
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
