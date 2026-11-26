#!/usr/bin/env bash
# Verification level 3: the built images, run by the upstream docker-compose
# (src/neon/docker-compose) against minio.
# Usage: level3-images.sh BUILDDIR [PG_MAJORS]
# PG_MAJORS (space or comma separated) defaults to the majors with a
# BUILDDIR/neon-postgresql-NN.properties file. Results go to
# BUILDDIR/test-results/level3.xml; exits 1 if any case failed, and then the
# compose logs are in BUILDDIR/logs/level3/. Besides the neon cases, each
# major creates the extensions of BUILDDIR/extensions/level1.list that its
# compose spec can load (cases vNN:ext:NAME, see level3_ext_cases).
#
# Everything that needs more than bash/docker on the host (zstd, the compose
# plugin, /proc/net of the host) runs in the neon-packaging-tools image
# (docker/tools), built here if missing. The compose project dir is mounted
# at the same path inside it, so compose hands host-valid bind-mount paths to
# the host daemon. The `test-extensions` profile is never started (spec
# §15 Q1). `up --build` only builds upstream's compute_wrapper layer on top of
# OUR compute image; every other service uses our images as they are.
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
# shellcheck source=tests/lib/level3-lib.sh
source "$ROOT/tests/lib/level3-lib.sh"

TOOLS_IMAGE="${TOOLS_IMAGE:-neon-packaging-tools:latest}"
DOCKER_SOCK="${DOCKER_SOCK:-/var/run/docker.sock}"
READY_TIMEOUT="${READY_TIMEOUT:-600}"
REPORTED=$'\n'
STARTED=()
FINISHED=0

# report NAME pass|fail|skip [MESSAGE] -> JUnit case, remembered so that an
# expected case that never got reported can be failed at the end
report() {
  junit_case "$@"
  REPORTED+="$1"$'\n'
  if [[ "$2" == pass ]]; then log_info "level3: $1 ok"; else log_error "level3: $1 $2: ${3:-}"; fi
}

tools() { docker run --label "$(build_label)" --rm "$@"; }

ensure_tools_image() {
  if docker image inspect "$TOOLS_IMAGE" >/dev/null 2>&1 &&
    docker run --label "$(build_label)" --rm "$TOOLS_IMAGE" docker compose version >/dev/null 2>&1; then
    return 0
  fi
  log_info "level3: building $TOOLS_IMAGE"
  docker build -t "$TOOLS_IMAGE" -f "$ROOT/docker/tools/Dockerfile" "$ROOT/docker/tools" >&2
}

# compose ARG... -> docker compose, run in the tools container against the
# host daemon, for the project in COMPOSE_ENV
compose() {
  docker run --label "$(build_label)" --rm --init \
    -v "$DOCKER_SOCK:/var/run/docker.sock" -v "$COMPOSE_DIR:$COMPOSE_DIR" -w "$COMPOSE_DIR" \
    --user "$(id -u):$(id -g)" --group-add "$(stat -c %g "$DOCKER_SOCK")" -e HOME=/tmp \
    -e L3_MINIO_IMAGE -e L3_MC_IMAGE -e L3_POSTGRES_IMAGE -e "REPOSITORY=$IMAGE_PREFIX" -e "TAG=$IMAGE_TAG" -e "PG_VERSION=$CUR_MAJOR" \
    -e "COMPOSE_PROJECT_NAME=$(compose_project "$CUR_MAJOR")" \
    "$TOOLS_IMAGE" docker compose -f docker-compose.yml -f minio-override.yml "$@"
}

# check_ports -> fails naming every busy host port. Read in the host network
# namespace, so a listener on any address counts, not only loopback.
check_ports() {
  local busy
  busy="$(docker run --label "$(build_label)" --rm --network host "$TOOLS_IMAGE" cat /proc/net/tcp /proc/net/tcp6 |
    listening_ports | busy_ports "$LEVEL3_PORTS")" || return 1
  [[ -z "$busy" ]] || { echo "host port(s) already in use: $busy"; return 1; }
}

# load_images -> docker load of every tarball (zstd runs in the tools image)
load_images() {
  local f out
  for f in $IMAGE_FILES; do
    log_info "level3: loading ${f##*/}"
    out="$(docker run --label "$(build_label)" --rm -i "$TOOLS_IMAGE" zstd -dc <"$f" | docker load 2>&1)" || {
      echo "docker load of $f failed: $out"
      return 1
    }
  done
}

