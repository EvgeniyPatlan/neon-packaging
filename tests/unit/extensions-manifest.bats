#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FX="$BATS_TEST_DIRNAME/fixtures/extensions"
  M="$ROOT/common/extensions.yaml"
  # shellcheck source=../../common/versions.sh
  source "$ROOT/common/versions.sh"
  # shellcheck source=../../extensions/lib/manifest.sh
  source "$ROOT/extensions/lib/manifest.sh"
}

@test "ext_validate passes on the real manifest" {
  run ext_validate "$M"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "ext_validate passes on the ok fixture" {
  run ext_validate "$FX/ok.yaml"
  [ "$status" -eq 0 ]
}

# fixture | field the single problem must name
@test "ext_validate: each defect yields exactly one problem naming the field" {
  local pair f field
  for pair in bad-sha:source.sha256 bad-major:pg_majors unknown-depends:depends \
    cycle:depends control-null:skip_create bad-type:type bad-patch:patches \
    test-not-map:test dup-major:pg_majors dup-package:package bad-url:source.url \
    bad-url-dollar:source.url bad-url-newline:source.url no-license:license bad-license:license; do
    f="${pair%%:*}"
    field="${pair##*:}"
    run ext_validate "$FX/$f.yaml"
    [ "$status" -ne 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == "$FX/$f.yaml: "* ]]
    [[ "${lines[0]}" == *"$field"* ]]
  done
}

@test "ext_validate: unquoted and quoted per_major keys both work" {
  run ext_validate "$FX/per-major-keys.yaml"
  [ "$status" -eq 0 ]
  run ext_entry_json "$FX/per-major-keys.yaml" a 14
  [ "$(jq -r .version <<<"$output")" = "0.9" ]
  run ext_entry_json "$FX/per-major-keys.yaml" a 15
  [ "$(jq -r .version <<<"$output")" = "0.95" ]
  run ext_entry_json "$FX/per-major-keys.yaml" a 16
  [ "$(jq -r .version <<<"$output")" = "1.0" ]
}

@test "ext_entry_json merges per_major and drops it" {
  run ext_entry_json "$M" pg_hint_plan 14
  [ "$status" -eq 0 ]
  [ "$(jq -r .version <<<"$output")" = "1.4.1" ]
  [[ "$(jq -r .source.sha256 <<<"$output")" == c3501bec* ]]
  [ "$(jq 'has("per_major")' <<<"$output")" = "false" ]
  run ext_entry_json "$M" pg_hint_plan 17
  [ "$(jq -r .version <<<"$output")" = "1.7.0" ]
}

@test "ext_entry_json is stable (sorted keys)" {
  run ext_entry_json "$M" pgvector 17
  [ "$status" -eq 0 ]
  [ "$(jq -cS . <<<"$output")" = "$output" ]
}

@test "ext_entry_json returns 1 for a major not in pg_majors" {
  run ext_entry_json "$M" online_advisor 16
  [ "$status" -eq 1 ]
}

@test "ext_plan all lists online_advisor with majors 17 only" {
  run ext_plan "$M" all
  [ "$status" -eq 0 ]
  local row
  row="$(grep -P '^online_advisor\t' <<<"$output")"
  [ "$(cut -f3 <<<"$row")" = "17" ]
}

@test "ext_plan columns, defaults and dash for empty" {
  run ext_plan "$M" pg_hint_plan
  [ "$status" -eq 0 ]
  [ "$output" = $'pg_hint_plan\tpg-hint-plan\t14 15 16 17\t-\t0\tpg_hint_plan\t-\t-' ]
  run ext_plan "$M" pgvector
  [ "$output" = $'pgvector\tpgvector\t14 15 16 17\t-\t1\tvector\t-\t-' ]
}

@test "ext_plan orders by depends and closes the selection" {
  run ext_plan "$FX/deps.yaml" all
  [ "$status" -eq 0 ]
  [ "$(cut -f1 <<<"$output" | paste -sd,)" = "a,b" ]
  [ "$(cut -f4 <<<"${lines[1]}")" = "a" ]
  run ext_plan "$FX/deps.yaml" b
  [ "$(cut -f1 <<<"$output" | paste -sd,)" = "a,b" ]
}

