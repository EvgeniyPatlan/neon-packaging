#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  BA="$ROOT/build-all.sh"
  WM="$ROOT/common/write-manifest.sh"
  T="$(mktemp -d "${TMPDIR:-/tmp}/ba.XXXXXX")"
}

teardown() { rm -rf "$T"; }

@test "--list_stages prints the 7 stages in order" {
  run "$BA" --list_stages
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' builder-image postgres neon images test-l1 test-l2 test-l3)" ]
}

@test "unknown stage is rejected with status 2" {
  run "$BA" --builddir="$T" --dry_run --stages=postgres,bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *bogus* ]]
}

@test "unknown option is rejected with status 2" {
  run "$BA" --builddir="$T" --nope
  [ "$status" -eq 2 ]
}

@test "invalid pg major is rejected with status 2" {
  run "$BA" --builddir="$T" --dry_run --pg_majors=17,13
  [ "$status" -eq 2 ]
  [[ "$output" == *13* ]]
}

@test "first dry run: every stage is stale" {
  run "$BA" --builddir="$T" --dry_run
  [ "$status" -eq 0 ]
  for s in builder-image postgres neon images test-l1 test-l2 test-l3; do
    [[ "$output" == *"would run: $s (stale)"* ]]
  done
}

@test "dry run only runs the selected stages" {
  run "$BA" --builddir="$T" --dry_run --stages=postgres
  [ "$status" -eq 0 ]
  [[ "$output" == *"would run: postgres (stale)"* ]]
  [[ "$output" != *"would run: neon"* ]]
}

@test "dry run executes nothing" {
  run "$BA" --builddir="$T" --dry_run
  [ ! -e "$T/.stamps" ]
  [ ! -e "$T/build-manifest.json" ]
}

@test "matching stamp gives current-skip, --force gives forced" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  h="$("$BA" --builddir="$T" --hash_of=postgres)"
  stage_mark_done "$T/.stamps" postgres "$h"
  run "$BA" --builddir="$T" --dry_run --stages=postgres
  [[ "$output" == *"would run: postgres (current-skip)"* ]]
  run "$BA" --builddir="$T" --dry_run --stages=postgres --force
  [[ "$output" == *"would run: postgres (forced)"* ]]
}

@test "changing --branch makes a current stage stale again" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  h="$("$BA" --builddir="$T" --hash_of=postgres)"
  stage_mark_done "$T/.stamps" postgres "$h"
  run "$BA" --builddir="$T" --dry_run --stages=postgres --branch=other
  [[ "$output" == *"would run: postgres (stale)"* ]]
}

@test "deleting a recorded output makes a stage stale again" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  h="$("$BA" --builddir="$T" --hash_of=postgres)"
  touch "$T/out.deb"
  stage_mark_done "$T/.stamps" postgres "$h" "$T/out.deb"
  run "$BA" --builddir="$T" --dry_run --stages=postgres
  [[ "$output" == *"would run: postgres (current-skip)"* ]]
  rm "$T/out.deb"
  run "$BA" --builddir="$T" --dry_run --stages=postgres
  [[ "$output" == *"would run: postgres (stale)"* ]]
}

@test "neon stage adds pg 17 to the effective majors" {
  run "$BA" --builddir="$T" --dry_run --stages=neon --pg_majors=15
  [ "$status" -eq 0 ]
  [[ "$output" == *"effective pg_majors: 15 17"* ]]
}

@test "no neon stage: majors are left alone" {
  run "$BA" --builddir="$T" --dry_run --stages=postgres --pg_majors=15
  [[ "$output" == *"effective pg_majors: 15"* ]]
  [[ "$output" != *"effective pg_majors: 15 17"* ]]
}

@test "effective majors are part of the neon stage hash" {
  a="$("$BA" --builddir="$T" --stages=neon --pg_majors=15,17 --hash_of=neon)"
  b="$("$BA" --builddir="$T" --stages=neon --pg_majors=15 --hash_of=neon)"
  [ "$a" = "$b" ]
  c="$("$BA" --builddir="$T" --stages=neon --pg_majors=14,17 --hash_of=neon)"
  [ "$a" != "$c" ]
}

@test "write-manifest on an empty builddir yields valid empty manifest" {
  run "$WM" "$T"
  [ "$status" -eq 0 ]
  run jq -e '(.packages==[]) and (.images==[]) and (.pg_submodules=={}) and (.neon_sha==null) and (.builder_image==null) and (.created_at|type=="string")' "$T/build-manifest.json"
  [ "$status" -eq 0 ]
}

@test "write-manifest fills fields from properties and debs" {
  mkdir -p "$T/deb" "$T/images" "$T/pkg/DEBIAN"
  printf 'Package: neon-storage\nVersion: 1:0.1-1.trixie\nArchitecture: all\nMaintainer: x <x@y>\nDescription: t\n' >"$T/pkg/DEBIAN/control"
  dpkg-deb --build "$T/pkg" "$T/deb/neon-storage_0.1_all.deb" >/dev/null
  printf 'NEON_REPO=https://example/neon.git\nNEON_REF=main\nBUILDER_IMAGE=neon-builder:trixie-abc\n' >"$T/build-all.properties"
  printf 'NEON_SHA=deadbeef\n' >"$T/neon.properties"
  printf 'PG_SHA=cafe17\n' >"$T/neon-postgresql-17.properties"
  printf 'PG_SHA=cafe16\n' >"$T/neon-postgresql-16.properties"
  touch "$T/images/storage.tar"
  run "$WM" "$T"
  [ "$status" -eq 0 ]
  m="$T/build-manifest.json"
  [ "$(jq -r .neon_sha "$m")" = deadbeef ]
  [ "$(jq -r .neon_repo "$m")" = https://example/neon.git ]
  [ "$(jq -r .neon_ref "$m")" = main ]
  [ "$(jq -r .builder_image "$m")" = neon-builder:trixie-abc ]
  [ "$(jq -r '.pg_submodules["17"]' "$m")" = cafe17 ]
  [ "$(jq -r '.pg_submodules["16"]' "$m")" = cafe16 ]
  [ "$(jq -r '.packages[0].name' "$m")" = neon-storage ]
  [ "$(jq -r '.packages[0].version' "$m")" = "1:0.1-1.trixie" ]
  [ "$(jq -r '.packages[0].file' "$m")" = deb/neon-storage_0.1_all.deb ]
  [ "$(jq -r '.packages[0].sha256' "$m")" = "$(sha256sum "$T/deb/neon-storage_0.1_all.deb" | cut -d' ' -f1)" ]
  [ "$(jq -r '.images[0].file' "$m")" = images/storage.tar ]
}