# resolve_images -> IMAGE_TAG (the current build's neon version, as
# stage_images tags it) and IMAGE_FILES; fails when neon or a requested
# compute-node image of that version is missing. Older tarballs left in
# images/ are never used.
resolve_images() {
  local tagfile nn
  IMAGE_TAG="$(current_image_version "$BUILDDIR")" ||
    { echo "no VERSION in $BUILDDIR/neon.properties"; return 1; }
  tagfile="$BUILDDIR/images/neon_$IMAGE_TAG.tag"
  [[ -f "$tagfile" ]] || { echo "missing $tagfile"; return 1; }
  [[ "$(head -n1 "$tagfile")" == "$IMAGE_PREFIX/neon:$IMAGE_TAG" ]] ||
    { echo "$tagfile does not hold $IMAGE_PREFIX/neon:$IMAGE_TAG: $(head -n1 "$tagfile")"; return 1; }
  IMAGE_FILES="$BUILDDIR/images/neon_$IMAGE_TAG.tar.zst"
  [[ -f "$IMAGE_FILES" ]] || { echo "missing $IMAGE_FILES"; return 1; }
  for nn in $MAJORS; do
    [[ -f "$BUILDDIR/images/compute-node-v${nn}_$IMAGE_TAG.tar.zst" ]] ||
      { echo "missing images/compute-node-v${nn}_$IMAGE_TAG.tar.zst"; return 1; }
    IMAGE_FILES+=" $BUILDDIR/images/compute-node-v${nn}_$IMAGE_TAG.tar.zst"
  done
}

# clear_dir DIR -> rm -rf, through a root container when the compose run left
# files the host user may not remove
clear_dir() {
  [[ -e "$1" ]] || return 0
  rm -rf "$1" 2>/dev/null && return 0
  docker run --label "$(build_label)" --rm -v "$(dirname "$1"):/p" "$TOOLS_IMAGE" rm -rf "/p/$(basename "$1")"
}

# down NN -> always remove containers, networks and volumes of the project
down() {
  CUR_MAJOR="$1" COMPOSE_DIR="$(compose_dir "$1")" compose down -v --remove-orphans >>"$LOG_DIR/down.log" 2>&1 ||
    log_error "level3: compose down for v$1 failed, see $LOG_DIR/down.log"
}

psql_c() { compose exec -T compute1 psql -h localhost -p 55433 -U cloud_admin -X -v ON_ERROR_STOP=1 postgres "$@"; }

wait_ready() {
  local cid rc=0
  cid="$(compose ps -aq compute_is_ready)"
  [[ -n "$cid" ]] || { echo "compute_is_ready container not created"; return 1; }
  timeout "$READY_TIMEOUT" docker wait "$cid" >"$LOG_DIR/wait.out" || rc=$?
  ((rc == 0)) || { echo "compute_is_ready not finished within ${READY_TIMEOUT}s (rc=$rc)"; return 1; }
  [[ "$(cat "$LOG_DIR/wait.out")" == 0 ]] || { echo "compute_is_ready exited $(cat "$LOG_DIR/wait.out")"; return 1; }
}

# step NAME CMD... -> runs CMD, reports pass or fail with its output; returns
# CMD's status. CMD runs in this shell (it may set globals), output via a file.
step() {
  local name="$1" out rc=0
  shift
  "$@" >"$LOG_DIR/step.out" 2>&1 || rc=$?
  out="$(cat "$LOG_DIR/step.out")"
  if ((rc == 0)); then report "$name" pass; else report "$name" fail "$out"; fi
  return "$rc"
}

write_read() {
  psql_c -c "CREATE TABLE l3_t (id int, v text)" -c "INSERT INTO l3_t VALUES (1, 'neon')" >/dev/null
  local got
  got="$(psql_c -At -c "SELECT id || ':' || v FROM l3_t")"
  [[ "$got" == "1:neon" ]] || { echo "read back '$got', expected '1:neon'"; return 1; }
}

# compose_dir NN -> the copy of upstream's compose dir major NN runs from
compose_dir() { echo "$L3_DIR/compose-v$1"; }

# prepare_compose NN -> compose_dir NN: upstream's compose dir with our
# override, its preloads cut to what the compute image of NN has
prepare_compose() {
  local d
  d="$(compose_dir "$1")"
  # chained: this runs inside step, where errexit is off
  cp -a "$BUILDDIR/src/neon/docker-compose" "$d" &&
    # the pageserver (non-root in the image) writes into its mounted config dir
    chmod -R a+rwX "$d/pageserver_config" &&
    cp "$ROOT/tests/level3.d/minio-override.yml" "$d/" &&
    strip_third_party_preloads "$d" "$(level3_keep_preloads "$1" "$EXT_DIR")"
}

