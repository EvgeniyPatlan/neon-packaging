#!/usr/bin/env bash
# Library of tests/neon-checks.sh: runs Neon's own checks (cargo nextest and
# the pytest pg_regress suite) against a Neon source clone, in Neon's
# build-tools image ($NEON_BUILD_TOOLS_IMAGE, from common/versions.sh).
# Cases go to stdout in the @@CASE@@ protocol (tests/lib/case-emit.sh); the
# full output of each case goes to $NC_LOG_DIR/<case>.log (':' becomes '-').
# Globals used by the container functions: NEON_SRC (absolute path of the
# clone) and CACHE_VOLUME (docker volume holding /neon/target).

NC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common/common-functions.sh
source "$NC_LIB_DIR/../../common/common-functions.sh"
# shellcheck source=tests/lib/case-emit.sh
source "$NC_LIB_DIR/case-emit.sh"

# In-container paths. The cargo target dir, the cargo home (registry) and
# the poetry virtualenv live on the cache volume, so the three containers of
# one run (and later runs of the same sha) share them; the clone itself only
# gets Neon's own gitignored outputs (build/, pg_install/, test_output/).
NC_CARGO_HOME=/neon/target/cargo-home
NC_POETRY_VENVS=/neon/target/poetry-venvs
NC_POETRY_CACHE=/neon/target/poetry-cache

# Neon's CI container options (.github/workflows/_build-and-test-locally.yml):
# --init reaps the daemons the tests leave behind, pageserver's
# tokio-epoll-uring needs the memlock limit, postgres wants a bigger /dev/shm.
NC_DOCKER_OPTS=(--init --shm-size=512mb --ulimit memlock=67108864:67108864)
# Extra docker options for one case; run_nextest sets it locally. Docker's
# default seccomp profile (since 25.0) denies io_uring, so pageserver's
# tokio-epoll-uring tests abort with EPERM; only the nextest container runs
# unconfined.
NC_CASE_DOCKER_OPTS=()
# Optional absolute host directory (e.g. on tmpfs) bind-mounted over the
# clone's test_output/ (pytest's output dir); empty = test_output/ stays in
# the clone. Set by tests/neon-checks.sh (--test-output-dir).
NC_TEST_OUTPUT_DIR="${NC_TEST_OUTPUT_DIR:-}"
# the only directory name under the user-given DIR that is created and emptied
NC_TEST_OUTPUT_SUBDIR=neon-checks-test_output
NC_NEXTEST_DOCKER_OPTS=(--security-opt seccomp=unconfined)

# --locked everywhere: the run must not rewrite the clone's Cargo.lock.
# shellcheck disable=SC2016  # $(nproc) expands in the container
NC_BUILD_CMD='make -j"$(nproc)" -s BUILD_TYPE=release "CARGO_BUILD_FLAGS=--locked --features=testing" && ./scripts/pysync'
# nextest as Neon's CI runs it ("Run rust tests" in _build-and-test-locally.yml):
# retries for flaky tests (NEXTEST_RETRIES=3, set by run_all_cases),
# LD_LIBRARY_PATH on pg_install/v17/lib, pageserver separately with the
# tokio-epoll-uring io engine. Both runs always happen; the script fails if
# either did. Unlike CI: --no-fail-fast, so a baseline lists every failing
# test, and test_real_gcs is left out: it needs a real bucket
# (GCS_TEST_BUCKET) and panics without one, where the S3 and Azure suites
# skip themselves.
NC_NEXTEST_ARGS="--workspace --release --locked --features testing --no-fail-fast"
NC_NEXTEST_SCRIPT="rc=0
export LD_LIBRARY_PATH=\"\$(pwd)/pg_install/v17/lib\"
cargo nextest run $NC_NEXTEST_ARGS -E '!package(pageserver) & !binary(test_real_gcs)' || rc=1
NEON_PAGESERVER_UNIT_TEST_VIRTUAL_FILE_IOENGINE=tokio-epoll-uring cargo nextest run $NC_NEXTEST_ARGS -E 'package(pageserver)' || rc=1
exit \"\$rc\""
NC_PG_REGRESS_TEST=test_runner/regress/test_pg_regress.py::test_pg_regress

