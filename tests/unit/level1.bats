#!/usr/bin/env bats
# Drives the level 1 case logic with stub commands (no docker).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$(mktemp -d "${TMPDIR:-/tmp}/l1.XXXXXX")"
  mkdir -p "$T/bin" "$T/repo"
  : >"$T/repo/a_1_amd64.deb"
  printf '# c\nsuppressed-tag\n' >"$T/suppress.tags"
}

teardown() { rm -rf "$T"; }

# stub_lintian RC [OUTPUT]
stub_lintian() {
  printf '#!/bin/sh\n[ -n "%s" ] && echo "%s"\nexit %s\n' "${2:-}" "${2:-}" "$1" >"$T/bin/lintian"
  chmod +x "$T/bin/lintian"
}

run_lintian_case() {
  PATH="$T/bin:$PATH" LEVEL1_REPO="$T/repo" LEVEL1_SUPPRESS="$T/suppress.tags" \
    run "$ROOT/tests/lib/level1-container.sh" lintian
}

@test "lintian exiting 127 with no output is a failure, not a pass" {
  stub_lintian 127
  run_lintian_case
  [[ "$output" == *"lintian:a_1_amd64.deb"$'\t'fail$'\t'* ]]
  [[ "$output" == *"exited 127"* ]]
}

@test "lintian killed (137) is a failure" {
  stub_lintian 137
  run_lintian_case
  [[ "$output" == *$'\t'fail$'\t'*"exited 137"* ]]
}

@test "lintian exit 2 without an E: line is a failure" {
  stub_lintian 2 "x is not a readable file"
  run_lintian_case
  [[ "$output" == *$'\t'fail$'\t'*"without any E: tag"* ]]
}

@test "lintian clean run passes" {
  stub_lintian 0
  run_lintian_case
  [[ "$output" == *"lintian:a_1_amd64.deb"$'\t'pass$'\t'* ]]
}

@test "lintian E: with a suppressed tag passes, with another tag fails" {
  stub_lintian 2 "E: a: suppressed-tag [x]"
  run_lintian_case
  [[ "$output" == *$'\t'pass$'\t'* ]]
  stub_lintian 2 "E: a: real-problem [x]"
  run_lintian_case
  [[ "$output" == *$'\t'fail$'\t'*"real-problem"* ]]
}

# Loads run_group with a throwaway suite.
load_host() {
  source "$ROOT/tests/level1-packages.sh"
  LOG_DIR="$T"
  junit_begin t
}

@test "run_group fails an expected case a truncated container never reported" {
  load_host
  fake() { printf '@@CASE@@\tone\tpass\t\n'; }
  run_group g $'one\ntwo' fake
  [ "$JUNIT_TESTS" -eq 2 ]
  [ "$JUNIT_FAILURES" -eq 1 ]
  [[ "$JUNIT_BODY" == *'name="two"'*"not reported"* ]]
}

@test "run_group fails when the container exits non-zero even after reporting cases" {
  load_host
  fake() { printf '@@CASE@@\tone\tpass\t\n'; return 3; }
  run_group g one fake
  [ "$JUNIT_FAILURES" -eq 1 ]
  [[ "$JUNIT_BODY" == *'name="container:g"'* ]]
}

@test "run_group is quiet when everything expected is reported and exit is 0" {
  load_host
  fake() { printf '@@CASE@@\tone\tpass\t\n@@CASE@@\ttwo\tpass\t\n'; }
  run_group g $'one\ntwo' fake
  [ "$JUNIT_TESTS" -eq 2 ]
  [ "$JUNIT_FAILURES" -eq 0 ]
}

# --- extension lists (tests/level1.d + extensions/level1.list) -------

# write_lists -> $T/l1d/neon.list and $T/ext.list as the extensions stage writes it
write_lists() {
  mkdir -p "$T/l1d"
  printf '# c\nneon_utils\nneon_test_utils preload=neon\n' >"$T/l1d/neon.list"
  printf '%s\n' 'hypopg majors=14,15,16,17' 'online_advisor majors=17' \
    'pgauditlogtofile preload=pgaudit,pgauditlogtofile majors=14,15,16,17' >"$T/ext.list"
}

@test "list_entries reads level1.d and the extension list: name preload majors, - when absent" {
  source "$ROOT/tests/lib/level1-lists.sh"
  write_lists
  run list_entries "$T/l1d" "$T/ext.list"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'neon_utils - -' 'neon_test_utils neon -' 'hypopg - 14,15,16,17' \
    'online_advisor - 17' 'pgauditlogtofile pgaudit,pgauditlogtofile 14,15,16,17')" ]
}

