# Shadowsocks-over-Cloak

> Automatic installation of Shadowsocks with the Cloak plugin on Debian and Ubuntu.

This repository contains a single Bash installer that configures a VPS as a
Shadowsocks server whose traffic is disguised as normal HTTPS by
[Cloak](https://github.com/cbeuw/Cloak).

Cloak listens on the public port (`443/tcp` by default), while Shadowsocks
listens only on loopback:

```text
client --TLS/Cloak--> VPS:443 --local TCP--> 127.0.0.1:8388 --Shadowsocks--> internet
```

The installer uses `shadowsocks-libev` from the distribution repository and the
latest Cloak release from GitHub.

## Requirements

- Ubuntu 26.04 and Ubuntu 24.04 (amd64) are verified targets. The installer
  also accepts Debian 12/13 and ARM/i386 builds, but those combinations have
  not been verified end-to-end yet.
- systemd.
- x86_64 (`amd64`), ARM64 (`arm64`), ARMv7 (`arm`), or i386 (`386`).
- Root access (`sudo`).
- A free TCP port `443` (or another public port).
- Outbound TCP access to the selected `SNI` domain on port 443.
- A firewall or cloud security group that allows only the Cloak port.

`8388/tcp` is an internal Shadowsocks port and must **not** be opened publicly.

### Compatibility

| OS | Architecture | Status |
|---|---|---|
| Ubuntu 26.04 | amd64 | **Tested end-to-end** (2026-12-09) |
| Ubuntu 24.04 | amd64 | **Tested end-to-end** (2026-12-09) |
| Debian 13 | amd64 | Accepted by the installer, not yet verified |
| Debian 12 | amd64 | Accepted by the installer, not yet verified |
| Ubuntu 24.04/26.04 | arm64 | Accepted by the installer, not yet verified |
| Debian/Ubuntu | arm, 386 | Accepted by the installer, not yet verified |

### Verified configuration

The tests were run on two clean installations:

- Ubuntu 26.04.1 LTS, amd64, in a QEMU VM:
  `shadowsocks-libev 3.3.5+ds-16build1`, Cloak `2.12.0`;
- Ubuntu 24.04.5 LTS, amd64, on a real VPS:
  `shadowsocks-libev 3.3.5+ds-10build3`, Cloak `2.12.0`.

The following scenarios were verified:

- fresh install and reinstall after `--uninstall --purge`;
- install over a system where `shadowsocks-libev` is already present but only
  its configuration was removed;
- `443/tcp` reachable on the network interface, `8388/tcp` bound to
  `127.0.0.1` only;
- end-to-end proxying through `ck-client` + `ss-local` from two client hosts;
- client interoperability with Shadowrocket 2.2.93 and with
  shadowsocks-rust 1.25.0 `sslocal` on Windows;
- a client with `CLIENT_UID` works, a wrong UID is rejected, and removing
  `CLIENT_UID` from `BypassUID` revokes access;
- repeated run without flags leaves keys unchanged;
- `--force` rotates keys, password, and UIDs; the old client stops working;
- `--update-cloak` updates `2.11.0` to `2.12.0` and keeps the client link;
- a busy `443/tcp` aborts the install before configuration is changed;
- `--uninstall --purge` removes services, files, database, and the package.

## Quick start

Download the script, review it, and run it as root:

```bash
curl -fsSL -o /tmp/Cloak2-Installer.sh \
  https://raw.githubusercontent.com/rz6agx/Shadowsocks-over-Cloak/refs/heads/main/Cloak2-Installer.sh

less /tmp/Cloak2-Installer.sh
sudo bash /tmp/Cloak2-Installer.sh
```

Or run it directly:

```bash
sudo bash <(curl -fsSL \
  https://raw.githubusercontent.com/rz6agx/Shadowsocks-over-Cloak/refs/heads/main/Cloak2-Installer.sh)
```

Running a remote script as root is a trust decision. Prefer downloading,
reviewing, and pinning a specific commit or release.

## Options

```text
--force                Reinstall and rotate keys/passwords/UIDs.
                       Existing configuration and database are backed up.
--update-cloak         Update only the Cloak binary, keeping keys and config.
--uninstall            Stop services and remove Cloak files.
--purge                With --uninstall: also purge shadowsocks-libev.
--upgrade              Run "apt-get upgrade" before installation.
--skip-sni-check       Skip the RedirAddr/SNI reachability check.
--cloak-version VER    Use a specific Cloak version (for example 2.12.0).
--force-unsupported    Continue on an OS/version not in the tested list.
--yes                  Do not ask for confirmation (useful for --uninstall).
-h, --help             Show help.
```

### Environment variables

| Variable | Default | Description |
|---|---|---|
| `SNI` | `microsoft.com` | Domain used as `RedirAddr` and client `ServerName`. |
| `PORT` | `443` | Public Cloak port. |
| `SS_PORT` | `8388` | Local Shadowsocks port (loopback only). |
| `METHOD` | `aes-128-gcm` | Shadowsocks encryption method. |
| `CLOAK_VERSION` | latest release | Cloak version override. |
| `SS_PASSWORD` | random hex | Shadowsocks password override. |
| `SERVER_IP` | auto-detect | Public IPv4 address override. |

Example:

```bash
sudo SNI=www.example.com PORT=443 bash /tmp/Cloak2-Installer.sh
```

## What the installer does

1. Checks the OS, architecture, and systemd, verifies the `SNI` is reachable,
   warns about clock skew, and checks that the required ports are free before
   writing any configuration.
2. Installs `shadowsocks-libev`, `curl`, `jq`, `openssl`, and `iproute2`.
3. Downloads the matching `ck-server` binary for the architecture, checks that
   it is an ELF executable, and verifies that it reports the expected Cloak
   version.
4. Generates:
   - Cloak public/private keys;
   - a separate `AdminUID` and `CLIENT_UID`;
   - a random Shadowsocks password.
5. Writes:
   - `/etc/cloak/config.json` (mode `0600`);
   - `/etc/shadowsocks-libev/config.json` (mode `0644`, see below);
   - `/etc/systemd/system/cloak.service`.
6. Starts and enables both services.
7. Verifies the listeners:
   - Cloak on the public port;
   - Shadowsocks on `127.0.0.1:8388` only.
8. Saves client credentials and prints the client link.

### Why the Shadowsocks config is `0644`

The Debian/Ubuntu `shadowsocks-libev` unit uses `DynamicUser=true`, so its
configuration must be readable by a dynamically allocated user. Shadowsocks
only listens on loopback. Cloak's configuration, which contains the private key,
remains `0600`.

## Output and secrets

The installer saves all generated values to:

```text
/etc/cloak/client-info.txt
```

The file has mode `600` and contains:

- server IP and public port;
- SNI/`RedirAddr`;
- Shadowsocks method and password;
- `AdminUID`, `CLIENT_UID`;
- Cloak public and private keys;
- the `ss://` client link.

Treat this file as a secret. Do not publish the private key, UIDs, password, or
client link.

## Client setup

### URI

The installer prints an `ss://` URI. Import it into a client that supports the
Cloak plugin, such as Shadowrocket on iOS.

### JSON example

```json
{
    "server": "your-server-ip",
    "server_port": 443,
    "password": "your-shadowsocks-password",
    "method": "aes-128-gcm",
    "plugin": "ck-client",
    "plugin_opts": "UID=your-client-uid;ProxyMethod=shadowsocks;PublicKey=your-public-key;EncryptionMethod=plain;ServerName=microsoft.com"
}
```

Important:

- `server_port` must be the **Cloak** port (`443`), not `8388`.
- `UID` is `CLIENT_UID` from the installer output, not `AdminUID`.
- `ServerName` must match the server's `SNI`/`RedirAddr`.
- `EncryptionMethod=plain` is Cloak's own encryption mode. The Shadowsocks
  layer already encrypts the payload.
- `ck-client` must be installed on the client separately. It is not installed
  by this server-side script; Shadowrocket includes it.

### `ss-local` example

```bash
ss-local \
  -s your-server-ip \
  -p 443 \
  -l 1080 \
  -k 'your-shadowsocks-password' \
  -m aes-128-gcm \
  --plugin /usr/local/bin/ck-client \
  --plugin-opts "UID=your-client-uid;ProxyMethod=shadowsocks;PublicKey=your-public-key;EncryptionMethod=plain;ServerName=microsoft.com"
```

Then use `127.0.0.1:1080` as a SOCKS5 proxy.

## Admin UID and client UID

The installer creates two different UIDs:

- `AdminUID` — used to enter Cloak admin mode. It is not required for normal
  proxying and is kept out of the client link.
- `CLIENT_UID` — placed in `BypassUID` and used in the client link. Bypass users
  are not subject to bandwidth or credit limits.

To revoke the client, remove `CLIENT_UID` from `BypassUID` in
`/etc/cloak/config.json` and restart Cloak:

```bash
sudo systemctl restart cloak
```

The admin panel also requires `AdminUID` and `DatabasePath`. Cloak creates the
database automatically at:

```text
/var/lib/cloak/userinfo.db
```

The database is created with mode `0600`. If you only use `BypassUID`, you can
remove both `AdminUID` and `DatabasePath`, but the admin panel will not work.

## Security notes

- Open only the Cloak port publicly. Do not open `8388/tcp`.
- Use a firewall or cloud security group. For `ufw`:

  ```bash
  sudo ufw allow 443/tcp
  ```

  The installer recommends this command at the end of its output but does not
  change firewall rules automatically.
- Keep `/etc/cloak/client-info.txt` and `/etc/cloak/config.json` private.
- Cloak runs as root with systemd hardening (`ProtectSystem=strict`,
  `NoNewPrivileges=true`, a limited capability set, and a private `/tmp`).
  A separate `cloak` system user is not created.
- Back up `/etc/cloak` and `/etc/shadowsocks-libev/config.json` before changes.
- Keep the system and Cloak updated.
- Make sure NTP is working: Cloak is sensitive to clock skew.
- Use SSH keys and restrict SSH access to trusted addresses.

## Verification

```bash
sudo systemctl status cloak shadowsocks-libev
sudo ss -ltnp
sudo journalctl -u cloak -f
```

Expected:

- `ck-server` listens on `:443` (or the configured `PORT`);
- `ss-server` listens on `127.0.0.1:8388` only;
- both services are `active (running)` and enabled.

## Updating

Update only the Cloak binary without changing keys or the client link:

```bash
sudo bash /tmp/Cloak2-Installer.sh --update-cloak
```

To update to a specific version:

```bash
sudo bash /tmp/Cloak2-Installer.sh --update-cloak --cloak-version 2.12.0
```

## Reinstalling and rotating credentials

```bash
sudo bash /tmp/Cloak2-Installer.sh --force
```

`--force`:

- stops the services;
- backs up existing configuration and the Cloak database to
  `/var/backups/shadowsocks-cloak/<timestamp>-<pid>/`;
- generates new keys, UIDs, and password;
- removes the old Cloak database so old users do not remain authorized;
- prints a new client link.

The old client link stops working after `--force`.

### Manual recovery after a failed `--force`

`--force` creates a backup directory at
`/var/backups/shadowsocks-cloak/<timestamp>-<pid>/`. The timestamp and PID are
chosen by the installer. Existing paths are copied with `cp -a`; their names
inside the backup have `/` replaced by `_`. The backup can contain:

- `etc_cloak_config.json` and `etc_cloak_client-info.txt`;
- `etc_shadowsocks-libev_config.json`;
- `etc_systemd_system_cloak.service`;
- `usr_local_bin_ck-server`;
- `var_lib_cloak`, containing the previous Cloak database directory;
- a separate copy of the previous database file if its configured path was
  absolute. Its backup name is the original absolute path with `/` replaced by
  `_` (for example, `/var/lib/cloak/userinfo.db` becomes
  `var_lib_cloak_userinfo.db`).

During rotation, the installer may replace the Cloak binary, Cloak config,
Shadowsocks config, Cloak systemd unit, and client info file. It removes the
previous database file and files matching `<database-path>-*`; for the default
database this is `/var/lib/cloak/userinfo.db` and its `-` suffixed siblings.
It also creates or sets `/etc/cloak` and `/var/lib/cloak` to mode `0700`, and
`/etc/shadowsocks-libev` to mode `0755`.

To restore a backup, replace `<backup-dir>` below with the actual directory
created by the failed run. Stop both services first:

```bash
sudo systemctl stop cloak.service shadowsocks-libev.service
```

Restore the files that were present before rotation. Each `cp -a` source below
is optional: restore it only if it exists in the backup.

```bash
BACKUP_DIR='/var/backups/shadowsocks-cloak/<timestamp>-<pid>'

sudo install -d -o root -g root -m 0700 /etc/cloak /var/lib/cloak
sudo install -d -o root -g root -m 0755 /etc/shadowsocks-libev
sudo cp -a "$BACKUP_DIR/usr_local_bin_ck-server" /usr/local/bin/ck-server
sudo cp -a "$BACKUP_DIR/etc_cloak_config.json" /etc/cloak/config.json
sudo cp -a "$BACKUP_DIR/etc_cloak_client-info.txt" /etc/cloak/client-info.txt
sudo cp -a "$BACKUP_DIR/etc_shadowsocks-libev_config.json" /etc/shadowsocks-libev/config.json
```

Run only the `cp -a` commands for backup entries that exist. If the old
`DatabasePath` was outside `/var/lib/cloak`, use that original path from the
backup config for `DB_PATH` below. Clear the database and its `-` suffixed
files left by the failed run before copying back the saved database:

```bash
DB_PATH='/var/lib/cloak/userinfo.db'
sudo rm -f -- "$DB_PATH" "$DB_PATH"-*
```

Always clear the default path above, since the failed rotation configures
Cloak to use it. If the previous installation used a custom `DatabasePath`,
set `DB_PATH` to that original absolute path and run the same `rm` command for
it too. If the custom database was backed up separately, restore that file to
its original path. Then restore the saved default database directory, if
present:

```bash
sudo cp -a "$BACKUP_DIR/var_lib_cloak/." /var/lib/cloak/
```

For example, the separate default database entry `var_lib_cloak_userinfo.db`
is a copy of `/var/lib/cloak/userinfo.db`; the `var_lib_cloak` directory
contains the whole database directory. `cp -a` preserves the saved ownership and permissions.
The installer sets the generated Cloak config and client info to `root:root`
mode `0600`, the Shadowsocks config to `root:root` mode `0644`, the Cloak
binary to mode `0755`, and the default database directory to mode `0700`.

If `etc_systemd_system_cloak.service` exists in the backup, restore it and
reload systemd:

```bash
sudo cp -a "$BACKUP_DIR/etc_systemd_system_cloak.service" /etc/systemd/system/cloak.service
sudo systemctl daemon-reload
```

Then start the services and check their state and listeners:

```bash
sudo systemctl start shadowsocks-libev.service cloak.service
sudo systemctl status cloak.service shadowsocks-libev.service
sudo ss -ltnp
```

Expected listeners are Cloak on the configured public TCP port and Shadowsocks
on `127.0.0.1:<SS_PORT>` only. Check `journalctl -u cloak.service` and
`journalctl -u shadowsocks-libev.service` if either service fails to start.

`--update-cloak` is intended to update the Cloak binary. It is not a recovery
mechanism and does **not** restore the previous configuration, keys, client
info, or database from a `--force` backup.

## Uninstalling

```bash
sudo bash /tmp/Cloak2-Installer.sh --uninstall
```

This stops/disables the services and removes the Cloak unit, binary,
configuration, and database. The `shadowsocks-libev` package and its config are
left in place.

To remove the package too:

```bash
sudo bash /tmp/Cloak2-Installer.sh --uninstall --purge
```

Backups in `/var/backups/shadowsocks-cloak` are kept.

## Troubleshooting

### Port 443 is busy

```bash
sudo ss -ltnp 'sport = :443'
```

Stop the process using the port or choose another port:

```bash
sudo PORT=8443 bash /tmp/Cloak2-Installer.sh
```

On an existing installation, add `--force` to apply the new port. Remember to
allow the chosen port in the firewall.

### SNI/RedirAddr is unreachable

Cloak must be able to reach the selected domain on port 443 to obtain its
certificate. Try another domain or skip the check:

```bash
sudo bash /tmp/Cloak2-Installer.sh --skip-sni-check
```

### GitHub API rate limit

The installer falls back to a pinned Cloak version if the API is unavailable.
You can also select a version explicitly:

```bash
sudo bash /tmp/Cloak2-Installer.sh --cloak-version 2.12.0
```

### Cloak does not start

```bash
sudo systemctl status cloak
sudo journalctl -u cloak -n 100 --no-pager
```

Check:

- `/etc/cloak/config.json` is valid JSON;
- `DatabasePath` points to a writable directory;
- the `RedirAddr` is resolvable;
- the system clock is synchronized.

### Client cannot connect

Check that:

- the client uses port `443`, not `8388`;
- the client uses `CLIENT_UID`, `PublicKey`, and `ServerName` from the current
  installation;
- the client has the Cloak plugin (`ck-client`) installed;
- the public port is allowed by the firewall and cloud security group;
- the server time is correct.

### Database permission errors

```bash
sudo ls -la /var/lib/cloak
sudo ls -la /etc/cloak
```

`userinfo.db` should be mode `600`; `/etc/cloak/config.json` should be mode
`0600`.

## Acknowledgments

- [Shadowsocks](https://shadowsocks.org/) — fast and secure proxy.
- [Cloak](https://github.com/cbeuw/Cloak) — traffic obfuscation as HTTPS.
- [HirbodBehnam/Shadowsocks-Cloak-Installer](https://github.com/HirbodBehnam/Shadowsocks-Cloak-Installer)
  — an earlier installer that inspired this project.

## License

MIT. See [LICENSE](LICENSE).
