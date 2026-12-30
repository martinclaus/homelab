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
manually if needed. The backup copies `/home/containers/` to `/var/mnt/backup`
and refuses to run unless the destination is a mount point. Ensure the mounted
filesystem supports the permissions and hard links needed by the backup.

On an existing installation, after configuring the mount, install the script and
units from a trusted checkout as an administrator:

```bash
sudo install -d -m 0755 /etc/homelab
sudo install -m 0755 bin/rsync-incremental-backup-system.sh /etc/homelab/
sudo install -m 0644 systemd/homelab-backup.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now homelab-backup.timer
```

Reinstall the script or units after changing them in the checkout. To run a
backup immediately and inspect the schedule and logs:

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
that a running database backup is consistent.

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
