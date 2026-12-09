#!/bin/bash
# SPDX-FileCopyrightText: Copyright (c) 2026 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0
# Standalone checks against an already-running gateway. Run as root to execute
# CLI commands as TEST_USER (default: test). Mounts use MOUNT_DRIVER and optional
# MOUNT_SOURCE (existing writable parent) / MOUNT_SELINUX_LABEL. No harness state.

set -Eeuo pipefail
trap 'printf "FAIL %s:%s: %s (exit %s)\n" "${BASH_SOURCE[0]}" "$LINENO" "$BASH_COMMAND" "$?" >&2' ERR
LIB_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
. "$LIB_DIR/user-context.sh"
TEST_HOME=$(test_user_home)

new_sandbox_name()
{
    local suffix
    suffix=$(tr -d '-' </proc/sys/kernel/random/uuid)
    # Sandbox names are limited to 19 characters. Keep a random suffix without
    # making the descriptive prefix or UUID exceed that limit.
    printf '%s-%.12s\n' "$1" "$suffix"
}

wait_for_tls()
{
    local tls_dir=$1 _attempt
    for _attempt in {1..120}; do
        if test -s "$tls_dir/ca.crt" && \
            test -s "$tls_dir/client/tls.crt" && \
            test -s "$tls_dir/client/tls.key"; then
            return
        fi
        sleep 1
    done
    echo "TLS bundle was not generated under $tls_dir" >&2
    return 1
}

register_gateway()
{
    as_test_user openshell gateway add \
        https://127.0.0.1:17670 --local --name openshell

    as_test_user openshell gateway list --output json | jq -e '
        any(.[];
            .name == "openshell"
            and .endpoint == "https://127.0.0.1:17670"
            and .active == true
            and .auth == "mtls")
    '
}

wait_for_gateway()
{
    local _attempt
    for _attempt in {1..120}; do
        if as_test_user openshell status --output json 2>/dev/null | jq -e '
            .status == "connected"
            and .authentication.status == "authenticated"
        ' >/dev/null; then
            return
        fi
        sleep 1
    done
    as_test_user openshell status --output json | jq -e '
        .status == "connected" and .authentication.status == "authenticated"
    '
}

assert_driver()
{
    local expected=$1 info='' _attempt
    for _attempt in {1..30}; do
        if info=$(as_test_user openshell gateway info --output json 2>/dev/null) &&
            jq -e --arg expected "$expected" '
                (.compute_drivers | length) == 1
                and .compute_drivers[0].name == $expected
                and (
                    .compute_drivers[0].capabilities.driver_name == $expected
                    or .compute_drivers[0].capabilities.driver_name == "openshell-driver-\($expected)"
                )
            ' <<<"$info" >/dev/null; then
            return
        fi
        sleep 1
    done

    printf '%s\n' "$info"
    jq -e --arg expected "$expected" '
            (.compute_drivers | length) == 1
            and .compute_drivers[0].name == $expected
            and (
                .compute_drivers[0].capabilities.driver_name == $expected
                or .compute_drivers[0].capabilities.driver_name == "openshell-driver-\($expected)"
            )
        ' <<<"$info"
}

sandbox_mount_lifecycle()
{
    local operation=$1 project target=/sandbox/project mount driver_config
    local read_marker nested_marker output
    : "${MOUNT_DRIVER:?set MOUNT_DRIVER to docker, podman or vm}"
    case "$MOUNT_DRIVER" in docker|podman|vm) ;; *) return 2 ;; esac
    # Never overwrite caller files. Only this invocation's fresh directory is
    # removed, after its sandbox has been deleted.
    local source_base=${MOUNT_SOURCE:-$TEST_HOME}
    OS_TEST_PROJECT=$(as_test_user mktemp -d "$source_base/openshell-mount.XXXXXXXX")
    project=$OS_TEST_PROJECT
    OS_TEST_SANDBOX=$(new_sandbox_name mount)
    local sandbox=$OS_TEST_SANDBOX
    trap cleanup_mount_sandbox EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    as_test_user install -d -m 777 "$project/src"
    printf %s host-read-marker |
        as_test_user tee "$project/README.txt" >/dev/null
    printf %s host-write-initial |
        as_test_user tee "$project/writable.txt" >/dev/null
    printf %s nested-marker |
        as_test_user tee "$project/src/input.txt" >/dev/null
    as_test_user tee "$project/script.sh" >/dev/null <<'EOF'
