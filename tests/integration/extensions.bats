#!/usr/bin/env bats
# Builds the pgvector extension for PostgreSQL 17 through the three-container
# flow (network required; the postgres packages are built first) and checks the
# result. A fixture extension whose Makefile escapes DESTDIR must fail the
# install guard. The build dir persists under build/ so a re-run with
# unchanged inputs skips the postgres stage via its stamp.
#
# The extensions stage of build-all.sh does not exist yet (Plan 2, Task 4);
# ext_cmd and ext_deps_tag below stand in for it.

# ext_cmd NAME NN FLAG... -> sets BUILD_CMD (called by three_container_build)
ext_cmd() {
  local name="$1" nn="$2"
  shift 2
  BUILD_CMD=(env "DEB_RELEASE_EXT=$DEB_RELEASE_EXT" "MAINTAINER=$MAINTAINER")
  if [[ -n "${EXT_IT_MANIFEST:-}" ]]; then BUILD_CMD+=("EXT_MANIFEST=$EXT_IT_MANIFEST"); fi
  BUILD_CMD+=(/packaging/extensions/extension_builder.sh --builddir=/build "--repo=$REPO"
    "--branch=$BRANCH" "--ref_sha=$REF_SHA" "--name=$name" "--pg_major=$nn" "$@")
}

# ext_deps_tag NN BUILDER -> neon-deps:ext-NN-<hash of control template, builder, -dev deb>
ext_deps_tag() {
  local nn="$1" builder="$2" devs hash
  EFFECTIVE_MAJORS="$nn"
  mapfile -t devs < <(pg_dev_debs)
  hash="$(inputs_hash "$ROOT/extensions/templates/pgxs/debian/control.in" "$builder" "${devs[@]}")"
  printf 'neon-deps:ext-%s-%s\n' "$nn" "${hash:0:12}"
}

# ext_build NAME NN [MANIFEST] -> three-container build of one extension (own
# subshell: sourcing build-all.sh turns on strict mode and sets globals)
ext_build() (
  local name="$1" nn="$2" builder
  EXT_IT_MANIFEST="${3:-}"
  # shellcheck source=../../build-all.sh
  source "$ROOT/build-all.sh"
  BUILDDIR="$B"
  REPO="$(prop_get "$B/build-all.properties" NEON_REPO)"
  BRANCH="$(prop_get "$B/build-all.properties" NEON_REF)"
  REF_SHA="$(prop_get "$B/build-all.properties" NEON_REF_SHA)"
  builder="$(require_builder_image)"
  three_container_build "extension $name $nn" "$builder" "$(ext_deps_tag "$nn" "$builder")" \
    ext_cmd "$name" "$nn"
)

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  B="$ROOT/build/it-ext"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  # shellcheck source=../../common/common-functions.sh
  source "$ROOT/common/common-functions.sh"
  "$ROOT/build-all.sh" --builddir="$B" --stages=builder-image,postgres \
    --pg_majors=17 >&3 2>&1
  mkdir -p "$B/logs"
  LOG="$B/logs/extension-pgvector-17.log"
  ext_build pgvector 17 >"$LOG" 2>&1 || {
    tail -n 60 "$LOG" >&3
    return 1
  }
  OUT="$B/it-out-ext"
  rm -rf "$OUT"
  mkdir -p "$OUT"
  # Install from the local repo into a fresh Debian image and capture facts.
  docker run --label "$(build_label)" --rm -v "$B/repo:/repo:ro" -v "$OUT:/out" "$DEBIAN_IMAGE" sh -ec '
    echo "deb [trusted=yes] file:/repo ./" >/etc/apt/sources.list.d/local.list
    apt-get update -q >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
      neon-postgresql-17-pgvector >/out/install.txt 2>&1
    cp /opt/neon/v17/share/postgresql/extension/vector.control /out/
    chown -R '"$(id -u):$(id -g)"' /out' >&3 2>&1
  export ROOT B LOG OUT
}

pgvector_deb() {
  local debs
  shopt -s nullglob
  debs=("$B"/deb/neon-postgresql-17-pgvector_0.8.0-1.trixie_amd64.deb)
  [ "${#debs[@]}" -eq 1 ]
  printf '%s\n' "${debs[0]}"
}

@test "pgvector 17 deb exists with the Percona version" {
  deb="$(pgvector_deb)"
  run dpkg-deb -f "$deb" Version
  [ "$output" = "1:0.8.0-1.trixie" ]
}

@test "Depends names the server minor taken from the -dev package" {
  run dpkg-deb -f "$(pgvector_deb)" Depends
  [ "$status" -eq 0 ]
  [[ "$output" == *"neon-postgresql-17 (>= 1:17.5)"* ]]
}

@test "the deb ships vector.so and the 0.7.4 upgrade-source sql under /opt/neon/v17" {
  run dpkg-deb -c "$(pgvector_deb)"
  [[ "$output" == *" ./opt/neon/v17/lib/postgresql/vector.so"* ]]
  [[ "$output" == *" ./opt/neon/v17/share/postgresql/extension/vector--0.7.4.sql"* ]]
  [[ "$output" == *" ./opt/neon/v17/share/postgresql/extension/vector--0.8.0.sql"* ]]
}

@test "installed vector.control ends with trusted = true" {
  [ "$(tail -n 1 "$OUT/vector.control")" = "trusted = true" ]
  [ "$(grep -c 'trusted = true' "$OUT/vector.control")" -eq 1 ]
}

@test "properties live in extensions/ and not next to the postgres ones" {
  [ -f "$B/extensions/pgvector-17.properties" ]
  [ ! -e "$B/neon-postgresql-17-pgvector.properties" ]
  grep -qx 'PRODUCT=neon-postgresql-17-pgvector' "$B/extensions/pgvector-17.properties"
}

@test "make_args OPTFLAGS=\"\" keeps -march=native out of the build" {
  run grep -c -- '-march=native' "$LOG"
  [ "$output" = 0 ]
  # the compiler did run
  grep -q 'src/hnswbuild.o' "$LOG"
}

@test "the --build_deb container ran without network" {
  grep -E 'docker run .*--network=none.* neon-deps:ext-17-[0-9a-f]{12} .*--build_deb=1' "$LOG"
}

@test "an extension whose Makefile escapes DESTDIR fails the install guard" {
  local fx="$B/fixture" sha
  rm -rf "$fx"
  mkdir -p "$fx/up/escapee-1.0"
  printf 'default_version = 1.0\n' >"$fx/up/escapee-1.0/escapee.control"
  printf -- '-- empty\n' >"$fx/up/escapee-1.0/escapee--1.0.sql"
  cat >"$fx/up/escapee-1.0/Makefile" <<'MK'
EXTENSION = escapee
DATA = escapee--1.0.sql
PG_CONFIG ?= pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)
install: escape-hook
escape-hook:
	echo x > "$(DESTDIR)/../escape"
MK
  tar -C "$fx/up" -czf "$fx/escapee.tar.gz" escapee-1.0
  sha="$(sha256sum "$fx/escapee.tar.gz" | cut -d' ' -f1)"
  cat >"$fx/extensions.yaml" <<YAML
extensions:
  escapee:
    version: "1.0"
    source: {url: "file:///build/fixture/escapee.tar.gz", sha256: $sha}
    type: pgxs
    pg_majors: [17]
    control: escapee
    trusted: false
YAML
  run ext_build escapee 17 /build/fixture/extensions.yaml
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* ]]
  [[ "$output" == *"escape"* ]]
  [ -z "$(ls "$B"/deb/neon-postgresql-17-escapee_* 2>/dev/null)" ]
}
