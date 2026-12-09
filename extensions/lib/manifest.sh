#!/usr/bin/env bash
# Extension manifest query library. Source it; sourcing has no side effects.
# Needs yq (mikefarah v4) and jq, so it runs in the tools or builder image only.
# Functions: ext_validate, ext_entry_json, ext_plan, ext_entry_hashes.
# Errors go to stderr; functions return non-zero rather than exiting.
# Every function fails (non-zero, message on stderr) on a missing or unparseable manifest.
# Return codes:
#   ext_validate     0 valid; 1 problems found or manifest unreadable
#   ext_entry_json   0 ok; 1 NN not in the entry's pg_majors; 2 manifest unreadable/unparseable;
#                    3 unknown extension name
#   ext_pkg_name     0 ok; 2 manifest unreadable; 3 unknown extension name
#   ext_plan, ext_entry_hashes   0 ok; non-zero on any failure (unknown name, cycle, bad manifest)

_EXT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_ext_err() { printf 'ERROR: %s\n' "$*" >&2; }

# One DEP-5 License body per file, named by its short license name (manifest `license:`).
_EXT_LICENSE_DIR="$_EXT_LIB_DIR/../templates/licenses"

# Ensure PG_MAJORS is set (space-separated).
_ext_need_majors() {
  if [ -z "${PG_MAJORS:-}" ] && [ -f "$_EXT_LIB_DIR/../../common/versions.sh" ]; then
    # shellcheck disable=SC1091
    source "$_EXT_LIB_DIR/../../common/versions.sh"
  fi
  [ -n "${PG_MAJORS:-}" ] || { _ext_err "PG_MAJORS is not set"; return 1; }
}

# _ext_json FILE: the manifest as JSON on stdout.
_ext_json() {
  [ -r "$1" ] || { _ext_err "cannot read manifest: $1"; return 1; }
  local out
  out="$(yq -o=json '.' "$1")" || { _ext_err "cannot parse manifest: $1"; return 1; }
  # An empty file has no document: treat it as null so every check sees one value.
  printf '%s\n' "${out:-null}"
}

# The package-name default lives here only (used by ext_pkg_name, _ext_rows and the validator).
# shellcheck disable=SC2016  # jq program, not shell
_EXT_PKG_JQ='def pkgname($n; $e): (if ($e | type) == "object" then $e.package else null end) // ($n | ascii_downcase | gsub("_"; "-"));'

# jq program: one "name: problem" line per violation. Args: $pgm = array of
# majors, $lic = array of the license names that have a text in _EXT_LICENSE_DIR.
# shellcheck disable=SC2016  # jq program, not shell
_EXT_VALIDATE_JQ='
def isstr: type == "string";
def sha: isstr and test("^[0-9a-f]{64}$");
# \A and \z, not ^ and $: those also match at embedded or trailing newlines.
def httpsurl: isstr and test("\\Ahttps://[^\\s$]+\\z");
def debname: isstr and test("^[a-z0-9][a-z0-9+.-]*$");
def strlist(f): type == "array" and all(.[]; f);
def urlsha_probs($p):
  [ (if (.url | httpsurl) then empty else "\($p).url: must be an https:// URL without whitespace or $" end),
    (if (.sha256 | sha) then empty else "\($p).sha256: must be 64 lowercase hex chars" end) ];
# source: {url, sha256} plus an optional fallback {url, sha256}: a second download location
# of the same release, tried only when the primary download fails.
def src_probs($p):
  if type != "object" then ["\($p): must be a map {url, sha256}"]
  else
    urlsha_probs($p)
    + (if has("fallback") then
         (.fallback | if type != "object" then ["\($p).fallback: must be a map {url, sha256}"]
                      else urlsha_probs("\($p).fallback")
                           + [ keys[] | select(. != "url" and . != "sha256") | "\($p).fallback.\(.): not allowed (url, sha256 only)" ]
                      end)
       else [] end)
  end;
# copyright: the upstream holder lines, verbatim (DEP-5 Copyright field), no e-mail addresses
def copyright_probs($p):
  if type != "array" or length == 0 then ["\($p): must be a non-empty list of holder lines"]
  else [ .[] | if (isstr and length > 0 and (test("[\\r\\n]") | not)) | not
               then "\($p): every line must be a non-empty single-line string (got \(tojson))"
               elif test("@") then "\($p): no e-mail addresses (got \(tojson))"
               else empty end ] end;
