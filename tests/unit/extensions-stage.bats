#!/usr/bin/env bats
# The extensions stage of build-all.sh, without docker: docker is a function,
# run-in-docker.sh is a fake in a throwaway ROOT that answers run-batch.sh
# calls from $T/failspec (lines "name NN phase" fail) and runs anything else
# on the host with /packaging and /build mapped. The manifest query is
# stubbed with fixture TSVs unless a test exercises it.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  BA="$ROOT/build-all.sh"
  T="$(mktemp -d "${TMPDIR:-/tmp}/exs.XXXXXX")"
  B="$T/b" FR="$T/root"
  SHA="$(printf 'a%.0s' {1..40})"
  export FAKE_T="$T" FAKE_ROOT="$FR" FAKE_B="$B"
  mkdir -p "$B/deb" "$B/repo" "$FR/common" "$FR/extensions"
  ln -s "$ROOT/extensions/lib" "$FR/extensions/lib"
  ln -s "$ROOT/common/versions.sh" "$FR/common/versions.sh"
  printf 'extensions:\n  hypopg:\n  online_advisor:\n  pg_cron:\n  pgvector:\n' >"$FR/common/extensions.yaml"
  mkdir -p "$B/extensions"
  : >"$T/failspec"; : >"$T/calls"
  make_fake_rid
  fake_dev_debs
  write_plan
}

teardown() { rm -rf "$T"; }

make_fake_rid() {
  cat >"$FR/common/run-in-docker.sh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "rid ${*//$'\n'/ }" >>"$FAKE_T/calls"
while [[ "$1" != -- ]]; do shift; done
shift
args=()
for a in "$@"; do
  a="${a/#\/packaging/$FAKE_ROOT}"
  a="${a/#\/build/$FAKE_B}"
  args+=("$a")
done
[[ "${args[*]}" == *run-batch.sh* ]] || exec "${args[@]}"
nn="" names="" phase=""
for a in "${args[@]}"; do
  case "$a" in
    --pg_major=*) nn="${a#*=}" ;;
    --names=*) names="${a#*=}" ;;
    --get_sources=1) phase=src ;;
    --build_deb=1) phase=deb ;;
    --install_deps=1) phase="${phase:-deps}" ;;
  esac
done
echo "batch $nn $phase $names" >>"$FAKE_T/calls"
if grep -qx "CRASH $nn $phase" "$FAKE_T/failspec"; then exit 1; fi
# "EMPTY NN PHASE": exits 0 without recording any result
if grep -qx "EMPTY $nn $phase" "$FAKE_T/failspec"; then exit 0; fi
# "EXIT<rc> NN PHASE": docker itself fails with rc and records nothing
rc="$(sed -n "s/^EXIT\([0-9]*\) $nn $phase\$/\1/p" "$FAKE_T/failspec")"
if [[ -n "$rc" ]]; then exit "$rc"; fi
res="$FAKE_B/extensions/results-$nn-$phase.tsv"
mkdir -p "$FAKE_B/extensions"
: >"$res"
partial=0
if grep -qx "PARTIAL $nn $phase" "$FAKE_T/failspec"; then partial=1; fi
for n in ${names//,/ }; do
  if grep -qx "$n $nn $phase" "$FAKE_T/failspec"; then
    printf '%s\t1\tfake %s failure of %s v%s\n' "$n" "$phase" "$n" "$nn" >>"$res"
    continue
  fi
  printf '%s\t0\t-\n' "$n" >>"$res"
  p="neon-postgresql-$nn-${n//_/-}"
  case "$phase" in
    src) printf 'PRODUCT=%s\nVERSION=1.0\nRELEASE=1\n' "$p" >"$FAKE_B/extensions/$n-$nn.properties" ;;
    deb)
      # "ARCHALL name": an arch: all package, so no dbgsym
      if grep -qx "ARCHALL $n" "$FAKE_T/failspec"; then
        echo "$p" >"$FAKE_B/deb/${p}_1.0-1.trixie_all.deb"
      else
        echo "$p" >"$FAKE_B/deb/${p}_1.0-1.trixie_amd64.deb"
        echo "$p" >"$FAKE_B/deb/${p}-dbgsym_1.0-1.trixie_amd64.deb"
      fi ;;
  esac
  # "PARTIAL NN PHASE": the container dies after the first name
  if ((partial)); then exit 1; fi
done
FAKE
  chmod +x "$FR/common/run-in-docker.sh"
}

# properties and a -dev deb (in deb/ and repo/) per major
fake_dev_debs() {
  local nn f
  for nn in 14 15 16 17; do
    printf 'VERSION=%s.1+neon1\n' "$nn" >"$B/neon-postgresql-$nn.properties"
    f="neon-postgresql-$nn-dev_$nn.1+neon1-1.trixie_amd64.deb"
    echo "dev $nn" >"$B/deb/$f"
    cp "$B/deb/$f" "$B/repo/$f"
  done
}

# plan.tsv / entry-hashes.tsv as ext_plan and ext_entry_hashes print them
write_plan() {
  local t=$'\t' n nn
  {
    echo "hypopg${t}hypopg${t}14 15 16 17${t}-${t}0${t}hypopg${t}-${t}-"
    echo "online_advisor${t}online-advisor${t}17${t}-${t}0${t}online_advisor${t}-${t}-"
    echo "pg_cron${t}pg-cron${t}14 15 16 17${t}-${t}1${t}pg_cron${t}pg_cron${t}-"
    echo "pgvector${t}pgvector${t}14 15 16 17${t}-${t}1${t}vector${t}-${t}-"
  } >"$T/plan.tsv"
  : >"$T/hashes.tsv"
  for n in hypopg pg_cron pgvector; do
    for nn in 14 15 16 17; do echo "$n${t}$nn${t}h-$n-$nn" >>"$T/hashes.tsv"; done
  done
  echo "online_advisor${t}17${t}h-online_advisor-17" >>"$T/hashes.tsv"
}

