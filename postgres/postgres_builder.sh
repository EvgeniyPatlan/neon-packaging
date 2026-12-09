#!/usr/bin/env bash
# Builds the neon-postgresql-NN source and binary packages (Percona style).
# Runs inside the builder image; see build-all.sh stage_postgres.
set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
# shellcheck source=common/versions.sh
source "$ROOT/common/versions.sh"
# shellcheck source=common/common-functions.sh
source "$ROOT/common/common-functions.sh"

TEMPLATE_DIR="$SCRIPT_DIR/debian"

# Derived names; set by init_names once PG_MAJOR is known.
init_names() {
  PRODUCT="neon-postgresql-$PG_MAJOR"
  PROPS="$WORKDIR/$PRODUCT.properties"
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

install_deps() {
  if [[ -f "$WORKDIR/repo/Packages" ]]; then
    enable_local_repo "$WORKDIR/repo"
  fi
  apt-get update -q
  if ((SOURCE)); then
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

pg_patches() {
  case "$PG_MAJOR" in
    14 | 15 | 16) echo pg_stat_statements_pg14-16.patch postgres_fdw.patch ;;
    # 18 and 19 reuse the 17 patch (neon's compute-node.Dockerfile does the same)
    17 | 18 | 19) echo pg_stat_statements_pg17.patch postgres_fdw.patch ;;
    *) die "no contrib patch set defined for postgres $PG_MAJOR" ;;
  esac
}

# pg_minor_from_revisions SHA -> echoes the PG minor for PG_MAJOR
pg_minor_from_revisions() {
  local sha="$1" file="$NEON_SRC/vendor/revisions.json" minor rev_sha
  [[ -f "$file" ]] || die "missing $file"
  minor="$(jq -r --arg k "v$PG_MAJOR" '.[$k][0] // empty' "$file")"
  rev_sha="$(jq -r --arg k "v$PG_MAJOR" '.[$k][1] // empty' "$file")"
  [[ -n "$minor" ]] || die "no v$PG_MAJOR entry in $file"
  [[ "$rev_sha" == "$sha" ]] ||
    log_info "warning: $file lists $rev_sha for v$PG_MAJOR, submodule is at $sha"
  printf '%s\n' "$minor"
}

get_sources() {
  local pg_sha pg_minor version stage sub tarball mtime p
  checkout_neon "$SRCROOT" "$REPO" "$BRANCH" "$REF_SHA"
  check_rust_version "$NEON_SRC" "$RUST_VERSION"
  pg_sha="$(init_pg_submodule "$NEON_SRC" "$PG_MAJOR" "$PG_SUBMODULE_URL")"
  pg_minor="$(pg_minor_from_revisions "$pg_sha")"
  version="$(pg_upstream_version "$pg_minor" "$NEON_COUNT")"
  sub="$NEON_SRC/vendor/postgres-v$PG_MAJOR"
  stage="$SRCROOT/$PRODUCT-$version"
  log_info "$PRODUCT $version from neon $NEON_SHA, postgres $pg_sha"

  rm -rf "$stage"
  mkdir -p "$stage" "$WORKDIR/source_tarball"
  # git archive exports exactly the committed tree, without .git.
  git -C "$sub" archive --format=tar HEAD | tar -x -C "$stage"
  tarball="$WORKDIR/source_tarball/${PRODUCT}_${version}.orig.tar.gz"
  mtime="$(git -C "$sub" log -1 --format=%ct HEAD)"
  tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$mtime" \
    -C "$SRCROOT" -cf - "$PRODUCT-$version" | gzip -9n >"$tarball"

  # Patches from the same neon checkout, applied by quilt.
  mkdir -p "$stage/debian/patches"
  : >"$stage/debian/patches/series"
  for p in $(pg_patches); do
    cp "$NEON_SRC/compute/patches/$p" "$stage/debian/patches/$p"
    printf '%s\n' "$p" >>"$stage/debian/patches/series"
  done

  rm -f "$PROPS"
  prop_set "$PROPS" PRODUCT "$PRODUCT"
  prop_set "$PROPS" VERSION "$version"
  prop_set "$PROPS" RELEASE "$DEB_RELEASE_PG"
  record_neon_ref "$PROPS" "$BRANCH" "$NEON_SHA"
  prop_set "$PROPS" NEON_COUNT "$NEON_COUNT"
  prop_set "$PROPS" TARBALL "source_tarball/$(basename "$tarball")"
  prop_set "$PROPS" PG_MAJOR "$PG_MAJOR"
  prop_set "$PROPS" PG_MINOR "$pg_minor"
  prop_set "$PROPS" PG_SHA "$pg_sha"
}

