
main() {
    set -Eeuo pipefail
    umask 077
    export LC_ALL=C

    local action=check rocky_script='' rocky_hash='' vault_file
    destination=
    while (( $# )); do
        case "$1" in
            --target) (( $# >= 2 )) || fail "Missing target."; destination=$2; shift ;;
            --check|--prepare|--preupgrade|--upgrade|--verify) action=${1#--} ;;
            --rocky-script) (( $# >= 2 )) || fail "Missing script."; rocky_script=$2; shift ;;
            --rocky-sha256) (( $# >= 2 )) || fail "Missing checksum."; rocky_hash=$2; shift ;;
            --help|-h) usage; return 0 ;;
            *) fail "Unknown option: $1." ;;
        esac
        shift
    done

    case "$destination" in
        almalinux8|almalinux9|rocky8|rocky9|centos-stream9) ;;
        *) fail "Choose a supported --target (see --help)." ;;
    esac
    (( EUID == 0 )) || fail "Run as root."
    current=$(read_el_release /etc/os-release)
    boot_id=$(cat /proc/sys/kernel/random/boot_id)
    mkdir -p "$work_dir"
    exec 9>"$work_dir/lock"
    flock -n 9 || fail "Another migration is running."
    load_stage

    # Verification is based on the saved stage, not on the next planned release.
    if [[ "$action" == verify ]]; then
        [[ "$previous_destination" == "$destination" ]] || fail "Use the original target."
        require_verification
        vault_file=/etc/yum.repos.d/release-upgrade-vault.repo
        # The custom source-release vault must not remain enabled on the target.
        if [[ -e "$vault_file" ]]; then
            if ! vault_repos "$previous_source" | cmp -s - "$vault_file"; then
                fail "Review and disable the leftover vault repository manually."
            fi
            mv -- "$vault_file" "$(mktemp "$work_dir/retired-vault.XXXXXX")"
        fi
        rpm_manager check
        echo "Expected release found: $current."
        echo "Review kernel, /var/log/leapp, old EL packages, SSH and application services."
        confirm "VERIFIED-$current"
        next=$current
        save_stage verified
        echo "Stage verified. Run --check to see the next step."
        return 0
    fi

    if [[ "$phase" == preparing || "$phase" == scheduling || "$phase" == scheduled ]]; then
        fail "Stage is $phase. Verify after reboot or recover manually; refusing further changes."
    fi
    if [[ "$phase" == verified && "$current" != "$previous_next" ]]; then
        fail "Installed release does not match the last verified stage."
    fi

    next=$(next_el_release "$current" "$destination")
    printf 'Installed: %s | Next: %s | Final: %s | State: %s\n' "$current" "$next" "$destination" "$phase"
    [[ "$next" != none ]] || { echo "Target reached."; return 0; }
    check_host
    [[ "$action" != check ]] || return 0

    run_dir=$(mktemp -d "$work_dir/$(date +%Y%m%d-%H%M%S)-$current-to-$next.XXXXXX")
    exec > >(tee -a "$run_dir/migration.log") 2>&1
    echo "Log: $run_dir/migration.log"
    case "$action" in
        prepare) backup_and_prepare ;;
        preupgrade)
            [[ "$next" != rocky* ]] || fail "Rocky conversion uses --upgrade directly after preparation and reboot."
            run_preupgrade
            ;;
        upgrade)
            require_prepared
            if [[ "$next" == rocky* ]]; then
                run_rocky_conversion "$rocky_script" "$rocky_hash"
            else
                run_preupgrade
                confirm "UPGRADE-$current-TO-$next"
                save_stage scheduling
                leapp upgrade
                save_stage scheduled
            fi
            echo "Migration staged. Reboot via a recovery-capable console, then run --verify."
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi

