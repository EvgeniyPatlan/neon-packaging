#!/usr/bin/env bash
# Resumable orchestrator: runs the packaging stages in order inside Docker.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common/versions.sh
source "$ROOT/common/versions.sh"
# shellcheck source=common/common-functions.sh
source "$ROOT/common/common-functions.sh"

STAGES=(builder-image postgres neon images test-l1 test-l2 test-l3)

usage() {
  cat <<USAGE
Usage: build-all.sh [options]
  --builddir=DIR       work directory (default: \$PWD/build)
  --repo=URL           neon git repository (default: $NEON_REPO)
  --branch=REF         neon branch/tag/sha (default: $NEON_BRANCH)
  --pg_majors=A,B,..   postgres majors (default: ${PG_MAJORS// /,})
  --stages=a,b,..      stages to run (default: all)
  --force              ignore stamps, re-run every selected stage
  --dry_run            print what would run, execute nothing
  --list_stages        print the stage names and exit
USAGE
}

# Per-stage own files, defined in one place. Directories are expanded to
# their files; missing paths are hashed as their literal names.
stage_files() {
  case "$1" in
    builder-image) echo docker/builder/Dockerfile ;;
    postgres) echo postgres build-all.sh common/common-functions.sh common/run-in-docker.sh ;;
    neon) echo neon ;;
    images) echo docker/storage docker/compute ;;
    test-l1) echo tests/level1-packages.sh tests/level1.d ;;
    test-l2) echo tests/level2-stack.sh ;;
    test-l3) echo tests/level3-images.sh ;;
    *) return 1 ;;
  esac
}

expand_paths() {
  local p
  for p in "$@"; do
    if [[ -d "$ROOT/$p" ]]; then
      find "$ROOT/$p" -type f | LC_ALL=C sort
    elif [[ -e "$ROOT/$p" ]]; then
      echo "$ROOT/$p"
    else
      echo "$p"
    fi
  done
}

stage_fn() { printf 'stage_%s\n' "${1//-/_}"; }

contains() {
  local needle="$1" x
  shift
  for x in "$@"; do [[ "$x" == "$needle" ]] && return 0; done
  return 1
}

