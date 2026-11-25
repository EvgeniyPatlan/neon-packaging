#!/usr/bin/env bash
# Container side of the @@CASE@@ protocol, shared by the in-container
# verification scripts. Result lines go to stdout as
# "@@CASE@@<TAB>name<TAB>status<TAB>message"; newlines in the message are
# encoded as \036 and only its last 30 lines are kept.

# emit NAME STATUS [MESSAGE]
emit() {
  local msg="${3:-}" tab=$'\t'
  msg="$(printf '%s' "$msg" | tail -n 30 | tr '\n' '\036')"
  printf '@@CASE@@%s%s%s%s%s%s\n' "$tab" "$1" "$tab" "$2" "$tab" "$msg"
}

# setup_repo -> apt source for the flat local repo, apt-get update
setup_repo() {
  echo "deb [trusted=yes] file:/repo ./" >/etc/apt/sources.list.d/neon-local.list
  # the flat repo only has Packages.gz; skip probing the other compressions
  echo 'Acquire::CompressionTypes::Order { "gz"; };' >/etc/apt/apt.conf.d/99neon-local
  apt-get update -qq >/dev/null
}
