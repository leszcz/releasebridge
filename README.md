# Linux release upgrader (ReleaseBridge)

A Bash tool for controlled Debian, Ubuntu and Enterprise Linux release migrations, one stage at a time.

## Why this exists

The idea came from my experience administering dedicated servers from Online.net (Dedibox). Some of the server offers I used came with older Debian or Ubuntu installation images. Reinstalling the operating system wasn't always practical, especially once the server was already running services.

I wanted a repeatable way to bring these machines up to a supported release without manually editing repositories and remembering the same upgrade steps every time. The result is a small, interactive tool that handles the repetitive work and leaves the important decisions to the administrator.

This is an independent project, not an official Online.net or Scaleway tool.

## Supported upgrade paths

| Distribution | Installed release | Next release |
| --- | --- | --- |
| Debian | 10 (buster) | 11 (bullseye) |
| Debian | 11 (bullseye) | 12 (bookworm) |
| Debian | 12 (bookworm) | 13 (trixie) |
| Ubuntu | 22.04 LTS (jammy) | 24.04 LTS (noble) |
| Ubuntu | 24.04 LTS (noble) | 26.04 LTS (resolute) |

Each run handles one release. Reboot and verify the system between stages.

Debian 10 and 11 use archived Debian repositories. Debian 12 and 13 use the regular Debian mirrors and security repository. Ubuntu migrations use Canonical's own release upgrader rather than manually rewriting distribution names in APT sources.

The target releases are fixed at Debian 13 and Ubuntu 26.04 LTS. Repository availability and the Ubuntu 24.04-to-26.04.1 upgrade path were checked in December 2026.

### Enterprise Linux paths

| Initial release | Target | Route |
| --- | --- | --- |
| CentOS Linux 7 | AlmaLinux 8 | CentOS 7 → AlmaLinux 8 |
| CentOS Linux 7 | AlmaLinux 9 | CentOS 7 → AlmaLinux 8 → AlmaLinux 9 |
| CentOS Linux 7 | CentOS Stream 9 | CentOS 7 → CentOS Stream 8 → CentOS Stream 9 |
| CentOS Linux 7 | Rocky Linux 8 | CentOS 7 → AlmaLinux 8 → Rocky Linux 8 |
| CentOS Linux 7 | Rocky Linux 9 | CentOS 7 → AlmaLinux 8 → AlmaLinux 9 → Rocky Linux 9 |

The AlmaLinux and Stream routes use ELevate/Leapp. Rocky uses the upstream `migrate2rocky` conversion at the same major version, after reaching AlmaLinux 8 or 9. This combined route is not an officially supported Rocky major-version upgrade. Rocky's own recommended major-version upgrade method is a fresh installation. CentOS Stream 8 is archived and must only be a temporary migration stage; CentOS Stream 9 reaches end of life on 31 May 2027. For long-term hosting, prefer AlmaLinux or Rocky Linux 9.

The EL routes are based on the upstream ELevate matrix checked in December 2026. Package or archive availability can change, and no complete EL migration has been tested by this project yet. See [Enterprise Linux migration guide](docs/enterprise-linux.md) for all commands, requirements and verification steps.

## Requirements

- A standard Debian or Ubuntu installation on a physical server or full VM.
- Bash, APT, dpkg, coreutils and util-linux.
- Root privileges and an interactive terminal for the upgrade.
- Working DNS and access to the relevant repositories.
- A recent, restorable backup outside the server and access to a recovery console.
- A maintenance window that includes the reboot and application checks.

On Ubuntu, the official upgrader must be installed:

```bash
sudo apt update
sudo apt install ubuntu-release-upgrader-core
```

Check that `/etc/update-manager/release-upgrades` contains `Prompt=lts`. If it is set to something else, edit the file before running the script. Do not select development or interim releases.

> [!WARNING]
> A release upgrade can interrupt services or leave the machine unbootable. Take a snapshot if possible and make sure databases and application data can be restored independently. The APT backup is not a full system backup.

Read the target release notes first. Hosting panels, virtualization platforms, third-party packages, custom kernels and databases may need their own migration procedure. This tool is not intended for containers, Proxmox VE or unsupported distribution derivatives. Enterprise Linux migrations also require x86_64, RPM/YUM or DNF, and bootloader/CPU compatibility checks.

## Usage

The unified launcher selects the correct backend based on `/etc/os-release`:

```bash
chmod +x releasebridge.sh debian-upgrade.sh el-upgrade.sh
./releasebridge.sh --help
```

For CentOS, AlmaLinux and Rocky, choose an explicit migration target and follow the [Enterprise Linux guide](docs/enterprise-linux.md):

```bash
sudo ./releasebridge.sh --target almalinux9 --check
```

The following usage instructions apply to Debian and Ubuntu; the original script filename is retained for compatibility.

```bash
chmod +x debian-upgrade.sh
sudo ./debian-upgrade.sh --check
```

