#!/usr/bin/env bash
# Runs INSIDE the container started by tests/level2-stack.sh (fresh
# $DEBIAN_IMAGE, as root). Installs neon-local-tools and the neon extension
# per major from /repo, then drives a neon_local stack as user "tester":
# init, start, per major a tenant + endpoint + 1000 rows + branch + branch
# endpoint that must see the rows + a restart of the endpoint that must
# read them back + a visibility-map check across another restart, then stop. Results go to stdout in the
# @@CASE@@ protocol (tests/lib/case-emit.sh).
# Mounts: /repo (apt repo, ro), /tests (ro), /logs (rw: .neon/**/*.log is
# copied here when anything failed, then chowned to HOST_UID:HOST_GID).
# Env: MAJORS (space separated), HOST_UID, HOST_GID.
set -uo pipefail

LEVEL2_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/case-emit.sh
source "$LEVEL2_LIB/case-emit.sh"
# shellcheck source=tests/lib/level2-cases.sh
source "$LEVEL2_LIB/level2-cases.sh"

export DEBIAN_FRONTEND=noninteractive
TESTER=tester
NEON_HOME="/home/$TESTER/.neon"
NEON_BIN=/opt/neon/bin
PG_DISTRIB=/opt/neon
# Stack processes (as /proc/PID/comm shows them, truncated to 15 chars)
STACK_COMMS="pageserver safekeeper storage_broker storage_control endpoint_storag compute_ctl postgres"

# Step chain state: CHAIN_FAILED names the first failed step of the current
# chain (later steps are skipped), ANY_FAILED triggers the log copy.
CHAIN_FAILED=""
ANY_FAILED=0
STEP_OUT=""

# step NAME CMD... -> runs CMD unless the chain already failed, emits the
# case, keeps CMD's output in STEP_OUT. Always returns 0; callers look at
# CHAIN_FAILED.
step() {
  local name="$1" rc=0
  shift
  if [[ -n "$CHAIN_FAILED" ]]; then
    emit "$name" skip "not run: after $CHAIN_FAILED failed"
    return 0
  fi
  STEP_OUT="$("$@" 2>&1)" || rc=$?
  printf '%s\n' "--- $name (exit $rc)" "$STEP_OUT"
  if ((rc == 0)); then
    emit "$name" pass
  else
    emit "$name" fail "exit $rc: $STEP_OUT"
    CHAIN_FAILED="$name"
    ANY_FAILED=1
  fi
  return 0
}

# collect_logs SRC DEST -> copies SRC/**/*.log to DEST keeping relative
# paths; chowns DEST to HOST_UID:HOST_GID when set.
collect_logs() {
  local src="$1" dest="$2"
  if [[ -d "$src" ]]; then
    (cd "$src" && find . -type f -name '*.log' -exec cp --parents {} "$dest/" \;)
  else
    echo "no neon repo dir at $src (the stack never initialised)" >"$dest/README"
  fi
  [[ -z "${HOST_UID:-}" ]] || chown -R "$HOST_UID:${HOST_GID:-$HOST_UID}" "$dest"
}

as_tester() { runuser -u "$TESTER" -- "$@"; }

nl() {
  as_tester env POSTGRES_DISTRIB_DIR="$PG_DISTRIB" NEON_REPO_DIR="$NEON_HOME" \
    "$NEON_BIN/neon_local" "$@"
}

# sql NN PORT QUERY -> unaligned tuples-only result
sql() {
  as_tester "/opt/neon/v$1/bin/psql" -X -A -t -v ON_ERROR_STOP=1 \
    -h 127.0.0.1 -p "$2" -U cloud_admin -d postgres -c "$3"
}

# write_rows NN PORT -> creates t(x int) with 1000 rows, prints the flush LSN
write_rows() {
  sql "$1" "$2" "CREATE TABLE t(x int); INSERT INTO t SELECT g FROM generate_series(1, 1000) g;" >/dev/null &&
    sql "$1" "$2" "SELECT pg_current_wal_flush_lsn()"
}

# count_is NN PORT WANT -> fails unless SELECT count(*) FROM t = WANT
count_is() {
  local got
  got="$(sql "$1" "$2" "SELECT count(*) FROM t")" || return 1
  [[ "$got" == "$3" ]] || { echo "count(*) = '$got', want $3"; return 1; }
}

# restart_read NN PORT -> checkpoints ep-NN, restarts it and checks that the
# rows come back (the new compute reads its pages from the pageserver)
restart_read() {
  sql "$1" "$2" "CHECKPOINT" >/dev/null &&
    nl endpoint stop "ep-$1" &&
    nl endpoint start "ep-$1" &&
    count_is "$1" "$2" 1000
}

