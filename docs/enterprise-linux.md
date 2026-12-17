# Enterprise Linux migration

This backend is intended for legacy CentOS 7 servers and the intermediate AlmaLinux or CentOS Stream releases reached during migration. It is interactive, x86_64-only and intentionally does not force unsupported release jumps.

## Choose a target

| Argument | Route from CentOS 7 |
| --- | --- |
| `almalinux8` | AlmaLinux 8 |
| `almalinux9` | AlmaLinux 8 → AlmaLinux 9 |
| `centos-stream9` | CentOS Stream 8 → CentOS Stream 9 |
| `rocky8` | AlmaLinux 8 → Rocky Linux 8 |
| `rocky9` | AlmaLinux 8 → AlmaLinux 9 → Rocky Linux 9 |

ELevate currently supports AlmaLinux and CentOS Stream as separate release tracks. The Rocky path deliberately avoids a direct major-version upgrade to Rocky. The Rocky project does not support in-place major-version upgrades, but documents same-major conversions from AlmaLinux using `migrate2rocky`. Combining ELevate and the Rocky conversion is a migration strategy, not an upstream-supported end-to-end guarantee.

CentOS Stream 8 has been EOL since May 2024. CentOS Stream 9 reaches EOL on 31 May 2027. Do not leave a production machine on an archived intermediate release longer than necessary.

## Before starting

