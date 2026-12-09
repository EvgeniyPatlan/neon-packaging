#!/usr/bin/env bats
# Offline tests of extensions/extension_builder.sh: sources are file:// URLs
# under $T and the neon checkout is a local git repo with compute/patches.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  B="$ROOT/extensions/extension_builder.sh"
  T="$(mktemp -d "${TMPDIR:-/tmp}/exb.XXXXXX")"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  # upstream tarball with a top-level dir, as GitHub archives have
  mkdir -p "$T/up/ext-1.0/sql"
  printf 'default_version = 1.0\n' >"$T/up/ext-1.0/ext.control"
  printf 'all:\n\t@true\n' >"$T/up/ext-1.0/Makefile"
  tar -C "$T/up" -czf "$T/ext.tar.gz" ext-1.0
  SHA="$(sha256sum "$T/ext.tar.gz" | cut -d' ' -f1)"
  BAD="$(printf 'f%.0s' {1..64})"
  printf 'select 1;\n' >"$T/extra.sql"
  XSHA="$(sha256sum "$T/extra.sql" | cut -d' ' -f1)"
  # neon checkout carrying the upstream patches
  mkdir -p "$T/neon/compute/patches"
  printf 'p-a\n' >"$T/neon/compute/patches/a.patch"
  printf 'p-b\n' >"$T/neon/compute/patches/b.patch"
  git -c init.defaultBranch=main init -q "$T/neon"
  git -C "$T/neon" add .
  git -C "$T/neon" commit -q -m patches
  # local overrides
  mkdir -p "$T/ov/a/patches" "$T/ov/a/debian"
  printf 'p-local\n' >"$T/ov/a/patches/loc.patch"
  cat >"$T/m.yaml" <<YAML
extensions:
  a:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    extra_sources:
      - {url: "file://$T/extra.sql", sha256: $XSHA, dest: sql/ext--0.9.sql}
    type: pgxs
    pg_majors: [16, 17]
    control: ext
    trusted: true
    license: PostgreSQL
    copyright: ["Copyright (c) 2001, First Holder", "Portions Copyright (c) 2002, Second Holder"]
    make_args: 'OPTFLAGS=""'
    patches:
      - compute/patches/b.patch
      - overrides/a/patches/loc.patch
      - compute/patches/a.patch
  b:
    version: "2.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: pgxs
    pg_majors: [17]
    package: bee
    control: b
    trusted: false
    arch: all
    license: MIT
    copyright: ["Copyright (c) 2016 B Author"]
    depends: [a]
    runtime_depends: [python3]
    build_depends: [libfoo-dev]
  only16:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: pgxs
    pg_majors: [16]
    control: ext
    trusted: false
    license: GPL-3+
    copyright: ["Copyright (C) 2016 C Author"]
  cm:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: cmake
    pg_majors: [16, 17]
    control: cm
    trusted: false
    license: MIT
    copyright: ["Copyright (c) 2016 Cm Author"]
    install_component: h3-pg
    cmake_args: "-DFOO=bar -DX=file://\$(CURDIR)/a/b.zip"
    per_major:
      "16": {cmake_args: "-DONLY16=1"}
  cmnc:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: cmake
    pg_majors: [17]
    control: cmnc
    trusted: false
    license: MIT
    copyright: ["Copyright (c) 2016 Cm Author"]
  at:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: autotools
    pg_majors: [17]
    control: [a, b]
    trusted: true
    autogen: true
    configure_args: "--with-sfcgal=/usr/bin/sfcgal-config"
    license: GPL-2+
    copyright: ["Copyright (c) 2016 At Author"]
  at2:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: autotools
    pg_majors: [17]
    control: at2
    trusted: false
    license: MIT
    copyright: ["Copyright (c) 2016 At Author"]
  rj:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: cmake
    pg_majors: [17]
    control: rj
    trusted: false
    build_jobs: 4
    license: MIT
    copyright: ["Copyright (c) 2016 Rj Author"]
YAML
  export EXT_MANIFEST="$T/m.yaml" EXT_OVERRIDES_DIR="$T/ov"
  W="$T/w"
  mkdir -p "$W"
}

teardown() { rm -rf "$T"; }

# build NAME [extra args...]
build() {
  local n="$1"
  shift
  "$B" --builddir="$W" --repo="$T/neon" --branch=main --name="$n" --pg_major=17 "$@"
}

@test "dies 2 without --name" {
  run "$B" --builddir="$W" --pg_major=17 --get_sources=1
  [ "$status" -eq 2 ]
  [[ "$output" == *"--name"* ]]
}

@test "dies 2 without --pg_major" {
  run "$B" --builddir="$W" --name=a --get_sources=1
  [ "$status" -eq 2 ]
  [[ "$output" == *"--pg_major"* ]]
}

@test "sha mismatch dies with the documented message and leaves no outputs" {
  sed -i "s/sha256: $SHA/sha256: $BAD/" "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"a v17: sha256 mismatch for file://$T/ext.tar.gz: expected $BAD got $SHA"* ]]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
  [ ! -e "$W/src/ext-dl/a-17/ext.tar.gz" ]
}

@test "a failed re-run removes the previous outputs" {
  build a --get_sources=1 2>/dev/null
  [ -f "$W/extensions/a-17.properties" ]
  sed -i "s/sha256: $SHA/sha256: $BAD/" "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "extra_sources sha mismatch dies naming the url" {
  printf 'tampered\n' >"$T/extra.sql"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"a v17: sha256 mismatch for file://$T/extra.sql"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
}

# extract_manifest TARBALL: manifest "x" whose extra source is TARBALL with extract: true
extract_manifest() {
  local xs
  xs="$(sha256sum "$1" | cut -d' ' -f1)"
  cat >"$T/m.yaml" <<YAML
extensions:
  x:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    extra_sources:
      - {url: "file://$1", sha256: $xs, dest: vendor/lib, extract: true}
    type: pgxs
    pg_majors: [17]
    control: ext
    trusted: false
    license: PostgreSQL
    copyright: ["Copyright (c) 2001, First Holder"]
YAML
}

