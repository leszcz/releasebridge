#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

work_dir=/root/el-release-upgrade
state_file="$work_dir/stage"

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'HELP'
Usage: el-upgrade.sh --target TARGET [ACTION]

Targets: almalinux8, almalinux9, rocky8, rocky9, centos-stream9

Actions:
  --check       Show the next supported step (default).
  --prepare     Back up repositories, update packages, then reboot manually.
  --preupgrade  Install target Leapp data and run the ELevate preupgrade.
  --upgrade     Repeat the preupgrade and schedule the migration.
  --verify      Verify the migrated release after reboot.

For the final AlmaLinux -> Rocky Linux conversion, use --upgrade with
--rocky-script PATH --rocky-sha256 HASH (reviewed, version-matched upstream script).
See README for repository bootstrap, inhibitors and recovery.
HELP
}

read_el_release() {
    local ID='' VERSION_ID='' NAME='' VARIANT_ID=''
    # shellcheck source=/dev/null
    . "${1:-/etc/os-release}"
    case "$ID:${VERSION_ID%%.*}" in
        centos:7) echo centos7 ;;
        centos:8|centos:9)
            [[ "$NAME" == *Stream* || "$VARIANT_ID" == stream ]] ||
                fail "Only CentOS Stream 8/9 is supported, not CentOS Linux 8."
            echo "centos-stream${VERSION_ID%%.*}"
            ;;
        almalinux:8|almalinux:9|rocky:8|rocky:9)
            echo "$ID${VERSION_ID%%.*}"
            ;;
        *) fail "Unsupported EL release: $ID $VERSION_ID." ;;
    esac
}

next_el_release() {
    case "$1:$2" in
        centos7:almalinux8|centos7:almalinux9|centos7:rocky8|centos7:rocky9)
            echo almalinux8 ;;
        centos7:centos-stream9) echo centos-stream8 ;;
        almalinux8:almalinux9|almalinux8:rocky9) echo almalinux9 ;;
        almalinux8:rocky8) echo rocky8 ;;
        almalinux9:rocky9) echo rocky9 ;;
        centos-stream8:centos-stream9) echo centos-stream9 ;;
        almalinux8:almalinux8|almalinux9:almalinux9|rocky8:rocky8|rocky9:rocky9|centos-stream9:centos-stream9)
            echo none ;;
        *) fail "Unsupported migration: $1 -> $2." ;;
    esac
}

leapp_data() {
    case "$1" in
        almalinux8|almalinux9) echo leapp-data-almalinux ;;
        centos-stream8|centos-stream9) echo leapp-data-centos ;;
        *) fail "Not an ELevate target: $1." ;;
    esac
}

vault_repos() {
    case "$1" in
        centos7)
            cat <<'REPOS'
[base]
name=CentOS 7 Vault - Base
baseurl=https://vault.centos.org/7.9.2009/os/$basearch/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-7
skip_if_unavailable=0

[updates]
name=CentOS 7 Vault - Updates
baseurl=https://vault.centos.org/7.9.2009/updates/$basearch/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-7
skip_if_unavailable=0

[extras]
name=CentOS 7 Vault - Extras
baseurl=https://vault.centos.org/7.9.2009/extras/$basearch/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-7
skip_if_unavailable=0
REPOS
            ;;
        centos-stream8)
            cat <<'REPOS'
[baseos]
name=CentOS Stream 8 Vault - BaseOS
baseurl=https://vault.centos.org/8-stream/BaseOS/$basearch/os/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial
skip_if_unavailable=0

[appstream]
name=CentOS Stream 8 Vault - AppStream
baseurl=https://vault.centos.org/8-stream/AppStream/$basearch/os/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial
skip_if_unavailable=0

[extras]
name=CentOS Stream 8 Vault - Extras
baseurl=https://vault.centos.org/8-stream/extras/$basearch/os/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial
skip_if_unavailable=0

[extras-common]
name=CentOS Stream 8 Vault - Extras common
baseurl=https://vault.centos.org/8-stream/extras/$basearch/extras-common/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-SIG-Extras
skip_if_unavailable=0

[powertools]
name=CentOS Stream 8 Vault - PowerTools
baseurl=https://vault.centos.org/8-stream/PowerTools/$basearch/os/
enabled=0
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial
skip_if_unavailable=0
REPOS
            ;;
        *) fail "No vault configuration for $1." ;;
    esac
}

save_stage() {
    printf '%s %s %s %s %s\n' "$1" "$current" "$next" "$destination" "$boot_id" > "$state_file.tmp"
    mv -- "$state_file.tmp" "$state_file"
}

load_stage() {
    phase=none
    previous_source= previous_next= previous_destination= previous_boot=
    [[ -e "$state_file" ]] || return 0
    read -r phase previous_source previous_next previous_destination previous_boot < "$state_file" ||
        fail "Cannot read migration state."
    case "$phase" in
        preparing|prepared|scheduling|scheduled|verified) ;;
        *) fail "Unrecognized migration state." ;;
    esac
    [[ -n "$previous_source" && -n "$previous_next" && -n "$previous_destination" && -n "$previous_boot" ]] ||
        fail "Incomplete migration state."
}

require_prepared() {
    [[ "$phase" == prepared && "$previous_source" == "$current" &&
        "$previous_next" == "$next" && "$previous_destination" == "$destination" ]] ||
        fail "Prepare this exact migration stage first."
    [[ "$previous_boot" != "$boot_id" ]] || fail "Reboot after preparation first."
}

