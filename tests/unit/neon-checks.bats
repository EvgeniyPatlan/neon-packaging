#!/usr/bin/env bats
# tests/neon-checks.sh and its library, with the container runner stubbed
# (no docker).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  export NC_LOG_DIR="$BATS_TEST_TMPDIR/logs"
  mkdir -p "$NC_LOG_DIR"
  # git commit in a throwaway repo needs an identity; HOME has no gitconfig
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
}

# fake_neon DIR MAJOR... -> git repo with one commit and vendor/postgres-vNN/configure
fake_neon() {
  local d="$1" nn
  shift
  git init -q "$d"
  for nn in "$@"; do
    mkdir -p "$d/vendor/postgres-v$nn"
    touch "$d/vendor/postgres-v$nn/configure"
  done
  git -C "$d" commit -q --allow-empty -m x
}

@test "expected cases: build, nextest, then pg_regress per major" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  run neon_checks_expected_cases "14 17"
  [ "$output" = "$(printf '%s\n' build nextest pg_regress:v14 pg_regress:v17)" ]
}

@test "fails fast when the neon source dir is missing" {
  run "$ROOT/tests/neon-checks.sh" --neon-src=/nonexistent --majors=17 --builddir="$BATS_TEST_TMPDIR"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no neon source at /nonexistent"* ]]
}

@test "fails fast when the clone is not at --expect-sha" {
  # a throwaway git repo with one commit
  git init -q "$BATS_TEST_TMPDIR/n" && git -C "$BATS_TEST_TMPDIR/n" commit -q --allow-empty -m x
  run "$ROOT/tests/neon-checks.sh" --neon-src="$BATS_TEST_TMPDIR/n" --majors=17 \
    --builddir="$BATS_TEST_TMPDIR" --expect-sha=deadbeef
  [ "$status" -ne 0 ]
  [[ "$output" == *"is at"*"want deadbeef"* ]]
}

@test "a failing major does not stop the next one" {
  # stub the container runner: pg_regress fails for 15 only
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  run_in_tools() { [[ "$*" != *"DEFAULT_PG_VERSION=15"* ]]; }
  run run_pg_regress_cases "14 15 16"
  [[ "$output" == *"pg_regress:v14"*pass* ]]
  [[ "$output" == *"pg_regress:v15"*fail* ]]
  [[ "$output" == *"pg_regress:v16"*pass* ]]
  # per major, tab delimited: the loose globs above match across lines
  [[ "$output" == *"@@CASE@@"$'\t'"pg_regress:v14"$'\t'"pass"* ]]
  [[ "$output" == *"@@CASE@@"$'\t'"pg_regress:v15"$'\t'"fail"$'\t'* ]]
  [[ "$output" == *"@@CASE@@"$'\t'"pg_regress:v16"$'\t'"pass"* ]]
}

@test "the cargo cache volume is named by the neon sha" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  run cargo_cache_volume 0123456789abcdef
  [ "$output" = "neon-checks-target-0123456789ab" ]
}

@test "usage errors: relative builddir, unknown option, missing --neon-src, bad major" {
  run "$ROOT/tests/neon-checks.sh" --neon-src=/x --majors=17 --builddir=rel
  [ "$status" -eq 2 ]
  [[ "$output" == *"--builddir must be an absolute path"* ]]
  run "$ROOT/tests/neon-checks.sh" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown option: --bogus"* ]]
  run "$ROOT/tests/neon-checks.sh" --majors=17 --builddir=/x
  [ "$status" -eq 2 ]
  [[ "$output" == *"--neon-src is required"* ]]
  run "$ROOT/tests/neon-checks.sh" --neon-src=/x --majors=17,abc --builddir=/x
  [ "$status" -eq 2 ]
}

@test "--help prints usage and exits 0" {
  run "$ROOT/tests/neon-checks.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--neon-src=DIR"* ]]
  [[ "$output" == *"--expect-sha=SHA"* ]]
}