@test "extract: true extracts the extra tarball into dest with the top level stripped" {
  mkdir -p "$T/lib/lib-9/sub"
  printf 'hi\n' >"$T/lib/lib-9/sub/f.txt"
  tar -C "$T/lib" -czf "$T/lib.tar.gz" lib-9
  extract_manifest "$T/lib.tar.gz"
  run build x --get_sources=1
  [ "$status" -eq 0 ]
  tar -xzf "$W"/source_tarball/*.orig.tar.gz -C "$T"
  [ "$(cat "$T"/neon-postgresql-17-x-1.0/vendor/lib/sub/f.txt)" = hi ]
}

@test "extract: a member containing .. dies naming entry and member, leaving nothing" {
  printf 'x\n' >"$T/evil"
  tar -czf "$T/evil.tar.gz" -P --transform 's,^.*/evil$,../evil,' "$T/evil"
  extract_manifest "$T/evil.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member ../evil in file://$T/evil.tar.gz"* ]]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "extract: a symlink to an absolute path dies as unsafe" {
  mkdir -p "$T/sl/lib-9"
  ln -s /etc "$T/sl/lib-9/link"
  tar -C "$T/sl" -czf "$T/sl.tar.gz" lib-9
  extract_manifest "$T/sl.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member lib-9/link in file://$T/sl.tar.gz"* ]]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "extract: an absolute member name dies as unsafe" {
  printf 'x\n' >"$T/abs.txt"
  tar -czf "$T/abs.tar.gz" -P --transform 's,^.*abs.txt$,/tmp/abs.txt,' "$T/abs.txt"
  extract_manifest "$T/abs.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member /tmp/abs.txt in file://$T/abs.tar.gz"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

# link_tar NAME SETUP-CMD [tar args]: tarball $T/NAME.tar.gz of lib-9/ built by SETUP-CMD in $T/NAME/lib-9
link_tar() {
  local n="$1" setup="$2"
  shift 2
  mkdir -p "$T/$n/lib-9"
  (cd "$T/$n/lib-9" && eval "$setup")
  tar -C "$T/$n" -czf "$T/$n.tar.gz" -P "$@" lib-9
}

@test "extract: a symlink whose name contains ' -> ' cannot hide its target" {
  link_tar sa 'ln -s /etc "a -> b"'
  extract_manifest "$T/sa.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"unsafe member"* ]]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
}

@test "extract: a symlink to ../x dies as unsafe" {
  link_tar sd 'ln -s ../x up'
  extract_manifest "$T/sd.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member lib-9/up in file://$T/sd.tar.gz"* ]]
}

@test "extract: a symlink with .. that climbs above the stripped top level dies as unsafe" {
  link_tar su 'mkdir -p a/b; ln -s ../../../x a/b/up'
  extract_manifest "$T/su.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member lib-9/a/b/up in file://$T/su.tar.gz"* ]]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
}

@test "extract: a symlink with .. that dips below and climbs back out dies as unsafe" {
  link_tar sb 'mkdir a; ln -s ../../lib-9/a/x a/l'
  extract_manifest "$T/sb.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member lib-9/a/l in file://$T/sb.tar.gz"* ]]
}

@test "extract: a member below a symlinked directory dies as unsafe" {
  link_tar sp 'mkdir -p d/e; ln -s d/e via; printf z >d/e/f' --transform 's,^lib-9/d/e/f$,lib-9/via/f,'
  extract_manifest "$T/sp.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member lib-9/via/f in file://$T/sp.tar.gz"* ]]
}