# run_ext [REAL_QUERY=1] ARG... -> main --stages=extensions with the fakes
run_ext() {
  local real=0
  if [[ "${1:-}" == REAL_QUERY=1 ]]; then real=1; shift; fi
  run bash -c '
    source "$1/build-all.sh"; real="$2"; shift 2
    ROOT="$FAKE_ROOT"
    builder_image_tag() { echo builder:x; }
    docker() {
      echo "docker $*" >>"$FAKE_T/calls"
      case "$1" in
        image) [[ "$3" == builder:x ]] || grep -qxF "$3" "$FAKE_T/images" 2>/dev/null ;;
        commit) echo "$3" >>"$FAKE_T/images" ;;
      esac
    }
    refresh_repo_index() { echo refresh-index >>"$FAKE_T/calls"; }
    write_manifest() { :; }
    if ((!real)); then
      ext_plan_query() {
        cp "$FAKE_T/plan.tsv" "$BUILDDIR/extensions/plan.tsv"
        cp "$FAKE_T/hashes.tsv" "$BUILDDIR/extensions/entry-hashes.tsv"
      }
    fi
    main "$@"' _ "$ROOT" "$real" --builddir="$B" --branch="$SHA" --stages=extensions "$@"
}

# ba ARG... -> build-all.sh with a 40-hex branch (no ref resolution)
ba() { "$BA" --branch="$SHA" "$@"; }

batches() { grep '^batch ' "$T/calls" || true; }
deb_of() { echo "$B/deb/neon-postgresql-$2-${1//_/-}_1.0-1.trixie_amd64.deb"; }

@test "--extensions=bogus fails naming the valid names" {
  run "$BA" --builddir="$T" --dry_run --extensions=pgvector,bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown extension 'bogus'"* ]]
  [[ "$output" == *"valid names: h3-pg hll hypopg ip4r online_advisor pg_cron "*" prefix rdkit rum wal2json"* ]]
}

@test "--extensions rejects a malformed value" {
  run "$BA" --builddir="$T" --dry_run '--extensions=pgvector;true'
  [ "$status" -eq 2 ]
  [[ "$output" == *"--extensions must be all, none or a comma list"* ]]
}

@test "changing --extensions changes only the extensions stage hash" {
  a="$(ba --builddir="$B" --hash_of=extensions)"
  b="$(ba --builddir="$B" --hash_of=extensions --extensions=pgvector)"
  c="$(ba --builddir="$B" --hash_of=extensions --extensions=none)"
  [ "$a" != "$b" ]
  [ "$b" != "$c" ]
  [ "$a" != "$c" ]
  [ "$(ba --builddir="$B" --hash_of=postgres)" = "$(ba --builddir="$B" --hash_of=postgres --extensions=none)" ]
}

@test "the extensions stage uses the selected majors even with neon selected" {
  a="$(ba --builddir="$B" --stages=extensions --pg_majors=17 --hash_of=extensions)"
  b="$(ba --builddir="$B" --stages=neon,extensions --pg_majors=17 --hash_of=extensions)"
  c="$(ba --builddir="$B" --stages=extensions --pg_majors=16,17 --hash_of=extensions)"
  [ "$a" = "$b" ]
  [ "$a" != "$c" ]
}

@test "the extensions stage hash covers the consumed -dev deb" {
  a="$(ba --builddir="$B" --pg_majors=16 --hash_of=extensions)"
  echo rebuilt >"$B/repo/neon-postgresql-16-dev_16.1+neon1-1.trixie_amd64.deb"
  b="$(ba --builddir="$B" --pg_majors=16 --hash_of=extensions)"
  [ "$a" != "$b" ]
}

@test "the images stage hash covers built-NN.list and the debs it names" {
  h() { ba --builddir="$B" --stages=images --pg_majors=17 --hash_of=images; }
  a="$(h)"
  echo neon-postgresql-17-pgvector >"$B/extensions/built-17.list"
  b="$(h)"
  echo one >"$B/repo/neon-postgresql-17-pgvector_1.0-1.trixie_amd64.deb"
  c="$(h)"
  echo two >"$B/repo/neon-postgresql-17-pgvector_1.0-1.trixie_amd64.deb"
  d="$(h)"
  [ "$(printf '%s\n' "$a" "$b" "$c" "$d" | sort -u | wc -l)" -eq 4 ]
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; EFFECTIVE_MAJORS="16 17"; ext_image_debs' _ "$ROOT" "$B"
  [ "$output" = "$(printf '%s\n' "$B/extensions/built-17.list" "$B/repo/neon-postgresql-17-pgvector_1.0-1.trixie_amd64.deb")" ]
}

