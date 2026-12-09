#!/usr/bin/env bash
# The extensions stage of build-all.sh. Sourced by build-all.sh; sourcing has
# no side effects. Uses its globals (ROOT BUILDDIR REPO REF_SHA FORCE
# EXTENSIONS EXT_MAJORS EFFECTIVE_MAJORS) and helpers (add_output collect_debs
# ext_cmd pg_dev_debs deps_container_prefix require_builder_image
# safe_to_prune expand_paths contains).
#
# For each selected major, the planned extensions whose sub-stamp
# (.stamps/ext/<name>-NN) is not current go through the three-container flow
# as one batch (extensions/run-batch.sh): src (networked), deps (committed
# image neon-deps:ext-NN-<hash>), deb (--network=none). Each phase only gets
# the names that passed the one before. Files in BUILDDIR/extensions:
#   plan.tsv, entry-hashes.tsv   the manifest query (ext_plan, ext_entry_hashes)
#   results-NN-<phase>.tsv       written by run-batch.sh
#   built-NN.list                binary packages built for NN (output)
#   known_gaps.tsv               name NN phase reason of non-must-have failures (output)
#   level1.list                  "<control> [preload=<p>] majors=<a,b>" (output)
# shellcheck disable=SC2034  # EXT_* arrays are shared between these functions

EXT_MANIFEST_REL=common/extensions.yaml

