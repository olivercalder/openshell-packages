#!/bin/bash
# SPDX-FileCopyrightText: Copyright (c) 2026 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail
LIB_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
. "$LIB_DIR/user-context.sh"
# These are intentionally destructive package/runtime fixtures, not a host
# provisioning API. Keep lifecycle/mount checks in openshell.sh independent.
systemd-detect-virt --vm --quiet || {
    echo "platform fixtures require a disposable VM" >&2
    exit 1
}

install_packages()
{
    if command -v apt-get >/dev/null; then
        apt-get update
        # A fresh guest can still have background APT maintenance in progress.
        DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y "$@"
    elif command -v dnf >/dev/null; then
        dnf install -y "$@"
    else
        pacman -Syu --noconfirm --needed "$@"
    fi
}

install_test_tools()
{
    install_packages curl jq
}

install_docker_snap()
{
    local _attempt
    # dockerd selects the socket group at startup. Without this group the snap
    # can leave a root:root 0660 socket that rejects the user before runtime
    # confinement/no-new-privileges behavior is exercised.
    if ! getent group docker >/dev/null; then
        groupadd --system docker
    fi
    snap install docker

    for _attempt in {1..30}; do
        snap run docker info >/dev/null 2>&1 && return
        sleep 1
    done
    snap run docker info
}

install_system_docker()
{
    local _attempt ID VERSION_CODENAME
    if command -v apt-get >/dev/null; then
        . /etc/os-release
        if [ "$ID" = debian ]; then
            install_packages ca-certificates curl
            install -m 0755 -d /etc/apt/keyrings
            curl -fsSL https://download.docker.com/linux/debian/gpg \
                -o /etc/apt/keyrings/docker.asc
            chmod a+r /etc/apt/keyrings/docker.asc
            printf '%s\n' \
                "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $VERSION_CODENAME stable" \
                >/etc/apt/sources.list.d/docker.list
            install_packages docker-ce docker-ce-cli containerd.io
        else
            install_packages docker.io
        fi
    elif command -v dnf >/dev/null; then
        install_packages moby-engine
    else
        install_packages docker
    fi

    systemctl enable --now docker.service
    for _attempt in {1..30}; do
        docker info >/dev/null 2>&1 && return
        sleep 1
    done
    docker info
}

install_podman()
{
    local ID VERSION_ID
    if command -v apt-get >/dev/null; then
        install_packages podman uidmap slirp4netns fuse-overlayfs
    else
        install_packages podman
    fi
    if [ -r /etc/os-release ]; then
        . /etc/os-release
        if [ "$ID" = ubuntu ] && [ "$VERSION_ID" = 22.04 ] &&
            id "$TEST_USER" >/dev/null 2>&1; then
            "$LIB_DIR/test-user.sh" restart-user-manager
        fi
    fi
}

native_package_installed()
{
    local package=$1
    if command -v dpkg-query >/dev/null; then
        dpkg-query -W -f='${db:Status-Abbrev}' "$package" 2>/dev/null |
            grep -q '^ii '
    elif command -v rpm >/dev/null; then
        rpm -q "$package" >/dev/null 2>&1
    else
        pacman -Q "$package" >/dev/null 2>&1
    fi
}

native_package_present()
{
    local package=$1 package_state
    if command -v dpkg-query >/dev/null; then
        # Include unpacked or half-configured packages in safety checks and
        # cleanup, not only fully installed packages.
        package_state=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true)
        case "$package_state" in
            ''|not-installed|config-files) return 1 ;;
            *) return 0 ;;
        esac
    fi
    native_package_installed "$package"
}

installed_native_packages()
{
    local package
    for package in "$@"; do
        if native_package_installed "$package"; then
            printf '%s\n' "$package"
        fi
    done
}

stop_test_user_runtime_units()
{
    if ! id "$TEST_USER" >/dev/null 2>&1; then
        return
    fi
    # Never stop services belonging to an account not created by this fixture.
    if ! test -f "/var/lib/openshell-package-tests/user-$TEST_USER" ||
        test "$(cat "/var/lib/openshell-package-tests/user-$TEST_USER")" != "$(id -u "$TEST_USER")"; then
        return
    fi
    as_test_user systemctl --user disable --now \
            docker.service docker.socket podman.service podman.socket \
            2>/dev/null || true
}

disable_system_docker()
{
    systemctl disable --now docker.service docker.socket 2>/dev/null || true
    rm -f /var/run/docker.sock
}