@test "ext_image_packages: built-NN.list as one space separated line, empty without a list" {
  printf '%s\n' neon-postgresql-17-pg-cron '' neon-postgresql-17-pgvector >"$B/extensions/built-17.list"
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; ext_image_packages 17' _ "$ROOT" "$B"
  [ "$status" -eq 0 ]
  [ "$output" = "neon-postgresql-17-pg-cron neon-postgresql-17-pgvector" ]
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; ext_image_packages 16' _ "$ROOT" "$B"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "ext_images_precheck dies when a listed package has no deb in repo/" {
  printf '%s\n' neon-postgresql-17-pgvector neon-postgresql-17-hypopg >"$B/extensions/built-17.list"
  echo one >"$B/repo/neon-postgresql-17-pgvector_1.0-1.trixie_amd64.deb"
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; EFFECTIVE_MAJORS="17"; EXTENSIONS=all; ext_images_precheck' _ "$ROOT" "$B"
  [ "$status" -ne 0 ]
  [[ "$output" == *"images: neon-postgresql-17-hypopg not in $B/repo; run the extensions stage"* ]]
  echo two >"$B/repo/neon-postgresql-17-hypopg_1.0-1.trixie_amd64.deb"
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; EFFECTIVE_MAJORS="17"; EXTENSIONS=all; ext_images_precheck' _ "$ROOT" "$B"
  [ "$status" -eq 0 ]
}

@test "ext_images_precheck warns about majors without extensions, unless none is selected" {
  printf '%s\n' neon-postgresql-17-pgvector >"$B/extensions/built-17.list"
  echo one >"$B/repo/neon-postgresql-17-pgvector_1.0-1.trixie_amd64.deb"
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; EFFECTIVE_MAJORS="16 17"; EXTENSIONS=all; ext_images_precheck' _ "$ROOT" "$B"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING: images for v16 are built without extensions (no built-16.list)"* ]]
  [[ "$output" != *"v17 are built without"* ]]
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; EFFECTIVE_MAJORS="16 17"; EXTENSIONS=none; ext_images_precheck' _ "$ROOT" "$B"
  [ "$status" -eq 0 ]
  [[ "$output" != *WARNING* ]]
}

@test "stage_files extensions lists the manifest, the extensions tree and the shared scripts" {
  run bash -c 'source "$1/build-all.sh"; stage_files extensions' _ "$ROOT"
  [ "$output" = "extensions common/extensions.yaml common/common-functions.sh common/run-in-docker.sh docker/builder/Dockerfile build-all.sh" ]
}

@test "a non-must-have failing deb on one major is a known gap; the stage succeeds" {
  echo "hypopg 16 deb" >"$T/failspec"
  run_ext --pg_majors=16,17
  [ "$status" -eq 0 ]
  [ "$(cat "$B/extensions/known_gaps.tsv")" = "$(printf 'hypopg\t16\tdeb\tfake deb failure of hypopg v16')" ]
  [ "$(cat "$B/extensions/built-16.list")" = "$(printf '%s\n' neon-postgresql-16-pg-cron neon-postgresql-16-pgvector)" ]
  grep -qx neon-postgresql-17-hypopg "$B/extensions/built-17.list"
  [ "$(wc -l <"$B/extensions/built-17.list")" -eq 4 ]
  [ -f "$(deb_of hypopg 17)" ]
  [ ! -e "$(deb_of hypopg 16)" ]
  [ -f "$B/.stamps/ext/hypopg-17" ]
  [ ! -e "$B/.stamps/ext/hypopg-16" ]
  # outputs: every built deb (dbgsym too) and the lists
  grep -qx "$(deb_of pgvector 16)" "$B/.stamps/extensions"
  grep -qx "$B/deb/neon-postgresql-16-pgvector-dbgsym_1.0-1.trixie_amd64.deb" "$B/.stamps/extensions"
  grep -qx "$B/extensions/known_gaps.tsv" "$B/.stamps/extensions"
  grep -qx "$B/extensions/level1.list" "$B/.stamps/extensions"
}

@test "level1.list names each control with preload and the majors where it was built" {
  echo "hypopg 16 deb" >"$T/failspec"
  run_ext --pg_majors=16,17
  [ "$status" -eq 0 ]
  [ "$(cat "$B/extensions/level1.list")" = "$(printf '%s\n' 'hypopg majors=17' 'online_advisor majors=17' \
    'pg_cron preload=pg_cron majors=16,17' 'vector majors=16,17')" ]
}

# a two-control entry (h3 style) built on 14 and 17
add_multi_control() {
  local t=$'\t' nn
  printf 'h3%sh3%s14 17%s-%s0%sh3,h3_postgis%s-%s-\n' "$t" "$t" "$t" "$t" "$t" "$t" "$t" >>"$T/plan.tsv"
  for nn in 14 17; do printf 'h3\t%s\th-h3-%s\n' "$nn" "$nn" >>"$T/hashes.tsv"; done
}

@test "level1.list gets one line per control of a multi-control entry" {
  add_multi_control
  run_ext --pg_majors=14,17
  [ "$status" -eq 0 ]
  grep -qx 'h3 majors=14,17' "$B/extensions/level1.list"
  grep -qx 'h3_postgis majors=14,17' "$B/extensions/level1.list"
  [ "$(grep -n '^h3' "$B/extensions/level1.list" | cut -d: -f2 | tr '\n' ' ')" = "h3 majors=14,17 h3_postgis majors=14,17 " ]
  ! grep -q '^h3,' "$B/extensions/level1.list"
}

@test "level1.list leaves a control out of the majors its entry does not ship it on (plan column 9)" {
  local t=$'\t' nn
  printf 'h3%sh3%s14 17%s-%s0%sh3,h3_postgis%s-%s-%sh3_postgis:14\n' "$t" "$t" "$t" "$t" "$t" "$t" "$t" "$t" >>"$T/plan.tsv"
  for nn in 14 17; do printf 'h3\t%s\th-h3-%s\n' "$nn" "$nn" >>"$T/hashes.tsv"; done
  run_ext --pg_majors=14,17
  [ "$status" -eq 0 ]
  grep -qx 'h3 majors=14,17' "$B/extensions/level1.list"
  grep -qx 'h3_postgis majors=14' "$B/extensions/level1.list"
}

