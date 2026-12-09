#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  BA="$ROOT/build-all.sh"
  WM="$ROOT/common/write-manifest.sh"
  T="$(mktemp -d "${TMPDIR:-/tmp}/ba.XXXXXX")"
  source "$BATS_TEST_DIRNAME/fixtures/neon-repo.bash"
  FIX="$T-neon"
  make_neon_fixture "$FIX"
}

teardown() { rm -rf "$T" "$FIX"; }

@test "--list_stages prints the 8 stages in order, extensions 4th" {
  run "$BA" --list_stages
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' builder-image postgres neon extensions images test-l1 test-l2 test-l3)" ]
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
  for s in builder-image postgres neon extensions images test-l1 test-l2 test-l3; do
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

@test "neon stage selects all pg majors" {
  run "$BA" --builddir="$T" --dry_run --stages=neon --pg_majors=15
  [ "$status" -eq 0 ]
  [[ "$output" == *"effective pg_majors: 14 15 16 17 18 19"* ]]
  [[ "$output" == *"neon stage selected: building all pg_majors"* ]]
}

@test "neon stage widens --pg_majors=14 to 14-19 but EXT_MAJORS stays 14" {
  run "$BA" --builddir="$T" --dry_run --stages=neon --pg_majors=14
  [ "$status" -eq 0 ]
  [[ "$output" == *"effective pg_majors: 14 15 16 17 18 19"* ]]
  run bash -c 'source "$1/build-all.sh"; PG_SEL=14; SELECTED=(neon); effective_majors; echo "E=$EFFECTIVE_MAJORS X=$EXT_MAJORS"' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"E=14 15 16 17 18 19 X=14" ]]
}

@test "neon stage with all majors given logs no notice" {
  run "$BA" --builddir="$T" --dry_run --stages=postgres,neon
  [ "$status" -eq 0 ]
  [[ "$output" == *"effective pg_majors: 14 15 16 17 18 19"* ]]
  [[ "$output" != *"neon stage selected"* ]]
}

@test "no neon stage: majors are left alone" {
  run "$BA" --builddir="$T" --dry_run --stages=postgres --pg_majors=15
  [[ "$output" == *"effective pg_majors: 15"* ]]
  [[ "$output" != *"effective pg_majors: 14 15 16 17 18 19"* ]]
}

@test "effective majors are part of the stage hash" {
  a="$("$BA" --builddir="$T" --stages=neon --pg_majors=15 --hash_of=neon)"
  b="$("$BA" --builddir="$T" --stages=neon --pg_majors=14,17 --hash_of=neon)"
  [ "$a" = "$b" ]
  c="$("$BA" --builddir="$T" --stages=postgres --pg_majors=15,17 --hash_of=postgres)"
  d="$("$BA" --builddir="$T" --stages=postgres --pg_majors=14,17 --hash_of=postgres)"
  [ "$c" != "$d" ]
}

# fake_dev_debs: properties + one -dev deb per major in $T/repo
fake_dev_debs() {
  local nn
  mkdir -p "$T/repo"
  for nn in 14 15 16 17 18 19; do
    printf 'VERSION=%s.1+neon1\n' "$nn" >"$T/neon-postgresql-$nn.properties"
    echo "deb $nn" >"$T/repo/neon-postgresql-$nn-dev_$nn.1+neon1-1.trixie_amd64.deb"
  done
}

@test "neon stage hash covers the postgres -dev debs it consumes" {
  fake_dev_debs
  a="$("$BA" --builddir="$T" --stages=neon --hash_of=neon)"
  echo rebuilt >"$T/repo/neon-postgresql-16-dev_16.1+neon1-1.trixie_amd64.deb"
  b="$("$BA" --builddir="$T" --stages=neon --hash_of=neon)"
  [ "$a" != "$b" ]
}

@test "neon stage hash covers build-all.sh and the common scripts" {
  run bash -c 'source "$1/build-all.sh"; stage_files neon' _ "$ROOT"
  [[ "$output" == *neon* ]]
  [[ "$output" == *build-all.sh* ]]
  [[ "$output" == *common/common-functions.sh* ]]
  [[ "$output" == *common/run-in-docker.sh* ]]
}

