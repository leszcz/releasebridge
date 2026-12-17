#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

work_dir=/root/debian-release-upgrade
state_file="$work_dir/stage"
force_ipv4=true
check_only=false

fail() {
    printf '\nError: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'HELP'
Usage: debian-upgrade.sh [--check] [--dual-stack]

Upgrade one release at a time:
  Debian: 10 -> 11 -> 12 -> 13
  Ubuntu: 22.04 -> 24.04 -> 26.04 LTS
  CentOS / AlmaLinux / Rocky: see el-upgrade.sh --help

  --check       Check local prerequisites without changing APT sources.
  --dual-stack  Allow both IPv4 and IPv6 for APT commands run by this script.
  --help        Show this help.

Run as root, preferably in a persistent terminal session.
HELP
}

release_name() {
    case "$1" in
        10) echo buster ;;
        11) echo bullseye ;;
        12) echo bookworm ;;
        13) echo trixie ;;
        *) fail "Unsupported Debian release: $1" ;;
    esac
}

# Keep version detection separate from planning so the paths can be tested.
read_release() {
    local ID='' VERSION_ID=''
    # shellcheck source=/dev/null
    . "$1"

    case "${ID:-}" in
        debian) printf 'debian %s\n' "${VERSION_ID%%.*}" ;;
        ubuntu) printf 'ubuntu %s\n' "${VERSION_ID:-}" ;;
        *) fail "Unsupported distribution: ${ID:-unknown}" ;;
    esac
}

next_release() {
    case "$1:$2" in
        debian:10) echo 11 ;;
        debian:11) echo 12 ;;
        debian:12) echo 13 ;;
        ubuntu:22.04) echo 24.04 ;;
        ubuntu:24.04) echo 26.04 ;;
        debian:13|ubuntu:26.04) echo none ;;
        *) fail "Unsupported release: $1 $2" ;;
    esac
}

sources_for() {
    local release=$1
    local name
    name=$(release_name "$release") || return 1

    # Archived suites no longer receive regular security updates.
    # Skip freshness checks only for the archive; retain signature checks.
    case "$release" in
        10)
            cat <<'SOURCES'
deb [check-valid-until=no] http://archive.debian.org/debian buster main contrib non-free
deb [check-valid-until=no] http://archive.debian.org/debian-security buster/updates main contrib non-free
SOURCES
            ;;
        11)
            cat <<'SOURCES'
deb [check-valid-until=no] http://archive.debian.org/debian bullseye main contrib non-free
deb [check-valid-until=no] http://archive.debian.org/debian-security bullseye-security main contrib non-free
SOURCES
            ;;
        12|13)
            cat <<SOURCES
deb http://deb.debian.org/debian $name main contrib non-free non-free-firmware
deb http://deb.debian.org/debian $name-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security $name-security main contrib non-free non-free-firmware
SOURCES
            ;;
    esac
}

check_packages() {
    local audit holds

    audit=$(dpkg --audit)
    if [[ -n "$audit" ]]; then
        printf '%s\n' "$audit"
        fail "Fix the dpkg package state before continuing."
    fi

    holds=$(apt-mark showhold)
    if [[ -n "$holds" ]]; then
        printf 'Held packages:\n%s\n' "$holds"
        fail "Review package holds before upgrading."
    fi

    apt-get check
}

check_space() {
    local path available minimum
    for path in / /var /boot; do
        available=$(df -Pk "$path" | awk 'NR == 2 {print $4}')
        minimum=2097152
        if [[ "$path" == /boot ]]; then
            minimum=204800
        fi

        [[ "$available" =~ ^[0-9]+$ ]] || fail "Cannot check space on $path."
        (( available >= minimum )) ||
            fail "$path has less than $((minimum / 1024)) MiB free."

        printf '%-5s %s MiB available\n' "$path" "$((available / 1024))"
    done
}

check_previous_stage() {
    local status from to previous_boot

    [[ -e "$state_file" ]] || return 0
    read -r status from to previous_boot < "$state_file" ||
        fail "Cannot read $state_file."

    if [[ "$status" != complete ]]; then
        fail "An earlier upgrade ($from -> $to) is unfinished. Review the log and recover manually. See README."
    fi

    [[ "$current" == "$to" ]] ||
        fail "Installed release does not match the previous stage ($to)."

    [[ "$boot_id" != "$previous_boot" ]] ||
        fail "Reboot before running the next stage."
}