@test "fails fast when a requested major's postgres submodule is not checked out" {
  fake_neon "$BATS_TEST_TMPDIR/n" 14
  run "$ROOT/tests/neon-checks.sh" --neon-src="$BATS_TEST_TMPDIR/n" --majors="14 17" \
    --builddir="$BATS_TEST_TMPDIR/b"
  [ "$status" -ne 0 ]
  [[ "$output" == *"vendor/postgres-v17 is not checked out"* ]]
}

@test "--expect-sha accepts the full sha or a prefix of it" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  fake_neon "$BATS_TEST_TMPDIR/n" 17
  local sha
  sha="$(git -C "$BATS_TEST_TMPDIR/n" rev-parse HEAD)"
  run check_neon_src "$BATS_TEST_TMPDIR/n" 17 "$sha"
  [ "$status" -eq 0 ]
  run check_neon_src "$BATS_TEST_TMPDIR/n" 17 "${sha:0:10}"
  [ "$status" -eq 0 ]
  run check_neon_src "$BATS_TEST_TMPDIR/n" 17 "${sha^^}"
  [ "$status" -eq 0 ]
}

@test "a build failure fails nextest and every pg_regress case without running them" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  prepare_cache_volume() { :; }
  run_in_tools() {
    echo "ran: $*" >>"$BATS_TEST_TMPDIR/calls"
    [[ "$*" != *"make "* ]]
  }
  run run_all_cases "14 17"
  [ "$status" -eq 0 ]
  [[ "$output" == *"@@CASE@@"$'\t'"build"$'\t'"fail"* ]]
  [[ "$output" == *"@@CASE@@"$'\t'"nextest"$'\t'"fail"$'\t'"build failed"* ]]
  [[ "$output" == *"@@CASE@@"$'\t'"pg_regress:v14"$'\t'"fail"$'\t'"build failed"* ]]
  [[ "$output" == *"@@CASE@@"$'\t'"pg_regress:v17"$'\t'"fail"$'\t'"build failed"* ]]
  [ "$(grep -c '^ran:' "$BATS_TEST_TMPDIR/calls")" -eq 1 ]
}

@test "a nextest failure does not stop pg_regress" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  prepare_cache_volume() { :; }
  run_in_tools() { [[ "$*" != *"nextest"* ]]; }
  run run_all_cases "17"
  [[ "$output" == *"@@CASE@@"$'\t'"build"$'\t'"pass"* ]]
  [[ "$output" == *"@@CASE@@"$'\t'"nextest"$'\t'"fail"* ]]
  [[ "$output" == *"@@CASE@@"$'\t'"pg_regress:v17"$'\t'"pass"* ]]
}

@test "the case commands are the documented build, nextest and pg_regress lines" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  prepare_cache_volume() { :; }
  run_in_tools() { printf 'ran: %s\n' "$*" >>"$BATS_TEST_TMPDIR/calls"; }
  run run_all_cases "16"
  [ "$status" -eq 0 ]
  run cat "$BATS_TEST_TMPDIR/calls"
  [[ "${lines[0]}" == *'make -j"$(nproc)" -s BUILD_TYPE=release "CARGO_BUILD_FLAGS=--locked --features=testing" && ./scripts/pysync'* ]]
  # the nextest script spans several lines
  [ "${lines[1]}" = "ran: env NEXTEST_RETRIES=3 bash -c rc=0" ]
  [[ "$output" == *$'\n'"cargo nextest run --workspace --release --locked --features testing --no-fail-fast -E '!package(pageserver) & !binary(test_real_gcs)' || rc=1"$'\n'* ]]
  [[ "$output" == *$'\n'"NEON_PAGESERVER_UNIT_TEST_VIRTUAL_FILE_IOENGINE=tokio-epoll-uring cargo nextest run --workspace --release --locked --features testing --no-fail-fast -E 'package(pageserver)' || rc=1"$'\n'* ]]
  [ "${lines[-1]}" = "ran: env DEFAULT_PG_VERSION=16 BUILD_TYPE=release ./scripts/pytest test_runner/regress/test_pg_regress.py::test_pg_regress -n4" ]
}

@test "the nextest script runs pageserver tests even when the others fail, and fails if either did" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # fake cargo: fails for the non-pageserver filter, records every call
  cat >"$BATS_TEST_TMPDIR/bin/cargo" <<STUB
