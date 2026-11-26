#!/usr/bin/env bats
# Builds the storage and compute images from the debs and inspects them.
# It reuses the neon integration build dir: with the debs already in repo/
# only the images stage runs (its hash covers the consumed debs, not the
# postgres/neon stamps); otherwise the postgres and neon stages build them
# first (long). pgvector and postgis for 17 are built there too when missing,
# for the extension assertions. Images exist for every pg major, so all
# majors are used.

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  B="${IMAGES_IT_BUILDDIR:-$ROOT/build/it-neon}"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  # shellcheck source=../../common/common-functions.sh
  source "$ROOT/common/common-functions.sh"
  compgen -G "$B/repo/neon-storage_*.deb" >/dev/null ||
    "$ROOT/build-all.sh" --builddir="$B" --stages=builder-image,postgres,neon >&3 2>&1
  # the compute image assertions need pgvector and postgis for 17. A subset
  # extensions run prunes the other extension debs, so it is for fixture dirs only.
  if ! grep -qx neon-postgresql-17-pgvector "$B/extensions/built-17.list" 2>/dev/null ||
    ! grep -qx neon-postgresql-17-postgis "$B/extensions/built-17.list" 2>/dev/null; then
    [[ "$B" != "$ROOT/build" ]] || { echo "refusing a subset extensions run in $B" >&2; return 1; }
    "$ROOT/build-all.sh" --builddir="$B" --stages=builder-image,extensions --extensions=pgvector,postgis --pg_majors=17 >&3 2>&1
  fi
  "$ROOT/build-all.sh" --builddir="$B" --stages=builder-image,images >&3 2>&1
  V="$(prop_get "$B/neon.properties" VERSION)"
  P="$IMAGE_PREFIX"
  BUILD_LABEL="$(build_label)"
  PG17_SHA="$(prop_get "$B/neon-postgresql-17.properties" PG_SHA)"
  BUILDER="$(builder_image_tag)"
  export ROOT B V P PG17_SHA BUILDER BUILD_LABEL
}

@test "storage image runs pageserver" {
  run docker run --rm "$P/neon:$V" pageserver --version
  [ "$status" -eq 0 ]
}

@test "storage image has upstream-compatible layout" {
  run docker run --rm --entrypoint sh "$P/neon:$V" -c '
    id -un
    readlink /usr/local/bin/pageserver /usr/local/v17
    grep -h pg_distrib_dir /data/.neon/pageserver.toml
    cat /data/.neon/identity.toml
    stat -c %U /data/.neon /data/.neon/pageserver.toml'
  [ "$status" -eq 0 ]
  [[ "$output" == *"neon"* ]]
  [[ "$output" == *"/opt/neon/bin/pageserver"* ]]
  [[ "$output" == *"/opt/neon/v17"* ]]
  [[ "$output" == *"pg_distrib_dir='/opt/neon/'"* ]]
  [[ "$output" == *"id=1234"* ]]
}

@test "compute image postgres reports the v17 submodule sha" {
  run docker run --rm --entrypoint /usr/local/bin/postgres "$P/compute-node-v17:$V" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"$PG17_SHA"* ]]
}

@test "every pg major has a compute image" {
  local nn
  for nn in 14 15 16 17; do
    docker image inspect "$P/compute-node-v$nn:$V" >/dev/null
  done
}

@test "compute image ships the built extension packages" {
  run docker run --label "$BUILD_LABEL" --rm --entrypoint dpkg "$P/compute-node-v17:$V" -l neon-postgresql-17-pgvector
  [ "$status" -eq 0 ]
}

@test "compute image ships the cmake/autotools-built postgis package" {
  run docker run --label "$BUILD_LABEL" --rm --entrypoint dpkg "$P/compute-node-v17:$V" -l neon-postgresql-17-postgis
  [ "$status" -eq 0 ]
}

@test "compute image has compute_ctl as entrypoint and neon extension files" {
  run docker image inspect --format '{{json .Config.Entrypoint}} {{.Config.User}}' "$P/compute-node-v17:$V"
  [ "$status" -eq 0 ]
  [[ "$output" == '["/usr/local/bin/compute_ctl"] postgres' ]]
  run docker run --rm --entrypoint sh "$P/compute-node-v17:$V" -c \
    'test -x /usr/local/bin/local_proxy && test -e /opt/neon/v17/lib/postgresql/neon.so && test -w /neon/cache && echo $LANG'
  [ "$status" -eq 0 ]
  [ "$output" = "en_US.utf8" ]
}

@test "compute image resolves /usr/local/lib first in ldconfig" {
  run docker run --rm --entrypoint sh "$P/compute-node-v17:$V" -c \
    "ldconfig -v 2>/dev/null | grep -v \$'^\t' | head -1"
  [ "$status" -eq 0 ]
  [[ "$output" == /usr/local/lib* ]]
}

@test "images are saved as valid zstd archives with a tag file" {
  local f n
  for n in "neon_$V" "compute-node-v17_$V"; do
    f="$B/images/$n.tar.zst"
    [ -s "$f" ]
    [ "$(stat -c %u "$f")" = "$(id -u)" ]
    docker run --rm -i "$BUILDER" zstd -t <"$f"
  done
  [ "$(cat "$B/images/neon_$V.tag")" = "$P/neon:$V" ]
  [ "$(cat "$B/images/compute-node-v17_$V.tag")" = "$P/compute-node-v17:$V" ]
}

@test "manifest lists the images with their tags" {
  run jq -r '.images[].tag' "$B/build-manifest.json"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$P/neon:$V"* ]]
  [[ "$output" == *"$P/compute-node-v17:$V"* ]]
}

@test "images contain neither the apt repo nor the local apt source" {
  local img
  for img in "$P/neon:$V" "$P/compute-node-v17:$V"; do
    run docker run --rm --entrypoint sh "$img" -c \
      'test ! -e /tmp/repo && test ! -e /etc/apt/sources.list.d/neon-local.list'
    [ "$status" -eq 0 ]
    run docker history --no-trunc --format '{{.CreatedBy}}' "$img"
    [[ "$output" != *"COPY repo"* ]]
  done
}

@test "a second run with unchanged inputs skips the images stage" {
  run "$ROOT/build-all.sh" --builddir="$B" --stages=images --dry_run
  [ "$status" -eq 0 ]
  [[ "$output" == *"would run: images (current-skip)"* ]]
}
