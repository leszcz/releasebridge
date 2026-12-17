#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# Display generic help without needing root or reading OS metadata.
case "${1:-}" in
    --help|-h)
        echo "ReleaseBridge: controlled Linux release upgrades."
        echo "Debian and Ubuntu:"
        "$project_dir/debian-upgrade.sh" --help
        echo
        echo "CentOS, AlmaLinux and Rocky:"
        "$project_dir/el-upgrade.sh" --help
        exit 0
        ;;
esac

# shellcheck source=/dev/null
. /etc/os-release
case "${ID:-}" in
    debian|ubuntu) exec "$project_dir/debian-upgrade.sh" "$@" ;;
    centos|almalinux|rocky) exec "$project_dir/el-upgrade.sh" "$@" ;;
    *) echo "Unsupported Linux distribution: ${ID:-unknown}" >&2; exit 1 ;;
esac