@test "list_entries without the extension list reads level1.d only" {
  source "$ROOT/tests/lib/level1-lists.sh"
  write_lists
  run list_entries "$T/l1d" "$T/missing.list"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "list_entries rejects an unknown option or a malformed majors list" {
  source "$ROOT/tests/lib/level1-lists.sh"
  mkdir -p "$T/l1d"
  printf 'x preloads=y\n' >"$T/l1d/a.list"
  run list_entries "$T/l1d" ""
  [ "$status" -ne 0 ]
  [[ "$output" == *"preloads=y"* ]]
  printf 'x majors=17,\n' >"$T/l1d/a.list"
  run list_entries "$T/l1d" ""
  [ "$status" -ne 0 ]
  [[ "$output" == *"majors=17,"* ]]
}

@test "entries_for keeps an entry with majors= only for those majors" {
  source "$ROOT/tests/lib/level1-lists.sh"
  write_lists
  run entries_for 16 "$T/l1d" "$T/ext.list"
  [[ "$output" != *online_advisor* ]]
  [[ "$output" == *"hypopg -"* ]]
  run entries_for 17 "$T/l1d" "$T/ext.list"
  [[ "$output" == *"online_advisor -"* ]]
}

@test "expected_all has one create-extension case per control line" {
  load_host
  mkdir -p "$T/l1d"
  printf '%s\n' 'h3 majors=17' 'h3_postgis majors=17' >"$T/ext.list"
  L1_LIST_DIR="$T/l1d" L1_EXT_LIST="$T/ext.list" MAJORS="16 17"
  run expected_all
  [[ "$output" == *"create-extension:v17:h3"* ]]
  [[ "$output" == *"create-extension:v17:h3_postgis"* ]]
  [[ "$output" != *"create-extension:v16:h3"* ]]
}

@test "expected_all has create-extension for an online_advisor majors=17 entry on v17 only" {
  load_host
  write_lists
  L1_LIST_DIR="$T/l1d" L1_EXT_LIST="$T/ext.list" MAJORS="16 17"
  run expected_all
  [[ "$output" == *"create-extension:v17:online_advisor"* ]]
  [[ "$output" != *"create-extension:v16:online_advisor"* ]]
  [[ "$output" == *"create-extension:v16:hypopg"* ]]
  [[ "$output" == *"create-extension:v16:neon_utils"* ]]
}

# load_container -> the container script's functions, as_pg recording each
# command (one argument per line) in $T/cmds
load_container() {
  source "$ROOT/tests/lib/level1-container.sh"
  as_pg() { printf '%s\n' "$@" '--' >>"$T/cmds"; }
}

@test "a preload list reaches pg_ctl as one shared_preload_libraries setting; CREATE uses CASCADE" {
  load_container
  run try_extension 17 "$T/data" pgauditlogtofile pgaudit,pgauditlogtofile
  [[ "$output" == *"create-extension:v17:pgauditlogtofile"$'\t'pass* ]]
  # pg_ctl -o gets one string; the setting appears in it exactly once, whole
  opts="$(grep -A1 -x -- -o "$T/cmds")"
  [[ "$opts" == *" -c shared_preload_libraries=pgaudit,pgauditlogtofile"* ]]
  [ "$(grep -o 'shared_preload_libraries=[^ ]*' <<<"$opts")" = shared_preload_libraries=pgaudit,pgauditlogtofile ]
  grep -qxF 'CREATE EXTENSION "pgauditlogtofile" CASCADE' "$T/cmds"
}

@test "18+ runs with io_method=sync, like a Neon compute; 14-17 never get the setting" {
  load_container
  run try_extension 18 "$T/data" neon_test_utils neon
  [[ "$output" == *"create-extension:v18:neon_test_utils"$'\t'pass* ]]
  opts="$(grep -A1 -x -- -o "$T/cmds")"
  [[ "$opts" == *" -c io_method=sync"* ]]
  : >"$T/cmds"
  run try_extension 17 "$T/data" neon_test_utils neon
  if grep -q io_method "$T/cmds"; then false; fi
}

@test "no preload (-) adds no shared_preload_libraries" {
  load_container
  run try_extension 17 "$T/data" hypopg -
  [[ "$output" == *$'\t'pass* ]]
  if grep -q shared_preload_libraries "$T/cmds"; then false; fi
}

@test "PKGS is every non-dbgsym package in repo/, extension packages included" {
  load_host
  BUILDDIR="$T" REPO_DIR="$T/repo"
  printf 'PG_MAJOR=17\n' >"$T/neon-postgresql-17.properties"
  rm -f "$T/repo/"*.deb
  for f in neon-storage_0.1-1.trixie_amd64.deb neon-postgresql-17_17.5-1.trixie_amd64.deb \
    neon-postgresql-17-dbgsym_17.5-1.trixie_amd64.deb neon-postgresql-17-hypopg_1.4.1-1.trixie_amd64.deb \
    neon-postgresql-17-hypopg-dbgsym_1.4.1-1.trixie_amd64.deb neon-postgresql-17-pgjwt_0.2.0-1.trixie_all.deb; do
    : >"$T/repo/$f"
  done
  discover_majors
  [ "$MAJORS" = 17 ]
  [ "$PKGS" = "neon-postgresql-17 neon-postgresql-17-hypopg neon-postgresql-17-pgjwt neon-storage" ]
}

@test "each create-extension case starts from a pristine copy of the initdb cluster" {
  load_container
  mkdir -p "$T/l1d"
  printf 'pgaudit preload=pgaudit\nvector\n' >"$T/l1d/a.list"
  export LEVEL1_D="$T/l1d" LEVEL1_EXT_LIST="" LEVEL1_PGDATA_ROOT="$T"
  install() { mkdir -p "${@: -1}"; }
  # initdb leaves a marker; each case records what its datadir holds, then dirties it
  as_pg() {
    case "$1" in
      */initdb) mkdir -p "$3" && : >"$3/PG_VERSION" ;;
      */pg_ctl) if [[ "$*" == *" start" ]]; then ls "$3" | paste -sd, >>"$T/seen"; : >"$3/dirty"; fi ;;
    esac
  }
  run check_extensions 17
  [[ "$output" == *"create-extension:v17:pgaudit"$'\t'pass* ]]
  [[ "$output" == *"create-extension:v17:vector"$'\t'pass* ]]
  [ "$(cat "$T/seen")" = "$(printf 'PG_VERSION\nPG_VERSION\n')" ]
}

