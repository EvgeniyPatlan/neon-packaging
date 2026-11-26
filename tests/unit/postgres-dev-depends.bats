#!/usr/bin/env bats
# The -dev package must pull in the -dev packages that its headers and
# `pg_config --libs` need, so extensions need none of them in build_depends.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  WANT=(libicu-dev liblz4-dev libreadline-dev libseccomp-dev libssl-dev
    libxml2-dev libxslt1-dev libzstd-dev zlib1g-dev)
}

# dev_depends -> the Depends field of the -dev stanza, one entry per line
dev_depends() {
  awk '
    $0 == "Package: neon-postgresql-@PG_MAJOR@-dev" { on = 1; next }
    /^Package:/ { on = 0 }
    on && /^Depends:/ { d = 1; sub(/^Depends:/, "") }
    on && d { print; if ($0 !~ /,[ \t]*$/) exit }' "$ROOT/postgres/debian/control" |
    tr ',' '\n' | sed 's/^[ \t]*//; s/[ \t]*$//' | grep -v '^$'
}

@test "-dev Depends lists every library -dev package pg_config and the headers need" {
  run dev_depends
  [ "$status" -eq 0 ]
  for p in "${WANT[@]}"; do
    grep -qx "$p" <<<"$output" || { echo "missing $p in: $output"; false; }
  done
}

@test "-dev Depends adds no other -dev package" {
  run dev_depends
  extra="$(grep -- '-dev$' <<<"$output" | grep -vxF "$(printf '%s\n' "${WANT[@]}")" || true)"
  [ -z "$extra" ] || { echo "unexpected: $extra"; false; }
}

@test "no extension build_depends repeats a package the -dev package depends on" {
  run yq -r '.extensions | to_entries[] | .key as $k | (.value.build_depends // [])[] | $k + " " + .' "$ROOT/common/extensions.yaml"
  [ "$status" -eq 0 ]
  while read -r ext pkg; do
    for p in "${WANT[@]}"; do
      [ "$pkg" != "$p" ] || { echo "$ext repeats $p"; false; }
    done
  done <<<"$output"
}
