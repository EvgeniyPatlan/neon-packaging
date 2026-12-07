#!/usr/bin/env bash
# Resumable orchestrator: runs the packaging stages in order inside Docker.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common/versions.sh
source "$ROOT/common/versions.sh"
# shellcheck source=common/common-functions.sh
source "$ROOT/common/common-functions.sh"
# shellcheck source=tests/lib/level3-lib.sh
source "$ROOT/tests/lib/level3-lib.sh"
# shellcheck source=extensions/lib/stage.sh
source "$ROOT/extensions/lib/stage.sh"

STAGES=(builder-image postgres neon extensions images test-l1 test-l2 test-l3)

usage() {
  cat <<USAGE
Usage: build-all.sh [options]
  --builddir=DIR       work directory (default: \$PWD/build)
  --repo=URL           neon git repository (default: $NEON_REPO)
  --branch=REF         neon branch/tag/sha (default: $NEON_BRANCH)
  --pg_majors=A,B,..   postgres majors (default: ${PG_MAJORS// /,})
  --stages=a,b,..      stages to run (default: all)
  --extensions=SEL     all, none or a,b,.. (closed over depends:; default: all)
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
    postgres) echo postgres build-all.sh common/common-functions.sh common/run-in-docker.sh \
      docker/builder/Dockerfile ;;
    neon) echo neon docker/builder/Dockerfile build-all.sh common/common-functions.sh common/run-in-docker.sh ;;
    extensions) echo extensions common/extensions.yaml common/common-functions.sh common/run-in-docker.sh \
      docker/builder/Dockerfile build-all.sh ;;
    images) echo docker/storage docker/compute docker/builder/Dockerfile build-all.sh common extensions/lib/stage.sh ;;
    test-l1) echo tests/level1-packages.sh tests/lib tests/lintian tests/level1.d common/versions.sh ;;
    test-l2) echo tests/level2-stack.sh tests/lib/level2-container.sh tests/lib/level2-cases.sh \
      tests/lib/run-group.sh tests/lib/case-emit.sh tests/lib/junit.sh tests/lib/majors.sh common/versions.sh \
      common/common-functions.sh ;;
    test-l3) echo tests/level3-images.sh tests/lib/level3-lib.sh tests/lib/level1-lists.sh tests/lib/majors.sh tests/lib/junit.sh \
      common/versions.sh common/common-functions.sh docker/tools tests/level3.d ;;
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
  PG_SEL="${PG_MAJORS// /,}" STAGES_SEL="" FORCE=0 DRY=0 HASH_OF="" EXTENSIONS=all
  local arg
  for arg in "$@"; do
    case "$arg" in
      --builddir=*) BUILDDIR="${arg#*=}" ;;
      --repo=*) REPO="${arg#*=}" ;;
      --branch=*) BRANCH="${arg#*=}" ;;
      --pg_majors=*) PG_SEL="${arg#*=}" ;;
      --stages=*) STAGES_SEL="${arg#*=}" ;;
      --extensions=*) EXTENSIONS="${arg#*=}" ;;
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
  # Stamps hash the commit, not the branch name: a moved branch must rebuild.
  REF_SHA="$(resolve_ref "$REPO" "$BRANCH")"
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
  validate_extensions_sel
  effective_majors
}

