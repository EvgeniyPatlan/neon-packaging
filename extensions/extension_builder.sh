#!/usr/bin/env bash
# Builds the source and binary package of one third-party Postgres extension
# for one major (neon-postgresql-NN-<pkg>), driven by common/extensions.yaml.
# Runs inside the builder image (Percona flag order, see postgres_builder.sh);
# the three-container flow is driven by build-all.sh three_container_build.
#
#   extension_builder.sh --builddir=/build --name=EXT --pg_major=NN \
#     [--repo=URL --branch=REF --ref_sha=SHA] \
#     --install_deps=0|1 --get_sources=0|1 --build_src_deb=0|1 --build_deb=0|1
#
# Environment (defaults suit the container; tests override them):
#   EXT_MANIFEST       manifest, default <repo>/common/extensions.yaml
#   EXT_OVERRIDES_DIR  default <repo>/extensions/overrides; holds
#                      <name>/patches/* and <name>/debian/*
# Sourcing this file defines the functions only (used by the unit tests).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
# shellcheck source=common/versions.sh
source "$ROOT/common/versions.sh"
# shellcheck source=common/common-functions.sh
source "$ROOT/common/common-functions.sh"
# shellcheck source=extensions/lib/manifest.sh
source "$SCRIPT_DIR/lib/manifest.sh"

: "${EXT_MANIFEST:=$ROOT/common/extensions.yaml}"
: "${EXT_OVERRIDES_DIR:=$SCRIPT_DIR/overrides}"
TEMPLATES_DIR="$SCRIPT_DIR/templates"
LICENSE_DIR="$SCRIPT_DIR/templates/licenses"
# Fixed mtime for every tarball member, so the orig tarball is reproducible.
TARBALL_MTIME=946684800

# Names that depend on the extension; set by init_names and load_entry.
init_names() {
  PROPS="$WORKDIR/extensions/$EXT_NAME-$PG_MAJOR.properties"
  SRCROOT="$WORKDIR/src"
}

# Root in the container works on trees owned by the host uid.
trust_all_git_dirs() { git config --global --add safe.directory '*'; }

newest_dsc() {
  local dsc
  # shellcheck disable=SC2012  # names are controlled; newest by mtime
  dsc="$(ls -t "$WORKDIR/source_deb/${PRODUCT}"_*.dsc 2>/dev/null | head -n1 || true)"
  [[ -n "$dsc" ]] || die "no $PRODUCT source package in $WORKDIR/source_deb; run --build_src_deb first"
  printf '%s\n' "$dsc"
}

dsc_version() { sed -n 's/^Version: //p' "$1" | head -n1; }

