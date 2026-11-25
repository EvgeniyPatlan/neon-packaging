#!/usr/bin/env bash
# Builds the neon source package and its binary packages (Percona style):
# neon-storage, neon-compute-tools, neon-local-tools and, per postgres major
# in PG_MAJORS, neon-postgresql-NN-neon and neon-postgresql-NN-walredo.
# Runs inside the builder image; see build-all.sh stage_neon.
set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
# shellcheck source=common/versions.sh
source "$ROOT/common/versions.sh"
# shellcheck source=common/common-functions.sh
source "$ROOT/common/common-functions.sh"
# shellcheck source=neon/neon-debian.sh
source "$SCRIPT_DIR/neon-debian.sh"

TEMPLATE_DIR="$SCRIPT_DIR/debian"
PRODUCT=neon

init_names() {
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
  local dsc version tmp
  dsc="$(newest_dsc)"
  version="$(dsc_version "$dsc")"
  tmp="$(mktemp -d)"
  log_info "installing build dependencies of $dsc"
  # Only debian/control is needed; the orig tarball is large.
  mkdir -p "$tmp/src"
  tar -xf "$WORKDIR/source_deb/${PRODUCT}_${version#*:}.debian.tar.xz" -C "$tmp/src" debian/control
  # mk-build-deps writes its helper package into the current directory.
  (cd "$tmp" && install_build_deps "$tmp/src")
  rm -rf "$tmp"
}

# vendor_rust_deps TREE: vendors every crate (registry and git) into
# TREE/vendor-rust and points cargo at it via TREE/.cargo/config.toml.
vendor_rust_deps() {
  local tree="$1" config
  config="$(cd "$tree" && cargo vendor --locked --versioned-dirs vendor-rust)"
  grep -q '^\[source\.vendored-sources\]' <<<"$config" ||
    die "cargo vendor printed no [source.vendored-sources] config"
  mkdir -p "$tree/.cargo"
  printf '\n# Added by neon-packaging: build from vendored crates only.\n%s\n' "$config" \
    >>"$tree/.cargo/config.toml"
}

get_sources() {
  local version stage tarball mtime
  checkout_neon "$SRCROOT" "$REPO" "$BRANCH" "$REF_SHA"
  check_rust_version "$NEON_SRC" "$RUST_VERSION"
  version="$(neon_upstream_version "$NEON_COUNT")"
  stage="$SRCROOT/$PRODUCT-$version"
  log_info "$PRODUCT $version from $NEON_SHA (pg majors: $PG_MAJORS)"

  rm -rf "$stage"
  mkdir -p "$stage" "$WORKDIR/source_tarball"
  # git archive exports the committed tree: no .git, no submodule contents
  # (vendor/postgres-v*), no target/.
  git -C "$NEON_SRC" archive --format=tar HEAD | tar -x -C "$stage"
  # rust-toolchain.toml equals RUST_VERSION (checked above); pinning the
  # toolchain stops rustup from fetching the extra components it lists.
  RUSTUP_TOOLCHAIN="$RUST_VERSION" vendor_rust_deps "$stage"

  tarball="$WORKDIR/source_tarball/${PRODUCT}_${version}.orig.tar.gz"
  mtime="$(git -C "$NEON_SRC" log -1 --format=%ct HEAD)"
  tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$mtime" \
    -C "$SRCROOT" -cf - "$PRODUCT-$version" | gzip -9n >"$tarball"

  # Build parameters travel with the source package (read by debian/rules).
  mkdir -p "$stage/debian"
  {
    printf 'GIT_VERSION=%s\n' "$NEON_SHA"
    printf 'BUILD_TAG=release-%s\n' "$NEON_COUNT"
    printf 'PG_MAJORS="%s"\n' "$PG_MAJORS"
    printf 'RUST_VERSION=%s\n' "$RUST_VERSION"
  } >"$stage/debian/neon-build.env"

  rm -f "$PROPS"
  prop_set "$PROPS" PRODUCT "$PRODUCT"
  prop_set "$PROPS" VERSION "$version"
  prop_set "$PROPS" RELEASE "$DEB_RELEASE_NEON"
  record_neon_ref "$PROPS" "$BRANCH" "$NEON_SHA"
  prop_set "$PROPS" NEON_COUNT "$NEON_COUNT"
  prop_set "$PROPS" TARBALL "source_tarball/$(basename "$tarball")"
  prop_set "$PROPS" GIT_VERSION "$NEON_SHA"
  prop_set "$PROPS" BUILD_TAG "release-$NEON_COUNT"
}