# Sets EFFECTIVE_MAJORS (space separated, sorted). The neon stage needs every
# supported major (postgres_ffi compiles against v14..v18 headers and
# neon-storage depends on all walredo packages), so selecting neon selects
# all of PG_MAJORS. EXT_MAJORS (the extensions stage) is never widened.
effective_majors() {
  local majors
  read -r -a majors <<<"${PG_SEL//,/ }"
  EXT_MAJORS="$(printf '%s\n' "${majors[@]}" | sort -un | tr '\n' ' ')"
  EXT_MAJORS="${EXT_MAJORS% }"
  if contains neon "${SELECTED[@]}"; then
    # shellcheck disable=SC2206  # PG_MAJORS is a space-separated list
    local all=($PG_MAJORS)
    if [[ "$(printf '%s\n' "${majors[@]}" | sort -un)" != "$(printf '%s\n' "${all[@]}" | sort -un)" ]]; then
      log_info "neon stage selected: building all pg_majors ($PG_MAJORS); postgres_ffi needs every major"
    fi
    majors=("${all[@]}")
  fi
  EFFECTIVE_MAJORS="$(printf '%s\n' "${majors[@]}" | sort -un | tr '\n' ' ')"
  EFFECTIVE_MAJORS="${EFFECTIVE_MAJORS% }"
}

# Build outputs of earlier stages that a stage consumes (hashed by content).
stage_consumes() {
  case "$1" in
    neon) pg_dev_debs ;;
    extensions) pg_dev_debs "$EXT_MAJORS" ;;
    images) image_debs; ext_image_debs ;;
    test-l1) repo_debs; echo "$BUILDDIR/extensions/level1.list" ;;
    test-l2) repo_debs ;;
    test-l3) image_artifacts; echo "$BUILDDIR/extensions/level1.list" ;;
    *) ;;
  esac
}

