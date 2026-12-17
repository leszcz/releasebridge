#!/usr/bin/env bats

setup() {
    source "$BATS_TEST_DIRNAME/../el-upgrade.sh"
    state_file="$BATS_TEST_TMPDIR/stage"
    current=centos7
    next=almalinux8
    destination=almalinux9
    boot_id=original-boot
}

@test "CentOS 7 to AlmaLinux 8 and 9 follows major versions" {
    [ "$(next_el_release centos7 almalinux8)" = almalinux8 ]
    [ "$(next_el_release centos7 almalinux9)" = almalinux8 ]
    [ "$(next_el_release almalinux8 almalinux9)" = almalinux9 ]
    [ "$(next_el_release almalinux9 almalinux9)" = none ]
}

@test "CentOS Stream 9 uses Stream 8 as intermediate" {
    [ "$(next_el_release centos7 centos-stream9)" = centos-stream8 ]
    [ "$(next_el_release centos-stream8 centos-stream9)" = centos-stream9 ]
    [ "$(next_el_release centos-stream9 centos-stream9)" = none ]
}

@test "Rocky 8 and 9 are reached by same-major AlmaLinux conversion" {
    [ "$(next_el_release centos7 rocky8)" = almalinux8 ]
    [ "$(next_el_release almalinux8 rocky8)" = rocky8 ]
    [ "$(next_el_release centos7 rocky9)" = almalinux8 ]
    [ "$(next_el_release almalinux8 rocky9)" = almalinux9 ]
    [ "$(next_el_release almalinux9 rocky9)" = rocky9 ]
}

@test "direct Rocky major upgrades and cross-family Stream upgrades are refused" {
    run next_el_release rocky8 rocky9
    [ "$status" -ne 0 ]
    run next_el_release almalinux8 centos-stream9
    [ "$status" -ne 0 ]
}

@test "EL identification distinguishes CentOS Linux and Stream" {
    printf 'ID=centos\nVERSION_ID=7\nNAME="CentOS Linux"\n' > "$BATS_TEST_TMPDIR/os"
    [ "$(read_el_release "$BATS_TEST_TMPDIR/os")" = centos7 ]
    printf 'ID=centos\nVERSION_ID=8\nNAME="CentOS Stream"\n' > "$BATS_TEST_TMPDIR/os"
    [ "$(read_el_release "$BATS_TEST_TMPDIR/os")" = centos-stream8 ]
    printf 'ID=centos\nVERSION_ID=8\nNAME="CentOS Linux"\n' > "$BATS_TEST_TMPDIR/os"
    run read_el_release "$BATS_TEST_TMPDIR/os"
    [ "$status" -ne 0 ]
}

@test "EL identification handles AlmaLinux and Rocky point releases" {
    printf 'ID=almalinux\nVERSION_ID=8.10\n' > "$BATS_TEST_TMPDIR/os"
    [ "$(read_el_release "$BATS_TEST_TMPDIR/os")" = almalinux8 ]
    printf 'ID=rocky\nVERSION_ID=9.9\n' > "$BATS_TEST_TMPDIR/os"
    [ "$(read_el_release "$BATS_TEST_TMPDIR/os")" = rocky9 ]
}

@test "ELevate data matches target distribution" {
    [ "$(leapp_data almalinux8)" = leapp-data-almalinux ]
    [ "$(leapp_data centos-stream9)" = leapp-data-centos ]
    run leapp_data rocky9
    [ "$status" -ne 0 ]
}

@test "CentOS 7 vault sources require RPM signatures" {
    run vault_repos centos7
    [ "$status" -eq 0 ]
    [[ "$output" == *"vault.centos.org/7.9.2009/"* ]]
    [[ "$output" == *"RPM-GPG-KEY-CentOS-7"* ]]
    [[ "$output" != *"gpgcheck=0"* ]]
}

@test "CentOS Stream 8 vault sources retain expected repository IDs" {
    run vault_repos centos-stream8
    [ "$status" -eq 0 ]
    [[ "$output" == *"[baseos]"* ]]
    [[ "$output" == *"[appstream]"* ]]
    [[ "$output" == *"[extras-common]"* ]]
    [[ "$output" == *"vault.centos.org/8-stream/"* ]]
    [[ "$output" != *"gpgcheck=0"* ]]
}

@test "preparation requires reboot before Leapp" {
    save_stage prepared
    load_stage
    run require_prepared
    [ "$status" -ne 0 ]
    boot_id=next-boot
    run require_prepared
    [ "$status" -eq 0 ]
}

@test "changing final target mid-stage is refused" {
    save_stage prepared
    load_stage
    boot_id=next-boot
    destination=rocky9
    run require_prepared
    [ "$status" -ne 0 ]
}

@test "verification requires expected distribution and reboot" {
    save_stage scheduled
    load_stage
    current=almalinux8
    run require_verification
    [ "$status" -ne 0 ]
    boot_id=next-boot
    current=centos7
    run require_verification
    [ "$status" -ne 0 ]
    current=almalinux8
    run require_verification
    [ "$status" -eq 0 ]
}

@test "partial migration cannot be verified" {
    save_stage scheduling
    load_stage
    current=almalinux8
    boot_id=next-boot
    run require_verification
    [ "$status" -ne 0 ]
}

@test "Leapp inhibitors prevent migration" {
    printf '{"entries":[{"flags":["inhibitor"]}]}' > "$BATS_TEST_TMPDIR/report.json"
    run check_leapp_report "$BATS_TEST_TMPDIR/report.json"
    [ "$status" -ne 0 ]
}

@test "missing or invalid Leapp reports fail closed" {
    run check_leapp_report "$BATS_TEST_TMPDIR/nonexistent.json"
    [ "$status" -ne 0 ]
    printf '{"invalid":true}' > "$BATS_TEST_TMPDIR/report.json"
    run check_leapp_report "$BATS_TEST_TMPDIR/report.json"
    [ "$status" -ne 0 ]
}

@test "Leapp report without inhibitors passes" {
    printf '{"entries":[{"flags":[]}]}' > "$BATS_TEST_TMPDIR/report.json"
    run check_leapp_report "$BATS_TEST_TMPDIR/report.json"
    [ "$status" -eq 0 ]
}

@test "unified CLI help includes all distributions" {
    run bash "$BATS_TEST_DIRNAME/../releasebridge.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"centos-stream9"* ]]
    [[ "$output" == *"26.04"* ]]
}