save_stage() {
    printf '%s %s %s %s\n' "$1" "$current" "$target" "$boot_id" > "$state_file.tmp"
    mv -- "$state_file.tmp" "$state_file"
}

backup_apt() {
    cp -a /etc/apt "$run_dir/apt"
    dpkg --get-selections '*' > "$run_dir/package-selections.txt"
    apt-mark showmanual > "$run_dir/manual-packages.txt"
    echo "APT backup: $run_dir/apt"
}

disable_extra_sources() {
    local source
    mkdir -p "$run_dir/disabled-sources"

    # Move, rather than delete, both legacy and deb822 source files.
    for source in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -e "$source" || -L "$source" ]] || continue
        echo "Disabling $source"
        mv -- "$source" "$run_dir/disabled-sources/"
    done
}

use_release() {
    sources_for "$1" > "$run_dir/sources.list"
    # Replace the file rather than following an existing symlink.
    install -m 0644 "$run_dir/sources.list" /etc/apt/sources.list.upgrade
    mv -fT -- /etc/apt/sources.list.upgrade /etc/apt/sources.list
    cat /etc/apt/sources.list
}

apt_run() {
    apt-get \
        -o "Acquire::ForceIPv4=$force_ipv4" \
        -o Acquire::ForceIPv6=false \
        -o Acquire::Retries=5 \
        -o Acquire::http::Timeout=90 \
        -o Acquire::https::Timeout=90 \
        -o Acquire::Check-Valid-Until=true \
        -o Acquire::AllowInsecureRepositories=false \
        -o Acquire::AllowDowngradeToInsecureRepositories=false \
        -o APT::Get::AllowUnauthenticated=false \
        -o APT::Get::Assume-Yes=false \
        "$@"
}

update_index() {
    local output="$run_dir/apt-update.log"

    if ! (set -o pipefail; apt_run -o APT::Update::Error-Mode=any update 2>&1 | tee "$output"); then
        fail "APT index refresh failed. Check $output."
    fi

    # Older APT versions can return success after a partial download failure.
    if grep -Eq '^Err:|^[WE]: .*Failed to fetch|^[WE]: .*Some index files failed' "$output"; then
        fail "APT could not refresh all package indexes. Check $output."
    fi
}

upgrade_debian() {
    save_stage in-progress
    disable_extra_sources

    echo "Updating the installed Debian release..."
    use_release "$current"
    update_index
    apt_run upgrade
    apt_run dist-upgrade
    check_packages

    echo "Switching to Debian $target..."
    use_release "$target"
    update_index

    # apt-get upgrade without --with-new-pkgs is the minimal upgrade.
    apt_run upgrade
    echo "Full upgrade plan:"
    apt_run -s dist-upgrade
    apt_run dist-upgrade
}

check_ubuntu_config() {
    local config=$1
    command -v do-release-upgrade >/dev/null ||
        fail "Install ubuntu-release-upgrader-core first."
    [[ -r "$config" ]] || fail "Missing $config."
    [[ "$(awk -F= '/^[[:space:]]*Prompt[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2}' "$config")" == lts ]] ||
        fail "Set Prompt=lts in $config before continuing."
}

check_ubuntu_offer() {
    local expected=$1 offer pattern
    # Refuse any unexpected release instead of forcing the upgrader.
    if ! offer=$(do-release-upgrade -c 2>&1); then
        printf '%s\n' "$offer"
        fail "No eligible Ubuntu LTS upgrade is currently offered."
    fi
    printf '%s\n' "$offer"
    pattern="^New release '${expected//./[.]}([.][0-9]+)? LTS' available[.]"
    if ! grep -Eq "$pattern" <<< "$offer"; then
        fail "Expected Ubuntu $expected LTS. Refusing an unexpected or unrecognized upgrade."
    fi
}