stage_hash() {
  local files paths consumed stage_majors="$EFFECTIVE_MAJORS" extra=()
  if [[ "$1" == extensions ]]; then stage_majors="$EXT_MAJORS" extra=("extensions=$EXTENSIONS"); fi
  read -r -a paths <<<"$(stage_files "$1")"
  mapfile -t files < <(expand_paths "${paths[@]}")
  mapfile -t consumed < <(stage_consumes "$1")
  inputs_hash "repo=$REPO" "branch=$BRANCH" "ref_sha=$REF_SHA" "builder=$(builder_image_tag)" "pg_majors=$stage_majors" \
    "${extra[@]}" "$ROOT/common/versions.sh" "${files[@]}" "${consumed[@]}"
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

# --- three-container build -------------------------------------------
# Shared by the postgres and neon stages: (1) a networked container fetches
# sources and builds the source package; (2) a kept container installs the
# Build-Depends and is committed as a deps image (reused while its tag, which
# hashes the inputs, is unchanged); (3) the binary build runs from that image
# with --network=none.
#
# The deps container gets a name unique to this build dir and process, so
# concurrent jobs never collide, and only that container is ever removed.

# deps_container_prefix -> echoes the deps container name prefix for BUILDDIR
deps_container_prefix() {
  local h
  h="$(inputs_hash "builddir=$BUILDDIR")"
  printf 'neon-pkg-deps-%s-' "${h:0:10}"
}

# three_container_build LABEL BUILDER DEPS_TAG CMDFN [CMDFN_ARG...]
# CMDFN is called as `CMDFN CMDFN_ARG... FLAG...` and must set BUILD_CMD to
# the in-container builder invocation.
three_container_build() {
  local label="$1" builder="$2" tag="$3" cmdfn="$4"
  shift 4
  log_info "$label: sources and source package"
  "$cmdfn" "$@" --install_deps=1 --get_sources=1 --build_src_deb=1
  "$ROOT/common/run-in-docker.sh" "$builder" "$BUILDDIR" -- "${BUILD_CMD[@]}"
  ensure_deps_image "$label" "$builder" "$tag" "$cmdfn" "$@"
  log_info "$label: binary packages (no network)"
  "$cmdfn" "$@" --build_deb=1
  "$ROOT/common/run-in-docker.sh" --network=none "$tag" "$BUILDDIR" -- "${BUILD_CMD[@]}"
}

# ensure_deps_image LABEL BUILDER TAG CMDFN [CMDFN_ARG...]
ensure_deps_image() {
  local label="$1" builder="$2" tag="$3" cmdfn="$4" name
  shift 4
  if docker image inspect "$tag" >/dev/null 2>&1; then
    log_info "$label: reusing deps image $tag"
    return 0
  fi
  name="$(deps_container_prefix)${label//[^a-zA-Z0-9_.-]/_}-$$"
  (
    trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT
    "$cmdfn" "$@" --install_deps=1
    "$ROOT/common/run-in-docker.sh" --keep --name="$name" "$builder" "$BUILDDIR" -- "${BUILD_CMD[@]}"
    docker commit "$name" "$tag" >/dev/null
    log_info "$label: committed deps image $tag"
  )
}

require_builder_image() {
  local builder
  builder="$(builder_image_tag)"
  docker image inspect "$builder" >/dev/null 2>&1 ||
    die "builder image $builder missing; run the builder-image stage"
  printf '%s\n' "$builder"
}

# collect_debs LABEL VERSION RELEASE PKG... -> add_output for every
# PKG[-dbgsym]_VERSION-RELEASE.*.deb in $BUILDDIR/deb; dies if a PKG is missing
collect_debs() {
  local label="$1" version="$2" release="$3" pkg f debs
  shift 3
  shopt -s nullglob
  for pkg in "$@"; do
    debs=("$BUILDDIR/deb/${pkg}_${version}-${release}."*.deb)
    ((${#debs[@]} > 0)) || die "$label: no $pkg package for $version in $BUILDDIR/deb"
    debs+=("$BUILDDIR/deb/${pkg}-dbgsym_${version}-${release}."*.deb)
    for f in "${debs[@]}"; do add_output "$f"; done
  done
  shopt -u nullglob
}

# --- postgres ---------------------------------------------------------

# pg_cmd NN FLAG... -> sets BUILD_CMD to the in-container builder invocation
pg_cmd() {
  local nn="$1"
  shift
  BUILD_CMD=(env "PG_SUBMODULE_URL=$PG_SUBMODULE_URL" "DEB_RELEASE_PG=$DEB_RELEASE_PG"
    "MAINTAINER=$MAINTAINER" "RUST_VERSION=$RUST_VERSION"
    /packaging/postgres/postgres_builder.sh --builddir=/build "--repo=$REPO"
    "--branch=$BRANCH" "--ref_sha=$REF_SHA" "--pg_major=$nn" "$@")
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

stage_postgres() {
  local builder nn version
  builder="$(require_builder_image)"
  for nn in $EFFECTIVE_MAJORS; do
    three_container_build "postgres $nn" "$builder" "$(pg_deps_tag "$nn" "$builder")" pg_cmd "$nn"
    version="$(prop_get "$BUILDDIR/neon-postgresql-$nn.properties" VERSION)"
    collect_debs "postgres $nn" "$version" "$DEB_RELEASE_PG" \
      "neon-postgresql-$nn" "neon-postgresql-$nn-dev"
  done
}

# --- neon -------------------------------------------------------------

# pg_dev_debs [MAJORS] -> echoes the neon-postgresql-NN-dev debs in repo/ that
# the neon and extensions stages build against (one per major, default the
# effective majors; the literal expected name when it is missing, so a later
# postgres build changes the hash).
pg_dev_debs() {
  local nn version f
  shopt -s nullglob
  for nn in ${1:-$EFFECTIVE_MAJORS}; do
    version="$(prop_get "$BUILDDIR/neon-postgresql-$nn.properties" VERSION 2>/dev/null || echo missing)"
    f=("$BUILDDIR/repo/neon-postgresql-$nn-dev_${version}-${DEB_RELEASE_PG}."*.deb)
    if ((${#f[@]} > 0)); then
      printf '%s\n' "${f[-1]}"
    else
      printf 'missing:neon-postgresql-%s-dev_%s\n' "$nn" "$version"
    fi
  done
  shopt -u nullglob
}

# neon_cmd FLAG... -> sets BUILD_CMD to the in-container builder invocation
neon_cmd() {
  BUILD_CMD=(env "PG_MAJORS=$EFFECTIVE_MAJORS" "DEB_RELEASE_NEON=$DEB_RELEASE_NEON"
    "MAINTAINER=$MAINTAINER" "RUST_VERSION=$RUST_VERSION"
    /packaging/neon/neon_builder.sh --builddir=/build "--repo=$REPO"
    "--branch=$BRANCH" "--ref_sha=$REF_SHA" "$@")
}

# neon_deps_tag BUILDER_IMAGE -> echoes neon-deps:neon-<hash>; the hash covers
# the rendered control file, the builder image and the -dev debs installed.
neon_deps_tag() {
  local builder="$1" tmp hash devs
  tmp="$(mktemp -d)"
  # shellcheck source=neon/neon-debian.sh
  source "$ROOT/neon/neon-debian.sh"
  # shellcheck disable=SC2086  # EFFECTIVE_MAJORS is a space-separated list
  render_neon_debian "$ROOT/neon/debian" "$tmp" "$MAINTAINER" $EFFECTIVE_MAJORS
  mapfile -t devs < <(pg_dev_debs)
  hash="$(inputs_hash "$tmp/control" "$builder" "${devs[@]}")"
  rm -rf "$tmp"
  printf 'neon-deps:neon-%s\n' "${hash:0:12}"
}

stage_neon() {
  local builder dev version nn pkgs
  builder="$(require_builder_image)"
  while IFS= read -r dev; do
    [[ "$dev" != missing:* ]] ||
      die "neon: ${dev#missing:} not in $BUILDDIR/repo; run the postgres stage for: $EFFECTIVE_MAJORS"
  done < <(pg_dev_debs)
  three_container_build neon "$builder" "$(neon_deps_tag "$builder")" neon_cmd
  version="$(prop_get "$BUILDDIR/neon.properties" VERSION)"
  pkgs=(neon-storage neon-compute-tools neon-local-tools)
  for nn in $EFFECTIVE_MAJORS; do
    pkgs+=("neon-postgresql-$nn-neon" "neon-postgresql-$nn-walredo")
  done
  collect_debs neon "$version" "$DEB_RELEASE_NEON" "${pkgs[@]}"
}

# --- extensions -------------------------------------------------------
# The stage itself is in extensions/lib/stage.sh.

# ext_cmd TOOL NN ARG... -> sets BUILD_CMD to run extensions/TOOL
# (extension_builder.sh or run-batch.sh) in the container for major NN.
# EXT_MANIFEST_OVERRIDE (tests only) is passed on as EXT_MANIFEST.
ext_cmd() {
  local tool="$1" nn="$2"
  shift 2
  BUILD_CMD=(env "DEB_RELEASE_EXT=$DEB_RELEASE_EXT" "MAINTAINER=$MAINTAINER")
  if [[ -n "${EXT_MANIFEST_OVERRIDE:-}" ]]; then BUILD_CMD+=("EXT_MANIFEST=$EXT_MANIFEST_OVERRIDE"); fi
  BUILD_CMD+=("/packaging/extensions/$tool" --builddir=/build "--repo=$REPO" "--branch=$BRANCH"
    "--ref_sha=$REF_SHA" "--pg_major=$nn" "$@")
}

# --- images -----------------------------------------------------------

# image_debs -> echoes the repo/ debs the images are built from (the literal
# expected name when missing, so building them later changes the hash).
image_debs() {
  local nn pv nv names=() n f name ver rel
  nv="$(prop_get "$BUILDDIR/neon.properties" VERSION 2>/dev/null || echo missing)"
  for n in neon-storage neon-compute-tools; do names+=("$n:$nv:$DEB_RELEASE_NEON"); done
  for nn in $EFFECTIVE_MAJORS; do
    pv="$(prop_get "$BUILDDIR/neon-postgresql-$nn.properties" VERSION 2>/dev/null || echo missing)"
    names+=("neon-postgresql-$nn:$pv:$DEB_RELEASE_PG"
      "neon-postgresql-$nn-neon:$nv:$DEB_RELEASE_NEON"
      "neon-postgresql-$nn-walredo:$nv:$DEB_RELEASE_NEON")
  done
  shopt -s nullglob
  for n in "${names[@]}"; do
    IFS=: read -r name ver rel <<<"$n"
    f=("$BUILDDIR/repo/${name}_${ver}-${rel}."*.deb)
    if ((${#f[@]} > 0)); then printf '%s\n' "${f[-1]}"; else printf 'missing:%s_%s\n' "$name" "$ver"; fi
  done
  shopt -u nullglob
}

# save_image TAG NAME BUILDER -> images/NAME.tar.zst and images/NAME.tag.
# zstd is not required on the host: it runs in the builder image, and the
# output is written by the host shell so it belongs to the host user.
save_image() {
  local tag="$1" name="$2" builder="$3" out="$BUILDDIR/images"
  docker save "$tag" | docker run --label "$(build_label)" --rm -i "$builder" zstd -T0 -q >"$out/$name.tar.zst.part"
  mv "$out/$name.tar.zst.part" "$out/$name.tar.zst"
  printf '%s\n' "$tag" >"$out/$name.tag"
  add_output "$out/$name.tar.zst"
  add_output "$out/$name.tag"
}

# build_image TAG CTX DOCKERFILE [BUILD_ARG...]
build_image() {
  local tag="$1" ctx="$2" dockerfile="$3"
  shift 3
  local args=() a
  for a in "$@"; do args+=(--build-arg "$a"); done
  log_info "building image $tag"
  DOCKER_BUILDKIT=1 docker build "${args[@]}" -t "$tag" -f "$ctx/$dockerfile" "$ctx"
}

# require_buildx -> dies unless the docker buildx plugin works (BuildKit
# builds need it; Docker 23+ refuses `docker build` without it).
require_buildx() {
  docker buildx version >/dev/null 2>&1 ||
    die "docker buildx plugin is missing or broken; the images stage needs it. Install docker-buildx-plugin (Docker's apt repo) or docker-buildx (Debian)" 1
}

stage_images() {
  local builder dev version nn tag ctx
  require_buildx
  builder="$(require_builder_image)"
  while IFS= read -r dev; do
    [[ "$dev" != missing:* ]] ||
      die "images: ${dev#missing:} not in $BUILDDIR/repo; run the postgres and neon stages"
  done < <(image_debs)
  ext_images_precheck
  version="$(prop_get "$BUILDDIR/neon.properties" VERSION)"
  version="${version#1:}"
  mkdir -p "$BUILDDIR/images"
  # Context under BUILDDIR (not /tmp): hard links to repo/ keep it cheap.
  # The EXIT trap fires after this function returns, so it needs a global.
  IMAGES_CTX="$(mktemp -d "$BUILDDIR/.images-ctx.XXXXXX")"
  trap 'rm -rf "$IMAGES_CTX"' EXIT
  ctx="$IMAGES_CTX"
  cp -al "$BUILDDIR/repo" "$ctx/repo" 2>/dev/null || cp -a "$BUILDDIR/repo" "$ctx/repo"
  cp "$ROOT/docker/storage/Dockerfile" "$ctx/Dockerfile.storage"
  cp "$ROOT/docker/compute/Dockerfile" "$ctx/Dockerfile.compute"
  tag="$IMAGE_PREFIX/neon:$version"
  build_image "$tag" "$ctx" Dockerfile.storage "DEBIAN_SLIM_IMAGE=$DEBIAN_SLIM_IMAGE" "PG_MAJORS=$EFFECTIVE_MAJORS"
  save_image "$tag" "neon_$version" "$builder"
  for nn in $EFFECTIVE_MAJORS; do
    tag="$IMAGE_PREFIX/compute-node-v$nn:$version"
    build_image "$tag" "$ctx" Dockerfile.compute "DEBIAN_SLIM_IMAGE=$DEBIAN_SLIM_IMAGE" "PG_MAJOR=$nn" \
      "EXT_PACKAGES=$(ext_image_packages "$nn")"
    save_image "$tag" "compute-node-v${nn}_$version" "$builder"
  done
}

# --- test-l1 ----------------------------------------------------------

# repo_debs -> every deb in repo/ (level 1 checks them all, dbgsym included);
# a placeholder when there are none, so building them later changes the hash.
repo_debs() {
  local f
  shopt -s nullglob
  local debs=("$BUILDDIR/repo/"*.deb)
  shopt -u nullglob
  if ((${#debs[@]} == 0)); then
    echo "missing:repo-debs"
    return 0
  fi
  for f in "${debs[@]}"; do echo "$f"; done
}

# The XML is written even when cases fail; the stage then fails via set -e.
stage_test_l1() {
  local rc=0
  mkdir -p "$BUILDDIR/test-results"
  "$ROOT/tests/level1-packages.sh" "$BUILDDIR" "$BUILDDIR/extensions/level1.list" || rc=$?
  [[ ! -f "$BUILDDIR/test-results/level1.xml" ]] || add_output "$BUILDDIR/test-results/level1.xml"
  return "$rc"
}

# --- test-l2 ----------------------------------------------------------

# neon_local stack for the effective majors; XML and failure logs as in
# test-l1 (logs land in logs/level2/).
stage_test_l2() {
  local rc=0
  mkdir -p "$BUILDDIR/test-results"
  "$ROOT/tests/level2-stack.sh" "$BUILDDIR" "$EFFECTIVE_MAJORS" || rc=$?
  [[ ! -f "$BUILDDIR/test-results/level2.xml" ]] || add_output "$BUILDDIR/test-results/level2.xml"
  return "$rc"
}

# --- test-l3 ----------------------------------------------------------

# image_artifacts -> the image tarballs and tag files level 3 loads; a
# placeholder when there are none, so building them later changes the hash.
image_artifacts() {
  local f any=0 version
  version="$(current_image_version "$BUILDDIR" 2>/dev/null)" || version=missing
  while IFS= read -r f; do
    any=1
    echo "$f"
    [[ ! -f "${f%.tar.zst}.tag" ]] || echo "${f%.tar.zst}.tag"
  done < <(image_files "$BUILDDIR" "$EFFECTIVE_MAJORS" "$version")
  ((any)) || echo "missing:images"
}

# compose up of the built images; XML and failure logs as in test-l2 (logs
# land in logs/level3/).
stage_test_l3() {
  local rc=0
  mkdir -p "$BUILDDIR/test-results"
  "$ROOT/tests/level3-images.sh" "$BUILDDIR" "$EFFECTIVE_MAJORS" || rc=$?
  [[ ! -f "$BUILDDIR/test-results/level3.xml" ]] || add_output "$BUILDDIR/test-results/level3.xml"
  return "$rc"
}

# --- driver -----------------------------------------------------------

stage_reason() {
  local stage="$1" hash="$2"
  if ((FORCE)); then echo forced
  elif stage_is_current "$BUILDDIR/.stamps" "$stage" "$hash"; then echo current-skip
  else echo stale
  fi
}

# prune_stale_outputs STAGE NEW_OUTPUTS_FILE -> after STAGE ran successfully,
# removes the files its previous stamp recorded that the new run did not
# produce, then makes repo/ match deb/. Only files that the stage itself
# recorded are removed (never by name pattern: neon-postgresql-17-neon shares
# a prefix with neon-postgresql-17), only regular files inside BUILDDIR, and
# never a file that another stage's stamp lists.
prune_stale_outputs() {
  local stage="$1" new_file="$2" stamp="$BUILDDIR/.stamps/$1" f other removed=0 gone
  local -A keep=()
  if [[ -f "$stamp" ]]; then
    while IFS= read -r f; do keep["$f"]=1; done <"$new_file"
    for other in "$BUILDDIR"/.stamps/*; do
      [[ -f "$other" && "$other" != "$stamp" ]] || continue
      while IFS= read -r f; do keep["$f"]=1; done < <(tail -n +2 "$other")
    done
    while IFS= read -r f; do
      [[ -n "$f" && -z "${keep[$f]:-}" ]] || continue
      safe_to_prune "$f" || continue
      rm -f "$f"
      log_info "stage $stage: removed stale output $f"
      removed=1
    done < <(tail -n +2 "$stamp")
  fi
  # Cheap and idempotent: also drops repo/ copies whose deb/ file is gone.
  gone="$(prune_repo_to_match "$BUILDDIR/deb" "$BUILDDIR/repo")"
  if ((removed)) || [[ -n "$gone" ]]; then
    refresh_repo_index || die "stage $stage: refreshing the repo/ index failed; stale outputs were pruned, re-run the stage" 1
  fi
}

# safe_to_prune FILE -> 0 only for a regular, non-symlink file whose real path
# is inside BUILDDIR (no ".." component, no symlinked parent directory).
safe_to_prune() {
  local f="$1" real root
  [[ "$f" == "$BUILDDIR"/* && -f "$f" && ! -L "$f" ]] || return 1
  [[ "/$f/" != */../* ]] || return 1
  real="$(realpath -m -- "$f")" root="$(realpath -- "$BUILDDIR")"
  [[ "$real" == "$root"/* ]]
}

# refresh_repo_index -> regenerates repo/Packages from repo/ (apt-ftparchive
# lives in the builder image, not necessarily on the host).
refresh_repo_index() {
  local image
  [[ -d "$BUILDDIR/repo" ]] || return 0
  image="$(require_builder_image)"
  "$ROOT/common/run-in-docker.sh" "$image" "$BUILDDIR" -- \
    bash -c 'source /packaging/common/common-functions.sh && refresh_local_repo /build/deb /build/repo'
}

# invalidate_stamp STAGE -> replaces the hash line of STAGE's stamp, keeping
# its output list: while the stage runs (and after it fails) the stamp is never
# current, but a later successful run still prunes the outputs it lists.
invalidate_stamp() {
  local stamp="$BUILDDIR/.stamps/$1"
  [[ -f "$stamp" ]] || return 0
  { echo invalidated; tail -n +2 "$stamp"; } >"$stamp.tmp"
  mv -f "$stamp.tmp" "$stamp"
}

run_stage() {
  local stage="$1" hash="$2" log="$BUILDDIR/logs/$1.log" rc=0 outputs=()
  STAGE_OUTPUTS_FILE="$(mktemp "$BUILDDIR/.stamps/.outputs.XXXXXX")"
  export STAGE_OUTPUTS_FILE
  invalidate_stamp "$stage"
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
  # Prune before stamping: a crash in between leaves the old stamp pointing at
  # removed files, so the stage simply re-runs.
  prune_stale_outputs "$stage" "$STAGE_OUTPUTS_FILE"
  rm -f "$STAGE_OUTPUTS_FILE"
  stage_mark_done "$BUILDDIR/.stamps" "$stage" "$hash" "${outputs[@]}"
  log_info "stage $stage: done"
}

write_manifest() {
  local image
  image="$(builder_image_tag)"
  prop_set "$BUILDDIR/build-all.properties" NEON_REPO "$REPO"
  prop_set "$BUILDDIR/build-all.properties" NEON_REF "$BRANCH"
  prop_set "$BUILDDIR/build-all.properties" NEON_REF_SHA "$REF_SHA"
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
  # Fail before any long stage when a later one cannot work.
  ! contains images "${SELECTED[@]}" || require_buildx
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
