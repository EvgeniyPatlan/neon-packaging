#!/usr/bin/env bats
# Static checks of the neon debian/ templates (spec 7.2: the per-major neon
# and walredo packages pin neon-postgresql-NN to the exact version).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$(mktemp -d "${TMPDIR:-/tmp}/nd.XXXXXX")"
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  source "$ROOT/neon/neon-debian.sh"
}

teardown() { rm -rf "$T"; }

# stanza_depends PKG -> the Depends field of PKG in the rendered control
stanza_depends() {
  awk -v p="Package: $1" '
    $0 == p { on = 1; next }
    /^Package:/ { on = 0 }
    on && /^Depends:/ { d = 1 }
    on && d { print; if ($0 !~ /,$/) exit }' "$T/out/control"
}

@test "rendered control pins neon-postgresql-NN exactly in -neon and -walredo" {
  render_neon_debian "$ROOT/neon/debian" "$T/out" tester 16 17
  for nn in 16 17; do
    for kind in neon walredo; do
      run stanza_depends "neon-postgresql-$nn-$kind"
      [ "$status" -eq 0 ]
      [[ "$output" == *'neon-postgresql-'$nn' (= ${neon:PgVersion'$nn'})'* ]]
    done
  done
}

@test "-neon keeps its exact dependency on -walredo" {
  render_neon_debian "$ROOT/neon/debian" "$T/out" tester 17
  run stanza_depends neon-postgresql-17-neon
  [[ "$output" == *'neon-postgresql-17-walredo (= ${binary:Version})'* ]]
}

@test "rules feeds the installed -dev version to dpkg-gencontrol as a substvar" {
  grep -q '^override_dh_gencontrol:' "$ROOT/neon/debian/rules"
  grep -q 'dpkg-query -W -f=.\$\${Version}. neon-postgresql-\$\$v-dev' "$ROOT/neon/debian/rules"
  grep -Fq -- '-Vneon:PgVersion$$v=' "$ROOT/neon/debian/rules"
  grep -Fq 'dh_gencontrol --' "$ROOT/neon/debian/rules"
}
