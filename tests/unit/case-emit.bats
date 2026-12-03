#!/usr/bin/env bats
# Pure helpers of tests/lib/case-emit.sh (no docker).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "apt config retries downloads and bounds timeouts" {
  source "$ROOT/tests/lib/case-emit.sh"
  run apt_conf_neon
  [[ "$output" == *'Acquire::CompressionTypes::Order { "gz"; };'* ]]
  [[ "$output" == *'Acquire::Retries "5";'* ]]
  [[ "$output" == *'Acquire::http::Timeout "30";'* ]]
  [[ "$output" == *'Acquire::https::Timeout "30";'* ]]
}
