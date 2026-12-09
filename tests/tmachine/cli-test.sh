#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Check variant selection and failure/cancellation behavior without starting VMs.
set -euo pipefail
cli=$(realpath "${1:-$(dirname "$0")/cli.sh}")
tmp=$(mktemp -d)
launcher=''
cleanup() {
    if [[ -n "$launcher" ]]; then
        kill -TERM "$launcher" 2>/dev/null || true
        wait "$launcher" 2>/dev/null || true
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
printf '#!%s\n' "$(command -v bash)" > "$tmp/tmachine"
cat >> "$tmp/tmachine" <<'MOCK'
printf '%s\n' "$@"
printf '%s\n' "${5-}" >> "$TMACHINE_TEST_CALLS"
if [[ -n "${TMACHINE_TEST_BLOCK_FILE-}" ]]; then
    printf '%s\n' "$$" > "$TMACHINE_TEST_BLOCK_FILE"
    exec sleep 60
fi
if [[ -n "${TMACHINE_TEST_FAIL_INSTALLER-}" && "${5-}" == "$TMACHINE_TEST_FAIL_INSTALLER" ]]; then
    exit 7
fi
MOCK
chmod +x "$tmp/tmachine"
export TMACHINE_BINARY="$tmp/tmachine" TMACHINE_CONFIG=package-tests.yaml
export TMACHINE_TEST_CALLS="$tmp/calls"
checks=0

native_args() { printf '%s\n' --config package-tests.yaml "$@"; }
suite_calls() {
    local platform=$1 suite=$2 installer
    shift 2
    for installer in "$@"; do native_args test "$platform" "$installer" "$suite"; done
}
expect_calls() {
    local expected=$1 actual
    shift
    actual=$(bash "$cli" "$@" 2>"$tmp/stderr")
    if [[ "$actual" != "$expected" ]]; then
        printf 'FAIL %s\nExpected:\n%s\nActual:\n%s\n' "$*" "$expected" "$actual" >&2
        exit 1
    fi
    checks=$((checks + 1))
}
expect_error() {
    local message=$1 output
    shift
    : > "$TMACHINE_TEST_CALLS"
    if output=$(bash "$cli" "$@" 2>&1); then
        echo "FAIL: unexpectedly accepted $*" >&2
        exit 1
    fi
    if [[ "$output" != *"$message"* || -s "$TMACHINE_TEST_CALLS" ]]; then
        printf 'FAIL %s: expected preflight error containing %s, got %s\n' "$*" "$message" "$output" >&2
        exit 1
    fi
    checks=$((checks + 1))
}

for platform in ubuntu-24.04 ubuntu-26.04 fedora-44; do
    expect_calls "$(native_args setup "$platform")" setup "$platform"
    expect_calls "$(native_args layer-key "$platform")" layer-key "$platform"
    expect_calls "$(suite_calls "$platform" boot none)" test "$platform" boot
    expect_calls "$(suite_calls "$platform" snap snap-none snap-docker snap-podman snap-docker-podman snap-docker-snap)" \
        test "$platform" snap
    for runtime in none docker podman docker-snap; do
        expect_calls "$(suite_calls "$platform" snap "snap-$runtime")" test "$platform" snap --runtime "$runtime"
    done
    expect_calls "$(suite_calls "$platform" snap snap-docker-podman)" test "$platform" snap --runtime docker+podman
    for order in 'docker podman' 'podman docker'; do
        read -r first second <<< "$order"
        expect_calls "$(suite_calls "$platform" snap snap-docker snap-podman)" \
            test "$platform" snap --runtime "$first" --runtime "$second"
    done
    expect_calls "$(suite_calls "$platform" snap snap-none snap-docker snap-docker-podman)" \
        test "$platform" snap --runtime docker+podman --runtime=none --runtime docker --runtime none --runtime docker+podman
    expect_calls "$(suite_calls "$platform" snap-store none-docker)" test "$platform" snap-store --runtime docker
done

expect_calls "$(suite_calls ubuntu-24.04 deb deb-docker deb-vm)" test ubuntu-24.04 deb
expect_calls "$(suite_calls ubuntu-26.04 deb deb-docker deb-podman deb-vm)" test ubuntu-26.04 deb
expect_calls "$(suite_calls fedora-44 rpm rpm-podman)" test fedora-44 rpm
expect_calls "$(suite_calls ubuntu-24.04 snap-store none-docker)" test ubuntu-24.04 snap-store
for platform in ubuntu-26.04 fedora-44; do
    expect_calls "$(suite_calls "$platform" snap-store none-docker none-podman)" test "$platform" snap-store
done
expect_calls "$(suite_calls ubuntu-26.04 deb deb-vm)" test ubuntu-26.04 deb --runtime vm
expect_calls "$(suite_calls ubuntu-26.04 deb deb-docker deb-podman)" test ubuntu-26.04 deb --runtime podman --runtime docker
expect_calls "$(suite_calls ubuntu-26.04 boot none none-vm)" test ubuntu-26.04 boot --runtime vm --runtime none
expect_calls "$(native_args install ubuntu-24.04 snap-docker)" install ubuntu-24.04 snap --runtime docker
expect_calls "$(native_args install ubuntu-24.04 snap-none)" install ubuntu-24.04 snap --runtime none
expect_calls "$(native_args install ubuntu-26.04 none-docker; native_args install ubuntu-26.04 none-podman)" \
    install ubuntu-26.04 snap-store --runtime docker --runtime podman
expect_calls "$(suite_calls ubuntu-26.04 snap snap-docker)" test ubuntu-26.04 snap --runtime=docker --runtime docker

expect_error 'a platform is required' test
expect_error 'a testsuite is required' test ubuntu-26.04
expect_error 'unknown platform' test ubuntu-26.04-docker snap
expect_error 'unknown testsuite' test ubuntu-26.04 wat
expect_error 'unexpected argument' test ubuntu-26.04 snap snap
expect_error 'unexpected argument' test ubuntu-26.04 snap --other docker
expect_error 'requires a value' test ubuntu-26.04 snap --runtime
expect_error 'requires a value' test ubuntu-26.04 snap --runtime --help
expect_error 'unknown runtime variant' test ubuntu-26.04 snap --runtime=wat
expect_error 'unknown runtime variant' test ubuntu-26.04 snap --runtime docker,podman
expect_error 'unknown runtime variant' test ubuntu-26.04 snap --runtime docker-podman
expect_error 'not supported' test ubuntu-26.04 snap --runtime vm
expect_error 'not supported' test fedora-44 deb
expect_error 'not supported' test ubuntu-26.04 rpm
expect_error 'not supported' test ubuntu-26.04 deb --runtime none
expect_error 'not supported' test ubuntu-26.04 snap-store --runtime docker+podman
expect_error 'not supported' test ubuntu-24.04 deb --runtime podman
expect_error 'not supported' test ubuntu-24.04 snap-store --runtime podman
expect_error 'not supported' test fedora-44 rpm --runtime docker
expect_error 'not supported' test fedora-44 boot --runtime vm
# Invalid unions must fail before even the valid members start running.
expect_error 'not supported' test ubuntu-26.04 snap --runtime docker --runtime vm
expect_error 'not supported' test ubuntu-24.04 snap-store --runtime docker --runtime podman
expect_error 'explicit --runtime' install ubuntu-26.04 snap
expect_error 'explicit --runtime' install ubuntu-26.04 boot
expect_error 'only a baseline platform' setup ubuntu-26.04 --runtime docker

# A failed variant must not hide the rest of the full suite, or produce success.
export TMACHINE_TEST_FAIL_INSTALLER=snap-docker
if actual=$(bash "$cli" test ubuntu-26.04 snap 2>"$tmp/stderr"); then
    echo 'FAIL: a failed variant returned overall success' >&2
    exit 1
fi
expected=$(suite_calls ubuntu-26.04 snap snap-none snap-docker snap-podman snap-docker-podman snap-docker-snap)
[[ "$actual" == "$expected" ]]
grep -q 'FAIL ubuntu-26.04 snap / runtime docker (exit 7)' "$tmp/stderr"
grep -q 'PASS ubuntu-26.04 snap / runtime docker-snap' "$tmp/stderr"
unset TMACHINE_TEST_FAIL_INSTALLER
checks=$((checks + 1))

# Forward cancellation to the active native runner and never start another one.
export TMACHINE_TEST_BLOCK_FILE="$tmp/child"
: > "$TMACHINE_TEST_CALLS"
bash "$cli" test ubuntu-26.04 snap --runtime docker --runtime podman >"$tmp/stdout" 2>"$tmp/stderr" &
launcher=$!
for _ in {1..100}; do
    if [[ -s "$TMACHINE_TEST_BLOCK_FILE" ]]; then break; fi
    sleep 0.05
done
[[ -s "$TMACHINE_TEST_BLOCK_FILE" ]]
read -r native_pid < "$TMACHINE_TEST_BLOCK_FILE"
kill -TERM "$launcher"
result=0
wait "$launcher" || result=$?
launcher=''
[[ "$result" == 143 ]]
if kill -0 "$native_pid" 2>/dev/null; then
    echo 'FAIL: native runner survived cancellation' >&2
    exit 1
fi
[[ "$(cat "$TMACHINE_TEST_CALLS")" == snap-docker ]]
unset TMACHINE_TEST_BLOCK_FILE
checks=$((checks + 1))

bash "$cli" --help >/dev/null
bash "$cli" test --help >/dev/null
printf 'Passed %s variant-selection checks, including failure handling and cancellation.\n' "$checks"