@test "neon stage refuses to run without the -dev debs" {
  run bash -c 'source "$1/build-all.sh"; builder_image_tag() { echo x; }
    docker() { return 0; }; main --builddir="$2" --stages=neon' _ "$ROOT" "$T"
  [ "$status" -ne 0 ]
  grep -q 'neon-postgresql-14-dev.* not in .*/repo; run the postgres stage' "$T/logs/neon.log"
}

@test "deps container prefix is unique per build dir and stable" {
  run bash -c 'source "$1/build-all.sh"; BUILDDIR=/a; deps_container_prefix; echo; deps_container_prefix; echo; BUILDDIR=/b; deps_container_prefix' _ "$ROOT"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "${lines[1]}" ]
  [ "${lines[0]}" != "${lines[2]}" ]
  [[ "${lines[0]}" =~ ^neon-pkg-deps-[0-9a-f]{10}-$ ]]
}

@test "deps image step names its container uniquely and removes only it" {
  run bash -c '
    source "$1/build-all.sh"; BUILDDIR="$2"; CALLS="$2/calls"
    docker() { echo "docker $*" >>"$CALLS"; [[ "$1" != image ]]; }
    fake_cmd() { BUILD_CMD=(true "$@"); }
    ROOT="$2/fakeroot"; mkdir -p "$ROOT/common"
    printf "#!/bin/sh\necho rid \"\$@\" >>%s/calls\n" "$2" >"$ROOT/common/run-in-docker.sh"
    chmod +x "$ROOT/common/run-in-docker.sh"
    ensure_deps_image "postgres 17" img tag:1 fake_cmd 17
    echo "prefix=$(deps_container_prefix)"' _ "$ROOT" "$T"
  [ "$status" -eq 0 ]
  prefix="$(sed -n 's/^prefix=//p' <<<"$output")"
  name="$(grep -o -- '--name=[^ ]*' "$T/calls" | cut -d= -f2)"
  [[ "$name" == "${prefix}postgres_17-"[0-9]* ]]
  grep -q "^docker commit $name tag:1$" "$T/calls"
  # every rm targets our own container only
  run bash -c "grep -E '^docker rm' '$T/calls' | grep -v -- ' $name\$'"
  [ "$status" -ne 0 ]
  grep -qE "^docker rm -f $name\$" "$T/calls"
}

