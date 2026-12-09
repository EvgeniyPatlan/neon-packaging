#!/usr/bin/env bash
# Neon's own checks against a Neon source clone: build (make + pysync),
# cargo nextest, and the pytest pg_regress suite per PG major, all in Neon's
# build-tools image ($NEON_BUILD_TOOLS_IMAGE). See tests/lib/neon-checks-lib.sh.
# Usage: neon-checks.sh --neon-src=DIR --builddir=DIR [--majors="14 15 16 17 18 19"]
#                       [--expect-sha=SHA] [--test-output-dir=DIR]
# Results go to BUILDDIR/test-results/neon-checks.xml, the full output of each
# case to BUILDDIR/logs/neon-checks/<case>.log. Exits 0 only if every case
# passed. Writes into the clone (build/, pg_install/, test_output/, an empty
# target/ mount point); the cargo target dir is the docker volume
# neon-checks-target-<sha12>, kept between runs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=common/versions.sh
source "$ROOT/common/versions.sh"
# shellcheck source=common/common-functions.sh
source "$ROOT/common/common-functions.sh"
# shellcheck source=tests/lib/junit.sh
source "$ROOT/tests/lib/junit.sh"
# shellcheck source=tests/lib/majors.sh
source "$ROOT/tests/lib/majors.sh"
# shellcheck source=tests/lib/run-group.sh
source "$ROOT/tests/lib/run-group.sh"
# shellcheck source=tests/lib/neon-checks-lib.sh
source "$ROOT/tests/lib/neon-checks-lib.sh"

LOG_DIR=""

usage() {
  cat <<USAGE
Usage: $0 --neon-src=DIR --builddir=DIR [options]
  --neon-src=DIR      Neon git clone with its postgres submodules checked out (required)
  --builddir=DIR      absolute directory for test-results/ and logs/ (required)
  --majors=LIST       PG majors for pg_regress, space or comma separated
                      (default: ${PG_MAJORS:-})
  --expect-sha=SHA    fail unless the clone's HEAD is SHA (full sha or a prefix)
  --test-output-dir=DIR
                      absolute host directory (e.g. on tmpfs) used for Neon's pytest
                      test_output instead of the clone's own; also settable with
                      NEON_CHECKS_TEST_OUTPUT_DIR, the flag wins. Neon's pageserver logs
                      disk-usage eviction warnings on a host disk over 80% full, which
                      fails every test's log check. Only DIR/neon-checks-test_output is
                      used (created if missing) and emptied before each major.
                      Default: test_output/ inside the clone.
  --help              show this help
USAGE
}

# Sets NEON_SRC_ARG BUILDDIR MAJORS EXPECT_SHA NC_TEST_OUTPUT_DIR.
parse_args() {
  NEON_SRC_ARG="" BUILDDIR="" EXPECT_SHA="" NC_TEST_OUTPUT_DIR="${NEON_CHECKS_TEST_OUTPUT_DIR:-}"
  local arg majors_arg="${PG_MAJORS:-}"
  for arg in "$@"; do
    case "$arg" in
      --neon-src=*) NEON_SRC_ARG="${arg#*=}" ;;
      --builddir=*) BUILDDIR="${arg#*=}" ;;
      --majors=*) majors_arg="${arg#*=}" ;;
      --expect-sha=*) EXPECT_SHA="${arg#*=}" ;;
      --test-output-dir=*) NC_TEST_OUTPUT_DIR="${arg#*=}" ;;
      --help) usage; exit 0 ;;
      *) die "unknown option: $arg" 2 ;;
    esac
  done
  [[ -n "$NEON_SRC_ARG" ]] || die "--neon-src is required" 2
  [[ -n "$BUILDDIR" ]] || die "--builddir is required" 2
  [[ "$BUILDDIR" == /* ]] || die "--builddir must be an absolute path: $BUILDDIR" 2
  [[ -z "$NC_TEST_OUTPUT_DIR" || "$NC_TEST_OUTPUT_DIR" == /* ]] ||
    die "--test-output-dir must be an absolute path: $NC_TEST_OUTPUT_DIR" 2
  # only a subdirectory of DIR that this script owns is ever emptied, so a
  # careless DIR (/, $HOME, a parent of the clone) is never wiped
  [[ -z "$NC_TEST_OUTPUT_DIR" ]] || NC_TEST_OUTPUT_DIR="${NC_TEST_OUTPUT_DIR%/}/$NC_TEST_OUTPUT_SUBDIR"
  MAJORS="$(normalize_majors "$majors_arg")" || die "bad --majors: $majors_arg" 2
}

on_exit() {
  local rc=$?
  trap - EXIT
  rm -rf "$LOG_DIR"
  exit "$rc"
}

main() {
  parse_args "$@"
  local xml="$BUILDDIR/test-results/neon-checks.xml" msg rc=0
  # a stale XML must never survive a run, whatever happens next
  rm -f "$xml"
  mkdir -p "$BUILDDIR/test-results"
  junit_begin neon-checks
  if ! msg="$(check_neon_src "$NEON_SRC_ARG" "$MAJORS" "$EXPECT_SHA")"; then
    junit_case setup fail "$msg"
    junit_end "$xml" || true
    die "neon-checks: $msg" 1
  fi
  # resolved, so a symlinked clone still bind-mounts
  NEON_SRC="$(cd "$NEON_SRC_ARG" && pwd -P)"
  CACHE_VOLUME="$(cargo_cache_volume "$(git -C "$NEON_SRC" rev-parse HEAD)")"
  NC_LOG_DIR="$BUILDDIR/logs/neon-checks"
  rm -rf "$NC_LOG_DIR"
  mkdir -p "$NC_LOG_DIR"
  LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/neon-checks.XXXXXX")"
  trap on_exit EXIT
  # progress lines bypass run_group, which buffers the cases' output
  exec 4>&2
  NC_PROGRESS_FD=4

  log_info "neon-checks: $NEON_SRC ($CACHE_VOLUME), pg $MAJORS, image $NEON_BUILD_TOOLS_IMAGE, test_output $(nc_test_output_dir)"
  run_group neon-checks "$(neon_checks_expected_cases "$MAJORS")" run_all_cases "$MAJORS"

  junit_end "$xml" || rc=1
  log_info "neon-checks: $JUNIT_TESTS cases, $JUNIT_FAILURES failed, $JUNIT_SKIPPED skipped -> $xml; logs in $NC_LOG_DIR"
  return "$rc"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
