#!/usr/bin/env bash
# Pure helpers and constants of verification level 3 (tests/level3-images.sh).
# Needs common-functions.sh (log_error) for its error paths.

# shellcheck source=tests/lib/level1-lists.sh
source "$(dirname "${BASH_SOURCE[0]}")/level1-lists.sh"

# Host ports the upstream compose file publishes (minio, pageserver,
# safekeepers, storage broker, compute).
# shellcheck disable=SC2034 # used by tests/level3-images.sh
LEVEL3_PORTS="9000 9001 9898 7676 7677 7678 50051 55433 3080"

# Third-party libraries of upstream's shared_preload_libraries, in upstream
# order, as "lib:package-suffix" (the package is neon-postgresql-NN-<suffix>).
LEVEL3_THIRD_PARTY_PRELOADS="pg_cron:pg-cron timescaledb:timescaledb"

# level3_keep_preloads NN EXT_DIR -> the space separated third-party preload
# libraries the compute image of major NN has, from EXT_DIR/built-NN.list
level3_keep_preloads() {
  local list="$2/built-$1.list" pair keep=()
  [[ -f "$list" ]] || return 0
  for pair in $LEVEL3_THIRD_PARTY_PRELOADS; do
    ! grep -qx "neon-postgresql-$1-${pair#*:}" "$list" || keep+=("${pair%%:*}")
  done
  echo "${keep[*]}"
}

# level3_ext_cases NN EXT_DIR -> the extensions of EXT_DIR/level1.list that
# level 3 creates on major NN: those valid for NN whose preload libraries
# all are in the compose spec (neon, pg_stat_statements and the kept
# third-party ones). Nothing without a list; fails on a malformed one.
level3_ext_cases() {
  local list="$2/level1.list" out name preload lib ok allowed
  [[ -f "$list" ]] || return 0
  allowed=" neon pg_stat_statements $(level3_keep_preloads "$1" "$2") "
  # no level1.d dir: only the extensions stage's list
  out="$(entries_for "$1" /nonexistent "$list")" || return 1
  while read -r name preload; do
    [[ -n "$name" ]] || continue
    ok=1
    if [[ "$preload" != - ]]; then
      for lib in ${preload//,/ }; do [[ "$allowed" == *" $lib "* ]] || ok=0; done
    fi
    ((ok)) && echo "$name"
  done <<<"$out"
  return 0
}

# level3_expected_cases MAJORS [EXT_DIR] -> every case name a full run
# reports; EXT_DIR (the extensions stage's output dir) adds vNN:ext:NAME
level3_expected_cases() {
  local nn exts e
  printf '%s\n' ports images
  for nn in $1; do
    printf '%s\n' "v$nn:up" "v$nn:write-read" "v$nn:extension"
    [[ -n "${2:-}" ]] || continue
    exts="$(level3_ext_cases "$nn" "$2")" || return 1
    for e in $exts; do echo "v$nn:ext:$e"; done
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

# strip_third_party_preloads COMPOSE_DIR KEEP -> adapts a copy of upstream's
# compose dir to a compute image that has only some of the third-party
# preload libraries: keeps those named in KEEP (space separated) in the
# spec's shared_preload_libraries, in upstream order, drops the other ones
# (pg_cron, timescaledb), and removes the step in compute.sh that appends the
# pgx_ulid/ulid library. Fails when upstream's files no longer look the way
# this expects.
strip_third_party_preloads() {
  local cfg="$1/compute_wrapper/var/db/postgres/configs/config.json" sh="$1/compute_wrapper/shell/compute.sh"
  local libs=neon pair
  for pair in $LEVEL3_THIRD_PARTY_PRELOADS; do
    [[ " $2 " != *" ${pair%%:*} "* ]] || libs+=",${pair%%:*}"
  done
  libs+=,pg_stat_statements
  grep -q 'neon,pg_cron,timescaledb,pg_stat_statements' "$cfg" ||
    { log_error "unexpected shared_preload_libraries in $cfg"; return 1; }
  sed -i "s/neon,pg_cron,timescaledb,pg_stat_statements/$libs/" "$cfg"
  grep -q 'ulid_extension}|"' "$sh" ||
    { log_error "no ulid_extension step in $sh"; return 1; }
  sed -i '/ulid_extension}|"/d' "$sh"
}
