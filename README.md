# dockerweb

PHP 8.5 mit Apache (mod_php, prefork) als fertig gebautes Image für die PulseOne-Stages.
Es ersetzt das bisherige Schema, bei dem jede Stage ihr eigenes Image am Server gebaut und
`php.ini`, Apache-Override sowie `save.sh`/`restore.sh` als Dateien im Stage-Ordner hatte.

```
ghcr.io/cpfaffinger/dockerweb:8.5      # immer das aktuelle Image für PHP 8.5
```

Das Image ist öffentlich und enthält keine Geheimnisse. Zugangsdaten stehen weiter in der `.env` der Stage.

## Was im Image steckt

- Basis `php:8.5-apache` (Debian), Systempakete aktualisiert
- PHP-Erweiterungen: bcmath, bz2, exif, ffi, gd (freetype, jpeg, webp, xpm, avif), gettext, intl,
  mysqli, pdo_mysql, pdo_pgsql, pgsql, snmp, soap, sockets, zip, dazu aus der Basis curl,
  mbstring, iconv, simplexml, fileinfo und OPcache. Das ist die Vereinigung aus der bisherigen
  prd- und dev-Vorlage.
- Werkzeuge: mariadb-client, msmtp (Mail-Relay), Ghostscript, pdftk, poppler, tesseract (deu, eng),
  ocrmypdf, unpaper, img2pdf, snmp
- Basis-`php.ini` aus `_template_php85_prd`
- Apache-Konfiguration: Echte Client-IP hinter nginx und Cloudflare (mod_remoteip), Security-Header,
  Sperre für `.git`/`.svn`/`.idea`/`composer*`, deflate, expires
- Logs auf stdout/stderr (`docker logs`), Healthcheck auf `http://localhost/`
- Werkzeug `dockerweb` für Sicherung, Wiederherstellung und Diagnose

## Stage-Ordner

```
/home/dockerweb/<stage>/
  docker-compose.yml   # für alle Stages gleich: docker run --rm ghcr.io/cpfaffinger/dockerweb:8.5 dockerweb compose
  .env                 # alles Stage-Spezifische
  webroot/             # -> /var/www/html (33:33)
  backups/             # -> /var/www/backups (backup<N>.sql, webroot.backup<N>/)
```

Die Unit `dockerweb@<stage>.service` bleibt unverändert, ebenso Port `280<STAGEID>`, der Containername
`web_<STAGENAME>` und die Crons (`docker exec web_<stage> …`).

Es gibt kein `Dockerfile`, kein `config/` und keine `*.sh` mehr im Stage-Ordner.

## Einstellungen über die .env

Alle Einstellungen mit Vorgaben stehen in [`rootfs/usr/share/dockerweb/env.example`](rootfs/usr/share/dockerweb/env.example),
am Server auch über `docker run --rm ghcr.io/cpfaffinger/dockerweb:8.5 dockerweb env-example`.

`DOCKERWEB_PROFILE` wählt die Vorgaben. Jede Einzelvariable überschreibt sie. Eine leere Variable (`VAR=`)
bedeutet „Vorgabe des Profils“.

| Bereich | prd (Vorgabe) | dev |
|---|---|---|
| Fehler anzeigen | aus | an, mit Startfehlern |
| `memory_limit` / `max_execution_time` | 1G / 30 s | 256M / 120 s |
| OPcache | an, keine Zeitstempelprüfung, JIT `function` | aus |
| Stacktraces | ohne Argumente | mit Argumenten (15 Zeichen) |
| `zend.assertions` | -1 | 1 |
| `session.cookie_secure` | 1 | 0 (dev läuft über HTTP) |
| Apache-Worker (Start/MinSpare/MaxSpare/Max/PerChild) | 3/3/8/32/1000 | 2/2/6/40/100 |
| Access-Log | Standard | mit Proxy-IP und Dauer |
| LogLevel / ausführliches Error-Log | warn / nein | info / ja |
| deflate und expires | an | aus |

Bisherige Sonderfälle als `.env`-Zeilen:

| Stage | bisher | jetzt |
|---|---|---|
| gvt.gleesh.net (oracle0) | `php.ini`: `opcache.jit=disable`, `jit_buffer_size=0` | `PHP_OPCACHE_JIT=disable` und `PHP_OPCACHE_JIT_BUFFER_SIZE=0` |
| www.danceplus.at (cweb3) | `php.ini`: `max_input_vars = 10000` | `PHP_MAX_INPUT_VARS=10000` |
| www.password.sh (oracle0) | eigenes `command:` mit `PASSWORDSH_ASSET_VERSION=$(date +%s)` | `STARTUP_EPOCH_VARS=PASSWORDSH_ASSET_VERSION`, dazu `SHM_SIZE=256m`, `MEM_LIMIT=0` |
| CDN-/static-Stages | zusätzliche `environment:`-Zeilen in der Compose-Datei | stehen schon in der `.env`, die jetzt ganz in den Container geht |
| dev1 | eigene Vorlage `_template_php85_dev` | `DOCKERWEB_PROFILE=dev`, `MEM_LIMIT=0`, `SHM_SIZE=256m` |

Mit `PHP_INI_EXTRA` und `APACHE_EXTRA_CONF` lassen sich beliebige weitere Zeilen setzen (Zeilen mit `\n` trennen).

Wirksame Werte anzeigen:

```bash
docker exec web_<stage> dockerweb config
```

## Sicherung und Wiederherstellung

Die bisherigen Skripte sind im Image:

```bash
docker exec web_<stage> dockerweb save 1        # statt ./save.sh 1
docker exec web_<stage> dockerweb restore 1     # statt ./restore.sh 1
docker exec web_<stage> dockerweb delete 1      # statt ./delete.sh 1
docker exec web_<stage> dockerweb list
docker exec -it web_<stage> dockerweb wipe      # fragt nach, ohne Terminal nur mit --yes
docker exec web_<stage> dockerweb fix-perms     # statt fixWebrootChmod.sh
docker exec -it web_<stage> dockerweb db        # mariadb-Shell auf die Stage-DB
```

Der Dump läuft mit `--single-transaction --quick --hex-blob --routines --triggers --events`.
`restore` lädt Apache danach per graceful neu, damit ist der OPcache leer. Ein Neustart des Containers ist nicht nötig.

## Updates

Die GitHub Action [`build.yml`](.github/workflows/build.yml) baut das Image

- bei jedem Push auf `main`,
- alle 6 Stunden, wenn `php:8.5-apache` auf Docker Hub einen neuen Digest hat (neue PHP-Version
  oder neues Debian-Basis-Image),
- von Hand über „Run workflow“.

Gebaut wird nativ auf GitHub-Runnern für `linux/amd64` (cweb3, host0, …) und `linux/arm64` (oracle0–2).
Vor der Veröffentlichung läuft auf beiden Architekturen [`test/smoke.sh`](test/smoke.sh).

Tags:

| Tag | Bedeutung |
|---|---|
| `8.5`, `latest` | neuester Build |
| `8.5.X` | neuester Build dieser PHP-Version |
| `8.5.X-JJJJMMTT` | fester Build, zum Festnageln einer Stage |
| `sha-<commit>` | Build eines bestimmten Commits |

Am Server holt eine Stage ein neues Image mit

```bash
cd /home/dockerweb/<stage> && docker compose pull && docker compose up -d
```

## Umstellung einer bestehenden Stage

```bash
cd /home/dockerweb/<stage>
mkdir -p .alt-$(date +%Y%m%d) backups
mv Dockerfile docker-compose.yml config *.sh .config-* .isphp85 .alt-$(date +%Y%m%d)/
mv webroot.backup* backup*.sql backups/ 2>/dev/null || true
docker run --rm ghcr.io/cpfaffinger/dockerweb:8.5 dockerweb compose > docker-compose.yml
# .env ergänzen: DOCKERWEB_PROFILE, Sonderfälle aus config/php.ini bzw. alter Compose-Datei
systemctl restart dockerweb@<stage>
docker exec web_<stage> dockerweb config
```

Zurück: neue `docker-compose.yml` löschen, Dateien aus `.alt-*` zurückschieben, `systemctl restart dockerweb@<stage>`.
Das alte lokale Image `dockerweb85:1` bleibt dafür bis zum Abschluss der Umstellung am Server.

## Lokal bauen

```bash
docker build -t dockerweb:test .
test/smoke.sh dockerweb:test
```
