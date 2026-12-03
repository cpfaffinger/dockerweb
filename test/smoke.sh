#!/bin/bash
# Smoke test for a freshly built dockerweb image: starts it with the prd and dev profile, fetches
# a test page and checks extensions, .env values, security rules, mail and the tools.
set -euo pipefail
IMG=${1:?usage: smoke.sh <image>}
DIR=$(cd "$(dirname "$0")" && pwd)
fail() { echo "FAILED: $*" >&2; docker logs dw-smoke 2>&1 | tail -40 || true; exit 1; }
cleanup() { docker rm -f dw-smoke >/dev/null 2>&1 || true; }
trap cleanup EXIT

wait_http() {
  for _ in $(seq 1 30); do
    if out=$(curl -fsS "http://127.0.0.1:18080/$1" 2>/dev/null); then echo "$out"; return 0; fi
    sleep 1
  done
  return 1
}

echo "== prd with overrides"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 \
  -e PHP_MEMORY_LIMIT=512M -e PHP_OPCACHE_JIT=disable -e PHP_OPCACHE_JIT_BUFFER_SIZE=0 \
  -e PHP_MAX_INPUT_VARS=10000 -e STARTUP_EPOCH_VARS=ASSET_VERSION \
  -e 'APACHE_EXTRA_CONF=Header always set X-Dockerweb-Test "1"' \
  -v "$DIR/www:/var/www/html:ro" "$IMG" >/dev/null
out=$(wait_http index.php) || fail "test page not reachable"
echo "$out"
grep -q '^ext ok$' <<<"$out" || fail "extensions missing"
grep -q '^memory_limit 512M$' <<<"$out" || fail "PHP_MEMORY_LIMIT has no effect"
grep -q '^opcache.jit disable$' <<<"$out" || fail "PHP_OPCACHE_JIT has no effect"
grep -q '^max_input_vars 10000$' <<<"$out" || fail "PHP_MAX_INPUT_VARS has no effect"
grep -q '^display_errors 0$' <<<"$out" || grep -q '^display_errors $' <<<"$out" || fail "prd displays errors"
grep -Eq '^asset_version [0-9]{10}$' <<<"$out" || fail "STARTUP_EPOCH_VARS has no effect"
grep -q '^opcache.enable 1$' <<<"$out" || fail "OPcache not active in prd"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^x-dockerweb-test: 1' || fail "APACHE_EXTRA_CONF has no effect"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^x-content-type-options: nosniff' || fail "security headers missing"
curl -sI http://127.0.0.1:18080/.git/config | head -1 | grep -q ' 403' || fail ".git not blocked"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^server: apache\s*$' || fail "Server header reveals version/OS"
docker exec dw-smoke dockerweb config >/dev/null || fail "dockerweb config"
docker exec dw-smoke dockerweb version
docker exec dw-smoke dockerweb compose | grep -q 'ghcr.io/cpfaffinger/dockerweb' || fail "compose template missing"
docker exec dw-smoke bash -c 'command -v mariadb-dump msmtp tesseract ocrmypdf pdftk gs snmpget' >/dev/null || fail "tools missing"
docker exec dw-smoke apache2ctl -t 2>&1 | grep -q 'Syntax OK' || fail "Apache configuration"
docker exec dw-smoke apache2ctl -k graceful || fail "graceful"
sleep 2
wait_http index.php >/dev/null || fail "not reachable after graceful"

echo "== host files (updater)"
files=$(docker run --rm "$IMG" dockerweb host-files | tar -tvf -)
echo "$files"
grep -q ' usr/local/sbin/dockerweb-update$' <<<"$files" || fail "host-files: updater missing"
grep -E ' usr/local/sbin/dockerweb-update$' <<<"$files" | grep -q '^-rwxr-xr-x root/root' || fail "host-files: updater not 0755 root"
grep -q ' etc/systemd/system/dockerweb-update.timer$' <<<"$files" || fail "host-files: timer missing"
grep -q ' etc/systemd/system/dockerweb-update.service$' <<<"$files" || fail "host-files: service missing"
grep -q '^d' <<<"$files" && fail "host-files must not contain directories"