@test "extract: a symlink with .. that stays inside dest is accepted (h3's website/versioned_docs links)" {
  link_tar si 'mkdir -p docs/community v/v3; printf z >docs/community/f; ln -s ../../docs/community v/v3/community'
  extract_manifest "$T/si.tar.gz"
  run build x --get_sources=1
  [ "$status" -eq 0 ]
  tar -xzf "$W"/source_tarball/*.orig.tar.gz -C "$T"
  [ "$(cat "$T"/neon-postgresql-17-x-1.0/vendor/lib/v/v3/community/f)" = z ]
}

# extract_refused NAME MEMBER: get_sources dies naming MEMBER and leaves no orig tarball,
# no properties and no extraction directory behind
extract_refused() {
  extract_manifest "$T/$1.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member $2 in file://$T/$1.tar.gz"* ]]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
  [ -z "$(find "$W" -name '.extract-*' 2>/dev/null)" ]
}

@test "extract: a chain of in-tree-looking symlinks that escapes dest dies as unsafe" {
  # s resolves to dest itself; x -> s/../../.. then climbs three levels above dest
  link_tar ch 'mkdir -p a/b/c/d; ln -s ../../../.. a/b/c/d/s; ln -s s/../../.. a/b/c/d/x'
  extract_refused ch lib-9/a/b/c/d/x
}

@test "extract: an owner name with spaces cannot shift the listed member name" {
  link_tar un 'mkdir a; ln -s ../../../../../x a/l' --owner='1 2 3 4 p/q/r/s'
  extract_refused un lib-9/a/l
}

@test "extract: lib-9/./d/f below the symlink lib-9/d dies as unsafe" {
  link_tar bd 'mkdir e z; ln -s e d; printf z >z/f' --sort=name --transform 's,^lib-9/z/f$,lib-9/./d/f,'
  extract_refused bd lib-9/./d/f
}

@test "extract: a hardlink whose target runs through a symlink dies as unsafe" {
  link_tar hs 'mkdir -p a d; ln -s .. a/s; printf z >d/f; ln d/f h' --sort=name --transform 's,^lib-9/d/f$,lib-9/a/s/d/f,RS'
  extract_refused hs lib-9/h
}

@test "extract: a FIFO member dies as unsafe" {
  link_tar ff 'mkfifo p'
  extract_refused ff lib-9/p
}

@test "extract: a hardlink with an absolute target dies as unsafe" {
  link_tar ha 'printf z >a; ln a b' --sort=name --transform 's,^lib-9/a$,/etc/passwd,RS'
  extract_manifest "$T/ha.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member lib-9/b in file://$T/ha.tar.gz"* ]]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
}

@test "extract: a hardlink with a .. target dies as unsafe" {
  link_tar hd 'printf z >a; ln a b' --sort=name --transform 's,^lib-9/a$,../x,RS'
  extract_manifest "$T/hd.tar.gz"
  run build x --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"x v17: unsafe member lib-9/b in file://$T/hd.tar.gz"* ]]
}

@test "extract: a relative in-tree symlink and hardlink are accepted" {
  link_tar ok 'mkdir sub; printf z >sub/f; ln -s sub/f sym; ln sub/f hard'
  extract_manifest "$T/ok.tar.gz"
  run build x --get_sources=1
  [ "$status" -eq 0 ]
}

@test "cmake_args are re-validated by the builder: \$(shell) is rejected" {
  cat >>"$T/m.yaml" <<YAML
  c1:
    version: "1.0"
    source: {url: "file://$T/ext.tar.gz", sha256: $SHA}
    type: cmake
    pg_majors: [17]
    control: ext
    trusted: false
    license: PostgreSQL
    copyright: ["Copyright (c) 2001, First Holder"]
    cmake_args: '-DX=\$(shell id)'
YAML
  run build c1 --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"c1 v17: cmake_args contains characters that are not allowed"* ]]
}

@test "a 404 dies naming ext, major and url" {
  rm "$T/ext.tar.gz"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"a v17"* && "$output" == *"file://$T/ext.tar.gz"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "unsupported major dies naming ext and major" {
  run build only16 --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"only16"* && "$output" == *"17"* ]]
}

@test "unknown extension dies" {
  run build nosuch --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"nosuch"* ]]
}

@test "tarball top directory is the product name and version" {
  build a --get_sources=1 2>/dev/null
  tb="$W/source_tarball/neon-postgresql-17-a_1.0.orig.tar.gz"
  [ -f "$tb" ]
  run bash -c "tar -tzf '$tb' | cut -d/ -f1 | sort -u"
  [ "$output" = "neon-postgresql-17-a-1.0" ]
  run tar -xzOf "$tb" neon-postgresql-17-a-1.0/sql/ext--0.9.sql
  [ "$output" = "select 1;" ]
}

@test "tarball is deterministic" {
  build a --get_sources=1 2>/dev/null
  h1="$(sha256sum <"$W/source_tarball/neon-postgresql-17-a_1.0.orig.tar.gz")"
  rm -rf "$W"
  mkdir -p "$W"
  build a --get_sources=1 2>/dev/null
  h2="$(sha256sum <"$W/source_tarball/neon-postgresql-17-a_1.0.orig.tar.gz")"
  [ "$h1" = "$h2" ]
}

@test "tarball drops an upstream debian dir" {
  mkdir -p "$T/up/ext-1.0/debian"
  echo x >"$T/up/ext-1.0/debian/rules"
  tar -C "$T/up" -czf "$T/ext.tar.gz" ext-1.0
  sed -i "s/sha256: $SHA/sha256: $(sha256sum "$T/ext.tar.gz" | cut -d' ' -f1)/" "$T/m.yaml"
  build a --get_sources=1 2>/dev/null
  run bash -c "tar -tzf '$W/source_tarball/neon-postgresql-17-a_1.0.orig.tar.gz' | grep -E '/debian(/|\$)'"
  [ "$status" -ne 0 ]
}

@test "properties has all 9 keys" {
  build a --get_sources=1 2>/dev/null
  p="$W/extensions/a-17.properties"
  [ -f "$p" ]
  [ ! -e "$W/neon-postgresql-17-a.properties" ]
  for k in PRODUCT NAME PG_MAJOR VERSION RELEASE SOURCE_URL SOURCE_SHA256 TARBALL NEON_SHA; do
    grep -q "^$k=." "$p"
  done
  [ "$(wc -l <"$p")" -eq 9 ]
  grep -qx 'PRODUCT=neon-postgresql-17-a' "$p"
  grep -qx 'NAME=a' "$p"
  grep -qx 'VERSION=1.0' "$p"
  grep -qx 'RELEASE=1' "$p"
  grep -qx "SOURCE_SHA256=$SHA" "$p"
  grep -qx 'TARBALL=source_tarball/neon-postgresql-17-a_1.0.orig.tar.gz' "$p"
  grep -qx "NEON_SHA=$(git -C "$T/neon" rev-parse HEAD)" "$p"
}

@test "patches are staged and listed in manifest order" {
  build a --get_sources=1 2>/dev/null
  d="$W/src/neon-postgresql-17-a-1.0/debian/patches"
  [ "$(cat "$d/series")" = "$(printf 'b.patch\nloc.patch\na.patch')" ]
  [ "$(cat "$d/b.patch")" = "p-b" ]
  [ "$(cat "$d/loc.patch")" = "p-local" ]
  [ "$(cat "$d/a.patch")" = "p-a" ]
}

@test "a patch basename used twice is rejected" {
  cp "$T/neon/compute/patches/a.patch" "$T/ov/a/patches/a.patch"
  sed -i 's|overrides/a/patches/loc.patch|overrides/a/patches/a.patch|' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"a.patch"* ]]
}

@test "a missing patch dies naming it" {
  rm "$T/ov/a/patches/loc.patch"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"loc.patch"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "unsafe patch path is rejected" {
  sed -i 's|compute/patches/b.patch|compute/patches/../../x.patch|' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"patch"* ]]
}

@test "unsafe extra_sources dest is rejected" {
  sed -i 's|sql/ext--0.9.sql|../ext--0.9.sql|' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"dest"* ]]
}

@test "unsafe make_args is rejected" {
  sed -i 's|OPTFLAGS=""|X=1; rm -rf /|' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"make_args"* ]]
}

# --- rendering (functions sourced; no docker, no dpkg) ---------------------

render() {
  # shellcheck source=../../extensions/extension_builder.sh
  source "$B"
  WORKDIR="$W" PG_MAJOR=17 EXT_NAME="$1"
  init_names
  load_entry
  render_debian "$T/debian"
}

@test "control: dependencies, description and substvars" {
  render b
  run cat "$T/debian/control"
  [[ "$output" == *"Source: neon-postgresql-17-bee"* ]]
  [[ "$output" == *"Package: neon-postgresql-17-bee"* ]]
  [[ "$output" == *"Build-Depends: debhelper-compat (= 13), neon-postgresql-17-dev, libfoo-dev"* ]]
  [[ "$output" == *'Depends: neon-postgresql-17 (>= ${neon:PgMinor}), neon-postgresql-17-a, python3, ${shlibs:Depends}, ${misc:Depends}'* ]]
  [[ "$output" == *"Description: b extension for Neon PostgreSQL 17"* ]]
  [[ "$output" != *"@PG_MAJOR@"* ]]
}

@test "control without extra dependencies stays well formed" {
  render a
  run grep -E '^(Build-Depends|Depends):' "$T/debian/control"
  [ "${lines[0]}" = "Build-Depends: debhelper-compat (= 13), neon-postgresql-17-dev" ]
  [ "${lines[1]}" = 'Depends: neon-postgresql-17 (>= ${neon:PgMinor}), ${shlibs:Depends}, ${misc:Depends}' ]
}

@test "rules: pg_config, make_args, trusted and the install guard" {
  render a
  r="$T/debian/rules"
  grep -q '^export PG_CONFIG *[:]*= */opt/neon/v17/bin/pg_config' "$r"
  grep -q 'OPTFLAGS=""' "$r"
  grep -q 'trusted = true' "$r"
  grep -q 'for c in ext;' "$r"
  grep -q 'dh_missing --fail-missing' "$r"
  grep -q 'dh_makeshlibs --no-scripts' "$r"
  grep -q 'install guard' "$r"
  [ "$(grep -c '@[A-Z_]*@' "$r")" -eq 0 ]
}

@test "rules: no trusted step when the entry is not trusted" {
  render b
  run grep -c 'trusted = true' "$T/debian/rules"
  [ "$output" = 0 ]
}

@test "debian files: install, lintian override, source format, copyright" {
  render a
  [ "$(cat "$T/debian/source/format")" = "3.0 (quilt)" ]
  [ "$(cat "$T/debian/neon-postgresql-17-a.install")" = "opt/neon/v17" ]
  grep -qx 'dir-or-file-in-opt' <(grep -v '^#' "$T/debian/neon-postgresql-17-a.lintian-overrides")
  grep -q 'Upstream-Name: a' "$T/debian/copyright"
  [ ! -e "$T/debian/control.in" ]
}

