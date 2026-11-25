@test "repo layout" { [ -f "$BATS_TEST_DIRNAME/../../common/versions.sh" ]; }

@test "run-in-docker.sh labels the container with the build tag" {
  T="$(mktemp -d "${TMPDIR:-/tmp}/rid.XXXXXX")"
  mkdir -p "$T/bin"
  printf '#!/bin/sh\necho "$@" >>"%s/args"\n' "$T" >"$T/bin/docker"
  chmod +x "$T/bin/docker"
  PATH="$T/bin:$PATH" run env -u BUILD_TAG "$BATS_TEST_DIRNAME/../../common/run-in-docker.sh" img "$T/b" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--label neon-packaging.build=local' "$T/args"
  : >"$T/args"
  PATH="$T/bin:$PATH" BUILD_TAG=jenkins-x-7 run "$BATS_TEST_DIRNAME/../../common/run-in-docker.sh" img "$T/b" -- true
  grep -q -- '--label neon-packaging.build=jenkins-x-7' "$T/args"
  rm -rf "$T"
}

@test "every docker run issued by the repo scripts carries the build label" {
  cd "$BATS_TEST_DIRNAME/../.."
  run bash -c 'grep -rn --include=*.sh -E "docker run( |$)" build-all.sh common extensions tests/*.sh tests/lib | grep -v "^[^:]*:[0-9]*: *#" | grep -v build_label | grep -v "log_info"'
  [ -z "$output" ]
}