require_verification() {
    [[ "$phase" == scheduled ]] || fail "No scheduled migration to verify."
    [[ "$previous_boot" != "$boot_id" ]] || fail "Reboot into the migration environment first."
    [[ "$current" == "$previous_next" ]] || fail "Expected $previous_next, found $current. Review Leapp/migration logs."
}

confirm() {
    local answer
    [[ -t 0 ]] || fail "Interactive terminal required."
    read -r -p "Type $1 to continue: " answer
    [[ "$answer" == "$1" ]] || fail "Cancelled."
}

rpm_manager() {
    if [[ "$current" == centos7 ]]; then
        yum --setopt=gpgcheck=1 --setopt=sslverify=1 --setopt='*.skip_if_unavailable=0' "$@"
    else
        dnf --setopt=gpgcheck=1 --setopt=sslverify=1 --setopt='*.skip_if_unavailable=0' "$@"
    fi
}

check_host() {
    local path minimum free
    [[ "$(uname -m)" == x86_64 ]] || fail "EL migration is restricted to x86_64."
    if systemd-detect-virt --container --quiet; then fail "Containers are not supported."; fi
    for path in / /var /boot; do
        minimum=5242880
        [[ "$path" != /boot ]] || minimum=307200
        free=$(df -Pk "$path" | awk 'NR==2 {print $4}')
        [[ "$free" =~ ^[0-9]+$ ]] && (( free >= minimum )) ||
            fail "Insufficient space on $path (minimum $((minimum / 1024)) MiB)."
    done
    rpm -qa >/dev/null
}

backup_and_prepare() {
    local repo
    [[ "$phase" == none || "$phase" == verified ]] ||
        fail "Previous stage is $phase; do not overwrite it. See recovery instructions."
    echo "Confirm you have an off-server backup, console access and a maintenance window."
    confirm "PREPARE-$current-TO-$next"
    mkdir -p "$run_dir/disabled-repos"
    cp -a /etc/yum.repos.d "$run_dir/"
    [[ ! -e /etc/yum.conf ]] || cp -a /etc/yum.conf "$run_dir/"
    [[ ! -d /etc/dnf ]] || cp -a /etc/dnf "$run_dir/"
    rpm -qa | sort > "$run_dir/packages.txt"
    save_stage preparing

    case "$current" in
        centos7|centos-stream8)
            # Preserve the old repositories outside the active repo directory.
            for repo in /etc/yum.repos.d/*.repo; do
                [[ -e "$repo" || -L "$repo" ]] || continue
                mv -- "$repo" "$run_dir/disabled-repos/"
            done
            vault_repos "$current" > "$run_dir/vault.repo"
            install -m 0644 "$run_dir/vault.repo" /etc/yum.repos.d/release-upgrade-vault.repo
            ;;
        *) echo "Keeping current AlmaLinux sources. Review third-party repositories first." ;;
    esac
    rpm_manager clean all
    rpm_manager makecache
    rpm_manager update
    rpm_manager check
    save_stage prepared
    echo "Current release updated. Reboot, then continue with the same target."
}

check_leapp_report() {
    local report=$1 interpreter
    [[ -s "$report" ]] || fail "Missing Leapp JSON report: $report."
    if command -v python3 >/dev/null; then interpreter=python3; else interpreter=python; fi
    "$interpreter" - "$report" <<'PY'
import json
import sys
with open(sys.argv[1]) as f:
    data = json.load(f)
entries = data.get("entries")
if not isinstance(entries, list):
    sys.exit("Unrecognized Leapp report format")
for entry in entries:
    if "inhibitor" in entry.get("flags", []):
        sys.exit("Leapp inhibitor detected. Review /var/log/leapp/leapp-report.txt")
PY
}

run_preupgrade() {
    local report=/var/log/leapp/leapp-report.json data
    require_prepared
    data=$(leapp_data "$next")
    rpm -q elevate-release >/dev/null ||
        fail "Install the verified ELevate release RPM for the current EL major version first (see README)."
    rpm_manager install leapp-upgrade "$data"
    # Preserve the previous report; never accept stale results.
    if [[ -e "$report" ]]; then mv -- "$report" "$run_dir/previous-leapp-report.json"; fi
    leapp preupgrade
    check_leapp_report "$report"
    cp -a "$report" "$run_dir/"
    echo "No inhibitors reported. Review all warnings and the answerfile before scheduling."
}

run_rocky_conversion() {
    local script_path=$1 expected=$2 actual
    [[ -f "$script_path" && "$expected" =~ ^[a-fA-F0-9]{64}$ ]] ||
        fail "Supply the reviewed upstream Rocky script and its SHA-256."
    install -m 0700 "$script_path" "$run_dir/migrate2rocky.sh"
    actual=$(sha256sum "$run_dir/migrate2rocky.sh")
    [[ "${actual%% *}" == "${expected,,}" ]] || fail "Rocky script checksum mismatch."
    confirm "CONVERT-$current-TO-$next"
    save_stage scheduling
    bash "$run_dir/migrate2rocky.sh" -r
    [[ "$(read_el_release)" == "$next" ]] || fail "Rocky conversion did not install the expected release."
    save_stage scheduled
}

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
    current=$(read_el_release)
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