# ext_manifest_names -> the manifest's entry names, sorted. Host side (no yq):
# the keys indented two spaces under the top-level "extensions:" map.
ext_manifest_names() {
  awk '/^extensions:[[:space:]]*(#.*)?$/ { f = 1; next }
       /^[^[:space:]#]/ { f = 0 }
       f && /^  [A-Za-z0-9_-]+:[[:space:]]*(#.*)?$/ { sub(/^  /, ""); sub(/:.*/, ""); print }' \
    "$ROOT/$EXT_MANIFEST_REL" | LC_ALL=C sort
}

# validate_extensions_sel -> dies (2) unless EXTENSIONS is all, none or a list of known names
validate_extensions_sel() {
  local n names
  case "$EXTENSIONS" in all | none) return 0 ;; esac
  [[ "$EXTENSIONS" =~ ^[a-z0-9][a-z0-9_-]*(,[a-z0-9][a-z0-9_-]*)*$ ]] ||
    die "--extensions must be all, none or a comma list of names (got $EXTENSIONS)" 2
  names="$(ext_manifest_names | tr '\n' ' ')"
  for n in ${EXTENSIONS//,/ }; do
    # shellcheck disable=SC2086  # names is a space-separated list
    contains "$n" $names || die "unknown extension '$n'; valid names: ${names% }" 2
  done
  # one spelling per selection, so a,b and b,a hash the same
  EXTENSIONS="$(tr ',' '\n' <<<"$EXTENSIONS" | LC_ALL=C sort -u | paste -sd, -)"
}

ext_csv() { local IFS=,; printf '%s\n' "$*"; }

# ext_plan_query BUILDER -> validates the manifest, then writes plan.tsv and
# entry-hashes.tsv for EXTENSIONS, in one container (yq is in the image only)
ext_plan_query() {
  local builder="$1" dir="$BUILDDIR/extensions"
  # shellcheck disable=SC2016  # expanded by the container shell
  local script='set -euo pipefail; source "$1"
    v="$(ext_validate "$2")" || { printf "%s\n" "$v" >&2; echo "ERROR: invalid manifest $2" >&2; exit 1; }
    ext_plan "$2" "$3" >"$4/plan.tsv.part"; ext_entry_hashes "$2" "$3" >"$4/entry-hashes.tsv.part"
    mv -f "$4/plan.tsv.part" "$4/plan.tsv"; mv -f "$4/entry-hashes.tsv.part" "$4/entry-hashes.tsv"'
  rm -f "$dir/plan.tsv" "$dir/entry-hashes.tsv"
  log_info "extensions: validating the manifest and planning '$EXTENSIONS'"
  "$ROOT/common/run-in-docker.sh" "$builder" "$BUILDDIR" -- bash -c "$script" ext-plan \
    /packaging/extensions/lib/manifest.sh "/packaging/$EXT_MANIFEST_REL" "$EXTENSIONS" /build/extensions ||
    die "extensions: the manifest query failed (see the lines above)"
}

# ext_plan_field NAME COLUMN -> one plan.tsv column (2 pkg, 4 depends, 5 must_have)
ext_plan_field() {
  awk -F'\t' -v n="$1" -v c="$2" '$1 == n { print $c }' "$BUILDDIR/extensions/plan.tsv"
}

# ext_batch_names NN -> planned names that support NN, in plan (dependency) order
ext_batch_names() {
  awk -F'\t' -v nn="$1" '{ k = split($3, m, " "); for (i = 1; i <= k; i++) if (m[i] == nn) { print $1; break } }' \
    "$BUILDDIR/extensions/plan.tsv"
}

# ext_sub_hash NAME NN BUILDER -> hash of everything one (ext, NN) build
# reads: its manifest entry, its override files (names and contents), the
# template and scripts, the builder, the -dev deb and the neon commit (which
# fixes compute/patches/*).
ext_sub_hash() {
  local name="$1" nn="$2" builder="$3" entry f files args=()
  entry="$(awk -F'\t' -v n="$name" -v nn="$nn" '$1 == n && $2 == nn { print $3 }' "$BUILDDIR/extensions/entry-hashes.tsv")"
  [[ -n "$entry" ]] || die "extensions: no entry hash for $name v$nn in entry-hashes.tsv"
  mapfile -t files < <(expand_paths extensions/templates "extensions/overrides/$name" \
    extensions/extension_builder.sh extensions/run-batch.sh extensions/lib/manifest.sh \
    common/common-functions.sh common/versions.sh)
  for f in "${files[@]}"; do args+=("path=${f#"$ROOT"/}" "$f"); done
  inputs_hash "entry=$entry" "builder=$builder" "repo=$REPO" "ref_sha=$REF_SHA" "${args[@]}" "$(pg_dev_debs "$nn")"
}

# ext_deps_tag NN BUILDER NAME... -> neon-deps:ext-NN-<hash of the rendered
# debian/control of each NAME (from its src tree), the builder and the -dev deb>
ext_deps_tag() {
  local nn="$1" builder="$2" n props product version args=() hash
  shift 2
  while IFS= read -r n; do
    props="$BUILDDIR/extensions/$n-$nn.properties"
    product="$(prop_get "$props" PRODUCT || echo missing)"
    version="$(prop_get "$props" VERSION || echo missing)"
    args+=("name=$n" "$BUILDDIR/src/$product-$version/debian/control")
  done < <(printf '%s\n' "$@" | LC_ALL=C sort -u)
  hash="$(inputs_hash "${args[@]}" "builder=$builder" "$(pg_dev_debs "$nn")")"
  printf 'neon-deps:ext-%s-%s\n' "$nn" "${hash:0:12}"
}

# --- per-pair state (EXT_ST: todo|skip|ok|fail; EXT_WHY: phase<TAB>reason) ---

ext_fail() { EXT_ST[$1]=fail EXT_WHY[$1]="$2"$'\t'"${3:-unknown}"; }

# ext_todo_of NAME... -> the NAMEs still to be built
ext_todo_of() {
  local n
  for n in "$@"; do [[ "${EXT_ST[$n]}" != todo ]] || printf '%s\n' "$n"; done
}

# ext_read_results NN PHASE NAME... -> marks the NAMEs that failed PHASE (or
# have no result line) as failed
ext_read_results() {
  local nn="$1" phase="$2" f n rc why
  local -A got=()
  shift 2
  f="$BUILDDIR/extensions/results-$nn-$phase.tsv"
  if [[ -f "$f" ]]; then
    while IFS=$'\t' read -r n rc why; do [[ -z "$n" ]] || got[$n]="$rc"$'\t'"$why"; done <"$f"
  fi
  for n in "$@"; do
    if [[ -z "${got[$n]:-}" ]]; then
      ext_fail "$n" "$phase" "no result recorded"
    elif [[ "${got[$n]%%$'\t'*}" != 0 ]]; then
      ext_fail "$n" "$phase" "${got[$n]#*$'\t'}"
    fi
  done
}

# ext_check_container NN PHASE RC NAME... -> dies when the container failed
# or recorded nothing. run-batch.sh exits 0 whenever its arguments are valid
# (a failing extension is a result line, not an exit code), so any non-zero rc
# means the container never finished: docker could not run it (125/126/127) or
# it was killed (OOM, daemon restart, docker stop). That says nothing about
# the extensions, so it fails the stage instead of turning names into gaps.
ext_check_container() {
  local nn="$1" phase="$2" rc="$3" f n
  shift 3
  case "$rc" in
    0) ;;
    125 | 126 | 127) die "extensions v$nn: the $phase container could not run (docker rc $rc)" ;;
    *) die "extensions v$nn: the $phase container was killed or crashed (rc $rc)" ;;
  esac
  f="$BUILDDIR/extensions/results-$nn-$phase.tsv"
  if [[ -f "$f" ]]; then
    for n in "$@"; do
      if awk -F'\t' -v n="$n" '$1==n{f=1} END{exit !f}' "$f"; then return 0; fi
    done
  fi
  die "extensions v$nn: the $phase container recorded no result for any of $* (rc $rc)"
}