Make a restorable full backup and snapshot if available. Confirm that the backup includes application data, databases, mail, configurations and bootloader data. Have physical, KVM or provider rescue-console access. Check CPU/boot compatibility, Secure Boot, storage controllers, kernel modules and hosting panel support against the [ELevate guide](https://wiki.almalinux.org/elevate/ELevate-quickstart-guide). For cross-vendor upgrades, ELevate may require Secure Boot to be manually disabled; review the implications before touching firmware settings.

The script will not edit SSH root-login policy, SELinux, firewall policy, PAM or kernel module configuration automatically. Resolve Leapp inhibitors individually rather than blindly executing generic workarounds.

## Example: CentOS 7 to AlmaLinux 9

Use the same final target throughout an unfinished stage:

```bash
sudo ./releasebridge.sh --target almalinux9 --check
sudo ./releasebridge.sh --target almalinux9 --prepare
sudo reboot
```

Preparation backs up repository configuration and installed RPMs, and uses the signed-package CentOS Vault repositories on CentOS 7 or Stream 8. Additional repo files are moved aside for these two archive releases. Review addon packages and provider mirrors first; custom systems and nonstandard repository locations are outside scope. AlmaLinux preparation preserves its existing repositories: manually review or disable incompatible third-party sources before starting.

### Install the ELevate repository bootstrap

After the preparation reboot, install the official ELevate release RPM matching the **current** EL major release (7 or 8), using the current [official installation instructions](https://wiki.almalinux.org/elevate/ELevate-quickstart-guide). The upstream URL pattern is:

```text
https://repo.almalinux.org/elevate/elevate-release-latest-el7.noarch.rpm
https://repo.almalinux.org/elevate/elevate-release-latest-el8.noarch.rpm
```

Verify the signing key and package provenance using the upstream instructions before installation. The wrapper intentionally does not download and trust a new root-level repository signing key automatically. If an earlier ELevate package from a previous major release remains installed, follow the upstream [cleanup guide](https://wiki.almalinux.org/elevate/ELevating-CentOS7-to-AlmaLinux-10.html) to remove obsolete Leapp packages and exclusions before installing the matching release package. Review the enabled ELevate repository if it was moved aside during archive preparation.

Run the pre-upgrade check:

```bash
sudo ./releasebridge.sh --target almalinux9 --preupgrade
sudo less /var/log/leapp/leapp-report.txt
sudo less /var/log/leapp/answerfile
```

The wrapper installs the appropriate Leapp package and data: `leapp-data-almalinux` or `leapp-data-centos`. Answer required questions and address supported inhibitors manually. The answerfile may not exist when no questions are needed. Re-run preupgrade until there are no inhibitors, and review warnings even when no inhibitor is present.

When ready:

```bash
sudo ./releasebridge.sh --target almalinux9 --upgrade
sudo reboot
```

The wrapper repeats preupgrade and refuses missing, invalid or inhibitor-bearing JSON reports. Leapp schedules an upgrade system for the **next boot**. Follow the upgrade environment on the recovery-capable console rather than assuming a lost SSH connection means failure.

Once the machine has rebooted into its target release, verify:

```bash
cat /etc/os-release
uname -r
systemctl --failed
journalctl -p err -b
rpm -qa | grep -E '\.el7([_.]|$)' || true
sudo less /var/log/leapp/leapp-report.txt
sudo less /var/log/leapp/leapp-upgrade.log
sudo ./releasebridge.sh --target almalinux9 --verify
```

The wrapper verifies the expected OS, reboot and package dependencies, removes its own previous-release vault configuration if unchanged, and asks you to confirm service health. Manually check the kernel, package leftovers, application data and all services. Do not blindly remove old RPMs based on their names.

You are now on AlmaLinux 8. Clean up obsolete migration packages and exclusions per the upstream guide, review the target repositories, then repeat `--prepare`, reboot, bootstrap for EL8, `--preupgrade`, `--upgrade`, reboot and `--verify` to reach AlmaLinux 9.

For CentOS Stream 9 the sequence is the same with `--target centos-stream9`. Stream 8 source repositories are replaced with vault entries at preparation. Target-repository availability inside Leapp is governed by the upstream data; stop if Leapp cannot resolve the archived target or detects inhibitors. Do not turn off signature checks or force incompatible data packages.

## Rocky Linux final conversion

Use `--target rocky8` or `--target rocky9` from the start. Perform the AlmaLinux migrations and verification steps above using that same target. When you reach the AlmaLinux release with the matching major version, the next stage will be a same-major Rocky conversion.

Prepare it and reboot:

```bash
sudo ./releasebridge.sh --target rocky9 --prepare
sudo reboot
```

Get the version-matched upstream script from the [Rocky documentation](https://docs.rockylinux.org/guides/migrate2rocky/). Use `migrate2rocky.sh` for EL8 and `migrate2rocky9.sh` for EL9. Inspect its source, preferably from a reviewed Git commit, and obtain its expected SHA-256 from the copy you verified. The checksum pins the reviewed bytes; it is not proof of authenticity by itself.

Example on AlmaLinux 9, with the reviewed script in the current directory:

```bash
sha256sum migrate2rocky9.sh
# Substitute the SHA-256 of the independently reviewed copy:
sudo ./releasebridge.sh --target rocky9 --upgrade \
  --rocky-script ./migrate2rocky9.sh --rocky-sha256 YOUR_REVIEWED_SHA256
sudo reboot
sudo ./releasebridge.sh --target rocky9 --verify
```

The wrapper copies the script into a private directory, verifies the expected digest and invokes it with the upstream `-r` argument. It does not silently download or execute arbitrary remote code. A final same-major conversion has no Leapp preupgrade step; review the Rocky converter's own requirements and logs before running it.

## State and recovery

State, logs and preparation backups live in `/root/el-release-upgrade/`. The `stage` file records the phase, source, intermediate target, final target and boot ID. The lock prevents concurrent runs. Preparation and scheduling are marked before changing the host. A failed stage is intentionally blocked, not automatically reset.

- `preparing`: current-release repository or package update was interrupted.
- `prepared`: reboot and run the ELevate preupgrade or Rocky conversion.
- `scheduling`: migration execution stopped unexpectedly.
- `scheduled`: boot into the migration environment if needed, then verify the actual target.
- `verified`: administrator confirmed the current stage; the next preparation is allowed.

Review the newest `migration.log`, `/var/log/leapp/`, applicable Rocky migration logs and active YUM/DNF repositories. Recover using the official documentation or restore the full snapshot. After manual recovery, only archive the state marker after confirming the installed OS, boot, package consistency and services, then start a new preparation. Do not remove the marker merely to bypass an error; restoring repo files does not roll back installed RPMs.

The wrapper does not implement rollback, unattended server upgrades, automatic inhibitor fixes, third-party panel migrations or Secure Boot policy changes. End-to-end testing against disposable VM copies is required before production use.
