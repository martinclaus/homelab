# homelab

Fedora CoreOS homelab configuration for the `ybox` server. It provisions
admin and rootless-container users, Cockpit, Podman, persistent storage
directories, a firewall, and container workloads for Traefik, Nextcloud,
and Jellyfin.

## Workloads

### Traefik

Traefik is the reverse proxy for the published services. It publishes host ports
80/443 (mapped to container ports 8080/8443), redirects HTTP to HTTPS, loads
routes from `apps/traefik/dynamic.yml`, and obtains certificates with ACME TLS
challenge.
`setup.sh` substitutes the domain and ACME email into the configuration.
The public domain names must resolve to the server, and public TCP port 443
must reach the server for the TLS challenge.

### Nextcloud

Nextcloud is configured behind Traefik as the primary web service. Its
Quadlet units also define MariaDB, Redis, and a background cron container.
`setup.sh` creates their persistent directories and Podman secrets. Do not
commit passwords or secret values to this repository.

### Jellyfin

Jellyfin is intended to be served behind Traefik on the `music` subdomain.
The corresponding container data, cache, and media directories are created
by `setup.sh` on the `containers` user's home directory.

## Prerequisites

- Fedora CoreOS Live ISO
- Podman on the workstation used to generate the Ignition file
- `envsubst` on both the workstation and the server
- A local TCP port that can serve the generated `ybox.ign`
- SSH private keys matching the public keys configured for each user
- DNS and network forwarding for the configured domains and Traefik ports

Before generating the configuration, verify the SSH public keys in `ybox.bu`
match the private keys you intend to use. Replace the public keys if needed.

## Deploy ybox

1. Generate password hashes.

   In Bash, run the following and enter each password when prompted:

   ```bash
   echo "Enter the admin password:"
   ADMIN_PASSWORD_HASH="$(podman run --rm -it quay.io/coreos/mkpasswd --method=yescrypt | tail -n 1 | tr -d '\r')"
   echo "Enter the containers password:"
   CONTAINERS_PASSWORD_HASH="$(podman run --rm -it quay.io/coreos/mkpasswd --method=yescrypt | tail -n 1 | tr -d '\r')"
   export ADMIN_PASSWORD_HASH CONTAINERS_PASSWORD_HASH
   ```

   The last output line contains the hash; carriage returns from the container
   TTY are removed. If you previously generated `ybox.ign` with a prompt
   included in a hash, regenerate it in the next step.
   Keep these shell variables and the generated Ignition file private: password
   hashes are sensitive.

2. Generate the Ignition file.

   `envsubst` requires the password variables exported in the previous step:

   ```bash
   envsubst '${ADMIN_PASSWORD_HASH} ${CONTAINERS_PASSWORD_HASH}' \
     < ybox.bu \
     | podman run --rm -i -v "$PWD:/config:ro" \
       quay.io/coreos/butane:release --files-dir /config --pretty --strict \
     > ybox.ign
   ```

   Run this from the repository root so Butane can include the backup script
   and systemd units.

   Verify the output before using it:

   ```bash
   podman run --rm -i quay.io/coreos/ignition-validate:release - < ybox.ign
   ```

3. Serve the Ignition file from a workstation on the same network.

   ```bash
   python3 -m http.server 8000 --bind 0.0.0.0
   ```

   Stop the HTTP server after installation. `--insecure-ignition` should only
   be used on a trusted, isolated network.

4. Boot the target with the Fedora CoreOS Live ISO and install it.

   Replace `/dev/nvme0n1` with the target's destination disk and
   `<workstation-ip>` with the workstation IP address:

   ```bash
   sudo coreos-installer install /dev/nvme0n1 \
     --ignition-url http://<workstation-ip>:8000/ybox.ign \
     --insecure-ignition
   ```

   Reboot after installation. The system configures the `core` management
   account, creates the `containers` account, enables `nftables`, and configures
   rootless Podman socket access. On first boot it installs Cockpit and reboots
   once more.

5. After the automatic reboot, verify the Cockpit socket:

   ```bash
   systemctl status cockpit.socket
   ```

   If it is not enabled and active, run:

   ```bash
   sudo systemctl enable --now cockpit.socket
   ```

   Open `https://<server-ip>:9090` and log in as `core` with the configured
   password. Cockpit's default self-signed certificate may cause a browser
   warning. If installation failed, inspect:

   ```bash
   sudo journalctl -u install-cockpit.service -b
   ```

   Use `-b -1` instead of `-b` if the installation ran during the previous boot.

On an existing installation, Ignition does not rerun. To migrate from `martin`,
keep the current session open, set a password for `core`, and copy the
management SSH key provisioned by the previous configuration:

```bash
sudo passwd core
sudo -u core install -d -m 0700 /home/core/.ssh /home/core/.ssh/authorized_keys.d
sudo install -o core -g core -m 0600 \
  /home/martin/.ssh/authorized_keys.d/ignition \
  /home/core/.ssh/authorized_keys.d/homelab-management
```

Test SSH, Cockpit, and `sudo` as `core` before disabling or removing `martin`.
Existing installations retain their SSH password-authentication configuration;
the new configuration permits SSH passwords for `core` and `containers`.

## Initialize rootless workloads

Log in as `containers`, clone this repository under its home directory, then
run:

```bash
chmod +x setup.sh
FQDN=ybox.example.com ACME_EMAIL=admin@example.com ./setup.sh
```

`setup.sh` creates the persistent directory structure and Podman secrets for
Nextcloud and Redis. It prompts for `NC_DB_ROOT_PASSWORD`, `NC_DB_PASSWORD`,
and `NC_REDIS_PASSWORD`; alternatively, set those variables before running it.
Press Enter at a password prompt to generate a random value. Existing secrets
are kept and are not overwritten. Podman secret values are not written to the
repository by the script.

The Quadlets configure the Nextcloud pod, Jellyfin, and Traefik to start with
the user session. The `containers` user's linger configuration allows these
services to start at boot without a login. Check their status with:

```bash
systemctl --user status nextcloud-pod.service nextcloud-db.service \
  nextcloud-redis.service nextcloud.service nextcloud-cron.service \
  jellyfin.service traefik.service
```

## OS updates

Zincati installs OS updates automatically. Update reboots are allowed daily
from 01:00 to 02:00 server local time; check the timezone with `timedatectl`.
The window does not schedule a reboot when no update is ready. A long-running
backup can still overlap a reboot, and the one-time Cockpit installation
reboot is not controlled by Zincati.

Ignition applies this configuration only on new installations. On an existing
server, create `/etc/zincati/config.d/55-updates-strategy.toml` with:

```toml
[updates]
strategy = "periodic"

[updates.periodic]
time_zone = "localtime"

[[updates.periodic.window]]
days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
start_time = "01:00"
length_minutes = 60
```

Then run `sudo systemctl restart zincati` to apply it.

## External backup drive

On a new installation, Ignition adds an `/etc/fstab` entry for filesystem UUID
`91da5915-3eb2-4995-94e6-31e16efd1390` at `/var/mnt/backup`. It does not
format the drive. The configured filesystem type is ext4. The server can boot
without the drive; if it is connected after boot, mount it manually:

```bash
sudo mkdir -p /var/mnt/backup
sudo mount /var/mnt/backup
findmnt --mountpoint /var/mnt/backup
```

Ignition runs only on first boot. For an existing installation, add this line
to `/etc/fstab` manually, then run `sudo systemctl daemon-reload` and the
mount and verification commands above:

```fstab
UUID=91da5915-3eb2-4995-94e6-31e16efd1390 /var/mnt/backup ext4 defaults,nofail,x-systemd.device-timeout=10s 0 0
```

The system timer runs the backup as root daily at 03:00 server local time. If
the server was off at that time, the timer runs once after it starts. A missing
drive causes the backup to fail; reconnect and mount it, then start the service
manually if needed. From `/var/home/containers/`, the backup copies `apps/`,
`.config/containers/systemd/`, and `.config/systemd/` to `/var/mnt/backup`.
This includes all of `apps/`, not just mounted paths. Other paths, including
Podman storage and system-wide units in `/etc/systemd/`, are not included.
The script no longer reads an exclusion file. It refuses to run unless the
destination is a mount point. Ensure the mounted filesystem supports the
permissions and hard links needed by the backup.

The backup service installs the supplied SELinux policy and runs rsync in its
own domain. Its read access is limited by SELinux type, not exact pathname;
the rotation shell remains in its normal systemd domain. Rsync preserves
numeric user and group IDs rather than mapping names.

On the first backup, the script recursively labels the mounted backup
filesystem, including existing files, and records completion in
`.homelab-backup-selinux-v1` on that filesystem. This can take time and may
affect other services using the drive. Later backups rely on inherited labels;
if existing files are relabeled externally, remove that marker to repeat the
labeling. The policy's file-context rule covers `/var/mnt/backup`; a different
destination requires its own rule for `homelab_backup_data_t`.

The policy does not enable `rsync_export_all_ro`. If it was enabled previously,
disable it only after verifying the backup and confirming no other rsync
workload relies on it. Check the journal and SELinux audit log for denials.

On an existing installation, after configuring the mount, install the policy,
script, and units from a trusted checkout as an administrator. Do this while no
backup is running; restarting the policy service may stop a dependent backup.

```bash
sudo install -d -m 0755 /etc/homelab
sudo install -m 0755 bin/rsync-incremental-backup-system.sh /etc/homelab/
sudo install -m 0644 selinux/homelab_backup.pp /etc/homelab/
sudo install -m 0644 systemd/homelab-backup-selinux.service \
  systemd/homelab-backup.service systemd/homelab-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable homelab-backup-selinux.service
sudo systemctl restart homelab-backup-selinux.service
sudo systemctl enable --now homelab-backup.timer
```

The SELinux policy source is in `selinux/homelab_backup.te` and
`selinux/homelab_backup.fc`; rebuild the supplied `homelab_backup.pp` with the
Fedora 45 SELinux policy development tools after changing either source file.
Reinstall the policy, script, or units after changing them in the checkout. To
run a backup immediately and inspect the schedule and logs:

```bash
sudo systemctl start homelab-backup.service
systemctl list-timers homelab-backup.timer
sudo journalctl -u homelab-backup.service
```

The journal contains backup status and errors; the script does not create log
files or remove existing ones. By default, Fedora CoreOS retains the journal
across reboots. Its shared size limit is approximately 10% of the filesystem,
up to 4 GiB, with no fixed retention period.

The script copies live container files; a successful run alone does not ensure
that a running database backup is consistent. Podman secrets are not included
and need a separate recovery plan.

### Restore from backup

1. Stop the backup timer and wait for any running backup to finish before
   selecting a snapshot. Mount the backup drive as described above and check
   the backup journal for the chosen run's status:

   ```bash
   sudo systemctl stop homelab-backup.timer
   sudo systemctl status homelab-backup.service
   sudo journalctl -u homelab-backup.service --no-pager
   findmnt --mountpoint /var/mnt/backup
   sudo ls -la /var/mnt/backup /var/mnt/backup/backup
   ```

   `/var/mnt/backup/data` is the latest attempt; if
   `.rsync-rotation-lock` exists, that attempt failed and may be incomplete.
   `/var/mnt/backup/backup/backup.1` is the previous snapshot, with larger
   numbers representing older snapshots. Check the journal and snapshot
   contents before choosing one: a successful copy of a live database may
   still be inconsistent.

2. Stop the affected workloads and prevent automatic restarts before
   restoring. For the configured workloads, as the `containers` user:

   ```bash
   systemctl --user stop podman-auto-update.timer
   systemctl --user stop nextcloud.service nextcloud-cron.service \
     nextcloud-db.service nextcloud-redis.service nextcloud-pod.service \
     jellyfin.service traefik.service
   podman ps
   ```

   Confirm no container or other process is writing to the affected paths.
   Ensure the target system has the same `containers` UID, GID, and
   subordinate UID/GID mappings as the backup source; numeric ownership is
   preserved and may otherwise refer to different users.

3. Preview the restore before overwriting anything. Set `snapshot` to the
   chosen directory and verify these paths exist there:

   ```bash
   snapshot=/var/mnt/backup/backup/backup.1
   sudo ls -ld "$snapshot/apps" "$snapshot/.config/containers/systemd" \
     "$snapshot/.config/systemd"
   sudo rsync -aAni --numeric-ids --relative \
     "$snapshot/./apps/" "$snapshot/./.config/containers/systemd/" \
     "$snapshot/./.config/systemd/" /var/home/containers/
   ```

   If a directory is absent from the snapshot, omit that source from both
   rsync commands. After reviewing the itemized preview and preserving any current
   files you need, run the same command without `-n`:

   ```bash
   sudo rsync -aA --numeric-ids --relative \
     "$snapshot/./apps/" "$snapshot/./.config/containers/systemd/" \
     "$snapshot/./.config/systemd/" /var/home/containers/
   ```

   This overwrites matching files but does not delete extra destination files.
   Restore individual paths instead if a full merge is not wanted. The backup
   does not preserve extended attributes such as SELinux labels; on an
   SELinux-enforcing host, check labels and let Podman apply the Quadlets'
   `:Z` volume labels when starting containers. Investigate access denials
   rather than recursively relabeling live container storage.

4. Recreate missing Podman secrets from a secure copy of the original values
   before starting the workloads; the backup excludes them. In particular,
   restored database credentials must match the existing database. Do not run
   `setup.sh` blindly to recreate secrets: it can generate different passwords
   and overwrite restored configuration. Recover or validate the database
   using its own backup and recovery procedure if consistency is uncertain.
   Then, as `containers`, reload and start the services:

   ```bash
   systemctl --user daemon-reload
   systemctl --user start nextcloud-pod.service
   systemctl --user start nextcloud-db.service nextcloud-redis.service \
     nextcloud.service nextcloud-cron.service jellyfin.service traefik.service
   systemctl --user start podman-auto-update.timer
   ```

   Verify the applications and restored data, then resume scheduled backups
   with `sudo systemctl start homelab-backup.timer`.

## Ports and access

The configured firewall accepts:

| Port | Purpose |
| --- | --- |
| 22 | SSH |
| 80 | Traefik HTTP (redirected to HTTPS) |
| 443 | Traefik HTTPS |
| 9090 | Cockpit |

The firewall is installed in `/etc/sysconfig/nftables.conf` and permits
forwarded traffic. Other incoming ports are dropped.

If the server is behind a router, forward public TCP ports 80 and 443 to
ports 80 and 443 on the server. Port 443 forwarding is required for the
configured ACME TLS challenge.

The provisioning configuration sets `net.ipv4.ip_unprivileged_port_start=80`
so rootless Podman can publish these ports. This host-wide setting also allows
other unprivileged processes to bind ports 80 through 1023.

On an existing installation, Ignition does not rerun. As an administrator,
create `/etc/sysctl.d/90-rootless-ports.conf` containing:

```ini
net.ipv4.ip_unprivileged_port_start = 80
```

Apply it immediately:

```bash
sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80
```

Update the TCP port list in `/etc/sysconfig/nftables.conf` to
`{ 22, 80, 443, 9090 }`, then validate and reload it:

```bash
sudo nft -c -f /etc/sysconfig/nftables.conf &&
  sudo systemctl restart nftables.service
```

The firewall configuration flushes the active nftables ruleset, which can
disrupt rules installed by other services. Update any router forwarding to the
new host ports. As `containers`, change the HTTP redirection target in
`~/apps/traefik/traefik.yml` from `websecure` to `":443"` so redirects use
the public HTTPS port. Then install the updated Quadlet from the repository and
restart Traefik:

```bash
cp .config/containers/systemd/traefik.container ~/.config/containers/systemd/
systemctl --user daemon-reload
systemctl --user restart traefik.service
```
