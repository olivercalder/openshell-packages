<!-- SPDX-License-Identifier: Apache-2.0 -->

# packages
Packages for OpenShell

## Building the snap

Build from the repository root with Snapcraft and its default managed build
environment (LXD on Linux):

```sh
snapcraft pack
```

Alternatively, with Docker installed, use Canonical's core24 Snapcraft image:

```sh
./docker-snapcraft
# Optional Snapcraft pack arguments:
./docker-snapcraft --verbose
```

The helper always runs `snapcraft pack`; omit the `pack` command and pass only its
options. It copies the entire current directory from a read-only mount into one
ephemeral container, so recipes can use any repository files. It also works in CI.

The Snap CI workflow builds amd64 and arm64 packages on pull requests, pushes to
`main`, or manual dispatch, then tests the same run's amd64 snap with tmachine.
Built snaps are available as workflow artifacts. The reusable Snap workflow can
also be dispatched manually for builds only. Neither workflow publishes to the
Snap Store.

## Updating a nix source

The upstream sources are pinned as inputs in `flake.nix`. To move to a new
release, change the input's tag or revision in `flake.nix`, then update the
lock:

```sh
nix flake update openshell
# After changing the desktop input:
nix flake update desktop
```

### Snap builds consume locked source pins

Snapcraft reads `flake.lock` directly and checks out the exact OpenShell and
desktop commits; building the snap does not require Nix or generated packaging
files. Only updating the lockfile requires Nix. Thus, changes to `flake.nix`
and `flake.lock` should be committed. The snapcraft local-source parts track
changes to the lockfile, including during incremental builds.

If the lock names a stable or `-pre.N` release tag that points at the locked
commit, that tag determines the version, even if other release tags point at the
same commit. For example, a pin to `v0.1.12-pre.5` produces `0.1.12-pre.5` even
when the commit is also tagged `v0.1.12`. This is to align with `flake.lock`
as closely as possible, even if new tags are pushed upstream before `flake.lock`
is updated.

Otherwise, version selection is delegated to `tasks/scripts/release.py` in the
locked OpenShell core checkout, without `--dev`. This also recognizes releases
for branch or commit-only pins (rather than tag pins), and computes development
versions such as `0.1.12-dev.94-g0d495be49` for untagged commits. A missing or
mismatched release tag named in the lock emits a warning before falling back to
upstream's policy. The upstream Cargo and Docker version formats are used for
workspace stamping and runtime image tags respectively; both match the snap
version for releases.

OpenShell's history and tags are fetched for version calculation; the desktop
checkout is shallow. Tag metadata is fetched from upstream, so adding or moving
tags can change the computed version even when the locked commit is unchanged.

The fetcher currently supports direct GitHub inputs. It verifies the checked-out
Git commit, not the lockfile's `narHash`: Nix hashes the serialized unpacked tree,
which is not a Git commit hash or a downloaded archive checksum.

When publishing is added, exact stable tags will select `latest/stable`, exact
`-pre` tags `latest/beta`, and development builds `latest/edge`. Publishing is not
enabled by this version-selection logic.

The helpers in `scripts/` take explicit paths and can be used by any package build:

```sh
./scripts/parse-flake-lock openshell locked flake.lock     # Exact commit
./scripts/parse-flake-lock openshell original flake.lock   # Requested tag, branch, or commit
./scripts/parse-flake-lock openshell json flake.lock       # Complete input node
./scripts/pull-flake-source openshell flake.lock ./openshell-source
./scripts/pull-flake-source desktop flake.lock ./desktop-source --shallow
./scripts/compute-versions flake.lock ./openshell-source/tasks/scripts/release.py
```

`parse-flake-lock` also reads standard input when no filename is given.
`pull-flake-source` fetches full history and tags by default; `--shallow` fetches
only depth-one history without tags.
`pull-flake-source` updates and cleans a **disposable** checkout; do not point it
at a working tree with changes you want to keep. `compute-versions` prints the full
upstream-style JSON object, including Python, npm, Debian, RPM, Cargo, Docker, and
snap versions. Consumers select their package-specific fields from that JSON.

## Formatting

Format the repository, and check that it is formatted:

```sh
nix fmt
nix flake check
```

## Integration tests

Tests run in disposable tmachine VMs using Nix and KVM, with Ubuntu 24.04,
Ubuntu 26.04, and Fedora 44 guests. VM-driver tests additionally need nested KVM.
The host needs working `/dev/kvm` access for both the invoking user and Nix
builders, and `kvm` in Nix's `system-features` when building guest images locally.

Stage architecture-matching packages under these fixed names. Only the selected
installer's artifacts are required:

```sh
mkdir -p artifacts
cp openshell_0.1.11_amd64.snap artifacts/openshell.snap
# For native package tests:
cp openshell_0.1.11-1_amd64.deb artifacts/openshell.deb
cp openshell-0.1.11-1.fc44.x86_64.rpm artifacts/openshell.rpm
cp openshell-gateway-0.1.11-1.fc44.x86_64.rpm artifacts/openshell-gateway.rpm
```

Select a baseline platform and testsuite to run all of its supported runtime
variants. Each `--runtime` flag narrows the run to one variant; repeat it to select
multiple independent variants. `docker+podman` selects the tests with both
installed, while `none` selects no-runtime rejection tests. The suite selects the
OpenShell package automatically:

```sh
nix run .#tmachine -- test ubuntu-24.04 boot
nix run .#tmachine -- test ubuntu-26.04 snap
nix run .#tmachine -- test ubuntu-26.04 snap --runtime docker
# Separate Docker-only and Podman-only test VMs:
nix run .#tmachine -- test ubuntu-26.04 snap --runtime docker --runtime podman
# One VM with both runtimes installed:
nix run .#tmachine -- test ubuntu-26.04 snap --runtime docker+podman
nix run .#tmachine -- test ubuntu-26.04 snap --runtime none
nix run .#tmachine -- test ubuntu-26.04 deb --runtime podman
nix run .#tmachine -- test ubuntu-24.04 deb --runtime vm
nix run .#tmachine -- test fedora-44 rpm --runtime podman
# Fresh Store installation; no local artifacts are needed:
nix run .#tmachine -- test ubuntu-26.04 snap-store --runtime docker
```

Each package testsuite is independent. See [the test layout and coverage
table](tests/tmachine/README.md) for all supported environment combinations.

`.github/workflows/snap-ci.yml` builds amd64/arm64 snaps, then calls the reusable
`tmachine.yml` workflow to test this run's amd64 snap. Ordinary GitHub matrix
jobs run one platform/suite per runner, with its variants run sequentially.
deb/rpm tests remain local until their build pipelines exist.

Store canaries run on pushes to `main` after local snap tests. They install
`latest/edge` afresh and check automatic interface connections without manually
connecting them. Until publishing exists, they test the current Store revision.
Future publication belongs after local tests, with canaries following publication.
