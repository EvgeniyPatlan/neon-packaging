#!/usr/bin/env bash
# Shared bash library. Source after versions.sh. Sourcing has no side effects.
# shellcheck disable=SC2034  # documented output variables are consumed by callers

_timestamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }

log_info() { printf '[%s] INFO: %s\n' "$(_timestamp)" "$*" >&2; }
log_warn() { printf '[%s] WARN: %s\n' "$(_timestamp)" "$*" >&2; }
log_error() { printf '[%s] ERROR: %s\n' "$(_timestamp)" "$*" >&2; }

die() {
  local msg="$1" code="${2:-1}"
  log_error "$msg"
  exit "$code"
}

builder_usage() {
  cat <<USAGE
Usage: $0 --builddir=ABS_PATH [options]
  --builddir=DIR        absolute work directory (required)
  --repo=URL            neon git repository (default: ${NEON_REPO:-})
  --branch=REF          neon branch/tag/sha (default: ${NEON_BRANCH:-})
  --ref_sha=SHA         exact commit to build (default: whatever --branch points to now);
                        build-all.sh passes the sha it resolved --branch to
  --pg_major=N          postgres major, one of: ${PG_MAJORS:-}
  --install_deps=0|1    install build dependencies
  --get_sources=0|1     fetch sources and create tarball
  --build_src_deb=0|1   build source package
  --build_deb=0|1       build binary packages
  --name=EXT            extension name (extension builder only; [a-z0-9][a-z0-9_-]*)
  --help                show this help
USAGE
}

# Sets WORKDIR REPO BRANCH REF_SHA INSTALL SOURCE SDEB DEB PG_MAJOR EXT_NAME.
# EXT_NAME is empty unless --name is given; the postgres and neon builders ignore it.
parse_builder_args() {
  WORKDIR="" REPO="${NEON_REPO:-}" BRANCH="${NEON_BRANCH:-}" REF_SHA=""
  INSTALL=0 SOURCE=0 SDEB=0 DEB=0 PG_MAJOR="" EXT_NAME=""
  local arg
  for arg in "$@"; do
    case "$arg" in
      --builddir=*) WORKDIR="${arg#*=}" ;;
      --repo=*) REPO="${arg#*=}" ;;
      --branch=*) BRANCH="${arg#*=}" ;;
      --ref_sha=*) REF_SHA="${arg#*=}" ;;
      --install_deps=*) INSTALL="${arg#*=}" ;;
      --get_sources=*) SOURCE="${arg#*=}" ;;
      --build_src_deb=*) SDEB="${arg#*=}" ;;
      --build_deb=*) DEB="${arg#*=}" ;;
      --pg_major=*) PG_MAJOR="${arg#*=}" ;;
      --name=*)
        EXT_NAME="${arg#*=}"
        [[ "$EXT_NAME" =~ ^[a-z0-9][a-z0-9_-]*$ ]] ||
          die "--name must match ^[a-z0-9][a-z0-9_-]*\$ (got $EXT_NAME)" 2
        ;;
      --help) builder_usage; exit 0 ;;
      *) die "unknown option: $arg" 2 ;;
    esac
  done
  _validate_builder_args
}