# copyright_stanzas FILE -> the standalone "License: X" stanza names, one per line
copyright_stanzas() { awk 'BEGIN { RS = "" } /^License: / { split($0, l, "\n"); print substr(l[1], 10) }' "$1"; }

@test "copyright: DEP-5 with the entry's license and its full text" {
  render a
  c="$T/debian/copyright"
  run grep -c 'see-upstream' "$c"
  [ "$output" = 0 ]
  [ "$(head -n1 "$c")" = "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/" ]
  # Files: * and Files: debian/* both PostgreSQL, so one text
  [ "$(awk 'BEGIN { RS = "" } /^Files: \*\n/' "$c" | grep '^License:')" = "License: PostgreSQL" ]
  [ "$(copyright_stanzas "$c")" = "PostgreSQL" ]
  grep -q '^ IN NO EVENT SHALL THE COPYRIGHT HOLDERS BE LIABLE' "$c"
  grep -q 'MODIFICATIONS\.$' "$c"
  [ "$(grep -c '@[A-Z_]*@' "$c")" -eq 0 ]
}

@test "copyright: a non-PostgreSQL license adds its text next to the debian/* PostgreSQL one" {
  render b
  c="$T/debian/copyright"
  [ "$(awk 'BEGIN { RS = "" } /^Files: \*\n/' "$c" | grep '^License:')" = "License: MIT" ]
  [ "$(copyright_stanzas "$c" | paste -sd,)" = "MIT,PostgreSQL" ]
  grep -q '^ Permission is hereby granted, free of charge' "$c"
  diff <(awk 'BEGIN { RS = "" } /^License: MIT\n/' "$c" | tail -n +2) "$ROOT/extensions/templates/licenses/MIT"
}

@test "copyright: Files: * carries the entry's holder lines as a DEP-5 continued field" {
  render a
  c="$T/debian/copyright"
  [ "$(awk 'BEGIN { RS = "" } /^Files: \*\n/' "$c")" = "$(printf '%s\n' 'Files: *' \
    'Copyright: Copyright (c) 2001, First Holder' \
    '           Portions Copyright (c) 2002, Second Holder' 'License: PostgreSQL')" ]
  run grep -c 'authors (see' "$c"
  [ "$output" = 0 ]
  [ "$(grep -c '@[A-Z_]*@' "$c")" -eq 0 ]
}

@test "copyright: missing or empty dies naming it" {
  sed -i '0,/    copyright: /{/    copyright: /d}' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"copyright"* ]]
  sed -i 's/    copyright: \["Copyright (c) 2016 B Author"\]/    copyright: []/' "$T/m.yaml"
  run build b --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"copyright"* ]]
}

@test "license: missing or without a text dies naming it" {
  sed -i '0,/    license: PostgreSQL/{/    license: PostgreSQL/d}' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"license"* ]]
  sed -i 's/    license: MIT/    license: WTFPL/' "$T/m.yaml"
  run build b --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"license 'WTFPL'"* ]]
}

@test "overrides/<name>/debian is copied over the rendered tree last" {
  printf 'custom\n' >"$T/ov/a/debian/copyright"
  render a
  [ "$(cat "$T/debian/copyright")" = "custom" ]
  grep -q 'Package: neon-postgresql-17-a' "$T/debian/control"
}

@test "pg_minor_of keeps epoch and major.minor only" {
  # shellcheck source=../../extensions/extension_builder.sh
  source "$B"
  [ "$(pg_minor_of '1:17.5+neon8475-1.trixie')" = "1:17.5" ]
  [ "$(pg_minor_of '1:14.18+neon8475-1.trixie')" = "1:14.18" ]
  [ "$(pg_minor_of '17.5-1')" = "17.5" ]
  run pg_minor_of 'garbage'
  [ "$status" -ne 0 ]
}

# --- install guard (debian/install-guard) ---------------------------------

guard_setup() {
  G="$ROOT/extensions/templates/common/debian/install-guard"
  export GUARD_LIVE_ROOT="$T/live" GUARD_SRC_ROOT="$T/pkg"
  mkdir -p "$T/live/v17/bin" "$T/live/v17/lib/postgresql" "$T/pkg/debian"
  : >"$T/live/v17/bin/pg_config"
  : >"$T/live/v17/lib/postgresql/plpgsql.so"
  DEST="$T/pkg/debian/tmp/opt/neon/v17"
}

# fake_install FILE... -> creates FILE under DEST like a well-behaved make install
fake_install() {
  local f
  for f in "$@"; do
    mkdir -p "$DEST/$(dirname "$f")"
    : >"$DEST/$f"
  done
}

@test "guard: a clean install passes" {
  guard_setup
  sh "$G" before 17
  fake_install lib/postgresql/vector.so share/postgresql/extension/vector.control
  run sh "$G" after 17
  [ "$status" -eq 0 ]
}

@test "guard: an install that ignored DESTDIR and hit the live tree fails naming the file" {
  guard_setup
  sh "$G" before 17
  : >"$T/live/v17/lib/postgresql/vector.so"
  fake_install share/postgresql/extension/vector.control
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* && "$output" == *"lib/postgresql/vector.so"* ]]
}

@test "guard: a write to DESTDIR/../escape fails naming the file" {
  guard_setup
  sh "$G" before 17
  : >"$T/pkg/debian/debhelper-bookkeeping"
  sh "$G" pre-install 17
  fake_install lib/postgresql/vector.so
  : >"$T/pkg/debian/escape"
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* && "$output" == *"escape"* ]]
  [[ "$output" != *"debhelper-bookkeeping"* ]]
}

@test "guard: files in debian/tmp outside opt/neon/vNN fail" {
  guard_setup
  sh "$G" before 17
  fake_install lib/postgresql/vector.so
  mkdir -p "$T/pkg/debian/tmp/usr/share/doc"
  : >"$T/pkg/debian/tmp/usr/share/doc/stray"
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* && "$output" == *"usr/share/doc/stray"* ]]
}

@test "guard: another major under opt/neon fails" {
  guard_setup
  sh "$G" before 17
  fake_install lib/postgresql/vector.so
  mkdir -p "$T/pkg/debian/tmp/opt/neon/v16"
  : >"$T/pkg/debian/tmp/opt/neon/v16/x"
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"opt/neon/v16"* ]]
}

@test "guard: an empty install fails" {
  guard_setup
  sh "$G" before 17
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* && "$output" == *"nothing was installed"* ]]
}

@test "guard: a file neon-postgresql-NN already ships fails naming it" {
  guard_setup
  sh "$G" before 17
  fake_install lib/postgresql/vector.so lib/postgresql/plpgsql.so
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* && "$output" == *"lib/postgresql/plpgsql.so"* ]]
  [[ "$output" != *"vector.so"* ]]
}