#!/bin/sh
printf '%s\n' chmod-marker
EOF
    chmod 777 "$project" "$project/src"
    chmod 666 "$project/README.txt" "$project/writable.txt" "$project/src/input.txt"
    chmod 644 "$project/script.sh"
    if test "$operation" = chmod && test "$MOUNT_DRIVER" = docker; then
        chown 1000:1000 "$project/script.sh"
    fi

    mount=$(jq -cn \
        --arg source "$project" \
        --arg target "$target" \
        --arg mount_label "${MOUNT_SELINUX_LABEL-}" '
        {type:"bind", source:$source, target:$target, read_only:false}
        + if $mount_label == "" then {} else {selinux_label:$mount_label} end')
    driver_config=$(jq -cn \
        --arg driver "$MOUNT_DRIVER" \
        --argjson mount "$mount" \
        '{($driver): {mounts: [$mount]}}')

    as_test_user openshell sandbox create \
        --name "$sandbox" --detach --output json \
        --driver-config-json "$driver_config" -- \
        sleep infinity |
        jq -e --arg name "$sandbox" '.name == $name and .phase == "Ready"'

    case "$operation" in
        read)
            read_marker=$(as_test_user openshell sandbox exec \
                --name "$sandbox" --no-tty --no-login-shell -- \
                cat "$target/README.txt" </dev/null)
            nested_marker=$(as_test_user openshell sandbox exec \
                --name "$sandbox" --no-tty --no-login-shell -- \
                cat "$target/src/input.txt" </dev/null)
            test "$read_marker:$nested_marker" = host-read-marker:nested-marker
            ;;
        write)
            printf %s sandbox-overwrite |
                as_test_user openshell sandbox exec \
                    --name "$sandbox" --no-tty --no-login-shell -- \
                    tee "$target/writable.txt" >/dev/null
            printf %s sandbox-created |
                as_test_user openshell sandbox exec \
                    --name "$sandbox" --no-tty --no-login-shell -- \
                    tee "$target/generated.txt" >/dev/null
            test "$(cat "$project/writable.txt")" = sandbox-overwrite
            test "$(cat "$project/generated.txt")" = sandbox-created
            ;;
        chmod)
            test "$(stat -c %a "$project/script.sh")" = 644
            as_test_user openshell sandbox exec \
                --name "$sandbox" --no-tty --no-login-shell -- \
                chmod 751 "$target/script.sh" </dev/null
            output=$(as_test_user openshell sandbox exec \
                --name "$sandbox" --no-tty --no-login-shell -- \
                "$target/script.sh" </dev/null)
            test "$output" = chmod-marker
            test "$(stat -c %a "$project/script.sh")" = 751
            ;;
    esac

    as_test_user openshell sandbox delete "$sandbox"
    wait_for_deletion "$sandbox"
    rm -rf -- "$OS_TEST_PROJECT"
    trap - EXIT INT TERM
}

sandbox_lifecycle()
{
    OS_TEST_SANDBOX=$(new_sandbox_name life)
    local sandbox=$OS_TEST_SANDBOX marker="openshell-test-$OS_TEST_SANDBOX"
    local output
    trap cleanup_sandbox EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    as_test_user openshell sandbox create \
        --name "$sandbox" --detach --output json -- \
        sleep infinity |
        jq -e --arg name "$sandbox" \
            '.name == $name and .workspace == "default" and .phase == "Ready"'

    as_test_user openshell sandbox get "$sandbox" --output json |
        jq -e --arg name "$sandbox" '.name == $name and .phase == "Ready"'

    output=$(as_test_user openshell sandbox exec \
        --name "$sandbox" --no-tty --no-login-shell -- \
        printf '%s\n' "$marker" </dev/null)
    test "$output" = "$marker"

    if test "${1-}" = --check-no-new-privs; then
        as_test_user openshell sandbox exec \
            --name "$sandbox" --no-tty --no-login-shell -- \
            grep -E '^NoNewPrivs:[[:space:]]+1[[:space:]]*$' /proc/self/status </dev/null
    fi

    as_test_user openshell sandbox delete "$sandbox"
    wait_for_deletion "$sandbox"
    trap - EXIT INT TERM
}

wait_for_deletion()
{
    local sandbox=$1 list _attempt
    for _attempt in {1..120}; do
        if list=$(as_test_user openshell sandbox list --page-size 1000 --output json) &&
            jq -e --arg name "$sandbox" '
                (.sandboxes | type == "array")
                and all(.sandboxes[]; .name != $name)
            ' <<<"$list" >/dev/null; then
            return
        fi
        sleep 1
    done
    echo "sandbox $sandbox was not deleted" >&2
    return 1
}

