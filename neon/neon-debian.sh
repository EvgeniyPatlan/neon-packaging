#!/usr/bin/env bash
# Renders the neon debian/ directory for a set of postgres majors. Sourced by
# neon_builder.sh (source package) and build-all.sh (deps image tag). Needs
# render_template from common-functions.sh. Sourcing has no side effects.

# render_neon_debian TEMPLATE_DIR DEST_DIR MAINTAINER MAJOR...
# DEST_DIR/control = control.head + control.pg.in per major; per-major
# .install files from pg.*.install.in; the *.in/head templates are dropped.
render_neon_debian() {
  local tpl="$1" dest="$2" maintainer="$3" nn kind dev_deps="" walredo_deps="" tmp
  shift 3
  (($# > 0)) || die "render_neon_debian: no postgres majors given"
  for nn in "$@"; do
    dev_deps+=" neon-postgresql-$nn-dev,"
    walredo_deps+=" neon-postgresql-$nn-walredo (= \${binary:Version}),"
  done
  render_template "$tpl" "$dest" "MAINTAINER=$maintainer" \
    "PG_DEV_DEPS=${dev_deps# }" "WALREDO_DEPS=${walredo_deps# }"
  mv -f "$dest/control.head" "$dest/control"
  tmp="$(mktemp -d)"
  for nn in "$@"; do
    rm -rf "$tmp/pg"
    mkdir -p "$tmp/pg"
    cp "$tpl/control.pg.in" "$tpl"/pg.*.install.in "$tmp/pg/"
    render_template "$tmp/pg" "$tmp/out-$nn" "PG_MAJOR=$nn"
    { printf '\n'; cat "$tmp/out-$nn/control.pg.in"; } >>"$dest/control"
    for kind in neon walredo; do
      cp "$tmp/out-$nn/pg.$kind.install.in" "$dest/neon-postgresql-$nn-$kind.install"
    done
  done
  rm -rf "$tmp"
  rm -f "$dest/control.pg.in" "$dest"/pg.*.install.in
}
