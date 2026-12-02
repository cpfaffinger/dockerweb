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

echo "== ungueltiges Profil muss scheitern"
if docker run --rm -e DOCKERWEB_PROFILE=xyz "$IMG" true 2>/dev/null; then fail "ungueltiges Profil wurde akzeptiert"; fi

echo "Rauchtest ok"
