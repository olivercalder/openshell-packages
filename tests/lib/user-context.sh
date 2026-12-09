#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Private library. Public interfaces are test-user.sh and openshell.sh.
# TEST_USER defaults to test. Always discover IDs/home from the account database.

TEST_USER=${TEST_USER:-test}

test_user_home()
{
    getent passwd "$TEST_USER" | cut -d: -f6
}

as_test_user()
{
    local user_home user_uid
    user_home=$(test_user_home)
    user_uid=$(id -u "$TEST_USER")
    (
        cd "$user_home" || exit 1
        runuser -u "$TEST_USER" -- env \
            HOME="$user_home" USER="$TEST_USER" LOGNAME="$TEST_USER" \
            XDG_RUNTIME_DIR="/run/user/$user_uid" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$user_uid/bus" \
            "$@"
    )
}
