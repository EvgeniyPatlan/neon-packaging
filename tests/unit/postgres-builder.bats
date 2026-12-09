#!/usr/bin/env bats
# postgres/postgres_builder.sh has no source guard (main runs on source), so
# the function under test is extracted and evaluated.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  eval "$(sed -n '/^pg_patches()/,/^}/p' "$ROOT/postgres/postgres_builder.sh")"
}

@test "pg_patches: 14-16 share one pg_stat_statements patch" {
  for PG_MAJOR in 14 15 16; do
    [ "$(pg_patches)" = "pg_stat_statements_pg14-16.patch postgres_fdw.patch" ]
  done
}

@test "pg_patches: 17, 18 and 19 use the pg17 pg_stat_statements patch" {
  for PG_MAJOR in 17 18 19; do
    [ "$(pg_patches)" = "pg_stat_statements_pg17.patch postgres_fdw.patch" ]
  done
}

@test "pg_patches: an unknown major dies" {
  PG_MAJOR=20
  run pg_patches
  [ "$status" -ne 0 ]
  [[ "$output" == *"no contrib patch set defined for postgres 20"* ]]
}
