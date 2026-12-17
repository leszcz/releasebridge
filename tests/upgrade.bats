#!/usr/bin/env bats

setup() {
    # Import functions only. No tests run main() as root or use real APT.
    source "$BATS_TEST_DIRNAME/../debian-upgrade.sh"
    state_file="$BATS_TEST_TMPDIR/stage"
    run_dir="$BATS_TEST_TMPDIR"
    current=10
    target=11
    boot_id=original-boot
}

@test "Debian upgrades only to the next release" {
    [ "$(next_release debian 10)" = 11 ]
    [ "$(next_release debian 11)" = 12 ]
    [ "$(next_release debian 12)" = 13 ]
    [ "$(next_release debian 13)" = none ]
}

@test "Ubuntu follows the LTS sequence" {
    [ "$(next_release ubuntu 22.04)" = 24.04 ]
    [ "$(next_release ubuntu 24.04)" = 26.04 ]
    [ "$(next_release ubuntu 26.04)" = none ]
}

@test "unsupported distributions and interim releases are rejected" {
    run next_release ubuntu 25.10
    [ "$status" -ne 0 ]
    run next_release debian 9
    [ "$status" -ne 0 ]
    run next_release linuxmint 22
    [ "$status" -ne 0 ]
}

@test "release detection preserves Ubuntu's full version" {
    printf 'ID=ubuntu\nVERSION_ID="22.04"\n' > "$run_dir/os-release"
    run read_release "$run_dir/os-release"
    [ "$status" -eq 0 ]
    [ "$output" = "ubuntu 22.04" ]
}

@test "release detection handles Debian version identifiers" {
    printf 'ID=debian\nVERSION_ID="12"\n' > "$run_dir/os-release"
    run read_release "$run_dir/os-release"
    [ "$status" -eq 0 ]
    [ "$output" = "debian 12" ]
}

@test "release detection rejects non-Debian and non-Ubuntu systems" {
    printf 'ID=fedora\nVERSION_ID=43\n' > "$run_dir/os-release"
    run read_release "$run_dir/os-release"
    [ "$status" -ne 0 ]
}

@test "Buster uses the archived security suite" {
    run sources_for 10
    [ "$status" -eq 0 ]
    [[ "$output" == *"archive.debian.org/debian-security buster/updates"* ]]
    [[ "$output" == *"check-valid-until=no"* ]]
    [[ "$output" != *"trusted=yes"* ]]
}

@test "Bullseye uses the archived security suite" {
    run sources_for 11
    [ "$status" -eq 0 ]
    [[ "$output" == *"archive.debian.org/debian-security bullseye-security"* ]]
    [[ "$output" != *"bullseye-updates"* ]]
}

@test "Bookworm and Trixie use regular mirrors and firmware component" {
    for version in 12 13; do
        run sources_for "$version"
        [ "$status" -eq 0 ]
        [[ "$output" == *"deb.debian.org/debian"* ]]
        [[ "$output" == *"non-free-firmware"* ]]
        [[ "$output" != *"check-valid-until=no"* ]]
    done
}

@test "unsupported repository version is rejected" {
    run sources_for 9
    [ "$status" -ne 0 ]
}

@test "a new stage is allowed with no state file" {
    run check_previous_stage
    [ "$status" -eq 0 ]
}

@test "an interrupted migration is blocked even after reboot" {
    save_stage in-progress
    current=11
    boot_id=another-boot
    run check_previous_stage
    [ "$status" -ne 0 ]
    [[ "$output" == *"unfinished"* ]]
}

@test "a completed stage must be followed by reboot" {
    save_stage complete
    current=11
    run check_previous_stage
    [ "$status" -ne 0 ]
    [[ "$output" == *"Reboot"* ]]
    boot_id=another-boot
    run check_previous_stage
    [ "$status" -eq 0 ]
}

@test "a completed stage must agree with the installed release" {
    save_stage complete
    boot_id=another-boot
    run check_previous_stage
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not match"* ]]
}

@test "APT index refresh succeeds without download errors" {
    apt_run() { echo "Hit:1 Packages"; }
    run update_index
    [ "$status" -eq 0 ]
}

@test "APT index refresh fails even if APT exits zero with a fetch warning" {
    apt_run() { echo "W: Failed to fetch http://example.invalid"; }
    run update_index
    [ "$status" -ne 0 ]
}

@test "APT index refresh propagates an APT failure" {
    apt_run() { return 100; }
    run update_index
    [ "$status" -ne 0 ]
}

@test "Ubuntu requires LTS upgrade configuration" {
    do-release-upgrade() { :; }
    printf '[DEFAULT]\nPrompt=lts\n' > "$run_dir/release-upgrades"
    run check_ubuntu_config "$run_dir/release-upgrades"
    [ "$status" -eq 0 ]
    printf '[DEFAULT]\nPrompt=normal\n' > "$run_dir/release-upgrades"
    run check_ubuntu_config "$run_dir/release-upgrades"
    [ "$status" -ne 0 ]
}

@test "Ubuntu accepts the expected next LTS point release" {
    do-release-upgrade() { echo "New release '24.04.4 LTS' available."; }
    run check_ubuntu_offer 24.04
    [ "$status" -eq 0 ]
    do-release-upgrade() { echo "New release '26.04.1 LTS' available."; }
    run check_ubuntu_offer 26.04
    [ "$status" -eq 0 ]
}

@test "Ubuntu refuses an unexpected upgrade offer" {
    do-release-upgrade() { echo "New release '26.10' available."; }
    run check_ubuntu_offer 26.04
    [ "$status" -ne 0 ]
}

@test "Ubuntu stops when no eligible upgrade is offered" {
    do-release-upgrade() { echo "No new release found."; return 1; }
    run check_ubuntu_offer 26.04
    [ "$status" -ne 0 ]
}

@test "CLI help works without root privileges" {
    run bash "$BATS_TEST_DIRNAME/../debian-upgrade.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"22.04 -> 24.04 -> 26.04"* ]]
}

@test "CLI rejects unknown flags" {
    run bash "$BATS_TEST_DIRNAME/../debian-upgrade.sh" --invalid
    [ "$status" -ne 0 ]
}