_validate_builder_args() {
  [[ -n "$WORKDIR" ]] || die "--builddir is required" 2
  [[ "$WORKDIR" == /* ]] || die "--builddir must be an absolute path: $WORKDIR" 2
  [[ -z "$REF_SHA" || "$REF_SHA" =~ ^[0-9a-f]{40}$ ]] ||
    die "--ref_sha must be a 40-hex commit sha (got $REF_SHA)" 2
  [[ -z "$PG_MAJOR" ]] && return 0
  local m
  for m in ${PG_MAJORS:-}; do
    [[ "$m" == "$PG_MAJOR" ]] && return 0
  done
  die "--pg_major must be one of: ${PG_MAJORS:-} (got $PG_MAJOR)" 2
}

# Sets OS_NAME and ARCH.
get_system() {
  local file="${OS_RELEASE_FILE:-/etc/os-release}" codename
  codename="$(sed -n 's/^VERSION_CODENAME=//p' "$file" | head -n1 | tr -d '"')"
  [[ -n "$codename" ]] || die "no VERSION_CODENAME in $file"
  OS_NAME="$codename"
  if command -v dpkg >/dev/null 2>&1; then
    ARCH="$(dpkg --print-architecture)"
  else
    ARCH=amd64
  fi
}

deb_version() { printf '1:%s-%s.%s\n' "$1" "$2" "$3"; }
neon_upstream_version() { printf '0.%s\n' "$1"; }
pg_upstream_version() { printf '%s+neon%s\n' "$1" "$2"; }

prop_set() {
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp "${file}.XXXXXX")"
  if [[ -f "$file" ]]; then
    grep -v "^${key}=" "$file" >"$tmp" || true
  fi
  printf '%s=%s\n' "$key" "$value" >>"$tmp"
  mv "$tmp" "$file"
}

prop_get() {
  local file="$1" key="$2" line
  [[ -f "$file" ]] || return 1
  line="$(grep "^${key}=" "$file")" || return 1
  printf '%s\n' "${line##*$'\n'}" | sed "s/^${key}=//"
}

# sha256 over each argument: file contents if a file, else the literal string.
inputs_hash() {
  local arg
  for arg in "$@"; do
    if [[ -f "$arg" ]]; then
      printf 'file:%s\n' "$(sha256sum <"$arg" | cut -d' ' -f1)"
    else
      printf 'str:%s\n' "$arg"
    fi
  done | sha256sum | cut -d' ' -f1
}

stage_is_current() {
  local stamp="$1/$2" hash="$3" line
  [[ -f "$stamp" ]] || return 1
  [[ "$(head -n1 "$stamp")" == "$hash" ]] || return 1
  while IFS= read -r line; do
    [[ -e "$line" ]] || return 1
  done < <(tail -n +2 "$stamp")
  return 0
}

stage_mark_done() {
  local dir="$1" name="$2" hash="$3"
  shift 3
  mkdir -p "$dir"
  printf '%s\n' "$hash" "$@" >"$dir/$name"
}

_sed_escape() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }

# Replaces @KEY@ in contents and __KEY__ in file/dir names.
render_template() {
  local src="$1" dest="$2" kv key val path base
  shift 2
  mkdir -p "$dest"
  cp -a "$src/." "$dest/"
  for kv in "$@"; do
    key="${kv%%=*}"
    val="${kv#*=}"
    while IFS= read -r -d '' path; do
      sed -i -e "s|@${key}@|$(_sed_escape "$val")|g" "$path"
    done < <(find "$dest" -type f -print0)
    while IFS= read -r -d '' path; do
      base="$(basename "$path")"
      mv "$path" "$(dirname "$path")/${base//__${key}__/$val}"
    done < <(find "$dest" -depth -name "*__${key}__*" -print0)
  done
}

# prune_repo_to_match DEBDIR REPODIR -> removes REPODIR/*.deb that have no
# file of the same name in DEBDIR and echoes each removed name. DEBDIR is the
# source of truth; REPODIR only mirrors it.
prune_repo_to_match() {
  local debdir="$1" repodir="$2" f
  [[ -d "$repodir" && -d "$debdir" ]] || return 0
  for f in "$repodir"/*.deb; do
    [[ -e "$f" ]] || continue
    [[ -e "$debdir/${f##*/}" ]] && continue
    rm -f "$f"
    printf '%s\n' "${f##*/}"
  done
}

# refresh_local_repo DEBDIR REPODIR [SRCDIR] -> copies DEBDIR's debs into
# REPODIR and regenerates Packages, then publishes the binaries' source packages
# (SRCDIR, default DEBDIR's sibling source_deb) with a Sources index. Debs only
# in REPODIR stay (by-hand builds keep the -dev debs there); build-all.sh
# mirrors deb/ with prune_repo_to_match.
refresh_local_repo() {
  local debdir="$1" repodir="$2" srcdir="${3:-$(dirname "$1")/source_deb}" f
  mkdir -p "$repodir"
  for f in "$debdir"/*.deb; do
    [[ -e "$f" ]] && cp -f "$f" "$repodir/"
  done
  (cd "$repodir" && apt-ftparchive packages . >Packages && gzip -9nkf Packages) || return 1
  publish_sources "$srcdir" "$repodir"
}

# dsc_field DSC FIELD -> the field's value, continuation lines joined by spaces
dsc_field() {
  awk -v f="$2:" '$1 == f { sub(/^[^:]*:[ ]*/, ""); v = $0; on = 1; next }
    on && /^[ \t]/ { v = v " " $0; next } { on = 0 } END { print v }' "$1"
}

# dsc_files DSC -> DSC's own name and every file its Files: section lists
dsc_files() {
  printf '%s\n' "${1##*/}"
  awk '/^Files:/ { on = 1; next } /^[^ \t]/ { on = 0 } on && NF == 3 { print $3 }' "$1"
}

# dsc_ships DSC PKGVERS -> the binaries of DSC, one per line, that PKGVERS
# ("package version" lines) holds at DSC's version (the binary version minus
# its epoch is the source version, or that plus a ".<suffix>" like .trixie).
dsc_ships() {
  local bins
  bins="$(dsc_field "$1" Binary | tr ',' ' ')"
  awk -v ver="$(dsc_field "$1" Version)" -v bins="$bins" '
    BEGIN { n = split(bins, b, " "); for (i = 1; i <= n; i++) want[b[i]] = 1 }
    { v = $2; sub(/^[0-9]+:/, "", v)
      if (($1 in want) && (v == ver || index(v, ver ".") == 1)) print $1 }' <<<"$2"
}

