<!-- SPDX-License-Identifier: Apache-2.0 -->

# Package tests

Run `nix run .#tmachine -- test PLATFORM SUITE [--runtime RUNTIME ...]`.
The three baseline platforms are `ubuntu-24.04`, `ubuntu-26.04`, and `fedora-44`.
There are no runtime-specific platform names and no separate package-installer
argument. The selected suite decides which OpenShell package to install.
Omitting `--runtime` runs all supported variants of the selected suite/platform;
`boot` is the exception and defaults to the baseline only.

| Testsuite | Runtimes | Platforms |
| --- | --- | --- |
| `snap` | `none`, `docker`, `docker-snap` | All three |
| `snap` | `podman`, `docker+podman` | All three; system mode only on Ubuntu 24.04 |
| `deb` | `docker`, `vm` | Both Ubuntu versions |
| `deb` | `podman` | Ubuntu 26.04 |
| `rpm` | `podman` | Fedora 44 |
| `snap-store` | `docker` | All three |
| `snap-store` | `podman` | Ubuntu 26.04, Fedora 44 |
| `boot` | None by default; optional runtime preparation | Matching platform |

For example, `test ubuntu-26.04 snap --runtime docker --runtime podman` runs
the Docker-only and Podman-only variants in separate VMs. Use
`--runtime docker+podman` for runtime-preference tests with both installed, or
`--runtime none` for no-runtime rejection tests. Comma-separated values are not
accepted.

Selections are deduplicated and run in suite order, irrespective of flag order.
All explicit selections are validated before invoking the VM runner; unsupported
variants fail clearly rather than being silently skipped. Each variant gets its
own disposable overlay. A failed variant does not prevent the remaining variants
from running, and the overall command fails if any variant fails. Cancellation
stops the active native runner and does not start further variants.

`docker` means the native package; `docker-snap` means the Docker snap. `vm`
prepares nested KVM permissions and filesystem tools, not a container engine.

`setup PLATFORM` prepares only the baseline. `layer-key PLATFORM` identifies
its setup cache. `install PLATFORM SUITE --runtime VARIANT ...` requires an
explicit selection and prepares the selected runtimes and local package without
executing tests. Use `--runtime none` to install without a runtime. For
`snap-store`, it prepares only runtimes; the Store installation always happens
during `test`.

Ubuntu 24.04's archive Podman is older than the driver's Libpod v5 API, so it
is not a positive user-Podman baseline. It still covers system Podman rejection
and system Docker preference with both runtimes installed. VM-driver tests require
nested KVM and are limited to the Debian package testsuite (or prerequisite checks
through `boot --runtime vm`).

## Structure

- `images.nix`: pinned cloud images with the upstream tmachine SSH contract.
- `cli.sh`: validates and iterates the selected variants, translating each into
  upstream tmachine's environment/installer/testsuite arguments. Upstream still
  owns VM execution; there is no parallel scheduler, discovery, or additional
  results format. `cli-test.sh` checks selection, failure handling, and cancellation
  without VMs, and runs as part of `nix flake check`.
- `config.nix`: baseline environments, cached preparation/installation choices,
  and testsuites.
- `ansible/playbooks/setup.yaml`: cached OS preparation and the test account,
  with no compute runtime or OpenShell installed.
- `ansible/playbooks/prepare-runtime.yaml`: selected runtime prerequisites,
  permissions, and socket readiness, before any OpenShell package installation.
- `ansible/playbooks/install.yaml`: local package installation. Inputs use
  fixed paths relative to the repository root, as documented in the root README.
- `ansible/playbooks/{snap,deb,rpm,snap-store}.yaml`: independent package scenario
  definitions, support checks, expected drivers/outcomes, and configuration needs.
  deb and rpm currently select the same lifecycle/mount sequence, but neither
  package's definition controls the other's driver support.
- `ansible/playbooks/package-tests.yaml`: common suite preparation and one shared
  loop over the selected package's scenarios. Store installation/auto-connection
  checks remain in `ansible/tasks/store.yaml`, before that same scenario loop.
