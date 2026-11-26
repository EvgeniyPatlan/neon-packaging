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

# --- extension lists (tests/level1.d + extensions/level1.list) -------

# write_lists -> $T/l1d/neon.list and $T/ext.list as the extensions stage writes it
write_lists() {
  mkdir -p "$T/l1d"
  printf '# c\nneon_utils\nneon_test_utils preload=neon\n' >"$T/l1d/neon.list"
  printf '%s\n' 'hypopg majors=14,15,16,17' 'online_advisor majors=17' \
    'pgauditlogtofile preload=pgaudit,pgauditlogtofile majors=14,15,16,17' >"$T/ext.list"
}

@test "list_entries reads level1.d and the extension list: name preload majors, - when absent" {
  source "$ROOT/tests/lib/level1-lists.sh"
  write_lists
  run list_entries "$T/l1d" "$T/ext.list"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'neon_utils - -' 'neon_test_utils neon -' 'hypopg - 14,15,16,17' \
    'online_advisor - 17' 'pgauditlogtofile pgaudit,pgauditlogtofile 14,15,16,17')" ]
}

@test "list_entries without the extension list reads level1.d only" {
  source "$ROOT/tests/lib/level1-lists.sh"
  write_lists
  run list_entries "$T/l1d" "$T/missing.list"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "list_entries rejects an unknown option or a malformed majors list" {
  source "$ROOT/tests/lib/level1-lists.sh"
  mkdir -p "$T/l1d"
  printf 'x preloads=y\n' >"$T/l1d/a.list"
  run list_entries "$T/l1d" ""
  [ "$status" -ne 0 ]
  [[ "$output" == *"preloads=y"* ]]
  printf 'x majors=17,\n' >"$T/l1d/a.list"
  run list_entries "$T/l1d" ""
  [ "$status" -ne 0 ]
  [[ "$output" == *"majors=17,"* ]]
}

@test "entries_for keeps an entry with majors= only for those majors" {
  source "$ROOT/tests/lib/level1-lists.sh"
  write_lists
  run entries_for 16 "$T/l1d" "$T/ext.list"
  [[ "$output" != *online_advisor* ]]
  [[ "$output" == *"hypopg -"* ]]
  run entries_for 17 "$T/l1d" "$T/ext.list"
  [[ "$output" == *"online_advisor -"* ]]
}

@test "expected_all has one create-extension case per control line" {
  load_host
  mkdir -p "$T/l1d"
  printf '%s\n' 'h3 majors=17' 'h3_postgis majors=17' >"$T/ext.list"
  L1_LIST_DIR="$T/l1d" L1_EXT_LIST="$T/ext.list" MAJORS="16 17"
  run expected_all
  [[ "$output" == *"create-extension:v17:h3"* ]]
  [[ "$output" == *"create-extension:v17:h3_postgis"* ]]
  [[ "$output" != *"create-extension:v16:h3"* ]]
}

@test "expected_all has create-extension for an online_advisor majors=17 entry on v17 only" {
  load_host
  write_lists
  L1_LIST_DIR="$T/l1d" L1_EXT_LIST="$T/ext.list" MAJORS="16 17"
  run expected_all
  [[ "$output" == *"create-extension:v17:online_advisor"* ]]
  [[ "$output" != *"create-extension:v16:online_advisor"* ]]
  [[ "$output" == *"create-extension:v16:hypopg"* ]]
  [[ "$output" == *"create-extension:v16:neon_utils"* ]]
}

# load_container -> the container script's functions, as_pg recording each
# command (one argument per line) in $T/cmds
load_container() {
  source "$ROOT/tests/lib/level1-container.sh"
  as_pg() { printf '%s\n' "$@" '--' >>"$T/cmds"; }
}

@test "a preload list reaches pg_ctl as one shared_preload_libraries setting; CREATE uses CASCADE" {
  load_container
  run try_extension 17 "$T/data" pgauditlogtofile pgaudit,pgauditlogtofile
  [[ "$output" == *"create-extension:v17:pgauditlogtofile"$'\t'pass* ]]
  # pg_ctl -o gets one string; the setting appears in it exactly once, whole
  opts="$(grep -A1 -x -- -o "$T/cmds")"
  [[ "$opts" == *" -c shared_preload_libraries=pgaudit,pgauditlogtofile"* ]]
  [ "$(grep -o 'shared_preload_libraries=[^ ]*' <<<"$opts")" = shared_preload_libraries=pgaudit,pgauditlogtofile ]
  grep -qxF 'CREATE EXTENSION "pgauditlogtofile" CASCADE' "$T/cmds"
}

@test "no preload (-) adds no shared_preload_libraries" {
  load_container
  run try_extension 17 "$T/data" hypopg -
  [[ "$output" == *$'\t'pass* ]]
  if grep -q shared_preload_libraries "$T/cmds"; then false; fi
}

@test "PKGS is every non-dbgsym package in repo/, extension packages included" {
  load_host
  BUILDDIR="$T" REPO_DIR="$T/repo"
  printf 'PG_MAJOR=17\n' >"$T/neon-postgresql-17.properties"
  rm -f "$T/repo/"*.deb
  for f in neon-storage_0.1-1.trixie_amd64.deb neon-postgresql-17_17.5-1.trixie_amd64.deb \
    neon-postgresql-17-dbgsym_17.5-1.trixie_amd64.deb neon-postgresql-17-hypopg_1.4.1-1.trixie_amd64.deb \
    neon-postgresql-17-hypopg-dbgsym_1.4.1-1.trixie_amd64.deb neon-postgresql-17-pgjwt_0.2.0-1.trixie_all.deb; do
    : >"$T/repo/$f"
  done
  discover_majors
  [ "$MAJORS" = 17 ]
  [ "$PKGS" = "neon-postgresql-17 neon-postgresql-17-hypopg neon-postgresql-17-pgjwt neon-storage" ]
}

@test "each create-extension case starts from a pristine copy of the initdb cluster" {
  load_container
  mkdir -p "$T/l1d"
  printf 'pgaudit preload=pgaudit\nvector\n' >"$T/l1d/a.list"
  export LEVEL1_D="$T/l1d" LEVEL1_EXT_LIST="" LEVEL1_PGDATA_ROOT="$T"
  install() { mkdir -p "${@: -1}"; }
  # initdb leaves a marker; each case records what its datadir holds, then dirties it
  as_pg() {
    case "$1" in
      */initdb) mkdir -p "$3" && : >"$3/PG_VERSION" ;;
      */pg_ctl) if [[ "$*" == *" start" ]]; then ls "$3" | paste -sd, >>"$T/seen"; : >"$3/dirty"; fi ;;
    esac
  }
  run check_extensions 17
  [[ "$output" == *"create-extension:v17:pgaudit"$'\t'pass* ]]
  [[ "$output" == *"create-extension:v17:vector"$'\t'pass* ]]
  [ "$(cat "$T/seen")" = "$(printf 'PG_VERSION\nPG_VERSION\n')" ]
}