# publish_sources SRCDIR REPODIR -> leaves in REPODIR exactly the source
# packages of the binaries its Packages lists (SRCDIR's copy first, else the one
# already in REPODIR), warns for a binary without one, regenerates Sources.
publish_sources() {
  local srcdir="$1" repodir="$2" pkgvers="" dsc f bin
  local -A keep=() covered=()
  [[ ! -f "$repodir/Packages" ]] ||
    pkgvers="$(awk '/^Package:/ { p = $2 } /^Version:/ { print p, $2 }' "$repodir/Packages")"
  for dsc in "$srcdir"/*.dsc "$repodir"/*.dsc; do
    [[ -e "$dsc" && -z "${keep[${dsc##*/}]:-}" ]] || continue
    bin="$(dsc_ships "$dsc" "$pkgvers")"
    [[ -n "$bin" ]] || continue
    while IFS= read -r f; do covered["$f"]=1; done <<<"$bin"
    while IFS= read -r f; do
      keep["$f"]=1
      [[ "$dsc" -ef "$repodir/${dsc##*/}" ]] || cp -f "${dsc%/*}/$f" "$repodir/" || return 1
    done < <(dsc_files "$dsc")
  done
  for f in "$repodir"/*.dsc "$repodir"/*.orig.tar.* "$repodir"/*.orig-*.tar.* "$repodir"/*.debian.tar.*; do
    [[ ! -e "$f" || -n "${keep[${f##*/}]:-}" ]] || rm -f "$f"
  done
  while read -r bin f; do
    [[ -z "$bin" || "$bin" == *-dbgsym || -n "${covered[$bin]:-}" ]] ||
      log_warn "no source package for $bin $f in $srcdir"
  done <<<"$pkgvers"
  (cd "$repodir" && apt-ftparchive sources . >Sources && gzip -9nkf Sources)
}

enable_local_repo() {
  local repodir="$1"
  printf 'deb [trusted=yes] file:%s ./\n' "$repodir" >/etc/apt/sources.list.d/neon-local.list
  apt-get update
}

install_build_deps() {
  local src="$1"
  mk-build-deps -i -r -t 'apt-get -y --no-install-recommends' "$src/debian/control"
}

# Echoes the builder image tag derived from its inputs. Paths are resolved
# relative to the repo root (the parent of this file's directory).
builder_image_tag() {
  local root hash
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  hash="$(inputs_hash "$root/docker/builder/Dockerfile" "$root/common/versions.sh")"
  printf 'neon-builder:trixie-%s\n' "${hash:0:12}"
}

# Builds the builder image if it does not exist yet. Needs RUST_VERSION and
# DEBIAN_IMAGE, YQ_VERSION and YQ_SHA256 (versions.sh). Echoes nothing; docker output goes to stdout.
build_builder_image() {
  local root image
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  image="$(builder_image_tag)"
  docker build --build-arg "RUST_VERSION=$RUST_VERSION" \
    --build-arg "DEBIAN_IMAGE=$DEBIAN_IMAGE" \
    --build-arg "YQ_VERSION=$YQ_VERSION" \
    --build-arg "YQ_SHA256=$YQ_SHA256" \
    -t "$image" "$root/docker/builder"
}

# build_label -> "neon-packaging.build=<BUILD_TAG|local>", the value of the
# --label given to every container the repo starts. A Jenkins post step
# removes leftovers of an aborted build by this label.
build_label() { printf 'neon-packaging.build=%s\n' "${BUILD_TAG:-local}"; }