# neon_checks_expected_cases MAJORS -> case names, one per line
neon_checks_expected_cases() {
  local nn
  printf '%s\n' build nextest
  for nn in $1; do echo "pg_regress:v$nn"; done
}

# cargo_cache_volume SHA -> docker volume name for the clone's target dir
cargo_cache_volume() {
  printf 'neon-checks-target-%s\n' "${1:0:12}"
}

# check_neon_src SRC MAJORS [EXPECT_SHA] -> prints why SRC is unusable and
# fails: missing, not a git clone, not at EXPECT_SHA (full sha or prefix), or
# a requested major's postgres submodule not checked out
check_neon_src() {
  local src="$1" majors="$2" want="${3:-}" head nn
  [[ -d "$src" ]] || { echo "no neon source at $src"; return 1; }
  head="$(git -C "$src" rev-parse HEAD 2>/dev/null)" || { echo "$src is not a git clone"; return 1; }
  if [[ -n "$want" && "${head,,}" != "${want,,}"* ]]; then
    echo "neon source $src is at $head, want $want"
    return 1
  fi
  for nn in $majors; do
    [[ -f "$src/vendor/postgres-v$nn/configure" ]] || {
      echo "$src/vendor/postgres-v$nn is not checked out (git submodule update --init --recursive)"
      return 1
    }
  done
}

# nc_progress MESSAGE -> log_info to fd NC_PROGRESS_FD when set (the host
# script points it at its stderr, so progress shows while run_group buffers
# the cases' stdout and stderr), else to stderr
nc_progress() {
  if [[ -n "${NC_PROGRESS_FD:-}" ]]; then log_info "$*" 2>&"$NC_PROGRESS_FD"; else log_info "$*"; fi
}

# nc_test_output_dir -> host path holding the pytest test_output
nc_test_output_dir() {
  echo "${NC_TEST_OUTPUT_DIR:-${NEON_SRC:-}/test_output}"
}

# run_in_tools CMD... -> CMD in a throwaway build-tools container as the
# host user (files in the clone stay the user's), clone at /neon, cache
# volume at /neon/target. Network stays on: pysync and cargo fetch need it.
run_in_tools() {
  local -a out_opts=()
  [[ -z "$NC_TEST_OUTPUT_DIR" ]] || out_opts=(-v "$NC_TEST_OUTPUT_DIR:/neon/test_output")
  docker run --rm --label "$(build_label)" "${NC_DOCKER_OPTS[@]}" "${NC_CASE_DOCKER_OPTS[@]}" \
    --user "$(id -u):$(id -g)" \
    -v "$NEON_SRC:/neon" -v "$CACHE_VOLUME:/neon/target" "${out_opts[@]}" -w /neon \
    -e "CARGO_HOME=$NC_CARGO_HOME" -e "POETRY_VIRTUALENVS_PATH=$NC_POETRY_VENVS" \
    -e "POETRY_CACHE_DIR=$NC_POETRY_CACHE" \
    "$NEON_BUILD_TOOLS_IMAGE" "$@"
}

# prepare_cache_volume -> creates CACHE_VOLUME owned by the host user. The
# mount point is created on the host first: docker would create a missing
# one as root inside the user's clone.
prepare_cache_volume() {
  mkdir -p "$NEON_SRC/target" &&
    { [[ -z "$NC_TEST_OUTPUT_DIR" ]] || mkdir -p "$NC_TEST_OUTPUT_DIR" "$NEON_SRC/test_output"; } &&
    docker volume create --label neon-packaging.cache=neon-checks "$CACHE_VOLUME" >/dev/null &&
    docker run --rm --label "$(build_label)" --user 0:0 -v "$CACHE_VOLUME:/cache" \
      --entrypoint chown "$NEON_BUILD_TOOLS_IMAGE" "$(id -u):$(id -g)" /cache
}

