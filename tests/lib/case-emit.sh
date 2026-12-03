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

# apt_conf_neon -> apt.conf lines for the test containers: gz-only index
# (the flat repo only has Packages.gz), download retries, bounded timeouts
apt_conf_neon() {
  cat <<'CONF'
Acquire::CompressionTypes::Order { "gz"; };
Acquire::Retries "5";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
CONF
}

# setup_repo -> apt source for the flat local repo, apt-get update (up to 3
# attempts, 10 s apart: Acquire::Retries does not cover a failed index lookup)
setup_repo() {
  local attempt
  echo "deb [trusted=yes] file:/repo ./" >/etc/apt/sources.list.d/neon-local.list
  apt_conf_neon >/etc/apt/apt.conf.d/99neon-local
  for attempt in 1 2 3; do
    apt-get update -qq >/dev/null && return 0
    [ "$attempt" -lt 3 ] && sleep 10
  done
  return 1
}