echo "== dev"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 -e DOCKERWEB_PROFILE=dev \
  -v "$DIR/www:/var/www/html:ro" "$IMG" >/dev/null
out=$(wait_http index.php) || fail "test page (dev) not reachable"
echo "$out"
grep -q '^memory_limit 256M$' <<<"$out" || fail "dev: memory_limit"
grep -q '^opcache.enable 0$' <<<"$out" || grep -q '^opcache.enable $' <<<"$out" || fail "dev: OPcache should be off"
grep -q '^display_errors 1$' <<<"$out" || fail "dev: display_errors"

echo "== webroot permissions, blocked files, wipe guard, env"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 -e STAGE=DEV \
  -e WEBROOT_FILE_MODE=660 -e MAIL_RELAY_USER=u -e MAIL_RELAY_PASSWORD=secret123 "$IMG" >/dev/null
wait_http "" >/dev/null || true
docker exec dw-smoke bash -c 'cd /var/www/html && rm -f index.html && mkdir -p sub/.git && echo "<?php echo 1;" > index.php &&
  echo X=1 > .env && echo dump > old.sql && echo x > sub/file.txt && echo y > sub/.git/config && chmod 600 sub/file.txt'
docker exec dw-smoke dockerweb fix-perms
[ "$(docker exec dw-smoke stat -c '%u:%g %a' /var/www/html/sub/file.txt)" = "33:33 660" ] || fail "fix-perms file"
[ "$(docker exec dw-smoke stat -c '%u:%g %a' /var/www/html/sub)" = "33:33 770" ] || fail "fix-perms directory"
code() { curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18080/$1"; }
[ "$(code index.php)" = 200 ] || fail "index.php after fix-perms"
[ "$(code .env)" = 403 ] || fail ".env not blocked"
[ "$(code old.sql)" = 403 ] || fail ".sql not blocked"
[ "$(code sub/.git/config)" = 403 ] || fail ".git in a sub directory not blocked"
[ "$(code sub/file.txt)" = 200 ] || fail "normal file blocked"
curl -fsSI http://127.0.0.1:18080/index.php | grep -qi '^referrer-policy: strict-origin-when-cross-origin' || fail "Referrer-Policy missing"
envout=$(docker exec dw-smoke dockerweb env)
grep -q '^PHP_MEMORY_LIMIT=1G$' <<<"$envout" || fail "env: PHP_MEMORY_LIMIT"
grep -q '^WEBROOT_FILE_MODE=660$' <<<"$envout" || fail "env: WEBROOT_FILE_MODE"
grep -q '^PHP_OPEN_BASEDIR=$' <<<"$envout" || fail "env: optional variables missing"
grep -q 'secret123' <<<"$envout" && fail "env prints the password"
docker exec dw-smoke grep -q '^auth on' /etc/msmtprc || fail "mail auth"
[ "$(docker exec dw-smoke stat -c '%U:%G %a' /etc/msmtprc)" = "root:www-data 640" ] || fail "msmtprc permissions"
docker exec dw-smoke runuser -u www-data -- cat /etc/msmtprc >/dev/null || fail "www-data cannot read msmtprc"
out=$(docker exec -e STAGE=PRD dw-smoke dockerweb wipe --yes 2>&1) && fail "wipe allowed on PRD"
grep -q 'only allowed on stages with STAGE=DEV' <<<"$out" || fail "wipe: wrong message: $out"
out=$(docker exec dw-smoke dockerweb wipe --yes 2>&1) && fail "wipe without database should fail"
grep -q 'DBNAME/DBUSER missing' <<<"$out" || fail "wipe blocked on DEV: $out"
docker exec dw-smoke test -f /var/www/html/index.php || fail "wipe deleted files despite the guard"

echo "== WEBROOT_FIX_PERMS=start"
cleanup
docker run -d --name dw-smoke -e WEBROOT_FIX_PERMS=start -e WEBROOT_UMASK=0007 "$IMG" >/dev/null
sleep 3
docker exec dw-smoke bash -c 'mkdir -p /var/www/html/a/b && touch /var/www/html/a/b/root.txt'
docker restart dw-smoke >/dev/null
sleep 4
[ "$(docker exec dw-smoke stat -c '%u:%g %a' /var/www/html/a/b/root.txt)" = "33:33 770" ] || fail "fix-perms on start had no effect"
docker logs dw-smoke 2>&1 | grep -q 'dockerweb fix-perms: webroot' || fail "fix-perms message missing in the log"
docker exec dw-smoke bash -c 'grep -q "^Umask:.*0007" /proc/$(pgrep -o apache2)/status' || fail "WEBROOT_UMASK has no effect"

echo "== health check endpoint"
cleanup
docker run -d --name dw-smoke -p 127.0.0.1:18080:80 "$IMG" >/dev/null
sleep 3
[ "$(docker exec dw-smoke curl -fsS http://localhost/dockerweb-health)" = ok ] || fail "dockerweb-health internal"
[ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/dockerweb-health)" = 403 ] || fail "dockerweb-health reachable from outside"
docker exec dw-smoke curl -fsS -o /dev/null http://localhost/dockerweb-health
sleep 1
docker logs dw-smoke 2>&1 | grep -q 'GET /dockerweb-health' && fail "health check shows up in the access log"
docker exec dw-smoke grep -q '^EnableSendfile On' /etc/apache2/conf-enabled/99-dockerweb.conf || fail "EnableSendfile"

echo "== mail: defaults and smarthost with authentication"
SINKLOG=$(mktemp); python3 "$DIR/smtpsink.py" 2525 "$SINKLOG" & SINKPID=$!
trap 'cleanup; kill $SINKPID 2>/dev/null || true' EXIT
sleep 1
sendtest() { docker run --rm --network host -e MAIL_RELAY_HOST=127.0.0.1 -e MAIL_RELAY_PORT=2525 "$@" "$IMG" bash -c \
  'dockerweb-entrypoint true && runuser -u www-data -- php -r "exit(mail(\"to@example.com\",\"Subject\",\"Text\") ? 0 : 1);"' 2>&1; }
out=$(sendtest -e STAGE_HOSTNAME=www.example.net) || fail "mail() with defaults: $out"
grep -q 'cannot log' <<<"$out" && fail "msmtp log warning: $out"
grep -q '^C: EHLO www.example.net$' "$SINKLOG" || fail "EHLO not from STAGE_HOSTNAME"
grep -q '^C: MAIL FROM:<noreply@example.net>' "$SINKLOG" || fail "envelope sender"
grep -q '^    From: noreply@example.net$' "$SINKLOG" || fail "From header"
: > "$SINKLOG"
out=$(sendtest -e STAGENAME=shop_customer_example_com) || fail "mail() without STAGE_HOSTNAME: $out"
grep -q 'STAGE_HOSTNAME not set, guessed from STAGENAME: shop.customer.example.com' <<<"$out" || fail "warning about the guessed host name missing"
grep -q '^C: MAIL FROM:<noreply@customer.example.com>' "$SINKLOG" || fail "sender from STAGENAME"
: > "$SINKLOG"
out=$(sendtest -e STAGE_HOSTNAME=my-site.com) || fail "mail() two-label host: $out"
grep -q '^C: MAIL FROM:<noreply@my-site.com>' "$SINKLOG" || fail "sender for a two-label host name"
: > "$SINKLOG"
out=$(sendtest -e MAIL_RELAY_USER=smtpuser -e 'MAIL_RELAY_PASSWORD=p w#"x \ y' -e MAIL_RELAY_AUTH=plain \
  -e MAIL_FROM=web@example.org -e 'MAIL_FROM_NAME=Test Stage') || fail "mail() with authentication: $out"
cat "$SINKLOG"
grep -qF "AUTH PLAIN user=smtpuser password='p w#\"x \\\\ y'" "$SINKLOG" || fail "authentication at the smarthost"
grep -q '^C: MAIL FROM:<web@example.org>' "$SINKLOG" || fail "MAIL_FROM"
grep -q '^    From: "\?Test Stage"\? <web@example.org>$' "$SINKLOG" || fail "MAIL_FROM_NAME"
kill $SINKPID 2>/dev/null || true

echo "== invalid profile must fail"
if docker run --rm -e DOCKERWEB_PROFILE=xyz "$IMG" true 2>/dev/null; then fail "invalid profile was accepted"; fi

echo "smoke test ok"
