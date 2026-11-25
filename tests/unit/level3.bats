#!/usr/bin/env bats
# Pure helpers of verification level 3 (no docker).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$(mktemp -d "${TMPDIR:-/tmp}/l3.XXXXXX")"
  source "$BATS_TEST_DIRNAME/fixtures/neon-repo.bash"
  FIX="$T-neon"
  make_neon_fixture "$FIX"
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  source "$ROOT/tests/lib/level3-lib.sh"
}

teardown() { rm -rf "$T" "$FIX"; }

@test "normalize_majors is shared and works from tests/lib/majors.sh" {
  source "$ROOT/tests/lib/majors.sh"
  [ "$(normalize_majors '17,14 17')" = "14 17" ]
  run normalize_majors 'x'
  [ "$status" -ne 0 ]
}

@test "level3 expected cases: ports, images, then three per major" {
  run level3_expected_cases "16 17"
  [ "$output" = "$(printf '%s\n' ports images v16:up v16:write-read v16:extension v17:up v17:write-read v17:extension)" ]
}

@test "listening_ports reads LISTEN sockets of /proc/net/tcp as decimal" {
  cat >"$T/tcp" <<'P'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000:26C2 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1 1 0
   1: 0100007F:1F90 0100007F:9C40 01 00000000:00000000 00:00000000 00000000     0        0 2 1 0
   2: 0100007F:2328 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 3 1 0
P
  run listening_ports <"$T/tcp"
  [ "$output" = "$(printf '%s\n' 9922 9000)" ]
}

@test "busy_ports names only the wanted ports that are listening" {
  run busy_ports "9000 9898 7676" < <(printf '%s\n' 9898 22 7676)
  [ "$output" = "7676 9898" ] || [ "$output" = "9898 7676" ]
  run busy_ports "9000" < <(printf '%s\n' 22)
  [ -z "$output" ]
}

@test "level3_ports are the host ports of the brief" {
  [ "$LEVEL3_PORTS" = "9000 9001 9898 7676 7677 7678 50051 55433 3080" ]
}

@test "compose_project follows BUILD_ID, default local" {
  [ "$(BUILD_ID=test compose_project 17)" = neonpkg-test-17 ]
  [ "$(unset BUILD_ID; compose_project 14)" = neonpkg-local-14 ]
}

@test "image_tag_version extracts the tag from a repo:tag file" {
  echo "neon-packaging/neon:0.8475" >"$T/neon_0.8475.tag"
  [ "$(image_tag_version "$T/neon_0.8475.tag")" = 0.8475 ]
}

@test "image_files lists only the given version of neon and the requested majors" {
  mkdir "$T/images"
  touch "$T/images/neon_0.9.tar.zst" "$T/images/compute-node-v16_0.9.tar.zst" \
    "$T/images/compute-node-v17_0.9.tar.zst" "$T/images/compute-node-v14_0.9.tar.zst" \
    "$T/images/neon_0.10.tar.zst" "$T/images/compute-node-v16_0.10.tar.zst"
  run image_files "$T" "16 17" 0.9
  [ "$(wc -l <<<"$output")" -eq 3 ]
  [[ "$output" != *v14* && "$output" != *0.10* ]]
}

@test "current_image_version strips the epoch of neon.properties VERSION" {
  printf 'VERSION=1:0.9\n' >"$T/neon.properties"
  [ "$(current_image_version "$T")" = 0.9 ]
  run current_image_version "$T/nope"
  [ "$status" -ne 0 ]
}

@test "stale older images neither get selected nor change the hash" {
  BA="$ROOT/build-all.sh"
  mkdir -p "$T/images"
  printf 'VERSION=0.9\n' >"$T/neon.properties"
  echo cur >"$T/images/neon_0.9.tar.zst"
  h1="$("$BA" --builddir="$T" --hash_of=test-l3)"
  echo old >"$T/images/neon_0.10.tar.zst"
  echo old >"$T/images/neon_0.10.tag"
  echo old >"$T/images/compute-node-v17_0.1.tar.zst"
  h2="$("$BA" --builddir="$T" --hash_of=test-l3)"
  [ "$h1" = "$h2" ]
}

