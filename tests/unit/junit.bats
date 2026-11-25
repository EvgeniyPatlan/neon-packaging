#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=../../tests/lib/junit.sh
  source "$ROOT/tests/lib/junit.sh"
  T="$(mktemp -d "${TMPDIR:-/tmp}/junit.XXXXXX")"
}

teardown() { rm -rf "$T"; }

@test "junit_end writes a suite with correct counts" {
  junit_begin demo
  junit_case a pass
  junit_case b fail "broke"
  junit_case c skip "not applicable"
  junit_case d pass
  run junit_end "$T/out.xml"
  [ "$status" -eq 1 ]
  grep -q '<testsuite name="demo" tests="4" failures="1" skipped="1"' "$T/out.xml"
  [ "$(grep -c '<testcase ' "$T/out.xml")" -eq 4 ]
  grep -q '<failure message="broke"' "$T/out.xml"
  grep -q '<skipped message="not applicable"' "$T/out.xml"
}

@test "junit_end returns 0 when nothing failed and creates the directory" {
  junit_begin demo
  junit_case a pass
  junit_case b skip
  junit_end "$T/sub/dir/out.xml"
  [ -f "$T/sub/dir/out.xml" ]
}

@test "xml special characters are escaped in names and messages" {
  junit_begin demo
  junit_case 'a<b&"c' fail 'x < y & "z" > w'
  junit_end "$T/out.xml" || true
  if grep -q 'a<b' "$T/out.xml"; then false; fi
  grep -q 'name="a&lt;b&amp;&quot;c"' "$T/out.xml"
  grep -q 'message="x &lt; y &amp; &quot;z&quot; &gt; w"' "$T/out.xml"
}

@test "multi-line messages stay valid and keep their text" {
  junit_begin demo
  junit_case a fail $'line1\nline2 <tag>'
  junit_end "$T/out.xml" || true
  grep -q 'line2 &lt;tag&gt;' "$T/out.xml"
}

@test "an unknown status is rejected" {
  junit_begin demo
  run junit_case a maybe
  [ "$status" -ne 0 ]
}

@test "a second suite does not inherit counts from the first" {
  junit_begin one
  junit_case a fail
  junit_end "$T/one.xml" || true
  junit_begin two
  junit_case b pass
  junit_end "$T/two.xml"
  grep -q 'tests="1" failures="0"' "$T/two.xml"
}