@test "guard: after without before fails" {
  guard_setup
  fake_install lib/postgresql/vector.so
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* ]]
}

@test "guard: an install that overwrote a file already in the live tree fails naming it" {
  guard_setup
  sh "$G" before 17
  printf 'clobbered by a Makefile that ignored DESTDIR\n' >"$T/live/v17/lib/postgresql/plpgsql.so"
  fake_install lib/postgresql/vector.so
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"install guard"* && "$output" == *"lib/postgresql/plpgsql.so"* ]]
}

@test "guard: touching a live file without changing it is still caught (mtime)" {
  guard_setup
  sh "$G" before 17
  sleep 1
  touch "$T/live/v17/bin/pg_config"
  fake_install lib/postgresql/vector.so
  run sh "$G" after 17
  [ "$status" -ne 0 ]
  [[ "$output" == *"bin/pg_config"* ]]
}

@test "trusted must be a boolean" {
  sed -i '0,/trusted: true/s//trusted: "yes"/' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"trusted"* && "$output" == *"boolean"* ]]
}

@test "trusted missing is rejected" {
  sed -i '0,/    trusted: true/{/    trusted: true/d}' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"trusted"* ]]
}

@test "extra_sources dest under debian/ is rejected" {
  sed -i 's|sql/ext--0.9.sql|debian/rules|' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"dest"* ]]
}

@test "get_sources clears stale source_deb files of the product" {
  mkdir -p "$W/source_deb"
  for s in _0.9-1.dsc _0.9-1.debian.tar.xz _0.9-1_source.changes _0.9.orig.tar.gz; do
    : >"$W/source_deb/neon-postgresql-17-a$s"
  done
  : >"$W/source_deb/neon-postgresql-17-bee_1.0-1.dsc"
  build a --get_sources=1 2>/dev/null
  run ls "$W/source_deb"
  [ "$output" = "neon-postgresql-17-bee_1.0-1.dsc" ]
}

@test "control Homepage is derived from a github source url only" {
  render a
  if grep -q '^Homepage:' "$T/debian/control"; then false; fi
  sed -i "s|file://$T/ext.tar.gz|https://github.com/own/rep/archive/refs/tags/v1.tar.gz|" "$T/m.yaml"
  render b
  grep -qx 'Homepage: https://github.com/own/rep' "$T/debian/control"
}

@test "rules: the PG_MINOR fallback prints nothing for a non-matching version" {
  render a
  grep -qF "sed -nE 's/^([0-9]+:)?([0-9]+)\\.([0-9]+).*/\\1\\2.\\3/p'" "$T/debian/rules"
  run sed -nE 's/^([0-9]+:)?([0-9]+)\.([0-9]+).*/\1\2.\3/p' <<<"garbage"
  [ -z "$output" ]
}

@test "control: Architecture is any by default and all for arch: all" {
  render a
  grep -qx 'Architecture: any' "$T/debian/control"
  rm -rf "$T/debian"
  render b
  grep -qx 'Architecture: all' "$T/debian/control"
}

@test "an arch other than all or any is rejected" {
  sed -i 's/    arch: all/    arch: amd64/' "$T/m.yaml"
  run build b --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"arch"* ]]
}

@test "control: no Description line over 80 columns, even with a long name and version" {
  sed -i 's/version: "2.0"/version: "10.20.30+git0123456789abcdef"/; s/^  b:$/  pgauditlogtofile_xy:/' "$T/m.yaml"
  render pgauditlogtofile_xy
  run awk '/^Description:/ { d = 1 } d && !/^(Description:| )/ { d = 0 } d && length > 80' "$T/debian/control"
  [ -z "$output" ]
  grep -q '^ .*/opt/neon/v17' "$T/debian/control"
  grep -q '10.20.30+git0123456789abcdef' "$T/debian/control"
}

@test "lintian override: custom-library-search-path, with a comment saying why" {
  render a
  o="$T/debian/neon-postgresql-17-a.lintian-overrides"
  grep -qx 'custom-library-search-path' "$o"
  grep -B1 -x 'custom-library-search-path' "$o" | head -n1 | grep -q '^# '
}

@test "install_product_debs replaces every earlier deb of the product (an arch change too), nothing else" {
  source "$B"
  PRODUCT=neon-postgresql-17-pgjwt
  mkdir -p "$T/new" "$T/deb"
  : >"$T/new/${PRODUCT}_0.2-1.trixie_all.deb"
  for f in "${PRODUCT}_0.2-1.trixie_amd64.deb" "${PRODUCT}-dbgsym_0.2-1.trixie_amd64.deb" \
    "${PRODUCT}_0.1-1.trixie_amd64.deb" neon-postgresql-17-pgjwtx_1-1.trixie_amd64.deb \
    neon-postgresql-16-pgjwt_0.2-1.trixie_amd64.deb; do
    : >"$T/deb/$f"
  done
  install_product_debs "$T/new" "$T/deb"
  [ "$(ls "$T/deb" | sort | paste -sd' ')" = \
    "neon-postgresql-16-pgjwt_0.2-1.trixie_amd64.deb neon-postgresql-17-pgjwt_0.2-1.trixie_all.deb neon-postgresql-17-pgjwtx_1-1.trixie_amd64.deb" ]
}

# --- cmake and autotools templates, control lists, build jobs ----------------

@test "pgvector renders byte-identical to the golden tree" {
  EXT_MANIFEST="$ROOT/tests/unit/fixtures/golden/pgvector.yaml" EXT_OVERRIDES_DIR="$T/none" render pgvector
  run diff -r "$ROOT/tests/unit/fixtures/golden/pgvector-17" "$T/debian"
  [ "$status" -eq 0 ]
}

@test "cmake: rules configure with pg_config, the component and the entry's cmake_args" {
  render cm
  r="$T/debian/rules"
  grep -q -- '-DPostgreSQL_CONFIG=$(PG_CONFIG)' "$r"
  grep -q -- '-DCMAKE_INSTALL_PREFIX=/opt/neon/v17' "$r"
  grep -q -- '-GNinja' "$r"
  grep -q -- '--component h3-pg' "$r"
  grep -q -- '-DFOO=bar' "$r"
  grep -q 'install-guard before 17' "$r"
  grep -q 'install-guard after 17' "$r"
  grep -q 'dh_missing --fail-missing' "$r"
  [ "$(grep -c '@[A-Z_]*@' "$r")" -eq 0 ]
  grep -q '^Build-Depends: .*cmake.*ninja-build' "$T/debian/control"
}

@test "cmake: a \$(CURDIR) argument is rendered literally for make to expand" {
  render cm
  grep -qF -- '-DX=file://$(CURDIR)/a/b.zip' "$T/debian/rules"
}

