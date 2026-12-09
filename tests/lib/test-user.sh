#!/bin/bash
# SPDX-FileCopyrightText: Copyright (c) 2026 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0
# Destructive fixture: use only in disposable test VMs, never on a workstation.
# TEST_USER defaults to test. Refuse to adopt or delete an existing account.

set -euo pipefail
LIB_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
. "$LIB_DIR/user-context.sh"
FIXTURE_DIR=/var/lib/openshell-package-tests
[[ $TEST_USER =~ ^[a-z_][a-z0-9_-]*$ ]] || exit 2
FIXTURE_MARKER="$FIXTURE_DIR/user-$TEST_USER"
case "${1-}" in
    create-test-user|remove-test-user|grant-docker-access|assert-subordinate-ids|restart-user-manager)
        systemd-detect-virt --vm --quiet || {
            echo "account fixtures require a disposable VM" >&2
            exit 1
        }
        ;;
esac

require_owned_user()
{
    if ! test -f "$FIXTURE_MARKER" ||
        test "$(cat "$FIXTURE_MARKER")" != "$(id -u "$TEST_USER")"; then
        echo "refusing to alter unowned account $TEST_USER" >&2
        return 1
    fi
}

assert_available()
{
    if id "$TEST_USER" >/dev/null 2>&1 || test -e "/home/$TEST_USER" ||
        test -L "/home/$TEST_USER" || test -e "$FIXTURE_MARKER"; then
        echo "refusing to reuse existing account/home $TEST_USER" >&2
        return 1
    fi
}

wait_for_manager()
{
    local _attempt
    for _attempt in {1..30}; do
        if as_test_user systemctl --user daemon-reload; then return; fi
        sleep 1
    done
    return 1
}

restart_manager()
{
    local user_uid _attempt
    require_owned_user
    user_uid=$(id -u "$TEST_USER")
    systemctl stop "user@$user_uid.service"
    for _attempt in {1..30}; do
        if ! systemctl is-active --quiet "user@$user_uid.service"; then break; fi
        sleep 1
    done
    if systemctl is-active --quiet "user@$user_uid.service"; then return 1; fi
    systemctl start "user-runtime-dir@$user_uid.service" "user@$user_uid.service"
    wait_for_manager
}

case "${1-}" in
    assert-test-user-available) assert_available ;;
    create-test-user)
        assert_available
        install -d -m 700 "$FIXTURE_DIR"
        useradd --create-home --shell /bin/bash "$TEST_USER"
        id -u "$TEST_USER" >"$FIXTURE_MARKER"
        loginctl enable-linger "$TEST_USER"
        systemctl start "user-runtime-dir@$(id -u "$TEST_USER").service" \
            "user@$(id -u "$TEST_USER").service"
        wait_for_manager
        ;;
    remove-test-user)
        if ! test -f "$FIXTURE_MARKER"; then exit 0; fi
        if ! id "$TEST_USER" >/dev/null 2>&1; then
            rm -f "$FIXTURE_MARKER"
            exit 0
        fi
        require_owned_user
        loginctl disable-linger "$TEST_USER" 2>/dev/null || true
        loginctl terminate-user "$TEST_USER" 2>/dev/null || true
        systemctl stop "user@$(id -u "$TEST_USER").service" 2>/dev/null || true
        userdel --remove "$TEST_USER"
        if id "$TEST_USER" >/dev/null 2>&1; then exit 1; fi
        rm -f "$FIXTURE_MARKER"
        ;;
    grant-docker-access)
        if test "$#" -gt 2; then
            echo "usage: $0 grant-docker-access [native|snap]" >&2
            exit 2
        fi
        case "${2:-native}" in
            native|snap) ;;
            *) echo "usage: $0 grant-docker-access [native|snap]" >&2; exit 2 ;;
        esac
        require_owned_user
        usermod -aG docker "$TEST_USER"
        restart_manager
        if test "${2:-native}" = snap; then
            as_test_user snap run docker info >/dev/null
        else
            as_test_user docker info >/dev/null
        fi
        ;;
    assert-subordinate-ids)
        require_owned_user
        # useradd normally allocates non-overlapping ranges. Do not invent a
        # fixed range that may already belong to another account.
        grep -q "^$TEST_USER:" /etc/subuid
        grep -q "^$TEST_USER:" /etc/subgid
        ;;
    restart-user-manager) restart_manager ;;
    run-as-test-user) shift; as_test_user "$@" ;;
    get-home) test_user_home ;;
    *) echo "usage: $0 {assert-test-user-available|create-test-user|remove-test-user|grant-docker-access [native|snap]|assert-subordinate-ids|restart-user-manager|get-home|run-as-test-user COMMAND...}" >&2; exit 2 ;;
esac