# Sets DEBFULLNAME/DEBEMAIL from MAINTAINER ("Name <email>").
export_maintainer() {
  DEBFULLNAME="${MAINTAINER%% <*}"
  DEBEMAIL="${MAINTAINER##*<}"
  DEBEMAIL="${DEBEMAIL%>}"
  export DEBFULLNAME DEBEMAIL
}

build_src_deb() {
  local version neon_sha tarball stage env_file f
  [[ -f "$PROPS" ]] || die "missing $PROPS; run --get_sources first"
  version="$(prop_get "$PROPS" VERSION)"
  neon_sha="$(prop_get "$PROPS" NEON_SHA)"
  tarball="$WORKDIR/$(prop_get "$PROPS" TARBALL)"
  stage="$SRCROOT/$PRODUCT-$version"
  env_file="$stage/debian/neon-build.env"
  [[ -f "$env_file" ]] || die "missing $env_file; run --get_sources first"

  # Keep neon-build.env, replace everything else in debian/.
  find "$stage/debian" -mindepth 1 -maxdepth 1 ! -name neon-build.env -exec rm -rf {} +
  # shellcheck disable=SC2086  # PG_MAJORS is a space-separated list
  render_neon_debian "$TEMPLATE_DIR" "$stage/debian" "$MAINTAINER" $PG_MAJORS
  mkdir -p "$stage/debian/etc"
  cp -f "$SCRIPT_DIR"/etc/*.example "$stage/debian/etc/"
  cp -f "$tarball" "$SRCROOT/"
  rm -f "$SRCROOT/${PRODUCT}_${version}-"*
  export_maintainer
  (
    cd "$stage"
    dch --create --package "$PRODUCT" --newversion "$version-$DEB_RELEASE_NEON" \
      --distribution unstable "Neon $version from $neon_sha (pg majors: $PG_MAJORS)."
    dpkg-buildpackage -S -us -uc -d
  )
  mkdir -p "$WORKDIR/source_deb"
  cp -f "$tarball" "$WORKDIR/source_deb/"
  for f in "$SRCROOT/${PRODUCT}_${version}-$DEB_RELEASE_NEON"{.dsc,.debian.tar.*,_source.*}; do
    if [[ -e "$f" ]]; then mv -f "$f" "$WORKDIR/source_deb/"; fi
  done
  log_info "source package: $WORKDIR/source_deb/${PRODUCT}_${version}-$DEB_RELEASE_NEON.dsc"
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
  # The cargo target dir is tens of GB and every build starts from a fresh
  # extraction, so nothing is reused; keep the tree only on failure.
  rm -rf "$bdir"
  log_info "binary packages in $WORKDIR/deb"
}

main() {
  parse_builder_args "$@"
  [[ -z "$PG_MAJOR" ]] || die "--pg_major is not used by $PRODUCT; set PG_MAJORS" 2
  [[ -n "${PG_MAJORS// /}" ]] || die "PG_MAJORS is empty" 2
  init_names
  trust_all_git_dirs
  if ((INSTALL)); then install_deps; fi
  if ((SOURCE)); then get_sources; fi
  if ((SDEB)); then build_src_deb; fi
  if ((DEB)); then build_deb; fi
}

main "$@"
