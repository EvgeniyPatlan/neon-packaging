#!/usr/bin/env bash
# Runs INSIDE the containers started by tests/level1-packages.sh. Result lines
# go to stdout as "@@CASE@@<TAB>name<TAB>status<TAB>message" (newlines in the
# message are encoded as \036); everything else is plain log output.
#   lintian                 lintian (builder image) over /repo/*.deb
#   install PKG             apt-get install PKG alone (fresh debian image)
#   all                     install everything, then version / ldd / extensions
# Mounts: /repo (apt repo, ro), /tests (this directory's parent, ro),
# /level1.d (extension lists, ro). Env for "all": MAJORS, PKGS, PG_SHA_<NN>.
set -uo pipefail

LEVEL1_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/level1-lists.sh
source "$LEVEL1_LIB/level1-lists.sh"
REPO_MOUNT="${LEVEL1_REPO:-/repo}"
SUPPRESS_FILE="${LEVEL1_SUPPRESS:-/tests/lintian/suppress.tags}"

export DEBIAN_FRONTEND=noninteractive
TAB=$'\t'

# emit NAME STATUS [MESSAGE]
emit() {
  local msg="${3:-}"
  msg="$(printf '%s' "$msg" | tail -n 30 | tr '\n' '\036')"
  printf '@@CASE@@%s%s%s%s%s%s\n' "$TAB" "$1" "$TAB" "$2" "$TAB" "$msg"
}

setup_repo() {
  echo 'deb [trusted=yes] file:/repo ./' >/etc/apt/sources.list.d/neon-local.list
  # the flat repo only has Packages.gz; skip probing the other compressions
  echo 'Acquire::CompressionTypes::Order { "gz"; };' >/etc/apt/apt.conf.d/99neon-local
  apt-get update -qq >/dev/null
}

# --- lintian ----------------------------------------------------------

# unsuppressed_errors < lintian-output -> E: lines whose tag is not in the
# suppress list (/tests/lintian/suppress.tags)
unsuppressed_errors() {
  local tags line tag
  tags="$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$SUPPRESS_FILE" | grep -v '^$' || true)"
  while IFS= read -r line; do
    [[ "$line" == E:\ * ]] || continue
    tag="$(awk '{print $3}' <<<"$line")"
    grep -qxF -- "$tag" <<<"$tags" || printf '%s\n' "$line"
  done
}

# lintian_verdict RC OUTPUT ERRORS -> prints "pass" or "fail<TAB>message".
# Lintian exits 0 (nothing found) or 2 (error tags found). Anything else -
# 127 missing, 137 killed, a crash - is a failure, and so is 2 without any
# E: line (e.g. "not a readable file").
lintian_verdict() {
  local rc="$1" out="$2" errors="$3"
  if ((rc != 0 && rc != 2)); then
    printf 'fail\tlintian exited %s: %s' "$rc" "$out"
  elif ((rc == 2)) && ! grep -q '^E: ' <<<"$out"; then
    printf 'fail\tlintian exited 2 without any E: tag: %s' "$out"
  elif [[ -n "$errors" ]]; then
    printf 'fail\t%s' "$errors"
  else
    printf 'pass\t'
  fi
}

run_lintian() {
  local deb out rc=0 errors verdict
  for deb in "$REPO_MOUNT"/*.deb; do
    out="$(lintian --tag-display-limit 0 "$deb" 2>&1)" || rc=$?
    errors="$(unsuppressed_errors <<<"$out")"
    verdict="$(lintian_verdict "$rc" "$out" "$errors")"
    emit "lintian:$(basename "$deb")" "${verdict%%$'\t'*}" "${verdict#*$'\t'}"
    rc=0
  done
}

# --- install ----------------------------------------------------------

install_pkgs() {
  apt-get install -y --no-install-recommends "$@" 2>&1
}

run_install() {
  local pkg="$1" out
  setup_repo
  if out="$(install_pkgs "$pkg")"; then emit "install:$pkg" pass; else emit "install:$pkg" fail "$out"; fi
}

# --- version / ldd / create-extension ---------------------------------

check_version() {
  local nn="$1" want out
  want="PG_SHA_$nn"
  want="${!want}"
  if out="$("/opt/neon/v$nn/bin/postgres" --version 2>&1)" && [[ "$out" == *"$want"* ]]; then
    emit "version:v$nn" pass
  else
    emit "version:v$nn" fail "expected $want in: $out"
  fi
}

is_elf() { [[ "$(dd if="$1" bs=1 skip=1 count=3 2>/dev/null)" == ELF ]]; }

# missing_libs DIR -> "file: lib => not found" lines for every ELF under DIR
missing_libs() {
  local f
  while IFS= read -r -d '' f; do
    is_elf "$f" || continue
    ldd "$f" 2>&1 | grep 'not found' | sed "s|^|$f: |" || true
  done < <(find "$1" -type f -print0)
}

check_ldd() {
  local name="$1" dir="$2" missing
  missing="$(missing_libs "$dir")"
  if [[ -z "$missing" ]]; then emit "ldd:$name" pass; else emit "ldd:$name" fail "$missing"; fi
}

as_pg() { runuser -u pgtest -- "$@"; }

# try_extension NN DATADIR NAME PRELOAD -> emits the case
try_extension() {
  local nn="$1" data="$2" name="$3" preload="$4" bin="/opt/neon/v$1/bin" out
  local opts=(-c listen_addresses= -c unix_socket_directories=/tmp -c port=54329)
  [[ -z "$preload" ]] || opts+=(-c "shared_preload_libraries=$preload")
  if ! out="$(as_pg "$bin/pg_ctl" -D "$data" -o "${opts[*]}" -l "$data/log" -w start 2>&1)"; then
    emit "create-extension:v$nn:$name" fail "$out $(tail -n 20 "$data/log" 2>/dev/null)"
    return
  fi
  if out="$(as_pg "$bin/psql" -h /tmp -p 54329 -d postgres -v ON_ERROR_STOP=1 \
    -c "CREATE EXTENSION \"$name\"" 2>&1)"; then
    emit "create-extension:v$nn:$name" pass
  else
    emit "create-extension:v$nn:$name" fail "$out"
  fi
  as_pg "$bin/pg_ctl" -D "$data" -m fast -w stop >/dev/null 2>&1 || true
}

check_extensions() {
  local nn="$1" data="/tmp/pgdata-v$1" name preload out
  install -d -o pgtest "$data"
  if ! out="$(as_pg "/opt/neon/v$nn/bin/initdb" -D "$data" -A trust 2>&1)"; then
    while read -r name preload; do
      emit "create-extension:v$nn:$name" fail "initdb failed: $out"
    done < <(list_entries "${LEVEL1_D:-/level1.d}")
    return
  fi
  while read -r name preload; do
    try_extension "$nn" "$data" "$name" "$preload"
  done < <(list_entries "${LEVEL1_D:-/level1.d}")
}

run_all() {
  local nn out
  setup_repo
  # shellcheck disable=SC2086  # PKGS is a space-separated list
  if ! out="$(install_pkgs $PKGS)"; then
    emit install:all fail "$out"
    return
  fi
  emit install:all pass
  useradd -m pgtest
  for nn in $MAJORS; do
    check_version "$nn"
    check_ldd "v$nn" "/opt/neon/v$nn"
    check_extensions "$nn"
  done
  check_ldd bin /opt/neon/bin
}

case "${1:-}" in
  lintian) run_lintian ;;
  install) run_install "$2" ;;
  all) run_all ;;
  *) echo "usage: level1-container.sh lintian|install PKG|all" >&2; exit 2 ;;
esac
