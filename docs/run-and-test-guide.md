# Running and testing neon-packaging v0.5.0

This guide is for someone who wants to try the packages and images that `neon-packaging` builds:
build them or take a finished build, start a working Neon, check that it behaves, and run the
automated tests.

- Release: `neon-packaging` tag `v0.5.0` (`https://github.com/EvgeniyPatlan/neon-packaging`).
- Postgres majors: 14, 15, 16, 17, 18 and 19 (19.0).
- Package version of the Neon parts: `0.8529`. The images are tagged `neon-packaging/neon:0.8529`
  and `neon-packaging/compute-node-vNN:0.8529`.
- Platform: Debian 13 (trixie), amd64. Nothing else is built or tested.

## Contents

1. [What you need](#1-what-you-need)
2. [Get the packages](#2-get-the-packages)
3. [Try it in a throwaway container (`neon_local`)](#3-try-it-in-a-throwaway-container-neon_local)
4. [Check by hand that it works](#4-check-by-hand-that-it-works)
5. [Try the extensions](#5-try-the-extensions)
6. [Run the Docker images with compose](#6-run-the-docker-images-with-compose)
7. [Run the automated tests](#7-run-the-automated-tests)
8. [Troubleshooting](#8-troubleshooting)
9. [Known gaps](#9-known-gaps)

## 1. What you need

| To... | You need |
|---|---|
| Build everything | A Linux amd64 host with `bash`, `git`, Docker with `buildx`, network access, about 40 GB of free disk, and several hours for a cold build |
| Only try the packages | Docker (any host that runs `debian:trixie` containers), or a Debian 13 amd64 machine, plus a finished `build/repo` (about 2.3 GB) |
| Only try the images | Docker with the `compose` plugin (`docker compose version` must work; on Debian install `docker-compose-plugin`), `zstd`, and the image tarballs from `build/images` |

Nothing else needs installing on the host: every build and test step runs in containers.

## 2. Get the packages

Choose one of these two ways.

### 2.1 Build them yourself

```bash
git clone https://github.com/EvgeniyPatlan/neon-packaging.git
cd neon-packaging
git checkout v0.5.0

./build-all.sh --builddir=$PWD/build --dry_run   # shows what would run and why
./build-all.sh --builddir=$PWD/build             # build, images and all three test levels
```

- The defaults already point at the release sources: Neon `neon-packaging-v0.5.0` from
  `EvgeniyPatlan/neon`, Postgres from `EvgeniyPatlan/postgres`.
- **How long it takes, from cold:** about 1.5 hours for the core stages and about 2 hours for the
  extensions. The tests add 1.5–2.5 hours, mostly level 1.
- **Re-runs are cheap:** a stage whose inputs did not change logs `up to date, skipping`.
- Do not pass a subset `--extensions=a,b` to a build directory you want to keep: it removes the
  packages of every other extension.

When it finishes, the results are in `build/`:

| Path | Holds |
|---|---|
| `repo/` | A flat apt repository with every `.deb` and its source package. Hand out this directory. |
| `images/` | `neon_0.8529.tar.zst` and `compute-node-vNN_0.8529.tar.zst` |
| `test-results/` | `level1.xml`, `level2.xml` and `level3.xml` (JUnit) |
| `logs/` | One log per stage, plus one per extension in `logs/ext/` |
| `build-manifest.json` | The exact sources, packages, extensions, known gaps and images of the build |

### 2.2 Use a finished build

Copy `build/repo` (and `build/images` if you want the images) from the machine that built them.
Everything below assumes the repository is at `/srv/neon-repo`.

## 3. Try it in a throwaway container (`neon_local`)

This starts a complete Neon on one machine: storage broker, storage controller, pageserver,
safekeeper and a Postgres compute. It is the same setup that test level 2 uses.

### 3.1 Start a Debian 13 container with the repository mounted

```bash
docker run -it --rm --init --shm-size=1g \
  -v /srv/neon-repo:/repo:ro \
  debian:trixie bash
```

- `--init` cleans up the background processes `neon_local` starts.
- `--shm-size=1g` is needed because Postgres wants more shared memory than Docker's default 64 MB.

On a real Debian 13 machine, skip this step and run the next steps there.

### 3.2 Add the repository and install

Inside the container, as root:

```bash
cat >/etc/apt/sources.list.d/neon.list <<'EOF'
deb [trusted=yes] file:/repo ./
deb-src [trusted=yes] file:/repo ./
EOF
apt-get update

# neon_local and the storage services; this also pulls in all six -walredo packages
apt-get install -y --no-install-recommends neon-local-tools

# Postgres and Neon's extension for the majors you want to try
apt-get install -y --no-install-recommends neon-postgresql-17-neon neon-postgresql-19-neon

useradd -m tester
```

The repository is unsigned, which is why it needs `trusted=yes`.

What the packages install:

| Package | Installs |
|---|---|
| `neon-postgresql-NN` | Postgres NN under `/opt/neon/vNN` |
| `neon-postgresql-NN-neon` | Neon's Postgres extensions for major NN |
| `neon-postgresql-NN-walredo` | The WAL-redo Postgres that the pageserver runs |
| `neon-postgresql-NN-<ext>` | One third-party extension, such as `-pgvector` or `-postgis` |
| `neon-postgresql-NN-dev` | Headers and `pg_config`, for building your own extensions |
| `neon-storage` | `pageserver`, `safekeeper`, `storage_broker`, `storage_controller`, `proxy` and other tools, in `/opt/neon/bin` |
| `neon-compute-tools` | `compute_ctl`, `fast_import`, `local_proxy` |
| `neon-local-tools` | `neon_local`, `storcon_cli` |

Installing starts nothing. The storage systemd units are installed disabled.

### 3.3 Start Neon

Postgres refuses to run as root, so switch to the ordinary user:

```bash
su - tester
export PATH=/opt/neon/bin:$PATH
export POSTGRES_DISTRIB_DIR=/opt/neon       # where neon_local finds /opt/neon/vNN
export NEON_REPO_DIR=$HOME/.neon            # where the local cluster keeps its data

neon_local init
neon_local start
```

### 3.4 Create a database for one major and connect

```bash
neon_local tenant create --pg-version 17 --set-default
neon_local endpoint create ep-17 --pg-version 17 \
  --pg-port 55432 --external-http-port 55433 --internal-http-port 55434
neon_local endpoint start ep-17

/opt/neon/v17/bin/psql -h 127.0.0.1 -p 55432 -U cloud_admin postgres
```

`endpoint start` prints the connection string. Each endpoint needs its own three ports (Postgres,
external HTTP and internal HTTP), so give each endpoint its own set, as level 2 does.

To try another major, create a tenant for it and make it the default, because `endpoint create`
and `timeline branch` act on the default tenant. Then create an endpoint for it with its own ports:

```bash
neon_local tenant create --pg-version 19 --set-default
neon_local endpoint create ep-19 --pg-version 19 \
  --pg-port 55452 --external-http-port 55453 --internal-http-port 55454
neon_local endpoint start ep-19
/opt/neon/v19/bin/psql -h 127.0.0.1 -p 55452 -U cloud_admin postgres
```

Endpoints that already exist stay attached to their own tenant, but the branch step in section 4
acts on the default tenant. Run section 4 before you make another major's tenant the default.

### 3.5 Stop

```bash
neon_local stop
exit        # back to root
exit        # leaves the container, which removes it because of --rm
```

## 4. Check by hand that it works

These are the checks that test level 2 runs for each major, written as commands you can type.
Run them as `tester` with the environment from 3.3, and with endpoint `ep-17` running on port 55432.

```bash
alias q='/opt/neon/v17/bin/psql -X -A -t -h 127.0.0.1 -U cloud_admin -d postgres'
```

**Write data:**

```bash
q -p 55432 -c "CREATE TABLE t(x int); INSERT INTO t SELECT g FROM generate_series(1, 1000) g;"
LSN=$(q -p 55432 -c "SELECT pg_current_wal_flush_lsn()")
```

**Branch, and read the data on the branch.** A branch is a copy-on-write copy of the database at an LSN.

```bash
neon_local timeline branch --branch-name br-17 --ancestor-start-lsn "$LSN"
neon_local endpoint create ep-br-17 --branch-name br-17 --pg-version 17 \
  --pg-port 55442 --external-http-port 55443 --internal-http-port 55444
neon_local endpoint start ep-br-17
q -p 55442 -c "SELECT count(*) FROM t"           # expect 1000
```

**Restart the compute, and read the data back from the pageserver:**

```bash
q -p 55432 -c "CHECKPOINT"
neon_local endpoint stop ep-17
neon_local endpoint start ep-17
q -p 55432 -c "SELECT count(*) FROM t"           # expect 1000
```

**Visibility map survives a restart.** This covers the visibility-map handling that was fixed for
18 and 19.

```bash
q -p 55432 -c "CREATE EXTENSION IF NOT EXISTS pg_visibility"
q -p 55432 -c "CREATE TABLE vm_t(x int); INSERT INTO vm_t SELECT g FROM generate_series(1, 10000) g; DELETE FROM vm_t WHERE x % 10 = 0"
q -p 55432 -c "SELECT count(*) FROM vm_t"
q -p 55432 -c "VACUUM (FREEZE) vm_t"
q -p 55432 -c "SELECT all_visible, all_frozen FROM pg_visibility_map_summary('vm_t')"   # note the numbers

q -p 55432 -c "CHECKPOINT"
neon_local endpoint stop ep-17 && neon_local endpoint start ep-17

q -p 55432 -c "SELECT all_visible, all_frozen FROM pg_visibility_map_summary('vm_t')"   # same numbers
q -p 55432 -c "SELECT count(*) FROM pg_check_visible('vm_t')"                            # expect 0
q -p 55432 -c "SELECT count(*) FROM pg_check_frozen('vm_t')"                             # expect 0
```

If every check gives the expected result, the major works end to end: the compute writes through
the safekeeper, the pageserver stores and replays the WAL, and a new compute reads the pages back.

## 5. Try the extensions

Install the extension package for the same major, then create the extension in the database:

```bash
# as root
apt-get install -y neon-postgresql-17-pgvector neon-postgresql-17-postgis

# as tester
q -p 55432 -c "CREATE EXTENSION vector"
q -p 55432 -c "SELECT '[1,2,3]'::vector <-> '[1,2,4]'::vector"
q -p 55432 -c "CREATE EXTENSION postgis"
q -p 55432 -c "SELECT postgis_full_version()"
```

- The package name is not always the extension name. For example, the package
  `neon-postgresql-NN-pgvector` provides the extension `vector`, and `neon-postgresql-NN-pg-cron`
  provides `pg_cron`. To list the packages for a major, run
  `apt-cache search neon-postgresql-17-`.
- An extension that has to be preloaded, such as `pg_cron`, also needs a
  `shared_preload_libraries` entry in the endpoint's `postgresql.conf`
  (`~/.neon/endpoints/<name>/postgresql.conf`), followed by an endpoint restart.
- An extension is created only in the database you are connected to.

## 6. Run the Docker images with compose

This runs the storage and compute images the way test level 3 does: Neon's own docker-compose
setup with minio as the object store, a storage broker, a pageserver, three safekeepers and one
compute.

### 6.1 Load the images

On the build host they are already loaded. On another host:

```bash
for f in /path/to/images/*_0.8529.tar.zst; do zstd -dc "$f" | docker load; done
```

### 6.2 Get the compose files

The compose files come from the Neon source that was built. After a build, they are in
`build/src/neon/docker-compose`. Copy that directory, and copy the minio override from the
packaging repository next to it:

```bash
cp -a build/src/neon/docker-compose /tmp/neon-compose
cp tests/level3.d/minio-override.yml /tmp/neon-compose/
cd /tmp/neon-compose
chmod -R a+rwX pageserver_config
```

The `chmod` is needed because the pageserver in the image runs as the non-root user `neon` and
writes into its mounted config directory. Without it the pageserver keeps restarting with
`Failed to create tenants root dir at '/data/.neon/tenants'`.

The override is needed because the minio images that Neon's compose file names can no longer be
pulled. The override uses digest-pinned replacements instead, and they are set in the next step.

### 6.3 Start one major

**1. Remove the preloads of extensions that aren't packaged.** Neon's compute spec preloads
`timescaledb`, and its `compute.sh` loads the `pgx_ulid` library. Neither is packaged in this
release, so the compute fails to start until both are removed. Level 3 does the same with
`strip_third_party_preloads` in `tests/lib/level3-lib.sh`. In the compose directory:

```bash
sed -i 's/neon,pg_cron,timescaledb,pg_stat_statements/neon,pg_cron,pg_stat_statements/' \
  compute_wrapper/var/db/postgres/configs/config.json
sed -i '/ulid_extension}|"/d' compute_wrapper/shell/compute.sh
```

**2. Start the stack.** It uses fixed host ports: `9000 9001 9898 7676 7677 7678 50051 55433 3080`.
They must be free, so only one major can run at a time.

```bash
source /path/to/neon-packaging/common/versions.sh   # sets the L3_* image digests
export L3_MINIO_IMAGE L3_MC_IMAGE L3_POSTGRES_IMAGE
export REPOSITORY=neon-packaging TAG=0.8529 PG_VERSION=17

docker compose -f docker-compose.yml -f minio-override.yml up -d --build compute_is_ready
```

`--build` only adds Neon's small compute wrapper layer on top of the `compute-node-v17` image.
Every other service uses the images as they are.

**3. Wait for the compute.** Wait until the `compute_is_ready` container has exited with code 0.
That takes about 10 seconds:

```bash
docker compose -f docker-compose.yml -f minio-override.yml ps -a compute_is_ready
```

To try another major, stop this one (section 6.5), set `PG_VERSION`, and start again.

### 6.4 Connect and check

```bash
docker compose -f docker-compose.yml -f minio-override.yml exec -T compute1 \
  psql -h localhost -p 55433 -U cloud_admin postgres \
  -c "CREATE TABLE l3_t (id int, v text)" -c "INSERT INTO l3_t VALUES (1, 'neon')" \
  -c "SELECT * FROM l3_t" -c "CREATE EXTENSION neon_utils"
```

From the host, `psql postgresql://cloud_admin:cloud_admin@localhost:55433/postgres` also connects.
The compute has every built extension for its major, so `CREATE EXTENSION vector` and the other
extensions work there too.

### 6.5 Stop and clean up

```bash
docker compose -f docker-compose.yml -f minio-override.yml down -v --remove-orphans
```

`-v` also removes the compose volumes, which deletes the data.

## 7. Run the automated tests

### 7.1 The three test levels

These test the built packages and images. Each level writes a JUnit file to
`build/test-results/`.

| Level | Stage | What it checks | Time |
|---|---|---|---|
| 1 | `test-l1` | **Packages.** In fresh Debian containers: metadata, lintian, that each package installs, that the binaries run, and that each extension's files are in place. | 1.5–2 h with six majors (depends on the speed to `deb.debian.org`) |
| 2 | `test-l2` | **A running Neon from the debs.** For each major: `neon_local` stack, tenant, endpoint, write, branch, branch read, restart read, visibility-map check, stop (the steps of section 4). | A few minutes |
| 3 | `test-l3` | **The images.** For each major: the compose stack of section 6, a write and read, `CREATE EXTENSION neon_utils`, and `CREATE EXTENSION` for every built extension that the compose spec can load. | About 10 min |

To run all three against what is already built:

```bash
./build-all.sh --builddir=$PWD/build --stages=test-l1,test-l2,test-l3
```

To run one level directly:

```bash
tests/level1-packages.sh $PWD/build
tests/level2-stack.sh    $PWD/build            # all majors
tests/level2-stack.sh    $PWD/build "17 19"    # only some majors
tests/level3-images.sh   $PWD/build "19"
```

- The build directory must be an absolute path.
- A level exits non-zero if any case failed.
- On failure, the stack logs are in `build/logs/level2/` or `build/logs/level3/`.
- To read the results, open the XML file, or look for `<failure` in it.
  The log line at the end also gives the counts, for example
  `level2: 70 cases, 0 failed, 0 skipped`.

For comparison, the v0.5.0 results: levels 2 and 3 had no failures. In level 1, 10 cases failed
on network errors while the host's DNS was broken, and each passed when run again alone.

### 7.2 Tests of the packaging code itself

These test the scripts, not the packages. They take minutes and need only Docker.

```bash
make lint          # shellcheck over every *.sh
make test          # bats unit tests; v0.5.0: 441 passing
```

Don't run two `make test` at the same time on one host.

`make test-integration` runs the Docker-heavy bats tests against prebuilt build directories. The
README section "Tests" covers it.

### 7.3 Neon's own test suites (optional)

`tests/neon-checks.sh` runs Neon's own Rust tests and Postgres regression tests against a Neon
source checkout, separately from the packages:

```bash
git clone --recurse-submodules -b neon-packaging-v0.5.0 https://github.com/EvgeniyPatlan/neon.git ~/neon
tests/neon-checks.sh --neon-src=$HOME/neon --builddir=$PWD/build \
  --majors="14 15 16 17 18 19" --test-output-dir=/dev/shm/neon-out
```

- **Expect this to take hours:** it compiles Postgres 14–19 and the whole Neon workspace.
- **Use `--test-output-dir` on tmpfs if the disk is more than 80% full.** Otherwise the
  pageserver's disk warnings fail every test.
- **Results:** `build/test-results/neon-checks.xml`, with logs in `build/logs/neon-checks/`.
- **Disk to clean up afterwards:** the run keeps its build cache on a Docker volume named
  `neon-checks-target-<sha>`. Remove it with `docker volume rm` when you're done.

## 8. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `neon_local` or Postgres says it can't run as root | Run the stack as an ordinary user (section 3.3) |
| A compute fails with shared-memory errors | Start the container with `--shm-size=1g` |
| `neon_local` can't find Postgres | Set `POSTGRES_DISTRIB_DIR=/opt/neon` |
| An endpoint fails because its port is in use | Give each endpoint its own `--pg-port`, `--external-http-port` and `--internal-http-port` (section 3.4) |
| A Postgres 18 or 19 compute you configured yourself refuses to start because of `io_method` | Neon computes need `io_method=sync`. They refuse `worker` and `io_uring`. `neon_local` and the compose spec already handle this. |
| Level 3 or compose fails at once with "port busy" | Another process, or another level-3 run, holds one of `9000 9001 9898 7676 7677 7678 50051 55433 3080` |
| The compose compute never becomes ready | Check `docker compose logs pageserver compute1`. If the pageserver keeps restarting with `Failed to create tenants root dir`, run the `chmod` in section 6.2. If the compute fails to load a library, the `timescaledb` and `pgx_ulid` preloads are still in place; see section 6.3. |
| Level 1 has a few failures with apt or download errors | Usually the network to `deb.debian.org`. Re-run the level. If only a few cases fail, re-run those alone. |
| A build hangs on `apt` inside a container after the host's network changed | Containers keep the DNS settings they started with. Stop the build, then start it again. |
| A `CREATE EXTENSION` fails with a missing library | That extension needs `shared_preload_libraries` (section 5) |

## 9. Known gaps

- **Postgres 19:**
  - `rdkit`, `pg_hashids` and `online_advisor` are not built; their upstreams don't support 19
    yet.
  - postgis 3.7.0 no longer ships `address_standardizer`, `address_standardizer_data_us` and
    `postgis_tiger_geocoder`; they moved to their own upstream repositories.
  - The `postgis_sfcgal` functions that need SFCGAL 2.3 raise an error when called, because
    Debian 13 has SFCGAL 2.0.0.
- **All majors:**
  - The Rust (pgrx) extensions, `timescaledb`, `plv8`, `pg_duckdb` and `pgbouncer` are not
    packaged yet.
  - No extension regression suites (`make installcheck`) are run.
- **Platform:** Debian 13 amd64 only. Compute exists only as an image or under `neon_local`; the
  packages have no compute service.

For the full list, see the README section "Known limitations".
