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

# upstream_compose_fixture DIR -> the two upstream files the strip rewrites
upstream_compose_fixture() {
  mkdir -p "$1/compute_wrapper/var/db/postgres/configs" "$1/compute_wrapper/shell"
  echo '"value": "neon,pg_cron,timescaledb,pg_stat_statements",' >"$1/compute_wrapper/var/db/postgres/configs/config.json"
  printf '%s\n' 'a=1' 'sed -i "s|${shared_libraries}|${shared_libraries},${ulid_extension}|" ${CONFIG_FILE}' 'b=2' >"$1/compute_wrapper/shell/compute.sh"
}

@test "strip_third_party_preloads with empty KEEP drops pg_cron, timescaledb and the ulid step" {
  local d="$T/c"
  upstream_compose_fixture "$d"
  strip_third_party_preloads "$d" ""
  grep -q '"neon,pg_stat_statements"' "$d/compute_wrapper/var/db/postgres/configs/config.json"
  [ "$(cat "$d/compute_wrapper/shell/compute.sh")" = "$(printf 'a=1\nb=2')" ]
}

@test "strip_third_party_preloads keeps the KEEP libraries in upstream order" {
  local d="$T/c"
  upstream_compose_fixture "$d"
  strip_third_party_preloads "$d" pg_cron
  grep -q '"neon,pg_cron,pg_stat_statements"' "$d/compute_wrapper/var/db/postgres/configs/config.json"
  [ "$(cat "$d/compute_wrapper/shell/compute.sh")" = "$(printf 'a=1\nb=2')" ]
  upstream_compose_fixture "$d"
  strip_third_party_preloads "$d" "timescaledb pg_cron"
  grep -q '"neon,pg_cron,timescaledb,pg_stat_statements"' "$d/compute_wrapper/var/db/postgres/configs/config.json"
}

# ext_fixture DIR -> an extensions stage output dir: level1.list, and
# built-NN.list with pg_cron built for 17 only
ext_fixture() {
  mkdir -p "$1"
  printf '%s\n' 'online_advisor majors=17' 'pg_cron preload=pg_cron majors=17' 'vector majors=16,17' \
    'pgaudit preload=pgaudit majors=16,17' 'pgauditlogtofile preload=pgaudit,pgauditlogtofile majors=16,17' \
    'unit' >"$1/level1.list"
  printf '%s\n' neon-postgresql-16-pgvector neon-postgresql-16-pgaudit neon-postgresql-16-unit >"$1/built-16.list"
  printf '%s\n' neon-postgresql-17-online-advisor neon-postgresql-17-pg-cron neon-postgresql-17-pgvector \
    neon-postgresql-17-pgaudit neon-postgresql-17-unit >"$1/built-17.list"
}

@test "level3_keep_preloads names pg_cron only for a major that built it" {
  ext_fixture "$T/ext"
  [ "$(level3_keep_preloads 17 "$T/ext")" = pg_cron ]
  [ -z "$(level3_keep_preloads 16 "$T/ext")" ]
  [ -z "$(level3_keep_preloads 15 "$T/ext")" ]
}

@test "level3 expected cases add one ext case per extension valid for the major" {
  ext_fixture "$T/ext"
  run level3_expected_cases "16 17" "$T/ext"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' ports images v16:up v16:write-read v16:extension v16:ext:vector v16:ext:unit \
    v17:up v17:write-read v17:extension v17:ext:online_advisor v17:ext:pg_cron v17:ext:vector v17:ext:unit)" ]
  [[ "$output" != *v16:ext:online_advisor* && "$output" != *ext:pgaudit* ]]
}

@test "level3 ext cases skip a pg_cron preload on a major without pg_cron" {
  ext_fixture "$T/ext"
  echo 'pg_cron preload=pg_cron majors=16,17' >"$T/ext/level1.list"
  run level3_ext_cases 16 "$T/ext"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(level3_ext_cases 17 "$T/ext")" = pg_cron ]
}

@test "level3 ext cases give one case per control of a multi-control entry" {
  mkdir -p "$T/ext"
  printf '%s\n' 'h3 majors=17' 'h3_postgis majors=17' 'vector majors=14,17' >"$T/ext/level1.list"
  [ "$(level3_ext_cases 17 "$T/ext")" = "$(printf '%s\n' h3 h3_postgis vector)" ]
  [ "$(level3_ext_cases 14 "$T/ext")" = vector ]
  run level3_expected_cases 17 "$T/ext"
  [[ "$output" == *"v17:ext:h3"$'\n'"v17:ext:h3_postgis"* ]]
}

@test "level3 ext cases are none without an extensions list" {
  run level3_ext_cases 17 "$T/nope"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "stage test-l3 hash follows the extensions level1.list" {
  BA="$ROOT/build-all.sh"
  mkdir -p "$T/extensions"
  echo 'vector' >"$T/extensions/level1.list"
  h1="$("$BA" --builddir="$T" --hash_of=test-l3)"
  echo 'unit' >>"$T/extensions/level1.list"
  h2="$("$BA" --builddir="$T" --hash_of=test-l3)"
  [ "$h1" != "$h2" ]
  grep -q 'tests/lib/level1-lists.sh' <<<"$(sed -n '/^stage_files()/,/^}/p' "$BA")"
}

@test "the compute Dockerfile installs EXT_PACKAGES with the neon packages" {
  grep -q '^ARG EXT_PACKAGES=""$' "$ROOT/docker/compute/Dockerfile"
  grep -q 'neon-compute-tools locales ca-certificates ${EXT_PACKAGES}' "$ROOT/docker/compute/Dockerfile"
}

@test "strip_third_party_preloads fails when upstream's preload string changed shape" {
  local d="$T/c"
  upstream_compose_fixture "$d"
  echo '"value": "neon",' >"$d/compute_wrapper/var/db/postgres/configs/config.json"
  run strip_third_party_preloads "$d" pg_cron
  [ "$status" -ne 0 ]
  [[ "$output" == *"unexpected shared_preload_libraries"* ]]
}

@test "strip_third_party_preloads fails when compute.sh has no ulid step" {
  local d="$T/c"
  upstream_compose_fixture "$d"
  printf '%s\n' 'a=1' 'b=2' >"$d/compute_wrapper/shell/compute.sh"
  run strip_third_party_preloads "$d" pg_cron
  [ "$status" -ne 0 ]
  [[ "$output" == *"no ulid_extension step"* ]]
}
