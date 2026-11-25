#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  # shellcheck source=../../common/common-functions.sh
  source "$ROOT/common/common-functions.sh"
  T="$(mktemp -d "${TMPDIR:-/tmp}/co.XXXXXX")"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  # modern git blocks file:// submodule clones; allow in tests only
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always
  eval "$("$BATS_TEST_DIRNAME/fixtures/make-fake-neon.sh" "$T/fake")"
  mkdir -p "$T/src"
}

teardown() { rm -rf "$T"; }

@test "checkout_neon sets NEON_SRC NEON_SHA NEON_COUNT" {
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  [ "$NEON_SRC" = "$T/src/neon" ]
  [ "$NEON_SHA" = "$NEON_HEAD" ]
  [ "$NEON_COUNT" = "$NEON_TOTAL" ]
}

@test "checkout_neon picks up new commits on second call" {
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  echo x >"$NEON_ORIGIN/new"
  git -C "$NEON_ORIGIN" add new
  git -C "$NEON_ORIGIN" commit -q -m third
  new="$(git -C "$NEON_ORIGIN" rev-parse HEAD)"
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  [ "$NEON_SHA" = "$new" ]
  [ "$NEON_COUNT" = "$((NEON_TOTAL + 1))" ]
}

@test "checkout_neon refuses existing checkout with a different origin" {
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  run checkout_neon "$T/src" "$T/other.git" main
  [ "$status" -ne 0 ]
  [[ "$output" == *"$T/other.git"* ]]
  [[ "$output" == *"$NEON_ORIGIN"* ]]
}

@test "init_pg_submodule overrides url and checks out the gitlink sha" {
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  sha="$(init_pg_submodule "$NEON_SRC" 17 "file://$PG_ORIGIN" 2>/dev/null)"
  [ "$sha" = "$PG_SHA2" ]
  [ "$(git -C "$NEON_SRC/vendor/postgres-v17" rev-parse HEAD)" = "$PG_SHA2" ]
}

@test "init_pg_submodule fails naming sha and url when commit is missing" {
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  git init -q --bare "$T/empty.git"
  run init_pg_submodule "$NEON_SRC" 17 "file://$T/empty.git"
  [ "$status" -ne 0 ]
  [[ "$output" == *"$PG_SHA2"* ]]
  [[ "$output" == *"file://$T/empty.git"* ]]
}

@test "check_rust_version passes on match" {
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  run check_rust_version "$NEON_SRC" 1.88.0
  [ "$status" -eq 0 ]
}

@test "check_rust_version dies with code 3 naming both versions" {
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  printf '[toolchain]\nchannel = "1.90.0"\n' >"$NEON_SRC/rust-toolchain.toml"
  run check_rust_version "$NEON_SRC" 1.88.0
  [ "$status" -eq 3 ]
  [[ "$output" == *"1.90.0"* && "$output" == *"1.88.0"* ]]
}

@test "check_rust_version dies with code 3 when file or channel missing" {
  mkdir -p "$T/n"
  run check_rust_version "$T/n" 1.88.0
  [ "$status" -eq 3 ]
  printf '[toolchain]\n' >"$T/n/rust-toolchain.toml"
  run check_rust_version "$T/n" 1.88.0
  [ "$status" -eq 3 ]
}

@test "init_pg_submodule fallback fetches an unreachable gitlink sha from the override url" {
  git clone -q "$PG_ORIGIN" "$T/pgw"
  git -C "$T/pgw" checkout -q -b side
  echo side >"$T/pgw/s"
  git -C "$T/pgw" add s
  git -C "$T/pgw" commit -q -m side
  side="$(git -C "$T/pgw" rev-parse HEAD)"
  git -C "$T/pgw" push -q origin side
  git -C "$PG_ORIGIN" branch -q -D side
  git -C "$PG_ORIGIN" config uploadpack.allowAnySHA1InWant true
  git -C "$NEON_ORIGIN" update-index --cacheinfo "160000,$side,vendor/postgres-v17"
  git -C "$NEON_ORIGIN" commit -q -m "bump pg to side"
  checkout_neon "$T/src" "$NEON_ORIGIN" main 2>/dev/null
  sha="$(init_pg_submodule "$NEON_SRC" 17 "file://$PG_ORIGIN" 2>/dev/null)"
  [ "$sha" = "$side" ]
  [ "$(git -C "$NEON_SRC/vendor/postgres-v17" rev-parse HEAD)" = "$side" ]
}

@test "checkout_neon with a sha builds that commit even after the branch moved" {
  old="$(git -C "$NEON_ORIGIN" rev-parse HEAD)"
  echo x >"$NEON_ORIGIN/new"
  git -C "$NEON_ORIGIN" add new
  git -C "$NEON_ORIGIN" commit -q -m moved
  [ "$(git -C "$NEON_ORIGIN" rev-parse HEAD)" != "$old" ]
  checkout_neon "$T/src" "$NEON_ORIGIN" main "$old" 2>/dev/null
  [ "$NEON_SHA" = "$old" ]
  [ "$NEON_COUNT" = "$NEON_TOTAL" ]
  # a second call on the existing checkout also stays on the sha
  checkout_neon "$T/src" "$NEON_ORIGIN" main "$old" 2>/dev/null
  [ "$NEON_SHA" = "$old" ]
}

@test "checkout_neon with a sha the origin lacks fails naming the sha" {
  run checkout_neon "$T/src" "$NEON_ORIGIN" main 0123456789abcdef0123456789abcdef01234567
  [ "$status" -ne 0 ]
  [[ "$output" == *0123456789abcdef0123456789abcdef01234567* ]]
}

@test "checkout_neon falls back to the branch when the server refuses a sha fetch" {
  git() {
    if [[ "$*" == *"fetch -q origin $NEON_HEAD" ]]; then touch "$T/refused"; return 1; fi
    command git "$@"
  }
  checkout_neon "$T/src" "$NEON_ORIGIN" main "$NEON_HEAD" 2>/dev/null
  [ -e "$T/refused" ]
  [ "$NEON_SHA" = "$NEON_HEAD" ]
}

@test "fetch_commit failure message includes the git fetch errors" {
  git init -q "$T/s"
  run fetch_commit "$T/s" 0123456789abcdef0123456789abcdef01234567 main "$T/nowhere"
  [ "$status" -ne 0 ]
  [[ "$output" == *"fetch by sha failed: "*nowhere* || "$output" == *"fetch by sha failed: "*fatal* ]]
}

@test "record_neon_ref stores both the branch name and the exact sha" {
  record_neon_ref "$T/p.properties" release/x "$NEON_HEAD"
  [ "$(prop_get "$T/p.properties" NEON_REF)" = release/x ]
  [ "$(prop_get "$T/p.properties" NEON_SHA)" = "$NEON_HEAD" ]
}