@test "ext_plan none prints nothing" {
  run ext_plan "$M" none
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "ext_plan unknown name fails and lists valid names" {
  run ext_plan "$M" nope
  [ "$status" -ne 0 ]
  [[ "$output" == *pgvector* ]]
}

@test "ext_plan on a cycle fails" {
  run ext_plan "$FX/cycle.yaml" all
  [ "$status" -ne 0 ]
}

@test "ext_entry_hashes differ per major and skip unsupported majors" {
  run ext_entry_hashes "$M" all
  [ "$status" -eq 0 ]
  local h14 h17
  h14="$(awk -F'\t' '$1=="pg_hint_plan" && $2==14 {print $3}' <<<"$output")"
  h17="$(awk -F'\t' '$1=="pg_hint_plan" && $2==17 {print $3}' <<<"$output")"
  [[ "$h14" =~ ^[0-9a-f]{64}$ ]]
  [[ "$h17" =~ ^[0-9a-f]{64}$ ]]
  [ "$h14" != "$h17" ]
  if grep -qP '^online_advisor\t16\t' <<<"$output"; then false; fi
  grep -qP '^online_advisor\t17\t' <<<"$output"
}

@test "every public function fails loudly on a missing or invalid manifest" {
  local f
  for f in "$FX/nonexistent.yaml" "$FX/invalid.yaml"; do
    run ext_validate "$f"
    [ "$status" -ne 0 ]
    run ext_plan "$f" all
    [ "$status" -ne 0 ]
    [ -n "$output" ]
    run ext_plan "$f" none
    [ "$status" -ne 0 ]
    run ext_plan "$f" a
    [ "$status" -ne 0 ]
    run ext_entry_json "$f" a 14
    [ "$status" -ne 0 ]
    [ -n "$output" ]
    run ext_entry_hashes "$f" all
    [ "$status" -ne 0 ]
    run ext_pkg_name "$f" a
    [ "$status" -ne 0 ]
  done
}

@test "ext_entry_json return codes: 1 unsupported major, 2 bad manifest, 3 unknown name" {
  run ext_entry_json "$M" online_advisor 16
  [ "$status" -eq 1 ]
  run ext_entry_json "$FX/invalid.yaml" a 14
  [ "$status" -eq 2 ]
  run ext_entry_json "$M" nope 14
  [ "$status" -eq 3 ]
}

@test "ext_entry_hashes does not hash empty output when ext_entry_json fails" {
  ext_entry_json() { return 1; }
  run ext_entry_hashes "$M" pgvector
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "ext_pkg_name applies the default and honours package:" {
  run ext_pkg_name "$M" pg_hint_plan
  [ "$status" -eq 0 ]
  [ "$output" = "pg-hint-plan" ]
  run ext_pkg_name "$FX/dup-package.yaml" b
  [ "$output" = "a" ]
  run ext_pkg_name "$M" nope
  [ "$status" -eq 3 ]
}

@test "a null or empty manifest fails cleanly in every function; extensions: {} is an empty plan" {
  local f
  for f in "$FX/empty.yaml" "$FX/null-extensions.yaml"; do
    run ext_validate "$f"
    [ "$status" -ne 0 ]
    [[ "$output" == *"extensions must be a map"* ]]
    for sel in all none a; do
      run ext_plan "$f" "$sel"
      [ "$status" -ne 0 ]
      [[ "$output" == *"extensions must be a map"* ]]
      [[ "$output" != *"bad array subscript"* ]]
    done
    run ext_entry_hashes "$f" all
    [ "$status" -ne 0 ]
    [[ "$output" != *"bad array subscript"* ]]
  done
  run ext_plan "$FX/no-entries.yaml" all
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run ext_entry_hashes "$FX/no-entries.yaml" all
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run ext_plan "$FX/no-entries.yaml" a
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown extension 'a'"* ]]
  [[ "$output" != *"bad array subscript"* ]]
}

@test "license must name one of the texts in extensions/templates/licenses" {
  run ext_validate "$FX/bad-license.yaml"
  [[ "$output" == *'license: "WTFPL" has no text in extensions/templates/licenses'* ]]
  [[ "$output" == *Apache-2.0*BSD-3-Clause*GPL-3+*MIT*MPL-2.0*PostgreSQL* ]]
  run ext_validate "$FX/no-license.yaml"
  [[ "$output" == *"license: required"* ]]
}

@test "every license text is a DEP-5 License body: indented lines, ' .' for blank ones" {
  local f
  for f in "$ROOT"/extensions/templates/licenses/*; do
    [ -s "$f" ]
    run grep -vnE '^ (\.|.*[^[:space:]].*)$' "$f"
    [ "$status" -eq 1 ]
    run grep -n '^ \.' "$f"
    [ "$status" -eq 0 ]
  done
}