test_major() {
  local nn="$1" exts e
  CUR_MAJOR="$nn"
  COMPOSE_DIR="$(compose_dir "$nn")"
  exts="$(level3_ext_cases "$nn" "$EXT_DIR")"
  STARTED+=("$nn")
  if step "v$nn:up" compose_up; then
    step "v$nn:write-read" write_read || true
    step "v$nn:extension" psql_c -c "CREATE EXTENSION neon_utils" || true
    for e in $exts; do
      step "v$nn:ext:$e" psql_c -c "CREATE EXTENSION \"$e\" CASCADE" || true
    done
  else
    report "v$nn:write-read" skip "v$nn:up failed"
    report "v$nn:extension" skip "v$nn:up failed"
    for e in $exts; do report "v$nn:ext:$e" skip "v$nn:up failed"; done
  fi
  if ((JUNIT_FAILURES > 0)); then
    mkdir -p "$OUT_LOGS"
    compose logs --no-color >"$OUT_LOGS/v$nn-compose.log" 2>&1 || true
  fi
  down "$nn"
}

compose_up() {
  prepare_compose "$CUR_MAJOR" || return 1
  # --build: upstream's compute_wrapper layer on top of our compute image
  compose up -d --build compute_is_ready >"$LOG_DIR/up-$CUR_MAJOR.log" 2>&1 ||
    { tail -n 30 "$LOG_DIR/up-$CUR_MAJOR.log"; return 1; }
  wait_ready
}

# finish -> fail unreported cases, write the XML. Idempotent; runs on any exit.
finish() {
  ((FINISHED)) && return 0
  FINISHED=1
  local want
  while IFS= read -r want; do
    [[ -n "$want" && "$REPORTED" != *$'\n'"$want"$'\n'* ]] || continue
    junit_case "$want" fail "not reported: level3 ended before this case ran"
  done <<<"$(level3_expected_cases "${MAJORS:-}" "${EXT_DIR:-}")"
  local rc=0
  junit_end "$BUILDDIR/test-results/level3.xml" || rc=1
  log_info "level3: $JUNIT_TESTS cases, $JUNIT_FAILURES failed, $JUNIT_SKIPPED skipped -> $BUILDDIR/test-results/level3.xml"
  return "$rc"
}

cleanup() {
  local rc=$? nn
  trap - EXIT INT TERM
  for nn in "${STARTED[@]}"; do down "$nn"; done
  finish || rc=1
  [[ ! -d "${L3_DIR:-/nonexistent}" ]] || docker run --label "$(build_label)" --rm -v "$L3_DIR:/l3" "$TOOLS_IMAGE" chown -R "$(id -u):$(id -g)" /l3 2>/dev/null || true
  [[ -z "${LOG_DIR:-}" ]] || rm -rf "$LOG_DIR"
  exit "$rc"
}

# preconditions -> inputs of the run, reported as case `setup`
preconditions() {
  [[ -d "$BUILDDIR/images" ]] || { echo "no images dir in $BUILDDIR"; return 1; }
  [[ -d "$BUILDDIR/src/neon/docker-compose" ]] || { echo "no src/neon/docker-compose in $BUILDDIR"; return 1; }
  MAJORS="$(normalize_majors "${PG_MAJORS_ARG:-$(discover_majors)}")" || { echo "bad or no PG_MAJORS: ${PG_MAJORS_ARG:-}"; return 1; }
  level3_expected_cases "$MAJORS" "$EXT_DIR" >/dev/null
  ensure_tools_image
}

main() {
  BUILDDIR="${1:-}"
  PG_MAJORS_ARG="${2:-}"
  [[ "$BUILDDIR" == /* ]] || die "usage: level3-images.sh ABSOLUTE_BUILDDIR [PG_MAJORS]" 2
  OUT_LOGS="$BUILDDIR/logs/level3"
  L3_DIR="$BUILDDIR/l3"
  EXT_DIR="$BUILDDIR/extensions"
  # a stale XML must never survive a run, whatever happens next
  rm -f "$BUILDDIR/test-results/level3.xml"
  mkdir -p "$BUILDDIR/test-results"
  LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/level3.XXXXXX")"
  trap cleanup EXIT
  trap 'exit 130' INT TERM
  junit_begin level3
  step setup preconditions || exit 1
  clear_dir "$OUT_LOGS"

  log_info "level3: images via compose for pg $MAJORS"
  step ports check_ports || { skip_rest; exit 1; }
  step images resolve_images_and_load || { skip_rest; exit 1; }

  clear_dir "$L3_DIR"
  mkdir -p "$L3_DIR"
  local nn
  for nn in $MAJORS; do test_major "$nn"; done
  if ((JUNIT_FAILURES == 0)); then rmdir "$OUT_LOGS" 2>/dev/null || true; fi
  ((JUNIT_FAILURES == 0))
}

resolve_images_and_load() { resolve_images && load_images; }

# skip_rest -> the cases that cannot run after a failed pre-check
skip_rest() {
  local c
  while IFS= read -r c; do
    [[ -n "$c" && "$REPORTED" != *$'\n'"$c"$'\n'* ]] && report "$c" skip "pre-check failed"
  done <<<"$(level3_expected_cases "$MAJORS" "$EXT_DIR")"
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
