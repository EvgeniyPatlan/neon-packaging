#!/usr/bin/env bash
# Case names and port plan of verification level 2, shared by the host
# script (tests/level2-stack.sh) and the container script
# (tests/lib/level2-container.sh).

# Steps run per major, in order; each is reported as case "vNN:<step>".
LEVEL2_STEPS=(tenant-create endpoint-create endpoint-start write branch
  branch-endpoint-create branch-endpoint-start branch-read restart-read
  vm-check endpoint-stop)

# expected_cases MAJORS -> every case name a full run reports, one per line
expected_cases() {
  local nn s
  printf '%s\n' install stack:init stack:start
  for nn in $1; do
    for s in "${LEVEL2_STEPS[@]}"; do echo "v$nn:$s"; done
  done
  echo stack:stop
}

# level2_ports NN -> "pg http internal br_pg br_http br_internal" for the
# endpoints ep-NN and ep-br-NN. 55000 + NN*10 keeps every major in its own
# block, clear of neon_local's defaults (storage controller 1234/1235,
# safekeeper 5454/7676, pageserver 64000/9898/51051, broker 50051, endpoints
# from 55432 when no port is given).
level2_ports() {
  local b=$((55000 + $1 * 10))
  echo "$b $((b + 1)) $((b + 2)) $((b + 5)) $((b + 6)) $((b + 7))"
}
