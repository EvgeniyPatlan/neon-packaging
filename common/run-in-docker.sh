#!/usr/bin/env bash
# Usage: run-in-docker.sh [--network=none] [--name=NAME] [--keep] IMAGE BUILDDIR -- CMD...
# Mounts the packaging repo read-only at /packaging and BUILDDIR at /build.
# After CMD (success or failure) /build is chowned back to the host user and
# the container exits with CMD's status.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
# shellcheck source=common/common-functions.sh
source "$SCRIPT_DIR/common-functions.sh"

usage() {
  die "usage: run-in-docker.sh [--network=none] [--name=NAME] [--keep] IMAGE BUILDDIR -- CMD..." 2
}

network="" name="" keep=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --network=*) network="${1#*=}"; shift ;;
    --name=*) name="${1#*=}"; shift ;;
    --keep) keep=1; shift ;;
    --) break ;;
    -*) usage ;;
    *) break ;;
  esac
done

[[ $# -ge 4 ]] || usage
image="$1" builddir="$2"
[[ "$3" == "--" ]] || usage
shift 3

[[ "$builddir" == /* ]] || die "BUILDDIR must be an absolute path: $builddir" 2
mkdir -p "$builddir"

args=()
((keep)) || args+=(--rm)
[[ -z "$name" ]] || args+=(--name="$name")
[[ -z "$network" ]] || args+=(--network="$network")
args+=(
  -v "$ROOT:/packaging:ro"
  -v "$builddir:/build"
  -w /build
  -e "BUILD_NUMBER=${BUILD_NUMBER:-}"
  -e "BUILD_ID=${BUILD_ID:-}"
  -e "HOST_UID=$(id -u)"
  -e "HOST_GID=$(id -g)"
)

# Wrapper: run CMD, then restore host ownership regardless of outcome.
# shellcheck disable=SC2016  # expanded inside the container
wrapper='trap '\''chown -R "$HOST_UID:$HOST_GID" /build'\'' EXIT; "$@"'

log_info "docker run ${args[*]} $image sh -c '$wrapper' run-in-docker $*"
exec docker run --label "$(build_label)" "${args[@]}" "$image" sh -c "$wrapper" run-in-docker "$@"
