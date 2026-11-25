#!/usr/bin/env bash
# Verification level 1: static and install-time checks of the built debs.
# Usage: level1-packages.sh BUILDDIR
# Reads BUILDDIR/repo (flat apt repo) and BUILDDIR/neon-postgresql-NN.properties,
# writes BUILDDIR/test-results/level1.xml, exits 1 if any case failed.
# Needs only bash and docker; every check runs in a throwaway container.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=common/versions.sh
source "$ROOT/common/versions.sh"
# shellcheck source=common/common-functions.sh
source "$ROOT/common/common-functions.sh"
# shellcheck source=tests/lib/junit.sh
source "$ROOT/tests/lib/junit.sh"
# shellcheck source=tests/lib/level1-lists.sh
source "$ROOT/tests/lib/level1-lists.sh"

TAB=$'\t'
LOG_DIR=""

# run_group GROUP EXPECTED CMD... -> runs CMD, feeds each @@CASE@@ line to
# junit_case. EXPECTED is a newline-separated list of case names the group
# must report. A non-zero exit, or an expected case that never showed up
# (truncated or crashed container), is recorded as a failure.
run_group() {
  local group="$1" expected="$2" log="$LOG_DIR/$1.log" rc=0 marker name status msg want
  local reported=$'\n'
  shift 2
  "$@" >"$log" 2>&1 || rc=$?
  cat "$log" >&2
  while IFS="$TAB" read -r marker name status msg; do
    [[ "$marker" == "@@CASE@@" ]] || continue
    msg="$(printf '%s' "$msg" | tr '\036' '\n')"
    junit_case "$name" "$status" "$msg"
    reported+="$name"$'\n'
  done <"$log"
  while IFS= read -r want; do
    [[ -n "$want" && "$reported" != *$'\n'"$want"$'\n'* ]] || continue
    junit_case "$want" fail "not reported: container for $group exited $rc: $(tail -n 20 "$log")"
  done <<<"$expected"
  if ((rc != 0)); then
    junit_case "container:$group" fail "container exited $rc: $(tail -n 20 "$log")"
  fi
}

# docker_level1 IMAGE ARG... -> runs tests/lib/level1-container.sh ARG... in a
# throwaway container (no name, --rm) with the standard read-only mounts;
# DOCKER_EXTRA holds additional docker options (e.g. -e KEY=VAL).
DOCKER_EXTRA=()
docker_level1() {
  local image="$1"
  shift
  docker run --rm -v "$REPO_DIR:/repo:ro" -v "$ROOT/tests:/tests:ro" \
    -v "$ROOT/tests/level1.d:/level1.d:ro" "${DOCKER_EXTRA[@]}" \
    --entrypoint /tests/lib/level1-container.sh "$image" "$@"
}

# deb_packages -> package names of the non-dbgsym debs in the repo
deb_packages() {
  local f
  for f in "$REPO_DIR"/*.deb; do
    [[ "$f" != *-dbgsym_* ]] || continue
    basename "$f" | sed 's/_.*//'
  done | sort -u
}

# Sets MAJORS (space separated) and PKGS (everything the properties files
# describe) so a stray bad deb in the repo cannot break the combined install.
discover_majors() {
  local f nn
  MAJORS="" PKGS="neon-storage neon-compute-tools neon-local-tools"
  for f in "$BUILDDIR"/neon-postgresql-*.properties; do
    [[ -e "$f" ]] || continue
    nn="$(prop_get "$f" PG_MAJOR)"
    MAJORS+="${MAJORS:+ }$nn"
    PKGS+=" neon-postgresql-$nn neon-postgresql-$nn-dev neon-postgresql-$nn-neon neon-postgresql-$nn-walredo"
  done
  [[ -n "$MAJORS" ]] || die "no neon-postgresql-NN.properties in $BUILDDIR" 1
}

# expected_lintian -> one case name per deb in the repo
expected_lintian() {
  local f
  for f in "$REPO_DIR"/*.deb; do echo "lintian:$(basename "$f")"; done
}

# expected_all -> the case names the combined container must report
expected_all() {
  local nn name
  echo install:all
  for nn in $MAJORS; do
    echo "version:v$nn"
    echo "ldd:v$nn"
    while read -r name _; do echo "create-extension:v$nn:$name"; done < <(list_entries "$ROOT/tests/level1.d")
  done
  echo ldd:bin
}

# set_all_env -> DOCKER_EXTRA for the "all" container
set_all_env() {
  local nn
  DOCKER_EXTRA=(-e "MAJORS=$MAJORS" -e "PKGS=$PKGS")
  for nn in $MAJORS; do
    DOCKER_EXTRA+=(-e "PG_SHA_$nn=$(prop_get "$BUILDDIR/neon-postgresql-$nn.properties" PG_SHA)")
  done
}

main() {
  BUILDDIR="${1:-}"
  [[ "$BUILDDIR" == /* ]] || die "usage: level1-packages.sh ABSOLUTE_BUILDDIR" 2
  REPO_DIR="$BUILDDIR/repo"
  compgen -G "$REPO_DIR/*.deb" >/dev/null || die "no debs in $REPO_DIR" 1
  [[ -f "$REPO_DIR/Packages" ]] || die "$REPO_DIR/Packages missing (not an apt repo)" 1
  discover_majors
  LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/level1.XXXXXX")"
  trap 'rm -rf "$LOG_DIR"' EXIT
  junit_begin level1

  local builder pkg
  builder="$(builder_image_tag)"
  docker image inspect "$builder" >/dev/null 2>&1 ||
    die "builder image $builder missing; run the builder-image stage" 1

  log_info "level1: lintian"
  run_group lintian "$(expected_lintian)" docker_level1 "$builder" lintian
  while IFS= read -r pkg; do
    log_info "level1: install $pkg"
    run_group "install-$pkg" "install:$pkg" docker_level1 "$DEBIAN_IMAGE" install "$pkg"
  done < <(deb_packages)
  log_info "level1: version, ldd, create-extension (all packages installed)"
  set_all_env
  run_group all "$(expected_all)" docker_level1 "$DEBIAN_IMAGE" all

  local rc=0
  junit_end "$BUILDDIR/test-results/level1.xml" || rc=1
  log_info "level1: $JUNIT_TESTS cases, $JUNIT_FAILURES failed, $JUNIT_SKIPPED skipped -> $BUILDDIR/test-results/level1.xml"
  return "$rc"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