parse_args() {
  BUILDDIR="$PWD/build" REPO="$NEON_REPO" BRANCH="$NEON_BRANCH"
  PG_SEL="${PG_MAJORS// /,}" STAGES_SEL="" FORCE=0 DRY=0 HASH_OF=""
  local arg
  for arg in "$@"; do
    case "$arg" in
      --builddir=*) BUILDDIR="${arg#*=}" ;;
      --repo=*) REPO="${arg#*=}" ;;
      --branch=*) BRANCH="${arg#*=}" ;;
      --pg_majors=*) PG_SEL="${arg#*=}" ;;
      --stages=*) STAGES_SEL="${arg#*=}" ;;
      --force) FORCE=1 ;;
      --dry_run) DRY=1 ;;
      --hash_of=*) HASH_OF="${arg#*=}" ;; # debugging/testing aid
      --list_stages) printf '%s\n' "${STAGES[@]}"; exit 0 ;;
      --help | -h) usage; exit 0 ;;
      *) usage >&2; die "unknown option: $arg" 2 ;;
    esac
  done
  [[ "$BUILDDIR" == /* ]] || die "--builddir must be an absolute path: $BUILDDIR" 2
  validate_selection
}

validate_selection() {
  local s m
  SELECTED=()
  if [[ -z "$STAGES_SEL" ]]; then
    SELECTED=("${STAGES[@]}")
  else
    for s in ${STAGES_SEL//,/ }; do
      contains "$s" "${STAGES[@]}" || die "unknown stage: $s (known: ${STAGES[*]})" 2
      SELECTED+=("$s")
    done
    # run in canonical order regardless of how they were listed
    local ordered=()
    for s in "${STAGES[@]}"; do
      ! contains "$s" "${SELECTED[@]}" || ordered+=("$s")
    done
    SELECTED=("${ordered[@]}")
  fi
  for m in ${PG_SEL//,/ }; do
    # shellcheck disable=SC2086  # PG_MAJORS is a space-separated list
    contains "$m" $PG_MAJORS || die "invalid pg major: $m (allowed: $PG_MAJORS)" 2
  done
  effective_majors
}

# Sets EFFECTIVE_MAJORS (space separated, sorted). The neon stage always needs
# PG 17 (walproposer-lib), so 17 is added when neon is selected.
effective_majors() {
  local majors
  read -r -a majors <<<"${PG_SEL//,/ }"
  if contains neon "${SELECTED[@]}" && ! contains 17 "${majors[@]}"; then
    log_info "neon stage selected: adding postgres 17 to pg_majors (walproposer-lib)"
    majors+=(17)
  fi
  EFFECTIVE_MAJORS="$(printf '%s\n' "${majors[@]}" | sort -un | tr '\n' ' ')"
  EFFECTIVE_MAJORS="${EFFECTIVE_MAJORS% }"
}

stage_hash() {
  local files paths
  read -r -a paths <<<"$(stage_files "$1")"
  mapfile -t files < <(expand_paths "${paths[@]}")
  inputs_hash "repo=$REPO" "branch=$BRANCH" "pg_majors=$EFFECTIVE_MAJORS" \
    "$ROOT/common/versions.sh" "${files[@]}"
}

# --- stages -----------------------------------------------------------
# Stages run in a subshell with errexit on (see run_stage): any failing
# command, `die` or `exit` fails the stage. They record produced files with
# `add_output PATH`, which appends to the file named by STAGE_OUTPUTS_FILE.
add_output() { printf '%s\n' "$1" >>"$STAGE_OUTPUTS_FILE"; }

stage_builder_image() {
  local image
  image="$(builder_image_tag)"
  if docker image inspect "$image" >/dev/null 2>&1; then
    log_info "builder image $image already present"
  else
    log_info "building builder image $image"
    build_builder_image
  fi
}

# --- postgres ---------------------------------------------------------
# Per major: (1) networked container fetches sources and builds the source
# package; (2) a kept container installs its Build-Depends and is committed
# as a deps image (reused while control + builder image are unchanged);
# (3) the binary build runs from that image with --network=none.

# pg_cmd NN FLAG... -> sets PG_CMD to the in-container builder invocation
pg_cmd() {
  local nn="$1"
  shift
  PG_CMD=(env "PG_SUBMODULE_URL=$PG_SUBMODULE_URL" "DEB_RELEASE_PG=$DEB_RELEASE_PG"
    "MAINTAINER=$MAINTAINER" "RUST_VERSION=$RUST_VERSION"
    /packaging/postgres/postgres_builder.sh --builddir=/build "--repo=$REPO"
    "--branch=$BRANCH" "--pg_major=$nn" "$@")
}

# pg_deps_tag NN BUILDER_IMAGE -> echoes neon-deps:pg-NN-<hash>
pg_deps_tag() {
  local nn="$1" builder="$2" tmp hash
  tmp="$(mktemp -d)"
  render_template "$ROOT/postgres/debian" "$tmp" "PG_MAJOR=$nn" "MAINTAINER=$MAINTAINER"
  hash="$(inputs_hash "$tmp/control" "$builder")"
  rm -rf "$tmp"
  printf 'neon-deps:pg-%s-%s\n' "$nn" "${hash:0:12}"
}

# pg_ensure_deps_image NN BUILDER_IMAGE TAG
pg_ensure_deps_image() {
  local nn="$1" builder="$2" tag="$3" name="pgdeps-$1"
  if docker image inspect "$tag" >/dev/null 2>&1; then
    log_info "postgres $nn: reusing deps image $tag"
    return 0
  fi
  docker rm -f "$name" >/dev/null 2>&1 || true
  (
    trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT
    pg_cmd "$nn" --install_deps=1
    "$ROOT/common/run-in-docker.sh" --keep --name="$name" "$builder" "$BUILDDIR" -- "${PG_CMD[@]}"
    docker commit "$name" "$tag" >/dev/null
    log_info "postgres $nn: committed deps image $tag"
  )
}

pg_build_major() {
  local nn="$1" builder="$2" tag version debs=() f
  log_info "postgres $nn: sources and source package"
  pg_cmd "$nn" --install_deps=1 --get_sources=1 --build_src_deb=1
  "$ROOT/common/run-in-docker.sh" "$builder" "$BUILDDIR" -- "${PG_CMD[@]}"
  tag="$(pg_deps_tag "$nn" "$builder")"
  pg_ensure_deps_image "$nn" "$builder" "$tag"
  log_info "postgres $nn: binary packages (no network)"
  pg_cmd "$nn" --build_deb=1
  "$ROOT/common/run-in-docker.sh" --network=none "$tag" "$BUILDDIR" -- "${PG_CMD[@]}"
  version="$(prop_get "$BUILDDIR/neon-postgresql-$nn.properties" VERSION)"
  shopt -s nullglob
  debs=("$BUILDDIR/deb/neon-postgresql-$nn"{,-*}"_${version}-${DEB_RELEASE_PG}."*.deb)
  shopt -u nullglob
  ((${#debs[@]} > 0)) || die "postgres $nn: no packages for $version in $BUILDDIR/deb"
  for f in "${debs[@]}"; do add_output "$f"; done
}

stage_postgres() {
  local builder nn
  builder="$(builder_image_tag)"
  docker image inspect "$builder" >/dev/null 2>&1 ||
    die "builder image $builder missing; run the builder-image stage"
  for nn in $EFFECTIVE_MAJORS; do
    pg_build_major "$nn" "$builder"
  done
}

stub() { log_info "stage $1: not implemented"; }
stage_neon() { stub neon; }
stage_images() { stub images; }
stage_test_l1() { stub test-l1; }
stage_test_l2() { stub test-l2; }
stage_test_l3() { stub test-l3; }

# --- driver -----------------------------------------------------------

stage_reason() {
  local stage="$1" hash="$2"
  if ((FORCE)); then echo forced
  elif stage_is_current "$BUILDDIR/.stamps" "$stage" "$hash"; then echo current-skip
  else echo stale
  fi
}

run_stage() {
  local stage="$1" hash="$2" log="$BUILDDIR/logs/$1.log" rc=0 outputs=()
  STAGE_OUTPUTS_FILE="$(mktemp "$BUILDDIR/.stamps/.outputs.XXXXXX")"
  export STAGE_OUTPUTS_FILE
  log_info "stage $stage: start (log: $log)"
  # Subshell: errexit is active and `exit`/`die` only end the stage. It must
  # not be a condition of `if`/`||`, or errexit would be suppressed.
  set +e
  (
    set -e
    "$(stage_fn "$stage")"
  ) 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  set -e
  if ((rc != 0)); then
    rm -f "$STAGE_OUTPUTS_FILE"
    die "stage $stage failed, see $log"
  fi
  mapfile -t outputs <"$STAGE_OUTPUTS_FILE"
  rm -f "$STAGE_OUTPUTS_FILE"
  stage_mark_done "$BUILDDIR/.stamps" "$stage" "$hash" "${outputs[@]}"
  log_info "stage $stage: done"
}

write_manifest() {
  local image
  image="$(builder_image_tag)"
  prop_set "$BUILDDIR/build-all.properties" NEON_REPO "$REPO"
  prop_set "$BUILDDIR/build-all.properties" NEON_REF "$BRANCH"
  prop_set "$BUILDDIR/build-all.properties" BUILDER_IMAGE "$image"
  "$ROOT/common/run-in-docker.sh" "$image" "$BUILDDIR" -- \
    /packaging/common/write-manifest.sh /build
}

main() {
  parse_args "$@"
  if [[ -n "$HASH_OF" ]]; then
    stage_files "$HASH_OF" >/dev/null || die "unknown stage: $HASH_OF" 2
    stage_hash "$HASH_OF"
    return 0
  fi
  log_info "effective pg_majors: $EFFECTIVE_MAJORS"
  local stage hash reason ran=0
  if ((DRY)); then
    for stage in "${SELECTED[@]}"; do
      hash="$(stage_hash "$stage")"
      reason="$(stage_reason "$stage" "$hash")"
      echo "would run: $stage ($reason)"
    done
    return 0
  fi
  mkdir -p "$BUILDDIR/logs" "$BUILDDIR/.stamps"
  for stage in "${SELECTED[@]}"; do
    hash="$(stage_hash "$stage")"
    reason="$(stage_reason "$stage" "$hash")"
    if [[ "$reason" == current-skip ]]; then
      log_info "stage $stage: up to date, skipping"
      continue
    fi
    run_stage "$stage" "$hash"
    ran=1
  done
  if ((ran)); then
    write_manifest
  else
    log_info "nothing to do"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
