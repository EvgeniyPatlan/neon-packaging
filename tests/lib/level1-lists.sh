#!/usr/bin/env bash
# Reader for tests/level1.d/*.list, shared by the host script and the
# container script. Format: "name [preload=lib]"; blank lines and # comments
# are ignored.

# list_entries [DIR] -> "name preload" lines (preload may be empty)
list_entries() {
  local dir="${1:-${LEVEL1_D:-/level1.d}}" f line name opt
  for f in "$dir"/*.list; do
    [[ -e "$f" ]] || continue
    while IFS= read -r line; do
      line="${line%%#*}"
      read -r name opt <<<"$line"
      [[ -n "$name" ]] || continue
      printf '%s %s\n' "$name" "${opt#preload=}"
    done <"$f"
  done
}
