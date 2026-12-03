# dockerweb – PHP 8.5 + Apache (mod_php, prefork) als fertig gebautes Image.
#
# Alles, was frueher pro Stage als Datei gemountet wurde (php.ini, Apache-Override,
# save/restore/wipe/delete), steckt jetzt im Image. Eingestellt wird ueber
# Umgebungsvariablen aus der .env der Stage, siehe README.md.
#
# BASE_IMAGE wird von der GitHub Action auf den exakten Digest von php:8.5-apache
# gesetzt, damit jedes Image genau einem Basis-Image zugeordnet werden kann.
ARG BASE_IMAGE=php:8.5-apache
FROM ${BASE_IMAGE}

ARG BASE_DIGEST=unknown
LABEL org.opencontainers.image.title="dockerweb" \
      org.opencontainers.image.description="PHP 8.5 + Apache fuer PulseOne-Stages, per .env konfigurierbar" \
      org.opencontainers.image.source="https://github.com/cpfaffinger/dockerweb" \
      org.opencontainers.image.base.name="docker.io/library/php:8.5-apache" \
      org.opencontainers.image.base.digest="${BASE_DIGEST}"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Systempakete: Laufzeit-Werkzeuge der Apps (OCR/PDF, SNMP, Mail-Relay, DB-Client)
# und die -dev-Pakete fuer die PHP-Erweiterungen.
RUN export DEBIAN_FRONTEND=noninteractive && \
    apt-get update && \
    apt-get upgrade -y && \
    apt-get install -y --no-install-recommends \
      mariadb-client msmtp msmtp-mta mailutils inetutils-ping net-tools telnet curl ca-certificates tzdata \
      libxml2-dev libffi-dev libpq-dev libzip-dev libicu-dev libbz2-dev \
      libsnmp-dev snmp \
      libfreetype6-dev libxpm-dev libavif-dev libjpeg62-turbo-dev libpng-dev libwebp-dev \
      liblockfile-bin liblockfile1 libwrap0 lockfile-progs procmail \
      libsasl2-2 libsasl2-modules sasl2-bin \
      ghostscript pdftk poppler-utils tesseract-ocr-deu tesseract-ocr-eng ocrmypdf unpaper img2pdf && \
    rm -rf /var/lib/apt/lists/*

# GD mit allen Formaten
RUN docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp --with-xpm --with-avif

# Vereinigung aus prd- und dev-Vorlage. mbstring, curl, fileinfo, filter, iconv,
# simplexml und opcache sind im Basis-Image schon enthalten.
RUN docker-php-ext-install -j"$(nproc)" \
      bcmath bz2 exif ffi gd gettext intl mysqli pdo_mysql pdo_pgsql pgsql snmp soap sockets zip

# Build bricht ab, wenn eine Erweiterung fehlt.
RUN for ext in bcmath bz2 curl exif ffi gd gettext iconv intl mbstring mysqli pdo_mysql pdo_pgsql pgsql \
               simplexml snmp soap sockets zip "Zend OPcache"; do \
      php -m | grep -qix "$ext" || { echo "PHP-Erweiterung fehlt: $ext" >&2; exit 1; }; \
    done

# SNMP: keine MIBs automatisch laden (weniger Parser-Angriffsflaeche, schneller Start).
RUN mkdir -p /etc/snmp && printf 'mibs :\n' > /etc/snmp/snmp.conf

# Apache-Module, Logs auf stdout/stderr, Session-Verzeichnis
# security.conf von Debian wird alphabetisch NACH 99-*.conf geladen und setzt ServerTokens OS
# und ServerSignature On zurueck; die Werte stehen jetzt in 99-dockerweb.conf.
RUN a2enmod remoteip rewrite headers deflate expires && \
    a2disconf security && \
    ln -sf /dev/stdout /var/log/apache2/access.log && \
    ln -sf /dev/stderr /var/log/apache2/error.log && \
    ln -sf /dev/stdout /var/log/apache2/other_vhosts_access.log && \
    mkdir -p /var/lib/php/sessions /var/www/backups && \
    chmod 1777 /var/lib/php/sessions && \
    sed -i -E 's#^(\s*CustomLog .*access\.log combined)\s*$#\1 env=!dockerweb_nolog#' /etc/apache2/sites-available/000-default.conf && \
    grep -q 'env=!dockerweb_nolog' /etc/apache2/sites-available/000-default.conf

COPY rootfs/ /
RUN chmod 0755 /usr/local/bin/dockerweb /usr/local/bin/dockerweb-entrypoint && \
    /usr/local/bin/dockerweb-entrypoint --render-only && \
    apache2ctl -t && \
    DOCKERWEB_PROFILE=dev /usr/local/bin/dockerweb-entrypoint --render-only && \
    apache2ctl -t && \
    /usr/local/bin/dockerweb-entrypoint --render-only

ARG IMAGE_VERSION=lokal
ARG BUILD_DATE=unbekannt
RUN echo "dockerweb ${IMAGE_VERSION}, PHP $(php -r 'echo PHP_VERSION;'), Basis php:8.5-apache@${BASE_DIGEST}, gebaut ${BUILD_DATE}" \
      > /usr/share/dockerweb/build-info

ENV DOCKERWEB_PROFILE=prd \
    TZ=Europe/Vienna

EXPOSE 80
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s --retries=3 \
  CMD curl -fsS -o /dev/null "http://localhost${HEALTHCHECK_PATH:-/dockerweb-health}" || exit 1

ENTRYPOINT ["/usr/local/bin/dockerweb-entrypoint"]
CMD ["apache2-foreground"]
