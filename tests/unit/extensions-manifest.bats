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
    bad-url-dollar:source.url bad-url-newline:source.url no-license:license bad-license:license \
    no-copyright:copyright empty-copyright:copyright blank-copyright:copyright \
    email-copyright:copyright string-copyright:copyright bad-arch:arch \
    bad-control:control bad-preload:test.preload \
    cmake-args-on-pgxs:cmake_args bad-cmake-args-charset:cmake_args bad-build-jobs-0:build_jobs \
    bad-build-jobs-65:build_jobs bad-control-list-empty:control bad-control-list-dup:control \
    bad-control-list-item:control per-major-bad-field:per_major.17.make_args bad-per-major-control:per_major.19.control \
    bad-per-major-build-depends:per_major.19.build_depends \
    bad-copyright-extra-license:copyright_extra bad-copyright-extra-files:copyright_extra \
    bad-copyright-extra-extra-key:copyright_extra bad-source-fallback-sha:source.fallback.sha256 \
    bad-per-major-source-fallback-url:per_major.17.source.fallback.url \
    bad-source-fallback-extra-key:source.fallback.mirror; do
    f="${pair%%:*}"
    field="${pair##*:}"
    run ext_validate "$FX/$f.yaml"
    [ "$status" -ne 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == "$FX/$f.yaml: "* ]]
    [[ "${lines[0]}" == *"$field"* ]]
  done
}

@test "ext_validate: type meson is not supported" {
  run ext_validate "$FX/bad-type.yaml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not supported"* ]]
}

@test "ext_validate: per-type field misuse names the required type" {
  run ext_validate "$FX/cmake-args-on-pgxs.yaml"
  [[ "$output" == *"a: cmake_args requires type cmake"* ]]
}

