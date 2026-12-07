# make_neon_fixture DIR -> a tiny local git repo with branches main, pg18-pg19 (the default NEON_BRANCH) and other;
# exports NEON_REPO so build-all.sh resolves refs without the network.
make_neon_fixture() {
  local d="$1"
  git init -q -b main "$d"
  fixture_commit "$d" one
  git -C "$d" branch other
  git -C "$d" branch pg18-pg19
  export NEON_REPO="$d"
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