# Sets DEBFULLNAME/DEBEMAIL from MAINTAINER ("Name <email>").
export_maintainer() {
  DEBFULLNAME="${MAINTAINER%% <*}"
  DEBEMAIL="${MAINTAINER##*<}"
  DEBEMAIL="${DEBEMAIL%>}"
  export DEBFULLNAME DEBEMAIL
}

build_src_deb() {
  local version pg_sha neon_sha tarball stage zstd="" f
  [[ -f "$PROPS" ]] || die "missing $PROPS; run --get_sources first"
  version="$(prop_get "$PROPS" VERSION)"
  pg_sha="$(prop_get "$PROPS" PG_SHA)"
  neon_sha="$(prop_get "$PROPS" NEON_SHA)"
  tarball="$WORKDIR/$(prop_get "$PROPS" TARBALL)"
  stage="$SRCROOT/$PRODUCT-$version"
  [[ -d "$stage/debian/patches" ]] || die "missing $stage; run --get_sources first"
  ((PG_MAJOR < 15)) || zstd="--with-zstd" # zstd support exists from PG 15

  rm -f "$stage/debian/changelog"
  render_template "$TEMPLATE_DIR" "$stage/debian" "PG_MAJOR=$PG_MAJOR" \
    "PG_SHA=$pg_sha" "MAINTAINER=$MAINTAINER" "ZSTD_FLAG=$zstd"
  cp -f "$tarball" "$SRCROOT/"
  rm -f "$SRCROOT/${PRODUCT}_${version}-"*
  export_maintainer
  (
    cd "$stage"
    dch --create --package "$PRODUCT" --newversion "$version-$DEB_RELEASE_PG" \
      --distribution unstable "Neon PostgreSQL $PG_MAJOR from neon $neon_sha (postgres $pg_sha)."
    dpkg-buildpackage -S -us -uc -d
  )
  mkdir -p "$WORKDIR/source_deb"
  cp -f "$tarball" "$WORKDIR/source_deb/"
  for f in "$SRCROOT/${PRODUCT}_${version}-$DEB_RELEASE_PG"{.dsc,.debian.tar.*,_source.*}; do
    if [[ -e "$f" ]]; then mv -f "$f" "$WORKDIR/source_deb/"; fi
  done
  log_info "source package: $WORKDIR/source_deb/${PRODUCT}_${version}-$DEB_RELEASE_PG.dsc"
}

build_deb() {
  local dsc full upstream release bdir src
  get_system
  dsc="$(newest_dsc)"
  full="$(dsc_version "$dsc")"
  upstream="${full%-*}" release="${full##*-}"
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
    dpkg-buildpackage -b -us -uc -jauto
  )
  mkdir -p "$WORKDIR/deb"
  mv -f "$bdir"/*.deb "$WORKDIR/deb/"
  refresh_local_repo "$WORKDIR/deb" "$WORKDIR/repo"
  log_info "binary packages in $WORKDIR/deb"
}

main() {
  parse_builder_args "$@"
  [[ -n "$PG_MAJOR" ]] || die "--pg_major is required" 2
  init_names
  trust_all_git_dirs
  if ((INSTALL)); then install_deps; fi
  if ((SOURCE)); then get_sources; fi
  if ((SDEB)); then build_src_deb; fi
  if ((DEB)); then build_deb; fi
}

main "$@"