@test "resolve_images takes the current version, not the lexically last tag" {
  source "$ROOT/tests/level3-images.sh"
  BUILDDIR="$T" MAJORS=17
  mkdir "$T/images"
  printf 'VERSION=1:0.9\n' >"$T/neon.properties"
  echo "$IMAGE_PREFIX/neon:0.9" >"$T/images/neon_0.9.tag"
  echo "$IMAGE_PREFIX/neon:0.99" >"$T/images/neon_0.99.tag"
  touch "$T/images/neon_0.9.tar.zst" "$T/images/neon_0.99.tar.zst" \
    "$T/images/compute-node-v17_0.9.tar.zst"
  resolve_images
  [ "$IMAGE_TAG" = 0.9 ]
  [[ "$IMAGE_FILES" == *neon_0.9.tar.zst*compute-node-v17_0.9.tar.zst ]]
  rm "$T/images/compute-node-v17_0.9.tar.zst"
  run resolve_images
  [ "$status" -ne 0 ]
}

@test "versions.sh pins the level 3 compose images by digest" {
  [[ "$L3_MINIO_IMAGE" == *@sha256:* && "$L3_MC_IMAGE" == *@sha256:* && "$L3_POSTGRES_IMAGE" == *@sha256:* ]]
  grep -q 'L3_POSTGRES_IMAGE' "$ROOT/tests/level3.d/minio-override.yml"
}

@test "stage test-l3 hash covers script, libs, tools image and images dir" {
  BA="$ROOT/build-all.sh"
  files="$(sed -n '/^stage_files()/,/^}/p' "$BA")"
  local p
  for p in tests/level3-images.sh tests/lib/level3-lib.sh tests/lib/junit.sh tests/lib/majors.sh docker/tools tests/level3.d; do
    [[ "$files" == *"$p"* ]]
  done
  mkdir -p "$T/images"
  printf 'VERSION=0.1\n' >"$T/neon.properties"
  echo a >"$T/images/neon_0.1.tar.zst"
  h1="$("$BA" --builddir="$T" --hash_of=test-l3)"
  echo b >"$T/images/neon_0.1.tar.zst"
  h2="$("$BA" --builddir="$T" --hash_of=test-l3)"
  [ "$h1" != "$h2" ]
}

@test "strip_third_party_preloads drops pg_cron, timescaledb and the ulid step" {
  local d="$T/c"
  mkdir -p "$d/compute_wrapper/var/db/postgres/configs" "$d/compute_wrapper/shell"
  echo '"value": "neon,pg_cron,timescaledb,pg_stat_statements",' >"$d/compute_wrapper/var/db/postgres/configs/config.json"
  printf '%s\n' 'a=1' 'sed -i "s|${shared_libraries}|${shared_libraries},${ulid_extension}|" ${CONFIG_FILE}' 'b=2' >"$d/compute_wrapper/shell/compute.sh"
  strip_third_party_preloads "$d"
  grep -q '"neon,pg_stat_statements"' "$d/compute_wrapper/var/db/postgres/configs/config.json"
  [ "$(cat "$d/compute_wrapper/shell/compute.sh")" = "$(printf 'a=1\nb=2')" ]
}

@test "strip_third_party_preloads fails when upstream changed shape" {
  local d="$T/c"
  mkdir -p "$d/compute_wrapper/var/db/postgres/configs" "$d/compute_wrapper/shell"
  echo '"value": "neon",' >"$d/compute_wrapper/var/db/postgres/configs/config.json"
  : >"$d/compute_wrapper/shell/compute.sh"
  run strip_third_party_preloads "$d"
  [ "$status" -ne 0 ]
}