@test "proxy example names only a default-build auth backend" {
  # postgres and local exist only with the cargo "testing" feature
  run grep -E -- '--auth-backend=' "$ROOT/neon/etc/proxy.env.example"
  [ "$status" -eq 0 ]
  [[ "$output" =~ --auth-backend=(control-plane|cplane-v1|console-redirect|link)[[:space:]\"] ]]
  run grep -E -- '--auth-backend=(postgres|local)\b' "$ROOT/neon/etc/proxy.env.example"
  [ "$status" -ne 0 ]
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

@test "write-manifest lists .tar.zst images with the tag from NAME.tag" {
  mkdir -p "$T/images"
  touch "$T/images/neon_0.1.tar.zst"
  printf 'p/neon:0.1\n' >"$T/images/neon_0.1.tag"
  run "$WM" "$T"
  [ "$status" -eq 0 ]
  m="$T/build-manifest.json"
  [ "$(jq -r '.images[0].name' "$m")" = neon_0.1 ]
  [ "$(jq -r '.images[0].tag' "$m")" = p/neon:0.1 ]
  [ "$(jq -r '.images[0].file' "$m")" = images/neon_0.1.tar.zst ]
}

@test "images stage hash covers the Dockerfiles, build-all.sh and common/*.sh" {
  run bash -c 'source "$1/build-all.sh"; stage_files images' _ "$ROOT"
  [ "$status" -eq 0 ]
  for p in docker/storage docker/compute build-all.sh common; do
    [[ " $output " == *" $p "* ]]
  done
}

@test "images stage hash changes when a consumed deb changes" {
  local nn
  mkdir -p "$T/repo"
  printf 'VERSION=0.1\n' >"$T/neon.properties"
  for nn in 14 15 16 17 18 19; do
    printf 'VERSION=%s.1+neon1\n' "$nn" >"$T/neon-postgresql-$nn.properties"
    for p in neon-postgresql-$nn neon-postgresql-$nn-neon neon-postgresql-$nn-walredo; do
      v="${nn}.1+neon1"; [[ $p == *-neon || $p == *-walredo ]] && v=0.1
      echo a >"$T/repo/${p}_${v}-1.trixie_amd64.deb"
    done
  done
  echo a >"$T/repo/neon-storage_0.1-1.trixie_amd64.deb"
  echo a >"$T/repo/neon-compute-tools_0.1-1.trixie_amd64.deb"
  h1="$("$BA" --builddir="$T" --hash_of=images)"
  echo changed >"$T/repo/neon-storage_0.1-1.trixie_amd64.deb"
  h2="$("$BA" --builddir="$T" --hash_of=images)"
  [ "$h1" != "$h2" ]
  rm "$T/repo/neon-compute-tools_0.1-1.trixie_amd64.deb"
  h3="$("$BA" --builddir="$T" --hash_of=images)"
  [ "$h2" != "$h3" ]
}

@test "missing docker buildx fails early with an install hint when images is selected" {
  mkdir -p "$T/bin"
  printf '#!/bin/sh\n[ "$1" = buildx ] && exit 1\nexit 0\n' >"$T/bin/docker"
  chmod +x "$T/bin/docker"
  PATH="$T/bin:$PATH" run "$BA" --builddir="$T/b" --stages=postgres,images
  [ "$status" -eq 1 ]
  [[ "$output" == *"docker buildx plugin is missing"* ]]
  [[ "$output" == *docker-buildx-plugin* ]]
  [ ! -e "$T/b/.stamps" ]
}

# Runs main with stage_postgres replaced by the given body (no docker needed:
# a failing stage dies before the manifest step).
run_with_stage() {
  local body="$1"
  run bash -c 'source "$1/build-all.sh"; eval "stage_postgres() { $3; }"; main --builddir="$2" --stages=postgres' _ "$ROOT" "$T" "$body"
}

@test "failing command mid-stage fails the run and writes no stamp" {
  run_with_stage 'false; true'
  [ "$status" -ne 0 ]
  [[ "$output" == *"stage postgres failed, see $T/logs/postgres.log"* ]]
  [ ! -e "$T/.stamps/postgres" ]
}

@test "die inside a stage is reported as stage failure with no stamp" {
  run_with_stage 'echo boom-marker; die inner-failure 5'
  [ "$status" -ne 0 ]
  [[ "$output" == *"stage postgres failed, see $T/logs/postgres.log"* ]]
  grep -q inner-failure "$T/logs/postgres.log"
  [ ! -e "$T/.stamps/postgres" ]
}

@test "successful stage records outputs via add_output" {
  touch "$T/o.deb"
  run_with_stage "add_output $T/o.deb"
  # manifest step needs docker; the stamp is written before it
  [ -f "$T/.stamps/postgres" ]
  [ "$(sed -n 2p "$T/.stamps/postgres")" = "$T/o.deb" ]
}

@test "test-l1 stage hash changes when a repo deb changes or disappears" {
  mkdir -p "$T/repo"
  echo a >"$T/repo/neon-storage_0.1-1.trixie_amd64.deb"
  echo a >"$T/repo/neon-postgresql-17_17.1+neon1-1.trixie_amd64.deb"
  h1="$("$BA" --builddir="$T" --hash_of=test-l1)"
  echo changed >"$T/repo/neon-storage_0.1-1.trixie_amd64.deb"
  h2="$("$BA" --builddir="$T" --hash_of=test-l1)"
  [ "$h1" != "$h2" ]
  rm "$T/repo/neon-postgresql-17_17.1+neon1-1.trixie_amd64.deb"
  h3="$("$BA" --builddir="$T" --hash_of=test-l1)"
  [ "$h2" != "$h3" ]
}

@test "test-l1 stage hash covers its lib and lintian files" {
  run "$BA" --builddir="$T" --hash_of=test-l1
  [ "$status" -eq 0 ]
  files="$(sed -n '/^stage_files()/,/^}/p' "$BA")"
  for p in tests/level1-packages.sh tests/lib tests/lintian tests/level1.d; do
    [[ "$files" == *"$p"* ]]
  done
}

@test "test-l2 stage hash covers its script and libs and changes with repo debs" {
  files="$(sed -n '/^stage_files()/,/^}/p' "$BA")"
  local p
  for p in tests/level2-stack.sh tests/lib/level2-container.sh tests/lib/run-group.sh \
    tests/lib/case-emit.sh tests/lib/junit.sh; do
    [[ "$files" == *"$p"* ]]
  done
  mkdir -p "$T/repo"
  echo a >"$T/repo/neon-local-tools_0.1-1.trixie_amd64.deb"
  h1="$("$BA" --builddir="$T" --hash_of=test-l2)"
  echo changed >"$T/repo/neon-local-tools_0.1-1.trixie_amd64.deb"
  h2="$("$BA" --builddir="$T" --hash_of=test-l2)"
  [ "$h1" != "$h2" ]
}

@test "test-l2 stage hash depends on the selected pg majors" {
  h1="$("$BA" --builddir="$T" --hash_of=test-l2 --stages=test-l2 --pg_majors=17)"
  h2="$("$BA" --builddir="$T" --hash_of=test-l2 --stages=test-l2 --pg_majors=16,17)"
  [ "$h1" != "$h2" ]
}

@test "moving the branch to a new commit makes the postgres stage stale" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  h="$("$BA" --builddir="$T" --hash_of=postgres)"
  stage_mark_done "$T/.stamps" postgres "$h"
  run "$BA" --builddir="$T" --dry_run --stages=postgres
  [[ "$output" == *"would run: postgres (current-skip)"* ]]
  advance_fixture "$FIX" "$FIXTURE_DEFAULT_BRANCH"
  run "$BA" --builddir="$T" --dry_run --stages=postgres
  [[ "$output" == *"would run: postgres (stale)"* ]]
}

@test "a 40-hex --branch is used as is, without contacting the repo" {
  run "$BA" --builddir="$T" --repo=/nonexistent/repo --branch=0123456789abcdef0123456789abcdef01234567 --hash_of=postgres
  [ "$status" -eq 0 ]
}

@test "an unknown branch fails with a clear message" {
  run "$BA" --builddir="$T" --dry_run --branch=no-such-branch
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot resolve"*no-such-branch* ]]
}

@test "--list_stages does not resolve the ref" {
  run "$BA" --builddir="$T" --repo=/nonexistent/repo --list_stages
  [ "$status" -eq 0 ]
}

@test "resolve_ref prefers a branch over a tag and peels annotated tags" {
  source "$ROOT/common/common-functions.sh"
  git -C "$FIX" -c user.name=f -c user.email=f@example.invalid tag -a -m t v1 other
  [ "$(resolve_ref "$FIX" v1)" = "$(git -C "$FIX" rev-parse other)" ]
  [ "$(resolve_ref "$FIX" main)" = "$(git -C "$FIX" rev-parse main)" ]
}

@test "builder Dockerfile content changes the postgres, neon, extensions and images stage hashes" {
  mkdir -p "$T/copy/docker"
  cp -a "$ROOT/build-all.sh" "$ROOT/common" "$ROOT/postgres" "$ROOT/neon" "$ROOT/extensions" "$ROOT/tests" "$T/copy/"
  cp -a "$ROOT/docker/builder" "$ROOT/docker/storage" "$ROOT/docker/compute" "$ROOT/docker/tools" "$T/copy/docker/"
  for s in postgres neon extensions images; do
    a="$("$T/copy/build-all.sh" --builddir="$T" --hash_of=$s)"
    echo "# change-$s" >>"$T/copy/docker/builder/Dockerfile"
    b="$("$T/copy/build-all.sh" --builddir="$T" --hash_of=$s)"
    [ "$a" != "$b" ]
  done
}

@test "builder command lines carry the resolved sha, not just the branch name" {
  run bash -c 'source "$1/build-all.sh"; parse_args --builddir="$2" --branch=main
    pg_cmd 17 --get_sources=1; printf "%s\n" "${BUILD_CMD[@]}" >"$2/pg.cmd"
    neon_cmd --get_sources=1; printf "%s\n" "${BUILD_CMD[@]}" >"$2/neon.cmd"
    echo "$REF_SHA"' _ "$ROOT" "$T"
  [ "$status" -eq 0 ]
  sha="$(git -C "$FIX" rev-parse main)"
  [ "$output" = "$sha" ]
  grep -qx -- "--ref_sha=$sha" "$T/pg.cmd"
  grep -qx -- "--ref_sha=$sha" "$T/neon.cmd"
  grep -qx -- "--branch=main" "$T/pg.cmd"
  grep -qx -- "--branch=main" "$T/neon.cmd"
}

@test "builder checks out the resolved sha when the branch moves after resolution" {
  run bash -c 'source "$1/build-all.sh"; parse_args --builddir="$2" --branch=main
    echo "$REF_SHA"' _ "$ROOT" "$T"
  resolved="$output"
  advance_fixture "$FIX" main
  [ "$(git -C "$FIX" rev-parse main)" != "$resolved" ]
  # the flags the builder receives, parsed and fed to its checkout
  run bash -c 'source "$1/common/versions.sh"; source "$1/common/common-functions.sh"
    parse_builder_args --builddir="$2" --repo="$3" --branch=main --ref_sha="$4"
    checkout_neon "$2/src" "$REPO" "$BRANCH" "$REF_SHA" 2>/dev/null; echo "$NEON_SHA"' _ "$ROOT" "$T" "$FIX" "$resolved"
  [ "$status" -eq 0 ]
  [ "$output" = "$resolved" ]
}

@test "write-manifest records the ref name and the resolved sha" {
  printf 'NEON_REF=main\nNEON_REF_SHA=abc123\n' >"$T/build-all.properties"
  run "$WM" "$T"
  [ "$status" -eq 0 ]
  [ "$(jq -r .neon_ref "$T/build-manifest.json")" = main ]
  [ "$(jq -r .neon_ref_sha "$T/build-manifest.json")" = abc123 ]
}

@test "resolve_ref failure shows the git ls-remote error" {
  source "$ROOT/common/common-functions.sh"
  mkdir -p "$T/bin"
  printf '#!/bin/sh\necho "fatal: Authentication failed for sentinel-host" >&2\nexit 128\n' >"$T/bin/git"
  chmod +x "$T/bin/git"
  PATH="$T/bin:$PATH" run resolve_ref https://example.invalid/neon.git main
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot resolve 'main'"* ]]
  [[ "$output" == *"Authentication failed for sentinel-host"* ]]
}

@test "resolve_ref on a missing local repo reports git's reason" {
  source "$ROOT/common/common-functions.sh"
  run resolve_ref "$T/does-not-exist" main
  [ "$status" -eq 1 ]
  [[ "$output" == *"does-not-exist"* ]]
  [[ "$output" == *"does not appear to be a git repository"* || "$output" == *"fatal"* ]]
}

# mkdeb NAME VERSION -> deb/NAME_VERSION_amd64.deb (a real, minimal package)
mkdeb() {
  local d="$T/mk/$1_$2"
  mkdir -p "$d/DEBIAN" "$T/deb"
  printf 'Package: %s\nVersion: %s\nArchitecture: amd64\nMaintainer: x <x@y>\nDescription: t\n' "$1" "$2" >"$d/DEBIAN/control"
  dpkg-deb --build "$d" "$T/deb/$1_$2_amd64.deb" >/dev/null
}

# stamp STAGE FILE... -> a stamp for STAGE recording FILEs as outputs
stamp() {
  local stage="$1"
  shift
  mkdir -p "$T/.stamps" "$T/logs"
  printf '%s\n' oldhash "$@" >"$T/.stamps/$stage"
}

# run_stage_with STAGE BODY -> runs run_stage with stage_<STAGE> = BODY and
# the container-only repo index step stubbed out
run_stage_with() {
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; mkdir -p "$BUILDDIR/logs" "$BUILDDIR/.stamps"
    refresh_repo_index() { echo "index-refreshed" >>"$BUILDDIR/index.calls"; }
    eval "stage_$3() { $4; }"; run_stage "$3" newhash' _ "$ROOT" "$T" "$1" "$2"
}

@test "a re-run stage removes its previous outputs that the new run did not produce" {
  mkdir -p "$T/deb"
  touch "$T/deb/old.deb" "$T/deb/kept.deb" "$T/deb/unrelated.deb"
  stamp postgres "$T/deb/old.deb" "$T/deb/kept.deb"
  run_stage_with postgres "touch $T/deb/new.deb; add_output $T/deb/new.deb; add_output $T/deb/kept.deb"
  [ "$status" -eq 0 ]
  [ ! -e "$T/deb/old.deb" ]
  [ -e "$T/deb/kept.deb" ]
  [ -e "$T/deb/new.deb" ]
  [ -e "$T/deb/unrelated.deb" ]
  [ "$(head -n1 "$T/.stamps/postgres")" = newhash ]
}

@test "postgres re-run with a new version prunes only postgres debs, not neon-postgresql-17-neon" {
  mkdeb neon-postgresql-17 17.1+neon1-1.trixie
  mkdeb neon-postgresql-17-dev 17.1+neon1-1.trixie
  mkdeb neon-postgresql-17-neon 0.1-1.trixie
  mkdeb neon-storage 0.1-1.trixie
  mkdir -p "$T/repo"
  cp "$T"/deb/*.deb "$T/repo/"
  stamp postgres "$T/deb/neon-postgresql-17_17.1+neon1-1.trixie_amd64.deb" \
    "$T/deb/neon-postgresql-17-dev_17.1+neon1-1.trixie_amd64.deb"
  stamp neon "$T/deb/neon-postgresql-17-neon_0.1-1.trixie_amd64.deb" \
    "$T/deb/neon-storage_0.1-1.trixie_amd64.deb"
  mkdeb neon-postgresql-17 17.2+neon2-1.trixie
  mkdeb neon-postgresql-17-dev 17.2+neon2-1.trixie
  run_stage_with postgres "add_output $T/deb/neon-postgresql-17_17.2+neon2-1.trixie_amd64.deb; add_output $T/deb/neon-postgresql-17-dev_17.2+neon2-1.trixie_amd64.deb"
  [ "$status" -eq 0 ]
  [ ! -e "$T/deb/neon-postgresql-17_17.1+neon1-1.trixie_amd64.deb" ]
  [ ! -e "$T/deb/neon-postgresql-17-dev_17.1+neon1-1.trixie_amd64.deb" ]
  [ -e "$T/deb/neon-postgresql-17_17.2+neon2-1.trixie_amd64.deb" ]
  [ -e "$T/deb/neon-postgresql-17-neon_0.1-1.trixie_amd64.deb" ]
  [ -e "$T/deb/neon-storage_0.1-1.trixie_amd64.deb" ]
  # the neon stamp is untouched
  [ "$(head -n1 "$T/.stamps/neon")" = oldhash ]
  [ ! -e "$T/repo/neon-postgresql-17_17.1+neon1-1.trixie_amd64.deb" ]
  [ -e "$T/repo/neon-postgresql-17-neon_0.1-1.trixie_amd64.deb" ]
  # repo/ mirrors deb/ (the builder copies the new debs; copy them here)
  cp "$T"/deb/*.deb "$T/repo/"
  run bash -c 'source "$1/build-all.sh"; prune_repo_to_match "$2/deb" "$2/repo"' _ "$ROOT" "$T"
  [ "$(ls "$T/deb")" = "$(ls "$T/repo")" ]
}

@test "pruning removes stale debs from repo/ and refreshes the repo index" {
  mkdeb neon-storage 0.1-1.trixie
  mkdir -p "$T/repo"
  cp "$T"/deb/*.deb "$T/repo/"
  stamp neon "$T/deb/neon-storage_0.1-1.trixie_amd64.deb"
  mkdeb neon-storage 0.2-1.trixie
  cp "$T/deb/neon-storage_0.2-1.trixie_amd64.deb" "$T/repo/"
  run_stage_with neon "add_output $T/deb/neon-storage_0.2-1.trixie_amd64.deb"
  [ "$status" -eq 0 ]
  [ "$(ls "$T/deb")" = neon-storage_0.2-1.trixie_amd64.deb ]
  [ "$(ls "$T/repo")" = neon-storage_0.2-1.trixie_amd64.deb ]
  grep -q index-refreshed "$T/index.calls"
}

@test "write-manifest lists only the debs left after pruning" {
  mkdeb neon-storage 0.1-1.trixie
  stamp neon "$T/deb/neon-storage_0.1-1.trixie_amd64.deb"
  mkdeb neon-storage 0.2-1.trixie
  run_stage_with neon "add_output $T/deb/neon-storage_0.2-1.trixie_amd64.deb"
  [ "$status" -eq 0 ]
  run "$WM" "$T"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.packages | length' "$T/build-manifest.json")" = 1 ]
  [ "$(jq -r '.packages[0].version' "$T/build-manifest.json")" = 0.2-1.trixie ]
}

@test "a failed stage prunes nothing and keeps its old outputs in an invalidated stamp" {
  mkdir -p "$T/deb"
  touch "$T/deb/old.deb"
  stamp postgres "$T/deb/old.deb"
  run_stage_with postgres "false"
  [ "$status" -ne 0 ]
  [ -e "$T/deb/old.deb" ]
  [ "$(cat "$T/.stamps/postgres")" = "$(printf 'invalidated\n%s' "$T/deb/old.deb")" ]
}

@test "pruning never removes files outside the build dir or listed by another stage" {
  mkdir -p "$T/deb" "$T-outside"
  touch "$T/deb/shared.deb" "$T/deb/old.deb" "$T-outside/f"
  stamp postgres "$T/deb/old.deb" "$T/deb/shared.deb" "$T-outside/f" "$T/deb"
  stamp neon "$T/deb/shared.deb"
  run_stage_with postgres "true"
  [ "$status" -eq 0 ]
  [ ! -e "$T/deb/old.deb" ]
  [ -e "$T/deb/shared.deb" ]
  [ -e "$T-outside/f" ]
  [ -d "$T/deb" ]
  rm -rf "$T-outside"
}

@test "pruning refuses a file behind a symlinked parent directory" {
  mkdir -p "$T-elsewhere"
  touch "$T-elsewhere/old.deb"
  ln -s "$T-elsewhere" "$T/deb"
  stamp postgres "$T/deb/old.deb"
  run_stage_with postgres "true"
  [ "$status" -eq 0 ]
  [ -e "$T-elsewhere/old.deb" ]
  rm -rf "$T-elsewhere"
}

@test "pruning refuses a path with a .. component but allows dots in names" {
  mkdir -p "$T/deb" "$T/other"
  touch "$T/other/f" "$T/deb/a..b.deb"
  stamp postgres "$T/deb/../other/f" "$T/deb/a..b.deb"
  run_stage_with postgres "true"
  [ "$status" -eq 0 ]
  [ -e "$T/other/f" ]
  [ ! -e "$T/deb/a..b.deb" ]
}

@test "a failing repo index refresh fails the stage with a clear message" {
  mkdir -p "$T/deb" "$T/repo"
  touch "$T/deb/old.deb"
  stamp postgres "$T/deb/old.deb"
  run bash -c 'source "$1/build-all.sh"; BUILDDIR="$2"; mkdir -p "$BUILDDIR/logs"
    refresh_repo_index() { return 1; }
    stage_postgres() { :; }; run_stage postgres newhash' _ "$ROOT" "$T"
  [ "$status" -ne 0 ]
  [[ "$output" == *"refreshing the repo/ index failed"* ]]
  [ "$(head -n1 "$T/.stamps/postgres")" = invalidated ]
}

@test "a failing forced run invalidates the stamp; a later success still prunes the old outputs" {
  source "$ROOT/common/versions.sh"
  source "$ROOT/common/common-functions.sh"
  mkdir -p "$T/deb" "$T/logs"
  touch "$T/deb/old.deb"
  h="$("$BA" --builddir="$T" --hash_of=postgres)"
  stage_mark_done "$T/.stamps" postgres "$h" "$T/deb/old.deb"
  run bash -c 'source "$1/build-all.sh"; stage_postgres() { false; }; main --builddir="$2" --stages=postgres --force' _ "$ROOT" "$T"
  [ "$status" -ne 0 ]
  [ "$(head -n1 "$T/.stamps/postgres")" = invalidated ]
  [ "$(sed -n 2p "$T/.stamps/postgres")" = "$T/deb/old.deb" ]
  run "$BA" --builddir="$T" --dry_run --stages=postgres
  [[ "$output" == *"would run: postgres (stale)"* ]]
  run_stage_with postgres "touch $T/deb/new.deb; add_output $T/deb/new.deb"
  [ "$status" -eq 0 ]
  [ ! -e "$T/deb/old.deb" ]
  [ -e "$T/deb/new.deb" ]
  [ "$(head -n1 "$T/.stamps/postgres")" = newhash ]
}

# ext_props NAME NN PKG VERSION -> BUILDDIR/extensions/NAME-NN.properties as the builder writes it
ext_props() {
  mkdir -p "$T/extensions"
  printf 'PRODUCT=neon-postgresql-%s-%s\nNAME=%s\nPG_MAJOR=%s\nVERSION=%s\nRELEASE=1\nSOURCE_URL=https://example.invalid/%s.tar.gz\nSOURCE_SHA256=%064d\n' \
    "$2" "$3" "$1" "$2" "$4" "$1" 0 >"$T/extensions/$1-$2.properties"
}

@test "write-manifest lists the built extensions and the known gaps" {
  local nn
  for nn in 14 15 16 17 18 19; do printf 'PG_SHA=cafe%s\n' "$nn" >"$T/neon-postgresql-$nn.properties"; done
  ext_props pgjwt 17 pgjwt 0.2.0+gitf3d82fd
  ext_props unit 16 unit 7.9
  # hypopg v17 failed in the deb phase: properties exist, the package was not built
  ext_props hypopg 17 hypopg 1.4.1
  printf 'neon-postgresql-17-pgjwt\n' >"$T/extensions/built-17.list"
  printf 'neon-postgresql-16-unit\n' >"$T/extensions/built-16.list"
  printf 'hypopg\t17\tdeb\tmake failed: x\n' >"$T/extensions/known_gaps.tsv"
  run "$WM" "$T"
  [ "$status" -eq 0 ]
  m="$T/build-manifest.json"
  [ "$(jq -r '.extensions | length' "$m")" = 2 ]
  [ "$(jq -c '.extensions[] | select(.name == "unit")' "$m")" = \
    '{"name":"unit","pg_major":"16","package":"neon-postgresql-16-unit","version":"7.9","source_url":"https://example.invalid/unit.tar.gz","source_sha256":"'"$(printf '%064d' 0)"'"}' ]
  [ "$(jq -r '.known_gaps | length' "$m")" = 1 ]
  [ "$(jq -r '.known_gaps[0].name' "$m")" = hypopg ]
  [ "$(jq -c '.known_gaps[0]' "$m")" = '{"name":"hypopg","pg_major":"17","phase":"deb","reason":"make failed: x"}' ]
  # pg_submodules ignores extensions/*.properties
  [ "$(jq -r '.pg_submodules | keys | join(" ")' "$m")" = "14 15 16 17 18 19" ]
}

@test "write-manifest without an extensions dir has empty extensions and known_gaps" {
  run "$WM" "$T"
  [ "$status" -eq 0 ]
  run jq -e '(.extensions==[]) and (.known_gaps==[])' "$T/build-manifest.json"
  [ "$status" -eq 0 ]
}

@test "test-l1 stage hash changes with extensions/level1.list" {
  mkdir -p "$T/repo" "$T/extensions"
  echo a >"$T/repo/neon-storage_0.1-1.trixie_amd64.deb"
  h1="$("$BA" --builddir="$T" --hash_of=test-l1)"
  printf 'hypopg majors=17\n' >"$T/extensions/level1.list"
  h2="$("$BA" --builddir="$T" --hash_of=test-l1)"
  [ "$h1" != "$h2" ]
  printf 'hypopg majors=16,17\n' >"$T/extensions/level1.list"
  h3="$("$BA" --builddir="$T" --hash_of=test-l1)"
  [ "$h2" != "$h3" ]
}
