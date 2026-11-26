#!/usr/bin/env bash
# Reader for the level 1 extension lists, shared by the host script and the
# container script: tests/level1.d/*.list plus the extensions stage's
# BUILDDIR/extensions/level1.list. Line format:
#   name [preload=lib[,lib...]] [majors=NN[,NN...]]
# preload adds the libs to shared_preload_libraries; majors limits the entry
# to those PostgreSQL majors (absent: every major). Blank lines and # comments
# are ignored.

# list_entries [DIR] [EXTRA_LIST] -> "name preload majors" lines, "-" for an
# absent field. EXTRA_LIST is read when it exists (default /level1-ext.list,
# the container mount; "" for none). Fails, naming the line, on an unknown
# option or a malformed value.
list_entries() {
  local dir="${1:-${LEVEL1_D:-/level1.d}}" extra="${2-${LEVEL1_EXT_LIST:-/level1-ext.list}}"
  local f line name opt preload limit files=() words=()
  for f in "$dir"/*.list; do [[ ! -e "$f" ]] || files+=("$f"); done
  [[ -z "$extra" || ! -e "$extra" ]] || files+=("$extra")
  for f in "${files[@]}"; do
    while IFS= read -r line; do
      read -r -a words <<<"${line%%#*}"
      ((${#words[@]})) || continue
      name="${words[0]}" preload=- limit=-
      [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "ERROR: $f: bad extension name in: $line" >&2; return 1; }
      for opt in "${words[@]:1}"; do
        case "$opt" in
          preload=?*) preload="${opt#preload=}" ;;
          majors=*) limit="${opt#majors=}" ;;
          *) echo "ERROR: $f: unknown option '$opt' in: $line" >&2; return 1 ;;
        esac
        [[ "$preload" =~ ^(-|[A-Za-z0-9_-]+(,[A-Za-z0-9_-]+)*)$ && "$limit" =~ ^(-|[0-9]+(,[0-9]+)*)$ ]] ||
          { echo "ERROR: $f: malformed '$opt' in: $line" >&2; return 1; }
      done
      printf '%s %s %s\n' "$name" "$preload" "$limit"
    done <"$f"
  done
}

# entries_for NN [DIR] [EXTRA_LIST] -> "name preload" lines ("-" for no
# preload) of the entries that apply to major NN
entries_for() {
  local nn="$1" out name preload limit
  shift
  out="$(list_entries "$@")" || return 1
  while read -r name preload limit; do
    [[ -n "$name" ]] || continue
    [[ "$limit" == - || ",$limit," == *",$nn,"* ]] || continue
    printf '%s %s\n' "$name" "$preload"
  done <<<"$out"
}