# copyright_extra: DEP-5 stanzas for bundled third-party code, [{files, copyright, license}].
# files: space-separated source paths or globs; not "*" (the main stanza), not under debian/.
def files_ok: isstr and test("\\A[A-Za-z0-9_.+*/-]+( [A-Za-z0-9_.+*/-]+)*\\z")
  and (split(" ") | all(.[]; . != "*" and (startswith("debian/") | not) and (test("(^|/)\\.\\.(/|$)") | not)));
def cextra_probs($p):
  if type != "array" then ["\($p): must be a list of {files, copyright, license}"]
  else [ to_entries[] | .key as $i | .value
         | if type != "object" then "\($p)[\($i)]: must be a map {files, copyright, license}"
           else (keys[] | select(. as $k | ["files","copyright","license"] | index($k) | not) | "\($p)[\($i)].\(.): unknown field"),
                (if (.files | files_ok) then empty
                 else "\($p)[\($i)].files: must be space-separated source paths or globs (A-Za-z0-9_.+*/-), not * and not under debian/ (got \(.files | tojson))" end),
                (if has("copyright") then (.copyright | copyright_probs("\($p)[\($i)].copyright")[]) else "\($p)[\($i)].copyright: required" end),
                (.license as $l | if ($l | isstr) and ($lic | index($l)) != null then empty
                 else "\($p)[\($i)].license: \($l | tojson) has no text in extensions/templates/licenses" end)
           end ] end;
def patch_probs($n):
  if type != "array" then ["patches: must be a list"]
  else [ .[] | select((isstr and (test("^compute/patches/[^/]+\\.patch$") or test("^overrides/\($n)/patches/[^/]+\\.patch$"))) | not)
         | "patches: \(tojson) must be compute/patches/*.patch or overrides/\($n)/patches/*.patch" ] end;
# cmake_args/configure_args land in debian/rules: only these characters, plus the literal $(CURDIR).
def args_ok: isstr and (gsub("\\$\\(CURDIR\\)"; "") | test("\\A[-A-Za-z0-9_=./:,+@ ]*\\z"));
def ident: isstr and test("^[A-Za-z_][A-Za-z0-9_]*$");
# per-type fields: field name -> the one type allowing it
def typefield: {cmake_args: "cmake", configure_args: "autotools", autogen: "autotools", install_component: "cmake"};
def extra_probs($p):
  if type != "array" then ["\($p): must be a list"]
  else [ to_entries[] | .key as $i | .value
         | (src_probs("\($p)[\($i)]")[]),
           (if type != "object" then empty
            elif (.dest | isstr and length > 0 and (startswith("/") | not) and (test("(^|/)\\.\\.(/|$)") | not)) then empty
            else "\($p)[\($i)].dest: must be a relative path without .." end),
           (if type == "object" and has("extract") and (.extract | type) != "boolean" then "\($p)[\($i)].extract: must be a boolean" else empty end) ] end;
def field_probs($p; $t):
  . as $o | [ typefield | to_entries[] | .key as $k | .value as $need
              | select($o | has($k)) | select($t != $need)
              | "\($p)\($k) requires type \($need)" ];
# cmake_args / configure_args value checks (entry level and per_major)
def args_probs($p):
  [ ("cmake_args","configure_args") as $f | select(has($f))
    | if (.[$f] | args_ok) then empty
      else "\($p)\($f): only A-Za-z0-9_=./:,+@ - and space are allowed, plus the literal $(CURDIR) (got \(.[$f] | tojson))" end ];
# a control value that is not null: an identifier or a non-empty list of distinct identifiers
def control_probs($p):
  if ident then []
  elif type == "array" then
    (if length == 0 then ["\($p): list must not be empty"]
     elif (all(.[]; ident) | not) then ["\($p): every list item must be an identifier (got \(tojson))"]
     elif (unique | length) != length then ["\($p): duplicate entry in list"]
     else [] end)
  else ["\($p): must be an identifier or a list of identifiers"] end;
def known: ["cmake_args","configure_args","autogen","install_component","build_jobs","version","source","extra_sources","type","license","copyright","copyright_extra","pg_majors","per_major","package","control",
            "must_have","trusted","release","make_args","build_depends","runtime_depends",
            "depends","patches","test","arch"];
