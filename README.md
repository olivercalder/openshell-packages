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
`main`, or manual dispatch, then tests the same run's amd64 snap with Spread.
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

### Spread package tests

Spread runs package and driver tests in disposable image-garden VMs. It requires
Linux with KVM; VM-driver tests also require nested virtualization. Install the
spread backend first:

```sh
sudo snap install image-garden
sudo snap alias image-garden.spread spread
```

Place any package artifacts to test in the repository root, with one
matching artifact per package and architecture matching the test suites
you intend to run.

Then, run any combination of systems, suites, and tests you wish:

```sh
spread -list
# runs all tests for ubuntu 26.04
spread -v garden:ubuntu-cloud-26.04
# runs the deb test suite on all systems
spread -v garden:tests/deb/
# runs the rpm test suite on fedora 44
spread -v garden:fedora-cloud-44:tests/rpm/
# runs a particular test from the snap suite on debian 12
spread -v garden:debian-cloud-12:tests/snap/user-podman-mount
```

Run `spread -v garden` for the full applicable matrix, including Snap Store
canaries, though beware that this requires a lot of system memory, as VMs run
in parallel.

Executable helpers under `tests/lib/` provide focused commands which should be
reusable by other test frameworks. Do not run destructive fixture helpers on a
workstation or a VM containing work you want to keep.

#### Spread in CI

`.github/workflows/snap-ci.yml` coordinates builds and the reusable `spread.yml`
workflow. CI runs only `tests/snap/` and `tests/canary-snap-store/`, initially
on amd64. Once .deb and .rpm packaging are added, the `tests/deb` and `tests/rpm`
suites should be enabled in CI as well.

Systems are discovered with `spread -list` for each suite, with one system per
`openshell-hosted-amd64-8` runner, so only one VM per runner. Runners need
snapd, passwordless sudo, and working KVM.

Store canaries run only on pushes to `main`, after successful builds and local
snap tests, and install the `latest/edge` channel of the OpenShell snap directly
from the Store without local artifacts or manual interface connections. Until
publishing is implemented, they test the existing Store revision. Once snap
publishing is added to the CI, they should always run after the publishing
workflow and test the just-published snap channel.

### tmachine

Run the integration tests in an Ubuntu or a Fedora virtual machine. This needs
Linux with KVM:

```sh
nix run .#tmachine -- test ubuntu none boot
nix run .#tmachine -- test fedora none boot
```
