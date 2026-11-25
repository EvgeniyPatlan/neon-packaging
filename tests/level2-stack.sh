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
# shellcheck source=tests/lib/run-group.sh
source "$ROOT/tests/lib/run-group.sh"
# shellcheck source=tests/lib/level2-cases.sh
source "$ROOT/tests/lib/level2-cases.sh"

LOG_DIR=""

# normalize_majors "A,B C" -> "A B C" sorted and deduplicated; fails on
# anything that is not a number
normalize_majors() {
  local m majors=()
  for m in ${1//,/ }; do
    [[ "$m" =~ ^[0-9]+$ ]] || { log_error "invalid pg major: $m"; return 1; }
    majors+=("$m")
  done
  ((${#majors[@]})) || { log_error "no pg majors given"; return 1; }
  printf '%s\n' "${majors[@]}" | sort -un | paste -sd ' '
}

# discover_majors -> majors that have a properties file in BUILDDIR
discover_majors() {
  local f found=""
  for f in "$BUILDDIR"/neon-postgresql-*.properties; do
    [[ -e "$f" ]] || continue
    found+=" $(prop_get "$f" PG_MAJOR)"
  done
  [[ -n "$found" ]] || die "no neon-postgresql-NN.properties in $BUILDDIR and no PG_MAJORS given" 1
  echo "$found"
}

# docker_level2 -> the whole stack test in one throwaway container. --init
# reaps the daemons neon_local leaves behind; postgres wants more than the
# default 64 MB of /dev/shm.
docker_level2() {
  docker run --rm --init --shm-size=1g \
    -v "$REPO_DIR:/repo:ro" -v "$ROOT/tests:/tests:ro" -v "$OUT_LOGS:/logs" \
    -e "MAJORS=$MAJORS" -e "HOST_UID=$(id -u)" -e "HOST_GID=$(id -g)" \
    --entrypoint /tests/lib/level2-container.sh "$DEBIAN_IMAGE"
}

main() {
  BUILDDIR="${1:-}"
  [[ "$BUILDDIR" == /* ]] || die "usage: level2-stack.sh ABSOLUTE_BUILDDIR [PG_MAJORS]" 2
  [[ -d "$BUILDDIR/repo" ]] || die "no repo dir in $BUILDDIR" 1
  # resolved, so a symlinked repo/ still bind-mounts
  REPO_DIR="$(cd "$BUILDDIR/repo" && pwd -P)"
  compgen -G "$REPO_DIR/*.deb" >/dev/null || die "no debs in $REPO_DIR" 1
  [[ -f "$REPO_DIR/Packages" ]] || die "$REPO_DIR/Packages missing (not an apt repo)" 1
  MAJORS="$(normalize_majors "${2:-$(discover_majors)}")" || die "bad PG_MAJORS: ${2:-}" 2
  OUT_LOGS="$BUILDDIR/logs/level2"
  rm -rf "$OUT_LOGS"
  mkdir -p "$OUT_LOGS"
  LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/level2.XXXXXX")"
  trap 'rm -rf "$LOG_DIR"' EXIT
  junit_begin level2

  log_info "level2: neon_local stack for pg $MAJORS"
  run_group stack "$(expected_cases "$MAJORS")" docker_level2

  local rc=0
  junit_end "$BUILDDIR/test-results/level2.xml" || rc=1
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
