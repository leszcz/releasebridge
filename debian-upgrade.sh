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
