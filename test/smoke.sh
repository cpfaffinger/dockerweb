#!/bin/bash
# Rauchtest fuer ein frisch gebautes dockerweb-Image: startet es mit prd- und dev-Profil,
# ruft eine Testseite ab und prueft Erweiterungen, .env-Werte und die Werkzeuge.
set -euo pipefail
IMG=${1:?Image angeben}
DIR=$(cd "$(dirname "$0")" && pwd)
fail() { echo "FEHLER: $*" >&2; docker logs dw-smoke 2>&1 | tail -40 || true; exit 1; }
cleanup() { docker rm -f dw-smoke >/dev/null 2>&1 || true; }
trap cleanup EXIT

wait_http() {
  for _ in $(seq 1 30); do
    if out=$(curl -fsS "http://127.0.0.1:18080/$1" 2>/dev/null); then echo "$out"; return 0; fi
    sleep 1
  done
  return 1
}

echo "== prd mit Ueberschreibungen"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 \
  -e PHP_MEMORY_LIMIT=512M -e PHP_OPCACHE_JIT=disable -e PHP_OPCACHE_JIT_BUFFER_SIZE=0 \
  -e PHP_MAX_INPUT_VARS=10000 -e STARTUP_EPOCH_VARS=PASSWORDSH_ASSET_VERSION \
  -e 'APACHE_EXTRA_CONF=Header always set X-Dockerweb-Test "1"' \
  -v "$DIR/www:/var/www/html:ro" "$IMG" >/dev/null
out=$(wait_http index.php) || fail "Testseite nicht erreichbar"
echo "$out"
grep -q '^ext ok$' <<<"$out" || fail "Erweiterungen fehlen"
grep -q '^memory_limit 512M$' <<<"$out" || fail "PHP_MEMORY_LIMIT wirkt nicht"
grep -q '^opcache.jit disable$' <<<"$out" || fail "PHP_OPCACHE_JIT wirkt nicht"
grep -q '^max_input_vars 10000$' <<<"$out" || fail "PHP_MAX_INPUT_VARS wirkt nicht"
grep -q '^display_errors 0$' <<<"$out" || grep -q '^display_errors $' <<<"$out" || fail "prd zeigt Fehler an"
grep -Eq '^asset_version [0-9]{10}$' <<<"$out" || fail "STARTUP_EPOCH_VARS wirkt nicht"
grep -q '^opcache.enable 1$' <<<"$out" || fail "OPcache in prd nicht aktiv"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^x-dockerweb-test: 1' || fail "APACHE_EXTRA_CONF wirkt nicht"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^x-content-type-options: nosniff' || fail "Security-Header fehlen"
curl -sI http://127.0.0.1:18080/.git/config | head -1 | grep -q ' 403' || fail ".git nicht gesperrt"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^server: apache\s*$' || fail "Server-Header verraet Version/OS"
docker exec dw-smoke dockerweb config >/dev/null || fail "dockerweb config"
docker exec dw-smoke dockerweb version
docker exec dw-smoke dockerweb compose | grep -q 'ghcr.io/cpfaffinger/dockerweb' || fail "compose-Vorlage fehlt"
docker exec dw-smoke bash -c 'command -v mariadb-dump msmtp tesseract ocrmypdf pdftk gs snmpget' >/dev/null || fail "Werkzeuge fehlen"
docker exec dw-smoke apache2ctl -t 2>&1 | grep -q 'Syntax OK' || fail "Apache-Konfiguration"
docker exec dw-smoke apache2ctl -k graceful || fail "graceful"
sleep 2
wait_http index.php >/dev/null || fail "nach graceful nicht erreichbar"

echo "== dev"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 -e DOCKERWEB_PROFILE=dev \
  -v "$DIR/www:/var/www/html:ro" "$IMG" >/dev/null
out=$(wait_http index.php) || fail "Testseite (dev) nicht erreichbar"
echo "$out"
grep -q '^memory_limit 256M$' <<<"$out" || fail "dev: memory_limit"
grep -q '^opcache.enable 0$' <<<"$out" || grep -q '^opcache.enable $' <<<"$out" || fail "dev: OPcache sollte aus sein"
grep -q '^display_errors 1$' <<<"$out" || fail "dev: display_errors"

