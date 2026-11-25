#!/usr/bin/env bats
# Builds neon-postgresql-17 end to end (network required) and checks the
# resulting packages. The build dir persists under build/ so a re-run with
# unchanged inputs is fast (the postgres stage is skipped via its stamp).

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  B="$ROOT/build/it-postgres"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  "$ROOT/build-all.sh" --builddir="$B" --stages=builder-image,postgres \
    --pg_majors=17 >&3 2>&1
  OUT="$B/it-out"
  rm -rf "$OUT"
  mkdir -p "$OUT"
  # Install from the local repo into a fresh Debian image and capture facts.
  docker run --rm -v "$B/repo:/repo:ro" -v "$OUT:/out" "$DEBIAN_IMAGE" sh -ec '
    echo "deb [trusted=yes] file:/repo ./" >/etc/apt/sources.list.d/local.list
    apt-get update -q >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
      neon-postgresql-17 neon-postgresql-17-dev >/dev/null
    /opt/neon/v17/bin/postgres --version >/out/version.txt
    /opt/neon/v17/bin/pg_config --configure >/out/configure.txt
    cp /opt/neon/v17/share/postgresql/extension/dblink.control /out/
    chown -R '"$(id -u):$(id -g)"' /out' >&3 2>&1
  export ROOT B OUT
}

@test "binary package version follows the Percona format" {
  shopt -s nullglob
  debs=("$B"/deb/neon-postgresql-17_*_amd64.deb)
  [ "${#debs[@]}" -ge 1 ]
  run dpkg-deb -f "${debs[-1]}" Version
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^1:17\.5\+neon[0-9]+-1\.trixie$ ]]
}

@test "dev package exists" {
  shopt -s nullglob
  debs=("$B"/deb/neon-postgresql-17-dev_*_amd64.deb)
  [ "${#debs[@]}" -ge 1 ]
}

@test "pg_config is in the main package (compute_ctl runs it on every start)" {
  shopt -s nullglob
  debs=("$B"/deb/neon-postgresql-17_*_amd64.deb)
  [ "${#debs[@]}" -ge 1 ]
  run dpkg-deb -c "${debs[-1]}"
  [[ "$output" == *" ./opt/neon/v17/bin/pg_config"* ]]
  debs=("$B"/deb/neon-postgresql-17-dev_*_amd64.deb)
  run dpkg-deb -c "${debs[-1]}"
  [[ "$output" != *"/bin/pg_config"* ]]
}

@test "postgres --version carries the submodule sha" {
  grep -F '(1e01fcea2a6b38180021aa83e0051d95286d9096)' "$OUT/version.txt"
}

@test "pg_config --configure has seccomp, zstd and signed-char" {
  grep -F -- '--with-libseccomp' "$OUT/configure.txt"
  grep -F -- '--with-zstd' "$OUT/configure.txt"
  grep -F -- '-fsigned-char' "$OUT/configure.txt"
}

@test "dblink is marked trusted exactly once" {
  [ "$(grep -c 'trusted = true' "$OUT/dblink.control")" -eq 1 ]
}

@test "source package carries the pg_stat_statements and postgres_fdw patches" {
  shopt -s nullglob
  tars=("$B"/source_deb/neon-postgresql-17_*.debian.tar.*)
  [ "${#tars[@]}" -ge 1 ]
  run tar -xOf "${tars[-1]}" debian/patches/series
  [ "$status" -eq 0 ]
  [[ "$output" == *pg_stat_statements_pg17.patch* ]]
  [[ "$output" == *postgres_fdw.patch* ]]
}

@test "source tarball has no .git" {
  shopt -s nullglob
  tars=("$B"/source_tarball/neon-postgresql-17_*.orig.tar.gz)
  [ "${#tars[@]}" -ge 1 ]
  run bash -c "tar -tzf '${tars[-1]}' | grep -E '(^|/)\.git(/|$)'"
  [ "$status" -ne 0 ]
}

@test "build_deb container ran without network" {
  grep -E 'docker run .*--network=none.* neon-deps:pg-17-[0-9a-f]{12} .*--build_deb=1' "$B/logs/postgres.log"
}

@test "deps container was removed after commit" {
  source "$ROOT/build-all.sh"
  BUILDDIR="$B"
  run docker ps -aq --filter "name=$(deps_container_prefix)"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
