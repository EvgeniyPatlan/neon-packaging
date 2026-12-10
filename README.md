# neon-packaging

Bash, Percona-style packaging that turns a [Neon](https://github.com/neondatabase/neon) git ref into
Debian 13 (trixie, amd64) packages and Docker images, then verifies them in three levels.

What you get:

- `neon-postgresql-{14,15,16,17,18,19}`, `-dev`, `-neon` (Neon's Postgres extensions) and `-walredo`
  packages, installed under `/opt/neon/vNN`.
- `neon-storage`, `neon-compute-tools` and `neon-local-tools`, installed under `/opt/neon/bin`.
- Third-party extension packages `neon-postgresql-NN-<ext>`, built from the manifest
  `common/extensions.yaml`: 23 pgxs extensions, postgis (autotools), and h3-pg, pgrouting and
  rdkit (cmake). That is 156 debs across majors 14-19: 26 per major on 14-16, 27 on 17 and 18
  (online_advisor builds for 17 and 18 only) and 24 on 19 (see the known gaps); with Postgres,
  Neon and the tools, a full build is 183 binary debs plus 171 `-dbgsym`.
- A storage image (`<prefix>/neon`) and one compute image per major (`<prefix>/compute-node-vNN`).
- JUnit results for the three test levels and a `build-manifest.json` (with the `extensions` built
  and the `known_gaps`).

Every build step runs in Docker from a locally built builder image, so a laptop and Jenkins build
the same way.

## Prerequisites

Host: `bash`, `git`, and `docker` with the `buildx` plugin (the `images` stage fails early without
it). Nothing else is needed on the host: `docker compose` is **not** required, because level 3 runs
compose inside the `neon-packaging-tools` image; `zstd`, `jq`, `bats` and `shellcheck` also run in
containers.

- Network access is required: base images, `apt`, Rust crates and git sources are fetched. The
  binary build itself (`--build_deb`) runs with `--network=none` against vendored sources. The
  test levels also need the network (level 1 install cases run `apt-get update`; level 3 pulls
  images).
- Disk: a full build with all 27 extensions used about 35 GB under the build dir (`src/` is the
  bulk), plus Docker images. The extensions deps image is about 2.9 GB per major (GDAL, CGAL,
  Boost and friends), and every changed build-dependency set commits a new one.
- A cold full run of the core stages took about 80 minutes on the dev host, measured with four
  majors before Postgres 18 and not re-measured since. With six majors and the builder image
  already present, the 2026-12-09 rebuild took 26 minutes for `postgres` and 14 for `neon`. The `extensions` stage from cold takes about 2 hours: the 23 pgxs extensions about
  22 minutes, postgis, h3-pg and pgrouting together about 9 minutes per major, and rdkit about
  15 minutes per major (14-17 minutes on majors 14-16, 10 on 17; peak about 2.9 GiB RAM at
  `build_jobs: 4`). With the
  extension stamps current, a run that rebuilt postgres and neon and ran all three test levels took
  about 84 minutes (postgres 7, neon 12, images 3, level 1 35, level 2 under 1, level 3 4) with
  five majors; level 1 grows with the package count and the speed to `deb.debian.org`, so with six
  majors plan on about 1.5-2 hours for it. An unchanged re-run takes seconds.

Postgres 18 builds from `EvgeniyPatlan/postgres` (`PG_SUBMODULE_URL`, branch `REL_18_STABLE_neon`)
at the commit Neon's `vendor/postgres-v18` gitlink selects; `v0.4.0` and the `pg19` branch both
select `423967a9d6f`. The 18 extensions take their own pins through `per_major`. Postgres 18 computes
must run with `io_method=sync`: the compute refuses `worker` and `io_uring`. There are no known gaps for 18 in the build.

Postgres 19 (19.0) builds from `EvgeniyPatlan/postgres` branch `REL_19_STABLE_neon` and Neon's
tag `neon-packaging-v0.5.0` on the `pg19` branch (`NEON_BRANCH`); Neon's `vendor/postgres-v19` gitlink
selects the Postgres commit. The 19 extensions take their own pins through `per_major: 19`; five
are not built for 19 (rdkit, pg_hashids, online_advisor) or no longer ship in postgis
(address_standardizer, postgis_tiger_geocoder), see Known limitations. The full build of
2026-12-10 was verified with Neon `pg19` @ `99dca1aaa307e16d0599f0d195a7570d3c23a198` and
Postgres 19 `REL_19_STABLE_neon` @ `cd85af729cb72932fea17b5fdda488faacf43ae9`. In that build, 14-18 have the
same package names, Postgres minors (14.18, 15.13, 16.9, 17.5, 18.7) and extension versions as
`v0.4.0`. The Neon-built debs (`neon-storage`, the tools, `-neon`, `-walredo`) and the `+neon`
suffix of the Postgres debs move from `0.8505` to `0.8529`, because they come from the `pg19` ref.
These Neon components also change behaviour; see "Changes for 14-18 in v0.5.0".
All postgis sources, 18's included, come from `download.osgeo.org`. In the full build the 18
postgis source had come from the snapshot.debian.org fallback (osgeo was failing), so it lacked
`extras/ogc_test_suite`. On 2026-12-10 postgis 18 alone was rebuilt from osgeo (the second try;
osgeo broke off the first): `neon-postgresql-18-postgis_3.6.4.orig.tar.gz` again contains
`extras/ogc_test_suite`, is made from the same pinned upstream tarball (sha256 `ed8dc667…`) as
`v0.4.0`'s, and `build-manifest.json` records the osgeo URL.

Sources this release was verified with, tagged `neon-packaging-v0.5.0` in both forks; `NEON_BRANCH`
and the Jenkins default point at that tag:

- Neon: `EvgeniyPatlan/neon` `pg19` @ `99dca1aaa307e16d0599f0d195a7570d3c23a198`
- Postgres 19: `EvgeniyPatlan/postgres` `REL_19_STABLE_neon` @ `cd85af729cb72932fea17b5fdda488faacf43ae9`
- Postgres 18: `REL_18_STABLE_neon` @ `423967a9d6f7b845e4b3b9d06652c978bccd2c55` (as in `v0.4.0`)

A default run rebuilds exactly these; Neon's `vendor/postgres-vNN` gitlinks select the Postgres
commits, and `pg19` can move without changing it.

The `v0.4.0` release was built from the tag `neon-packaging-v0.4.0` in both forks (Neon
`pg18-pg19` @ `2997362580ffb397510f0efb506a5d0dc664dc0f`); pass it with `--branch=` to rebuild
those sources. To build any other Neon commit, pass a branch, tag or sha with `--branch=` (or `NEON_BRANCH`).

## Changes for 14-18 in v0.5.0

The Postgres minors, extension versions and package set for 14-18 are unchanged from `v0.4.0`.
The Neon components built for them come from Neon `99dca1aaa3` (`pg19`) instead of `2997362580`,
with these changes for 14-18 (the line is where the change is):

- Logical decoding of RM_NEON records builds the base snapshot in fast-forward mode too, as
  upstream `heap_decode()` does since `aaf9e95e876` ("Fix xmin advancement during fast_forward
  decoding"). Neon commit `68d63db0e` (`pgxn/neon_rmgr/neon_rmgr_decode.c`). 16, 17 and 18:
  `neon_rmgr.so` ships in `neon-postgresql-NN-walredo`, and its decode code is compiled only from
  16 on. Before, a slot advanced in fast-forward mode
  (`pg_replication_slot_advance()`, or a consumer that fast-forwards) could move its
  `catalog_xmin` too early, so VACUUM could remove catalog rows that decoding still needed (seen as
  "pg_attribute catalog is missing 1 attribute(s)"). Now such a slot's `catalog_xmin` advances
  later, as in upstream Postgres: expect it to trail further behind than with `v0.4.0`, and catalog
  bloat to be held a little longer while the slot lags.
- The storage binaries (`neon-storage`: pageserver, safekeeper and the tools) also decode and
  serve Postgres 19. For 14-18 they behave as before: the WAL record formats they store for 14-18
  are unchanged (pinned by a golden-bytes test), and the multixact code was refactored for 19's
  64-bit offsets but gives the same offsets, pages and segment names for 14-18.

## Changes for 14-17 in v0.4.0

The Postgres minors, extension versions and package set for 14-17 are unchanged from `v0.3.1`. The
Neon components built for them (`neon-storage`, the `-neon` extension, `-walredo` and the compute
tools) are not: they come from the newer Neon ref and carry these behaviour fixes.

Verified against Neon `2997362580` (the line is where the fix is):

- walredo forgets the cached sizes of the other forks on each request (`pgxn/neon_walredo/walredoproc.c`). All majors.
- walproposer picks the donor again on every vote count, and a disconnected safekeeper's term history is emptied (`pgxn/neon/walproposer.c`). All majors.
- The commit decoder skips the GID of a prepared transaction before reading the replication origin, so the origin progress the pageserver stores for such commits changes from now on (`libs/postgres_ffi/src/walrecord.rs`). All majors.
- A lazy basebackup includes the current CLOG, multixact-offsets and multixact-members segments (`pageserver/src/basebackup.rs`). All majors.
- `drop_dbdir` marks the database's rel_size_v2 relations as dropped (`pageserver/src/pgdatadir_mapping.rs`). Only timelines not in Legacy rel-size mode.
- The generated pg_control always has `data_checksum_version = 0` (`libs/postgres_ffi/src/xlog_utils.rs`). All majors; matters only for imported data that had checksums.
- The WAL-log LSN of an evicted page is the end of the last record, `XactLastRecEnd` (`pgxn/neon/pagestore_smgr.c`). 17 only (the `-neon` extension).
- `import_datadir` and `import_pgdata` decode pg_control with the timeline's own major; 17 was decoded with the v14 layout (`pageserver/src/import_datadir.rs`, `pageserver/src/tenant/timeline/import_pgdata/importbucket_client.rs`). 17 affected.
- RM_NEON records that register a visibility-map block are refused at ingestion (`libs/wal_decoder/src/decoder.rs`). 16 and 17. The 16 and 17 sources only register heap blocks in RM_NEON records, so it should not trigger, but it is a new way for ingestion to fail.

## Quickstart

```
./build-all.sh --builddir=$PWD/build
```

For a step-by-step guide to installing the packages, starting Neon with `neon_local` or the
images, checking that it works, and running the tests, see
[docs/run-and-test-guide.md](docs/run-and-test-guide.md).
For how this repository is laid out, how a build works inside, and how to make changes and
releases, see [docs/repository-guide.md](docs/repository-guide.md).

This builds all six Postgres majors and Neon from `NEON_REPO`/`NEON_BRANCH`
(see `common/versions.sh`), builds the images, and runs the three test levels. Re-running the same
command is cheap: every stage whose inputs are unchanged logs `up to date, skipping`.

## Flags

`build-all.sh`:

| Flag | Meaning |
|---|---|
| `--builddir=DIR` | Absolute work directory (default `$PWD/build`). |
| `--repo=URL` | Neon git repository (default `NEON_REPO`). |
| `--branch=REF` | Neon branch, tag or sha (default `NEON_BRANCH`). |
| `--pg_majors=A,B,..` | Postgres majors, default `14,15,16,17,18,19`. |
| `--extensions=SEL` | `all` (default), `none` or `a,b,..` (names from `common/extensions.yaml`, closed over `depends:`). |
| `--stages=a,b,..` | Stages to run, always executed in canonical order. Default: all. |
| `--force` | Ignore stamps and re-run every selected stage. |
| `--dry_run` | Print `would run: <stage> (<reason>)` for each stage; execute nothing. |
| `--list_stages` | Print the stage names. |
| `--help` | Usage. |

The `neon` stage always builds **all** Postgres majors, whatever `--pg_majors` says:
`postgres_ffi` compiles against the headers of every major and `neon-storage` depends on every
walredo package.

Environment overrides (defaults in `common/versions.sh`): `NEON_REPO`, `NEON_BRANCH`,
`IMAGE_PREFIX` (`neon-packaging`), `DEB_RELEASE_NEON`, `DEB_RELEASE_PG` (both `1`), `MAINTAINER`
(`"Name <email>"`), `PG_MAJORS`, `RUST_VERSION`, `PG_SUBMODULE_URL` (default `https://github.com/EvgeniyPatlan/postgres.git`), `DEBIAN_IMAGE`,
`DEBIAN_SLIM_IMAGE` and the `L3_*` image pins. Packaging-only changes keep the same deb version;
bump `DEB_RELEASE_PG` / `DEB_RELEASE_NEON` to publish a new revision of the same source version.

### The `--extensions` flag

- **Subset prunes the rest:** a subset `--extensions=a,b` makes the build exactly that subset (plus
  what it `depends:` on). The `extensions` stage prunes the debs of every other extension from
  `build/deb` and `build/repo`; `--extensions=all` brings them back. Narrowing `--pg_majors` prunes
  the same way (the debs of the dropped majors go).
- **EXTENSIONS must match:** the selection is part of the `extensions` stage hash, and the later
  stages consume its output. Pass the same `--extensions` on every call that shares a build dir, and
  in Jenkins the `EXTENSIONS` parameter is passed to every stage call for that reason.
- `none` builds no extension packages; the images then ship Postgres and the Neon extensions only.

## Stages

Run in this order; each is stamped in `$BUILDDIR/.stamps` with a hash of its inputs (repo, branch,
majors, its own scripts, and the outputs of earlier stages it consumes). A stage is skipped only if
the hash matches and all recorded outputs still exist. When a stage does run, it removes the
outputs its previous stamp recorded and the new run did not produce (see Known limitations).

| Stage | What it does |
|---|---|
| `builder-image` | Builds `neon-builder:trixie-<hash>` (Debian 13, pinned Rust, debhelper, lintian, ...). |
| `postgres` | Per major: source tarball and source deb, then binary debs `neon-postgresql-NN` and `-dev`. |
| `neon` | Source package and binary debs: `neon-storage`, `neon-compute-tools`, `neon-local-tools`, and `-neon` / `-walredo` per major. |
| `extensions` | Per major, builds the selected third-party extension packages (see Extensions). Writes `extensions/` under the build dir. |
| `images` | Builds the storage and compute images from the debs and saves them as `.tar.zst`. |
| `test-l1` | Level 1: lintian, RUNPATH/RPATH (every ELF: only `/opt/neon/vNN/lib` of its own major) and install/remove/content checks for every deb. `test-results/level1.xml`. |
| `test-l2` | Level 2: a running `neon_local` stack from the debs. `test-results/level2.xml`. |
| `test-l3` | Level 3: the built images run by upstream's docker-compose against minio. `test-results/level3.xml`. |

The `postgres`, `neon` and `extensions` stages each use three containers: a networked one that fetches sources and
builds the source package; a kept one that installs the Build-Depends and is committed as a deps
image `neon-deps:...`; and a `--network=none` one that runs the binary build from that image.

The `extensions` stage needs the `neon-postgresql-NN-dev` debs of the majors it builds. It batches
per major: for each major, the extensions whose per-(extension, major) sub-stamp
(`.stamps/ext/<name>-NN`) is not current go through the three containers as one batch
(`extensions/run-batch.sh`), so an unchanged extension is skipped and an edited one rebuilds alone.

Postgres is configured without Debian hardening flags: the rules file runs `configure` under
`env -u CFLAGS -u CPPFLAGS -u CXXFLAGS -u LDFLAGS` and sets exactly
`CFLAGS='-O2 -g3 -fsigned-char'`.

## Output layout

Under `$BUILDDIR` (everything is owned by the invoking host user):

```
source_tarball/   source tarballs
source_deb/       .dsc and source packages (Postgres, Neon and one per extension and major)
deb/              binary .deb files (including -dbgsym), extensions as neon-postgresql-NN-<pkg>
repo/             flat apt repo: the debs (Packages, Packages.gz) used by later stages and the images,
                  plus the source package of every deb in it (Sources, Sources.gz)
images/           <name>_<version>.tar.zst and .tag for the storage and compute images
logs/             one log per stage (<stage>.log), logs/ext/<name>-NN-<phase>.log per extension,
                  plus logs/level2 and logs/level3 on failure
extensions/       plan.tsv, entry-hashes.tsv, results-NN-<phase>.tsv, built-NN.list,
                  known_gaps.tsv, level1.list and <name>-NN.properties (per-extension metadata)
test-results/     level1.xml level2.xml level3.xml (JUnit)
src/              neon checkout and build trees
.stamps/          stage stamps
build-manifest.json   neon repo/ref/sha, postgres submodule shas, packages, extensions, known_gaps, images,
                      builder image
build-all.properties  NEON_REPO, NEON_REF, BUILDER_IMAGE
neon-postgresql-NN.properties, neon.properties   per-product metadata
```

Image tags are `$IMAGE_PREFIX/neon:<version>` and `$IMAGE_PREFIX/compute-node-vNN:<version>`.

## Extensions

`common/extensions.yaml` lists the third-party Postgres extensions; each becomes one package per
supported major, `neon-postgresql-NN-<pkg>`, installed under `/opt/neon/vNN`. Each is built from a
pinned, sha256-checked source tarball and rendered into a Debian source package from the templates
in `extensions/templates`: `common/` (control, copyright, install guard), then the `rules` of its
type. The authoritative schema and checks are in `extensions/lib/manifest.sh` (`ext_validate`);
the field list is also at the top of the manifest.

Extension types:

- `pgxs`: `make` and `make install` with `PG_CONFIG=/opt/neon/vNN/bin/pg_config` (23 entries).
- `cmake`: `cmake -GNinja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/opt/neon/vNN
  -DPostgreSQL_CONFIG=...`, then `cmake --build` and `cmake --install` (h3-pg, pgrouting, rdkit).
  `cmake` and `ninja-build` are added to Build-Depends automatically.
- `autotools`: `./configure --prefix=/opt/neon/vNN --with-pgconfig=...`, `make`, `make install`
  (postgis). With `autogen: true`, `./autogen.sh` runs first, and `autoconf`, `automake`,
  `libtool` and `pkg-config` are added to Build-Depends automatically.

Do not list the automatically added tools in `build_depends`.

Manifest fields, per entry:

- Required: `version`, `source {url, sha256, fallback?}`, `type` (`pgxs | cmake | autotools`), `pg_majors`,
  `license`, `copyright`, and `control`.
- `control` is one control name, a list of them (one package that ships several extensions, e.g.
  postgis's seven), or `null` with `test.skip_create`. `trusted: true` applies to all of them. A
  listed control missing after install fails level 1 (its `create-extension` case), naming it;
  for a `trusted: true` entry the build's trusted step already fails on it.
- `license:` needs a DEP-5 text in `extensions/templates/licenses/`. `copyright:` is the list of
  upstream holder lines, verbatim, rendered into `debian/copyright`.
- `copyright_extra: [{files, copyright, license}]`: one more `debian/copyright` stanza per bundled
  third-party component (code linked in statically, vendored sources), placed between `Files: *`
  and `Files: debian/*`; each license text is added once (rdkit: InChI, Avalon, coordgenlibs,
  maeparser, pubchem-align3d on 17, Catch2).
- Optional: `package`, `must_have`, `trusted`, `release`, `make_args` (pgxs), `build_depends`,
  `runtime_depends`, `depends`, `patches`, `test`, `extra_sources`, `arch` (`any` by default; `all`
  is for pure SQL extensions, with no shared object and no dbgsym package).
- `cmake_args` (cmake) and `configure_args` (autotools): one string, appended to the cmake or
  configure line. Only `A-Za-z0-9_=./:,+@ -` and spaces are allowed; `$(CURDIR)` (the unpacked
  source root) is the only `$` token.
- `autogen` (autotools): run `./autogen.sh` before `configure`.
- `install_component` (cmake): passed as `cmake --install --component <name>`, for projects whose
  full install puts more than the extension into the prefix (rdkit: `pgsql`).
- `build_jobs` (1-64): caps the parallelism (`dpkg-buildpackage -jN` and `cmake --build
  --parallel N`) instead of using every CPU (rdkit: 4).
- `extra_sources: [{url, sha256, dest, extract?}]`: extra files fetched into the source package,
  `dest` relative to the source root; a `dest` that would leave the unpacked tree (through a
  symlink the upstream tarball put there) is refused. With `extract: true` the `.tar.gz` is member-checked
  (absolute paths, `..` and links that point out of `dest` are refused), unpacked into a temp dir
  with its top level stripped, its links checked again on disk, and moved to `dest`, which must
  be absent or empty. The deb phase runs with `--network=none`, so everything a cmake or configure
  step would download must be an extra source.
- `source.fallback: {url, sha256}`: a second location of the same release (postgis: Debian's
  `+dfsg` orig tarball on snapshot.debian.org). It is tried only when the primary download fails
  after curl's retries, and the log says which source was used (`source from ...`). It must have
  the primary's top-level directory (its file name without the archive suffix), and for an
  autotools entry without `autogen` a `configure` script; a sha256 mismatch on either source is
  a hard failure. The fallback is left out of the entry hash, so adding one rebuilds nothing.
  **postgis fallback:** it is used only when `download.osgeo.org` fails (the log then says
  `postgis vNN: source from the fallback ...`, and `build-manifest.json` records the snapshot URL
  as `source_url`). Debian's `+dfsg` tarball has the same tree as osgeo's except that it lacks
  `extras/ogc_test_suite`, so the orig tarball (`neon-postgresql-NN-postgis_<ver>.orig.tar.*`) and
  the source package differ from a build that used osgeo, under the same version. A release
  build should take postgis from osgeo on every major.
- `per_major: {NN: {...}}` may override `version`, `source`, `patches`, `copyright`,
  `copyright_extra`, `extra_sources`, `cmake_args` and `configure_args` for one major. It is
  merged over the entry with jq's recursive merge (`*`): maps merge key by key, except `source`,
  which a per-major `source` replaces whole (so the base release's `fallback` never applies to
  another release), while lists and strings replace the base value entirely (a per-major
  `cmake_args` must repeat every flag it still needs).

### cmake and autotools entries (batches b and c)

- **postgis is a must-have.** postgis 3.3.3 (14-16), 3.5.0 (17), 3.6.4 (18) and 3.7.0 (19) are one package,
  `neon-postgresql-NN-postgis`, with all seven controls on 14-18 and four on 19 (`postgis`, `postgis_raster`,
  `postgis_topology`, `postgis_sfcgal`, `postgis_tiger_geocoder`, `address_standardizer`,
  `address_standardizer_data_us`), all trusted. A postgis failure on any major fails the stage;
  h3-pg and pgrouting (`depends: [postgis]`) become `depends` gaps on that major. The loaders
  (`shp2pgsql`, `raster2pgsql`, ...) and their man pages stay, under
  `/opt/neon/vNN/{bin,share/man/man1}`, and are linked with `-rpath,/opt/neon/vNN/lib` so they load
  neon's `libpq` rather than Debian's `libpq5`.
- **Distro SFCGAL.** postgis is built against trixie's SFCGAL 2.0.0 (`libsfcgal-dev`,
  `--with-sfcgal=/usr/bin/sfcgal-config`), not upstream compute's pinned SFCGAL 1.3.10 (14-16) and
  1.4.1 (17): both of those fail to build against trixie's CGAL 6. The output of the SFCGAL
  functions may differ from upstream's.
- **Distro C libraries.** GEOS, PROJ, GDAL, json-c, protobuf-c, Boost and Eigen come from the
  Debian mirror: their `-dev` packages are build-depends, and the runtime libraries reach the debs
  through `${shlibs:Depends}` (the compute images get them from the mirror the same way).
- **Static h3.** h3-pg 4.1.3 links the h3 C library (v4.1.0) statically into `h3.so` and
  `h3_postgis.so`. The h3 tarball is an extracted extra source, and cmake is pointed at it with
  `-DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFETCHCONTENT_SOURCE_DIR_H3=...`, so nothing is downloaded
  at build time. h3-pg's upstream URL (zachasme) returns 404; the manifest uses the postgis/h3-pg
  URL, which serves the same bytes.
- **rdkit** 2023.03.3 (14-16) and 2024.09.1 (17, 18) installs only its PostgreSQL cartridge
  (`install_component: pgsql`, with RDKit linked in statically); a full install would add about
  180 MB of RDKit libraries. Its cmake-time downloads (InChI, Avalon, pubchem-align3d, maeparser,
  coordgenlibs, Catch2) are extra sources: InChI, Avalon and pubchem sit under `neon-externals/`
  and cmake fetches them through `file://` URLs, because `file(DOWNLOAD)` of a file onto itself
  truncates it.
- **gcc 14 and lintian workarounds** (trixie's gcc 14 makes `-Wint-conversion` an error):
  - postgis 3.3.3 (14-16): a patch installs `postgis_restore.pl` as an executable script; 3.3.3
    installs it 0644 and lintian flags `script-not-executable`.
  - pgrouting 3.4.2 (14-16): a patch drops two `DatumGetCString()` wrappers around
    `SPI_getvalue()`.
  - rdkit 2023.03.3 (14-16): `-DCMAKE_C_FLAGS_INIT=-Wno-error=int-conversion` (PG16's inline
    `DatumGetPointer()` trips it). The `_INIT` variant keeps dpkg-buildflags' hardening flags,
    which `-DCMAKE_C_FLAGS` would replace.

### Failure rules

- A `must_have: true` extension that fails on any major fails the stage.
- A dependent of a failed dependency becomes a `depends` gap (it is not built for that major).
- Any other failure is a **known gap**: it is recorded in `extensions/known_gaps.tsv` and in
  `build-manifest.json` (`known_gaps`), and the stage succeeds.
- Docker-level failures (rc 125/126/127, or no result recorded for the batch) fail the stage: they say
  nothing about the extensions, so they are never turned into gaps.
- **Gaps are retried:** known gaps are retried on every run (the stage stays stale while any exists);
  everything else is skipped by its sub-stamp.

### Adding an extension

1. Add an entry to `common/extensions.yaml`: pin the source with its sha256, set `license` and
   `copyright` from the upstream files at that version, the `pg_majors`, `control`, and dependencies.
2. Build just that extension:
   `./build-all.sh --builddir=$PWD/build --stages=postgres,extensions --extensions=<name>`
   (the manifest is validated first; an invalid entry fails before any build).
3. If it needs preloading or cannot `CREATE EXTENSION` standalone, set `test.preload` or
   `test.skip_create`. Level 1 and level 3 pick the entry up from `extensions/level1.list`, with
   one case per control.
4. Run `make lint test`, then the integration tests.

### Adding a cmake extension

1. Set `type: cmake` and start from the upstream compute Dockerfile's cmake line. Drop what the
   template already passes (`-GNinja`, `CMAKE_BUILD_TYPE`, `CMAKE_INSTALL_PREFIX`,
   `PostgreSQL_CONFIG`) and put the rest in `cmake_args`.
2. Make it offline: every `FetchContent`, `ExternalProject` or `file(DOWNLOAD)` becomes an
   `extra_sources` item (`extract: true` for tarballs), pointed at with
   `-DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFETCHCONTENT_SOURCE_DIR_<DEP>=$(CURDIR)/<dest>` or the
   project's own URL variable (`file://$(CURDIR)/...`). A missed download fails the deb phase,
   which has no network.
3. If `cmake --install` installs more than the extension (libraries, headers, files under
   `/usr/local`), set `install_component`. The install guard fails the build on anything outside
   `debian/tmp/opt/neon/vNN`, naming the path.
4. List the library `-dev` packages in `build_depends` (not `cmake` or `ninja-build`; never
   `libboost-all-dev`, use the individual `libboost-*-dev` packages), and set `build_jobs` if the
   compile is memory-hungry.
5. Build it as above, then check `logs/ext/<name>-NN-deb.log` for the cmake summary.

### Overrides and trixie patches

Local fixes live in `extensions/overrides/<name>/patches/` (and `debian/` files in
`extensions/overrides/<name>/debian/`), referenced from the entry's `patches:`. Each patch carries a
header comment saying what it fixes and when to drop it. Two exist today: pgaudit for v17 (neon's
patch re-diffed without fuzz, which dpkg-source does not accept) and the pg_partman python3 shebang
(trixie has no `python` command). Patches under `compute/patches/` come from the neon checkout.

### Running `extension_builder.sh` by hand

```
source common/versions.sh; source common/common-functions.sh
B=$PWD/build; IMG=$(builder_image_tag)
# pgvector for Postgres 17; the -dev deb must already be in $B/repo
common/run-in-docker.sh "$IMG" "$B" -- /packaging/extensions/extension_builder.sh \
  --builddir=/build --name=pgvector --pg_major=17 \
  --install_deps=1 --get_sources=1 --build_src_deb=1
```

Flags are those of the other builders plus `--name=EXT` (and `--pg_major`). `EXT_MANIFEST` and
`EXT_OVERRIDES_DIR` override the manifest and overrides directory (the unit tests do).

## Running one builder by hand (Percona style)

Each product has a builder script with the usual Percona stages, run inside the builder image via
`common/run-in-docker.sh`, which mounts this repo read-only at `/packaging` and the build dir at
`/build`, and chowns the build dir to you afterwards:

```
source common/versions.sh; source common/common-functions.sh
B=$PWD/build
IMG=$(builder_image_tag)     # build it first: ./build-all.sh --builddir=$B --stages=builder-image

# Postgres 17: install deps, fetch sources, build the source deb
common/run-in-docker.sh "$IMG" "$B" -- \
  /packaging/postgres/postgres_builder.sh --builddir=/build --pg_major=17 \
  --install_deps=1 --get_sources=1 --build_src_deb=1
```

Builder flags (`common/common-functions.sh`): `--builddir` (required, absolute), `--repo`,
`--branch`, `--ref_sha` (optional 40-hex commit; when given, exactly that commit is built and
`--branch` is only recorded, `build-all.sh` always passes the sha it resolved; by hand a branch
name alone works), `--pg_major` (postgres builder only), `--install_deps=0|1`, `--get_sources=0|1`,
`--build_src_deb=0|1`, `--build_deb=0|1`, `--help`. For the `neon` builder, set `PG_MAJORS` and use
`/packaging/neon/neon_builder.sh`; it needs the `neon-postgresql-NN-dev` debs in `$B/repo`.
`build-all.sh` adds the deps-image and `--network=none` handling on top of this; by hand, the
`--build_deb=1` step runs wherever you run it.

## Jenkins

`jenkins/Jenkinsfile` is a declarative pipeline with one Jenkins stage per `build-all.sh` stage
(calls `./build-all.sh --builddir="$WORKSPACE/build" --stages=<stage>`), so Jenkins gets the same
stamps and resume behavior as a local run.

- Agent: a label (parameter `AGENT_LABEL`, default `docker`) with `bash`, `git`, and Docker including
  buildx. The Jenkins user must be able to use the Docker socket.
- Stages and timeouts (minutes): `builder-image` 60, `postgres` 120, `neon` 240, `extensions` 360,
  `images` 60, `test-l1` 60, `test-l2` 60, `test-l3` 60.
- Parameters: `AGENT_LABEL`, `NEON_REPO`, `NEON_BRANCH`, `EXTENSIONS` (default `all`), `FORCE`. There is
  no majors parameter: the stages run as separate `--stages=X` calls and `neon` always needs every
  major, so Jenkins builds all of them (`--pg_majors` stays available for local runs).
  `EXTENSIONS` is passed as `--extensions="$EXTENSIONS"` to every call. It is part of the `extensions`
  stage hash only; the later stages consume that stage's output, so a call with a different value
  would rebuild or prune the extension debs the other calls rely on.
- `NEON_BRANCH` is resolved to a commit sha (`git ls-remote`) before any stage runs, and the sha is
  part of every stage hash, so a branch that moved since the last build rebuilds instead of
  silently skipping.
- Every container the repo starts carries the label `neon-packaging.build=$BUILD_TAG` (`local`
  outside Jenkins). A `post { cleanup }` step removes labelled containers and the level 3 compose
  project's containers, and chowns `build/` back to the Jenkins user.
- `disableConcurrentBuilds()` is set because `test-l3` binds fixed host ports (see below).
- After each build it publishes `build/test-results/*.xml` through the `junit` step and archives
  `source_tarball`, `source_deb`, `deb`, `images`, `extensions`, `logs` and `build-manifest.json`.
- Keep the workspace between builds (do not wipe it) to benefit from stamps and the deps images.

## Tests

- `make lint`: shellcheck over all `*.sh`, run in the `neon-packaging-tools` container.
- `make test`: the bats unit tests (`tests/unit`).
- `make test-integration`: the Docker-heavy bats tests (`tests/integration`); `TESTS=<path>` selects
  a file. They use prebuilt build dirs under `build/`: `build/it-neon` for the level 1/2/3 and
  images tests, with the overrides `LEVEL1_IT_BUILDDIR`, `LEVEL2_IT_BUILDDIR`, `LEVEL3_IT_BUILDDIR`
  and `IMAGES_IT_BUILDDIR`; `postgres.bats` and `neon.bats` use fixed `build/it-postgres` and
  `build/it-neon`, and `extensions.bats` uses `build/it-ext`. **Integration build dirs:**
  `make test-integration` forwards the four `*_IT_BUILDDIR` variables into the tools container, e.g.
  `make test-integration TESTS=tests/integration/level1.bats LEVEL1_IT_BUILDDIR=$PWD/build`.
- The unit tests cover the manifest, the stage and the builder; level 1 and level 3 cover the
  extension packages (level 3 creates every extension, see Known limitations).

## Neon's own checks

`tests/neon-checks.sh` runs Neon's own test suites against a Neon source clone, apart from the
packages, so a baseline can be recorded and compared later. It is not a stage of `build-all.sh`.

```bash
tests/neon-checks.sh --neon-src=$HOME/neon --builddir=$PWD/build --majors="14 15 16 17 18 19" \
  [--expect-sha=SHA]
```

- The clone needs its `vendor/postgres-vNN` submodules checked out. `--expect-sha` fails the run
  unless `HEAD` is that commit (a full sha or a prefix of it).
- Every case runs in Neon's CI image `NEON_BUILD_TOOLS_IMAGE` (`common/versions.sh`), as the host
  user, with the clone at `/neon` and the network on. The cases are `build`
  (`make BUILD_TYPE=release "CARGO_BUILD_FLAGS=--locked --features=testing"`, then
  `./scripts/pysync`), `nextest` (as Neon's CI: `NEXTEST_RETRIES=3`, `cargo nextest run --workspace
  --release --locked --features testing` for every package except `pageserver`, then for
  `pageserver` with the `tokio-epoll-uring` io engine; unlike CI, with `--no-fail-fast` so every
  failing test is listed, without `test_real_gcs`, which needs a real bucket in `GCS_TEST_BUCKET`,
  and in a container with `--security-opt seccomp=unconfined`, since Docker's default profile
  denies io_uring) and one `pg_regress:vNN` per major
  (`./scripts/pytest test_runner/regress/test_pg_regress.py::test_pg_regress -n4` with
  `DEFAULT_PG_VERSION=NN`). A failed build fails the other cases without running them; a failed
  major does not stop the next one. `--locked` keeps the clone's `Cargo.lock` as it is.
- Results go to `build/test-results/neon-checks.xml` and each case's full output to
  `build/logs/neon-checks/<case>.log`. After each `pg_regress` case the text files of the clone's
  `test_output/` (`regression.diffs`, `regression.out`, logs) are copied to
  `build/logs/neon-checks/pg_regress-vNN/`; `test_output/` is emptied before each major. The
  script exits 0 only when every case passed.
- `--test-output-dir=DIR` (or `NEON_CHECKS_TEST_OUTPUT_DIR`; the flag wins) bind-mounts the absolute
  host directory `DIR`, e.g. on tmpfs, over the clone's `test_output/`; only `DIR/neon-checks-test_output` is used and emptied
  and copied from there. Use it when the host disk is over 80% full: Neon's pageserver then logs
  disk-usage eviction warnings and every test's log check fails. Default: `test_output/` in the clone.
- `target/`, the cargo registry and the poetry virtualenv live on the docker volume
  `neon-checks-target-<first 12 chars of the sha>`, kept between runs of that commit; remove it
  with `docker volume rm` when done. The clone gets Neon's usual gitignored outputs (`build/`,
  `pg_install/`, `test_output/`) and an empty `target/` mount point.
- A cold run builds Postgres 14 to 19 and the whole Neon workspace and takes hours.

## Known limitations

Known gaps on Postgres 19 (the extension is not built for 19; 14-18 are unaffected):

| Extension | Reason |
|---|---|
| `rdkit` | no Postgres 19 support upstream as of 2026-12 |
| `pg_hashids` | no Postgres 19 support upstream as of 2026-12 |
| `online_advisor` | upstream's newest commit (e24652f, "Port to PG19", 2026-03) does not build against 19: `online_advisor.c:638:78: error: 'QueryDesc' has no member named 'totaltime'` and `online_advisor.c:810:40: error: too many arguments to function 'InstrAlloc'` |
| `address_standardizer` (and `address_standardizer_data_us`) | moved to their own upstream repositories in postgis 3.7.0; the postgis 19 package ships four controls |
| `postgis_tiger_geocoder` | moved to its own upstream repository in postgis 3.7.0; the postgis 19 package ships four controls |

- On 19, postgis 3.7.0 is built against trixie's SFCGAL 2.0.0 like 14-18; the `postgis_sfcgal`
  functions that need SFCGAL 2.3 exist but raise an error when called.

- Batches (a) to (c) exist: the 23 pgxs extensions, h3-pg, pgrouting, rdkit and postgis. Batches
  (d) (pgrx/Rust extensions) and (e) (timescaledb, plv8, pg_duckdb, pgbouncer and other heavy or
  non-extension components) are not packaged yet; level 3 still strips their preloads.
- The extensions deps image is about 2.9 GB per major and rdkit takes about 15 minutes per major,
  so a cold `extensions` stage takes about 2 hours (Jenkins allows 360 minutes).
- No regression suites of the extensions run (`make installcheck` and the like); level 1 checks the
  packages and level 3 creates the extensions.
- Extension builds are serial (one extension after another, one major after another).
- Compute exists only as an image; the debs ship no compute units or users. Storage systemd units
  are installed disabled and not started.
- Debian 13, amd64 only. GitHub Actions wrapper and upstream sync tooling come later.
- `test-l3` binds fixed host ports `9000 9001 9898 7676 7677 7678 50051 55433 3080`, so two level-3
  runs cannot share one host, and the stage fails if any of them is busy. The Jenkinsfile uses
  `disableConcurrentBuilds()`, which only covers that job; other jobs on the same agent can collide.
- Level 3 uses digest-pinned `bitnamilegacy` minio images (an archived project) and strips only
  the preloads of what is not built: `timescaledb` and `pgx_ulid` from upstream's compute spec.
  `pg_cron` stays preloaded when it is built. Level 3 creates every extension except `pgaudit` and
  `pgauditlogtofile`, because the compose setup leaves audit disabled.
- `pageserver --version` reports failpoints because upstream's default cargo features enable them.
- The Jenkinsfile has only been checked by text parsing and a Groovy syntax parse. Run the declarative
  linter once on a real Jenkins before relying on it.
- Deps images (about 2 GB each, `neon-deps:*`) are never pruned and accumulate. Debs and images are
  pruned only as described above and below.
- The Neon ref must use the Rust version pinned as `RUST_VERSION`; the build fails before compiling
  if `rust-toolchain.toml` disagrees.
- Pruning is limited to what a stage itself recorded: when a stage re-runs and succeeds, the outputs
  its previous stamp lists (debs in `build/deb`, image tarballs and tags in `build/images`) that the
  new run did not produce are removed, and `build/repo` is then made to match `build/deb` (`build-all.sh`
  mirrors `repo/` to `deb/` when a stage re-runs; the builders' own `repo/` refresh only adds). Files not
  recorded by any stamp (debs from before stamps existed, a hand-built deb, a stage that failed
  halfway) are never touched, so a build dir that predates this behavior may still hold old versions;
  remove them by hand or use a clean build dir. Source packages and tarballs in `build/source_deb`
  and `build/source_tarball`, logs, deps images and caches are not pruned; `build/repo` does prune
  its source packages, keeping exactly those of the debs it holds (`publish_sources`).
- Distribute `build/repo` whole, sources included. Several binaries statically link third-party
  code whose licence asks for the corresponding source (rdkit bundles InChI, whose licence is
  LGPL-style); each source package carries that code in its orig tarball, with the vendored
  extra sources. Use the repo with `deb [trusted=yes] file:/path/to/repo ./` and
  `deb-src [trusted=yes] file:/path/to/repo ./`, then `apt-get source neon-postgresql-17-rdkit`.
  A deb whose source package is missing (version mismatch, by-hand build) is logged as
  `WARN: no source package for <pkg> <version>` and does not fail the stage.
- The compute image `ENTRYPOINT` has no default `-b`; a standalone `docker run` must pass
  `-b /opt/neon/vNN/bin/postgres` (compose does).
- The manifest records the builder image tag, not its digest.
- `make lint` covers `*.sh` files only.
- Aborted builds: signal forwarding is not implemented; the Jenkins post-cleanup removes labelled
  containers, a local Ctrl-C can leave containers and root-owned files behind.
