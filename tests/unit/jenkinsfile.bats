#!/usr/bin/env bats
# No Jenkins/Groovy available: the Jenkinsfile is checked by text parsing.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  JF="$ROOT/jenkins/Jenkinsfile"
}

# Strip // comments so commented-out stages never count.
jf_code() { sed -e 's@[[:space:]]//.*$@@' -e '/^[[:space:]]*\/\//d' "$JF"; }

# "stage timeout" pairs: timeout(time: N) seen most recently before --stages=X.
stage_timeouts() {
  jf_code | awk '
    match($0, /timeout\(time: *[0-9]+/) { t = substr($0, RSTART, RLENGTH); sub(/.*: */, "", t) }
    match($0, /--stages=[A-Za-z0-9_-]+/) { s = substr($0, RSTART + 9, RLENGTH - 9); print s, t; t = "" }'
}

@test "Jenkinsfile exists" {
  [ -f "$JF" ]
}

@test "--stages= values equal build-all.sh --list_stages (same order)" {
  expected="$("$ROOT/build-all.sh" --list_stages)"
  actual="$(jf_code | grep -o -e '--stages=[A-Za-z0-9_-]*' | sed 's/^--stages=//')"
  [ -n "$actual" ]
  [ "$actual" = "$expected" ]
}

@test "each stage() name matches its --stages value" {
  names="$(jf_code | grep -o "stage('[^']*')" | sed "s/stage('//; s/')//")"
  expected="$("$ROOT/build-all.sh" --list_stages)"
  [ "$names" = "$expected" ]
}

@test "per-stage timeouts: 60 120 240 360 60 and 60 for each test" {
  run stage_timeouts
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'builder-image 60' 'postgres 120' 'neon 240' 'extensions 360' 'images 60' 'test-l1 60' 'test-l2 60' 'test-l3 60')" ]
}

@test "every parameter is declared and passed to build-all.sh" {
  for p in NEON_REPO NEON_BRANCH EXTENSIONS FORCE AGENT_LABEL; do
    jf_code | grep -Eq "(string|booleanParam)\(name: '$p'"
  done
  # each build-all.sh invocation (a sh step) passes every param
  n=$(jf_code | grep -c -e '--stages=')
  [ "$n" -eq 8 ]
  for pat in '--repo="\$NEON_REPO"' '--branch="\$NEON_BRANCH"' '--extensions="\$EXTENSIONS"' '\$FORCE_ARG'; do
    [ "$(jf_code | grep -c -e "$pat")" -ge "$n" ]
  done
  jf_code | grep -q "FORCE_ARG *= *\"\${params.FORCE ? '--force' : ''}\""
  # every invocation line targets build-all.sh with a builddir
  [ "$(jf_code | grep -c -e '--builddir="\$WORKSPACE/build"')" -ge "$n" ]
}

@test "parameters are never interpolated by Groovy into sh steps" {
  # The only allowed interpolation is the boolean FORCE in the environment block.
  if jf_code | grep -v '^ *FORCE_ARG = ' | grep -E '\$\{ *(params\.)?(NEON_REPO|NEON_BRANCH|EXTENSIONS|FORCE|NEON_)'; then false; fi
  if jf_code | grep -E 'sh +"'; then false; fi
  if jf_code | grep -E 'sh +"""'; then false; fi
}

@test "parameter defaults" {
  jf_code | grep -Eq "name: 'AGENT_LABEL', defaultValue: 'docker'"
  jf_code | grep -Eq "name: 'NEON_BRANCH', defaultValue: 'neon-packaging-v0.5.0'"
  jf_code | grep -Eq "name: 'EXTENSIONS', defaultValue: 'all'"
  jf_code | grep -Eq "name: 'FORCE', defaultValue: false"
  jf_code | grep -Fq 'agent { label params.AGENT_LABEL }'
}

@test "NEON_REPO default equals versions.sh" {
  want="$(bash -c "source '$ROOT/common/versions.sh'; printf %s \"\$NEON_REPO\"")"
  got="$(jf_code | sed -n "s/.*name: 'NEON_REPO', defaultValue: '\([^']*\)'.*/\1/p")"
  [ -n "$want" ]
  [ "$got" = "$want" ]
}

@test "options, post and artifacts" {
  jf_code | grep -Fq 'timestamps()'
  jf_code | grep -Fq 'disableConcurrentBuilds()'
  jf_code | grep -Fq "junit allowEmptyResults: true, testResults: 'build/test-results/*.xml'"
  for a in 'build/source_tarball/**' 'build/source_deb/**' 'build/deb/**' 'build/images/**' 'build/extensions/**' 'build/logs/**' 'build/build-manifest.json'; do
    jf_code | grep -Fq "$a"
  done
  jf_code | grep -Fq 'allowEmptyArchive: true'
  if jf_code | grep -Eq '\b(stash|unstash)\b'; then false; fi
}

@test "BUILD_ID/BUILD_NUMBER are not overridden" {
  if jf_code | grep -Eq '^[[:space:]]*(BUILD_ID|BUILD_NUMBER)[[:space:]]*='; then false; fi
}

@test "no PG_MAJORS parameter: every stage must see all majors" {
  # the cleanup may read PG_MAJORS from versions.sh; it must not be a parameter or a flag
  if jf_code | grep -Eq "name: 'PG_MAJORS'|params\.PG_MAJORS|--pg_majors"; then false; fi
}

@test "post cleanup removes labelled containers, compose projects and fixes ownership" {
  jf_code | grep -Eq '^\s*cleanup \{'
  jf_code | grep -Fq 'docker ps -aq --filter "label=neon-packaging.build=$BUILD_TAG"'
  jf_code | grep -Fq 'xargs -r docker rm -f'
  jf_code | grep -Fq 'com.docker.compose.project=neonpkg-$BUILD_ID-'
  jf_code | grep -Fq 'chown -R "$(id -u):$(id -g)" /w/build'
  jf_code | grep -Fq '|| true'
}

@test "post cleanup loops over PG_MAJORS from versions.sh, not a hard-coded list" {
  jf_code | grep -Fq 'for m in $PG_MAJORS; do'
  ! jf_code | grep -Eq 'for m in [0-9]'
  # versions.sh is sourced before the loop uses it
  [ "$(jf_code | grep -n 'common/versions.sh' | tail -1 | cut -d: -f1)" -lt "$(jf_code | grep -n 'for m in' | cut -d: -f1)" ]
}