remove_system_docker()
{
    local -a docker_packages
    stop_test_user_runtime_units
    disable_system_docker
    if command -v apt-get >/dev/null; then
        mapfile -t docker_packages < <(installed_native_packages \
            docker.io docker-cli docker-ce docker-ce-cli \
            docker-ce-rootless-extras docker-buildx-plugin \
            docker-compose-plugin containerd.io)
        if test "${#docker_packages[@]}" -gt 0; then
            apt-get -o DPkg::Lock::Timeout=300 remove -y "${docker_packages[@]}"
        fi
        rm -f /etc/apt/sources.list.d/docker.list /etc/apt/keyrings/docker.asc
    elif command -v dnf >/dev/null; then
        mapfile -t docker_packages < <(installed_native_packages \
            moby-engine moby-filesystem docker-ce docker-ce-cli \
            docker-ce-rootless-extras docker-buildx-plugin \
            docker-compose-plugin docker-cli containerd.io)
        if test "${#docker_packages[@]}" -gt 0; then
            dnf remove -y "${docker_packages[@]}"
        fi
    else
        mapfile -t docker_packages < <(installed_native_packages \
            docker docker-buildx docker-compose)
        if test "${#docker_packages[@]}" -gt 0; then
            pacman -Rns --noconfirm "${docker_packages[@]}"
        fi
    fi
    rm -f /run/docker.sock
    hash -r
}

remove_podman()
{
    local uid
    local -a podman_packages
    stop_test_user_runtime_units
    if id "$TEST_USER" >/dev/null 2>&1; then
        uid=$(id -u "$TEST_USER")
        rm -f "/run/user/$uid/podman/podman.sock"
    fi
    systemctl disable --now podman.service podman.socket 2>/dev/null || true
    if command -v apt-get >/dev/null; then
        mapfile -t podman_packages < <(installed_native_packages podman podman-docker)
        if test "${#podman_packages[@]}" -gt 0; then
            apt-get -o DPkg::Lock::Timeout=300 remove -y "${podman_packages[@]}"
        fi
    elif command -v dnf >/dev/null; then
        mapfile -t podman_packages < <(installed_native_packages podman podman-docker)
        if test "${#podman_packages[@]}" -gt 0; then
            dnf remove -y "${podman_packages[@]}"
        fi
    else
        mapfile -t podman_packages < <(installed_native_packages podman podman-docker)
        if test "${#podman_packages[@]}" -gt 0; then
            pacman -Rns --noconfirm "${podman_packages[@]}"
        fi
    fi
    rm -f /run/podman/podman.sock
    hash -r
}

remove_docker_snap()
{
    if snap list docker >/dev/null 2>&1; then
        snap remove --purge docker
    fi
}

assert_no_container_runtimes()
{
    local unit socket uid
    local -a candidates installed
    if command -v dpkg-query >/dev/null; then
        candidates=(docker.io docker-cli docker-ce docker-ce-cli docker-ce-rootless-extras docker-buildx-plugin docker-compose-plugin containerd.io podman podman-docker)
    elif command -v dnf >/dev/null; then
        candidates=(moby-engine moby-filesystem docker-ce docker-ce-cli docker-ce-rootless-extras docker-buildx-plugin docker-compose-plugin docker-cli containerd.io podman podman-docker)
    else
        candidates=(docker docker-buildx docker-compose podman podman-docker)
    fi
    mapfile -t installed < <(installed_native_packages "${candidates[@]}")
    if test "${#installed[@]}" -gt 0; then
        printf 'native container runtime packages remain installed:\n' >&2
        printf '  %s\n' "${installed[@]}" >&2
        return 1
    fi
    if snap list docker >/dev/null 2>&1; then
        echo "Docker snap remains installed" >&2
        return 1
    fi
    for unit in docker.service docker.socket podman.service podman.socket; do
        if systemctl is-active --quiet "$unit"; then
            echo "$unit remains active" >&2
            return 1
        fi
    done
    for socket in /run/docker.sock /run/podman/podman.sock; do
        if test -S "$socket"; then
            echo "$socket remains present" >&2
            return 1
        fi
    done
    if id "$TEST_USER" >/dev/null 2>&1; then
        uid=$(id -u "$TEST_USER")
        for socket in \
            "/run/user/$uid/docker.sock" \
            "/run/user/$uid/docker/docker.sock" \
            "/run/user/$uid/podman/podman.sock"; do
            if test -S "$socket"; then
                echo "$socket remains present" >&2
                return 1
            fi
        done
    fi
}