if (.extensions | type) != "object" then "<top>: extensions must be a map"
else
  .extensions as $x
  | ( $x | to_entries[] | .key as $n | .value as $e
    | (if ($e | type) == "object" and ($e.test | type) == "object" then $e.test else {} end) as $t
  | ( if ($n | test("^[a-z0-9][a-z0-9_-]*$") | not) then ["name: must match ^[a-z0-9][a-z0-9_-]*$"] else [] end )
    + ( if ($e | type) != "object" then ["entry: must be a map"] else
      [ ($e | keys[] | select(. as $k | known | index($k) | not) | "\(.): unknown field"),
        (if ($e.version | isstr and test("^[0-9][A-Za-z0-9.+~]*$")) then empty
         else "version: must be a string matching ^[0-9][A-Za-z0-9.+~]*$" end),
        (if ($e | has("source")) then ($e.source | src_probs("source")[]) else "source: required" end),
        (if ($e | has("extra_sources")) then ($e.extra_sources | extra_probs("extra_sources")[]) else empty end),
        (if ($e | has("license") | not) then "license: required"
         elif ($e.license | isstr) and ($lic | index($e.license)) != null then empty
         else "license: \($e.license | tojson) has no text in extensions/templates/licenses (one of \($lic | join(" ")))" end),
        (if ($e | has("copyright") | not) then "copyright: required (upstream holder lines)"
         else ($e.copyright | copyright_probs("copyright")[]) end),
        (if ($e | has("copyright_extra")) then ($e.copyright_extra | cextra_probs("copyright_extra")[]) else empty end),
        (if (["pgxs","cmake","autotools"] | index($e.type)) != null then empty
         elif ($e | has("type")) then "type: \($e.type | tojson) not supported (pgxs, cmake or autotools)"
         else "type: required" end),
        ($e | field_probs(""; $e.type))[],
        ($e | args_probs("")[]),
        (if ($e | has("build_jobs")) and (($e.build_jobs | type) != "number" or ($e.build_jobs | floor) != $e.build_jobs
                                          or $e.build_jobs < 1 or $e.build_jobs > 64)
         then "build_jobs: must be an integer 1-64" else empty end),
        (if ($e | has("autogen")) and (($e.autogen | type) != "boolean") then "autogen: must be a boolean" else empty end),
        (if ($e | has("install_component")) and (($e.install_component | isstr and test("^[A-Za-z0-9_.-]+$")) | not)
         then "install_component: must match ^[A-Za-z0-9_.-]+$" else empty end),
        (if ($e.pg_majors | type) == "array" and ($e.pg_majors | length) > 0
         then ($e.pg_majors[] | tostring | select(. as $m | $pgm | index($m) | not)
               | "pg_majors: \(.) is not one of \($pgm | join(" "))"),
              ($e.pg_majors | map(tostring) | group_by(.)[] | select(length > 1) | "pg_majors: duplicate entry \(.[0])")
         else "pg_majors: must be a non-empty list" end),
        (if ($e | has("per_major") | not) then empty
         elif ($e.per_major | type) != "object" then "per_major: must be a map"
         else ($e.per_major | to_entries[] | .key as $k | .value as $v
               | (if ($pgm | index($k)) and (($e.pg_majors // []) | map(tostring) | index($k)) then empty
                  else "per_major.\($k): not in pg_majors" end),
                 (if ($v | type) != "object" then "per_major.\($k): must be a map"
                  else ($v | keys[] | select(. as $f | ["version","source","patches","copyright","copyright_extra","extra_sources","cmake_args","configure_args","control","build_depends"] | index($f) | not)
                        | "per_major.\($k).\(.): not allowed (version, source, patches, copyright, copyright_extra, extra_sources, cmake_args, configure_args, control, build_depends only)"),
                       (if ($v | has("build_depends")) and (($v.build_depends | strlist(debname)) | not)
                        then "per_major.\($k).build_depends: must be a list of Debian package names" else empty end),
                       (if ($v | has("control")) then ($v.control | control_probs("per_major.\($k).control")[]) else empty end),
                       ($v | field_probs("per_major.\($k)."; $e.type))[],
                       ($v | args_probs("per_major.\($k).")[]),
                       (if ($v | has("extra_sources")) then ($v.extra_sources | extra_probs("per_major.\($k).extra_sources")[]) else empty end),
                       (if ($v | has("copyright")) then ($v.copyright | copyright_probs("per_major.\($k).copyright")[]) else empty end),
                       (if ($v | has("copyright_extra")) then ($v.copyright_extra | cextra_probs("per_major.\($k).copyright_extra")[]) else empty end),
                       (if ($v | has("version")) and ($v.version | isstr and test("^[0-9][A-Za-z0-9.+~]*$") | not)
                        then "per_major.\($k).version: invalid" else empty end),
                       (if ($v | has("source")) then ($v.source | src_probs("per_major.\($k).source")[]) else empty end),
                       (if ($v | has("patches")) then ($v.patches | patch_probs($n)[]) else empty end)
                  end)) end),
        (if ($e | has("package")) and ($e.package | debname | not) then "package: invalid Debian package name" else empty end),
        (if ($e | has("control") | not) then "control: required (use null for none)"
         elif ($e.control == null) then
           (if ($t.skip_create // "" | isstr and length > 0) then empty
            else "test.skip_create: required when control is null" end)
         elif ($e.control | ident) then empty
         elif ($e.control | type) == "array" then
           (if ($e.control | length) == 0 then "control: list must not be empty"
            elif ($e.control | all(.[]; ident) | not) then "control: every list item must be an identifier (got \($e.control | tojson))"
            elif ($e.control | unique | length) != ($e.control | length) then "control: duplicate entry in list"
            else empty end)
         else "control: must be an identifier, a list of identifiers, or null" end),
        (if ($e | has("arch")) and (["all","any"] | index($e.arch)) == null
         then "arch: must be all (no compiled code) or any (the default)" else empty end),
        (if ($e | has("must_have")) and (($e.must_have | type) != "boolean") then "must_have: must be a boolean" else empty end),
        (if ($e.trusted | type) != "boolean" then "trusted: required boolean" else empty end),
        (if ($e | has("release")) and (($e.release | type) != "number" or ($e.release | floor) != $e.release)
         then "release: must be an integer" else empty end),
        (if ($e | has("make_args")) and (($e.make_args | isstr) | not) then "make_args: must be a string" else empty end),
        (("build_depends","runtime_depends") as $f
         | if ($e | has($f)) and (($e[$f] | strlist(debname)) | not) then "\($f): must be a list of Debian package names" else empty end),
        (if ($e | has("depends")) then
           (if ($e.depends | strlist(isstr)) | not then "depends: must be a list of names"
            else ($e.depends[] | select(. as $d | $x | has($d) | not) | "depends: unknown extension \(.)") end)
         else empty end),
        (if ($e | has("patches")) then ($e.patches | patch_probs($n)[]) else empty end),
        (if ($e | has("test")) then
           (if ($e.test | type) != "object" then "test: must be a map"
            else ($e.test | keys[] | select(. as $k | ["preload","skip_create"] | index($k) | not) | "test.\(.): unknown field") ,
                 (($e.test | to_entries[] | select(.value | isstr | not)) | "test.\(.key): must be a string"),
                 (if ($e.test.preload | isstr) and ($e.test.preload | split(",") | all(test("^[A-Za-z_][A-Za-z0-9_]*$")) | not)
                  then "test.preload: must be comma-separated identifiers" else empty end) end)
         else empty end)
      ] end )
  | .[] | "\($n): \(.)" ),
  ( [ $x | to_entries[] | select(.value | type == "object") | {n: .key, p: pkgname(.key; .value)} ]
    | group_by(.p)[] | select(length > 1)
    | .[0].n as $first | .[1:][] | "\(.n): package: \(.p | tojson) already used by \($first)"
  )
end'

# _ext_cycle_problems NAMED_DEPS_TSV: prints one line naming the nodes stuck in/behind a cycle.
# Input rows: name<TAB>comma-deps (unknown deps are ignored here).
_ext_cycle_check() {
  local -A deps=() done_=()
  local n d progress remaining
  while IFS=$'\t' read -r n d; do
    [ -n "$n" ] && deps[$n]="${d:-}"
  done
  while :; do
    progress=0
    for n in "${!deps[@]}"; do
      [ -n "${done_[$n]:-}" ] && continue
      local ok=1 dd
      for dd in ${deps[$n]//,/ }; do
        [ -n "${deps[$dd]+x}" ] || continue
        [ -n "${done_[$dd]:-}" ] || { ok=0; break; }
      done
      if [ "$ok" = 1 ]; then done_[$n]=1; progress=1; fi
    done
    [ "$progress" = 1 ] || break
  done
  remaining=()
  for n in "${!deps[@]}"; do [ -n "${done_[$n]:-}" ] || remaining+=("$n"); done
  [ "${#remaining[@]}" -eq 0 ] && return 0
  mapfile -t remaining < <(printf '%s\n' "${remaining[@]}" | LC_ALL=C sort)
  printf '%s: depends: cycle involving %s\n' "${remaining[0]}" "${remaining[*]}"
  return 1
}

# ext_validate FILE
ext_validate() {
  local file="${1:?usage: ext_validate FILE}" json out rc=0 pgm lic
  _ext_need_majors || return 1
  if ! json="$(_ext_json "$file" 2>&1)"; then
    printf '%s: <file>: cannot parse YAML: %s\n' "$file" "$json"
    return 1
  fi
  # shellcheck disable=SC2086  # PG_MAJORS is a space-separated list
  pgm="$(printf '%s\n' $PG_MAJORS | jq -R . | jq -sc .)"
  lic="$(find "$_EXT_LICENSE_DIR" -mindepth 1 -maxdepth 1 -type f -printf '%f\n' 2>/dev/null | LC_ALL=C sort | jq -R . | jq -sc .)"
  out="$(jq -r --argjson pgm "$pgm" --argjson lic "$lic" "$_EXT_PKG_JQ $_EXT_VALIDATE_JQ" <<<"$json")" || return 1
  if [ -n "$out" ]; then
    while IFS= read -r line; do printf '%s: %s\n' "$file" "$line"; done <<<"$out"
    rc=1
  fi
  out="$(jq -r '(.extensions // {}) | if type == "object" then to_entries[] | "\(.key)\t\((.value.depends? // []) | if type == "array" then map(tostring) | join(",") else "" end)" else empty end' <<<"$json" | _ext_cycle_check)" || {
    printf '%s: %s\n' "$file" "$out"
    rc=1
  }
  return "$rc"
}

# ext_entry_json FILE NAME NN: merged entry for major NN as compact JSON with sorted keys.
# Returns 1 if NN is not in pg_majors, 2 for an unreadable manifest, 3 for an unknown name.
ext_entry_json() {
  local file="${1:?usage: ext_entry_json FILE NAME NN}" name="${2:?}" nn="${3:?}" json rc=0
  json="$(_ext_json "$file")" || return 2
  jq -cS --arg n "$name" --arg nn "$nn" '
    .extensions[$n] as $e
    | if $e == null then ("unknown extension \($n)\n" | halt_error(3))
      elif (($e.pg_majors // []) | map(tostring) | index($nn)) == null
      then ("\($n) does not support PG major \($nn)\n" | halt_error(1))
      else (($e.per_major // {})[$nn] // {}) as $o
        # deep merge, except that a per_major source replaces the base source whole (its
        # fallback must never be the base release'"'"'s)
        | (($e | del(.per_major)) * ($o | del(.source)))
          + (if ($o | has("source")) then {source: $o.source} else {} end)
      end' <<<"$json" || rc=$?
  return "$rc"
}

# ext_pkg_name FILE NAME: package suffix (manifest `package:` or the default).
ext_pkg_name() {
  local file="${1:?usage: ext_pkg_name FILE NAME}" name="${2:?}" json
  json="$(_ext_json "$file")" || return 2
  jq -re --arg n "$name" "$_EXT_PKG_JQ"'
    .extensions[$n] as $e
    | if $e == null then ("unknown extension \($n)\n" | halt_error(3)) else pkgname($n; $e) end' <<<"$json"
}

# _ext_rows FILE: TSV of every entry, columns as ext_plan (name pkg majors depends must control preload skip control_majors).
_ext_rows() {
  local json
  json="$(_ext_json "$1")" || return 1
  jq -e '.extensions | type == "object"' >/dev/null <<<"$json" ||
    { _ext_err "$1: extensions must be a map"; return 1; }
  jq -r "$_EXT_PKG_JQ"'
    def d: if . == null or . == "" then "-" else . end;
    def ctls: if . == null then [] elif type == "array" then . else [.] end;
    (.extensions // {}) | to_entries[] | .key as $n | .value as $e
    | (if ($e.test | type) == "object" then $e.test else {} end) as $t
    | (($e.pg_majors // []) | map(tostring)) as $ms
    # the control list of each major (per_major.NN.control replaces the base list), their
    # union in first-seen order, and the controls that are not on every major of the entry
    | [ $ms[] as $m | ((($e.per_major // {})[$m] // {}) as $o
        | if ($o | type) == "object" and ($o | has("control")) then $o.control else $e.control end | ctls) ] as $per
    | (($e.control | ctls) + ($per | add // []) | reduce .[] as $c ([]; if index($c) then . else . + [$c] end)) as $union
    | [ $union[] as $c | { c: $c, ms: [ range(0; $ms | length) | select($per[.] | index($c) != null) | $ms[.] ] }
        | select(.ms != $ms) ] as $restricted
    | [ $n,
        pkgname($n; $e),
        (($e.pg_majors // []) | map(tostring) | join(" ") | d),
        (($e.depends // []) | join(",") | d),
        (if $e.must_have == true then "1" else "0" end),
        ($union | join(",") | d),
        ($t.preload | d),
        ($t.skip_create | d),
        ($restricted | map("\(.c):\(.ms | join(","))") | join(";") | d) ] | @tsv' <<<"$json"
}

# ext_plan FILE SELECTION   (all | none | a,b)
ext_plan() {
  local file="${1:?usage: ext_plan FILE SELECTION}" sel="${2:?}"
  local -A row=() dep=() want=() emitted=()
  local -a names=() order=() stack=()
  local n d line deps picked cand ok x rows
  rows="$(_ext_rows "$file")" || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n="${line%%$'\t'*}"
    names+=("$n")
    row[$n]="$line"
    IFS=$'\t' read -r _ _ _ deps _ <<<"$line"
    dep[$n]="$deps"
  done <<<"$rows"
  if ((${#names[@]})); then mapfile -t names < <(printf '%s\n' "${names[@]}" | LC_ALL=C sort); fi

  case "$sel" in
    none) return 0 ;;
    all) stack=("${names[@]}") ;;  # empty for a manifest without entries
    *)
      IFS=, read -r -a stack <<<"$sel"
      for n in "${stack[@]}"; do
        if [ -z "$n" ] || [ -z "${row[$n]+x}" ]; then
          _ext_err "unknown extension '$n'; valid names: ${names[*]}"
          return 1
        fi
      done
      ;;
  esac
  while [ "${#stack[@]}" -gt 0 ]; do
    n="${stack[-1]}"
    unset 'stack[-1]'
    [ -n "${want[$n]:-}" ] && continue
    want[$n]=1
    [ "${dep[$n]}" = "-" ] && continue
    IFS=, read -r -a cand <<<"${dep[$n]}"
    for d in "${cand[@]}"; do
      [ -n "${row[$d]+x}" ] || { _ext_err "$n depends on unknown extension '$d'"; return 1; }
      stack+=("$d")
    done
  done

  # Kahn's algorithm; always take the alphabetically smallest ready node.
  local total=0
  for n in "${names[@]}"; do [ -n "${want[$n]:-}" ] && total=$((total + 1)); done
  while [ "${#order[@]}" -lt "$total" ]; do
    picked=""
    for n in "${names[@]}"; do
      [ -n "${want[$n]:-}" ] || continue
      [ -z "${emitted[$n]:-}" ] || continue
      ok=1
      if [ "${dep[$n]}" != "-" ]; then
        IFS=, read -r -a cand <<<"${dep[$n]}"
        for x in "${cand[@]}"; do [ -n "${emitted[$x]:-}" ] || { ok=0; break; }; done
      fi
      if [ "$ok" = 1 ]; then picked="$n"; break; fi
    done
    [ -n "$picked" ] || { _ext_err "dependency cycle among selected extensions"; return 1; }
    emitted[$picked]=1
    order+=("$picked")
  done
  for n in "${order[@]}"; do printf '%s\n' "${row[$n]}"; done
}

# ext_entry_hashes FILE SELECTION: name<TAB>NN<TAB>sha256 of the merged entry JSON, without
# source.fallback: the fallback is another download location of the same pinned release (the
# primary url and sha256 stay in the hash), so adding or moving one rebuilds nothing.
ext_entry_hashes() {
  local file="${1:?usage: ext_entry_hashes FILE SELECTION}" sel="${2:?}" plan n majors nn h json
  plan="$(ext_plan "$file" "$sel")" || return 1
  [ -n "$plan" ] || return 0
  while IFS=$'\t' read -r n _ majors _; do
    for nn in $majors; do
      json="$(ext_entry_json "$file" "$n" "$nn")" || return 1
      h="$(jq -cS 'del(.source.fallback)' <<<"$json" | sha256sum)"
      printf '%s\t%s\t%s\n' "$n" "$nn" "${h%% *}"
    done
  done <<<"$plan"
}
