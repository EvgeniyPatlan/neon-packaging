#!/usr/bin/env bash
# Verification level 1: static and install-time checks of the built debs.
# Usage: level1-packages.sh BUILDDIR [EXT_LIST]
# Reads BUILDDIR/repo (flat apt repo), BUILDDIR/neon-postgresql-NN.properties,
# tests/level1.d/*.list and EXT_LIST (default BUILDDIR/extensions/level1.list,
# the extensions stage's list; skipped when absent), writes
# BUILDDIR/test-results/level1.xml, exits 1 if any case failed.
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
# shellcheck source=tests/lib/run-group.sh
source "$ROOT/tests/lib/run-group.sh"

LOG_DIR=""
L1_LIST_DIR="$ROOT/tests/level1.d"
L1_EXT_LIST=""

# docker_level1 IMAGE ARG... -> runs tests/lib/level1-container.sh ARG... in a
# throwaway container (no name, --rm) with the standard read-only mounts
# (L1_EXT_LIST only when it exists: docker would create a missing source as
# a directory); DOCKER_EXTRA holds additional docker options (e.g. -e KEY=VAL).
DOCKER_EXTRA=()
docker_level1() {
  local image="$1" ext=()
  shift
  [[ ! -f "$L1_EXT_LIST" ]] || ext=(-v "$L1_EXT_LIST:/level1-ext.list:ro")
  docker run --label "$(build_label)" --rm -v "$REPO_DIR:/repo:ro" -v "$ROOT/tests:/tests:ro" \
    -v "$L1_LIST_DIR:/level1.d:ro" "${ext[@]}" "${DOCKER_EXTRA[@]}" \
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

# Sets MAJORS (space separated, from the properties files) and PKGS (every
# non-dbgsym package in the repo). build-all.sh prunes stale outputs and
# mirrors deb/ to repo/, so the repo holds one version per package, and
# installing them all together also proves they have no file conflicts.
discover_majors() {
  local f nn
  MAJORS=""
  for f in "$BUILDDIR"/neon-postgresql-*.properties; do
    [[ -e "$f" ]] || continue
    nn="$(prop_get "$f" PG_MAJOR)"
    MAJORS+="${MAJORS:+ }$nn"
  done
  [[ -n "$MAJORS" ]] || die "no neon-postgresql-NN.properties in $BUILDDIR" 1
  PKGS="$(deb_packages | paste -sd' ')"
}

# expected_per_deb PREFIX -> one case name PREFIX:<deb> per deb in the repo
expected_per_deb() {
  local f
  for f in "$REPO_DIR"/*.deb; do echo "$1:$(basename "$f")"; done
}

# expected_all -> the case names the combined container must report
expected_all() {
  local nn name
  echo install:all
  for nn in $MAJORS; do
    echo "version:v$nn"
    echo "ldd:v$nn"
    while read -r name _; do echo "create-extension:v$nn:$name"; done < <(entries_for "$nn" "$L1_LIST_DIR" "$L1_EXT_LIST")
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
  L1_EXT_LIST="${2:-$BUILDDIR/extensions/level1.list}"
  compgen -G "$REPO_DIR/*.deb" >/dev/null || die "no debs in $REPO_DIR" 1
  [[ -f "$REPO_DIR/Packages" ]] || die "$REPO_DIR/Packages missing (not an apt repo)" 1
  discover_majors
  list_entries "$L1_LIST_DIR" "$L1_EXT_LIST" >/dev/null || die "invalid level 1 extension list (see above)" 1
  LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/level1.XXXXXX")"
  trap 'rm -rf "$LOG_DIR"' EXIT
  junit_begin level1

  local builder pkg
  builder="$(builder_image_tag)"
  docker image inspect "$builder" >/dev/null 2>&1 ||
    die "builder image $builder missing; run the builder-image stage" 1

  log_info "level1: lintian"
  run_group lintian "$(expected_per_deb lintian)" docker_level1 "$builder" lintian
  # lintian's custom-library-search-path override hides RUNPATHs: check every ELF directly
  log_info "level1: runpath"
  run_group runpath "$(expected_per_deb runpath)" docker_level1 "$builder" runpath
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