assert_no_system_docker()
{
    if curl --silent --fail --unix-socket /var/run/docker.sock \
        http://localhost/_ping >/dev/null 2>&1; then
        echo "system Docker is unexpectedly reachable" >&2
        return 1
    fi
}

assert_no_openshell_packages()
{
    local package
    if snap list openshell >/dev/null 2>&1; then
        echo "refusing to replace an existing openshell snap" >&2
        return 1
    fi
    for package in openshell openshell-gateway openshell-prover; do
        if native_package_present "$package"; then
            echo "refusing to replace an existing $package package" >&2
            return 1
        fi
    done
}

remove_openshell_packages()
{
    local package
    local -a packages=()

    # snapd stops the system and user services as part of removal. Purge avoids
    # retaining automatic snapshots of the test installation and credentials.
    if snap list openshell >/dev/null 2>&1; then
        snap remove --purge openshell
    fi

    for package in openshell-gateway openshell-prover openshell; do
        if native_package_present "$package"; then packages+=("$package"); fi
    done
    if test "${#packages[@]}" -gt 0; then
        # Native VM-driver children must exit before removing package files and
        # the test account's VM state. Never control an unrelated user's units.
        if id "$TEST_USER" >/dev/null 2>&1 &&
            test -f "/var/lib/openshell-package-tests/user-$TEST_USER" &&
            test "$(cat "/var/lib/openshell-package-tests/user-$TEST_USER")" = "$(id -u "$TEST_USER")"; then
            as_test_user systemctl --user disable --now openshell-gateway.service 2>/dev/null || true
            as_test_user systemctl --user kill --kill-whom=all openshell-gateway.service 2>/dev/null || true
            as_test_user systemctl --user reset-failed openshell-gateway.service 2>/dev/null || true
        fi
        if command -v apt-get >/dev/null; then
            apt-get -o DPkg::Lock::Timeout=300 remove -y "${packages[@]}"
        elif command -v dnf >/dev/null; then
            dnf remove -y "${packages[@]}"
        else
            pacman -Rns --noconfirm "${packages[@]}"
        fi
    fi
    assert_no_openshell_packages
}

install_local()
{
    local format=$1 directory=$2 artifact base gateway
    case "$format" in
        snap)
            artifact=$("$LIB_DIR/artifacts.sh" find-snap "$directory")
            snap install "$artifact" --dangerous
            if snap list docker >/dev/null 2>&1; then
                snap connect openshell:docker docker:docker-daemon
            else
                snap connect openshell:docker :docker
            fi
            snap connect openshell:podman :podman
            snap connect openshell:log-observe
            snap connect openshell:system-observe
            ;;
        deb)
            artifact=$("$LIB_DIR/artifacts.sh" find-deb "$directory")
            DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y "$artifact"
            ;;
        rpm)
            base=$("$LIB_DIR/artifacts.sh" find-rpm openshell "$directory")
            gateway=$("$LIB_DIR/artifacts.sh" find-rpm openshell-gateway "$directory")
            dnf install -y "$base" "$gateway"
            ;;
        *) echo "unsupported local package format: $format" >&2; return 2 ;;
    esac
}

case "${1-}" in
    install-local)
        if test "$#" -ne 3; then
            echo "usage: $0 install-local {snap|deb|rpm} DIR" >&2
            exit 2
        fi
        install_local "$2" "$3"
        ;;
    install-packages) shift; install_packages "$@" ;;
    install-test-tools) install_test_tools ;;
    install-docker-snap) install_docker_snap ;;
    install-system-docker) install_system_docker ;;
    install-podman) install_podman ;;
    disable-system-docker) disable_system_docker ;;
    assert-no-system-docker) assert_no_system_docker ;;
    assert-no-openshell-packages) assert_no_openshell_packages ;;
    remove-openshell-packages) remove_openshell_packages ;;
    assert-no-container-runtimes) assert_no_container_runtimes ;;
    remove-container-runtimes)
        remove_docker_snap
        remove_system_docker
        remove_podman
        assert_no_container_runtimes
        ;;
    *) echo "usage: $0 {install-local {snap|deb|rpm} DIR|install-packages PACKAGES...|install-test-tools|install-docker-snap|install-system-docker|install-podman|disable-system-docker|assert-no-system-docker|assert-no-openshell-packages|remove-openshell-packages|assert-no-container-runtimes|remove-container-runtimes}" >&2; exit 2 ;;
esac
