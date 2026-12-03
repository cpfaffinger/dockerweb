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
- Logs auf stdout/stderr (`docker logs`), Healthcheck auf `http://localhost/dockerweb-health` (siehe unten)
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

Neu in der `.env` ist `STAGE_HOSTNAME`, der öffentliche Hostname der Stage (z. B. `www.danceplus.at`).
Daraus leitet das Image Mail-Absender, `EHLO` und Apache-`ServerName` ab, im Image steht keine Domain fest.
Fehlt die Variable, rät der Container sie aus `STAGENAME` (`_` wird zu `.`) und schreibt eine Warnung ins Log.
Das stimmt nicht, wenn der Hostname Bindestriche hat (`www_kapap_stpoelten_at`), deshalb bei der Umstellung setzen.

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

Für beide Profile gleich: `expose_php` aus, Sessions mit `use_strict_mode` und `httponly`,
`Referrer-Policy: strict-origin-when-cross-origin`, gesperrt sind versteckte Dateien (`.env`, `.user.ini`, `.git/` …)
und liegengebliebene Dumps und Sicherungen (`*.sql`, `*.bak`, `*.old`, `*~`). Abschalten mit `APACHE_DENY_SENSITIVE=0`.

### Absichtlich so

**OPcache ohne Zeitstempelprüfung (prd).** `PHP_OPCACHE_VALIDATE_TIMESTAMPS=0` sorgt dafür, dass PHP den Code
einmal lädt und danach nicht mehr auf die Dateien schaut. Eine kompromittierte App kann ihren eigenen Code zur
Laufzeit zwar auf der Platte überschreiben, ausgeführt wird aber weiter der geladene Stand. Ein Code-Deploy
wird deshalb erst nach einem Reload wirksam:

```bash
docker exec web_<stage> apache2ctl -k graceful   # oder: systemctl restart dockerweb@<stage>
```

`dockerweb restore` macht das selbst. Im dev-Profil ist der OPcache aus, dort wirken Änderungen sofort.
Nicht auf `1` stellen, nur um sich den Reload nach dem Deploy zu sparen.

**Sessions im RAM.** `/var/lib/php/sessions` ist ein tmpfs (siehe `docker-compose.yml`). Sessions liegen damit
nie auf der Platte, landen in keiner Sicherung und sind nach einem Neustart des Containers weg. Das heißt: Jeder
Neustart, auch das Update auf ein neues Image, meldet alle Benutzer der Stage ab. Updates deshalb zu ruhigen
Zeiten einspielen.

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
docker exec web_<stage> dockerweb config   # kurz: gesetzte Werte und wichtige ini-Werte
docker exec web_<stage> dockerweb env      # alle Variablen mit wirksamem Wert, als .env verwendbar
```

`dockerweb env` listet auch die optionalen Variablen ohne Wert. Passwörter erscheinen nur als `***`.

## Mail

PHP `mail()` geht über msmtp (`/usr/sbin/sendmail`). Vorgabe wie bisher: Postfix am Host
(`host.docker.internal:25`), ohne TLS und Anmeldung.

Absender: Umschlag und `From:`-Header sind `MAIL_FROM`, nicht `www-data@localhost`. Die Vorgabe wird aus
`STAGE_HOSTNAME` gebaut:

| Variable | Vorgabe | Beispiel `STAGE_HOSTNAME=www.danceplus.at` |
|---|---|---|
| `MAIL_DOMAIN` | Hostname ohne erstes Label, wenn er mindestens drei Labels hat | `danceplus.at` |
| `MAIL_FROM` | `noreply@<MAIL_DOMAIN>` | `noreply@danceplus.at` |
| `MAIL_HELO` | `STAGE_HOSTNAME` | `www.danceplus.at` |

`teststage.gleesh.net` ergibt `noreply@gleesh.net`, `ter-min.com` bleibt `noreply@ter-min.com`.
Jede der drei Variablen lässt sich einzeln setzen. Setzt die App selbst einen `From:`-Header oder `-f`, gilt der
der App. `MAIL_FROM_NAME` ergänzt einen Anzeigenamen.

Wichtig für die Zustellung: Die Absender-Domain muss den Mailserver erlauben, über den verschickt wird (SPF, bei
Bedarf DKIM am Postfix oder Smarthost). Bisher ging alles als `noreply@gleesh.net` raus. Wer für eine Domain
noch keinen SPF-Eintrag hat, setzt bei der Umstellung vorerst `MAIL_FROM=noreply@gleesh.net`.

Entfernter Smarthost statt Postfix am Host:

```ini
MAIL_RELAY_HOST=smtp.example.com
MAIL_RELAY_PORT=587
MAIL_RELAY_TLS=starttls          # 465: on
MAIL_RELAY_USER=web@example.com
MAIL_RELAY_PASSWORD=geheim       # Sonderzeichen ohne Escapes, keine Anfuehrungszeichen noetig
#MAIL_RELAY_AUTH=on              # oder plain, login, cram-md5 ...
#MAIL_RELAY_TLS_CERTCHECK=on
```

Mit Passwort ist `/etc/msmtprc` nur für root und www-data lesbar, `dockerweb env` zeigt es als `***`.
Ohne TLS schickt msmtp bei `MAIL_RELAY_AUTH=on` kein Passwort; der Container warnt dann beim Start.
Fehler beim Versand stehen im Error-Log (`docker logs`). Ein Protokoll jeder Mail gibt es mit `MAIL_LOG=stdout`.

## Healthcheck

Docker prüft alle 30 s `http://localhost/dockerweb-health`. Das ist eine kleine PHP-Datei im Image, nicht die App:
Sie zeigt, ob Apache und PHP antworten, belastet die App nicht und steht nicht im Access-Log. Von außen ist sie
gesperrt (403). Soll der Healthcheck die App mitprüfen: `HEALTHCHECK_PATH=/` (oder eine eigene Statusseite).

