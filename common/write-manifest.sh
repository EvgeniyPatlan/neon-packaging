#!/usr/bin/env bash
# Usage: write-manifest.sh BUILDDIR
# Writes BUILDDIR/build-manifest.json from properties files, deb/, images/
# and extensions/ (properties, built-NN.list, known_gaps.tsv).
# Absent data yields null / empty arrays. Needs jq (+ dpkg-deb for packages).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common/common-functions.sh
source "$SCRIPT_DIR/common-functions.sh"

[[ $# -eq 1 && -d "$1" ]] || die "usage: write-manifest.sh BUILDDIR" 2
builddir="$1"

# prop_or_null FILE KEY -> value or empty string
prop_or_empty() { prop_get "$1" "$2" 2>/dev/null || true; }

meta="$builddir/build-all.properties"
neon_repo="$(prop_or_empty "$meta" NEON_REPO)"
neon_ref="$(prop_or_empty "$meta" NEON_REF)"
neon_ref_sha="$(prop_or_empty "$meta" NEON_REF_SHA)"
builder_image="$(prop_or_empty "$meta" BUILDER_IMAGE)"
neon_sha="$(prop_or_empty "$builddir/neon.properties" NEON_SHA)"

submodules='{}'
for f in "$builddir"/neon-postgresql-*.properties; do
  [[ -f "$f" ]] || continue
  major="${f##*/neon-postgresql-}"
  major="${major%.properties}"
  sha="$(prop_or_empty "$f" PG_SHA)"
  submodules="$(jq -c --arg k "$major" --arg v "$sha" '. + {($k): $v}' <<<"$submodules")"
done

packages='[]'
for f in "$builddir"/deb/*.deb; do
  [[ -f "$f" ]] || continue
  name="$(dpkg-deb -f "$f" Package)"
  version="$(dpkg-deb -f "$f" Version)"
  sum="$(sha256sum <"$f" | cut -d' ' -f1)"
  packages="$(jq -c --arg n "$name" --arg v "$version" --arg f "deb/${f##*/}" --arg s "$sum" \
    '. + [{name:$n, version:$v, file:$f, sha256:$s}]' <<<"$packages")"
done

# extensions: one entry per (name, major) the extensions stage built, i.e.
# whose package is in extensions/built-NN.list; the properties of a known gap
# or of a pair no longer built are left out.
extensions='[]'
for f in "$builddir"/extensions/*.properties; do
  [[ -f "$f" ]] || continue
  nn="$(prop_or_empty "$f" PG_MAJOR)"
  pkg="$(prop_or_empty "$f" PRODUCT)"
  list="$builddir/extensions/built-$nn.list"
  [[ -n "$nn" && -n "$pkg" && -f "$list" ]] || continue
  grep -qxF -- "$pkg" "$list" || continue
  extensions="$(jq -c --arg n "$(prop_or_empty "$f" NAME)" --arg nn "$nn" --arg p "$pkg" \
    --arg v "$(prop_or_empty "$f" VERSION)" --arg u "$(prop_or_empty "$f" SOURCE_URL)" \
    --arg s "$(prop_or_empty "$f" SOURCE_SHA256)" \
    '. + [{name:$n, pg_major:$nn, package:$p, version:$v, source_url:$u, source_sha256:$s}]' <<<"$extensions")"
done

# known_gaps.tsv: name<TAB>NN<TAB>phase<TAB>reason per non-must-have failure
known_gaps='[]'
if [[ -f "$builddir/extensions/known_gaps.tsv" ]]; then
  while IFS=$'\t' read -r name nn phase reason; do
    [[ -n "$name" ]] || continue
    known_gaps="$(jq -c --arg n "$name" --arg nn "$nn" --arg ph "$phase" --arg r "$reason" \
      '. + [{name:$n, pg_major:$nn, phase:$ph, reason:$r}]' <<<"$known_gaps")"
  done <"$builddir/extensions/known_gaps.tsv"
fi

# images/NAME.tar[.gz|.zst]; the tag is read from optional images/NAME.tag.
images='[]'
for f in "$builddir"/images/*.tar "$builddir"/images/*.tar.gz "$builddir"/images/*.tar.zst; do
  [[ -f "$f" ]] || continue
  base="${f##*/}"
  name="${base%%.tar*}"
  tag=""
  [[ ! -f "$builddir/images/$name.tag" ]] || tag="$(head -n1 "$builddir/images/$name.tag")"
  images="$(jq -c --arg n "$name" --arg t "$tag" --arg f "images/$base" \
    '. + [{name:$n, tag:(if $t=="" then null else $t end), file:$f}]' <<<"$images")"
done

tmp="$(mktemp "$builddir/.manifest.XXXXXX")"
jq -n \
  --arg repo "$neon_repo" --arg ref "$neon_ref" --arg refsha "$neon_ref_sha" --arg sha "$neon_sha" \
  --arg builder "$builder_image" --arg created "$(_timestamp)" \
  --argjson sub "$submodules" --argjson pkgs "$packages" --argjson imgs "$images" \
  --argjson exts "$extensions" --argjson gaps "$known_gaps" \
  '{
    neon_repo: (if $repo=="" then null else $repo end),
    neon_ref: (if $ref=="" then null else $ref end),
    neon_ref_sha: (if $refsha=="" then null else $refsha end),
    neon_sha: (if $sha=="" then null else $sha end),
    pg_submodules: $sub,
    packages: $pkgs,
    extensions: $exts,
    known_gaps: $gaps,
    images: $imgs,
    builder_image: (if $builder=="" then null else $builder end),
    created_at: $created
  }' >"$tmp"
chmod 644 "$tmp"
mv "$tmp" "$builddir/build-manifest.json"
log_info "wrote $builddir/build-manifest.json"