@test "a gap on one major drops every control of the entry from that major" {
  add_multi_control
  echo "h3 14 deb" >"$T/failspec"
  run_ext --pg_majors=14,17
  [ "$status" -eq 0 ]
  grep -qx 'h3 majors=17' "$B/extensions/level1.list"
  grep -qx 'h3_postgis majors=17' "$B/extensions/level1.list"
}

@test "control - and skip_create entries are left out of level1.list" {
  printf 'nocontrol\tnocontrol\t17\t-\t0\t-\t-\tno sql\nskipped\tskipped\t17\t-\t0\tskipped\t-\tneeds preload\n' >>"$T/plan.tsv"
  printf 'nocontrol\t17\th1\nskipped\t17\th2\n' >>"$T/hashes.tsv"
  run_ext --pg_majors=17
  [ "$status" -eq 0 ]
  grep -qx neon-postgresql-17-nocontrol "$B/extensions/built-17.list"
  run grep -E '^(-|skipped) ' "$B/extensions/level1.list"
  [ "$status" -eq 1 ]
}

@test "a failing must-have fails the stage naming the extension and major" {
  echo "pg_cron 15 src" >"$T/failspec"
  run_ext --pg_majors=15,17
  [ "$status" -ne 0 ]
  [[ "$output" == *"must-have extension(s) failed: pg_cron v15 (fake src failure of pg_cron v15)"* ]]
  grep -q 'must-have extension(s) failed: pg_cron v15' "$B/logs/extensions.log"
  [ ! -e "$B/.stamps/extensions" ]
  # the other majors were still built
  [ -f "$(deb_of pg_cron 17)" ]
}

# postgis (must-have, seven controls) with h3-pg and pgrouting depending on it
add_postgis_stack() {
  local t=$'\t' n nn
  {
    echo "postgis${t}postgis${t}14 15 16 17${t}-${t}1${t}postgis,postgis_raster,postgis_topology,postgis_sfcgal,postgis_tiger_geocoder,address_standardizer,address_standardizer_data_us${t}-${t}-"
    echo "h3-pg${t}h3-pg${t}14 15 16 17${t}postgis${t}0${t}h3,h3_postgis${t}-${t}-"
    echo "pgrouting${t}pgrouting${t}14 15 16 17${t}postgis${t}0${t}pgrouting${t}-${t}-"
  } >>"$T/plan.tsv"
  for n in postgis h3-pg pgrouting; do
    for nn in 14 15 16 17; do echo "$n${t}$nn${t}h-$n-$nn" >>"$T/hashes.tsv"; done
  done
}

@test "postgis failing on 14 only: 15-17 still build, the stage dies naming postgis v14, dependents are depends gaps" {
  add_postgis_stack
  echo "postgis 14 deb" >"$T/failspec"
  run_ext --pg_majors=14,15,16,17
  [ "$status" -ne 0 ]
  [[ "$output" == *"must-have extension(s) failed: postgis v14 (fake deb failure of postgis v14)"* ]]
  [ ! -e "$B/.stamps/extensions" ]
  # the other majors were tried and built
  for nn in 15 16 17; do
    grep -q "^batch $nn deb .*postgis" "$T/calls"
    for n in postgis h3-pg pgrouting; do
      [ -f "$(deb_of "$n" "$nn")" ]
      [ -f "$B/.stamps/ext/$n-$nn" ]
    done
  done
  # on 14 nothing of the stack is left behind; the dependents are depends gaps
  for n in postgis h3-pg pgrouting; do
    [ ! -e "$(deb_of "$n" 14)" ]
    [ ! -e "$B/.stamps/ext/$n-14" ]
  done
  grep -qx "$(printf 'h3-pg\t14\tdepends\tdepends on postgis, which failed on v14')" "$B/extensions/known_gaps.tsv"
  grep -qx "$(printf 'pgrouting\t14\tdepends\tdepends on postgis, which failed on v14')" "$B/extensions/known_gaps.tsv"
  # postgis itself is a must-have: never a known gap
  run grep -c '^postgis' "$B/extensions/known_gaps.tsv"
  [ "$output" = 0 ]
  run grep -E '^(h3-pg|pgrouting)[[:space:]]+1[5-7]' "$B/extensions/known_gaps.tsv"
  [ "$status" -eq 1 ]
}

@test "a re-run after a must-have failure rebuilds only the failed pair" {
  echo "pg_cron 15 deb" >"$T/failspec"
  run_ext --pg_majors=15,17
  [ "$status" -ne 0 ]
  : >"$T/failspec"; : >"$T/calls"
  run_ext --pg_majors=15,17
  [ "$status" -eq 0 ]
  [ "$(batches)" = "$(printf '%s\n' 'batch 15 src pg_cron' 'batch 15 deps pg_cron' 'batch 15 deb pg_cron')" ]
  for n in hypopg pg_cron pgvector; do
    [ -f "$(deb_of "$n" 15)" ]
    [ -f "$(deb_of "$n" 17)" ]
  done
  [ "$(wc -l <"$B/extensions/built-15.list")" -eq 3 ]
}

