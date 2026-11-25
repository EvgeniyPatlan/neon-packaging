#!/usr/bin/env bash
# Runs extension_builder.sh once per name with the same flags, inside one
# container, and records each outcome instead of stopping at the first failure.
#
#   run-batch.sh --builddir=/build --pg_major=NN --names=a,b \
#     [--repo=URL --branch=REF --ref_sha=SHA] FLAGS...
#
# FLAGS are the builder phase flags; they pick the phase:
#   --get_sources=1 / --build_src_deb=1 -> src, --build_deb=1 -> deb,
#   --install_deps=1 alone -> deps.
# Writes BUILDDIR/extensions/results-NN-<phase>.tsv (truncated first), one
# "name<TAB>rc<TAB>last-error-line" line per name ("-" when rc is 0), and one
# log per name in BUILDDIR/logs/ext/<name>-NN-<phase>.log (also on stdout).
# Exits 0 unless the arguments are invalid (2).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage_die() {
  printf 'ERROR: %s\nusage: run-batch.sh --builddir=/build --pg_major=NN --names=a,b [--repo= --branch= --ref_sha=] FLAGS...\n' "$1" >&2
  exit 2
}

# batch_phase FLAG... -> src | deps | deb (empty when no phase flag is set)
batch_phase() {
  local f src=0 deps=0 deb=0
  for f in "$@"; do
    case "$f" in
      --get_sources=1 | --build_src_deb=1) src=1 ;;
      --install_deps=1) deps=1 ;;
      --build_deb=1) deb=1 ;;
    esac
  done
  if ((src)); then echo src; elif ((deb)); then echo deb; elif ((deps)); then echo deps; fi
}

# last_error_line LOG -> the last ERROR line of LOG (else its last line),
# without the log prefix, tabs flattened, at most 300 characters
last_error_line() {
  local line
  line="$(grep -E 'ERROR' "$1" | tail -n 1 || true)"
  [[ -n "$line" ]] || line="$(tail -n 1 "$1" || true)"
  line="${line#*ERROR: }"
  line="${line//$'\t'/ }"
  printf '%s\n' "${line:0:300}"
}

main() {
  local builddir="" nn="" names="" arg phase results name rc log
  local -a pass=()
  for arg in "$@"; do
    case "$arg" in
      --builddir=*) builddir="${arg#*=}" ;;
      --pg_major=*) nn="${arg#*=}" ;;
      --names=*) names="${arg#*=}" ;;
      --repo=* | --branch=* | --ref_sha=*) pass+=("$arg") ;;
      --install_deps=[01] | --get_sources=[01] | --build_src_deb=[01] | --build_deb=[01]) pass+=("$arg") ;;
      *) usage_die "unknown option: $arg" ;;
    esac
  done
  [[ "$builddir" == /* ]] || usage_die "--builddir must be an absolute path"
  [[ "$nn" =~ ^[0-9]+$ ]] || usage_die "--pg_major must be a number"
  [[ "$names" =~ ^[a-z0-9][a-z0-9_-]*(,[a-z0-9][a-z0-9_-]*)*$ ]] || usage_die "--names must be a comma list of extension names"
  phase="$(batch_phase "${pass[@]}")"
  [[ -n "$phase" ]] || usage_die "no phase flag (--get_sources/--build_src_deb/--install_deps/--build_deb =1)"

  mkdir -p "$builddir/extensions" "$builddir/logs/ext"
  results="$builddir/extensions/results-$nn-$phase.tsv"
  : >"$results"
  for name in ${names//,/ }; do
    log="$builddir/logs/ext/$name-$nn-$phase.log"
    printf '=== %s v%s: %s ===\n' "$name" "$nn" "$phase"
    set +e
    "$SCRIPT_DIR/extension_builder.sh" "--builddir=$builddir" "--name=$name" "--pg_major=$nn" "${pass[@]}" 2>&1 | tee "$log"
    rc=${PIPESTATUS[0]}
    set -e
    if ((rc == 0)); then
      printf '%s\t0\t-\n' "$name" >>"$results"
    else
      printf '%s\t%s\t%s\n' "$name" "$rc" "$(last_error_line "$log")" >>"$results"
    fi
  done
}

main "$@"
