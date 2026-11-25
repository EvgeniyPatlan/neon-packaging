#!/usr/bin/env bash
# Verification level 2: a running neon_local stack from the built debs.
# Usage: level2-stack.sh BUILDDIR [PG_MAJORS]
# PG_MAJORS (space or comma separated) defaults to the majors with a
# BUILDDIR/neon-postgresql-NN.properties file. Everything runs in one fresh
# $DEBIAN_IMAGE container (tests/lib/level2-container.sh); results go to
# BUILDDIR/test-results/level2.xml. Exits 1 if any case failed; then the
# stack's .neon/**/*.log and the container output are in BUILDDIR/logs/level2/.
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
# shellcheck source=tests/lib/level2-cases.sh
source "$ROOT/tests/lib/level2-cases.sh"

LOG_DIR=""

# docker_level2 -> the whole stack test in one throwaway container. --init
# reaps the daemons neon_local leaves behind; postgres wants more than the
# default 64 MB of /dev/shm.
docker_level2() {
  docker run --label "$(build_label)" --rm --init --shm-size=1g \
    -v "$REPO_DIR:/repo:ro" -v "$ROOT/tests:/tests:ro" -v "$OUT_LOGS:/logs" \
    -e "MAJORS=$MAJORS" -e "HOST_UID=$(id -u)" -e "HOST_GID=$(id -g)" \
    --entrypoint /tests/lib/level2-container.sh "$DEBIAN_IMAGE"
}

# preconditions -> inputs of the run; sets REPO_DIR and MAJORS
preconditions() {
  [[ -d "$BUILDDIR/repo" ]] || { echo "no repo dir in $BUILDDIR"; return 1; }
  # resolved, so a symlinked repo/ still bind-mounts
  REPO_DIR="$(cd "$BUILDDIR/repo" && pwd -P)"
  compgen -G "$REPO_DIR/*.deb" >/dev/null || { echo "no debs in $REPO_DIR"; return 1; }
  [[ -f "$REPO_DIR/Packages" ]] || { echo "$REPO_DIR/Packages missing (not an apt repo)"; return 1; }
  MAJORS="$(normalize_majors "${MAJORS_ARG:-$(discover_majors)}")" || { echo "bad or no PG_MAJORS: ${MAJORS_ARG:-}"; return 1; }
}

# write_xml -> idempotent; the XML is written on every exit once main started
write_xml() {
  ((XML_WRITTEN)) && return 0
  XML_WRITTEN=1
  junit_end "$BUILDDIR/test-results/level2.xml"
}

on_exit() {
  local rc=$?
  trap - EXIT
  write_xml || rc=1
  rm -rf "$LOG_DIR"
  exit "$rc"
}

main() {
  BUILDDIR="${1:-}"
  MAJORS_ARG="${2:-}"
  [[ "$BUILDDIR" == /* ]] || die "usage: level2-stack.sh ABSOLUTE_BUILDDIR [PG_MAJORS]" 2
  OUT_LOGS="$BUILDDIR/logs/level2"
  # a stale XML must never survive a run, whatever happens next
  rm -f "$BUILDDIR/test-results/level2.xml"
  mkdir -p "$BUILDDIR/test-results"
  LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/level2.XXXXXX")"
  XML_WRITTEN=0
  trap on_exit EXIT
  junit_begin level2
  local msg
  # not in $(...): it sets REPO_DIR and MAJORS
  if ! preconditions >"$LOG_DIR/setup.out" 2>&1; then
    msg="$(cat "$LOG_DIR/setup.out")"
    junit_case setup fail "$msg"
    log_error "level2: setup failed: $msg"
    exit 1
  fi
  rm -rf "$OUT_LOGS"
  mkdir -p "$OUT_LOGS"

  log_info "level2: neon_local stack for pg $MAJORS"
  run_group stack "$(expected_cases "$MAJORS")" docker_level2

  local rc=0
  write_xml || rc=1
  log_info "level2: $JUNIT_TESTS cases, $JUNIT_FAILURES failed, $JUNIT_SKIPPED skipped -> $BUILDDIR/test-results/level2.xml"
  if ((rc)); then
    cp "$LOG_DIR/stack.log" "$OUT_LOGS/container.log"
    log_error "level2 failed; logs in $OUT_LOGS"
  else
    rmdir "$OUT_LOGS" 2>/dev/null || true
  fi
  return "$rc"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
