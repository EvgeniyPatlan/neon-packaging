#!/usr/bin/env bash
# PG major helpers shared by the host-side verification level scripts.
# discover_majors needs common-functions.sh (prop_get, die) and BUILDDIR.

# normalize_majors "A,B C" -> "A B C" sorted and deduplicated; fails on
# anything that is not a number
normalize_majors() {
  local m majors=()
  for m in ${1//,/ }; do
    [[ "$m" =~ ^[0-9]+$ ]] || { log_error "invalid pg major: $m"; return 1; }
    majors+=("$m")
  done
  ((${#majors[@]})) || { log_error "no pg majors given"; return 1; }
  printf '%s\n' "${majors[@]}" | sort -un | paste -sd ' '
}

# discover_majors -> majors that have a properties file in BUILDDIR
discover_majors() {
  local f found=""
  for f in "$BUILDDIR"/neon-postgresql-*.properties; do
    [[ -e "$f" ]] || continue
    found+=" $(prop_get "$f" PG_MAJOR)"
  done
  [[ -n "$found" ]] || die "no neon-postgresql-NN.properties in $BUILDDIR and no PG_MAJORS given" 1
  echo "$found"
}