#!/bin/bash
echo "\$* LD=\$LD_LIBRARY_PATH IO=\${NEON_PAGESERVER_UNIT_TEST_VIRTUAL_FILE_IOENGINE:-}" >>"$BATS_TEST_TMPDIR/cargo-calls"
[[ "\$*" != *'!package(pageserver)'* ]]
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/cargo"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash -c "$NC_NEXTEST_SCRIPT"
  [ "$status" -ne 0 ]
  run cat "$BATS_TEST_TMPDIR/cargo-calls"
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" == *"!package(pageserver)"*"LD=$PWD/pg_install/v17/lib IO=" ]]
  [[ "${lines[1]}" == *"-E package(pageserver)"*"IO=tokio-epoll-uring" ]]
}

@test "only the nextest container may use io_uring (seccomp unconfined)" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  prepare_cache_volume() { :; }
  NEON_SRC=/n CACHE_VOLUME=v NEON_BUILD_TOOLS_IMAGE=img
  docker() { printf 'docker %s\n' "$*" >>"$BATS_TEST_TMPDIR/calls"; }
  run run_all_cases "17"
  [ "$status" -eq 0 ]
  run grep -c -- '--security-opt seccomp=unconfined' "$BATS_TEST_TMPDIR/calls"
  [ "$output" -eq 1 ]
  run grep -- '--security-opt seccomp=unconfined' "$BATS_TEST_TMPDIR/calls"
  [[ "$output" == *"NEXTEST_RETRIES=3"* ]]
}

@test "pg_regress keeps each major's test_output evidence in the log dir, without data files" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  NEON_SRC="$BATS_TEST_TMPDIR/src"
  mkdir -p "$NEON_SRC/test_output/stale"
  run_in_tools() {
    local nn="${2#DEFAULT_PG_VERSION=}" d="$NEON_SRC/test_output/test_pg_regress[pg$nn]"
    mkdir -p "$d/regress/data"
    echo "diff $nn" >"$d/regress/regression.diffs"
    echo "out $nn" >"$d/regress/regression.out"
    echo "log $nn" >"$d/pageserver_1.log"
    echo "x" >"$d/regress/data/000000010000"
    [[ "$nn" != 15 ]]
  }
  run run_pg_regress_cases "14 15"
  [ "$status" -eq 0 ]
  local e14="$NC_LOG_DIR/pg_regress-v14/test_pg_regress[pg14]" e15="$NC_LOG_DIR/pg_regress-v15/test_pg_regress[pg15]"
  [ "$(cat "$e14/regress/regression.diffs")" = "diff 14" ]
  [ "$(cat "$e15/regress/regression.out")" = "out 15" ]
  [ -f "$e15/pageserver_1.log" ]
  [ ! -e "$e14/regress/data/000000010000" ]
  # each major starts from an empty test_output: no stale or earlier-major dirs
  [ ! -e "$NC_LOG_DIR/pg_regress-v14/stale" ]
  [ ! -e "$NC_LOG_DIR/pg_regress-v15/test_pg_regress[pg14]" ]
}

@test "a failed case keeps its output in the log dir and the tail in the message" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  run_in_tools() { echo "boom from $*"; return 3; }
  run run_pg_regress_cases "17"
  [[ "$output" == *"pg_regress:v17"$'\t'"fail"$'\t'"exit 3:"*"boom from"* ]]
  grep -q "boom from" "$NC_LOG_DIR/pg_regress-v17.log"
}

@test "run_in_tools runs the pinned image as the host uid with the clone and cache volume" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  docker() { printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/docker-args"; }
  NEON_SRC=/src/neon CACHE_VOLUME=neon-checks-target-abc
  run_in_tools cargo nextest run
  run cat "$BATS_TEST_TMPDIR/docker-args"
  [[ "$output" == *$'\n'"--user"$'\n'"$(id -u):$(id -g)"$'\n'* ]]
  [[ "$output" == *$'\n'"/src/neon:/neon"$'\n'* ]]
  [[ "$output" == *$'\n'"neon-checks-target-abc:/neon/target"$'\n'* ]]
  [[ "$output" == *$'\n'"$NEON_BUILD_TOOLS_IMAGE"$'\n'"cargo"$'\n'"nextest"$'\n'"run" ]]
  [[ "$output" != *"--network"* ]]
  [[ "$NEON_BUILD_TOOLS_IMAGE" == ghcr.io/neondatabase/build-tools:pinned-bookworm@sha256:* ]]
}