## Performance

Schon eingestellt: OPcache mit 256 MB und JIT (prd), `realpath_cache` 4 MB / 24 h, `EnableSendfile On` für
statische Dateien, deflate und expires (prd), kurzes KeepAlive (2 s) gegen belegte Worker, Healthcheck ohne App.

Bewusst nicht gemacht:

- Apache-Module abschalten (autoindex, negotiation, status …): spart pro Worker kaum Speicher, aber eine
  `.htaccess` mit `IndexOptions` oder `Options +MultiViews` würde dann mit 500 abbrechen.
- `opcache.enable_file_override`: `file_exists()` auf PHP-Dateien käme aus dem Cache. Kleiner Gewinn, kann
  Apps verwirren, die Dateien zur Laufzeit anlegen und löschen. Bei Bedarf über `PHP_INI_EXTRA`.
- php-fpm mit `mpm_event` statt mod_php mit prefork: der größte mögliche Schritt (weniger Speicher pro
  Verbindung, Worker getrennt von PHP), aber ein anderer Aufbau. Eigenes Thema.

Pro Stage sinnvoll: `APACHE_ALLOW_OVERRIDE=None`, wenn die App keine `.htaccess` braucht. Apache sucht dann
nicht in jedem Ordner danach.

## Rechte im Webroot

Bisher lag auf jedem Host ein `fixWebrootChmod.sh`, das alle Webroots auf `33:33` und `770` gesetzt hat.
Das macht jetzt der Container selbst, mit denselben Vorgaben:

| Variable | Vorgabe | Bedeutung |
|---|---|---|
| `WEBROOT_OWNER` | `33:33` | uid:gid (www-data) |
| `WEBROOT_DIR_MODE` | `770` | Rechte der Ordner |
| `WEBROOT_FILE_MODE` | `770` | Rechte der Dateien |
| `WEBROOT_FIX_PERMS` | `off` | `start`: beim Containerstart im Hintergrund angleichen |
| `WEBROOT_UMASK` | leer (0022) | Umask für Apache/PHP, z. B. `0007` |

`dockerweb fix-perms` fasst nur abweichende Einträge an und folgt keinen Symlinks. `restore` ruft es danach selbst auf.

Dateien, die ein Cronjob per `docker exec web_<stage> php …` anlegt, gehören root. Mit
`docker exec -u www-data web_<stage> php …` entstehen sie gleich mit dem richtigen Eigentümer.

## Sicherung und Wiederherstellung

Die bisherigen Skripte sind im Image:

```bash
docker exec web_<stage> dockerweb save 1        # statt ./save.sh 1
docker exec web_<stage> dockerweb restore 1     # statt ./restore.sh 1
docker exec web_<stage> dockerweb delete 1      # statt ./delete.sh 1
docker exec web_<stage> dockerweb list
docker exec -it web_<stage> dockerweb wipe      # nur bei STAGE=DEV; fragt nach, ohne Terminal nur mit --yes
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