@test "a changed entry rebuilds only that pair; skipped pairs keep (and re-record) their debs" {
  run_ext --pg_majors=16,17
  [ "$status" -eq 0 ]
  : >"$T/calls"
  sed -i 's/h-hypopg-17$/h-hypopg-17-changed/' "$T/hashes.tsv"
  echo '# manifest edited' >>"$FR/common/extensions.yaml"
  run_ext --pg_majors=16,17
  [ "$status" -eq 0 ]
  [ "$(batches)" = "$(printf '%s\n' 'batch 17 src hypopg' 'batch 17 deps hypopg' 'batch 17 deb hypopg')" ]
  for n in hypopg pg_cron pgvector; do
    for nn in 16 17; do
      [ -f "$(deb_of "$n" "$nn")" ]
      grep -qx "$(deb_of "$n" "$nn")" "$B/.stamps/extensions"
      grep -qx "$B/deb/neon-postgresql-$nn-${n//_/-}-dbgsym_1.0-1.trixie_amd64.deb" "$B/.stamps/extensions"
    done
  done
  [ -f "$(deb_of online_advisor 17)" ]
  [ "$(wc -l <"$B/extensions/built-16.list")" -eq 3 ]
  [ "$(wc -l <"$B/extensions/built-17.list")" -eq 4 ]
}

@test "--force rebuilds every pair" {
  run_ext --pg_majors=17
  [ "$status" -eq 0 ]
  : >"$T/calls"
  run_ext --pg_majors=17 --force
  [ "$status" -eq 0 ]
  [ "$(batches | head -n1)" = "batch 17 src hypopg,online_advisor,pg_cron,pgvector" ]
}

@test "online_advisor (v17 only) is neither built nor a known gap on 14" {
  run_ext --pg_majors=14,17
  [ "$status" -eq 0 ]
  run grep online "$B/extensions/built-14.list" "$B/extensions/known_gaps.tsv"
  [ "$status" -eq 1 ]
  run bash -c "grep '^batch 14 ' '$T/calls' | grep online"
  [ "$status" -eq 1 ]
  grep -qx neon-postgresql-17-online-advisor "$B/extensions/built-17.list"
}

@test "--extensions=none writes empty built lists and never runs a container" {
  run_ext --pg_majors=16,17 --extensions=none
  [ "$status" -eq 0 ]
  for nn in 16 17; do
    [ -f "$B/extensions/built-$nn.list" ]
    [ ! -s "$B/extensions/built-$nn.list" ]
  done
  [ ! -e "$B/extensions/built-15.list" ]
  run grep -c '^rid ' "$T/calls"
  [ "$output" = 0 ]
}

@test "a deps failure is a known gap and the deps image is committed for the others only" {
  echo "hypopg 17 deps" >"$T/failspec"
  run_ext --pg_majors=17
  [ "$status" -eq 0 ]
  [ "$(cat "$B/extensions/known_gaps.tsv")" = "$(printf 'hypopg\t17\tdeps\tfake deps failure of hypopg v17')" ]
  grep -q '^batch 17 deb online_advisor,pg_cron,pgvector$' "$T/calls"
  # the deps container ran kept and named, was committed and removed
  name="$(grep -o -- '--name=[^ ]*' "$T/calls" | cut -d= -f2)"
  [[ "$name" == neon-pkg-deps-*-extensions_17-* ]]
  grep -q -- "--keep --name=$name builder:x" "$T/calls"
  grep -qE "^docker commit $name neon-deps:ext-17-[0-9a-f]{12}$" "$T/calls"
  grep -qx "docker rm -f $name" "$T/calls"
  # and the deb container is offline, from the committed tag
  tag="$(sed -n 's/^docker commit [^ ]* //p' "$T/calls")"
  grep -q -- "^rid --network=none $tag " "$T/calls"
}

@test "an existing deps image is reused" {
  run_ext --pg_majors=17
  [ "$status" -eq 0 ]
  : >"$T/calls"
  rm -rf "$B/.stamps/ext"
  run_ext --pg_majors=17 --force
  [ "$status" -eq 0 ]
  run grep -c '^batch 17 deps' "$T/calls"
  [ "$output" = 0 ]
  grep -q '^batch 17 deb ' "$T/calls"
}

@test "a dependent of a failed extension is a known gap and its fresh deb is removed" {
  printf 'needs_hypo\tneeds-hypo\t17\thypopg\t0\tneeds_hypo\t-\t-\n' >>"$T/plan.tsv"
  printf 'needs_hypo\t17\th3\n' >>"$T/hashes.tsv"
  echo "hypopg 17 deb" >"$T/failspec"
  run_ext --pg_majors=17
  [ "$status" -eq 0 ]
  grep -qx "$(printf 'needs_hypo\t17\tdepends\tdepends on hypopg, which failed on v17')" "$B/extensions/known_gaps.tsv"
  [ ! -e "$(deb_of needs_hypo 17)" ]
  run grep needs "$B/extensions/built-17.list" "$B/.stamps/extensions"
  [ "$status" -eq 1 ]
}

@test "the manifest query validates the manifest first and fails with the validator's lines" {
  cp "$ROOT/tests/unit/fixtures/extensions/bad-sha.yaml" "$FR/common/extensions.yaml"
  run_ext REAL_QUERY=1 --pg_majors=17 --extensions=a
  [ "$status" -ne 0 ]
  [[ "$output" == *"a: source.sha256: must be 64 lowercase hex chars"* ]]
  [ ! -e "$B/extensions/plan.tsv" ]
  run bash -c "grep '^batch ' '$T/calls'"
  [ "$status" -eq 1 ]
}