The check verifies the local package state, available disk space and upgrade path. It does not replace repositories, install packages, test connectivity or simulate the target release upgrade.

Start an upgrade:

```bash
sudo ./debian-upgrade.sh
```

Enter the confirmation shown by the script. On Debian 10, for example:

```text
UPGRADE-10-TO-11
```

On Ubuntu 22.04:

```text
UPGRADE-22.04-TO-24.04
```

Review APT's proposed changes, package removals and configuration file prompts before accepting them. If Ubuntu's initial package updates require a reboot, reboot and rerun the script before starting the release upgrade. At the end of Ubuntu's official upgrader, decline its reboot prompt so the wrapper can verify the installed release and record the completed stage.

When a release stage has finished successfully, reboot manually:

```bash
sudo reboot
```

After reconnecting:

```bash
cat /etc/os-release
uname -r
systemctl --failed
journalctl -p err -b
sudo dpkg --audit
sudo apt-get check
```

Test the actual workloads (SSH, web applications, databases, mail and backups). Only run the script again once the current release is healthy.

For remote upgrades, use an existing `tmux` or `screen` session and have access to the provider's recovery console. Ubuntu's release upgrader may also offer a temporary SSH service during the migration; review the port and firewall requirements it displays.

### Options

| Option | Description |
| --- | --- |
| `--check` | Check local prerequisites without switching repositories or installing packages. |
| `--dual-stack` | Allow IPv4 and IPv6 for APT commands issued directly by this script. |
| `--help` | Display usage information. |

## How it works

The common checks detect the OS version, verify package consistency, check held packages and free disk space, require administrator confirmation, and lock the migration against concurrent runs. Each confirmed execution backs up the APT configuration and records the package selections.

### Debian

1. Save a marker showing that the release upgrade is in progress.
2. Disable additional `.list` and `.sources` files.
3. Refresh the installed release's repositories and update the packages.
4. Switch to repositories for the next release and run a minimal upgrade.
5. Show a full-upgrade simulation, then run the interactive dependency upgrade.

### Ubuntu

1. Preserve the existing APT sources, including provider mirrors, for the current-release package updates.
2. Update packages, including phased updates, and stop for a reboot if required.
3. Check that the release-upgrade policy is LTS-only and that `do-release-upgrade -c` offers the expected release.
4. Record the start of the migration and invoke `do-release-upgrade` in server mode, using its interactive text frontend.

Ubuntu's own upgrader handles sources, third-party repositories and release-specific transitions. The wrapper does not force the availability of an upgrade or pass development-release flags. If Canonical temporarily blocks an upgrade, or if its offer output changes, the wrapper stops.

Both APT paths verify package consistency and the installed version, then mark the stage complete. A subsequent run is permitted only after reboot. The script does not invoke `autoremove` or reboot by itself; Ubuntu's upgrader may still propose removals or a reboot.

## Logs and backups

The working directory is distribution-specific:

- Debian: `/root/debian-release-upgrade/`
- Ubuntu: `/root/ubuntu-release-upgrade/`

Each confirmed attempt has its own subdirectory. Typical Debian example:

```text
/root/debian-release-upgrade/
├── stage
├── lock
└── 20261217-090000-10-to-11.ABC123/
    ├── apt/
    ├── disabled-sources/
    ├── package-selections.txt
    ├── manual-packages.txt
    ├── sources.list
    ├── apt-update.log
    └── upgrade.log
```

Ubuntu attempts additionally preserve the `release-upgrades` configuration and capture the official upgrader's interactive output in `ubuntu-upgrade.log`, if the release upgrade started. Canonical's own logs are in `/var/log/dist-upgrade/`.

These files are private to root. Check logs for credentials, internal mirror addresses and other sensitive information before sharing them publicly.

## Troubleshooting

### APT timeouts

Older servers may have broken IPv6 routing or trouble reaching archived repositories. The script forces IPv4 by default, sets HTTP/HTTPS timeouts to 90 seconds and configures five retries on its own APT commands. It stops when index downloads fail, including partial failures reported by older APT versions.

Useful checks:

```bash
getent ahostsv4 archive.debian.org
getent ahostsv4 deb.debian.org
getent ahostsv4 archive.ubuntu.com
curl -4 -I --connect-timeout 10 --max-time 30 http://archive.debian.org/debian/
curl -4 -I --connect-timeout 10 --max-time 30 http://archive.ubuntu.com/ubuntu/
```

Use `--dual-stack` if IPv6 works but IPv4 is unavailable. Ubuntu may use a different regional or provider mirror; test the actual configured endpoint too. The script does not install persistent APT network settings, and these options are not guaranteed to apply to networking performed internally by Ubuntu's official upgrader.

### Expired repository metadata

The Debian archive entries use `check-valid-until=no` since their metadata is not regularly refreshed. This exception is limited to the archive entries. Repository signatures are still required. Do not add `trusted=yes` or `--allow-unauthenticated` to work around signature errors.