@test "cmake: per_major cmake_args replace the base value" {
  WORKDIR="$W" PG_MAJOR=16 EXT_NAME=cm
  # shellcheck source=../../extensions/extension_builder.sh
  source "$B"
  init_names
  load_entry
  render_debian "$T/debian"
  grep -q -- '-DONLY16=1' "$T/debian/rules"
  ! grep -q -- '-DFOO=bar' "$T/debian/rules"
}

@test "cmake: without install_component the install has no --component" {
  render cmnc
  grep -q 'cmake --install obj-neon *$' "$T/debian/rules"
  ! grep -q -- '--component' "$T/debian/rules"
}

@test "cmake: --parallel follows DEB_BUILD_OPTIONS, 1 when unset" {
  render cm
  run make -n -f "$T/debian/rules" override_dh_auto_build DEB_BUILD_OPTIONS=parallel=4
  [ "$status" -eq 0 ]
  [[ "$output" == *"cmake --build obj-neon --parallel 4"* ]]
  run env -u DEB_BUILD_OPTIONS make -n -f "$T/debian/rules" override_dh_auto_build
  [[ "$output" == *"cmake --build obj-neon --parallel 1"* ]]
}

@test "autotools: autogen: true renders ./autogen.sh then configure with the args" {
  render at
  r="$T/debian/rules"
  grep -q './autogen.sh &&' "$r"
  grep -q -- './configure --prefix=/opt/neon/v17 --with-pgconfig=$(PG_CONFIG) --with-sfcgal=/usr/bin/sfcgal-config' "$r"
  grep -q 'install DESTDIR=$(TMPDIR_PKG)' "$r"
  grep -q 'install-guard after 17' "$r"
  [ "$(grep -c '@[A-Z_]*@' "$r")" -eq 0 ]
}

@test "autotools: without autogen there is no autogen.sh" {
  render at2
  ! grep -q 'autogen' "$T/debian/rules"
  grep -q './configure --prefix=/opt/neon/v17' "$T/debian/rules"
}

@test "autotools: -j follows DEB_BUILD_OPTIONS, 1 when unset" {
  render at2
  run make -n -f "$T/debian/rules" override_dh_auto_build DEB_BUILD_OPTIONS=parallel=3
  [[ "$output" == *"-j3"* ]]
  run env -u DEB_BUILD_OPTIONS make -n -f "$T/debian/rules" override_dh_auto_build
  [[ "$output" == *"-j1"* ]]
}

@test "the builder still rejects a type that is not pgxs, cmake or autotools" {
  sed -i '0,/type: pgxs/s//type: scons/' "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"unsupported type"* ]]
}

# trusted_run NAME DIR... -> renders NAME, runs its trusted step in make over a
# fake debian/tmp holding DIR/<c>.control for each control name given
trusted_run() {
  local n="$1" c
  shift
  # shellcheck source=../../extensions/extension_builder.sh
  source "$B"
  WORKDIR="$W" PG_MAJOR=17 EXT_NAME="$n"
  init_names
  load_entry
  mkdir -p "$T/tmp/opt/neon/v17/share/postgresql/extension"
  for c in "$@"; do printf 'default_version = 1\n' >"$T/tmp/opt/neon/v17/share/postgresql/extension/$c.control"; done
  printf 'TMPDIR_PKG := %s\nall:\n\t%s\n' "$T/tmp" "$(trusted_step)" >"$T/Makefile.trusted"
  run make -f "$T/Makefile.trusted"
}

@test "trusted step over a control list appends to every control" {
  trusted_run at a b
  [ "$status" -eq 0 ]
  for c in a b; do
    [ "$(tail -n 1 "$T/tmp/opt/neon/v17/share/postgresql/extension/$c.control")" = "trusted = true" ]
  done
}

@test "trusted step is idempotent" {
  trusted_run at a b
  run make -f "$T/Makefile.trusted"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'trusted = true' "$T/tmp/opt/neon/v17/share/postgresql/extension/a.control")" -eq 1 ]
}

@test "trusted step with a missing control fails naming it" {
  trusted_run at a
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing control b.control"* ]]
}

@test "a single string control still works for the trusted step" {
  trusted_run a ext
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$T/tmp/opt/neon/v17/share/postgresql/extension/ext.control")" = "trusted = true" ]
}

@test "an invalid name inside a control list is rejected" {
  sed -i 's/control: \[a, b\]/control: [a, "b c"]/' "$T/m.yaml"
  run build at --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid control name"* ]]
}

@test "trusted with no control at all is rejected" {
  sed -i '/^  at:/,/^  at2:/s/    control: \[a, b\]//' "$T/m.yaml"
  run build at --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"trusted needs a control"* ]]
}

