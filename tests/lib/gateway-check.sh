#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Run inside a disposable test VM after Ansible has configured the gateway.
set -Eeuo pipefail
trap 'printf "FAIL %s:%s: %s (exit %s)\n" "${BASH_SOURCE[0]}" "$LINENO" "$BASH_COMMAND" "$?" >&2' ERR
LIB_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
. "$LIB_DIR/user-context.sh"
check() {
    printf '\nChecking: %s\n' "$*"
    bash "$LIB_DIR/openshell.sh" "$@"
}

printf 'Gateway scenario: scope=%s driver=%s action=%s reject=%s\n' \
    "$TEST_SCOPE" "$TEST_DRIVER" "$TEST_ACTION" "$TEST_REJECT"

if test "$TEST_SCOPE" = user && test "$TEST_SNAP" = true; then
    if systemctl is-active --quiet snap.openshell.system-gateway.service; then
        echo 'system gateway unexpectedly active in user mode' >&2
        exit 1
    fi
elif test "$TEST_SCOPE" = system; then
    # A rejected configuration may fail to start; the rejection helper examines it.
    if test "$TEST_REJECT" != true; then
        systemctl is-active --quiet "$TEST_SERVICE"
    fi
fi

if test "$TEST_REJECT" = true; then
    check assert-sandbox-lifecycle-rejected "$TEST_SCOPE" "$TEST_SERVICE" "$TEST_TLS" "$TEST_USER_TLS"
    exit
fi

check wait-for-tls "$TEST_TLS"
if test "$TEST_TLS" != "$TEST_USER_TLS"; then
    check copy-client-tls "$TEST_TLS" "$TEST_USER_TLS"
fi
check register-gateway
check wait-for-gateway
check assert-driver "$TEST_DRIVER"
case "$TEST_ACTION" in
    gateway) ;;
    lifecycle)
        args=()
        if test "$TEST_NNP" = true; then args+=(--check-no-new-privs); fi
        check check-sandbox-lifecycle "${args[@]}"
        ;;
    mounts)
        for operation in read write chmod; do
            check "check-bind-mount-$operation"
        done
        ;;
    *) echo "Unknown test action: $TEST_ACTION" >&2; exit 2 ;;
esac