upgrade_ubuntu() {
    # Keep provider mirrors and let Canonical's upgrader manage source migration.
    cp -a /etc/update-manager/release-upgrades "$run_dir/"
    if [[ -e /run/reboot-required ]]; then
        fail "Ubuntu needs a reboot before upgrading. Reboot and run the script again."
    fi

    echo "Updating Ubuntu packages, including phased updates..."
    update_index
    apt_run -o APT::Get::Always-Include-Phased-Updates=true dist-upgrade
    check_packages
    if [[ -e /run/reboot-required ]]; then
        echo "Package updates require a reboot. Reboot and rerun this script."
        exit 0
    fi

    check_ubuntu_config /etc/update-manager/release-upgrades
    check_ubuntu_offer "$target"
    save_stage in-progress

    echo "Starting Ubuntu's official release upgrader."
    echo "Decline its final reboot prompt so this script can verify and record completion."
    # A pseudo-terminal preserves the interactive text frontend while logging.
    script -q -e -f -c 'do-release-upgrade -m server -f DistUpgradeViewText' "$run_dir/ubuntu-upgrade.log"
}

main() {
    set -Eeuo pipefail
    umask 077
    export LC_ALL=C
    export DEBIAN_FRONTEND=readline

    local arg answer installed
    for arg in "$@"; do
        case "$arg" in
            --check) check_only=true ;;
            --dual-stack) force_ipv4=false ;;
            -h|--help) usage; return 0 ;;
            *) fail "Unknown option: $arg (see --help)." ;;
        esac
    done

    (( EUID == 0 )) || fail "Run as root."
    installed=$(read_release /etc/os-release)
    read -r distro current <<< "$installed"
    target=$(next_release "$distro" "$current")
    work_dir="/root/$distro-release-upgrade"
    state_file="$work_dir/stage"
    boot_id=$(cat /proc/sys/kernel/random/boot_id)
    check_previous_stage

    if [[ "$target" == none ]]; then
        echo "$distro $current is already at the latest release supported by this script."
        return 0
    fi

    printf '%s %s -> %s\n\n' "$distro" "$current" "$target"

    if [[ "$distro" == debian && "$target" == 13 ]]; then
        [[ "$(dpkg --print-architecture)" != i386 ]] ||
            fail "Debian 13 does not support a full i386 installation."
        [[ -L /bin && -L /sbin && -L /lib ]] ||
            fail "A merged /usr layout is required for Debian 13."
    fi
    if [[ "$distro" == ubuntu ]]; then
        check_ubuntu_config /etc/update-manager/release-upgrades
    fi

    check_packages
    check_space

    if systemd-detect-virt --container --quiet; then
        fail "Container upgrades are outside the scope of this script."
    fi

    if [[ -s /etc/apt/preferences ]] ||
        find /etc/apt/preferences.d -maxdepth 1 -type f -print -quit 2>/dev/null | grep -q .; then
        echo "Warning: APT pinning detected. Review preferences before proceeding."
    fi

    if [[ "$check_only" == true ]]; then
        echo "Local checks passed. Repository access and the target upgrade plan have not been tested."
        return 0
    fi

    [[ -t 0 ]] || fail "An interactive terminal is required."
    mkdir -p "$work_dir"
    exec 9>"$work_dir/lock"
    flock -n 9 || fail "Another upgrade is running."
    check_previous_stage

    echo
    echo "Have an off-server backup, a maintenance window and console access ready."
    echo "Third-party packages, hosting panels and custom kernels need separate compatibility checks."
    read -r -p "Type UPGRADE-$current-TO-$target to continue: " answer
    [[ "$answer" == "UPGRADE-$current-TO-$target" ]] || fail "Cancelled."

    run_dir=$(mktemp -d "$work_dir/$(date +%Y%m%d-%H%M%S)-$current-to-$target.XXXXXX")
    exec > >(tee -a "$run_dir/upgrade.log") 2>&1
    trap 'printf "\nUpgrade stopped at line %s. Log: %s/upgrade.log\n" "$LINENO" "$run_dir" >&2' ERR

    backup_apt
    case "$distro" in
        debian) upgrade_debian ;;
        ubuntu) upgrade_ubuntu ;;
    esac
    check_packages
    [[ "$(read_release /etc/os-release)" == "$distro $target" ]] ||
        fail "Unexpected release after the upgrade."

    save_stage complete
    printf '\n%s %s installed. Reboot manually and check your services.\n' "$distro" "$target"
    printf 'Log and backup: %s\n' "$run_dir"
    echo "Review external repositories before re-enabling them."
    if [[ "$(next_release "$distro" "$target")" != none ]]; then
        echo "Run the same script after reboot to upgrade to the next release."
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
