#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Package-local argument translation; upstream tmachine still owns VM execution.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: tmachine test PLATFORM SUITE [--runtime RUNTIME ...]
       tmachine install PLATFORM SUITE [--runtime RUNTIME ...]
       tmachine setup PLATFORM
       tmachine layer-key PLATFORM

Platforms: ubuntu-24.04, ubuntu-26.04, fedora-44
Suites:    snap, deb, rpm, snap-store, boot
Variants:  none, docker, podman, docker+podman, docker-snap, vm

Without --runtime, test runs every supported variant for the suite/platform
(boot defaults to the baseline only). Repeat the flag to select separate variants;
docker+podman explicitly selects the variant with both installed. Duplicates
are ignored. All selections are validated before any tests start.
install requires an explicit --runtime selection, including none if appropriate.
The suite selects the OpenShell package installer automatically.
snap-store installs from the Store afresh during testing, not during install.
HELP
}

die() {
    echo "tmachine: $*" >&2
    exit 2
}

case "${1-}" in
    -h|--help|help) usage; exit 0 ;;
    '') usage >&2; exit 2 ;;
esac
command=$1
shift
case "$command" in test|install|setup|layer-key) ;; *) die "unknown command: $command (use --help)" ;; esac
if [[ "${1-}" == --help || "${1-}" == -h ]]; then usage; exit 0; fi
[[ $# -ge 1 ]] || die 'a platform is required (use --help)'
platform=$1
shift
case "$platform" in
    ubuntu-24.04|ubuntu-26.04|fedora-44) ;;
    *) die "unknown platform: $platform" ;;
esac
if [[ "$command" == setup || "$command" == layer-key ]]; then
    [[ $# == 0 ]] || die "$command takes only a baseline platform"
    exec "$TMACHINE_BINARY" --config "$TMACHINE_CONFIG" "$command" "$platform"
fi

[[ $# -ge 1 ]] || die 'a testsuite is required (use --help)'
if [[ "$1" == --help || "$1" == -h ]]; then usage; exit 0; fi
suite=$1
shift
case "$suite" in snap|deb|rpm|snap-store|boot) ;; *) die "unknown testsuite: $suite" ;; esac
declare -A requested=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --runtime)
            [[ $# -ge 2 && "$2" != -* ]] || die '--runtime requires a value'
            runtime=$2
            shift 2
            ;;
        --runtime=*) runtime=${1#*=}; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unexpected argument: $1 (use --help)" ;;
    esac
    case "$runtime" in
        none|docker|podman|docker+podman|docker-snap|vm) requested["$runtime"]=1 ;;
        *) die "unknown runtime variant: $runtime; choose none, docker, podman, docker+podman, docker-snap, or vm" ;;
    esac
done

# One supported-variant list drives defaults, filtering, and validation, including
# the older Ubuntu's system-only Podman snap scenarios.
case "$suite:$platform" in
    snap:*) supported=(none docker podman docker+podman docker-snap) ;;
    deb:ubuntu-24.04) supported=(docker vm) ;;
    deb:ubuntu-26.04) supported=(docker podman vm) ;;
    rpm:fedora-44) supported=(podman) ;;
    snap-store:ubuntu-24.04) supported=(docker) ;;
    snap-store:*) supported=(docker podman) ;;
    boot:fedora-44) supported=(none docker podman docker+podman docker-snap) ;;
    boot:*) supported=(none docker podman docker+podman docker-snap vm) ;;
    *) die "the $suite suite is not supported on $platform" ;;
esac

if [[ ${#requested[@]} == 0 ]]; then
    [[ "$command" != install ]] || die 'install requires an explicit --runtime variant (use --runtime none for no runtime)'
    if [[ "$suite" == boot ]]; then
        requested[none]=1
    else
        for runtime in "${supported[@]}"; do requested["$runtime"]=1; done
    fi
fi
for runtime in "${!requested[@]}"; do
    found=false
    for candidate in "${supported[@]}"; do
        if [[ "$runtime" == "$candidate" ]]; then found=true; break; fi
    done
    $found || die "runtime variant $runtime is not supported for $suite on $platform; supported variants: ${supported[*]}"
done

# Use suite order rather than flag order. Each invocation gets its own disposable
# tmachine overlay; failures must not hide the remaining selected variants.
format=$suite
case "$suite" in snap-store|boot) format=none ;; esac
child=''
# Invoked indirectly by the signal traps below.
# shellcheck disable=SC2317,SC2329
cancel() {
    trap - INT TERM
    if [[ -n "$child" ]]; then
        kill -s "$1" "$child" 2>/dev/null || true
        wait "$child" || true
    fi
    exit "$2"
}
trap 'cancel INT 130' INT
trap 'cancel TERM 143' TERM
status=0
for runtime in "${supported[@]}"; do
    [[ -n "${requested[$runtime]-}" ]] || continue
    installer_runtime=$runtime
    if [[ "$runtime" == docker+podman ]]; then installer_runtime='docker-podman'; fi
    installer=$format-$installer_runtime
    if [[ "$installer" == none-none ]]; then installer=none; fi
    args=(--config "$TMACHINE_CONFIG" "$command" "$platform" "$installer")
    if [[ "$command" == test ]]; then args+=("$suite"); fi
    printf '\n==> %s %s / runtime %s\n' "$platform" "$suite" "$runtime" >&2
    "$TMACHINE_BINARY" "${args[@]}" <&0 &
    child=$!
    if wait "$child"; then
        printf 'PASS %s %s / runtime %s\n' "$platform" "$suite" "$runtime" >&2
    else
        result=$?
        printf 'FAIL %s %s / runtime %s (exit %s)\n' "$platform" "$suite" "$runtime" "$result" >&2
        status=1
    fi
    child=''
done
exit "$status"
