# neon-packaging repository guide

This guide is for people who work on this repository: what is where, how a build works inside,
how to change things safely, and how a release is made. To install and try what the repository
builds, read [run-and-test-guide.md](run-and-test-guide.md). The [README](../README.md) is the
full reference for flags, the extension manifest and known limitations.

## Contents

1. [What the repository does](#1-what-the-repository-does)
2. [Layout](#2-layout)
3. [How a build works](#3-how-a-build-works)
4. [Everyday commands](#4-everyday-commands)
5. [Making changes](#5-making-changes)
6. [Rebuilding only part of a build](#6-rebuilding-only-part-of-a-build)
7. [Making a release](#7-making-a-release)
8. [Rules that prevent expensive mistakes](#8-rules-that-prevent-expensive-mistakes)

## 1. What the repository does

`neon-packaging` is a bash pipeline that takes one git ref of Neon and turns it into:

- Debian 13 (trixie, amd64) packages for Neon, Neon's Postgres 14–19, and up to 27 third-party
  extensions per major;
- one storage image and one compute image per Postgres major;
- test results from three verification levels (JUnit XML) and a `build-manifest.json`.

Every step runs in Docker, from a builder image this repository builds itself. A laptop and
Jenkins therefore build the same way, and the host needs only `bash`, `git`, and Docker with
`buildx`.

The sources come from two forks:
- Neon: `EvgeniyPatlan/neon`, set by `NEON_REPO` and `NEON_BRANCH`.
- Postgres: `EvgeniyPatlan/postgres`, set by `PG_SUBMODULE_URL`. Neon's `vendor/postgres-vNN`
  gitlinks pick the Postgres commit for each major.

`v0.5.0` built 354 debs: 183 binary packages and 171 `-dbgsym`. That covers Postgres 14.18,
15.13, 16.9, 17.5, 18.7 and 19.0, Neon version `0.8529`, and 156 extension packages.

## 2. Layout

| Path | Role |
|---|---|
| `build-all.sh` | Entry point. Runs the stages in order and skips the ones whose inputs did not change. |
| `common/versions.sh` | Defaults that can all be overridden from the environment: Neon repo and branch, majors, Rust version, image prefix, maintainer, deb release numbers, pinned base images. |
| `common/extensions.yaml` | The extension manifest: each source pinned by sha256, licence, majors, build options, per-major overrides. Its header documents every field. |
| `common/common-functions.sh` | Shared shell library: builder flags, the local apt repository, source publishing, stamps helpers. |
| `common/run-in-docker.sh` | Runs a command in a container with the repository read-only at `/packaging` and the build directory at `/build`. |
| `postgres/` | The Postgres builder and its `debian/` packaging. |
| `neon/` | The Neon builder, its `debian/` packaging, and example configs and systemd units (`neon/etc`). |
| `extensions/` | The extension builder, the stage logic (`lib/`), per-type `debian/` templates (`templates/pgxs`, `cmake`, `autotools`, `common`), licence texts, and local patches (`overrides/<name>/patches`). |
| `docker/` | `builder` (the build image), `storage` and `compute` (the runtime images), `tools` (shellcheck, bats, compose, zstd for tests). |
| `tests/unit/` | bats unit tests, run by `make test`. |
| `tests/integration/` | Docker-heavy bats tests, run by `make test-integration`. |
| `tests/level{1,2,3}-*.sh`, `tests/lib/` | The three verification levels and their helpers. |
| `tests/neon-checks.sh` | Runs Neon's own test suites against a Neon source checkout. Not a build stage. |
| `jenkins/Jenkinsfile` | Declarative pipeline, one Jenkins stage per `build-all.sh` stage. |
| `Makefile` | `make lint`, `make test`, `make test-integration`. |
| `docs/` | This guide and the run-and-test guide. |

## 3. How a build works

### 3.1 Stages

`build-all.sh` runs these stages in this order. `--stages=` selects some of them, but they still
run in this order.

| Stage | Produces |
|---|---|
| `builder-image` | `neon-builder:trixie-<hash>`: Debian 13 with the pinned Rust, debhelper and lintian |
| `postgres` | For each major: the source package, then `neon-postgresql-NN` and `-dev` |
| `neon` | `neon-storage`, `neon-compute-tools`, `neon-local-tools`, and for each major `-neon` and `-walredo` |
| `extensions` | The third-party extension packages from the manifest |
| `images` | The storage image and one compute image per major, saved as `.tar.zst` |
| `test-l1` | Package checks: lintian, RUNPATH, install, remove and content |
| `test-l2` | A running `neon_local` stack from the packages |
| `test-l3` | The images run by Neon's docker-compose setup, with every extension created |

The `neon` stage always builds every major, whatever `--pg_majors` says. Neon's Rust code compiles
against the headers of all majors, and `neon-storage` depends on every `-walredo` package.

### 3.2 Three containers per build

The `postgres`, `neon` and `extensions` stages each use three containers:

1. A **networked** container fetches the sources and builds the source package.
2. A container installs the Build-Depends and is saved as a deps image `neon-deps:...`, so later
   builds with the same dependencies reuse it.
3. A container **without network** (`--network=none`) runs the binary build from that image.

Because the binary build has no network, every download must happen in step 1. For cmake
extensions, that means each `FetchContent` or download becomes an `extra_sources` entry in the
manifest.

### 3.3 Stamps: what gets skipped

- **One stamp per stage.** Each stage writes a stamp file `build/.stamps/<stage>`.
  - **Line 1** is a hash of the stage's inputs: the Neon repository and resolved commit, the
    majors, the stage's own scripts, and the outputs of earlier stages it consumes.
  - **The other lines** list the outputs the stage produced.
- **When a stage is skipped.** A stage is skipped (`up to date, skipping`) only when the hash
  matches and every listed output still exists.
- **Pruning on a re-run.** When a stage runs again and succeeds, it removes the outputs its old
  stamp listed that the new run did not produce. It never touches files that no stamp lists.
- **Branch names are resolved to a commit** before any stage runs. A branch that moved therefore
  rebuilds, instead of being skipped by mistake.

The `extensions` stage also keeps a sub-stamp for each extension and major,
`build/.stamps/ext/<name>-NN`. Its hash (`ext_sub_hash` in `extensions/lib/stage.sh`) covers:

- the extension's manifest entry, its overrides and the templates;
- the builder scripts: `extensions/extension_builder.sh`, `extensions/run-batch.sh`,
  `extensions/lib/manifest.sh`, `common/common-functions.sh` and `common/versions.sh`;
- the builder image, the Neon commit, and the major's `-dev` package.

So **editing any of those builder scripts rebuilds every extension**, which takes about 4 hours
with six majors. Plan such changes together.

### 3.4 Extension failures

- A `must_have: true` extension that fails on any major fails the stage.
- Any other failure becomes a **known gap**: it is recorded in `extensions/known_gaps.tsv` and in
  `build-manifest.json`, and the stage succeeds. Known gaps are retried on every run.
- Docker-level failures (exit codes 125–127, or no result) always fail the stage.

Extensions are **not built** for a major when the manifest leaves that major out of the
extension's `pg_majors`. On 19 that is rdkit, pg_hashids and online_advisor; the README lists
them under "Known limitations".

### 3.5 Source downloads

Every source is pinned by sha256. An entry can also have a `source.fallback`: another location of
the same release, verified by its own sha256 and tried only when the primary download fails.
postgis uses this with Debian's `snapshot.debian.org`, because `download.osgeo.org` is often
unreachable. The fallback is not part of the entry hash, so `build-manifest.json` records which
URL was actually used.

## 4. Everyday commands

```bash
./build-all.sh --builddir=$PWD/build --dry_run        # what would run, and why
./build-all.sh --builddir=$PWD/build                  # everything
./build-all.sh --builddir=$PWD/build --stages=test-l1,test-l2,test-l3   # only the tests
./build-all.sh --builddir=$PWD/build --branch=<ref>   # another Neon branch, tag or commit

make lint          # shellcheck over every *.sh (in the tools container)
make test          # bats unit tests
make test-integration TESTS=tests/integration/level2.bats LEVEL2_IT_BUILDDIR=$PWD/build
```

Long builds are best started detached, with the output going to a log file:

```bash
nohup ./build-all.sh --builddir=$PWD/build > build-all.out 2>&1 &
```

Each stage also writes its own log to `build/logs/<stage>.log`, and each extension build writes
`build/logs/ext/<name>-NN-<phase>.log`.

| Run | Time on the dev host |
|---|---|
| Cold `postgres` and `neon` | 26 and 14 minutes with six majors, builder image present |
| Cold `extensions` | About 2 hours; rebuilding every extension for six majors took about 4 hours |
| Level 1 | 1.5–2 hours, depending on the speed to `deb.debian.org` |
| Levels 2 and 3 | About 2 and 10 minutes |
| A re-run with nothing changed | Seconds |

## 5. Making changes

### 5.1 Packaging code

1. Change the scripts and add or update bats tests in `tests/unit/`. The fixtures in
   `tests/unit/fixtures` include a fake Neon repository (`make-fake-neon.sh`) and sample
   extension entries.
2. Run `make lint test`. Both must pass; `v0.5.0` has 441 unit tests.
3. If the change affects the packages, run the affected stages and the three test levels on a
   build directory, and compare with the last release's results.

Commit messages follow conventional commits: `feat:`, `fix:`, `docs:`, `test:`, `chore:` and so on.

### 5.2 Adding or updating an extension

Follow the README sections "Adding an extension" and "Adding a cmake extension". In short:

1. Add or edit the entry in `common/extensions.yaml`. Pin the source with its sha256, and copy
   `license` and `copyright` from the upstream files at that version.
2. If an extension needs a different version or source on one major, use `per_major.NN`.
   A per-major `source` replaces the base `source` completely.
3. Build: `./build-all.sh --builddir=$PWD/build --stages=postgres,extensions`. The manifest is
   validated before anything builds.
4. Check `build/logs/ext/<name>-NN-*.log` and `build/extensions/known_gaps.tsv`.
5. Run levels 1 and 3, which create every extension.

Local patches go in `extensions/overrides/<name>/patches/`. Each patch starts with a comment
saying what it fixes and when to drop it.

### 5.3 Building another Neon commit

Pass it with `--branch=` (or set `NEON_BRANCH`). The stamps see a different commit, so every
stage rebuilds. A new Neon commit can also change which Postgres commits the `vendor/postgres-vNN`
gitlinks select.

The Neon ref must use the Rust version in `RUST_VERSION`. The build stops before compiling if
`rust-toolchain.toml` disagrees.

### 5.4 Package revisions

A packaging-only change keeps the same deb version. To publish a new revision of the same source
version, raise `DEB_RELEASE_PG`, `DEB_RELEASE_NEON` or `DEB_RELEASE_EXT`.

## 6. Rebuilding only part of a build

**To re-run one stage**, pass `--stages=<stage> --force`. `--force` ignores the stamps and re-runs
every selected stage.

**To rebuild one extension on one major** without rebuilding the others, invalidate its
sub-stamp and the stage stamp, then run the whole `extensions` stage. Only the invalidated pair
is rebuilt:

```bash
B=$PWD/build
rm "$B/.stamps/ext/postgis-18"
# what invalidate_stamp in build-all.sh does: replace the hash line, keep the output list
{ echo invalidated; tail -n +2 "$B/.stamps/extensions"; } > "$B/.stamps/extensions.tmp" &&
  mv "$B/.stamps/extensions.tmp" "$B/.stamps/extensions"
./build-all.sh --builddir=$B --stages=extensions
```

- **Remove both stamps.** Removing only the sub-stamp is not enough, because the stage stamp still
  matches and the stage is skipped.
- **Keep the output list.** Don't delete the stage stamp file. The output list is what lets the
  run prune old files correctly.

**To rebuild only the images and re-run the tests**, use
`--stages=images,test-l1,test-l2,test-l3`. The images and tests re-run when the packages they
consume changed.

## 7. Making a release

`v0.4.0` and `v0.5.0` were made this way:

1. **Full build and tests.**
   - Run a full build from the commit you want to release, with all three test levels.
   - Levels 2 and 3 must have no failures.
   - Network failures in level 1 can be re-checked one case at a time. Each re-check must pass.
2. **Release notes in the README.**
   - Update the versions, the verified source commits and the known gaps.
   - Add a "Changes for … in vX.Y.Z" section for behaviour changes in majors that were already
     released.
3. **Tag the sources in both forks.**
   - Tag the Neon commit and the Postgres commit as `neon-packaging-vX.Y.Z`.
   - Put the credits for picked commits in the tag message.
4. **Pin the default to that tag** (for example commit `65a9351` for `v0.5.0`). Change:
   - `NEON_BRANCH` in `common/versions.sh`;
   - the `NEON_BRANCH` default in `jenkins/Jenkinsfile`;
   - the assertions in `tests/unit/common-functions.bats` and `tests/unit/jenkinsfile.bats`;
   - the README.

   Then run `make lint test`.
5. **Merge and tag.**
   - Fast-forward `main` to the release branch.
   - Create an annotated tag `vX.Y.Z` on `main` with a one-line summary.
   - Push `main` and the tag.

**The first default build after the pin rebuilds everything.** It uses the same sources, but the
stage hashes include the ref and `common/versions.sh`, and both changed.

## 8. Rules that prevent expensive mistakes

These come from real incidents in this repository.

- **Never pass a subset `--extensions=a,b` to a build directory you want to keep.** The stage
  makes the build exactly that subset and removes every other extension's packages. Restoring
  them means rebuilding them.
- **Don't delete `build/`** to fix a problem. A cold rebuild takes many hours. Invalidate stamps
  instead (section 6).
- **Don't run two `make test` at once**, and **don't run two level-3 runs on one host**: level 3
  binds fixed host ports.
- **Keep the host disk under 80% full.** Above that, Neon's pageserver logs disk warnings that
  fail tests (`neon-checks.sh` has `--test-output-dir` for this).
- **Restart builds after a network change.** When the host's network changes (a new router or
  DNS), running containers keep the old DNS settings and `apt` can hang for a long time. Stop the
  build and start it again.
- **Retry `download.osgeo.org` failures, or rely on the fallback.** The site often fails with
  HTTP 500/502 or drops the connection mid-download. Retrying usually works, and postgis has the
  Debian fallback (section 3.5).
- **Never edit stamps by hand except as in section 6**, and never delete a stage stamp file.