@test "ext_validate: multi-type fixture is valid" {
  run ext_validate "$FX/good-multitype.yaml"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "ext_plan joins a control list with commas in column 6" {
  run ext_plan "$FX/good-multitype.yaml" h3
  [ "$status" -eq 0 ]
  [ "$(cut -f6 <<<"${lines[0]}")" = "h3,h3_postgis" ]
}

@test "ext_entry_json shows the per_major cmake_args for 14 and the base for 15" {
  run ext_entry_json "$FX/good-multitype.yaml" h3 14
  [ "$(jq -r .cmake_args <<<"$output")" = "-DCMAKE_C_FLAGS=-Wno-error=int-conversion" ]
  run ext_entry_json "$FX/good-multitype.yaml" h3 15
  [[ "$(jq -r .cmake_args <<<"$output")" == *'$(CURDIR)/h3-lib'* ]]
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
  run ext_entry_json "$M" pg_hint_plan 18
  [ "$(jq -r .version <<<"$output")" = "1.8.0" ]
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

@test "ext_plan all lists online_advisor with majors 17 and 18 only (19 is a known gap)" {
  run ext_plan "$M" all
  [ "$status" -eq 0 ]
  local row
  row="$(grep -P '^online_advisor\t' <<<"$output")"
  [ "$(cut -f3 <<<"$row")" = "17 18" ]
}

@test "ext_plan columns, defaults and dash for empty" {
  run ext_plan "$M" pg_hint_plan
  [ "$status" -eq 0 ]
  [ "$output" = $'pg_hint_plan\tpg-hint-plan\t14 15 16 17 18 19\t-\t0\tpg_hint_plan\t-\t-\t-' ]
  run ext_plan "$M" pgvector
  [ "$output" = $'pgvector\tpgvector\t14 15 16 17 18 19\t-\t1\tvector\t-\t-\t-' ]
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
  grep -qP '^online_advisor\t18\t' <<<"$output"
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

@test "the real manifest plans the 23 batch (a) extensions, postgis, h3-pg, pgrouting and rdkit; must_have is exactly the five" {
  run ext_plan "$M" all
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 27 ]
  [ "$(awk -F'\t' '$5 == 1 { print $1 }' <<<"$output" | LC_ALL=C sort | paste -sd,)" = "pg_cron,pg_partman,pgaudit,pgvector,postgis" ]
  # pgauditlogtofile comes after the pgaudit it depends on
  [ "$(grep -nP '^pgaudit\t' <<<"$output" | cut -d: -f1)" -lt "$(grep -nP '^pgauditlogtofile\t' <<<"$output" | cut -d: -f1)" ]
  run ext_entry_hashes "$M" all
  # 26 x 5 majors + online_advisor on 17 and 18 + 24 entries on 19 (all but rdkit, pg_hashids and online_advisor)
  [ "${#lines[@]}" -eq 156 ]
}

@test "the real manifest: postgis is one autotools package with seven controls (four on 19), 3.3.3 on 14-16, 3.5.0 on 17, 3.6.4 on 18, 3.7.0 on 19" {
  local nn bd
  run ext_plan "$M" all
  [ "$(awk -F'\t' '$1 == "postgis" { print $2 "|" $3 "|" $6 "|" $9 }' <<<"$output")" = \
    "postgis|14 15 16 17 18 19|postgis,postgis_raster,postgis_topology,postgis_sfcgal,postgis_tiger_geocoder,address_standardizer,address_standardizer_data_us|postgis_tiger_geocoder:14,15,16,17,18;address_standardizer:14,15,16,17,18;address_standardizer_data_us:14,15,16,17,18" ]
  # 3.7.0 moved address_standardizer and tiger_geocoder out of the tree: four controls on 19
  run ext_entry_json "$M" postgis 19
  [ "$(jq -r '.control | join(",")' <<<"$output")" = "postgis,postgis_raster,postgis_topology,postgis_sfcgal" ]
  run ext_entry_json "$M" postgis 18
  [ "$(jq -r '.control | length' <<<"$output")" = 7 ]
  for nn in 14 15 16; do
    run ext_entry_json "$M" postgis "$nn"
    [ "$(jq -r '.version + " " + .source.url' <<<"$output")" = "3.3.3 https://download.osgeo.org/postgis/source/postgis-3.3.3.tar.gz" ]
    [ "$(jq -r '.patches | join(",")' <<<"$output")" = "overrides/postgis/patches/postgis-3.3-restore-script-executable.patch" ]
    [ "$(jq -r .configure_args <<<"$output")" = "--with-sfcgal=/usr/bin/sfcgal-config LDFLAGS=-Wl,-z,relro,-rpath,/opt/neon/v$nn/lib" ]
  done
  run ext_entry_json "$M" postgis 17
  [ "$(jq -r '.version + " " + .source.url' <<<"$output")" = "3.5.0 https://download.osgeo.org/postgis/source/postgis-3.5.0.tar.gz" ]
  [ "$(jq -r '.patches // [] | length' <<<"$output")" = 0 ]
  [ "$(jq -r '[.type, .autogen, .trusted, .license, .configure_args] | join(" ")' <<<"$output")" = \
    "autotools true true GPL-2+ --with-sfcgal=/usr/bin/sfcgal-config LDFLAGS=-Wl,-z,relro,-rpath,/opt/neon/v17/lib" ]
  # autoconf, automake, libtool and pkg-config come from autogen: true; libxml2-dev from -dev
  bd="$(jq -r '.build_depends[]' <<<"$output")"
  grep -qx libsfcgal-dev <<<"$bd"
  run grep -xE 'autoconf|automake|libtool|pkg-config|libxml2-dev|libcgal-dev' <<<"$bd"
  [ "$status" -eq 1 ]
}

@test "the real manifest: h3-pg builds offline against the h3 extra source; pgrouting 3.4.2 (patched) on 14-16, 3.6.2 on 17 and 18" {
  local nn
  run ext_plan "$M" all
  [ "$status" -eq 0 ]
  [ "$(awk -F'\t' '$1 == "h3-pg" { print $2 "|" $3 "|" $4 "|" $5 "|" $6 }' <<<"$output")" = "h3-pg|14 15 16 17 18 19|postgis|0|h3,h3_postgis" ]
  [ "$(awk -F'\t' '$1 == "pgrouting" { print $2 "|" $3 "|" $4 "|" $5 "|" $6 }' <<<"$output")" = "pgrouting|14 15 16 17 18 19|postgis|0|pgrouting" ]
  # both come after the postgis they depend on
  [ "$(grep -nP '^postgis\t' <<<"$output" | cut -d: -f1)" -lt "$(grep -nP '^h3-pg\t' <<<"$output" | cut -d: -f1)" ]
  [ "$(grep -nP '^postgis\t' <<<"$output" | cut -d: -f1)" -lt "$(grep -nP '^pgrouting\t' <<<"$output" | cut -d: -f1)" ]
  for nn in 14 17 18; do
    run ext_entry_json "$M" h3-pg "$nn"
    [ "$(jq -r '[.type, .version, .install_component, .trusted, .license] | join(" ")' <<<"$output")" = "cmake 4.1.3 h3-pg true Apache-2.0" ]
    [ "$(jq -r .source.url <<<"$output")" = "https://github.com/postgis/h3-pg/archive/refs/tags/v4.1.3.tar.gz" ]
    [ "$(jq -r '.extra_sources | map(.url + " " + .dest + " " + (.extract | tostring)) | join(",")' <<<"$output")" = \
      "https://github.com/uber/h3/archive/refs/tags/v4.1.0.tar.gz third_party/h3 true" ]
    [ "$(jq -r .cmake_args <<<"$output")" = '-DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFETCHCONTENT_SOURCE_DIR_H3=$(CURDIR)/third_party/h3' ]
    # the cmake template already brings cmake and ninja-build
    [ "$(jq -r '.build_depends // [] | length' <<<"$output")" = 0 ]
  done
  for nn in 14 15 16; do
    run ext_entry_json "$M" pgrouting "$nn"
    [ "$(jq -r '.version + " " + .source.url' <<<"$output")" = "3.4.2 https://github.com/pgRouting/pgrouting/archive/v3.4.2.tar.gz" ]
    [ "$(jq -r '.patches | join(",")' <<<"$output")" = "overrides/pgrouting/patches/pgrouting-3.4.2-gcc14-int-conversion.patch" ]
  done
  for nn in 17 18; do
    run ext_entry_json "$M" pgrouting "$nn"
    [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
      "3.6.2 https://github.com/pgRouting/pgrouting/archive/v3.6.2.tar.gz f4a1ed79d6f714e52548eca3bb8e5593c6745f1bde92eb5fb858efd8984dffa2" ]
    [ "$(jq -r '.patches // [] | length' <<<"$output")" = 0 ]
    [ "$(jq -r '[.type, .trusted, .license, (.build_depends | join(","))] | join(" ")' <<<"$output")" = "cmake true GPL-2+ libboost-dev,libboost-graph-dev" ]
  done
}

@test "the real manifest: rdkit 2023.03.3 on 14-16 and 2024.09.1 on 17 and 18, pgsql component, offline externals" {
  local nn args
  run ext_plan "$M" all
  [ "$status" -eq 0 ]
  [ "$(awk -F'\t' '$1 == "rdkit" { print $2 "|" $3 "|" $4 "|" $5 "|" $6 }' <<<"$output")" = "rdkit|14 15 16 17 18|-|0|rdkit" ]
  for nn in 14 15 16 17 18; do
    run ext_entry_json "$M" rdkit "$nn"
    [ "$status" -eq 0 ]
    [ "$(jq -r '[.type, .install_component, .build_jobs, .trusted, .license] | join(" ")' <<<"$output")" = "cmake pgsql 4 true BSD-3-Clause" ]
    [ "$(jq -r '.build_depends | join(",")' <<<"$output")" = \
      "libboost-iostreams-dev,libboost-regex-dev,libboost-serialization-dev,libboost-system-dev,libeigen3-dev" ]
    args="$(jq -r .cmake_args <<<"$output")"
    [[ " $args " == *" -DPostgreSQL_INCLUDE_DIR=/opt/neon/v$nn/include "* ]]
    [[ " $args " == *" -DPostgreSQL_TYPE_INCLUDE_DIR=/opt/neon/v$nn/include/postgresql/server "* ]]
    [[ " $args " == *" -DPostgreSQL_LIBRARY_DIR=/opt/neon/v$nn/lib "* ]]
    [[ " $args " == *" -DRDK_BUILD_PGSQL=ON -DRDK_PGSQL_STATIC=ON "* ]]
    [[ " $args " == *' -DINCHI_URL=file://$(CURDIR)/neon-externals/INCHI-1-SRC.zip '* ]]
    [[ " $args " == *' -DAVALONTOOLS_URL=file://$(CURDIR)/neon-externals/AvalonToolkit_2.0.5-pre.3.tar.gz '* ]]
    # no other major's prefix, and nothing the cmake template already passes
    ! grep -qE "/opt/neon/v(1[^${nn: -1}]|[^1])" <<<"$args"
    ! grep -qE -- '-DCMAKE_BUILD_TYPE|-DPostgreSQL_CONFIG|-GNinja' <<<"$args"
    # the cartridge is installed by a cp script, so cmake never strips the build-tree RPATH
    [[ " $args " == *" -DCMAKE_SKIP_RPATH=ON "* ]]
  done
  for nn in 14 15 16; do
    run ext_entry_json "$M" rdkit "$nn"
    [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
      "2023.03.3 https://github.com/rdkit/rdkit/archive/refs/tags/Release_2023_03_3.tar.gz bdbf9a2e6988526bfeb8c56ce3cdfe2998d60ac289078e2215374288185e8c8d" ]
    # _INIT keeps dpkg-buildflags' CFLAGS (hardening); plain CMAKE_C_FLAGS would replace them
    [[ " $(jq -r .cmake_args <<<"$output") " == *" -DCMAKE_C_FLAGS_INIT=-Wno-error=int-conversion "* ]]
    [[ "$(jq -r .cmake_args <<<"$output")" != *"-DCMAKE_C_FLAGS="* ]]
    [ "$(jq -r '.extra_sources | map(.dest + " " + (.extract // false | tostring)) | join(",")' <<<"$output")" = \
      "neon-externals/INCHI-1-SRC.zip false,neon-externals/AvalonToolkit_2.0.5-pre.3.tar.gz false,External/CoordGen/maeparser true,External/CoordGen/coordgen true,External/catch/catch true" ]
  done
  run ext_entry_json "$M" rdkit 18
  [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
    "2024.09.1 https://github.com/rdkit/rdkit/archive/refs/tags/Release_2024_09_1.tar.gz 034c00d6e9de323506834da03400761ed8c3721095114369d06805409747a60f" ]
  [ "$(jq -r '.extra_sources | length' <<<"$output")" = 6 ]
  run ext_entry_json "$M" rdkit 17
  [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
    "2024.09.1 https://github.com/rdkit/rdkit/archive/refs/tags/Release_2024_09_1.tar.gz 034c00d6e9de323506834da03400761ed8c3721095114369d06805409747a60f" ]
  args="$(jq -r .cmake_args <<<"$output")"
  [[ "$args" != *"int-conversion"* ]]
  [[ " $args " == *' -DPUBCHEMSHAPE_URL=file://$(CURDIR)/neon-externals/27f063f.tar.gz '* ]]
  [[ " $args " == *' -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFETCHCONTENT_SOURCE_DIR_CATCH2=$(CURDIR)/External/catch2 '* ]]
  [ "$(jq -r '.extra_sources | map(.dest + " " + (.extract // false | tostring)) | join(",")' <<<"$output")" = \
    "neon-externals/INCHI-1-SRC.zip false,neon-externals/AvalonToolkit_2.0.5-pre.3.tar.gz false,neon-externals/27f063f.tar.gz false,External/CoordGen/maeparser true,External/CoordGen/coordgen true,External/catch2 true" ]
  # debian/copyright names every statically linked or bundled component
  [ "$(jq -r '.copyright_extra | map(.files + "=" + .license) | join(",")' <<<"$output")" = \
    "neon-externals/INCHI-1-SRC.zip=IUPAC-InChI-Trust-1.0+,neon-externals/AvalonToolkit_2.0.5-pre.3.tar.gz=BSD-3-Clause-Novartis,External/CoordGen/coordgen/*=BSD-3-Clause,External/CoordGen/maeparser/*=MIT,neon-externals/27f063f.tar.gz=public-domain-NCBI,External/catch2/*=BSL-1.0" ]
  for nn in 14 15 16; do
    run ext_entry_json "$M" rdkit "$nn"
    [ "$(jq -r '.copyright_extra | map(.files + "=" + .license) | join(",")' <<<"$output")" = \
      "neon-externals/INCHI-1-SRC.zip=IUPAC-InChI-Trust-1.0+,neon-externals/AvalonToolkit_2.0.5-pre.3.tar.gz=BSD-3-Clause-Novartis,External/CoordGen/coordgen/*=BSD-3-Clause,External/CoordGen/maeparser/*=MIT,External/catch/catch/*=BSL-1.0" ]
  done
}

@test "copyright_extra: a list of {files, copyright, license} stanzas; per_major replaces it" {
  run ext_validate "$FX/per-major-copyright-extra.yaml"
  [ "$status" -eq 0 ]
  run ext_entry_json "$FX/per-major-copyright-extra.yaml" a 14
  [ "$(jq -c '.copyright_extra | map(.files)' <<<"$output")" = '["old/*"]' ]
  run ext_entry_json "$FX/per-major-copyright-extra.yaml" a 17
  [ "$(jq -c '.copyright_extra | map(.files)' <<<"$output")" = '["vendor/* neon-externals/v.zip"]' ]
  run ext_validate "$FX/bad-copyright-extra-license.yaml"
  [[ "$output" == *'copyright_extra[0].license: "WTFPL" has no text in extensions/templates/licenses'* ]]
  run ext_validate "$FX/bad-copyright-extra-files.yaml"
  [[ "$output" == *'copyright_extra[0].files: '* ]]
  run ext_validate "$FX/bad-copyright-extra-extra-key.yaml"
  [[ "$output" == *'copyright_extra[0].url: unknown field'* ]]
}

@test "every override patch is listed by its entry and starts with a header saying why" {
  local p rel name
  while IFS= read -r p; do
    rel="${p#"$ROOT"/extensions/}"
    name="${rel#overrides/}"
    name="${name%%/*}"
    grep -qF -- "- $rel" "$M"
    grep -q '^Description: ' <(sed -n 1p "$p")
    [ "$(sed -n 2p "$p" | cut -c1)" = " " ]
  done < <(find "$ROOT/extensions/overrides" -path '*/patches/*.patch')
}

@test "the real manifest: control names, per-major values and the brief's special cases" {
  local row
  run ext_plan "$M" all
  for row in pgvector:vector pg_roaringbitmap:roaringbitmap pg_semver:semver postgresql-unit:unit wal2json:-; do
    [ "$(awk -F'\t' -v n="${row%%:*}" '$1 == n { print $6 }' <<<"$output")" = "${row#*:}" ]
  done
  [ "$(awk -F'\t' '$1 == "wal2json" { print $8 }' <<<"$output")" = "output plugin, no extension" ]
  [ "$(awk -F'\t' '$1 == "pgauditlogtofile" { print $4 "|" $7 }' <<<"$output")" = "pgaudit|pgaudit,pgauditlogtofile" ]
  [ "$(awk -F'\t' '$1 == "pg_cron" { print $7 }' <<<"$output")" = "pg_cron" ]
  [ "$(awk -F'\t' '$1 == "pgaudit" { print $7 }' <<<"$output")" = "pgaudit" ]
  run ext_entry_json "$M" pgaudit 15
  [ "$(jq -r '.version + " " + (.patches | join(","))' <<<"$output")" = "1.7.1 compute/patches/pgaudit-parallel_workers-v15.patch" ]
  run ext_entry_json "$M" pgaudit 17
  [ "$(jq -r '.patches | join(",")' <<<"$output")" = "overrides/pgaudit/patches/pgaudit-parallel_workers-v17.patch" ]
  run ext_entry_json "$M" pg_semver 16
  [ "$(jq -r .version <<<"$output")" = "0.32.1" ]
  run ext_entry_json "$M" pg_semver 17
  [ "$(jq -r .version <<<"$output")" = "0.40.0" ]
  run ext_entry_json "$M" hll 17
  [ "$(jq -c .build_depends <<<"$output")" = '["g++"]' ]
  [ "$(jq -r .version <<<"$output")" = "2.18" ]
  run ext_entry_json "$M" hll 18
  [ "$(jq -r .version <<<"$output")" = "2.19" ]
  [ "$(jq -r .source.sha256 <<<"$output")" = "d63d56522145f2d737e0d056c9cfdfe3e8b61008c12ca4c45bde7d9b942f9c46" ]
}

@test "copyright: required non-empty list of holder lines; per_major may override it" {
  run ext_validate "$FX/no-copyright.yaml"
  [[ "$output" == *"copyright: required"* ]]
  run ext_validate "$FX/empty-copyright.yaml"
  [[ "$output" == *"copyright: must be a non-empty list"* ]]
  run ext_validate "$FX/email-copyright.yaml"
  [[ "$output" == *"no e-mail addresses"* ]]
  run ext_validate "$FX/per-major-copyright.yaml"
  [ "$status" -eq 0 ]
  run ext_entry_json "$FX/per-major-copyright.yaml" a 14
  [ "$(jq -c .copyright <<<"$output")" = '["Copyright (c) 2010-2022, A"]' ]
  run ext_entry_json "$FX/per-major-copyright.yaml" a 17
  [ "$(jq -c .copyright <<<"$output")" = '["Copyright (c) 2010-2024, A"]' ]
}

@test "the real manifest: every entry and per_major override has copyright lines; pg_partman needs psycopg2" {
  run jq -r '.extensions | to_entries[] | select((.value.copyright | type) != "array" or (.value.copyright | length) == 0) | .key' \
    < <(yq -o=json . "$M")
  [ -z "$output" ]
  run ext_entry_json "$M" pg_repack 17
  [ "$(jq -r '.copyright[0]' <<<"$output")" = "Portions Copyright (c) 2008-2011, NIPPON TELEGRAPH AND TELEPHONE CORPORATION" ]
  run ext_entry_json "$M" pg_hint_plan 14
  [ "$(jq -r '.copyright[0]' <<<"$output")" = "Copyright (c) 2012-2023, NIPPON TELEGRAPH AND TELEPHONE CORPORATION" ]
  run ext_entry_json "$M" pg_hint_plan 17
  [ "$(jq -r '.copyright[0]' <<<"$output")" = "Copyright (c) 2012-2024, NIPPON TELEGRAPH AND TELEPHONE CORPORATION" ]
  run ext_entry_json "$M" pg_partman 17
  [ "$(jq -c .runtime_depends <<<"$output")" = '["python3","python3-psycopg2"]' ]
}

@test "the real manifest: arch is all exactly for the entries that ship no shared object" {
  local n arch all=()
  while IFS=$'\t' read -r n _; do
    arch="$(ext_entry_json "$M" "$n" 17 | jq -r '.arch // "any"')"
    [[ "$arch" == any ]] || all+=("$n:$arch")
  done < <(ext_plan "$M" all)
  [ "${all[*]}" = "pgjwt:all pgtap:all" ]
}

@test "the real manifest: every entry lists 18 (no 18 gaps in the manifest) and the five must-haves build for 14-19" {
  run ext_plan "$M" all
  [ "$status" -eq 0 ]
  [ "$(awk -F'\t' '$3 !~ /(^| )18( |$)/ { print $1 }' <<<"$output" | paste -sd,)" = "" ]
  [ "$(awk -F'\t' '$3 ~ /(^| )18( |$)/' <<<"$output" | wc -l)" -eq 27 ]
  [ "$(awk -F'\t' '$5 == 1 { print $3 }' <<<"$output" | sort -u)" = "14 15 16 17 18 19" ]
  # 19: every entry but the three known gaps (rdkit, pg_hashids: no Postgres 19 support upstream
  # as of 2026-12; online_advisor: does not compile against 19)
  [ "$(awk -F'\t' '$3 !~ /(^| )19( |$)/ { print $1 }' <<<"$output" | LC_ALL=C sort | paste -sd,)" = "online_advisor,pg_hashids,rdkit" ]
  [ "$(awk -F'\t' '$3 ~ /(^| )19( |$)/' <<<"$output" | wc -l)" -eq 24 ]
  run ext_entry_json "$M" rdkit 19
  [ "$status" -eq 1 ]
  run ext_entry_json "$M" pg_hashids 19
  [ "$status" -eq 1 ]
  run ext_entry_json "$M" online_advisor 19
  [ "$status" -eq 1 ]
}

@test "the real manifest: the five must-haves on 19 (pgvector 0.8.7, pg_cron 1.6.8, pg_partman 5.5.1, pgaudit 19.0, postgis 3.7.0)" {
  local row name ver url sha
  for row in \
    "pgvector|0.8.7|https://github.com/pgvector/pgvector/archive/refs/tags/v0.8.7.tar.gz|cac0b10c360f05b2d521200105ba3697e773d4cd3731f5a915a7e37ebe0bea85" \
    "pg_cron|1.6.8|https://github.com/citusdata/pg_cron/archive/refs/tags/v1.6.8.tar.gz|c19ab9bb35406c60fb51ecda993737c083850abe424acb6c1030439d00a1f8e4" \
    "pg_partman|5.5.1|https://github.com/pgpartman/pg_partman/archive/refs/tags/v5.5.1.tar.gz|03671eb27a0dc0056a3eacf1435c0e2651dfb4d32d235fb3075e066106f68a9b" \
    "pgaudit|19.0|https://github.com/pgaudit/pgaudit/archive/refs/tags/19.0.tar.gz|92a54b2c0b62d60f6dfc91fa5e99ca5b74dac327d5e4fee4b100624e9caff9bd" \
    "postgis|3.7.0|https://download.osgeo.org/postgis/source/postgis-3.7.0.tar.gz|832bbf50f2b6f57fab053bc9676b3bfe641e5bf966cdcb28c7926f8d4b3c5e04"; do
    IFS='|' read -r name ver url sha <<<"$row"
    run ext_entry_json "$M" "$name" 19
    [ "$status" -eq 0 ]
    [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = "$ver $url $sha" ]
  done
  # pgvector takes the same smgr-only patch as 18, without the 0.7.4 script
  run ext_entry_json "$M" pgvector 19
  [ "$(jq -r '.patches | join(",")' <<<"$output")" = "overrides/pgvector/patches/pgvector-0.8.7-neon-smgr.patch" ]
  [ "$(jq -r '.extra_sources | length' <<<"$output")" = 0 ]
  # pgaudit 19.0 guards parallel workers upstream: no patch
  run ext_entry_json "$M" pgaudit 19
  [ "$(jq -r '.patches // [] | length' <<<"$output")" = 0 ]
  # postgis keeps the distro SFCGAL and links the loaders against neon's libpq
  run ext_entry_json "$M" postgis 19
  [ "$(jq -r .configure_args <<<"$output")" = "--with-sfcgal=/usr/bin/sfcgal-config LDFLAGS=-Wl,-z,relro,-rpath,/opt/neon/v19/lib" ]
  [ "$(jq -r '.patches // [] | length' <<<"$output")" = 0 ]
  [ "$(jq -r '.build_depends | index("libgmp-dev") != null' <<<"$output")" = true ]
  [ "$(jq -r '.build_depends | index("libsfcgal-dev") != null' <<<"$output")" = true ]
  # 14-18 keep v0.4.0's list: no libgmp-dev
  run ext_entry_json "$M" postgis 18
  [ "$(jq -r '.build_depends | index("libgmp-dev")' <<<"$output")" = null ]
}

@test "ext_validate: source.fallback {url, sha256}; a per_major source replaces the base source whole" {
  run ext_validate "$FX/source-fallback.yaml"
  [ "$status" -eq 0 ]
  run ext_entry_json "$FX/source-fallback.yaml" a 19
  [ "$(jq -r .source.fallback.url <<<"$output")" = "https://mirror.example.invalid/a_2.0.orig.tar.xz" ]
  run ext_entry_json "$FX/source-fallback.yaml" a 17
  [ "$(jq -r '.source.url + " " + .source.fallback.url' <<<"$output")" = \
    "https://example.invalid/a-1.0.tar.gz https://mirror.example.invalid/a_1.0.orig.tar.xz" ]
  # 18 overrides source without a fallback: the base (2.0) fallback must not leak into it
  run ext_entry_json "$FX/source-fallback.yaml" a 18
  [ "$(jq -c '.source | keys' <<<"$output")" = '["sha256","url"]' ]
}

@test "ext_entry_hashes: the fallback is not part of the entry hash (adding one rebuilds nothing)" {
  local plain="$BATS_TEST_TMPDIR/plain.yaml"
  grep -v 'fallback:' "$FX/source-fallback.yaml" >"$plain"
  run ext_entry_json "$plain" a 17
  [ "$(jq 'has("source") and (.source | has("fallback") | not)' <<<"$output")" = true ]
  [ "$(ext_entry_hashes "$FX/source-fallback.yaml" all)" = "$(ext_entry_hashes "$plain" all)" ]
  # but the primary still is
  sed -i 's|a-1.0.tar.gz|a-1.0b.tar.gz|' "$plain"
  [ "$(ext_entry_hashes "$FX/source-fallback.yaml" all | grep -P '^a\t17\t')" != "$(ext_entry_hashes "$plain" all | grep -P '^a\t17\t')" ]
}

@test "the real manifest: every postgis source has a snapshot.debian.org fallback (Debian's +dfsg orig tarball)" {
  local row nn url sha
  # major | fallback url | sha256 (downloaded and hashed 2026-12-09; snapshot serves by the file's sha1)
  for row in \
    "14|https://snapshot.debian.org/file/29eb207ccb4696b3d84ab1427507d1e124b9ccda|a07708e7b51e3d0c4d845c68333221cc5be03dc4df9a0bae43a60f148ccd5239" \
    "15|https://snapshot.debian.org/file/29eb207ccb4696b3d84ab1427507d1e124b9ccda|a07708e7b51e3d0c4d845c68333221cc5be03dc4df9a0bae43a60f148ccd5239" \
    "16|https://snapshot.debian.org/file/29eb207ccb4696b3d84ab1427507d1e124b9ccda|a07708e7b51e3d0c4d845c68333221cc5be03dc4df9a0bae43a60f148ccd5239" \
    "17|https://snapshot.debian.org/file/a7944dcfd2d70636c968c2a2b87720248a889856|d90b9c772321b881bb7ad3620e85831d2fd5643c0e3b89ad472d9aa273988279" \
    "18|https://snapshot.debian.org/file/0dd6bca8e47297036cafb8e30fb113b7dce3f254|fb68cdc54bae26fc0618a75d0f45f0cb05f7dddadf8ef7a15290b8066c9485a6" \
    "19|https://snapshot.debian.org/file/04c1ead414ab074f310c6a443d10f2e9f6c70584|0aeb86daa3c444ae7835b207f540e173e32243d155f09fc0ec950cac887de97c"; do
    IFS='|' read -r nn url sha <<<"$row"
    run ext_entry_json "$M" postgis "$nn"
    [ "$status" -eq 0 ]
    [ "$(jq -r '.source.fallback.url + " " + .source.fallback.sha256' <<<"$output")" = "$url $sha" ]
  done
  # no other entry has a fallback on any major
  local n majors with=""
  while IFS=$'\t' read -r n _ majors _; do
    for nn in $majors; do
      run ext_entry_json "$M" "$n" "$nn"
      [ "$(jq '.source | has("fallback")' <<<"$output")" = false ] || with+="$n:$nn "
    done
  done < <(ext_plan "$M" all)
  [ "$with" = "postgis:14 postgis:15 postgis:16 postgis:17 postgis:18 postgis:19 " ]
}

@test "the real manifest: 14-18 resolve exactly as the v0.4.0 tag (the whole resolved entry and the plan columns)" {
  local old="$BATS_TEST_TMPDIR/extensions-v0.4.0.yaml" n nn a b
  git -C "$ROOT" show v0.4.0:common/extensions.yaml >"$old"
  [ -s "$old" ]
  while IFS= read -r n; do
    for nn in 14 15 16 17 18; do
      run ext_entry_json "$old" "$n" "$nn"
      if [ "$status" -eq 1 ]; then
        # v0.4.0 did not build it on this major: the current manifest must not either
        run ext_entry_json "$M" "$n" "$nn"
        [ "$status" -eq 1 ]
        continue
      fi
      [ "$status" -eq 0 ]
      # pg_majors is the one field that may differ (19 is added)
      a="$(jq -cS 'del(.pg_majors)' <<<"$output")"
      run ext_entry_json "$M" "$n" "$nn"
      [ "$status" -eq 0 ]
      # The one other permitted difference: postgis gained source.fallback (a second download
      # location for the same pinned release; checked in its own test above, and not part of
      # the entry hash). Every other field of every entry must still be identical.
      if [ "$n" = postgis ]; then
        b="$(jq -cS 'del(.pg_majors, .source.fallback)' <<<"$output")"
      else
        b="$(jq -cS 'del(.pg_majors)' <<<"$output")"
      fi
      if [ "$a" != "$b" ]; then echo "$n $nn: v0.4.0 $a, now $b" >&2; false; fi
    done
  done < <(yq -r '.extensions | keys | .[]' "$old")
  # no entry was dropped
  [ "$(yq -r '.extensions | keys | .[]' "$old")" = "$(yq -r '.extensions | keys | .[]' "$M")" ]
  # the plan columns v0.4.0 had (name pkg majors depends must control preload skip); majors without 19
  a="$(ext_plan "$old" all | cut -f1-8)"
  b="$(ext_plan "$M" all | cut -f1-8 | awk -F'\t' -v OFS='\t' '{ gsub(/ 19/, "", $3); print }')"
  if [ "$a" != "$b" ]; then diff <(echo "$a") <(echo "$b") >&2; false; fi
}

@test "ext_validate: per_major may override build_depends (a list of Debian package names)" {
  run ext_validate "$FX/per-major-build-depends.yaml"
  [ "$status" -eq 0 ]
  run ext_entry_json "$FX/per-major-build-depends.yaml" a 17
  [ "$(jq -c .build_depends <<<"$output")" = '["libfoo-dev"]' ]
  run ext_entry_json "$FX/per-major-build-depends.yaml" a 19
  [ "$(jq -c .build_depends <<<"$output")" = '["libfoo-dev","libgmp-dev"]' ]
}

@test "ext_validate: per_major may override the control list; ext_plan unions it and names the restricted controls" {
  run ext_validate "$FX/per-major-control.yaml"
  [ "$status" -eq 0 ]
  run ext_entry_json "$FX/per-major-control.yaml" a 18
  [ "$(jq -c .control <<<"$output")" = '["a","a_old"]' ]
  run ext_entry_json "$FX/per-major-control.yaml" a 19
  [ "$(jq -c .control <<<"$output")" = '["a","a_new"]' ]
  run ext_plan "$FX/per-major-control.yaml" all
  [ "$output" = $'a\ta\t17 18 19\t-\t0\ta,a_old,a_new\t-\t-\ta_old:17,18;a_new:19' ]
}

@test "the real manifest: pg_cron 1.6.4 and pg_partman 5.1.0 on 14-17 (as v0.3.1), 1.6.8 and 5.5.1 on 18" {
  local nn
  for nn in 14 15 16 17; do
    run ext_entry_json "$M" pg_cron "$nn"
    [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
      "1.6.4 https://github.com/citusdata/pg_cron/archive/refs/tags/v1.6.4.tar.gz 52d1850ee7beb85a4cb7185731ef4e5a90d1de216709d8988324b0d02e76af61" ]
    run ext_entry_json "$M" pg_partman "$nn"
    [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
      "5.1.0 https://github.com/pgpartman/pg_partman/archive/refs/tags/v5.1.0.tar.gz 3e3a27d7ff827295d5c55ef72f07a49062d6204b3cb0b9a048645d6db9f3cb9f" ]
    [ "$(jq -r '.copyright[1]' <<<"$output")" = "Copyright (c) 2018-2024 Crunchy Data Solutions, Inc." ]
  done
  run ext_entry_json "$M" pg_cron 18
  [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
    "1.6.8 https://github.com/citusdata/pg_cron/archive/refs/tags/v1.6.8.tar.gz c19ab9bb35406c60fb51ecda993737c083850abe424acb6c1030439d00a1f8e4" ]
  run ext_entry_json "$M" pg_partman 18
  [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
    "5.5.1 https://github.com/pgpartman/pg_partman/archive/refs/tags/v5.5.1.tar.gz 03671eb27a0dc0056a3eacf1435c0e2651dfb4d32d235fb3075e066106f68a9b" ]
  [ "$(jq -r '.copyright | join("|")' <<<"$output")" = "Copyright (c) 2017 OmniTI, Inc.|Copyright (c) 2018-2025 Crunchy Data Solutions, Inc.|Copyright (c) 2025-2026 Snowflake, Inc." ]
}

@test "the real manifest: pgvector 0.8.7 on 18 only (neon smgr patch, no 0.7.4 script); 14-17 stay on 0.8.0" {
  local nn
  for nn in 14 15 16 17; do
    run ext_entry_json "$M" pgvector "$nn"
    [ "$(jq -r .version <<<"$output")" = "0.8.0" ]
    [ "$(jq -r '.patches | join(",")' <<<"$output")" = "compute/patches/pgvector.patch" ]
    [ "$(jq -r '.extra_sources | length' <<<"$output")" = 1 ]
  done
  run ext_entry_json "$M" pgvector 18
  [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
    "0.8.7 https://github.com/pgvector/pgvector/archive/refs/tags/v0.8.7.tar.gz cac0b10c360f05b2d521200105ba3697e773d4cd3731f5a915a7e37ebe0bea85" ]
  [ "$(jq -r '.patches | join(",")' <<<"$output")" = "overrides/pgvector/patches/pgvector-0.8.7-neon-smgr.patch" ]
  [ "$(jq -r '.extra_sources | length' <<<"$output")" = 0 ]
  [ -f "$ROOT/extensions/overrides/pgvector/patches/pgvector-0.8.7-neon-smgr.patch" ]
}

@test "the real manifest: pgaudit 18.1 on 18 without the parallel_workers patch (18.x has IsParallelWorker upstream)" {
  run ext_entry_json "$M" pgaudit 18
  [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
    "18.1 https://github.com/pgaudit/pgaudit/archive/refs/tags/18.1.tar.gz f585ef3c741d7bad322b69c9c917b9ed79c800f15460f585be4cc96ef3f8ce0f" ]
  [ "$(jq -r '.patches // [] | length' <<<"$output")" = 0 ]
  run ext_entry_json "$M" pgaudit 17
  [ "$(jq -r .version <<<"$output")" = "17.1" ]
  [ "$(jq -r '.patches | join(",")' <<<"$output")" = "overrides/pgaudit/patches/pgaudit-parallel_workers-v17.patch" ]
}

@test "the real manifest: postgis 3.6.4 on 18 with the v18 rpath; 14-17 unchanged" {
  run ext_entry_json "$M" postgis 18
  [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = \
    "3.6.4 https://download.osgeo.org/postgis/source/postgis-3.6.4.tar.gz ed8dc6679f1e06f7b113592b04cde2a7e00f1b1e681294c8ca2204058990cec6" ]
  [ "$(jq -r .configure_args <<<"$output")" = "--with-sfcgal=/usr/bin/sfcgal-config LDFLAGS=-Wl,-z,relro,-rpath,/opt/neon/v18/lib" ]
  [ "$(jq -r '.patches // [] | length' <<<"$output")" = 0 ]
}

@test "the real manifest: 18 pins for the seven extensions that need a newer release; 14-17 stay as v0.3.1" {
  local row name v14 v18 url sha nn i vs
  # name | 14,15,16,17 versions (- = not built) | 18 version | 18 source url | 18 sha256
  for row in \
    "pg_hint_plan|1.4.1,1.5.0,1.6.0,1.7.0|1.8.0|https://github.com/ossc-db/pg_hint_plan/archive/refs/tags/REL18_1_8_0.tar.gz|c3d8aa1e468b6b8371fb09d971152b9ac1610118fbd0c76c7e308e88a1cc0ef7" \
    "online_advisor|-,-,-,1.0|1.0+gite24652f|https://github.com/knizhnik/online_advisor/archive/e24652f824ffac872141634394ea76320fbae4f0.tar.gz|1894289954e3d2ed1a5e4058126e3bd30f96d2c93b92665e0f8d2b81bee6ba46" \
    "hypopg|1.4.1,1.4.1,1.4.1,1.4.1|1.4.3|https://github.com/HypoPG/hypopg/archive/refs/tags/1.4.3.tar.gz|498a961d88cf37057fd9e98027d06fe805c8959d51895c3d9b94c9eb4e14f706" \
    "rum|1.3+gitcb1edff,1.3+gitcb1edff,1.3+gitcb1edff,1.3+gitcb1edff|1.3.15|https://github.com/postgrespro/rum/archive/refs/tags/1.3.15.tar.gz|e79b3a67df9821bc0d86fd463dac7249f1729d9dd04f77db767e2815098247b8" \
    "plpgsql_check|2.7.11,2.7.11,2.7.11,2.7.11|2.8.11|https://github.com/okbob/plpgsql_check/archive/refs/tags/v2.8.11.tar.gz|de01ebd2e87a064418c453a74dafb43c2d41acbecdfd80c78cb5b6a95b834d27" \
    "pg_ivm|1.9,1.9,1.9,1.9|1.12|https://github.com/sraoss/pg_ivm/archive/refs/tags/v1.12.tar.gz|29ecb5754e2507bac95210ac7e9a29869471f1b8c9872acfd3786f4666c0fbf3" \
    "wal2json|2.6,2.6,2.6,2.6|2.7|https://github.com/eulerto/wal2json/archive/refs/tags/wal2json_2_7.tar.gz|e6c12d02dc32e4d610dce33ee52ea85a54e12a563e79c4844508b6c061ff07a1"; do
    IFS='|' read -r name v14 v18 url sha <<<"$row"
    IFS=, read -r -a vs <<<"$v14"
    i=0
    for nn in 14 15 16 17; do
      run ext_entry_json "$M" "$name" "$nn"
      if [[ "${vs[$i]}" == "-" ]]; then
        [ "$status" -eq 1 ]
      else
        [ "$status" -eq 0 ]
        [ "$(jq -r .version <<<"$output")" = "${vs[$i]}" ]
      fi
      i=$((i + 1))
    done
    run ext_entry_json "$M" "$name" 18
    [ "$status" -eq 0 ]
    [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = "$v18 $url $sha" ]
    [ "$(jq 'has("per_major")' <<<"$output")" = "false" ]
  done
}

@test "the real manifest: rum on 18 takes the 1.3.15 release with the same neon patch as 14-17" {
  run ext_entry_json "$M" rum 18
  [ "$(jq -r '.patches | join(",")' <<<"$output")" = "compute/patches/rum.patch" ]
  [ "$(jq -r '.copyright[0]' <<<"$output")" = "Portions Copyright (c) 2015-2025, Postgres Professional" ]
  run ext_entry_json "$M" rum 17
  [ "$(jq -r '.patches | join(",")' <<<"$output")" = "compute/patches/rum.patch" ]
  [ "$(jq -r '.copyright[0]' <<<"$output")" = "Portions Copyright (c) 2015-2019, Postgres Professional" ]
}

@test "the real manifest: the other 14 entries take the same version, sha256 and license on 18 as on 17" {
  local n a b
  for n in pgjwt pg_hashids pgtap ip4r prefix pg_uuidv7 pg_roaringbitmap pg_semver postgresql-unit \
    pg_repack pgauditlogtofile h3-pg pgrouting rdkit; do
    run ext_entry_json "$M" "$n" 17
    a="$(jq -cS '[.version, .source, .license, .copyright, .patches, .extra_sources, .type]' <<<"$output")"
    run ext_entry_json "$M" "$n" 18
    [ "$status" -eq 0 ]
    b="$(jq -cS '[.version, .source, .license, .copyright, .patches, .extra_sources, .type]' <<<"$output")"
    [ "$a" = "$b" ]
  done
}

@test "the real manifest: the 19 other extensions on 19 (version, source url, sha256)" {
  local row name ver url sha
  # every row cites a PGDG 19 package, upstream's own 19 commit, or (pgjwt) pure SQL; see task-11b-report.md
  for row in \
    "pg_hint_plan|1.9.0|https://github.com/ossc-db/pg_hint_plan/archive/refs/tags/REL19_1_9_0.tar.gz|dec53df4a4a1119adcacdbb324859639c7105ee93dca7b499b3b1c6669386383" \
    "pgjwt|0.2.0+gitf3d82fd|https://github.com/michelp/pgjwt/archive/f3d82fd30151e754e19ce5d6a06c71c20689ce3d.tar.gz|dae8ed99eebb7593b43013f6532d772b12dfecd55548d2673f2dfd0163f6d2b9" \
    "hypopg|1.4.5|https://github.com/HypoPG/hypopg/archive/refs/tags/1.4.5.tar.gz|9d1981af0c55ac75ab4e2648e0050ee626c1af4c68b24259e3c744ff5211ce49" \
    "rum|1.4+gitc341a57|https://github.com/postgrespro/rum/archive/c341a57a188fc2d6a6c44c55fc03fd0f3e43373b.tar.gz|4d7106be79c76701641cd9d4d33dac0699f699c346620a4439b93b53ca110535" \
    "pgtap|1.3.4|https://github.com/theory/pgtap/archive/refs/tags/v1.3.4.tar.gz|d2c951afb296a001d21785611a8e966e3f8fa3f5bfbd929396a5130c0152f314" \
    "ip4r|2.4.3|https://github.com/RhodiumToad/ip4r/archive/refs/tags/2.4.3.tar.gz|b49157a38b520c919a327637bfa6478b9985d9ec7c78b47c68595ba0271371a1" \
    "prefix|1.2.11|https://github.com/dimitri/prefix/archive/refs/tags/v1.2.11.tar.gz|3ed7588cfb2f1c7a29b6a682a4bc4fc3d7a4b4c8dbacae04f4b4aea01fc5eed9" \
    "hll|2.21|https://github.com/citusdata/postgresql-hll/archive/refs/tags/v2.21.tar.gz|808de7603e6f954690b7f1a4514f264ce0557f8c4bb9a0e8c0ba0249df4098ce" \
    "plpgsql_check|2.11.1|https://github.com/okbob/plpgsql_check/archive/refs/tags/v2.11.1.tar.gz|351ea79e6f77f69099697a13a8db9f9bc26fefbcb5669f5d929d0f300ccf5d48" \
    "pg_uuidv7|1.8.0|https://github.com/fboulnois/pg_uuidv7/archive/refs/tags/v1.8.0.tar.gz|27e16672a9c57f764182f3a034f42827c7187a72df0f86744b9992b026804ea5" \
    "pg_roaringbitmap|1.3.0|https://github.com/ChenHuajun/pg_roaringbitmap/archive/refs/tags/v1.3.0.tar.gz|deacb72b1db57823b167ea828e8cea0beb5cec0aeb1205523d7aac47f7f9cf83" \
    "pg_semver|0.43.0|https://github.com/theory/pg-semver/archive/refs/tags/v0.43.0.tar.gz|0a834aa65fc3e2d9270c85940260e2ce3a30da1e67c6bcc4060862f51f490f72" \
    "postgresql-unit|7.11|https://github.com/df7cb/postgresql-unit/archive/refs/tags/7.11.tar.gz|12230b29f304d7166d2029daee5edc32043c689b5b9c9ed7534e2e65b4bee54b" \
    "wal2json|2.7|https://github.com/eulerto/wal2json/archive/refs/tags/wal2json_2_7.tar.gz|e6c12d02dc32e4d610dce33ee52ea85a54e12a563e79c4844508b6c061ff07a1" \
    "pg_ivm|1.17|https://github.com/sraoss/pg_ivm/archive/refs/tags/v1.17.tar.gz|4a9616814b2bb6eaacebba5ce1d6c8cc83d7d6a41e13d54a47f386cba91e7245" \
    "pg_repack|1.5.3|https://github.com/reorg/pg_repack/archive/refs/tags/ver_1.5.3.tar.gz|9439892c0b7c7575677f61133e5692f3e8cfd5c6688c5db4fb202320c668c745" \
    "pgauditlogtofile|1.8.7|https://github.com/fmbiete/pgauditlogtofile/archive/refs/tags/v1.8.7.tar.gz|24beae1bb174c43c786fbe8e33d5d993841ba689d135afd3529448b064f9ca27" \
    "h3-pg|4.2.3|https://github.com/postgis/h3-pg/archive/refs/tags/v4.2.3.tar.gz|3c420e8ee3324bfeac600cadf3c7a7bc26c3b95e123d48e40459d34dcd714654" \
    "pgrouting|4.0.3|https://github.com/pgRouting/pgrouting/archive/v4.0.3.tar.gz|1cbf127cc3d73a7244ccc6ce1c47afb464e14628495ae3da1f9326f957351317"; do
    IFS='|' read -r name ver url sha <<<"$row"
    run ext_entry_json "$M" "$name" 19
    [ "$status" -eq 0 ]
    [ "$(jq -r '.version + " " + .source.url + " " + .source.sha256' <<<"$output")" = "$ver $url $sha" ]
    [ "$(jq 'has("per_major")' <<<"$output")" = "false" ]
  done
}

@test "the real manifest: on 19, pgjwt and wal2json resolve exactly as on 18" {
  local n a b
  for n in pgjwt wal2json; do
    run ext_entry_json "$M" "$n" 18
    a="$(jq -cS 'del(.pg_majors)' <<<"$output")"
    run ext_entry_json "$M" "$n" 19
    b="$(jq -cS 'del(.pg_majors)' <<<"$output")"
    [ "$a" = "$b" ]
  done
}

@test "the real manifest: 19 copyright lines follow the 19 sources (and no 14-18 entry changes: see the v0.4.0 guard)" {
  local row name first
  for row in \
    "pg_hint_plan|Copyright (c) 2012-2026, NIPPON TELEGRAPH AND TELEPHONE CORPORATION" \
    "pgtap|Copyright (c) 2008-2025 David E. Wheeler. Some rights reserved." \
    "pg_semver|Copyright (c) 2010-2026 The pg-semver Maintainers: David E. Wheeler, Sam Vilain, Tom Davis, and Xavier Caron." \
    "pg_ivm|Portions Copyright (c) 1996-2022, PostgreSQL Global Development Group" \
    "pgauditlogtofile|Portions Copyright (c) 2021-2026, Francisco Miguel Biete Banon" \
    "hypopg|Portions Copyright (c) 2015-2026, PostgreSQL GLobal Development Group" \
    "rum|Portions Copyright (c) 2015-2025, Postgres Professional"; do
    IFS='|' read -r name first <<<"$row"
    run ext_entry_json "$M" "$name" 19
    [ "$(jq -r '.copyright[0]' <<<"$output")" = "$first" ]
  done
  run ext_entry_json "$M" pg_ivm 19
  [ "$(jq -r '.copyright[1]' <<<"$output")" = "Portions Copyright (c) 2026, IVM Development Group" ]
}

@test "the real manifest: rum on 19 is a master commit after b8a31e85d with neon's rum.patch" {
  run ext_entry_json "$M" rum 19
  [ "$(jq -r '.patches | join(",")' <<<"$output")" = "compute/patches/rum.patch" ]
  [ "$(jq -r .make_args <<<"$output")" = "USE_PGXS=1" ]
  run ext_entry_json "$M" rum 18
  [ "$(jq -r .version <<<"$output")" = "1.3.15" ]
}

@test "the real manifest: pg_hint_plan on 19 takes no patch (neon has none past v17, and v16/v17 are test-only)" {
  run ext_entry_json "$M" pg_hint_plan 19
  [ "$(jq -r '.patches // [] | length' <<<"$output")" = 0 ]
}

@test "the real manifest: h3-pg 4.2.3 on 19 unpacks the h3 4.2.0 core it pins; pgrouting 4.0.3 keeps the postgis dependency" {
  run ext_entry_json "$M" h3-pg 19
  [ "$(jq -r '.extra_sources | length' <<<"$output")" = 1 ]
  [ "$(jq -r '.extra_sources[0] | .url + " " + .sha256 + " " + .dest + " " + (.extract | tostring)' <<<"$output")" = \
    "https://github.com/uber/h3/archive/refs/tags/v4.2.0.tar.gz 438db46fc2b388785d2a0d8e26aa5509739240a7b50b2510c416778d871a4e11 third_party/h3 true" ]
  [ "$(jq -r '.depends | join(",")' <<<"$output")" = "postgis" ]
  run ext_entry_json "$M" h3-pg 18
  [ "$(jq -r '.extra_sources[0].url' <<<"$output")" = "https://github.com/uber/h3/archive/refs/tags/v4.1.0.tar.gz" ]
  run ext_entry_json "$M" pgrouting 19
  [ "$(jq -r '.depends | join(",")' <<<"$output")" = "postgis" ]
  [ "$(jq -r '.build_depends | join(",")' <<<"$output")" = "libboost-dev,libboost-graph-dev" ]
}

@test "README lists the 19 known gaps with their reasons" {
  local g
  for g in rdkit pg_hashids online_advisor address_standardizer postgis_tiger_geocoder; do
    grep -qE "^\| \`$g\`" "$ROOT/README.md"
  done
  grep -q 'no Postgres 19 support upstream as of 2026-12' "$ROOT/README.md"
  grep -q 'moved to their own upstream repositories in postgis 3.7.0' "$ROOT/README.md"
  grep -q "'QueryDesc' has no member named 'totaltime'" "$ROOT/README.md"
}