@test "the manifest query runs once, labelled, and writes plan.tsv and entry-hashes.tsv" {
  cp "$ROOT/tests/unit/fixtures/extensions/ok.yaml" "$FR/common/extensions.yaml"
  run_ext REAL_QUERY=1 --pg_majors=16,17
  [ "$status" -eq 0 ]
  [ "$(cut -f1-3 "$B/extensions/plan.tsv")" = "$(printf 'a\ta\t14 15 16 17')" ]
  [ "$(cut -f1,2 "$B/extensions/entry-hashes.tsv" | tr '\t' ' ' | tr '\n' ,)" = "a 14,a 15,a 16,a 17," ]
  [ "$(grep -c 'ext_plan' "$T/calls")" -eq 1 ]
  grep -q '^rid builder:x .*ext_validate.*ext_plan' "$T/calls"
  [ "$(cat "$B/extensions/built-17.list")" = neon-postgresql-17-a ]
}

@test "the sub-hash covers the entry, the override files of that extension only and the -dev deb" {
  run bash -c '
    source "$1/build-all.sh"; ROOT="$2/root"; BUILDDIR="$2/b"; REF_SHA=x REPO=r
    printf "a\t17\th1\nb\t17\th2\n" >"$BUILDDIR/extensions/entry-hashes.tsv"
    ext_sub_hash a 17 img; ext_sub_hash b 17 img
    mkdir -p "$ROOT/extensions/overrides/a/patches"; echo p1 >"$ROOT/extensions/overrides/a/patches/x.patch"
    ext_sub_hash a 17 img; ext_sub_hash b 17 img
    echo p2 >"$ROOT/extensions/overrides/a/patches/x.patch"; ext_sub_hash a 17 img
    mv "$ROOT/extensions/overrides/a/patches/x.patch" "$ROOT/extensions/overrides/a/patches/y.patch"; ext_sub_hash a 17 img
    printf "a\t17\th1-new\n" >"$BUILDDIR/extensions/entry-hashes.tsv"; ext_sub_hash a 17 img
    echo new >"$BUILDDIR/repo/neon-postgresql-17-dev_17.1+neon1-1.trixie_amd64.deb"; ext_sub_hash a 17 img
    ext_sub_hash a 17 img2' _ "$ROOT" "$T"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 9 ]
  [ "${lines[1]}" = "${lines[3]}" ]
  [ "$(printf '%s\n' "${lines[0]}" "${lines[2]}" "${lines[4]}" "${lines[5]}" "${lines[6]}" "${lines[7]}" "${lines[8]}" | sort -u | wc -l)" -eq 7 ]
}

@test "the sub-hash changes when a file under extensions/templates/cmake changes" {
  run bash -c '
    source "$1/build-all.sh"; ROOT="$2/root"; BUILDDIR="$2/b"; REF_SHA=x REPO=r
    printf "a\t17\th1\n" >"$BUILDDIR/extensions/entry-hashes.tsv"
    mkdir -p "$ROOT/extensions/templates/cmake/debian"
    echo one >"$ROOT/extensions/templates/cmake/debian/rules"
    ext_sub_hash a 17 img
    echo two >"$ROOT/extensions/templates/cmake/debian/rules"
    ext_sub_hash a 17 img
    mkdir -p "$ROOT/extensions/templates/autotools/debian"; echo three >"$ROOT/extensions/templates/autotools/debian/rules"
    ext_sub_hash a 17 img' _ "$ROOT" "$T"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "$(printf '%s\n' "${lines[@]}" | sort -u | wc -l)" -eq 3 ]
}

@test "the deps tag hashes the rendered controls of the batch, the builder and the -dev deb" {
  run bash -c '
    source "$1/build-all.sh"; BUILDDIR="$2/b"
    for n in a b; do
      printf "PRODUCT=neon-postgresql-17-%s\nVERSION=1.0\n" "$n" >"$BUILDDIR/extensions/$n-17.properties"
      mkdir -p "$BUILDDIR/src/neon-postgresql-17-$n-1.0/debian"
      echo "Build-Depends: x" >"$BUILDDIR/src/neon-postgresql-17-$n-1.0/debian/control"
    done
    ext_deps_tag 17 img a b; ext_deps_tag 17 img b a; ext_deps_tag 17 img a
    echo "Build-Depends: y" >"$BUILDDIR/src/neon-postgresql-17-b-1.0/debian/control"; ext_deps_tag 17 img a b
    ext_deps_tag 17 img2 a b
    echo new >"$BUILDDIR/repo/neon-postgresql-17-dev_17.1+neon1-1.trixie_amd64.deb"; ext_deps_tag 17 img2 a b' _ "$ROOT" "$T"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" =~ ^neon-deps:ext-17-[0-9a-f]{12}$ ]]
  [ "${lines[0]}" = "${lines[1]}" ]
  [ "$(printf '%s\n' "${lines[0]}" "${lines[2]}" "${lines[3]}" "${lines[4]}" "${lines[5]}" | sort -u | wc -l)" -eq 5 ]
}

@test "ext_cmd builds the in-container command for either tool" {
  run bash -c 'source "$1/build-all.sh"; REPO=r BRANCH=b REF_SHA=s
    ext_cmd run-batch.sh 17 --names=a,b --build_deb=1; printf "%s\n" "${BUILD_CMD[@]}"' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"/packaging/extensions/run-batch.sh"$'\n'"--builddir=/build"$'\n'"--repo=r"$'\n'"--branch=b"$'\n'"--ref_sha=s"$'\n'"--pg_major=17"$'\n'"--names=a,b"$'\n'"--build_deb=1"* ]]
  [[ "$output" == *"DEB_RELEASE_EXT="* ]]
  [[ "$output" != *EXT_MANIFEST=* ]]
  run bash -c 'source "$1/build-all.sh"; REPO=r BRANCH=b REF_SHA=s EXT_MANIFEST_OVERRIDE=/build/m.yaml
    ext_cmd extension_builder.sh 16 --name=a; printf "%s\n" "${BUILD_CMD[@]}"' _ "$ROOT"
  [[ "$output" == *"EXT_MANIFEST=/build/m.yaml"* ]]
  [[ "$output" == *"/packaging/extensions/extension_builder.sh"* ]]
}