# --- runpath (RUNPATH/RPATH of the shipped ELF files) ------------------

# fake_elf PATH [DYNAMIC-LINE...] -> an ELF-magic file at $T/root/PATH (PATH under /opt); the
# stub readelf prints the given dynamic-section lines for it, keyed by the path from /opt/ on
fake_elf() {
  local p="$1"
  shift
  mkdir -p "$(dirname "$T/root$p")" "$T/dyn$(dirname "$p")"
  printf '\177ELF\002\001\001' >"$T/root$p"
  printf '%s\n' "$@" >"$T/dyn$p"
}

stub_readelf() {
  mkdir -p "$T/bin" "$T/root"
  cat >"$T/bin/readelf" <<STUB
#!/bin/sh
for f; do :; done
rel="/opt/\${f#*/opt/}"
[ ! -f "$T/dyn\$rel" ] || cat "$T/dyn\$rel"
STUB
  chmod +x "$T/bin/readelf"
}

rp() { printf ' 0x000000000000001d (%s)            Library %s: [%s]' "$1" "${2,,}" "$2"; }

@test "runpath: /opt/neon/vNN/lib on a file installed under /opt/neon/vNN passes; non-ELF files are ignored" {
  stub_readelf
  fake_elf /opt/neon/v17/lib/postgresql/vector.so "$(rp RUNPATH /opt/neon/v17/lib)"
  fake_elf /opt/neon/v17/bin/pg_repack "$(rp RUNPATH /opt/neon/v17/lib)"
  fake_elf /opt/neon/v17/lib/postgresql/plain.so
  mkdir -p "$T/root/usr/share/doc/x"
  printf 'RUNPATH [/build]\n' >"$T/root/usr/share/doc/x/README"
  load_container
  PATH="$T/bin:$PATH" run runpath_violations "$T/root"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "runpath: the old rdkit.so's build-tree entry fails naming the file and only that entry" {
  stub_readelf
  fake_elf /opt/neon/v14/lib/postgresql/rdkit.so \
    "$(rp RUNPATH /opt/neon/v14/lib:/build/src/deb-neon-postgresql-14-rdkit/x/Code/PgSQL/rdkit/lib)"
  load_container
  PATH="$T/bin:$PATH" run runpath_violations "$T/root"
  [ "$output" = "/opt/neon/v14/lib/postgresql/rdkit.so: RUNPATH entry '/build/src/deb-neon-postgresql-14-rdkit/x/Code/PgSQL/rdkit/lib'" ]
}

@test "runpath: another major's lib, an empty entry, an RPATH and any entry outside /opt/neon/vNN fail" {
  stub_readelf
  fake_elf /opt/neon/v17/lib/postgresql/a.so "$(rp RUNPATH /opt/neon/v16/lib)"
  fake_elf /opt/neon/v17/lib/postgresql/b.so "$(rp RUNPATH /opt/neon/v17/lib:)"
  fake_elf /opt/neon/v17/lib/postgresql/c.so "$(rp RPATH /opt/neon/v17/lib:\$ORIGIN)"
  fake_elf /opt/neon/bin/tool "$(rp RUNPATH /opt/neon/v17/lib)"
  fake_elf /opt/neon/v17/lib/postgresql/d.so "$(rp RUNPATH /opt/neon/v17/lib/../../../tmp)"
  load_container
  PATH="$T/bin:$PATH" run runpath_violations "$T/root"
  [ "$output" = "$(printf '%s\n' \
    "/opt/neon/bin/tool: RUNPATH entry '/opt/neon/v17/lib'" \
    "/opt/neon/v17/lib/postgresql/a.so: RUNPATH entry '/opt/neon/v16/lib'" \
    "/opt/neon/v17/lib/postgresql/b.so: RUNPATH entry ''" \
    "/opt/neon/v17/lib/postgresql/c.so: RPATH entry '\$ORIGIN'" \
    "/opt/neon/v17/lib/postgresql/d.so: RUNPATH entry '/opt/neon/v17/lib/../../../tmp'")" ]
}

@test "runpath: a readelf failure on an ELF file is a violation, not a pass" {
  mkdir -p "$T/bin"
  printf '#!/bin/sh\necho "readelf: Error: bad" >&2\nexit 1\n' >"$T/bin/readelf"
  chmod +x "$T/bin/readelf"
  fake_elf /opt/neon/v17/lib/postgresql/x.so
  load_container
  PATH="$T/bin:$PATH" run runpath_violations "$T/root"
  [[ "$output" == "/opt/neon/v17/lib/postgresql/x.so: readelf failed: readelf: Error: bad" ]]
}

# stub_dpkg_deb -> dpkg-deb -x DEB DIR copies $T/trees/<deb basename>/. into DIR (fails if absent)
stub_dpkg_deb() {
  cat >"$T/bin/dpkg-deb" <<STUB
#!/bin/sh
[ "\$1" = -x ] || exit 2
src="$T/trees/\$(basename "\$2")"
[ -d "\$src" ] || { echo "dpkg-deb: error: not a debian format archive" >&2; exit 2; }
cp -a "\$src/." "\$3/"
STUB
  chmod +x "$T/bin/dpkg-deb"
}

@test "runpath mode: one runpath:<deb> case per deb, failing on a bad entry or an unreadable deb" {
  stub_readelf
  stub_dpkg_deb
  rm -f "$T/repo/"*.deb
  : >"$T/repo/good_1_amd64.deb"
  : >"$T/repo/old-rdkit_1_amd64.deb"
  : >"$T/repo/broken_1_amd64.deb"
  fake_elf /opt/neon/v17/lib/postgresql/ok.so "$(rp RUNPATH /opt/neon/v17/lib)"
  mkdir -p "$T/trees"
  mv "$T/root" "$T/trees/good_1_amd64.deb"
  fake_elf /opt/neon/v17/lib/postgresql/rdkit.so "$(rp RUNPATH /build/src/x/lib)"
  mv "$T/root" "$T/trees/old-rdkit_1_amd64.deb"
  PATH="$T/bin:$PATH" LEVEL1_REPO="$T/repo" run "$ROOT/tests/lib/level1-container.sh" runpath
  [[ "$output" == *"runpath:good_1_amd64.deb"$'\t'pass$'\t'* ]]
  [[ "$output" == *"runpath:old-rdkit_1_amd64.deb"$'\t'fail$'\t'*"/opt/neon/v17/lib/postgresql/rdkit.so: RUNPATH entry '/build/src/x/lib'"* ]]
  [[ "$output" == *"runpath:broken_1_amd64.deb"$'\t'fail$'\t'*"not a debian format archive"* ]]
}

@test "the host expects one runpath:<deb> case per deb, dbgsym debs included" {
  load_host
  REPO_DIR="$T/repo"
  : >"$T/repo/b-dbgsym_1_amd64.deb"
  [ "$(expected_per_deb runpath | paste -sd' ')" = "runpath:a_1_amd64.deb runpath:b-dbgsym_1_amd64.deb" ]
  [ "$(expected_per_deb lintian | paste -sd' ')" = "lintian:a_1_amd64.deb lintian:b-dbgsym_1_amd64.deb" ]
}