# resolve_ref REPO REF -> echoes the commit sha REF points to in REPO. A
# 40-hex REF is returned as is. Otherwise `git ls-remote` is asked and the
# first match wins in this order: branch, peeled annotated tag, tag.
resolve_ref() {
  local repo="$1" ref="$2" out want sha err_file err
  if [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
    printf '%s\n' "$ref"
    return 0
  fi
  err_file="$(mktemp)"
  if ! out="$(git ls-remote "$repo" "$ref" "refs/heads/$ref" "refs/tags/$ref" "refs/tags/$ref^{}" 2>"$err_file")"; then
    err="$(tr '\n' ' ' <"$err_file")"
    rm -f "$err_file"
    die "cannot resolve '$ref': git ls-remote $repo failed: ${err:-no error output}" 1
  fi
  rm -f "$err_file"
  for want in "refs/heads/$ref" "refs/tags/$ref^{}" "refs/tags/$ref"; do
    sha="$(awk -v w="$want" '$2 == w { print $1; exit }' <<<"$out")"
    if [[ -n "$sha" ]]; then
      printf '%s\n' "$sha"
      return 0
    fi
  done
  die "cannot resolve '$ref' in $repo (no such branch or tag; use a branch, tag or 40-hex sha)" 1
}

# checkout_neon SRCROOT REPO BRANCH [SHA] -> exports NEON_SRC NEON_SHA NEON_COUNT
# With SHA, exactly that commit is fetched and checked out (BRANCH is only a
# fallback fetch if the server refuses a fetch by sha); without it, BRANCH.
checkout_neon() {
  local root="$1" repo="$2" branch="$3" want="${4:-}" src="$1/neon" cur
  if [[ -d "$src/.git" ]]; then
    cur="$(git -C "$src" remote get-url origin 2>/dev/null || true)"
    [[ "$cur" == "$repo" ]] ||
      die "$src exists with origin '$cur', expected '$repo'; remove it or use another --builddir" 1
    log_info "updating $src from $repo (${want:-$branch})"
  else
    log_info "cloning $repo into $src"
    mkdir -p "$root"
    git clone -q "$repo" "$src" || die "git clone of $repo failed" 1
  fi
  if [[ -n "$want" ]]; then
    fetch_commit "$src" "$want" "$branch" "$repo"
    git -C "$src" checkout -q --detach "$want" || die "cannot checkout $want from $repo" 1
  else
    git -C "$src" fetch -q origin "$branch" || die "git fetch of $branch from $repo failed" 1
    git -C "$src" checkout -q --detach FETCH_HEAD || die "cannot checkout $branch from $repo" 1
  fi
  NEON_SRC="$src"
  NEON_SHA="$(git -C "$src" rev-parse HEAD)"
  [[ -z "$want" || "$NEON_SHA" == "$want" ]] || die "checked out $NEON_SHA, expected $want" 1
  NEON_COUNT="$(git -C "$src" rev-list --count HEAD)"
  export NEON_SRC NEON_SHA NEON_COUNT
}

# fetch_commit SRC SHA BRANCH REPO -> makes SHA available in SRC or dies.
fetch_commit() {
  local src="$1" want="$2" branch="$3" repo="$4" err1 err2
  err1="$(git -C "$src" fetch -q origin "$want" 2>&1)" && return 0
  # Some servers refuse a fetch by sha; the commit may still be on the branch.
  err2="$(git -C "$src" fetch -q origin "$branch" 2>&1)" || true
  git -C "$src" cat-file -e "$want^{commit}" 2>/dev/null ||
    die "commit $want is not available from $repo (fetch by sha failed: ${err1//$'\n'/ }; fetch of $branch: ${err2:-ok}; not on $branch)" 1
}

# record_neon_ref PROPS BRANCH SHA -> NEON_REF (name asked for) and NEON_SHA
# (commit built) in the properties file.
record_neon_ref() {
  prop_set "$1" NEON_REF "$2"
  prop_set "$1" NEON_SHA "$3"
}

# init_pg_submodule NEON_SRC PG_MAJOR PG_URL -> echoes the gitlink sha (logs on stderr)
init_pg_submodule() {
  local src="$1" major="$2" url="$3" path sha
  path="vendor/postgres-v$major"
  sha="$(git -C "$src" rev-parse "HEAD:$path")" ||
    die "no gitlink $path in $src" 1
  git -C "$src" submodule sync -q -- "$path" >&2
  git -C "$src" config "submodule.$path.url" "$url"
  if ! git -C "$src" submodule update -q --init -- "$path" >&2 2>&1; then
    log_info "submodule update failed; fetching $sha explicitly from $url"
    if ! { git -C "$src/$path" fetch -q "$url" "$sha" &&
      git -C "$src/$path" checkout -q --detach "$sha"; } >&2 2>&1; then
      die "submodule $path: commit $sha not found at $url" 1
    fi
  fi
  [[ "$(git -C "$src/$path" rev-parse HEAD 2>/dev/null)" == "$sha" ]] ||
    die "submodule $path: commit $sha not found at $url" 1
  printf '%s\n' "$sha"
}

# check_rust_version NEON_SRC EXPECTED -> dies (3) unless channel matches
check_rust_version() {
  local file="$1/rust-toolchain.toml" expected="$2" actual
  [[ -f "$file" ]] || die "missing $file; cannot verify Rust version (want $expected)" 3
  actual="$(sed -n 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n1)"
  [[ -n "$actual" ]] || die "no channel in $file; cannot verify Rust version (want $expected)" 3
  [[ "$actual" == "$expected" ]] ||
    die "Rust version mismatch: neon ref requires $actual, packaging pins RUST_VERSION=$expected" 3
}