echo "== Webroot-Rechte, Sperren, wipe-Schutz, env"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 -e STAGE=DEV \
  -e WEBROOT_FILE_MODE=660 -e MAIL_RELAY_USER=u -e MAIL_RELAY_PASSWORD=geheim123 "$IMG" >/dev/null
wait_http "" >/dev/null || true
docker exec dw-smoke bash -c 'cd /var/www/html && rm -f index.html && mkdir -p sub/.git && echo "<?php echo 1;" > index.php &&
  echo X=1 > .env && echo dump > alt.sql && echo x > sub/datei.txt && echo y > sub/.git/config && chmod 600 sub/datei.txt'
docker exec dw-smoke dockerweb fix-perms
[ "$(docker exec dw-smoke stat -c '%u:%g %a' /var/www/html/sub/datei.txt)" = "33:33 660" ] || fail "fix-perms Datei"
[ "$(docker exec dw-smoke stat -c '%u:%g %a' /var/www/html/sub)" = "33:33 770" ] || fail "fix-perms Ordner"
code() { curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18080/$1"; }
[ "$(code index.php)" = 200 ] || fail "index.php nach fix-perms"
[ "$(code .env)" = 403 ] || fail ".env nicht gesperrt"
[ "$(code alt.sql)" = 403 ] || fail ".sql nicht gesperrt"
[ "$(code sub/.git/config)" = 403 ] || fail ".git im Unterordner nicht gesperrt"
[ "$(code sub/datei.txt)" = 200 ] || fail "normale Datei gesperrt"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^referrer-policy: strict-origin-when-cross-origin' || fail "Referrer-Policy fehlt"
docker exec dw-smoke dockerweb env > /tmp/dw-env.txt
grep -q '^PHP_MEMORY_LIMIT=1G$' /tmp/dw-env.txt || fail "env: PHP_MEMORY_LIMIT"
grep -q '^WEBROOT_FILE_MODE=660$' /tmp/dw-env.txt || fail "env: WEBROOT_FILE_MODE"
grep -q '^PHP_OPEN_BASEDIR=$' /tmp/dw-env.txt || fail "env: optionale Variablen fehlen"
grep -q 'geheim123' /tmp/dw-env.txt && fail "env gibt Passwort aus"
docker exec dw-smoke grep -q '^auth on' /etc/msmtprc || fail "Mail-Auth"
[ "$(docker exec dw-smoke stat -c '%U:%G %a' /etc/msmtprc)" = "root:www-data 640" ] || fail "msmtprc-Rechte"
docker exec dw-smoke runuser -u www-data -- cat /etc/msmtprc >/dev/null || fail "www-data kann msmtprc nicht lesen"
out=$(docker exec -e STAGE=PRD dw-smoke dockerweb wipe --yes 2>&1) && fail "wipe auf PRD erlaubt"
grep -q 'nur auf Stages mit STAGE=DEV' <<<"$out" || fail "wipe: falsche Meldung: $out"
out=$(docker exec dw-smoke dockerweb wipe --yes 2>&1) && fail "wipe ohne DB sollte scheitern"
grep -q 'DBNAME/DBUSER fehlen' <<<"$out" || fail "wipe auf DEV blockiert: $out"
docker exec dw-smoke test -f /var/www/html/index.php || fail "wipe hat trotz Sperre geloescht"

echo "== WEBROOT_FIX_PERMS=start"
cleanup
docker run -d --name dw-smoke -e WEBROOT_FIX_PERMS=start -e WEBROOT_UMASK=0007 "$IMG" >/dev/null
sleep 3
docker exec dw-smoke bash -c 'mkdir -p /var/www/html/a/b && touch /var/www/html/a/b/root.txt'
docker restart dw-smoke >/dev/null
sleep 4
[ "$(docker exec dw-smoke stat -c '%u:%g %a' /var/www/html/a/b/root.txt)" = "33:33 770" ] || fail "fix-perms beim Start hat nicht gewirkt"
docker logs dw-smoke 2>&1 | grep -q 'dockerweb fix-perms: Webroot' || fail "fix-perms-Meldung fehlt im Log"
docker exec dw-smoke bash -c 'grep -q "^Umask:.*0007" /proc/$(pgrep -o apache2)/status' || fail "WEBROOT_UMASK wirkt nicht"

echo "== Healthcheck-Endpunkt"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 "$IMG" >/dev/null
sleep 3
[ "$(docker exec dw-smoke curl -fsS http://localhost/dockerweb-health)" = ok ] || fail "dockerweb-health intern"
[ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/dockerweb-health)" = 403 ] || fail "dockerweb-health von aussen erreichbar"
docker exec dw-smoke curl -fsS -o /dev/null http://localhost/dockerweb-health
sleep 1
docker logs dw-smoke 2>&1 | grep -q 'GET /dockerweb-health' && fail "Healthcheck steht im Access-Log"
docker exec dw-smoke grep -q '^EnableSendfile On' /etc/apache2/conf-enabled/99-dockerweb.conf || fail "EnableSendfile"

echo "== Mail: Vorgabe und Smarthost mit Anmeldung"
SINKLOG=$(mktemp); python3 "$DIR/smtpsink.py" 2525 "$SINKLOG" & SINKPID=$!
trap 'cleanup; kill $SINKPID 2>/dev/null || true' EXIT
sleep 1
sendtest() { docker run --rm --network host -e MAIL_RELAY_HOST=127.0.0.1 -e MAIL_RELAY_PORT=2525 "$@" "$IMG" bash -c \
  'dockerweb-entrypoint true && runuser -u www-data -- php -r "exit(mail(\"to@example.com\",\"Betreff\",\"Text\") ? 0 : 1);"' 2>&1; }
out=$(sendtest -e STAGE_HOSTNAME=www.beispiel.at) || fail "mail() mit Vorgabe: $out"
grep -q 'cannot log' <<<"$out" && fail "msmtp-Logwarnung: $out"
grep -q '^C: EHLO www.beispiel.at$' "$SINKLOG" || fail "EHLO nicht aus STAGE_HOSTNAME"
grep -q '^C: MAIL FROM:<noreply@beispiel.at>' "$SINKLOG" || fail "Umschlag-Absender"
grep -q '^    From: noreply@beispiel.at$' "$SINKLOG" || fail "From-Header"
: > "$SINKLOG"
out=$(sendtest -e STAGENAME=shop_kunde_example_com) || fail "mail() ohne STAGE_HOSTNAME: $out"
grep -q 'STAGE_HOSTNAME fehlt, aus STAGENAME geraten: shop.kunde.example.com' <<<"$out" || fail "Warnung zum geratenen Hostnamen fehlt"
grep -q '^C: MAIL FROM:<noreply@kunde.example.com>' "$SINKLOG" || fail "Absender aus STAGENAME"
: > "$SINKLOG"
out=$(sendtest -e STAGE_HOSTNAME=ter-min.com) || fail "mail() zweistufig: $out"
grep -q '^C: MAIL FROM:<noreply@ter-min.com>' "$SINKLOG" || fail "Absender bei zweistufigem Hostnamen"
: > "$SINKLOG"
out=$(sendtest -e MAIL_RELAY_USER=smtpuser -e 'MAIL_RELAY_PASSWORD=p w#"x \ y' -e MAIL_RELAY_AUTH=plain \
  -e MAIL_FROM=web@example.org -e 'MAIL_FROM_NAME=Test Stage') || fail "mail() mit Anmeldung: $out"
cat "$SINKLOG"
grep -qF "AUTH PLAIN user=smtpuser password='p w#\"x \\\\ y'" "$SINKLOG" || fail "Anmeldung am Smarthost"
grep -q '^C: MAIL FROM:<web@example.org>' "$SINKLOG" || fail "MAIL_FROM"
grep -q '^    From: "\?Test Stage"\? <web@example.org>$' "$SINKLOG" || fail "MAIL_FROM_NAME"
kill $SINKPID 2>/dev/null || true

echo "== ungueltiges Profil muss scheitern"
if docker run --rm -e DOCKERWEB_PROFILE=xyz "$IMG" true 2>/dev/null; then fail "ungueltiges Profil wurde akzeptiert"; fi

echo "Rauchtest ok"