assert_lifecycle_unsupported()
{
    local scope=$1 service=$2 tls_dir=$3
    local user_tls=${4:-$tls_dir} state='' logs output sandbox _attempt
    case "$scope" in user|system) ;; *) return 2 ;; esac

    for _attempt in {1..60}; do
        if test "$scope" = user; then
            state=$(as_test_user systemctl --user is-active "$service" 2>/dev/null || true)
        else
            state=$(systemctl is-active "$service" 2>/dev/null || true)
        fi
        case "$state" in
            failed|inactive) break ;;
            active)
                if ss -ltnH 'sport = :17670' | grep -q .; then
                    break
                fi
                ;;
        esac
        sleep 1
    done

    if test "$state" != active; then
        if test "$scope" = user; then
            logs=$(as_test_user journalctl --user -u "$service" --no-pager)
        else
            logs=$(journalctl -u "$service" --no-pager)
        fi
        printf '%s\n' "$logs"
        grep -Eiq \
            'no compute driver configured|no responsive .* socket|permission denied|apparmor=.*denied' \
            <<<"$logs"
        return
    fi

    wait_for_tls "$tls_dir"
    if test "$user_tls" != "$tls_dir"; then
        copy_tls "$tls_dir" "$user_tls"
    fi
    register_gateway
    wait_for_gateway

    OS_TEST_SANDBOX=$(new_sandbox_name deny)
    sandbox=$OS_TEST_SANDBOX
    trap cleanup_sandbox EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if output=$(as_test_user openshell sandbox create \
        --name "$sandbox" --detach -- sleep infinity 2>&1); then
        as_test_user openshell sandbox delete "$sandbox" \
            >/dev/null 2>&1 || true
        echo "unsupported runtime created a sandbox successfully" >&2
        return 1
    fi
    printf '%s\n' "$output"
    grep -Eiq \
        'docker|podman|container|apparmor|permission|denied|compute driver|sandbox' \
        <<<"$output"
}

cleanup_sandbox()
{
    as_test_user openshell sandbox delete "$OS_TEST_SANDBOX" >/dev/null 2>&1 || true
}

cleanup_mount_sandbox()
{
    # If deletion fails, leave the source in place for diagnostics rather than
    # removing a directory still mounted by a running sandbox.
    as_test_user openshell sandbox delete "$OS_TEST_SANDBOX" >/dev/null 2>&1 || true
    if wait_for_deletion "$OS_TEST_SANDBOX" >/dev/null 2>&1; then
        rm -rf -- "$OS_TEST_PROJECT"
    fi
}

copy_tls()
{
    local source_tls=$1 user_tls=$2 file
    wait_for_tls "$source_tls"
    as_test_user openshell --version
    as_test_user install -d -m 700 "$user_tls/client"
    for file in ca.crt client/tls.crt client/tls.key; do
        install -m 600 -o "$TEST_USER" -g "$(id -gn "$TEST_USER")" \
            "$source_tls/$file" "$user_tls/$file"
    done
}

case "${1-}" in
    wait-for-tls) wait_for_tls "$2" ;;
    copy-client-tls) copy_tls "$2" "$3" ;;
    register-gateway) register_gateway ;;
    wait-for-gateway) wait_for_gateway ;;
    assert-driver) assert_driver "$2" ;;
    check-sandbox-lifecycle)
        shift
        case "$#:${1-}" in
            0:|1:--check-no-new-privs) sandbox_lifecycle "$@" ;;
            *) echo "usage: $0 check-sandbox-lifecycle [--check-no-new-privs]" >&2; exit 2 ;;
        esac
        ;;
    check-bind-mount-read) sandbox_mount_lifecycle read ;;
    check-bind-mount-write) sandbox_mount_lifecycle write ;;
    check-bind-mount-chmod) sandbox_mount_lifecycle chmod ;;
    assert-sandbox-lifecycle-rejected) shift; assert_lifecycle_unsupported "$@" ;;
    *) echo "usage: $0 {wait-for-tls DIR|copy-client-tls SRC DEST|register-gateway|wait-for-gateway|assert-driver NAME|check-sandbox-lifecycle [--check-no-new-privs]|check-bind-mount-read|check-bind-mount-write|check-bind-mount-chmod|assert-sandbox-lifecycle-rejected SCOPE SERVICE TLS [USER_TLS]}" >&2; exit 2 ;;
esac
