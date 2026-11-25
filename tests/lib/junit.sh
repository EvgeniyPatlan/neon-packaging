#!/usr/bin/env bash
# Minimal JUnit XML writer. Source it, then:
#   junit_begin SUITE
#   junit_case NAME pass|fail|skip [MESSAGE]
#   junit_end FILE        # writes FILE; returns 1 if any case failed
# Messages and names are XML-escaped.

# junit_escape TEXT -> XML-escaped TEXT (control characters other than
# tab/newline are dropped, they are not valid in XML 1.0)
junit_escape() {
  # sed, not ${var//&/..}: bash 5.2 treats & in a replacement as the match
  printf '%s' "$1" | tr -d '\000-\010\013\014\016-\037' |
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

# junit_attr TEXT -> escaped for an attribute value (newlines become &#10;)
junit_attr() {
  junit_escape "$1" | sed -z 's/\n/\&#10;/g'
}

junit_begin() {
  JUNIT_SUITE="$1"
  JUNIT_BODY=""
  JUNIT_TESTS=0 JUNIT_FAILURES=0 JUNIT_SKIPPED=0
}

junit_case() {
  local name status="$2" msg="${3:-}" open attr
  name="$(junit_attr "$1")"
  open="    <testcase classname=\"$(junit_attr "$JUNIT_SUITE")\" name=\"$name\""
  attr="$(junit_attr "$msg")"
  case "$status" in
    pass) JUNIT_BODY+="$open/>"$'\n' ;;
    fail)
      JUNIT_FAILURES=$((JUNIT_FAILURES + 1))
      JUNIT_BODY+="$open>"$'\n'"      <failure message=\"$attr\">$(junit_escape "$msg")</failure>"$'\n'"    </testcase>"$'\n'
      ;;
    skip)
      JUNIT_SKIPPED=$((JUNIT_SKIPPED + 1))
      JUNIT_BODY+="$open>"$'\n'"      <skipped message=\"$attr\"/>"$'\n'"    </testcase>"$'\n'
      ;;
    *) echo "junit_case: status must be pass, fail or skip: $status" >&2; return 2 ;;
  esac
  JUNIT_TESTS=$((JUNIT_TESTS + 1))
}

junit_end() {
  local file="$1"
  mkdir -p "$(dirname "$file")"
  {
    printf '<?xml version="1.0" encoding="UTF-8"?>\n'
    printf '<testsuite name="%s" tests="%d" failures="%d" skipped="%d">\n' \
      "$(junit_attr "$JUNIT_SUITE")" "$JUNIT_TESTS" "$JUNIT_FAILURES" "$JUNIT_SKIPPED"
    printf '%s' "$JUNIT_BODY"
    printf '</testsuite>\n'
  } >"$file"
  ((JUNIT_FAILURES == 0))
}
