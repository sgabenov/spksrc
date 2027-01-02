# NetBox

[NetBox](https://netboxlabs.com/) keeps track of devices, sites, connections and IP addresses.
This package requires DSM 7.2 or later on **x86-64** or **ARM64 (aarch64)**.
Use the SPK for your NAS architecture. Each SPK includes its own Python wheels
for offline installation. Some dependencies, including `psycopg-binary`, lack
compatible wheels for 32-bit ARM.

## Installation

Install SynoCommunity Python 3.14, Redis 6 or later and
[PostgreSQL](postgresql.md) **17.12-8 or later**. This PostgreSQL release includes
`ltree`, which NetBox enables in its own database. The server must accept connections
from `127.0.0.1` on port **5433**. The package uses a private Redis Unix socket.

1. Enter the PostgreSQL administrator name and password from PostgreSQL setup.
   The installer uses these credentials only to provision the database.
2. Choose an unused name for both the database and its unprivileged owner.
   The default is `netbox`. Use lowercase letters, digits and underscores, start
   with a letter and avoid the `pg_` prefix.
3. Check the suggested IPv4 address. The wizard uses the default route, then
   the first available global IPv4 address. If neither is available, enter a NAS
   address manually. Set a password of at least 12 characters for the initial
   NetBox user `admin`.
4. Start the package. Initial migrations and asset preparation can take several
   minutes after the wizard closes. The web server and queue worker start only
   when setup succeeds. Check `/var/packages/netbox/var/netbox.log` for progress.
   If setup fails, inspect the log, correct the problem and restart the package.
   The next start retries unfinished work.

## Web access

- **Direct HTTP** — Enter comma-separated NAS hostnames or IPv4 addresses, for example
  `nas.example.com,192.0.2.10`. DSM opens the first host on port **8017**.
  The service listens on all IPv4 interfaces. HTTP sends credentials in clear text.
  Limit access to a trusted network.
- **HTTPS reverse proxy** — Enter a single URL such as `https://netbox.example.com`
  without a path or port. The package enables secure cookies and listens on
  `127.0.0.1:8017` only. In DSM, configure the DNS name, certificate and reverse
  proxy separately. Forward HTTPS on port 443 to HTTP on `127.0.0.1:8017`.
  Preserve the original Host header and set `X-Forwarded-Proto` to `https`.

Leave the web address blank during upgrades to keep the existing settings.
Entering a value replaces the entire address list and selects the access mode.
Switching from HTTPS proxy mode to direct HTTP makes NetBox listen on all IPv4
interfaces again.

## Resource limits

The launcher uses CPU affinity to restrict NetBox and its child processes to
one logical CPU. If the OS rejects the request, the launcher logs a warning and
continues without that restriction. Gunicorn runs one worker with two threads.
One RQ worker processes background jobs.

The private Redis instance has a 64 MiB memory limit and uses `noeviction`.
When it reaches the limit, Redis rejects writes that require more memory, so
new jobs may fail to queue. The limit applies only to Redis and does not cap
the memory used by the Python processes.

## Backups and upgrades

Stop NetBox and leave PostgreSQL running. Back up the database and
`/var/packages/netbox/var/` together to a protected destination outside the package.
The directory contains `instance.json` (database credentials, secret key and API token
peppers), `media/`, `scripts/`, `reports/` and private Redis data under `redis/`.
Protect the backups like passwords. Preserve ownership and permissions during restore.

For example, run the following from a private backup directory on the NAS.
Replace the database and administrator names if you changed them.

```sh
umask 077
/usr/local/bin/pg_dump -h 127.0.0.1 -p 5433 -U pgadmin -Fc -f netbox.dump netbox
/usr/local/bin/pg_restore --list netbox.dump
sudo tar -czf netbox-data.tar.gz -C /var/packages/netbox/var .
```

Also preserve the database role when backing up PostgreSQL. Test restoration
in a separate database before relying on a backup. A dump alone cannot restore
the files or secret keys.

Before a NetBox version change the installer creates a PostgreSQL custom-format
dump in `/var/packages/netbox/var/before-upgrade.dump`. It replaces the previous
dump only after a successful export. Packaging updates within the same NetBox
version rebuild assets without creating a dump or running migrations.

## Removal and reinstallation

Before deleting anything, verify your external backup. The uninstall wizard
offers three choices.

- **Keep package data** (default) preserves the database, role and files.
  Reinstalling with the retained `instance.json` reuses the existing credentials.
- **Delete package data only** leaves the PostgreSQL database and role in place.
  DSM deletes the local dump, files and secrets, including the API token peppers.
  Restore the saved package data before trying to reuse that database.
- **Full removal** permanently removes the configured NetBox database, its
  PostgreSQL role and all package data, including the local dump. This closes
  active connections to the database. Keep SynoCommunity PostgreSQL running
  and enter its administrator credentials in the uninstall wizard.

Full removal reads the database and role name from `instance.json`. It checks
the administrator credentials and database ownership before uninstalling and
again before removal. If the check fails, correct the problem or keep the data.
PostgreSQL drops the database and role in separate steps. If cleanup fails,
check the package log and verify which objects remain before retrying.