# run_case NAME CMD... -> runs CMD with its output in the case log, emits
# NAME pass, or fail with the exit code and the tail of the log; returns
# CMD's status
run_case() {
  local name="$1" log tmp="" rc=0
  shift
  if [[ -n "${NC_LOG_DIR:-}" ]]; then
    mkdir -p "$NC_LOG_DIR"
    log="$NC_LOG_DIR/${name//:/-}.log"
  else
    tmp="$(mktemp)"
    log="$tmp"
  fi
  nc_progress "neon-checks: $name"
  "$@" >"$log" 2>&1 || rc=$?
  if ((rc == 0)); then
    emit "$name" pass
  else
    emit "$name" fail "exit $rc: $(tail -n 25 "$log")"
    nc_progress "neon-checks: $name failed (exit $rc)"
  fi
  [[ -z "$tmp" ]] || rm -f "$tmp"
  return "$rc"
}

# run_nextest -> the nextest script in a tools container that may use io_uring
run_nextest() {
  local -a NC_CASE_DOCKER_OPTS=("${NC_NEXTEST_DOCKER_OPTS[@]}")
  run_in_tools env NEXTEST_RETRIES=3 bash -c "$NC_NEXTEST_SCRIPT"
}

build_neon() {
  prepare_cache_volume && run_in_tools bash -c "$NC_BUILD_CMD"
}

# empty_test_output -> empties pytest's test_output; a redirected directory
# keeps its own mount (it may be a tmpfs mount point), so only its contents go
empty_test_output() {
  [[ -n "${NEON_SRC:-}" ]] || return 0
  if [[ -n "$NC_TEST_OUTPUT_DIR" ]]; then
    [[ "${NC_TEST_OUTPUT_DIR##*/}" == "$NC_TEST_OUTPUT_SUBDIR" ]] || {
      log_error "refusing to empty $NC_TEST_OUTPUT_DIR: not a $NC_TEST_OUTPUT_SUBDIR directory"
      return 1
    }
    mkdir -p "$NC_TEST_OUTPUT_DIR" && find "$NC_TEST_OUTPUT_DIR" -mindepth 1 -delete
  else
    rm -rf "$NEON_SRC/test_output"
  fi
}

# run_pg_regress_cases MAJORS -> one pg_regress:vNN case per major; a failed
# major does not stop the next one. Always returns 0.
run_pg_regress_cases() {
  local nn
  for nn in $1; do
    # each major starts from an empty test_output, so its evidence is its own
    empty_test_output
    run_case "pg_regress:v$nn" run_in_tools env "DEFAULT_PG_VERSION=$nn" BUILD_TYPE=release \
      ./scripts/pytest "$NC_PG_REGRESS_TEST" -n4 || true
    save_test_output "pg_regress-v$nn"
  done
}

# save_test_output NAME -> copies the text evidence of the clone's
# test_output/ (regression.diffs and .out, logs, stdout/stderr) to
# NC_LOG_DIR/NAME/, keeping relative paths; data files (page and WAL files)
# are left out. No-op without NEON_SRC, NC_LOG_DIR or test_output.
save_test_output() {
  local src dest
  src="$(nc_test_output_dir)" dest="${NC_LOG_DIR:-}/$1"
  [[ -n "${NEON_SRC:-}" && -n "${NC_LOG_DIR:-}" && -d "$src" ]] || return 0
  mkdir -p "$dest"
  (cd "$src" && find . -type f \( -name '*.diffs' -o -name '*.out' -o -name '*.log' \
    -o -name '*.stdout' -o -name '*.stderr' -o -name '*.txt' \) -exec cp --parents {} "$dest/" \;) ||
    nc_progress "neon-checks: could not save all of $src to $dest"
}

# run_all_cases MAJORS -> build, nextest, pg_regress per major. A failed
# build fails every other case unrun. Always returns 0: failures are cases.
run_all_cases() {
  local nn
  if run_case build build_neon; then
    run_case nextest run_nextest || true
    run_pg_regress_cases "$1"
  else
    emit nextest fail "build failed"
    for nn in $1; do emit "pg_regress:v$nn" fail "build failed"; done
  fi
  return 0
}
