# neon-packaging

Bash, Percona-style packaging that turns a [Neon](https://github.com/neondatabase/neon) git ref into
Debian 13 (trixie, amd64) packages and Docker images, then verifies them in three levels.

What you get:

- `neon-postgresql-{14,15,16,17}`, `-dev`, `-neon` (Neon's Postgres extensions) and `-walredo`
  packages, installed under `/opt/neon/vNN`.
- `neon-storage`, `neon-compute-tools` and `neon-local-tools`, installed under `/opt/neon/bin`.
- Third-party extension packages `neon-postgresql-NN-<ext>` (23 pgxs extensions, 89 debs across
  majors 14-17), built from the manifest `common/extensions.yaml`.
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
- Disk: a full build with all 23 extensions used about 34 GB under the build dir (`src/` is the
  bulk), plus Docker images; deps images are about 2 GB each.
- A cold full run of the core stages (all four majors, nothing cached) took about 80 minutes on the
  dev host. A run that rebuilt postgres and neon with the extension stamps current and ran all three
  test levels took about 84 minutes (postgres 7, neon 12, extensions 22, images 3, level 1 35,
  level 2 under 1, level 3 4); an unchanged re-run takes seconds.

## Quickstart

```
./build-all.sh --builddir=$PWD/build
```

This builds all four Postgres majors and Neon from `NEON_REPO`/`NEON_BRANCH`
(see `common/versions.sh`), builds the images, and runs the three test levels. Re-running the same
command is cheap: every stage whose inputs are unchanged logs `up to date, skipping`.

## Flags

`build-all.sh`:

| Flag | Meaning |
|---|---|
| `--builddir=DIR` | Absolute work directory (default `$PWD/build`). |
| `--repo=URL` | Neon git repository (default `NEON_REPO`). |
| `--branch=REF` | Neon branch, tag or sha (default `NEON_BRANCH`). |
| `--pg_majors=A,B,..` | Postgres majors, default `14,15,16,17`. |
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
(`"Name <email>"`), `PG_MAJORS`, `RUST_VERSION`, `PG_SUBMODULE_URL`, `DEBIAN_IMAGE`,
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
| `test-l1` | Level 1: lintian and install/remove/content checks for every deb. `test-results/level1.xml`. |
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
repo/             flat apt repo (Packages, Packages.gz) used by later stages and the images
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
supported major, `neon-postgresql-NN-<pkg>`, installed under `/opt/neon/vNN`. All of them are `pgxs`
builds from a pinned, sha256-checked source tarball, rendered into a Debian source package from the
template in `extensions/templates/pgxs`. The authoritative schema and checks are in
`extensions/lib/manifest.sh` (`ext_validate`); the field list is also at the top of the manifest.

Manifest fields, per entry:

- `version`, `source {url, sha256}`, `type: pgxs`, `pg_majors`, `control` (or `null` with
  `test.skip_create`), `package`, `must_have`, `trusted`, `release`, `make_args`, `build_depends`,
  `runtime_depends`, `depends`, `patches`, `test`, `extra_sources`.
- `license:` and `copyright:` are required: the license needs a DEP-5 text in
  `extensions/templates/licenses/`, and `copyright:` is the list of upstream holder lines, verbatim,
  rendered into `debian/copyright`.
- `arch: all|any` is optional and defaults to `any`; `all` is for pure SQL extensions (no shared
  object, so no dbgsym package).
- `per_major: {NN: {...}}` may override `version`, `source`, `patches` and `copyright` for one major.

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
   `test.skip_create`. Level 1 and level 3 pick the entry up from `extensions/level1.list`.
4. Run `make lint test`, then the integration tests.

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
- Stages and timeouts (minutes): `builder-image` 60, `postgres` 120, `neon` 240, `extensions` 240,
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

## Known limitations

- Only batch (a), the 23 pgxs extensions, exists. Batches b-e (for example postgis, timescaledb,
  pgrx and C++/cmake extensions) are not packaged yet.
- Some manifest entries need build-deps that the `-dev` package does not pull in (`libssl-dev`,
  `libicu-dev`, the `pg_config --libs` set), so they list them in `build_depends`. Follow-up: make
  `neon-postgresql-NN-dev` depend on them.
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
  and `build/source_tarball`, logs, deps images and caches are not pruned.
- The compute image `ENTRYPOINT` has no default `-b`; a standalone `docker run` must pass
  `-b /opt/neon/vNN/bin/postgres` (compose does).
- The manifest records the builder image tag, not its digest.
- `make lint` covers `*.sh` files only.
- Aborted builds: signal forwarding is not implemented; the Jenkins post-cleanup removes labelled
  containers, a local Ctrl-C can leave containers and root-owned files behind.