### Ubuntu does not offer the next LTS

Check `Prompt=lts`, package updates, pending reboot requirements and the output of:

```bash
sudo do-release-upgrade -c
```

If no upgrade is offered, investigate the current release notes or Canonical's upgrade availability before retrying. Do not use `-d` to force a development upgrade.

### Interrupted migration

The stage marker prevents accidentally starting the next release when a previous migration has been interrupted. The reported OS version alone is not proof of a completed package transaction.

For Debian, use the following commands; substitute `/root/ubuntu-release-upgrade/` on Ubuntu:

```bash
sudo cat /root/debian-release-upgrade/stage
sudo cat /etc/apt/sources.list
cat /etc/os-release
sudo dpkg --audit
sudo apt-get check
```

Also review files in `/etc/apt/sources.list.d/`, including deb822 `.sources` files, and the latest upgrade log. Ubuntu may have no active main sources list.

Common package recovery commands include `dpkg --configure -a` and `apt-get -f install`. Only use them after verifying that the active repositories point to the intended release and reviewing the proposed package changes. Depending on the failure, finishing the same migration manually or restoring a full backup may be safer.

Once recovery is complete, the intended release is fully installed, the machine has rebooted and services have been checked, archive the state marker before running another stage:

```bash
sudo mv /root/debian-release-upgrade/stage \
  "/root/debian-release-upgrade/stage.recovered.$(date +%Y%m%d-%H%M%S)"
```

Use the equivalent Ubuntu path if applicable. Do not remove the marker merely to bypass an error. Restoring the previous sources list does not downgrade packages already installed.

### Third-party repositories

The original APT configuration is preserved. On Debian, additional source files are moved out of the active APT directory; on Ubuntu, the official upgrader manages them. Recreate or re-enable external sources only after reviewing their vendor's instructions for the new release. Existing package pinning is not removed.

## Development and testing

The repository includes a GitHub Actions workflow at `.github/workflows/ci.yml`. It runs on pushes, pull requests and manual dispatch, and performs:

- Bash syntax validation.
- ShellCheck static analysis.
- Bats unit tests.

Run the same checks locally on a development machine:

```bash
sudo apt install shellcheck bats
for script in *.sh; do bash -n "$script"; done
shellcheck *.sh
bats tests/
```

Tests cover release routing, OS detection, repository selection, reboot/interruption guards, failed APT index refreshes, Ubuntu release-offer validation and Leapp report checks. Commands that would contact repositories are replaced with mocks; the unit tests do not run the upgrade, require root or modify system package state.

The CI workflow is provided but has not yet been executed on GitHub. Bash syntax, workflow YAML parsing and all 40 test fixture bodies passed in an isolated Bash smoke harness for this revision. The actual ShellCheck and Bats executables were not available in the local development environment; their results are still pending.

A full integration test should start from a disposable VM for each supported source release and verify boot, package consistency, network access and relevant services after each stage. None of the complete OS migrations have been validated end to end for this revision.

## Limitations

This is an interactive upgrade tool, not an unattended fleet migration system. It does not guarantee zero downtime, automatic rollback or compatibility with every hosting panel, architecture or third-party package. Disk space checks are minimum thresholds, not a prediction of the space required for the selected package set.

The Debian path assumes standard APT configuration paths. Ubuntu requires an official LTS upgrade offer and may need an additional reboot after current-release package updates.

## References

- [Debian release lifecycle](https://www.debian.org/releases/)
- [Debian archive](https://www.debian.org/distrib/archive)
- [Debian 11 release notes](https://www.debian.org/releases/bullseye/releasenotes)
- [Debian 12 release notes](https://www.debian.org/releases/bookworm/releasenotes)
- [Debian 13 release notes](https://www.debian.org/releases/trixie/releasenotes)
- [Ubuntu Server upgrade documentation](https://documentation.ubuntu.com/server/how-to/software/upgrade-your-release/)
- [Ubuntu 26.04 release notes](https://documentation.ubuntu.com/release-notes/26.04/)
- [Ubuntu 24.04 to 26.04.1 upgrade announcement](https://lists.ubuntu.com/archives/ubuntu-announce/2026-September/000328.html)
- [do-release-upgrade manual](https://manpages.ubuntu.com/manpages/noble/man8/do-release-upgrade.8.html)

- [ELevate supported upgrade paths](https://almalinux.org/elevate/)
- [ELevate quickstart](https://wiki.almalinux.org/elevate/ELevate-quickstart-guide)
- [Rocky Linux migration guide](https://docs.rockylinux.org/guides/migrate2rocky/)
- [Rocky major-release upgrade policy](https://docs.rockylinux.org/guides/update_versions/)
- [CentOS lifecycle](https://centos.org/cl-vs-cs/)

## License

MIT. See [LICENSE](LICENSE).
