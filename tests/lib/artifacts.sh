#!/bin/bash
# SPDX-FileCopyrightText: Copyright (c) 2026 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

one_artifact()
{
    local label=$1 pattern candidate
    local -a candidates=()
    local -A seen=()
    shift
    for pattern in "$@"; do
        while read -r candidate; do
            if test -z "${seen[$candidate]-}"; then
                candidates+=("$candidate")
                seen[$candidate]=1
            fi
        done < <(compgen -G "$pattern" || true)
    done

    if test "${#candidates[@]}" -ne 1; then
        echo "expected one $label artifact, found ${#candidates[@]}" >&2
        printf '%s\n' "${candidates[@]}" >&2
        return 1
    fi
    printf '%s\n' "${candidates[0]}"
}

snap_artifact()
{
    local dir arch
    dir=$(realpath "$1") || return
    case "$(uname -m)" in
        x86_64) arch=amd64 ;;
        aarch64) arch=arm64 ;;
        *) echo "unsupported architecture: $(uname -m)" >&2; return 1 ;;
    esac
    one_artifact snap "$dir/openshell_*_${arch}.snap"
}

deb_artifact()
{
    local dir arch
    dir=$(realpath "$1") || return
    case "$(uname -m)" in
        x86_64) arch=amd64 ;;
        aarch64) arch=arm64 ;;
        *) echo "unsupported architecture: $(uname -m)" >&2; return 1 ;;
    esac
    one_artifact deb \
        "$dir/openshell_*_${arch}.deb" \
        "$dir/openshell-dev-${arch}.deb"
}

rpm_artifact()
{
    local package=$1 dir arch
    dir=$(realpath "$2") || return
    case "$(uname -m)" in
        x86_64) arch=x86_64 ;;
        aarch64) arch=aarch64 ;;
        *) echo "unsupported architecture: $(uname -m)" >&2; return 1 ;;
    esac
    one_artifact "$package RPM" \
        "$dir/${package}-[0-9]*.${arch}.rpm" \
        "$dir/${package}-dev-${arch}.rpm"
}

# Explicit artifact directory makes discovery reusable outside Spread. Reject
# ambiguous matches rather than silently testing a stale package.
usage()
{
    printf 'usage: %s find-snap DIR\n       %s find-deb DIR\n       %s find-rpm PACKAGE DIR\n' \
        "$0" "$0" "$0" >&2
}

case "${1-}" in
    find-snap)
        test "$#" -eq 2 || { usage; exit 2; }
        snap_artifact "$2"
        ;;
    find-deb)
        test "$#" -eq 2 || { usage; exit 2; }
        deb_artifact "$2"
        ;;
    find-rpm)
        test "$#" -eq 3 || { usage; exit 2; }
        rpm_artifact "$2" "$3"
        ;;
    *) usage; exit 2 ;;
esac
