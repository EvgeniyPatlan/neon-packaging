#!/usr/bin/env bash
# Host side of the @@CASE@@ protocol (see tests/lib/case-emit.sh), shared by
# the verification level scripts. Needs tests/lib/junit.sh sourced and
# LOG_DIR set to a writable directory.

# run_group GROUP EXPECTED CMD... -> runs CMD, feeds each @@CASE@@ line to
# junit_case. EXPECTED is a newline-separated list of case names the group
# must report. A non-zero exit, or an expected case that never showed up
# (truncated or crashed container), is recorded as a failure.
run_group() {
  local group="$1" expected="$2" log="$LOG_DIR/$1.log" rc=0 marker name status msg want
  local reported=$'\n' tab=$'\t'
  shift 2
  "$@" >"$log" 2>&1 || rc=$?
  cat "$log" >&2
  while IFS="$tab" read -r marker name status msg; do
    [[ "$marker" == "@@CASE@@" ]] || continue
    msg="$(printf '%s' "$msg" | tr '\036' '\n')"
    junit_case "$name" "$status" "$msg"
    reported+="$name"$'\n'
  done <"$log"
  while IFS= read -r want; do
    [[ -n "$want" && "$reported" != *$'\n'"$want"$'\n'* ]] || continue
    junit_case "$want" fail "not reported: container for $group exited $rc: $(tail -n 20 "$log")"
  done <<<"$expected"
  if ((rc != 0)); then
    junit_case "container:$group" fail "container exited $rc: $(tail -n 20 "$log")"
  fi
}