# deb_run NAME -> runs build_deb with the debian tools stubbed; records the dpkg-buildpackage args
deb_run() {
  mkdir -p "$T/bin" "$W/source_deb"
  printf 'Version: 1.0-1\n' >"$W/source_deb/neon-postgresql-17-$1_1.0-1.dsc"
  printf '#!/bin/sh\nprintf "1:17.5+neon1-1.trixie"\n' >"$T/bin/dpkg-query"
  printf '#!/bin/sh\nmkdir -p "$3"\n' >"$T/bin/dpkg-source"
  printf '#!/bin/sh\nexit 0\n' >"$T/bin/dch"
  printf '#!/bin/sh\necho "$@" >>"%s/rec"\ntouch ../x_1_amd64.deb\n' "$T" >"$T/bin/dpkg-buildpackage"
  chmod +x "$T"/bin/*
  # shellcheck source=../../extensions/extension_builder.sh
  source "$B"
  WORKDIR="$W" PG_MAJOR=17 EXT_NAME="$1"
  init_names
  load_entry
  get_system() { OS_NAME=trixie; }
  refresh_local_repo() { :; }
  PATH="$T/bin:$PATH" build_deb
}

@test "build_jobs: 4 gives dpkg-buildpackage -j4" {
  deb_run rj
  grep -q -- ' -j4\b' "$T/rec"
  ! grep -q -- '-jauto' "$T/rec"
}

@test "without build_jobs dpkg-buildpackage runs with -jauto" {
  deb_run cm
  grep -q -- '-jauto' "$T/rec"
}

# Review Focus 5 on the real rdkit entry: build_jobs caps both the dpkg-buildpackage -j and
# the cmake --parallel the rendered rules run, and only the pgsql component is installed.
@test "real rdkit entry: dpkg-buildpackage -j4, cmake --parallel 4, install --component pgsql" {
  local nn
  export EXT_MANIFEST="$ROOT/common/extensions.yaml" EXT_OVERRIDES_DIR="$ROOT/extensions/overrides"
  deb_run rdkit
  grep -q -- ' -j4\b' "$T/rec"
  ! grep -q -- '-jauto' "$T/rec"
  for nn in 14 17; do
    rm -rf "$T/debian"
    WORKDIR="$W" PG_MAJOR="$nn" EXT_NAME=rdkit
    init_names
    load_entry
    render_debian "$T/debian"
    run make -n -f "$T/debian/rules" override_dh_auto_build DEB_BUILD_OPTIONS=parallel=4
    [ "$status" -eq 0 ]
    [[ "$output" == *"cmake --build obj-neon --parallel 4"* ]]
    grep -qx $'\tDESTDIR=$(TMPDIR_PKG) cmake --install obj-neon --component pgsql' "$T/debian/rules"
    grep -q -- "-DPostgreSQL_TYPE_INCLUDE_DIR=/opt/neon/v$nn/include/postgresql/server" "$T/debian/rules"
  done
}

# --- final-review fixes: extra-source containment, re-checked fields, bundled copyright ------

@test "a non-extracted extra source cannot follow a symlink the main tarball plants at its dest" {
  mkdir -p "$T/outside"
  rm -rf "$T/up/ext-1.0/sql"
  ln -s "$T/outside" "$T/up/ext-1.0/sql"
  tar -C "$T/up" -czf "$T/ext.tar.gz" ext-1.0
  sed -i "s/sha256: $SHA}/sha256: $(sha256sum "$T/ext.tar.gz" | cut -d' ' -f1)}/" "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"a v17: extra source dest sql/ext--0.9.sql leaves the source tree"* ]]
  [ -z "$(ls -A "$T/outside")" ]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "a non-extracted extra source cannot follow a symlinked parent directory either" {
  mkdir -p "$T/outside" "$T/up/ext-1.0/vendor"
  rm -rf "$T/up/ext-1.0/sql"
  ln -s ../../../outside "$T/up/ext-1.0/vendor/up"
  ln -s vendor/up "$T/up/ext-1.0/sql"
  tar -C "$T/up" -czf "$T/ext.tar.gz" ext-1.0
  sed -i "s/sha256: $SHA}/sha256: $(sha256sum "$T/ext.tar.gz" | cut -d' ' -f1)}/" "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"leaves the source tree"* ]]
  [ -z "$(ls -A "$T/outside")" ]
}

@test "install_component is re-checked by the builder: shell or make syntax is rejected" {
  sed -i 's/    install_component: h3-pg/    install_component: "x; touch \/tmp\/pwned"/' "$T/m.yaml"
  run build cm --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"cm v17: invalid install_component 'x; touch /tmp/pwned'"* ]]
  sed -i 's/    install_component: .*/    install_component: "$(shell id)"/' "$T/m.yaml"
  run build cm --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid install_component"* ]]
}

@test "build_jobs outside 1-64 is rejected by the builder, like the validator" {
  local j
  for j in 0 65 007x; do
    sed -i "s/    build_jobs: .*/    build_jobs: $j/" "$T/m.yaml"
    run build rj --get_sources=1
    [ "$status" -ne 0 ]
    [[ "$output" == *"rj v17: invalid build_jobs '$j' (an integer 1-64)"* ]]
  done
  sed -i "s/    build_jobs: .*/    build_jobs: 64/" "$T/m.yaml"
  deb_run rj
  grep -q -- ' -j64\b' "$T/rec"
}

# add_copyright_extra NAME YAML-LINES -> appends a copyright_extra list to entry NAME
add_copyright_extra() {
  local tmp
  tmp="$(mktemp)"
  awk -v n="  $1:" -v add="$2" '{ print } $0 == n { print add }' "$T/m.yaml" >"$tmp"
  mv "$tmp" "$T/m.yaml"
}

