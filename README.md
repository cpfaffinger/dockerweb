# dockerweb

PHP with Apache (mod_php, prefork) as a prebuilt multi-arch image (`linux/amd64`, `linux/arm64`).
One image for many PHP sites ("stages") on a host: everything site specific lives in a `.env` file next to a
`docker-compose.yml` that is identical for all stages. Nothing is built on the servers.

```
ghcr.io/cpfaffinger/dockerweb:php85     # PHP 8.5, gets every rebuild of the 8.5 series
ghcr.io/cpfaffinger/dockerweb:latest    # newest PHP series (currently 8.5)
```

The image never changes itself. The docker host pulls the tag and recreates a container when the
image behind the tag is new, see [Automatic updates](#automatic-updates).

## What is in the image

- `php:8.5-apache` (Debian trixie) with the extensions bcmath, bz2, exif, ffi, gd (freetype, jpeg, webp, xpm,
  avif), gettext, intl, mysqli, pdo_mysql, pdo_pgsql, pgsql, snmp, soap, sockets, zip, plus the built-in
  mbstring, iconv, simplexml, fileinfo and OPcache.
- Tools: mariadb-client, msmtp (mail relay), Ghostscript, pdftk, poppler, tesseract (deu, eng), ocrmypdf,
  unpaper, img2pdf, SNMP tools.
- A base `php.ini`; all runtime values are rendered from environment variables on every start.
- Apache: `ServerTokens Prod`, no signature, no `TRACE`, `.git`/`.svn`/`.idea` and hidden files blocked,
  `mod_remoteip` with the Cloudflare ranges, security headers, deflate and expires.
- Logs to stdout/stderr (`docker logs`), health check on `http://localhost/dockerweb-health`.
- The `dockerweb` command for backups, restore, permissions and database access.

## A stage directory

```
/home/dockerweb/<stage>/
  docker-compose.yml   # identical for all stages: docker run --rm ghcr.io/cpfaffinger/dockerweb:php85 dockerweb compose
  .env                 # everything stage specific
  webroot/             # -> /var/www/html (33:33)
  backups/             # -> /var/www/backups (backup<N>.sql, webroot.backup<N>/)
  docker-compose.override.yml   # optional, only for special cases (e.g. a read-only webroot)
```

The container is called `web_<STAGENAME>` and listens on `127.0.0.1:280<STAGEID>`, so the range
28000–28099 belongs to dockerweb stages; other services on the host should use a different range.
A reverse proxy (nginx) on the host terminates TLS and forwards to that port. The compose file expects an
external Docker network `dockerwebnetphp` (`docker network create dockerwebnetphp`).

A systemd template unit is a convenient way to start stages:

```ini
# /etc/systemd/system/dockerweb@.service
[Unit]
Description=dockerweb stage %i
Requires=docker.service
After=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=/home/dockerweb/%i
ExecStart=/usr/bin/docker compose up -d --remove-orphans
ExecStop=/usr/bin/docker compose down

[Install]
WantedBy=multi-user.target
```

## Configuration through the .env

All settings with their defaults are in [`rootfs/usr/share/dockerweb/env.example`](rootfs/usr/share/dockerweb/env.example),
also available as `docker run --rm ghcr.io/cpfaffinger/dockerweb:php85 dockerweb env-example`.

`DOCKERWEB_PROFILE` selects the defaults, every single variable overrides them. An empty variable (`VAR=`)
means "profile default".

| Area | prd (default) | dev |
|---|---|---|
| display errors | off | on, including startup errors |
| `memory_limit` / `max_execution_time` | 1G / 30 s | 256M / 120 s |
| OPcache | on, no timestamp validation, JIT `function` | off |
| stack traces | without arguments | with arguments (15 chars) |
| `zend.assertions` | -1 | 1 |
| `session.cookie_secure` | 1 | 0 (dev often runs over HTTP) |
| Apache workers (start/min spare/max spare/max/per child) | 3/3/8/32/1000 | 2/2/6/40/100 |
| access log | standard | with proxy IP and duration |
| LogLevel / verbose error log | warn / no | info / yes |
| deflate and expires | on | off |

The same in both profiles: `expose_php` off, sessions with `use_strict_mode` and `httponly`,
`Referrer-Policy: strict-origin-when-cross-origin`, blocked hidden files (`.env`, `.user.ini`, `.git/` …) and
leftover dumps and backups (`*.sql`, `*.bak`, `*.old`, `*~`). Disable the latter with `APACHE_DENY_SENSITIVE=0`.

`PHP_INI_EXTRA` and `APACHE_EXTRA_CONF` take any further lines (separate lines with `\n`).
`STARTUP_EPOCH_VARS=ASSET_VERSION` sets the listed variables to the start time (cache busting).
Every other variable in the `.env` is passed to the container as well and can be read with `getenv()`.

Show the effective values:

```bash
docker exec web_<stage> dockerweb config   # short: set values and important ini values
docker exec web_<stage> dockerweb env      # all variables with their effective value, usable as .env
```

`dockerweb env` also lists the optional variables without a value. Passwords are shown as `***`.

### On purpose

**OPcache without timestamp validation (prd).** With `PHP_OPCACHE_VALIDATE_TIMESTAMPS=0` PHP loads the code once
and does not look at the files again. A compromised app may overwrite its own code on disk, but the loaded
version keeps running. A code deployment therefore takes effect only after a reload:

```bash
docker exec web_<stage> apache2ctl -k graceful   # or: systemctl restart dockerweb@<stage>
```

`dockerweb restore` does that by itself. In the dev profile the OPcache is off, changes are live immediately.
Do not set it to `1` just to skip the reload after a deployment.

**Sessions in RAM.** `/var/lib/php/sessions` is a tmpfs (see `docker-compose.yml`). Sessions never touch the disk,
never end up in a backup and are gone after a container restart. Every restart, including an image update,
logs out all users of the stage. That is why updates run at night.

## Host name and mail

`STAGE_HOSTNAME` is the public host name of the stage (e.g. `www.example.com`). The image derives the mail
sender, `EHLO` and Apache's `ServerName` from it; no domain is hard-coded. If it is missing, the container
guesses it from `STAGENAME` (`_` becomes `.`) and logs a warning. That guess is wrong for host names with
hyphens, so set it.

PHP `mail()` goes through msmtp (`/usr/sbin/sendmail`). Default: the MTA on the docker host
(`host.docker.internal:25`), without TLS and authentication.

| Variable | Default | Example `STAGE_HOSTNAME=www.example.com` |
|---|---|---|
| `MAIL_DOMAIN` | host name without its first label if it has at least three labels | `example.com` |
| `MAIL_FROM` | `noreply@<MAIL_DOMAIN>` | `noreply@example.com` |
| `MAIL_HELO` | `STAGE_HOSTNAME` | `www.example.com` |

Envelope sender and `From:` header are `MAIL_FROM`, never `www-data@localhost`. If the app sets its own `From:`
header or `-f`, the app wins. `MAIL_FROM_NAME` adds a display name. The sender domain must allow the mail
server you send through (SPF, DKIM if needed).

A remote smarthost instead of the local MTA:

```ini
MAIL_RELAY_HOST=smtp.example.com
MAIL_RELAY_PORT=587
MAIL_RELAY_TLS=starttls          # 465: on
MAIL_RELAY_USER=web@example.com
MAIL_RELAY_PASSWORD=secret       # special characters as they are, no quoting needed
#MAIL_RELAY_AUTH=on              # or plain, login, cram-md5 ...
#MAIL_RELAY_TLS_CERTCHECK=on
```

With a password, `/etc/msmtprc` is readable by root and www-data only, and `dockerweb env` shows `***`.
Without TLS msmtp does not send a password with `MAIL_RELAY_AUTH=on`; the container warns on start.
Delivery errors go to the error log (`docker logs`). `MAIL_LOG=stdout` logs every mail.

## Health check

Docker checks `http://localhost/dockerweb-health` every 30 s. It is a small PHP file in the image, not the app:
it shows whether Apache and PHP answer, puts no load on the app and stays out of the access log. From outside it
is blocked (403). To include the app: `HEALTHCHECK_PATH=/` (or your own status page).

## Webroot permissions

| Variable | Default | Meaning |
|---|---|---|
| `WEBROOT_OWNER` | `33:33` | uid:gid (www-data) |
| `WEBROOT_DIR_MODE` | `770` | directories |
| `WEBROOT_FILE_MODE` | `770` | files |
| `WEBROOT_FIX_PERMS` | `off` | `start`: align in the background on container start |
| `WEBROOT_UMASK` | empty (0022) | umask for Apache/PHP, e.g. `0007` |
| `WEBROOT_MODE` | `rw` | `ro` mounts the webroot read-only: the app cannot change its own code. `save` still works; `restore`, `wipe` and `fix-perms` refuse. Takes effect on `docker compose up -d`. |

`dockerweb fix-perms` only touches entries that differ and does not follow symlinks. `restore` runs it by itself.
Files created by a cron job via `docker exec web_<stage> php …` belong to root; with
`docker exec -u www-data web_<stage> php …` they get the right owner straight away.

## Backup and restore

```bash
docker exec web_<stage> dockerweb save 1        # database dump + webroot copy as backup 1
docker exec web_<stage> dockerweb restore 1     # replace webroot, import database, reload Apache
docker exec web_<stage> dockerweb delete 1
docker exec web_<stage> dockerweb list
docker exec -it web_<stage> dockerweb wipe      # STAGE=DEV only; asks, without a terminal only with --yes
docker exec web_<stage> dockerweb fix-perms
docker exec -it web_<stage> dockerweb db        # mariadb shell on the stage database
```

The dump runs with `--single-transaction --quick --hex-blob --routines --triggers --events`. After `restore`
Apache is reloaded gracefully, which also empties the OPcache; no container restart needed.
`wipe` refuses to run unless the `.env` says `STAGE=DEV`; this cannot be switched off.

## Image tags

The [GitHub Action](.github/workflows/build.yml) builds one image per PHP series

- on every push to `main`,
- every 6 hours if `php:8.5-apache` on Docker Hub has a new digest (new PHP release or new Debian base)
  or if `apt-get upgrade` inside the published image would update a package (Debian security fixes for
  Apache, OpenSSL, Ghostscript, image libraries, ... come out between base images),
- by hand via "Run workflow".

GitHub switches off scheduled workflows in a public repository after 60 days without commits. The workflow
therefore enables itself again on every scheduled run, so the 6 hour checks keep running without commits.

It builds natively on GitHub runners for `linux/amd64` and `linux/arm64` and runs
[`test/smoke.sh`](test/smoke.sh) on both before publishing.

| Tag | Gets | Use |
|---|---|---|
| `php85` | every rebuild of PHP 8.5 (patch releases, Debian updates, changes in this repo) | default for stages |
| `latest` | the newest PHP series, also jumps from 8.5 to 8.6 | not for stages |

There are no other tags. After each build the registry keeps only the images behind these tags and deletes
everything older, so storage does not grow. The exact PHP patch version, build date and commit are labels of
the image (`docker exec web_<stage> dockerweb version`). Older images stay on a host until they are pruned,
which is what the updater uses for rollbacks.

A new PHP series (e.g. 8.6) gets its own job in the workflow and the tag `php86`; `latest` moves to it.
Stages stay on their series until `DOCKERWEB_TAG` in their `.env` is changed.

Set the tag per stage with `DOCKERWEB_TAG` in its `.env`.

## Automatic updates

The image does not update itself. A systemd timer on each docker host pulls the tag of every stage at night
and recreates only the containers whose image changed. It waits for `healthy` and rolls back to the previous image if the new one does not come up.
Stages are processed one after another; stages that are not running are skipped.

The updater lives in [`host/`](host/) in this repository, not in the image. Install or update it on a host:

```bash
curl -fsSL https://raw.githubusercontent.com/cpfaffinger/dockerweb/main/host/install.sh | bash
```

This installs `/usr/local/sbin/dockerweb-update`, `dockerweb-update.service`, `dockerweb-update.timer`
(daily 03:30 plus up to one hour random delay) and `/etc/dockerweb/update.conf.example`, then enables the timer. An existing
`/etc/dockerweb/update.conf` is kept.
To run `dockerweb-update` from your own scheduler instead (cron, a maintenance script), disable the timer with
`systemctl disable --now dockerweb-update.timer`; `install.sh` keeps that state on updates.

| Setting | Where | Default | Meaning |
|---|---|---|---|
| `MIN_AGE` | `/etc/dockerweb/update.conf` | `24h` | apply an image only when it is at least this old |
| `BASE` | `/etc/dockerweb/update.conf` | `/home/dockerweb` | directory with the stages |
| `HEALTH_TIMEOUT` | `/etc/dockerweb/update.conf` | `180` | seconds to wait for `healthy` before rolling back |
| `DOCKERWEB_AUTOUPDATE=0` | `.env` of a stage | | skip this stage |
| `DOCKERWEB_UPDATE_MIN_AGE` | `.env` of a stage | host value | per stage, e.g. `0` for a canary stage |

`MIN_AGE` makes a simple canary setup: development hosts run with `MIN_AGE=0` and get a new image the first
night, production hosts with `24h` a day later. While an image is too young, the updater keeps the local tag on
the running image, so a manual restart does not pick it up early.

By hand:

```bash
dockerweb-update --dry-run          # what would happen
dockerweb-update <stage> [...]      # only these stages
journalctl -u dockerweb-update      # log of the nightly runs
```

## Migrating a site that was built on the server

1. Move `Dockerfile`, `docker-compose.yml`, the mounted config files and old scripts into a backup directory
   (e.g. `.alt-<date>/`), keep a copy of the `.env`.
2. Move existing backups to `backups/`.
3. Add `DOCKERWEB_TAG`, `DOCKERWEB_PROFILE`, `STAGE_HOSTNAME` and the special values of the site
   (e.g. `PHP_MAX_INPUT_VARS`) to the `.env`. If the old container had a different host name, keep it with
   `CONTAINER_HOSTNAME`.
4. `docker run --rm ghcr.io/cpfaffinger/dockerweb:php85 dockerweb compose > docker-compose.yml`
5. `docker compose pull && docker compose up -d`, check `docker ps` for `healthy` and the site.

The old image stays on the host, so the way back is: copy the old files back and `docker compose up -d`.
