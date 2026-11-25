#!/usr/bin/env bats
# Builds the neon packages end to end (network required; the release cargo
# build is long) and checks them. The neon stage needs all postgres majors,
# so those are built first. The build dir persists under build/ so a re-run
# with unchanged inputs skips both stages via their stamps.

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  B="$ROOT/build/it-neon"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  "$ROOT/build-all.sh" --builddir="$B" --stages=builder-image,postgres,neon \
    --pg_majors=17 >&3 2>&1
  OUT="$B/it-out"
  rm -rf "$OUT"
  mkdir -p "$OUT"
  # Install from the local repo into a fresh Debian image and capture facts.
  docker run --rm -v "$B/repo:/repo:ro" -v "$OUT:/out" "$DEBIAN_IMAGE" sh -ec '
    echo "deb [trusted=yes] file:/repo ./" >/etc/apt/sources.list.d/local.list
    apt-get update -q >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
      neon-storage neon-compute-tools neon-local-tools neon-postgresql-17-neon >/out/install.txt 2>&1
    /opt/neon/bin/pageserver --version >/out/pageserver-version.txt 2>&1
    id neon >/out/id.txt 2>&1 || echo "id failed" >/out/id.txt
    stat -c %U /var/lib/neon/pageserver >/out/pageserver-owner.txt
    ls /etc/systemd/system/multi-user.target.wants/ >/out/wants.txt 2>/dev/null || true
    ls /opt/neon/v17/lib/postgresql/neon.so >/out/neon-so.txt
    ldd /opt/neon/v17/lib/postgresql/neon.so >/out/neon-so-ldd.txt
    # Start each storage service with its shipped example for a few seconds:
    # it must get past argument/config parsing and then wait for its absent
    # peers (rc 124 = still running at the timeout).
    for f in /etc/neon/*.env.example; do . "$f"; done
    try() { n=$1; shift; rc=0; timeout 5 "$@" >/out/ex-$n.txt 2>&1 || rc=$?; echo $rc >/out/ex-$n.rc; }
    mkdir -p /tmp/sk /tmp/ps /var/lib/neon/remote_storage
    cp /etc/neon/pageserver.toml.example /tmp/ps/pageserver.toml
    cp /etc/neon/identity.toml.example /tmp/ps/identity.toml
    try safekeeper /opt/neon/bin/safekeeper -D /tmp/sk $SAFEKEEPER_ARGS
    try storage-broker /opt/neon/bin/storage_broker $BROKER_ARGS
    try storage-controller /opt/neon/bin/storage_controller $STORAGE_CONTROLLER_ARGS
    try proxy /opt/neon/bin/proxy $PROXY_ARGS
    try pageserver /opt/neon/bin/pageserver -D /tmp/ps
    chown -R '"$(id -u):$(id -g)"' /out' >&3 2>&1
  export ROOT B OUT
}

# newest_deb PKG -> path of the newest PKG_*.deb in $B/deb
newest_deb() {
  local debs
  shopt -s nullglob
  debs=("$B/deb/$1"_*.deb)
  ((${#debs[@]} > 0)) || return 1
  ls -t "${debs[@]}" | head -n1
}

@test "every neon package exists with a Percona-format version" {
  local pkg deb nn
  local pkgs=(neon-storage neon-compute-tools neon-local-tools)
  for nn in 14 15 16 17; do
    pkgs+=("neon-postgresql-$nn-neon" "neon-postgresql-$nn-walredo")
  done
  for pkg in "${pkgs[@]}"; do
    deb="$(newest_deb "$pkg")" || { echo "missing $pkg"; return 1; }
    run dpkg-deb -f "$deb" Version
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^1:0\.[0-9]+-1\.trixie$ ]] || { echo "$pkg: $output"; return 1; }
  done
}

@test "neon-storage ships pageserver and its systemd unit" {
  deb="$(newest_deb neon-storage)"
  run dpkg -c "$deb"
  [ "$status" -eq 0 ]
  [[ "$output" == *" ./opt/neon/bin/pageserver"* ]]
  [[ "$output" =~ \./(usr/)?lib/systemd/system/neon-pageserver@\.service ]]
}

@test "pageserver --version is a release build of the neon sha" {
  sha="$(sed -n 's/^NEON_SHA=//p' "$B/neon.properties")"
  [ -n "$sha" ]
  cat "$OUT/pageserver-version.txt"
  run grep -q 'git-env:local' "$OUT/pageserver-version.txt"
  [ "$status" -ne 0 ]
  run grep -q 'testing' "$OUT/pageserver-version.txt"
  [ "$status" -ne 0 ]
  grep -q "${sha:0:12}" "$OUT/pageserver-version.txt"
}

@test "storage units are installed but not enabled" {
  [ -f "$OUT/wants.txt" ]
  run grep -q '^neon-' "$OUT/wants.txt"
  [ "$status" -ne 0 ]
}

@test "neon system user owns /var/lib/neon/pageserver" {
  grep -q 'uid=.*(neon)' "$OUT/id.txt"
  [ "$(cat "$OUT/pageserver-owner.txt")" = neon ]
}

@test "neon.so for postgres 17 is installed and fully linked" {
  grep -q '/opt/neon/v17/lib/postgresql/neon.so' "$OUT/neon-so.txt"
  [ -s "$OUT/neon-so-ldd.txt" ]
  run grep -q 'not found' "$OUT/neon-so-ldd.txt"
  [ "$status" -ne 0 ]
}

@test "every /etc/neon example is accepted by the packaged binaries" {
  local n rc
  for n in safekeeper storage-broker storage-controller proxy pageserver; do
    rc="$(cat "$OUT/ex-$n.rc")"
    echo "== $n rc=$rc"
    head -n 5 "$OUT/ex-$n.txt"
    # still running after 5 s (waiting for absent peers): parsing and
    # config validation passed; clap would exit 2, config errors exit 1
    [ "$rc" -eq 124 ]
    run grep -qE '^(error: |Error: |Usage: )|invalid value|unexpected argument' "$OUT/ex-$n.txt"
    [ "$status" -ne 0 ]
  done
}

@test "source tarball vendors the rust dependencies" {
  shopt -s nullglob
  tars=("$B"/source_tarball/neon_0.*.orig.tar.gz)
  [ "${#tars[@]}" -ge 1 ]
  tar -tzf "${tars[-1]}" >"$BATS_TEST_TMPDIR/list"
  grep -qE '^neon-0\.[0-9]+/vendor-rust/' "$BATS_TEST_TMPDIR/list"
  run grep -qE '(^|/)\.git/' "$BATS_TEST_TMPDIR/list"
  [ "$status" -ne 0 ]
  run grep -qE '^neon-0\.[0-9]+/(target|vendor/postgres-v1[4-7])/.' "$BATS_TEST_TMPDIR/list"
  [ "$status" -ne 0 ]
  top="$(head -n1 "$BATS_TEST_TMPDIR/list" | cut -d/ -f1)"
  run bash -c "tar -xzOf '${tars[-1]}' '$top/.cargo/config.toml'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[source.vendored-sources]"* ]]
}

@test "build_deb container ran without network" {
  grep -E 'docker run .*--network=none.* neon-deps:neon-[0-9a-f]{12} .*--build_deb=1' "$B/logs/neon.log"
}

@test "no deps container is left behind" {
  source "$ROOT/build-all.sh"
  BUILDDIR="$B"
  run docker ps -aq --filter "name=$(deps_container_prefix)"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