@test "main writes neon-checks.xml and exits non-zero when a case failed" {
  source "$ROOT/tests/neon-checks.sh"
  fake_neon "$BATS_TEST_TMPDIR/n" 14 17
  prepare_cache_volume() { :; }
  run_in_tools() { [[ "$*" != *"DEFAULT_PG_VERSION=14"* ]]; }
  run main --neon-src="$BATS_TEST_TMPDIR/n" --majors="17,14" --builddir="$BATS_TEST_TMPDIR/b"
  [ "$status" -ne 0 ]
  local xml="$BATS_TEST_TMPDIR/b/test-results/neon-checks.xml"
  grep -q 'tests="4" failures="1"' "$xml"
  grep -q 'name="pg_regress:v14"' "$xml"
  [ -f "$BATS_TEST_TMPDIR/b/logs/neon-checks/build.log" ]
}

@test "main exits 0 when every case passed" {
  source "$ROOT/tests/neon-checks.sh"
  fake_neon "$BATS_TEST_TMPDIR/n" 17
  prepare_cache_volume() { :; }
  run_in_tools() { :; }
  run main --neon-src="$BATS_TEST_TMPDIR/n" --majors=17 --builddir="$BATS_TEST_TMPDIR/b"
  [ "$status" -eq 0 ]
  grep -q 'tests="3" failures="0"' "$BATS_TEST_TMPDIR/b/test-results/neon-checks.xml"
}

@test "run_in_tools mounts no test_output by default" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  docker() { printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/docker-args"; }
  NEON_SRC=/src/neon CACHE_VOLUME=neon-checks-target-abc
  run_in_tools true
  run cat "$BATS_TEST_TMPDIR/docker-args"
  [[ "$output" != *"test_output"* ]]
}

@test "NC_TEST_OUTPUT_DIR bind-mounts that directory over the clone's test_output" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  docker() { printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/docker-args"; }
  NEON_SRC=/src/neon CACHE_VOLUME=neon-checks-target-abc NC_TEST_OUTPUT_DIR=/dev/shm/nt
  run_in_tools true
  run cat "$BATS_TEST_TMPDIR/docker-args"
  [[ "$output" == *$'\n'"-v"$'\n'"/dev/shm/nt:/neon/test_output"$'\n'* ]]
}

@test "with NC_TEST_OUTPUT_DIR, pg_regress empties and saves from that directory" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  NEON_SRC="$BATS_TEST_TMPDIR/src" NC_TEST_OUTPUT_DIR="$BATS_TEST_TMPDIR/tmpfs/neon-checks-test_output"
  mkdir -p "$NEON_SRC/test_output" "$NC_TEST_OUTPUT_DIR/stale"
  echo keep >"$NEON_SRC/test_output/clone-file"
  run_in_tools() {
    local d="$NC_TEST_OUTPUT_DIR/test_pg_regress[pg17]"
    mkdir -p "$d/regress"
    echo "diff 17" >"$d/regress/regression.diffs"
  }
  run run_pg_regress_cases "17"
  [ "$status" -eq 0 ]
  [ "$(cat "$NC_LOG_DIR/pg_regress-v17/test_pg_regress[pg17]/regress/regression.diffs")" = "diff 17" ]
  [ ! -e "$NC_LOG_DIR/pg_regress-v17/stale" ]
  [ -d "$NC_TEST_OUTPUT_DIR" ]
  # the clone's own test_output is only the mount point, left alone
  [ -d "$NEON_SRC/test_output" ]
  [ -f "$NEON_SRC/test_output/clone-file" ]
}