# --- run-batch.sh -------------------------------------------------------

# fake_builder: run-batch.sh next to a fake extension_builder.sh that fails
# for the names in $T/bad and logs its arguments
fake_builder() {
  mkdir -p "$T/rb/extensions"
  cp "$ROOT/extensions/run-batch.sh" "$T/rb/extensions/"
  cat >"$T/rb/extensions/extension_builder.sh" <<'FAKE'
#!/usr/bin/env bash
echo "builder $*" >>"$FAKE_T/builder.calls"
name=""; for a in "$@"; do case "$a" in --name=*) name="${a#*=}" ;; esac; done
echo "working on $name"
if grep -qx "$name" "$FAKE_T/bad" 2>/dev/null; then
  printf '[t] ERROR: %s\tbroke\n' "$name" >&2
  echo "trailing noise"
  exit 3
fi
FAKE
  chmod +x "$T/rb/extensions/extension_builder.sh"
}

@test "run-batch.sh runs every name, records each result and exits 0" {
  fake_builder
  echo b >"$T/bad"
  mkdir -p "$B/extensions"
  echo stale >"$B/extensions/results-17-deb.tsv"
  run "$T/rb/extensions/run-batch.sh" --builddir="$B" --pg_major=17 --names=a,b,c --ref_sha=s --build_deb=1
  [ "$status" -eq 0 ]
  [ "$(cat "$B/extensions/results-17-deb.tsv")" = "$(printf 'a\t0\t-\nb\t3\tb broke\nc\t0\t-')" ]
  [ "$(wc -l <"$T/builder.calls")" -eq 3 ]
  grep -qx -- "builder --builddir=$B --name=c --pg_major=17 --ref_sha=s --build_deb=1" "$T/builder.calls"
  grep -q 'working on b' "$B/logs/ext/b-17-deb.log"
  [[ "$output" == *"working on c"* ]]
}

@test "run-batch.sh names the phase from the flags" {
  fake_builder
  run "$T/rb/extensions/run-batch.sh" --builddir="$B" --pg_major=16 --names=a --get_sources=1 --build_src_deb=1
  [ "$status" -eq 0 ]
  [ -f "$B/extensions/results-16-src.tsv" ]
  run "$T/rb/extensions/run-batch.sh" --builddir="$B" --pg_major=16 --names=a --install_deps=1
  [ -f "$B/extensions/results-16-deps.tsv" ]
}

@test "run-batch.sh rejects bad arguments with status 2" {
  fake_builder
  for args in "--pg_major=17 --names=a --build_deb=1" "--builddir=$B --names=a --build_deb=1" \
    "--builddir=$B --pg_major=17 --names=A;b --build_deb=1" "--builddir=$B --pg_major=17 --names=a" \
    "--builddir=$B --pg_major=17 --names=a --build_deb=1 --bogus"; do
    # shellcheck disable=SC2086
    run "$T/rb/extensions/run-batch.sh" $args
    [ "$status" -eq 2 ]
  done
  [ ! -e "$T/builder.calls" ]
}

# --- fix round 1 ----------------------------------------------------------

@test "a known gap keeps the stage stale; re-runs retry only the gap pair until it builds" {
  echo "hypopg 16 deb" >"$T/failspec"
  run_ext --pg_majors=16,17
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 known gap(s); the extensions stage will retry them on the next run"* ]]
  grep -qx "$B/extensions/.gaps-pending" "$B/.stamps/extensions"
  [ ! -e "$B/extensions/.gaps-pending" ]
  run_ext --pg_majors=16,17 --dry_run
  [[ "$output" == *"would run: extensions (stale)"* ]]
  images_hash() { ba --builddir="$B" --stages=images --pg_majors=16,17 --hash_of=images; }
  h1="$(images_hash)"
  # the gap still fails: only that pair is retried, downstream hashes do not move
  : >"$T/calls"
  run_ext --pg_majors=16,17
  [ "$status" -eq 0 ]
  [ "$(batches)" = "$(printf '%s\n' 'batch 16 src hypopg' 'batch 16 deps hypopg' 'batch 16 deb hypopg')" ]
  [ "$(images_hash)" = "$h1" ]
  grep -qx "$B/extensions/.gaps-pending" "$B/.stamps/extensions"
  # the gap is fixed: only that pair builds, and the stage is current afterwards
  : >"$T/failspec"
  : >"$T/calls"
  run_ext --pg_majors=16,17
  [ "$status" -eq 0 ]
  [ "$(batches)" = "$(printf '%s\n' 'batch 16 src hypopg' 'batch 16 deb hypopg')" ]
  [ ! -s "$B/extensions/known_gaps.tsv" ]
  run grep -c gaps-pending "$B/.stamps/extensions"
  [ "$output" = 0 ]
  grep -qx neon-postgresql-16-hypopg "$B/extensions/built-16.list"
  run_ext --pg_majors=16,17 --dry_run
  [[ "$output" == *"would run: extensions (current-skip)"* ]]
}

