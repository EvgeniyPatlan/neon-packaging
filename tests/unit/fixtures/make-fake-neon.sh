#!/usr/bin/env bash
# Usage: make-fake-neon.sh DEST
# Builds fake upstreams under DEST:
#   DEST/pg-origin.git  bare "postgres" repo, 3 commits on main
#   DEST/neon-origin    "neon" repo on main: .gitmodules vendor/postgres-v17
#                       url=../postgres.git (non-existent), gitlink -> pg commit #2,
#                       rust-toolchain.toml channel 1.88.0
# Output contract (stdout, KEY=VALUE lines, nothing else; safe to eval):
#   NEON_ORIGIN=<abs path>  PG_ORIGIN=<abs path>  PG_SHA2=<pg commit #2 sha>
#   NEON_HEAD=<neon HEAD sha>  NEON_TOTAL=<neon commit count>
set -euo pipefail
DEST="${1:?usage: make-fake-neon.sh DEST}"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"
g() { git -c init.defaultBranch=main "$@"; }

g init -q "$DEST/pg-work"
PG_SHA2=""
for i in 1 2 3; do
  echo "pg $i" >"$DEST/pg-work/f"
  g -C "$DEST/pg-work" add f
  g -C "$DEST/pg-work" commit -q -m "pg $i"
  if [[ $i -eq 2 ]]; then PG_SHA2="$(g -C "$DEST/pg-work" rev-parse HEAD)"; fi
done
g clone -q --bare "$DEST/pg-work" "$DEST/pg-origin.git"
rm -rf "$DEST/pg-work"

N="$DEST/neon-origin"
g init -q "$N"
printf '[toolchain]\nchannel = "1.88.0"\n' >"$N/rust-toolchain.toml"
printf '[submodule "vendor/postgres-v17"]\n\tpath = vendor/postgres-v17\n\turl = ../postgres.git\n' >"$N/.gitmodules"
g -C "$N" add .
g -C "$N" update-index --add --cacheinfo "160000,$PG_SHA2,vendor/postgres-v17"
g -C "$N" commit -q -m "neon 1"
echo second >"$N/README"
g -C "$N" add README
g -C "$N" commit -q -m "neon 2"

printf 'NEON_ORIGIN=%s\nPG_ORIGIN=%s\nPG_SHA2=%s\nNEON_HEAD=%s\nNEON_TOTAL=%s\n' \
  "$N" "$DEST/pg-origin.git" "$PG_SHA2" \
  "$(g -C "$N" rev-parse HEAD)" "$(g -C "$N" rev-list --count HEAD)"