@test "prepare_cache_volume creates the test_output mount point when redirected" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  docker() { :; }
  NEON_SRC="$BATS_TEST_TMPDIR/src" CACHE_VOLUME=v NC_TEST_OUTPUT_DIR="$BATS_TEST_TMPDIR/tmpfs/neon-checks-test_output"
  mkdir -p "$NEON_SRC"
  prepare_cache_volume
  [ -d "$NEON_SRC/test_output" ]
  [ -d "$NC_TEST_OUTPUT_DIR" ]
}

@test "--test-output-dir and NEON_CHECKS_TEST_OUTPUT_DIR set NC_TEST_OUTPUT_DIR; the flag wins" {
  source "$ROOT/tests/neon-checks.sh"
  parse_args --neon-src=/x --builddir=/b --majors=17
  [ -z "$NC_TEST_OUTPUT_DIR" ]
  NEON_CHECKS_TEST_OUTPUT_DIR=/dev/shm/env parse_args --neon-src=/x --builddir=/b --majors=17
  [ "$NC_TEST_OUTPUT_DIR" = /dev/shm/env/neon-checks-test_output ]
  NEON_CHECKS_TEST_OUTPUT_DIR=/dev/shm/env parse_args --neon-src=/x --builddir=/b --majors=17 --test-output-dir=/dev/shm/flag
  [ "$NC_TEST_OUTPUT_DIR" = /dev/shm/flag/neon-checks-test_output ]
}

@test "a relative --test-output-dir is rejected, and --help documents the option" {
  run "$ROOT/tests/neon-checks.sh" --neon-src=/x --builddir=/b --majors=17 --test-output-dir=rel
  [ "$status" -eq 2 ]
  [[ "$output" == *"--test-output-dir must be an absolute path"* ]]
  run "$ROOT/tests/neon-checks.sh" --help
  [[ "$output" == *"--test-output-dir=DIR"* && "$output" == *"NEON_CHECKS_TEST_OUTPUT_DIR"* ]]
}

@test "main with --test-output-dir runs the cases against that directory" {
  source "$ROOT/tests/neon-checks.sh"
  fake_neon "$BATS_TEST_TMPDIR/n" 17
  prepare_cache_volume() { :; }
  run_in_tools() { :; }
  run main --neon-src="$BATS_TEST_TMPDIR/n" --majors=17 --builddir="$BATS_TEST_TMPDIR/b" \
    --test-output-dir="$BATS_TEST_TMPDIR/tmpfs"
  [ "$status" -eq 0 ]
  [[ "$output" == *"test_output $BATS_TEST_TMPDIR/tmpfs"* ]]
}

@test "--test-output-dir=/ is scoped to a subdirectory the script owns, never / itself" {
  source "$ROOT/tests/neon-checks.sh"
  parse_args --neon-src=/x --builddir=/b --majors=17 --test-output-dir=/
  [ "$NC_TEST_OUTPUT_DIR" = /neon-checks-test_output ]
  parse_args --neon-src=/x --builddir=/b --majors=17 --test-output-dir=/dev/shm/
  [ "$NC_TEST_OUTPUT_DIR" = /dev/shm/neon-checks-test_output ]
}

@test "emptying test_output only deletes inside the script's own subdirectory" {
  source "$ROOT/tests/lib/neon-checks-lib.sh"
  NEON_SRC="$BATS_TEST_TMPDIR/src"
  mkdir -p "$NEON_SRC" "$BATS_TEST_TMPDIR/parent/neon-checks-test_output/x"
  echo keep >"$BATS_TEST_TMPDIR/parent/precious"
  NC_TEST_OUTPUT_DIR="$BATS_TEST_TMPDIR/parent/neon-checks-test_output"
  empty_test_output
  [ -d "$NC_TEST_OUTPUT_DIR" ] && [ ! -e "$NC_TEST_OUTPUT_DIR/x" ]
  [ -f "$BATS_TEST_TMPDIR/parent/precious" ]
  # a directory that is not the owned subdirectory is refused, nothing deleted
  NC_TEST_OUTPUT_DIR="$BATS_TEST_TMPDIR/parent"
  run empty_test_output
  [ "$status" -ne 0 ]
  [ -f "$BATS_TEST_TMPDIR/parent/precious" ]
}
