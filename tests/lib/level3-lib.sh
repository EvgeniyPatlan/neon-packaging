#!/usr/bin/env bash
# Pure helpers and constants of verification level 3 (tests/level3-images.sh).
# Needs common-functions.sh (log_error) for its error paths.

# Host ports the upstream compose file publishes (minio, pageserver,
# safekeepers, storage broker, compute).
# shellcheck disable=SC2034 # used by tests/level3-images.sh
LEVEL3_PORTS="9000 9001 9898 7676 7677 7678 50051 55433 3080"

# level3_expected_cases MAJORS -> every case name a full run reports
level3_expected_cases() {
  local nn
  printf '%s\n' ports images
  for nn in $1; do
    printf '%s\n' "v$nn:up" "v$nn:write-read" "v$nn:extension"
  done
}

# compose_project NN -> compose project name; one per major and build
compose_project() { echo "neonpkg-${BUILD_ID:-local}-$1"; }

# listening_ports -> decimal ports with a socket in LISTEN state, read from
# /proc/net/tcp or tcp6 on stdin
listening_ports() {
  local _ local_addr _ state _
  while read -r _ local_addr _ state _; do
    if [[ "$state" == 0A ]]; then echo "$((16#${local_addr##*:}))"; fi
  done
}

# busy_ports "WANTED..." -> the wanted ports found in the listening list on
# stdin, space separated, ascending
busy_ports() {
  local want=" $1 " p busy=()
  while read -r p; do
    if [[ "$want" == *" $p "* ]]; then busy+=("$p"); fi
  done < <(sort -un)
  echo "${busy[*]}"
}

# image_tag_version TAGFILE -> the tag part of the "repo:tag" it holds
image_tag_version() {
  local line
  line="$(head -n1 "$1")"
  echo "${line##*:}"
}

# image_files BUILDDIR MAJORS VERSION -> the image tarballs of exactly
# this version to load: neon and each compute-node-vNN (missing ones are
# simply not listed; older versions in images/ are ignored)
image_files() {
  local nn f="$1/images"
  [[ ! -f "$f/neon_$3.tar.zst" ]] || echo "$f/neon_$3.tar.zst"
  for nn in $2; do
    [[ ! -f "$f/compute-node-v${nn}_$3.tar.zst" ]] || echo "$f/compute-node-v${nn}_$3.tar.zst"
  done
}

# current_image_version BUILDDIR -> neon VERSION of the current build, epoch
# stripped, as stage_images tags its images
current_image_version() {
  local v
  v="$(prop_get "$1/neon.properties" VERSION)" || return 1
  echo "${v#1:}"
}

# strip_third_party_preloads COMPOSE_DIR -> adapts a copy of upstream's
# compose dir to a compute image that only has Postgres and the neon
# extensions (third-party extensions are not packaged yet): removes pg_cron
# and timescaledb from the spec's shared_preload_libraries and the step in
# compute.sh that appends the pgx_ulid/ulid library. Fails when upstream's
# files no longer look the way this expects.
strip_third_party_preloads() {
  local cfg="$1/compute_wrapper/var/db/postgres/configs/config.json" sh="$1/compute_wrapper/shell/compute.sh"
  grep -q 'neon,pg_cron,timescaledb,pg_stat_statements' "$cfg" ||
    { log_error "unexpected shared_preload_libraries in $cfg"; return 1; }
  sed -i 's/neon,pg_cron,timescaledb,pg_stat_statements/neon,pg_stat_statements/' "$cfg"
  grep -q 'ulid_extension}|"' "$sh" ||
    { log_error "no ulid_extension step in $sh"; return 1; }
  sed -i '/ulid_extension}|"/d' "$sh"
}