@test "the gaps-pending marker is never pruned or treated as a file" {
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; safe_to_prune "$2/extensions/.gaps-pending"' _ "$ROOT" "$B"
  [ "$status" -eq 1 ]
  run bash -c 'source "$1/build-all.sh"; stage_mark_done "$2/.stamps" extensions h "$2/extensions/.gaps-pending"
    stage_is_current "$2/.stamps" extensions h' _ "$ROOT" "$B"
  [ "$status" -eq 1 ]
}

@test "the images stage hash covers extensions/lib/stage.sh" {
  mkdir -p "$T/copy/docker"
  cp -a "$ROOT/build-all.sh" "$ROOT/common" "$ROOT/postgres" "$ROOT/neon" "$ROOT/extensions" "$ROOT/tests" "$T/copy/"
  cp -a "$ROOT/docker/builder" "$ROOT/docker/storage" "$ROOT/docker/compute" "$ROOT/docker/tools" "$T/copy/docker/"
  a="$("$T/copy/build-all.sh" --builddir="$B" --branch="$SHA" --hash_of=images)"
  echo '# changed' >>"$T/copy/extensions/lib/stage.sh"
  b="$("$T/copy/build-all.sh" --builddir="$B" --branch="$SHA" --hash_of=images)"
  [ "$a" != "$b" ]
}

@test "--extensions lists are sorted and de-duplicated before hashing" {
  a="$(ba --builddir="$B" --hash_of=extensions --extensions=pgvector,online_advisor)"
  b="$(ba --builddir="$B" --hash_of=extensions --extensions=online_advisor,pgvector)"
  c="$(ba --builddir="$B" --hash_of=extensions --extensions=pgvector,online_advisor,pgvector)"
  d="$(ba --builddir="$B" --hash_of=extensions --extensions=pgvector)"
  [ "$a" = "$b" ]
  [ "$a" = "$c" ]
  [ "$a" != "$d" ]
}

@test "a container killed mid-batch fails the stage, never known gaps" {
  run_ext --pg_majors=17
  [ "$status" -eq 0 ]
  echo "PARTIAL 17 deb" >"$T/failspec"
  run_ext --pg_majors=17 --force
  [ "$status" -ne 0 ]
  [[ "$output" == *"extensions v17: the deb container was killed or crashed (rc 1)"* ]]
  [[ "$output" != *"must-have extension(s) failed"* ]]
  [ ! -s "$B/extensions/known_gaps.tsv" ]
}

@test "a deps container killed mid-batch fails the stage and never runs a deb build" {
  echo "PARTIAL 17 deps" >"$T/failspec"
  run_ext --pg_majors=17
  [ "$status" -ne 0 ]
  [[ "$output" == *"extensions v17: the deps container was killed or crashed (rc 1)"* ]]
  run grep -c '^batch 17 deb' "$T/calls"
  [ "$output" = 0 ]
  run grep -c '^docker commit' "$T/calls"
  [ "$output" = 0 ]
}

@test "a container that exits 0 with no result for any name fails the stage, never known gaps" {
  local phase
  for phase in src deb; do
    rm -rf "$B/.stamps" "$B/extensions"/*
    echo "EMPTY 17 $phase" >"$T/failspec"
    run_ext --pg_majors=17
    [ "$status" -ne 0 ]
    [[ "$output" == *"extensions v17: the $phase container recorded no result for any of hypopg online_advisor pg_cron pgvector"* ]]
    [ ! -s "$B/extensions/known_gaps.tsv" ]
    [ ! -e "$B/.stamps/extensions" ]
  done
}

@test "docker exit codes 125, 126 and 127 fail the stage at once, for every phase" {
  local rc phase
  for rc in 125 126 127; do
    for phase in src deps deb; do
      rm -rf "$B/.stamps" "$B/extensions"/* "$T/images"
      : >"$T/calls"
      echo "EXIT$rc 16 $phase" >"$T/failspec"
      run_ext --pg_majors=16,17
      [ "$status" -ne 0 ]
      [[ "$output" == *"extensions v16: the $phase container could not run (docker rc $rc)"* ]]
      [ ! -s "$B/extensions/known_gaps.tsv" ]
      # no later major is attempted, and a failed deps container is never committed
      run grep -c '^batch 17 ' "$T/calls"
      [ "$output" = 0 ]
      if [[ "$phase" != deb ]]; then
        run grep -c '^docker commit' "$T/calls"
        [ "$output" = 0 ]
      fi
    done
  done
}

@test "a crashed deps container fails the stage and nothing is committed" {
  echo "CRASH 17 deps" >"$T/failspec"
  run_ext --pg_majors=17
  [ "$status" -ne 0 ]
  [[ "$output" == *"the deps container was killed or crashed (rc 1)"* ]]
  run grep -c '^docker commit' "$T/calls"
  [ "$output" = 0 ]
  grep -q '^docker rm -f neon-pkg-deps-' "$T/calls"
}

@test "an arch: all package (no dbgsym) is collected, listed and stamped" {
  echo "ARCHALL hypopg" >"$T/failspec"
  run_ext --pg_majors=17
  [ "$status" -eq 0 ]
  [ ! -s "$B/extensions/known_gaps.tsv" ]
  grep -qx neon-postgresql-17-hypopg "$B/extensions/built-17.list"
  grep -qx "$B/deb/neon-postgresql-17-hypopg_1.0-1.trixie_all.deb" "$B/.stamps/extensions"
  [ "$(tail -n +2 "$B/.stamps/ext/hypopg-17")" = "$B/deb/neon-postgresql-17-hypopg_1.0-1.trixie_all.deb" ]
}