# ext_run_batch NN PHASE IMAGE NAME... -> run-batch.sh for src or deb, then its results
ext_run_batch() {
  local nn="$1" phase="$2" image="$3" opts=() flags=() rc=0
  shift 3
  case "$phase" in
    src) flags=(--get_sources=1 --build_src_deb=1) ;;
    deb) flags=(--build_deb=1) opts=(--network=none) ;;
    *) die "ext_run_batch: bad phase $phase" ;;
  esac
  log_info "extensions v$nn: $phase for $*"
  ext_cmd run-batch.sh "$nn" "--names=$(ext_csv "$@")" "${flags[@]}"
  # A crashed container leaves no result lines: its names become failures.
  rm -f "$BUILDDIR/extensions/results-$nn-$phase.tsv"
  "$ROOT/common/run-in-docker.sh" "${opts[@]}" "$image" "$BUILDDIR" -- "${BUILD_CMD[@]}" || rc=$?
  ext_check_container "$nn" "$phase" "$rc" "$@"
  ext_read_results "$nn" "$phase" "$@"
}

# ext_deps_image NN BUILDER NAME... -> sets EXT_DEPS_TAG to a deps image with
# the Build-Depends of the NAMEs that installed (empty when none did). A new
# image is committed under the tag of exactly those names; the kept
# container is named and removed as in ensure_deps_image.
ext_deps_image() {
  local nn="$1" builder="$2" cname ok=() rc=0
  shift 2
  EXT_DEPS_TAG="$(ext_deps_tag "$nn" "$builder" "$@")"
  if docker image inspect "$EXT_DEPS_TAG" >/dev/null 2>&1; then
    log_info "extensions v$nn: reusing deps image $EXT_DEPS_TAG"
    return 0
  fi
  cname="$(deps_container_prefix)extensions_$nn-$$"
  (
    trap 'docker rm -f "$cname" >/dev/null 2>&1 || true' EXIT
    log_info "extensions v$nn: deps for $*"
    ext_cmd run-batch.sh "$nn" "--names=$(ext_csv "$@")" --install_deps=1
    rm -f "$BUILDDIR/extensions/results-$nn-deps.tsv"
    "$ROOT/common/run-in-docker.sh" --keep --name="$cname" "$builder" "$BUILDDIR" -- "${BUILD_CMD[@]}" || rc=$?
    # dies (and so fails the stage) on any non-zero rc, so nothing below
    # runs for a container that did not finish, and the image is committed
    ext_check_container "$nn" deps "$rc" "$@"
    ext_read_results "$nn" deps "$@"
    mapfile -t ok < <(ext_todo_of "$@")
    # The image may also hold packages a failed name half-installed; its tag
    # names only the names that succeeded, so this only matters for a later
    # batch of exactly those names, and extra Build-Depends there are harmless
    # for a build that does not use them.
    ((${#ok[@]} == 0)) || docker commit "$cname" "$(ext_deps_tag "$nn" "$builder" "${ok[@]}")" >/dev/null
  )
  ext_read_results "$nn" deps "$@"
  mapfile -t ok < <(ext_todo_of "$@")
  EXT_DEPS_TAG=""
  ((${#ok[@]} == 0)) || EXT_DEPS_TAG="$(ext_deps_tag "$nn" "$builder" "${ok[@]}")"
  log_info "extensions v$nn: deps image ${EXT_DEPS_TAG:-<none, every name failed>}"
}

# ext_collect_new NN NAME... -> EXT_DEBS[NAME] = the debs a successful build
# produced (collect_debs into a scratch outputs file); a missing deb fails it
ext_collect_new() {
  local nn="$1" n props tmp outputs="$STAGE_OUTPUTS_FILE"
  shift
  for n in "$@"; do
    [[ "${EXT_ST[$n]}" == todo ]] || continue
    props="$BUILDDIR/extensions/$n-$nn.properties"
    tmp="$(mktemp "$BUILDDIR/.stamps/.ext-outputs.XXXXXX")"
    # collect_debs records into the scratch file, in a subshell because it
    # dies on a missing deb
    STAGE_OUTPUTS_FILE="$tmp"
    if (collect_debs "$n v$nn" "$(prop_get "$props" VERSION)" "$(prop_get "$props" RELEASE)" \
      "$(prop_get "$props" PRODUCT)"); then
      EXT_DEBS[$n]="$(cat "$tmp")" EXT_ST[$n]=ok
    else
      ext_fail "$n" deb "no package in $BUILDDIR/deb after a successful build"
    fi
    STAGE_OUTPUTS_FILE="$outputs"
    rm -f "$tmp"
  done
}

# ext_three_containers NN BUILDER NAME... -> src, deps and deb for the NAMEs
ext_three_containers() {
  local nn="$1" builder="$2" names=()
  shift 2
  ext_run_batch "$nn" src "$builder" "$@"
  mapfile -t names < <(ext_todo_of "$@")
  ((${#names[@]})) || return 0
  ext_deps_image "$nn" "$builder" "${names[@]}"
  mapfile -t names < <(ext_todo_of "${names[@]}")
  ((${#names[@]})) || return 0
  ext_run_batch "$nn" deb "$EXT_DEPS_TAG" "${names[@]}"
  ext_collect_new "$nn" "${names[@]}"
}

# ext_propagate_failures NN NAME... (dependency order) -> a NAME whose
# depends: entry failed (or is not built for NN) fails too; its fresh debs go
ext_propagate_failures() {
  local nn="$1" n d deps f why
  shift
  for n in "$@"; do
    [[ "${EXT_ST[$n]}" != fail ]] || continue
    deps="$(ext_plan_field "$n" 4)"
    [[ "$deps" != - ]] || continue
    for d in ${deps//,/ }; do
      if [[ -z "${EXT_ST[$d]+x}" ]]; then
        why="depends on $d, which is not built for v$nn"
      elif [[ "${EXT_ST[$d]}" == fail ]]; then
        why="depends on $d, which failed on v$nn"
      else
        continue
      fi
      while IFS= read -r f; do
        if [[ -n "$f" ]] && safe_to_prune "$f"; then rm -f "$f"; fi
      done <<<"${EXT_DEBS[$n]:-}"
      ext_fail "$n" depends "$why"
      break
    done
  done
}

# ext_record_failure NAME NN -> must-have: collected for the final error;
# otherwise a known_gaps.tsv line
ext_record_failure() {
  local n="$1" nn="$2" phase why
  IFS=$'\t' read -r phase why <<<"${EXT_WHY[$n]}"
  rm -f "$BUILDDIR/.stamps/ext/$n-$nn"
  if [[ "$(ext_plan_field "$n" 5)" == 1 ]]; then
    EXT_MUST_FAILED+=("$n v$nn ($why)")
    log_error "extensions: must-have $n v$nn failed ($phase): $why"
  else
    printf '%s\t%s\t%s\t%s\n' "$n" "$nn" "$phase" "$why" >>"$BUILDDIR/extensions/known_gaps.tsv"
    log_info "extensions: known gap $n v$nn ($phase): $why"
  fi
}

# ext_settle NAME NN -> outputs (a skipped pair re-records its debs, or the
# H2 pruning in run_stage would remove them), sub-stamp and built-NN.list
ext_settle() {
  local n="$1" nn="$2" f debs=()
  case "${EXT_ST[$n]}" in
    fail) ext_record_failure "$n" "$nn"; return 0 ;;
    skip) mapfile -t debs < <(tail -n +2 "$BUILDDIR/.stamps/ext/$n-$nn") ;;
    ok)
      mapfile -t debs <<<"${EXT_DEBS[$n]}"
      stage_mark_done "$BUILDDIR/.stamps/ext" "$n-$nn" "${EXT_HASH[$n]}" "${debs[@]}"
      ;;
  esac
  for f in "${debs[@]}"; do add_output "$f"; done
  printf 'neon-postgresql-%s-%s\n' "$nn" "$(ext_plan_field "$n" 2)" >>"$BUILDDIR/extensions/built-$nn.list"
  EXT_BUILT_ON[$n]+="${EXT_BUILT_ON[$n]:+,}$nn"
}

# ext_build_major NN BUILDER -> builds the stale pairs of NN, then settles every planned pair
ext_build_major() {
  local nn="$1" builder="$2" n h names=() todo=()
  EXT_ST=() EXT_WHY=() EXT_HASH=() EXT_DEBS=()
  : >"$BUILDDIR/extensions/built-$nn.list"
  add_output "$BUILDDIR/extensions/built-$nn.list"
  mapfile -t names < <(ext_batch_names "$nn")
  for n in "${names[@]}"; do
    h="$(ext_sub_hash "$n" "$nn" "$builder")"
    EXT_HASH[$n]="$h"
    if ((!FORCE)) && stage_is_current "$BUILDDIR/.stamps/ext" "$n-$nn" "$h"; then
      EXT_ST[$n]=skip
    else
      EXT_ST[$n]=todo
      todo+=("$n")
    fi
  done
  log_info "extensions v$nn: ${#names[@]} planned, ${#todo[@]} to build${todo[*]:+: ${todo[*]}}"
  ((${#todo[@]} == 0)) || ext_three_containers "$nn" "$builder" "${todo[@]}"
  ext_propagate_failures "$nn" "${names[@]}"
  for n in "${names[@]}"; do ext_settle "$n" "$nn"; done
}

# ext_write_level1 -> level1.list for the entries with a control file and no
# skip_create: one line per control (column 6 is the comma-joined list), all
# with the entry's preload and built majors. Column 9 ("ctl:14,15;ctl2:19", - or
# empty for none) lists the controls an entry ships on some majors only (per_major
# control); those lines carry just the built majors in their list.
ext_write_level1() {
  local f="$BUILDDIR/extensions/level1.list" n control preload skip only c controls majors
  : >"$f"
  while IFS=$'\t' read -r n _ _ _ _ control preload skip only; do
    [[ "$control" != - && "$skip" == - && -n "${EXT_BUILT_ON[$n]:-}" ]] || continue
    if [[ "$preload" == - ]]; then preload=""; else preload=" preload=$preload"; fi
    IFS=, read -r -a controls <<<"$control"
    for c in "${controls[@]}"; do
      majors="$(ext_control_majors "$c" "${EXT_BUILT_ON[$n]}" "${only:--}")"
      [[ -n "$majors" ]] || continue
      printf '%s%s majors=%s\n' "$c" "$preload" "$majors" >>"$f"
    done
  done <"$BUILDDIR/extensions/plan.tsv"
  add_output "$f"
}

# ext_control_majors CONTROL BUILT_CSV ONLY -> the built majors (comma list) that ship
# CONTROL; ONLY is plan column 9 (- when every control is on every major)
ext_control_majors() {
  local c="$1" built="$2" only="$3" item allowed="" m keep=()
  if [[ "$only" != - ]]; then
    while IFS= read -r item; do
      [[ "${item%%:*}" == "$c" ]] && allowed=",${item#*:},"
    done < <(tr ';' '\n' <<<"$only")
  fi
  if [[ -z "$allowed" ]]; then echo "$built"; return 0; fi
  while IFS= read -r m; do
    [[ "$allowed" == *",$m,"* ]] && keep+=("$m")
  done < <(tr ',' '\n' <<<"$built")
  ext_csv "${keep[@]}"
}

# ext_image_packages NN -> the packages of built-NN.list on one line, space
# separated (the compute image of major NN installs them); empty without a list
ext_image_packages() {
  local list="$BUILDDIR/extensions/built-$1.list" pkgs=()
  [[ -f "$list" ]] || return 0
  mapfile -t pkgs < <(grep -v '^$' "$list")
  echo "${pkgs[*]}"
}

# ext_image_debs -> for each effective major with a built-NN.list: the list and
# the repo/ deb of each package it names (consumed by the images stage)
ext_image_debs() {
  local nn pkg list f
  shopt -s nullglob
  for nn in $EFFECTIVE_MAJORS; do
    list="$BUILDDIR/extensions/built-$nn.list"
    [[ -f "$list" ]] || continue
    printf '%s\n' "$list"
    while IFS= read -r pkg; do
      [[ -n "$pkg" ]] || continue
      f=("$BUILDDIR/repo/${pkg}_"*.deb)
      if ((${#f[@]} > 0)); then printf '%s\n' "${f[-1]}"; else printf 'missing:%s\n' "$pkg"; fi
    done <"$list"
  done
  shopt -u nullglob
}

# ext_images_precheck -> before the images are built: dies when a package of
# a built-NN.list has no deb in repo/ (it would fail later inside docker build
# as an apt "Unable to locate package"), and warns about an effective major
# with no list while extensions are selected (--pg_majors narrowed the
# extensions stage, so that major's image ships without extensions).
ext_images_precheck() {
  local line nn
  while IFS= read -r line; do
    [[ "$line" != missing:* ]] ||
      die "images: ${line#missing:} not in $BUILDDIR/repo; run the extensions stage"
  done < <(ext_image_debs)
  [[ "$EXTENSIONS" != none ]] || return 0
  for nn in $EFFECTIVE_MAJORS; do
    [[ -f "$BUILDDIR/extensions/built-$nn.list" ]] ||
      log_info "WARNING: images for v$nn are built without extensions (no built-$nn.list); run the extensions stage for v$nn to include them"
  done
}

# ext_mark_gaps_pending -> with known gaps, records an output that never
# exists, so the stage stays stale and the next run retries the gap pairs
# (everything else is sub-stamped); run_stage's pruning skips missing files.
ext_mark_gaps_pending() {
  local n
  n="$(grep -c . "$BUILDDIR/extensions/known_gaps.tsv" || true)"
  ((n > 0)) || return 0
  rm -f "$BUILDDIR/extensions/.gaps-pending"
  add_output "$BUILDDIR/extensions/.gaps-pending"
  log_info "extensions: $n known gap(s); the extensions stage will retry them on the next run"
}

stage_extensions() {
  local builder nn dev
  mkdir -p "$BUILDDIR/extensions"
  log_info "extensions: '$EXTENSIONS' for pg_majors $EXT_MAJORS"
  if [[ "$EXTENSIONS" == none ]]; then
    for nn in $EXT_MAJORS; do
      : >"$BUILDDIR/extensions/built-$nn.list"
      add_output "$BUILDDIR/extensions/built-$nn.list"
    done
    return 0
  fi
  builder="$(require_builder_image)"
  while IFS= read -r dev; do
    [[ "$dev" != missing:* ]] ||
      die "extensions: ${dev#missing:} not in $BUILDDIR/repo; run the postgres stage for: $EXT_MAJORS"
  done < <(pg_dev_debs "$EXT_MAJORS")
  ext_plan_query "$builder"
  declare -gA EXT_ST=() EXT_WHY=() EXT_HASH=() EXT_DEBS=() EXT_BUILT_ON=()
  EXT_MUST_FAILED=() EXT_DEPS_TAG=""
  : >"$BUILDDIR/extensions/known_gaps.tsv"
  add_output "$BUILDDIR/extensions/known_gaps.tsv"
  for nn in $EXT_MAJORS; do ext_build_major "$nn" "$builder"; done
  ext_write_level1
  ext_mark_gaps_pending
  ((${#EXT_MUST_FAILED[@]} == 0)) || die "must-have extension(s) failed: $(printf '%s, ' "${EXT_MUST_FAILED[@]}" | sed 's/, $//')"
}