@test "copyright_extra: one DEP-5 stanza per bundled component before debian/*, each license text once" {
  add_copyright_extra b '    copyright_extra:
      - files: vendor/zlib/*
        copyright: ["Copyright (c) 1995 Z Author", "Copyright (c) 1996 Z Two"]
        license: BSD-3-Clause
      - files: neon-externals/x.zip neon-externals/y.zip
        copyright: ["Copyright (c) 2001 X"]
        license: MIT'
  render b
  c="$T/debian/copyright"
  [ "$(awk 'BEGIN { RS = "" } /^Files: / { split($0, l, "\n"); print l[1] }' "$c" | paste -sd'|')" = \
    "Files: *|Files: vendor/zlib/*|Files: neon-externals/x.zip neon-externals/y.zip|Files: debian/*" ]
  [ "$(awk 'BEGIN { RS = "" } /^Files: vendor\/zlib\/\*\n/' "$c")" = "$(printf '%s\n' 'Files: vendor/zlib/*' \
    'Copyright: Copyright (c) 1995 Z Author' '           Copyright (c) 1996 Z Two' 'License: BSD-3-Clause')" ]
  [ "$(copyright_stanzas "$c" | paste -sd,)" = "MIT,BSD-3-Clause,PostgreSQL" ]
  [ "$(grep -c '@[A-Z_]*@' "$c")" -eq 0 ]
  ! grep -q '^$' <(tail -n 1 "$c")
}

@test "copyright_extra: per_major replaces the list; an entry without it renders as before" {
  add_copyright_extra cm '    copyright_extra:
      - {files: "a/*", copyright: ["Copyright (c) A"], license: MIT}'
  sed -i 's|      "16": {cmake_args: "-DONLY16=1"}|      "16": {cmake_args: "-DONLY16=1", copyright_extra: [{files: "b/*", copyright: ["Copyright (c) B"], license: GPL-2+}]}|' "$T/m.yaml"
  WORKDIR="$W" PG_MAJOR=16 EXT_NAME=cm
  # shellcheck source=../../extensions/extension_builder.sh
  source "$B"
  init_names
  load_entry
  render_debian "$T/debian"
  grep -qx 'Files: b/\*' "$T/debian/copyright"
  ! grep -qx 'Files: a/\*' "$T/debian/copyright"
  [ "$(copyright_stanzas "$T/debian/copyright" | paste -sd,)" = "MIT,GPL-2+,PostgreSQL" ]
}

@test "copyright_extra: the builder rejects an unknown license, unsafe files and e-mail holders" {
  add_copyright_extra b '    copyright_extra:
      - {files: "v/*", copyright: ["Copyright (c) V"], license: WTFPL}'
  run build b --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"b v17: copyright_extra license 'WTFPL' has no text in"* ]]
  sed -i 's|license: WTFPL|license: MIT|; s|files: "v/\*"|files: "v/$(shell id)"|' "$T/m.yaml"
  run build b --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"b v17: invalid copyright_extra files 'v/\$(shell id)'"* ]]
  sed -i 's|files: "v/$(shell id)"|files: "debian/*"|' "$T/m.yaml"
  run build b --get_sources=1
  [[ "$output" == *"invalid copyright_extra files 'debian/*'"* ]]
  sed -i 's|files: "debian/\*"|files: "v/*"|; s|\["Copyright (c) V"\]|["V <v@example.invalid>"]|' "$T/m.yaml"
  run build b --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid copyright line"* ]]
}

@test "real rdkit entry: copyright lists RDKit and every bundled component with its license text" {
  local nn c
  export EXT_MANIFEST="$ROOT/common/extensions.yaml" EXT_OVERRIDES_DIR="$ROOT/extensions/overrides"
  # shellcheck source=../../extensions/extension_builder.sh
  source "$B"
  for nn in 14 17; do
    rm -rf "$T/debian"
    WORKDIR="$W" PG_MAJOR="$nn" EXT_NAME=rdkit
    init_names
    load_entry
    render_debian "$T/debian"
    c="$T/debian/copyright"
    grep -q '^Copyright: Copyright (c) 2006-2015, Rational Discovery LLC' "$c"
    grep -qx 'Files: neon-externals/INCHI-1-SRC.zip' "$c"
    grep -qx 'Copyright: Copyright (C) IUPAC and InChI Trust' "$c"
    grep -qx 'Files: neon-externals/AvalonToolkit_2.0.5-pre.3.tar.gz' "$c"
    grep -qx 'Copyright: Copyright 2001-2011 Novartis Pharma AG. All rights reserved.' "$c"
    grep -qx 'Files: External/CoordGen/coordgen/\*' "$c"
    grep -qx 'Copyright: Copyright (c) 2017, Schrödinger, Inc.' "$c"
    grep -qx 'Files: External/CoordGen/maeparser/\*' "$c"
    grep -qx 'Copyright: Copyright 2017 Schrödinger, LLC' "$c"
    grep -q '^ IUPAC/InChI Trust InChI Licence No. 1.0' "$c"
    grep -q 'NOVARTIS PHARMA AG' "$c"
  done
  # 2024.09.1 (17) also bundles pubchem-align3d
  grep -qx 'Files: neon-externals/27f063f.tar.gz' "$c"
  grep -q '^ This software/database is a "United States Government Work"' "$c"
  [ "$(copyright_stanzas "$c" | paste -sd,)" = \
    "BSD-3-Clause,IUPAC-InChI-Trust-1.0+,BSD-3-Clause-Novartis,MIT,public-domain-NCBI,BSL-1.0,PostgreSQL" ]
}

# --- source.fallback (a second URL with its own sha256, tried only when the primary download fails)

# fallback_setup [TOP] [WITH_CONFIGURE]: an autotools entry "fb" whose primary file://$T/fb-1.0.tar.gz
# does not exist yet and whose fallback is an .tar.xz with top dir TOP (default fb-1.0)
fallback_setup() {
  local top="${1:-fb-1.0}" conf="${2:-1}"
  mkdir -p "$T/fbup/$top"
  printf 'default_version = 1.0\n' >"$T/fbup/$top/fb.control"
  if [ "$conf" = 1 ]; then printf '#!/bin/sh\n' >"$T/fbup/$top/configure"; fi
  tar -C "$T/fbup" -cJf "$T/fb.orig.tar.xz" "$top"
  FSHA="$(sha256sum "$T/fb.orig.tar.xz" | cut -d' ' -f1)"
  # the primary (when a test creates it): same tree as a .tar.gz
  tar -C "$T/fbup" -czf "$T/fb-src.tar.gz" "$top"
  PSHA="$(sha256sum "$T/fb-src.tar.gz" | cut -d' ' -f1)"
  cat >>"$T/m.yaml" <<YAML
  fb:
    version: "1.0"
    source:
      url: "file://$T/fb-1.0.tar.gz"
      sha256: $PSHA
      fallback: {url: "file://$T/fb.orig.tar.xz", sha256: $FSHA}
    type: autotools
    pg_majors: [17]
    control: fb
    trusted: false
    license: MIT
    copyright: ["Copyright (c) 2016 Fb Author"]
YAML
}

@test "fallback: used when the primary download fails; logged, verified, recorded in the properties" {
  fallback_setup
  run build fb --get_sources=1
  [ "$status" -eq 0 ]
  [[ "$output" == *"fb v17: download failed for file://$T/fb-1.0.tar.gz; trying the fallback file://$T/fb.orig.tar.xz"* ]]
  [[ "$output" == *"fb v17: source from the fallback file://$T/fb.orig.tar.xz"* ]]
  grep -qx "SOURCE_URL=file://$T/fb.orig.tar.xz" "$W/extensions/fb-17.properties"
  grep -qx "SOURCE_SHA256=$FSHA" "$W/extensions/fb-17.properties"
  tar -tzf "$W"/source_tarball/neon-postgresql-17-fb_1.0.orig.tar.gz | grep -qx 'neon-postgresql-17-fb-1.0/configure'
}

@test "fallback: a sha256 mismatch of the fallback is a hard failure" {
  fallback_setup
  sed -i "s/sha256: $FSHA/sha256: $BAD/" "$T/m.yaml"
  run build fb --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"fb v17: sha256 mismatch for file://$T/fb.orig.tar.xz: expected $BAD got $FSHA"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
  [ -z "$(ls "$W"/source_tarball 2>/dev/null)" ]
}

@test "fallback: the primary is preferred when it downloads; a primary sha256 mismatch never falls back" {
  fallback_setup
  cp "$T/fb-src.tar.gz" "$T/fb-1.0.tar.gz"
  rm -f "$T/fb.orig.tar.xz"
  run build fb --get_sources=1
  [ "$status" -eq 0 ]
  [[ "$output" == *"fb v17: source from file://$T/fb-1.0.tar.gz"* ]]
  [[ "$output" != *"trying the fallback"* ]]
  grep -qx "SOURCE_URL=file://$T/fb-1.0.tar.gz" "$W/extensions/fb-17.properties"
  printf 'tampered\n' >>"$T/fb-1.0.tar.gz"
  run build fb --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"fb v17: sha256 mismatch for file://$T/fb-1.0.tar.gz"* ]]
  [[ "$output" != *"trying the fallback"* ]]
}

@test "fallback: an entry without one dies on a failed download as before" {
  sed -i "s|file://$T/ext.tar.gz|file://$T/missing.tar.gz|" "$T/m.yaml"
  run build a --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"a v17: download failed for file://$T/missing.tar.gz"* ]]
  [[ "$output" != *"fallback"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "fallback: a tree whose top dir is not the primary's name fails clearly" {
  fallback_setup other-2.0
  run build fb --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"fb v17: fallback file://$T/fb.orig.tar.xz: top-level directory is not fb-1.0"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}

@test "fallback: an autotools tree without configure fails clearly" {
  fallback_setup fb-1.0 0
  run build fb --get_sources=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"fb v17: fallback file://$T/fb.orig.tar.xz has no configure script"* ]]
  [ -z "$(ls "$W"/extensions 2>/dev/null)" ]
}