# vm_check NN PORT -> builds vm_t (10000 rows, every 10th deleted, scanned
# twice, VACUUM FREEZE), records pg_visibility_map_summary, restarts ep-NN
# (a fresh compute reads the pages back from the pageserver) and checks that
# the summary is unchanged with all_visible > 0 and that pg_check_visible and
# pg_check_frozen find nothing
vm_check() {
  local nn="$1" port="$2" before after av bad what
  sql "$nn" "$port" "CREATE EXTENSION IF NOT EXISTS pg_visibility" >/dev/null &&
    sql "$nn" "$port" "CREATE TABLE vm_t(x int); INSERT INTO vm_t SELECT g FROM generate_series(1, 10000) g; DELETE FROM vm_t WHERE x % 10 = 0" >/dev/null &&
    sql "$nn" "$port" "SELECT count(*) FROM vm_t" >/dev/null &&
    sql "$nn" "$port" "SELECT count(*) FROM vm_t" >/dev/null &&
    sql "$nn" "$port" "VACUUM (FREEZE) vm_t" >/dev/null || return 1
  before="$(sql "$nn" "$port" "SELECT all_visible, all_frozen FROM pg_visibility_map_summary('vm_t')")" || return 1
  av="${before%%|*}"
  [[ "$av" =~ ^[0-9]+$ && "$av" -gt 0 ]] || { echo "all_visible = '$av' before the restart, want > 0"; return 1; }
  sql "$nn" "$port" "CHECKPOINT" >/dev/null &&
    nl endpoint stop "ep-$nn" &&
    nl endpoint start "ep-$nn" || return 1
  after="$(sql "$nn" "$port" "SELECT all_visible, all_frozen FROM pg_visibility_map_summary('vm_t')")" || return 1
  [[ "$after" == "$before" ]] || { echo "pg_visibility_map_summary changed across the restart: '$before' -> '$after'"; return 1; }
  for what in visible frozen; do
    bad="$(sql "$nn" "$port" "SELECT count(*) FROM pg_check_$what('vm_t')")" || return 1
    [[ "$bad" == 0 ]] || { echo "pg_check_$what returned $bad rows, want 0"; return 1; }
  done
}

stop_endpoints() { nl endpoint stop "ep-$1" && nl endpoint stop "ep-br-$1"; }

# leftover_procs -> comm names of stack processes still alive
leftover_procs() {
  local f comm
  for f in /proc/[0-9]*/comm; do
    comm="$(cat "$f" 2>/dev/null)" || continue
    [[ " $STACK_COMMS " != *" $comm "* ]] || echo "$comm"
  done
}

# stop_stack -> neon_local stop (which only prints errors), then wait up to
# 30 s for every stack process to be gone
stop_stack() {
  local tries=30 left
  nl stop || return 1
  while ((tries--)); do
    left="$(leftover_procs)"
    [[ -n "$left" ]] || return 0
    sleep 1
  done
  echo "still running after neon_local stop: $(echo "$left" | sort | uniq -c | tr '\n' ' ')"
  return 1
}

install_pkgs() {
  local pkgs=(neon-local-tools) nn
  for nn in $MAJORS; do pkgs+=("neon-postgresql-$nn-neon"); done
  setup_repo && apt-get install -y --no-install-recommends "${pkgs[@]}" &&
    useradd -m "$TESTER"
}

# run_major NN STACK_FAILED
run_major() {
  local nn="$1" ports lsn
  read -r -a ports <<<"$(level2_ports "$nn")"
  CHAIN_FAILED="$2"
  step "v$nn:tenant-create" nl tenant create --pg-version "$nn" --set-default
  step "v$nn:endpoint-create" nl endpoint create "ep-$nn" --pg-version "$nn" \
    --pg-port "${ports[0]}" --external-http-port "${ports[1]}" --internal-http-port "${ports[2]}"
  step "v$nn:endpoint-start" nl endpoint start "ep-$nn"
  step "v$nn:write" write_rows "$nn" "${ports[0]}"
  lsn="$(tail -n 1 <<<"$STEP_OUT")"
  # branch at the flush LSN of the insert: the pageserver waits for that WAL
  # instead of branching at whatever it has ingested so far
  step "v$nn:branch" nl timeline branch --branch-name "br-$nn" --ancestor-start-lsn "$lsn"
  step "v$nn:branch-endpoint-create" nl endpoint create "ep-br-$nn" --branch-name "br-$nn" \
    --pg-version "$nn" --pg-port "${ports[3]}" --external-http-port "${ports[4]}" \
    --internal-http-port "${ports[5]}"
  step "v$nn:branch-endpoint-start" nl endpoint start "ep-br-$nn"
  step "v$nn:branch-read" count_is "$nn" "${ports[3]}" 1000
  step "v$nn:restart-read" restart_read "$nn" "${ports[0]}"
  step "v$nn:vm-check" vm_check "$nn" "${ports[0]}"
  if [[ -n "$CHAIN_FAILED" && -z "$2" ]]; then
    # best effort, so a broken major does not keep computes running
    nl endpoint stop "ep-$nn" >/dev/null 2>&1
    nl endpoint stop "ep-br-$nn" >/dev/null 2>&1
  fi
  step "v$nn:endpoint-stop" stop_endpoints "$nn"
}

main() {
  local nn stack_failed
  step install install_pkgs
  step stack:init nl init
  step stack:start nl start --start-timeout 60s
  stack_failed="$CHAIN_FAILED"
  for nn in $MAJORS; do run_major "$nn" "$stack_failed"; done
  # stop whatever was started, even when a major failed
  CHAIN_FAILED="$stack_failed"
  step stack:stop stop_stack
  if ((ANY_FAILED)); then collect_logs "$NEON_HOME" /logs; fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
