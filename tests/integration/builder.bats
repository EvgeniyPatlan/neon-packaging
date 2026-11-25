#!/usr/bin/env bats

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  # shellcheck source=../../common/common-functions.sh
  source "$ROOT/common/common-functions.sh"
  IMAGE="$(builder_image_tag)"
  docker build --build-arg "RUST_VERSION=$RUST_VERSION" \
    --build-arg "DEBIAN_IMAGE=$DEBIAN_IMAGE" \
    -t "$IMAGE" "$ROOT/docker/builder" >&3 2>&1
  export IMAGE
}

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  RUN="$ROOT/common/run-in-docker.sh"
  mkdir -p "${TMPDIR:-/tmp}"
  T="$(mktemp -d "${TMPDIR:-/tmp}/rid.XXXXXX")"
}

teardown() { rm -rf "$T"; }

@test "image has rust 1.88.0" {
  run docker run --rm "$IMAGE" rustc --version
  [ "$status" -eq 0 ]
  [[ "$output" == "rustc 1.88.0"* ]]
}

@test "image has protoc >= 3.15" {
  run docker run --rm "$IMAGE" protoc --version
  [ "$status" -eq 0 ]
  ver="${output#libprotoc }"
  [ "$(printf '%s\n3.15\n' "$ver" | sort -V | head -n1)" = "3.15" ]
}

@test "image has packaging tools" {
  run docker run --rm "$IMAGE" sh -c 'command -v dpkg-buildpackage lintian apt-ftparchive mk-build-deps clang jq cargo'
  [ "$status" -eq 0 ]
}

@test "run-in-docker chowns files to host uid" {
  run "$RUN" "$IMAGE" "$T" -- touch /build/x
  [ "$status" -eq 0 ]
  [ "$(stat -c %u "$T/x")" = "$(id -u)" ]
}

@test "run-in-docker chowns and propagates status on failure" {
  run "$RUN" "$IMAGE" "$T" -- sh -c 'touch /build/y; exit 7'
  [ "$status" -eq 7 ]
  [ "$(stat -c %u "$T/y")" = "$(id -u)" ]
}

@test "run-in-docker logs full docker run args" {
  run "$RUN" --network=none "$IMAGE" "$T" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *"docker run"*"--network=none"* ]]
}

@test "run-in-docker mounts packaging read-only" {
  run "$RUN" "$IMAGE" "$T" -- sh -c 'test -f /packaging/common/run-in-docker.sh && ! touch /packaging/z'
  [ "$status" -eq 0 ]
}

@test "run-in-docker rejects relative builddir" {
  run "$RUN" "$IMAGE" relative/dir -- true
  [ "$status" -ne 0 ]
}

@test "run-in-docker --network=none blocks network" {
  run "$RUN" --network=none "$IMAGE" "$T" -- curl -sS --max-time 10 https://deb.debian.org
  [ "$status" -ne 0 ]
}