# pg_minor_of VERSION -> epoch:major.minor of a neon-postgresql version, e.g.
# 1:17.5+neon8475-1.trixie -> 1:17.5
pg_minor_of() {
  local v="$1"
  if [[ ! "$v" =~ ^([0-9]+:)?([0-9]+\.[0-9]+) ]]; then
    log_error "cannot derive the PostgreSQL minor from version '$v'"
    return 1
  fi
  printf '%s%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

# ext_die MSG -> dies with the "<name> v<NN>: " prefix
ext_die() { die "$EXT_NAME v$PG_MAJOR: $*"; }

# --- manifest entry ---------------------------------------------------

# entry_field JQ_FILTER -> the filter applied to the merged entry (raw output)
entry_field() { jq -r "$1" <<<"$ENTRY"; }

# load_entry -> sets ENTRY (merged manifest entry for this major), PKG, PRODUCT,
# VERSION, RELEASE, TYPE, CONTROLS (array: one name per control file, none only for a
# test.skip_create entry), TRUSTED, MAKE_ARGS, BUILD_JOBS, DEB_ARCH. Needs init_names. The manifest
# is trusted but its values end up in debian/rules and file paths, so the ones
# that matter are checked again here.
load_entry() {
  local rc=0 err p d n dest
  err="$(mktemp)"
  ENTRY="$(ext_entry_json "$EXT_MANIFEST" "$EXT_NAME" "$PG_MAJOR" 2>"$err")" || rc=$?
  case "$rc" in
    0) ;;
    1) rm -f "$err"; ext_die "this extension does not support PostgreSQL $PG_MAJOR (pg_majors in $EXT_MANIFEST)" ;;
    3) rm -f "$err"; die "unknown extension '$EXT_NAME' in $EXT_MANIFEST" ;;
    *) err="$(cat "$err")"; die "cannot read $EXT_MANIFEST: $err" ;;
  esac
  rm -f "$err"
  PKG="$(ext_pkg_name "$EXT_MANIFEST" "$EXT_NAME")"
  PRODUCT="neon-postgresql-$PG_MAJOR-$PKG"
  VERSION="$(entry_field '.version')"
  RELEASE="$(entry_field '.release // empty')"
  RELEASE="${RELEASE:-$DEB_RELEASE_EXT}"
  TYPE="$(entry_field '.type // empty')"
  mapfile -t CONTROLS < <(entry_field '(.control // empty) | if type == "array" then .[] else . end | tostring')
  BUILD_JOBS="$(entry_field '.build_jobs // empty')"
  TRUSTED="$(entry_field '.trusted | if type == "boolean" then tostring else "invalid" end')"
  MAKE_ARGS="$(entry_field '.make_args // ""')"
  LICENSE="$(entry_field '.license // empty')"
  DEB_ARCH="$(entry_field '.arch // "any" | tostring')"

  [[ "$TRUSTED" != invalid ]] || ext_die "trusted must be a boolean (true or false), got $(entry_field '.trusted | tojson')"
  check_build_args
  case "$TYPE" in
    pgxs | cmake | autotools) ;;
    *) ext_die "unsupported type '$TYPE' (pgxs, cmake or autotools)" ;;
  esac
  # Same range as the validator: -j0 would mean "no limit" to some tools.
  [[ -z "$BUILD_JOBS" || ("$BUILD_JOBS" =~ ^[1-9][0-9]?$ && "$BUILD_JOBS" -le 64) ]] ||
    ext_die "invalid build_jobs '$BUILD_JOBS' (an integer 1-64)"
  # install_component lands verbatim in debian/rules (cmake --install --component).
  d="$(entry_field '.install_component // empty')"
  [[ -z "$d" || "$d" =~ ^[A-Za-z0-9_.-]+$ ]] || ext_die "invalid install_component '$d'"
  [[ "$VERSION" =~ ^[0-9][A-Za-z0-9.+~]*$ ]] || ext_die "invalid version '$VERSION'"
  [[ "$RELEASE" =~ ^[0-9]+$ ]] || ext_die "invalid release '$RELEASE'"
  [[ "$DEB_ARCH" == all || "$DEB_ARCH" == any ]] || ext_die "arch must be all or any, got '$DEB_ARCH'"
  [[ -n "$LICENSE" ]] || ext_die "license is required (one of: $(find "$LICENSE_DIR" -mindepth 1 -maxdepth 1 -type f -printf '%f ' | sort))"
  [[ "$LICENSE" =~ ^[A-Za-z0-9][A-Za-z0-9.+-]*$ && -f "$LICENSE_DIR/$LICENSE" ]] ||
    ext_die "license '$LICENSE' has no text in $LICENSE_DIR"
  [[ "$(entry_field '.copyright | if type == "array" then length else 0 end')" -gt 0 ]] ||
    ext_die "copyright is required: a non-empty list of the upstream holder lines"
  while IFS= read -r d; do
    [[ -n "$d" && "$d" != *@* ]] || ext_die "invalid copyright line '$d' (non-empty, no e-mail addresses)"
  done < <(entry_field '(.copyright[], (.copyright_extra // [])[].copyright[]?) | tostring | gsub("[\r\n]"; " ")')
  check_copyright_extra
  for d in "${CONTROLS[@]}"; do
    [[ "$d" =~ ^[A-Za-z0-9_-]+$ ]] || ext_die "invalid control name '$d'"
  done
  if [[ "$TRUSTED" == true && ${#CONTROLS[@]} -eq 0 ]]; then ext_die "trusted needs a control name"; fi
  # make_args lands verbatim in a make recipe: no shell or make metacharacters.
  local re='^[-A-Za-z0-9_ =.,:/+%'\''"]*$'
  [[ "$MAKE_ARGS" =~ $re ]] || ext_die "make_args contains characters that are not allowed: $MAKE_ARGS"
  while IFS= read -r d; do
    [[ "$d" =~ ^[a-z0-9][a-z0-9+.-]*$ ]] || ext_die "invalid Debian package name '$d' in build_depends/runtime_depends"
  done < <(entry_field '(.build_depends // [])[], (.runtime_depends // [])[]')
  while IFS= read -r p; do
    [[ "$p" =~ ^compute/patches/[^/]+\.patch$ || "$p" =~ ^overrides/$EXT_NAME/patches/[^/]+\.patch$ ]] ||
      ext_die "patch '$p' must be compute/patches/*.patch or overrides/$EXT_NAME/patches/*.patch"
  done < <(entry_field '(.patches // [])[]')
  while IFS= read -r dest; do
    [[ -n "$dest" && "$dest" != /* && "$dest" != debian/* && ! "$dest" =~ (^|/)\.\.(/|$) ]] ||
      ext_die "extra_sources dest '$dest' must be a relative path without .. and outside debian/"
  done < <(entry_field '(.extra_sources // [])[].dest')
  for n in $(entry_field '(.depends // [])[]'); do
    ext_pkg_name "$EXT_MANIFEST" "$n" >/dev/null || ext_die "unknown dependency '$n'"
  done
}

# check_copyright_extra -> dies unless every copyright_extra stanza has a non-empty holder
# list, a license with a text in LICENSE_DIR and Files patterns (source paths or globs, space
# separated) that are not "*", not under debian/ and without .. (they land in debian/copyright).
check_copyright_extra() {
  local files lic n w
  local -a words=()
  while IFS=$'\x1f' read -r files lic n; do
    [[ "$files" =~ ^[A-Za-z0-9_.+*/-]+( [A-Za-z0-9_.+*/-]+)*$ ]] || ext_die "invalid copyright_extra files '$files'"
    read -r -a words <<<"$files"
    for w in "${words[@]}"; do
      [[ "$w" != "*" && "$w" != debian/* && ! "$w" =~ (^|/)\.\.(/|$) ]] || ext_die "invalid copyright_extra files '$files'"
    done
    [[ "$lic" =~ ^[A-Za-z0-9][A-Za-z0-9.+-]*$ && -f "$LICENSE_DIR/$lic" ]] ||
      ext_die "copyright_extra license '$lic' has no text in $LICENSE_DIR"
    [[ "$n" -gt 0 ]] || ext_die "copyright_extra '$files' needs a non-empty copyright list"
  done < <(entry_field '(.copyright_extra // [])[] | [(.files | tostring | gsub("[\t\r\n]"; " ")),
    (.license | tostring), (.copyright | if type == "array" then length else 0 end | tostring)] | join("\u001f")')
}

# check_build_args -> dies unless the effective (merged) cmake_args and configure_args use
# only the allowed characters plus the literal $(CURDIR) token (they land in debian/rules).
check_build_args() {
  local f v
  local re='^[-A-Za-z0-9_=./:,+@ ]*$'
  for f in cmake_args configure_args; do
    v="$(entry_field ".$f // \"\"")"
    v="${v//\$(CURDIR)/}"
    [[ "$v" =~ $re ]] || ext_die "$f contains characters that are not allowed (only A-Za-z0-9_=./:,+@ - space and the literal \$(CURDIR)): $(entry_field ".$f")"
  done
}

# --- install_deps -----------------------------------------------------

install_deps() {
  if [[ -f "$WORKDIR/repo/Packages" ]]; then
    enable_local_repo "$WORKDIR/repo"
  fi
  apt-get update -q
  if ((SOURCE)); then
    # curl and yq are part of the builder image
    apt-get install -y -q --no-install-recommends git jq
    return 0
  fi
  local dsc tmp
  dsc="$(newest_dsc)"
  tmp="$(mktemp -d)"
  log_info "installing build dependencies of $dsc"
  dpkg-source -x "$dsc" "$tmp/src" >/dev/null
  # mk-build-deps writes its helper package into the current directory.
  (cd "$tmp" && install_build_deps "$tmp/src")
  rm -rf "$tmp"
}

# --- get_sources ------------------------------------------------------

# fetch_only URL FILE -> downloads (with retries); removes FILE and returns 1 on failure
fetch_only() {
  local url="$1" out="$2"
  log_info "$EXT_NAME v$PG_MAJOR: fetching $url"
  if ! curl -fsSL --retry 3 --proto '=https,file' --proto-redir '=https' -o "$out" "$url"; then
    rm -f "$out"
    return 1
  fi
}

# fetch_verified URL SHA256 FILE -> downloads and verifies; removes FILE and dies on any failure
fetch_verified() {
  fetch_only "$1" "$3" || ext_die "download failed for $1"
  verify_sha "$@"
}

# verify_sha URL SHA256 FILE -> removes FILE and dies unless its sha256 is SHA256
verify_sha() {
  local url="$1" want="$2" out="$3" got
  got="$(sha256sum "$out" | cut -d' ' -f1)"
  if [[ "$got" != "$want" ]]; then
    rm -f "$out"
    ext_die "sha256 mismatch for $url: expected $want got $got"
  fi
}

# norm_member NAME -> sets NORM to NAME without empty and "." components (a/./b//c/ -> a/b/c)
norm_member() {
  local c
  local -a parts=()
  NORM=""
  IFS=/ read -r -a parts <<<"$1"
  for c in "${parts[@]}"; do
    [[ -z "$c" || "$c" == . ]] || NORM+="${NORM:+/}$c"
  done
}

# below_link NAME -> 0 when a proper prefix of the normalised NAME is a symlink member
# (uses the caller's links map)
below_link() {
  local p="" c
  local -a parts=()
  [[ -n "$1" ]] || return 1
  IFS=/ read -r -a parts <<<"$1"
  for c in "${parts[@]:0:${#parts[@]}-1}"; do
    p+="${p:+/}$c"
    [[ -z "${links[$p]:-}" ]] || return 0
  done
  return 1
}

# check_tar_members TARBALL URL -> listing checks before extraction; dies "unsafe member M in
# URL" for: a type other than file, directory, symlink or hardlink; an absolute name or a ..
# component; an absolute symlink or hardlink target; a hardlink target with ..; a name or
# hardlink target below a symlink member; a name or target containing the listing's separator.
# Fills the caller's link_raw map (stripped path -> listed name) for check_extracted_links.
# Relative symlink targets with .. are left to the physical check after extraction.
# (-P: raw names and targets; --numeric-owner: an owner name cannot add fields to the line.)
check_tar_members() {
  local file="$1" url="$2" listing perm rest name target sep m
  local -A links=()
  local -a names=() hard=()
  listing="$(tar -tPzvf "$file" --numeric-owner)" || ext_die "cannot list $url"
  while IFS=' ' read -r perm _ _ _ _ rest; do
    [[ -n "$perm" ]] || continue
    name="$rest" target="" sep=""
    case "$perm" in
      -* | d*) ;;
      l*) name="${rest%% -> *}" target="${rest#* -> }"; sep=" -> " ;;
      h*) name="${rest%% link to *}" target="${rest#* link to }"; sep=" link to " ;;
      *) ext_die "unsafe member $rest in $url" ;;
    esac
    # A name or target containing the separator makes the split ambiguous: refuse it.
    if [[ -n "$target" && "$target" == *"$sep"* ]]; then ext_die "unsafe member $rest in $url"; fi
    norm_member "$name"
    if [[ "$name" == /* || "/$NORM/" == */../* ]]; then ext_die "unsafe member $name in $url"; fi
    if [[ -n "$target" && "$target" == /* ]]; then ext_die "unsafe member $name in $url"; fi
    names+=("$NORM" "$name")
    case "$perm" in
      l*) links[$NORM]=1; link_raw[${NORM#*/}]="$name" ;;
      h*) norm_member "$target"
          if [[ "/$NORM/" == */../* ]]; then ext_die "unsafe member $name in $url"; fi
          hard+=("$NORM" "$name") ;;
    esac
  done <<<"$listing"
  # A member (or hardlink source) reached through a symlinked directory would land where the
  # link points: refuse it whatever the spelling (a/./l/f, a//l/f).
  for ((m = 0; m < ${#names[@]}; m += 2)); do
    if below_link "${names[m]}"; then ext_die "unsafe member ${names[m + 1]} in $url"; fi
  done
  for ((m = 0; m < ${#hard[@]}; m += 2)); do
    if below_link "${hard[m]}"; then ext_die "unsafe member ${hard[m + 1]} in $url"; fi
  done
}

# check_extracted_links DIR -> 0 when every symlink under DIR resolves physically (chains
# followed, realpath -m) to DIR or below it and DIR holds only files, directories and symlinks;
# else prints the offending path relative to DIR and returns 1.
check_extracted_links() {
  local dir="$1" root l r
  root="$(realpath "$dir")" || return 1
  while IFS= read -r -d '' l; do
    r="$(realpath -m -- "$l" 2>/dev/null)" || r=""
    if [[ "$r" != "$root" && "$r" != "$root/"* ]]; then
      printf '%s\n' "${l#"$dir"/}"
      return 1
    fi
  done < <(find "$dir" -type l -print0)
  l="$(find "$dir" -mindepth 1 ! -type f ! -type d ! -type l -print -quit)"
  if [[ -n "$l" ]]; then printf '%s\n' "${l#"$dir"/}"; return 1; fi
}

# check_dest_in_stage STAGE DEST -> dies unless STAGE/DEST, with every symlink already on the
# way resolved (realpath -m: the main tarball is extracted without member checks and may plant
# one), stays below STAGE
check_dest_in_stage() {
  case "$(realpath -m -- "$1/$2")/" in "$(realpath "$1")"/?*) ;; *) ext_die "extra source dest $2 leaves the source tree" ;; esac
}

# extract_extra TARBALL URL STAGE DEST -> unpacks TARBALL (top level stripped) into STAGE/DEST,
# which must not exist yet or be an empty directory. Listing checks first; then the tree is
# extracted into a fresh directory in STAGE and every symlink is verified physically, before
# and after the move to DEST (a link that climbs out and back in through the temporary
# directory's own name would only break after the move). Any violation removes the tree and
# dies "unsafe member M in URL".
extract_extra() {
  local file="$1" url="$2" stage="$3" dest="$4" tmp out bad
  local -A link_raw=()
  check_tar_members "$file" "$url"
  out="$stage/$dest"
  check_dest_in_stage "$stage" "$dest"
  if [[ -L "$out" || (-e "$out" && ! -d "$out") ]] || { [[ -d "$out" ]] && [[ -n "$(ls -A "$out")" ]]; }; then
    ext_die "extra source dest $dest already exists"
  fi
  tmp="$(mktemp -d "$stage/.extract-XXXXXX")"
  if ! tar -xzf "$file" -C "$tmp" --strip-components=1 --no-same-owner; then
    rm -rf "$tmp"
    ext_die "cannot extract $url"
  fi
  if ! bad="$(check_extracted_links "$tmp")"; then
    rm -rf "$tmp"
    ext_die "unsafe member ${link_raw[$bad]:-$bad} in $url"
  fi
  rm -rf "$out"
  mkdir -p "$(dirname "$out")"
  mv "$tmp" "$out"
  if ! bad="$(check_extracted_links "$out")"; then
    rm -rf "$out"
    ext_die "unsafe member ${link_raw[$bad]:-$bad} in $url"
  fi
}

# stage_patches STAGE -> copies the entry's patches into STAGE/debian/patches with a series
stage_patches() {
  local stage="$1" p src base
  local -A seen=()
  mkdir -p "$stage/debian/patches"
  : >"$stage/debian/patches/series"
  while IFS= read -r p; do
    case "$p" in
      compute/patches/*) src="$NEON_SRC/$p" ;;
      *) src="$EXT_OVERRIDES_DIR/${p#overrides/}" ;;
    esac
    [[ -f "$src" ]] || ext_die "patch $p not found ($src)"
    base="${p##*/}"
    [[ -z "${seen[$base]:-}" ]] || ext_die "two patches are named $base"
    seen[$base]=1
    cp "$src" "$stage/debian/patches/$base"
    printf '%s\n' "$base" >>"$stage/debian/patches/series"
  done < <(entry_field '(.patches // [])[]')
}

# write_props TARBALL -> the properties file, last, through a temp name: a
# failure earlier leaves no marker.
write_props() {
  local tarball="$1" k
  local -a kv=(PRODUCT "$PRODUCT" NAME "$EXT_NAME" PG_MAJOR "$PG_MAJOR" VERSION "$VERSION"
    RELEASE "$RELEASE" SOURCE_URL "$SOURCE_URL" SOURCE_SHA256 "$SOURCE_SHA256"
    TARBALL "source_tarball/$(basename "$tarball")" NEON_SHA "$NEON_SHA")
  for ((k = 0; k < ${#kv[@]}; k += 2)); do
    prop_set "$PROPS.part" "${kv[k]}" "${kv[k + 1]}"
  done
  mv -f "$PROPS.part" "$PROPS"
}

# fallback_top URL -> the top-level directory a tarball at URL is expected to have: its file
# name without the archive suffix (postgis-3.6.4.tar.gz -> postgis-3.6.4)
fallback_top() {
  local b="${1%%\?*}"
  b="${b##*/}"
  b="${b%.tar.gz}" b="${b%.tgz}" b="${b%.tar.xz}" b="${b%.tar.bz2}"
  printf '%s\n' "$b"
}

# check_fallback_tree FILE URL TOP -> dies unless every member of the tarball FILE (from the
# fallback URL) is TOP or below it: a repack of another release or layout is refused before
# extraction
check_fallback_tree() {
  local file="$1" url="$2" top="$3" tops
  tops="$(tar -tf "$file" | cut -d/ -f1 | LC_ALL=C sort -u)" || ext_die "cannot list fallback $url"
  [[ "$tops" == "$top" ]] || ext_die "fallback $url: top-level directory is not $top (got: ${tops//$'\n'/ })"
}

# fetch_main_source DL STAGE -> downloads, verifies and extracts the entry's source into STAGE
# and sets SOURCE_URL / SOURCE_SHA256 to the one used. The primary comes first; only if its
# download fails (after curl's retries) is source.fallback tried. A sha256 mismatch on either is
# never a reason to fall back: it dies.
fetch_main_source() {
  local dl="$1" stage="$2" url sha furl fsha file used
  url="$(entry_field '.source.url')"
  sha="$(entry_field '.source.sha256')"
  furl="$(entry_field '.source.fallback.url // ""')"
  fsha="$(entry_field '.source.fallback.sha256 // ""')"
  file="$dl/$(basename "${url%%\?*}")"
  if fetch_only "$url" "$file"; then
    verify_sha "$url" "$sha" "$file"
    used=primary
  elif [[ -n "$furl" ]]; then
    log_warn "$EXT_NAME v$PG_MAJOR: download failed for $url; trying the fallback $furl"
    file="$dl/fallback-source"
    fetch_verified "$furl" "$fsha" "$file"
    check_fallback_tree "$file" "$furl" "$(fallback_top "$url")"
    url="$furl" sha="$fsha" used=fallback
  else
    ext_die "download failed for $url"
  fi
  tar -xf "$file" -C "$stage" --strip-components=1 ||
    ext_die "cannot extract $url"
  [[ -n "$(ls -A "$stage")" ]] || ext_die "$url is empty"
  if [[ "$used" == fallback && "$TYPE" == autotools && "$(entry_field '.autogen // false')" != true &&
    ! -f "$stage/configure" ]]; then
    ext_die "fallback $url has no configure script"
  fi
  if [[ "$used" == fallback ]]; then
    log_info "$EXT_NAME v$PG_MAJOR: source from the fallback $url (sha256 $sha)"
  else
    log_info "$EXT_NAME v$PG_MAJOR: source from $url (sha256 $sha)"
  fi
  SOURCE_URL="$url" SOURCE_SHA256="$sha"
}

get_sources() {
  local stage dl url sha file tarball n i dest
  stage="$SRCROOT/$PRODUCT-$VERSION"
  tarball="$WORKDIR/source_tarball/${PRODUCT}_${VERSION}.orig.tar.gz"
  # A failed run must leave nothing that a resume would treat as done.
  rm -f "$PROPS" "$PROPS".part*
  if [[ -d "$WORKDIR/source_tarball" ]]; then
    find "$WORKDIR/source_tarball" -maxdepth 1 -name "${PRODUCT}_*.orig.tar.gz*" -delete
  fi
  # A resumed --build_deb must not find an older dsc of this product.
  if [[ -d "$WORKDIR/source_deb" ]]; then
    find "$WORKDIR/source_deb" -maxdepth 1 -name "${PRODUCT}_*" -delete
  fi

  dl="$SRCROOT/ext-dl/$EXT_NAME-$PG_MAJOR"
  rm -rf "$dl" "$stage"
  mkdir -p "$dl" "$stage" "$WORKDIR/source_tarball" "$WORKDIR/extensions"

  fetch_main_source "$dl" "$stage"

  n="$(entry_field '(.extra_sources // []) | length')"
  for ((i = 0; i < n; i++)); do
    url="$(entry_field ".extra_sources[$i].url")"
    sha="$(entry_field ".extra_sources[$i].sha256")"
    dest="$(entry_field ".extra_sources[$i].dest")"
    file="$dl/extra-$i"
    fetch_verified "$url" "$sha" "$file"
    if [[ "$(entry_field ".extra_sources[$i].extract // false")" == true ]]; then
      extract_extra "$file" "$url" "$stage" "$dest"
      rm -f "$file"
    else
      check_dest_in_stage "$stage" "$dest"
      mkdir -p "$stage/$(dirname "$dest")"
      check_dest_in_stage "$stage" "$dest"
      mv -f "$file" "$stage/$dest"
    fi
  done

  checkout_neon "$SRCROOT" "$REPO" "$BRANCH" "$REF_SHA"
  # Our debian/ replaces any upstream one; the patches live in it and stay out of the tarball.
  rm -rf "$stage/debian"
  stage_patches "$stage"

  tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$TARBALL_MTIME" \
    --anchored --exclude="$PRODUCT-$VERSION/debian" \
    -C "$SRCROOT" -cf - "$PRODUCT-$VERSION" | gzip -9n >"$tarball.part"
  mv -f "$tarball.part" "$tarball"
  rm -rf "$dl"

  write_props "$tarball"
  log_info "$PRODUCT $VERSION-$RELEASE: $tarball"
}

# --- debian/ ----------------------------------------------------------

# trusted_step -> the recipe line (without leading tab) that marks every control file of the
# entry trusted; it fails naming a control that the install did not produce.
trusted_step() {
  if [[ "$TRUSTED" != true ]]; then
    printf ':\n'
    return 0
  fi
  # shellcheck disable=SC2016  # make and sh expand these, not us
  printf 'for c in %s; do f=$(TMPDIR_PKG)/opt/neon/v%s/share/postgresql/extension/$$c.control; test -f "$$f" || { echo "missing control $$c.control ($$f)" >&2; exit 1; }; grep -qx "trusted = true" "$$f" || printf '\''\\ntrusted = true\\n'\'' >>"$$f"; done\n' \
    "${CONTROLS[*]}" "$PG_MAJOR"
}

# type_build_deps -> ", pkg, pkg" the template of this type needs to build, not
# derivable from the manifest's own build_depends
type_build_deps() {
  case "$TYPE" in
    cmake) printf ', cmake, ninja-build' ;;
    autotools)
      if [[ "$(entry_field '.autogen // false')" == true ]]; then
        printf ', autoconf, automake, libtool, pkg-config'
      fi
      ;;
  esac
}

# layer_templates DEST -> the common debian/ template with this type's files laid over it
layer_templates() {
  mkdir -p "$1"
  cp -a "$TEMPLATES_DIR/common/debian/." "$1/"
  cp -a "$TEMPLATES_DIR/$TYPE/debian/." "$1/"
}

# homepage_line -> "Homepage: https://github.com/<owner>/<repo>" for a github.com
# source url, else nothing (the control template drops the empty line).
homepage_line() {
  local url
  url="$(entry_field '.source.url')"
  if [[ "$url" =~ ^https://github\.com/([^/]+)/([^/]+)/ ]]; then
    printf 'Homepage: https://github.com/%s/%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  fi
}

# append_license_texts FILE -> the standalone License stanzas of the debian copyright, each
# name once: the entry's license, the copyright_extra licenses in order, then PostgreSQL
# (debian/*)
append_license_texts() {
  local f="$1" l
  local -A seen=()
  while IFS= read -r l; do
    [[ -z "${seen[$l]:-}" ]] || continue
    seen[$l]=1
    printf '\nLicense: %s\n' "$l" >>"$f"
    cat "$LICENSE_DIR/$l" >>"$f"
  done < <(printf '%s\n' "$LICENSE"; entry_field '(.copyright_extra // [])[].license'; printf 'PostgreSQL\n')
}

# fill_copyright_extra FILE -> replaces the "@COPYRIGHT_EXTRA@" line with one Files stanza per
# copyright_extra item (bundled third-party code), or drops it when there are none
fill_copyright_extra() {
  local f="$1" stanzas
  stanzas="$(entry_field '(.copyright_extra // [])[] | "\nFiles: \(.files)\n"
    + (.copyright | to_entries | map((if .key == 0 then "Copyright: " else "           " end) + .value) | join("\n"))
    + "\nLicense: \(.license)"')"
  EXTRA="$stanzas" awk '$0 == "@COPYRIGHT_EXTRA@" { if (ENVIRON["EXTRA"] != "") print ENVIRON["EXTRA"]; next } { print }' "$f" >"$f.new"
  mv -f "$f.new" "$f"
}

# fill_copyright_holders FILE -> replaces the "Copyright: @COPYRIGHT@" line
# with the entry's holder lines (first on the field line, the rest indented)
fill_copyright_holders() {
  local f="$1" lines
  lines="$(entry_field '.copyright | to_entries[] | (if .key == 0 then "Copyright: " else "           " end) + .value')"
  # ENVIRON, not -v: -v would interpret backslashes in the holder lines
  HOLDERS="$lines" awk '$0 == "Copyright: @COPYRIGHT@" { print ENVIRON["HOLDERS"]; next } { print }' "$f" >"$f.new"
  mv -f "$f.new" "$f"
}

# install_component_arg -> "--component C" for a cmake entry with install_component, else nothing
install_component_arg() {
  local c
  c="$(entry_field '.install_component // empty')"
  if [[ -n "$c" ]]; then printf -- '--component %s' "$c"; fi
}

# render_debian DEST -> the debian/ tree for this entry merged into DEST
render_debian() {
  local dest="$1" tmp layered build_deps="" ext_deps="" runtime_deps="" d autogen=""
  build_deps="$(type_build_deps)"
  while IFS= read -r d; do
    [[ -z "$d" ]] || build_deps+=", $d"
  done < <(entry_field '(.build_depends // [])[]')
  while IFS= read -r d; do
    [[ -z "$d" ]] || ext_deps+="neon-postgresql-$PG_MAJOR-$(ext_pkg_name "$EXT_MANIFEST" "$d"), "
  done < <(entry_field '(.depends // [])[]')
  while IFS= read -r d; do
    [[ -z "$d" ]] || runtime_deps+="$d, "
  done < <(entry_field '(.runtime_depends // [])[]')

  [[ "$(entry_field '.autogen // false')" != true ]] || autogen="./autogen.sh &&"
  layered="$(mktemp -d)"
  layer_templates "$layered"
  tmp="$(mktemp -d)"
  render_template "$layered" "$tmp" "PRODUCT=$PRODUCT" "PG_MAJOR=$PG_MAJOR" \
    "NAME=$EXT_NAME" "VERSION=$VERSION" "MAINTAINER=$MAINTAINER" \
    "SOURCE_URL=$(entry_field '.source.url')" "HOMEPAGE_LINE=$(homepage_line)" "BUILD_DEPS=$build_deps" \
    "LICENSE=$LICENSE" "ARCH=$DEB_ARCH" \
    "EXT_DEPS=$ext_deps" "RUNTIME_DEPS=$runtime_deps" "MAKE_ARGS=$MAKE_ARGS" \
    "TRUSTED_STEP=$(trusted_step)" "CMAKE_ARGS=$(entry_field '.cmake_args // ""')" \
    "INSTALL_COMPONENT=$(install_component_arg)" "AUTOGEN=$autogen" \
    "CONFIGURE_ARGS=$(entry_field '.configure_args // ""')"
  rm -rf "$layered"
  # an empty HOMEPAGE_LINE leaves two blank lines between the stanzas: squeeze them
  cat -s "$tmp/control.in" >"$tmp/control"
  rm -f "$tmp/control.in"
  mv "$tmp/copyright.in" "$tmp/copyright"
  fill_copyright_holders "$tmp/copyright"
  fill_copyright_extra "$tmp/copyright"
  append_license_texts "$tmp/copyright"
  mv "$tmp/lintian-overrides.in" "$tmp/$PRODUCT.lintian-overrides"
  if [[ -d "$EXT_OVERRIDES_DIR/$EXT_NAME/debian" ]]; then
    cp -a "$EXT_OVERRIDES_DIR/$EXT_NAME/debian/." "$tmp/"
  fi
  mkdir -p "$dest"
  cp -a "$tmp/." "$dest/"
  rm -rf "$tmp"
}

# Sets DEBFULLNAME/DEBEMAIL from MAINTAINER ("Name <email>").
export_maintainer() {
  DEBFULLNAME="${MAINTAINER%% <*}"
  DEBEMAIL="${MAINTAINER##*<}"
  DEBEMAIL="${DEBEMAIL%>}"
  export DEBFULLNAME DEBEMAIL
}

# install_product_debs SRCDIR DEBDIR -> moves SRCDIR/*.deb into DEBDIR after
# removing every earlier PRODUCT deb there (any version or architecture, its
# dbgsym too). Otherwise a same-version rebuild that changes the architecture
# (arch: any -> all) would leave the old deb beside the new one, and the stage
# would record both.
install_product_debs() {
  local src="$1" dest="$2"
  mkdir -p "$dest"
  rm -f "$dest/${PRODUCT}"_*.deb "$dest/${PRODUCT}"-dbgsym_*.deb
  mv -f "$src"/*.deb "$dest/"
}

build_src_deb() {
  local neon_sha tarball stage f
  [[ -f "$PROPS" ]] || die "missing $PROPS; run --get_sources first"
  neon_sha="$(prop_get "$PROPS" NEON_SHA)"
  tarball="$WORKDIR/$(prop_get "$PROPS" TARBALL)"
  stage="$SRCROOT/$PRODUCT-$VERSION"
  [[ -d "$stage/debian/patches" ]] || die "missing $stage; run --get_sources first"

  rm -f "$stage/debian/changelog"
  render_debian "$stage/debian"
  cp -f "$tarball" "$SRCROOT/"
  rm -f "$SRCROOT/${PRODUCT}_${VERSION}-"*
  export_maintainer
  (
    cd "$stage"
    dch --create --package "$PRODUCT" --newversion "$VERSION-$RELEASE" \
      --distribution unstable "$EXT_NAME $VERSION for Neon PostgreSQL $PG_MAJOR (neon $neon_sha)."
    dpkg-buildpackage -S -us -uc -d
  )
  mkdir -p "$WORKDIR/source_deb"
  cp -f "$tarball" "$WORKDIR/source_deb/"
  for f in "$SRCROOT/${PRODUCT}_${VERSION}-$RELEASE"{.dsc,.debian.tar.*,_source.*}; do
    if [[ -e "$f" ]]; then mv -f "$f" "$WORKDIR/source_deb/"; fi
  done
  log_info "source package: $WORKDIR/source_deb/${PRODUCT}_${VERSION}-$RELEASE.dsc"
}

build_deb() {
  local dsc full upstream release bdir src devver
  get_system
  dsc="$(newest_dsc)"
  full="$(dsc_version "$dsc")"
  upstream="${full%-*}" release="${full##*-}"
  # The server minimum for Depends comes from the -dev package this build uses.
  devver="$(dpkg-query -W -f='${Version}' "neon-postgresql-$PG_MAJOR-dev")" ||
    die "neon-postgresql-$PG_MAJOR-dev is not installed in this build container"
  NEON_PG_MINOR="$(pg_minor_of "$devver")"
  export NEON_PG_MINOR
  bdir="$SRCROOT/deb-$PRODUCT"
  src="$bdir/$PRODUCT-$upstream"
  rm -rf "$bdir"
  mkdir -p "$bdir"
  dpkg-source -x "$dsc" "$src"
  export_maintainer
  (
    cd "$src"
    dch -D "$OS_NAME" --force-distribution \
      -v "$(deb_version "$upstream" "$release" "$OS_NAME")" "Build for $OS_NAME."
    dpkg-buildpackage -b -us -uc "-j${BUILD_JOBS:-auto}"
  )
  install_product_debs "$bdir" "$WORKDIR/deb"
  refresh_local_repo "$WORKDIR/deb" "$WORKDIR/repo"
  log_info "binary packages in $WORKDIR/deb"
}

main() {
  parse_builder_args "$@"
  [[ -n "$EXT_NAME" ]] || die "--name is required" 2
  [[ -n "$PG_MAJOR" ]] || die "--pg_major is required" 2
  init_names
  trust_all_git_dirs
  load_entry
  if ((INSTALL)); then install_deps; fi
  if ((SOURCE)); then get_sources; fi
  if ((SDEB)); then build_src_deb; fi
  if ((DEB)); then build_deb; fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  shopt -s inherit_errexit
  main "$@"
fi
