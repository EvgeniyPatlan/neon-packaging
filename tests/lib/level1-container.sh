#!/usr/bin/env bash
# Runs INSIDE the containers started by tests/level1-packages.sh. Result lines
# go to stdout in the @@CASE@@ protocol (tests/lib/case-emit.sh); everything
# else is plain log output.
#   lintian                 lintian (builder image) over /repo/*.deb
#   runpath                 RUNPATH/RPATH of every ELF file in /repo/*.deb (builder image:
#                           dpkg-deb and readelf)
#   install PKG             apt-get install PKG alone (fresh debian image)
#   all                     install everything, then version / ldd / extensions
# Mounts: /repo (apt repo, ro), /tests (this directory's parent, ro),
# /level1.d (extension lists, ro), /level1-ext.list (the extensions stage's
# list, ro, when there is one). Env for "all": MAJORS, PKGS, PG_SHA_<NN>.
# Sourcing it (unit tests) defines the functions only.
set -uo pipefail

LEVEL1_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/level1-lists.sh
source "$LEVEL1_LIB/level1-lists.sh"
# shellcheck source=tests/lib/case-emit.sh
source "$LEVEL1_LIB/case-emit.sh"
REPO_MOUNT="${LEVEL1_REPO:-/repo}"
SUPPRESS_FILE="${LEVEL1_SUPPRESS:-/tests/lintian/suppress.tags}"

export DEBIAN_FRONTEND=noninteractive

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

# --- runpath ----------------------------------------------------------

# is_elf FILE -> 0 when FILE starts with the ELF magic (od: no NUL bytes reach the shell)
is_elf() { [[ "$(od -An -c -N4 -- "$1" 2>/dev/null | tr -d ' ')" == '177ELF' ]]; }

# runpath_violations ROOT -> "PATH: RUNPATH|RPATH entry 'E'" for every search-path entry of an
# ELF file under ROOT (an unpacked deb) other than /opt/neon/vNN/lib of the major the file is
# installed under (/opt/neon/vNN/...); a file anywhere else may carry none, and an empty entry
# (the current directory) is always one. A readelf failure is reported too. The packages'
# custom-library-search-path lintian override would hide a stray entry, so it is caught here.
runpath_violations() {
  local root="$1" f rel want out tag paths rest e
  while IFS= read -r -d '' f; do
    is_elf "$f" || continue
    rel="${f#"$root"}" want=""
    if [[ "$rel" =~ ^/opt/neon/v([0-9]+)/ ]]; then want="/opt/neon/v${BASH_REMATCH[1]}/lib"; fi
    if ! out="$(readelf -dW "$f" 2>&1)"; then
      printf '%s: readelf failed: %s\n' "$rel" "$out"
      continue
    fi
    while IFS=$'\t' read -r tag paths; do
      rest="$paths:"
      while [[ -n "$rest" ]]; do
        e="${rest%%:*}" rest="${rest#*:}"
        [[ -n "$want" && "$e" == "$want" ]] || printf "%s: %s entry '%s'\n" "$rel" "$tag" "$e"
      done
    done < <(sed -nE 's/^.*\((RUNPATH|RPATH)\)[^[]*\[(.*)\]$/\1\t\2/p' <<<"$out")
  done < <(find "$root" -type f -print0 | LC_ALL=C sort -z)
}

run_runpath() {
  local deb tmp out bad
  for deb in "$REPO_MOUNT"/*.deb; do
    tmp="$(mktemp -d)"
    if ! out="$(dpkg-deb -x "$deb" "$tmp" 2>&1)"; then
      emit "runpath:$(basename "$deb")" fail "dpkg-deb -x failed: $out"
    elif bad="$(runpath_violations "$tmp")" && [[ -z "$bad" ]]; then
      emit "runpath:$(basename "$deb")" pass
    else
      emit "runpath:$(basename "$deb")" fail "search path outside /opt/neon/vNN/lib:"$'\n'"$bad"
    fi
    rm -rf "$tmp"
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

# try_extension NN DATADIR NAME PRELOAD -> emits the case. PRELOAD is a
# comma list for shared_preload_libraries, or "-" (or empty) for none.
# CASCADE also creates the extensions NAME's control file requires.
try_extension() {
  local nn="$1" data="$2" name="$3" preload="$4" bin="/opt/neon/v$1/bin" out
  local opts=(-c listen_addresses= -c unix_socket_directories=/tmp -c port=54329)
  [[ "$preload" == - || -z "$preload" ]] || opts+=(-c "shared_preload_libraries=$preload")
  # 18+: a Neon compute runs io_method=sync, and the neon library refuses to
  # start under any other io_method (FATAL), so test the extensions the same way.
  (( nn >= 18 )) && opts+=(-c io_method=sync)
  if ! out="$(as_pg "$bin/pg_ctl" -D "$data" -o "${opts[*]}" -l "$data/log" -w start 2>&1)"; then
    emit "create-extension:v$nn:$name" fail "$out $(tail -n 20 "$data/log" 2>/dev/null)"
    return
  fi
  if out="$(as_pg "$bin/psql" -h /tmp -p 54329 -d postgres -v ON_ERROR_STOP=1 \
    -c "CREATE EXTENSION \"$name\" CASCADE" 2>&1)"; then
    emit "create-extension:v$nn:$name" pass
  else
    emit "create-extension:v$nn:$name" fail "$out"
  fi
  as_pg "$bin/pg_ctl" -D "$data" -m fast -w stop >/dev/null 2>&1 || true
}

# check_extensions NN -> one create-extension case per entry for NN. Each case
# gets a fresh copy of one initdb cluster: an extension created earlier (e.g.
# pgaudit, whose hooks reject DDL unless it is preloaded) cannot affect it.
check_extensions() {
  local nn="$1" root="${LEVEL1_PGDATA_ROOT:-/tmp}" name preload out
  local pristine="$root/pgdata-v$1-initdb" data="$root/pgdata-v$1"
  install -d -o pgtest "$pristine"
  if ! out="$(as_pg "/opt/neon/v$nn/bin/initdb" -D "$pristine" -A trust 2>&1)"; then
    while read -r name preload; do
      emit "create-extension:v$nn:$name" fail "initdb failed: $out"
    done < <(entries_for "$nn")
    return
  fi
  while read -r name preload; do
    rm -rf "$data"
    if ! out="$(cp -a "$pristine" "$data" 2>&1)"; then
      emit "create-extension:v$nn:$name" fail "copying the initdb cluster failed: $out"
      continue
    fi
    try_extension "$nn" "$data" "$name" "$preload"
  done < <(entries_for "$nn")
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

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  case "${1:-}" in
    lintian) run_lintian ;;
    runpath) run_runpath ;;
    install) run_install "$2" ;;
    all) run_all ;;
    *) echo "usage: level1-container.sh lintian|runpath|install PKG|all" >&2; exit 2 ;;
  esac
fi
