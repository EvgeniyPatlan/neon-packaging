# make_neon_fixture DIR -> a tiny local git repo with branches main, other and
# one named after the default NEON_BRANCH in common/versions.sh (exported as
# FIXTURE_DEFAULT_BRANCH); exports NEON_REPO so build-all.sh resolves refs
# without the network.
make_neon_fixture() {
  local d="$1"
  FIXTURE_DEFAULT_BRANCH="$(env -u NEON_BRANCH bash -c 'source "$1" && printf "%s" "$NEON_BRANCH"' _ \
    "$BATS_TEST_DIRNAME/../../common/versions.sh")"
  git init -q -b main "$d"
  fixture_commit "$d" one
  git -C "$d" branch other
  git -C "$d" branch "$FIXTURE_DEFAULT_BRANCH"
  export NEON_REPO="$d" FIXTURE_DEFAULT_BRANCH
}

fixture_commit() {
  git -C "$1" -c user.name=fixture -c user.email=fixture@example.invalid \
    commit -q --allow-empty -m "$2"
}

# advance_fixture DIR BRANCH -> new commit on BRANCH
advance_fixture() {
  git -C "$1" checkout -q "$2"
  fixture_commit "$1" "advance $RANDOM"
  git -C "$1" checkout -q main
}