- `ansible/tasks/scenario.yaml`: shared scenario execution, configuration writing,
  and invocation of the behavioral checks. It contains no package-format branches.
- `ansible/vars/gateway-*.yaml` and `ansible/tasks/gateway-*-{prepare,start}.yaml`:
  paths and service operations for the snap and native user-service models.
  deb/rpm share the user-service implementation; snap and Store share the snap
  implementation, which handles gateway-mode switching and system mount sources.
- `ansible/templates/gateway.toml.j2`: explicit options only where required;
  default/autodetection tests do not force the driver.
- `../lib/gateway-check.sh` and `../lib/openshell.sh`: reusable behavioral checks.

Use the same native command on another platform to run the same behavior; do
not copy tests for each OS version. Ansible owns platform differences and passes
gateway paths, expected driver, expected rejection, and mount options to shell
checks. Failed shell checks report their operation, source line, and command.
Ansible prints service/journal diagnostics before the disposable VM disappears.

Baseline setup is cached independently of runtime selection and package artifacts.
Runtime preparation and local package installation share tmachine's cached
installer stage. Its inputs include the canonical runtime selection and package
artifact contents, so a Docker-prepared disk cannot satisfy a Podman-only or
no-runtime invocation. Every testsuite uses a throwaway overlay.
Store installation is deliberately in the testsuite, not the cached installer, so it
cannot be satisfied by an old cached Store revision. To refresh OS packages
installed by cached baseline setup, remove that platform's setup
disk from `~/.cache/tmachine/disks/setup/` (its basename is printed by
`nix run .#tmachine -- layer-key PLATFORM`). To refresh runtime packages, clear the
corresponding local installer cache in `~/.cache/tmachine/disks/install/`.
Cloud images are pinned; guest package repositories and Store channels are not.

## Behavioral coverage

The migration retains the scenarios from the old snap, deb, rpm, and Store
suites on these three platforms (84 former Spread cases). Other platforms were
deliberately removed, not silently skipped. Related cases share a VM and reset
gateway configuration/client registration between scenarios.

- **Snap/native Docker:** user and system gateway authentication, driver
  autodetection, sandbox create/get/exec/delete, and read/write/chmod bind mounts.
- **Snap/Podman:** rootless user lifecycle and mounts; system gateway rejection.
- **Snap/both runtimes:** user chooses Podman; system chooses Docker; lifecycle
  must work with the selected driver.
- **Snap/no runtime:** user and system configurations reject sandbox operation.
- **Snap/Docker snap:** Ubuntu user/system rejection; Fedora user/system lifecycle
  success, including `NoNewPrivs: 1` inside the sandbox. These are explicit
  platform expectations, not inferred from a failed startup.
- **deb:** Docker, supported rootless Podman, and VM-driver lifecycle plus all
  three mount operations. VM configuration includes the gateway CA and user IDs.
- **rpm:** rootless Podman lifecycle and all mount operations.
- **Mounts:** nested reads, host-visible overwrite/create, executable chmod,
  Fedora private SELinux labeling, and a system-snap-accessible source directory.
- **Store:** tracking channel, default user mode, automatic Docker/observability
  interfaces, user/system Docker gateway checks, and Podman lifecycle with NNP
  on Fedora versus expected rejection on Ubuntu. The currently missing Podman
  plug remains a capability-change alarm until the published snap is updated.

User-mode snap scenarios also require the system gateway to remain inactive.
Rejection checks require a recognized startup failure or a rejected sandbox
request; arbitrary command failures do not count as expected rejection.

## CI

The reusable `tmachine.yml` workflow runs one job per platform and suite, using
the same unfiltered suite command as local runs. The launcher runs all supported
variants sequentially, so CI does not maintain a separate runtime matrix. Each
VM currently uses four CPUs and 4 GiB RAM. Keep separate tmachine commands
sequential on a single host unless independently managing SSH ports and shared
setup-layer creation; GitHub matrix jobs provide parallelism across platforms.

The `Integration` workflow checks that the three base environments boot. Package
CI does not build deb/rpm artifacts or publish to the Store.
