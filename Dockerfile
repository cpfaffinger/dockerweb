# dockerweb - PHP + Apache (mod_php, prefork) as a prebuilt image, one build per PHP series.
#
# Everything that used to be mounted per site as a file (php.ini, Apache overrides, backup
# scripts) is part of the image. Configuration happens through environment variables from
# the .env of the stage, see README.md.
#
# The GitHub Action sets BASE_IMAGE to the exact digest of php:<series>-apache, so every image can
# be traced back to exactly one base image.
ARG PHP_SERIES=8.5
ARG BASE_IMAGE=php:${PHP_SERIES}-apache
FROM ${BASE_IMAGE}

ARG PHP_SERIES
ARG BASE_DIGEST=unknown
LABEL org.opencontainers.image.title="dockerweb" \
      org.opencontainers.image.description="PHP ${PHP_SERIES} + Apache, multi-arch, configured entirely through a .env file" \
      org.opencontainers.image.source="https://github.com/cpfaffinger/dockerweb" \
      org.opencontainers.image.base.name="docker.io/library/php:${PHP_SERIES}-apache" \
      org.opencontainers.image.base.digest="${BASE_DIGEST}"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Hash of the Debian package versions this build should end up with (set by the GitHub Action).
# A new value invalidates the build cache from here on, so the apt-get below really fetches the
# updates instead of reusing the cached layer of an older build on the same base image.
ARG PACKAGES_STATE=unknown

# System packages: runtime tools for the apps (OCR/PDF, SNMP, mail relay, database client)
# and the -dev packages for the PHP extensions.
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

# GD with all formats
RUN docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp --with-xpm --with-avif

# mbstring, curl, fileinfo, filter, iconv, simplexml and opcache are part of the base image.
RUN docker-php-ext-install -j"$(nproc)" \
      bcmath bz2 exif ffi gd gettext intl mysqli pdo_mysql pdo_pgsql pgsql snmp soap sockets zip

# The build fails if an extension is missing.
RUN for ext in bcmath bz2 curl exif ffi gd gettext iconv intl mbstring mysqli pdo_mysql pdo_pgsql pgsql \
               simplexml snmp soap sockets zip "Zend OPcache"; do \
      php -m | grep -qix "$ext" || { echo "PHP extension missing: $ext" >&2; exit 1; }; \
    done

# SNMP: do not load MIBs automatically (less parser attack surface, faster start).
RUN mkdir -p /etc/snmp && printf 'mibs :\n' > /etc/snmp/snmp.conf

# Apache modules, logs to stdout/stderr, session directory, health check not in the access log.
# Debian's security.conf is loaded alphabetically AFTER 99-*.conf and resets ServerTokens OS and
# ServerSignature On; those values now live in 99-dockerweb.conf.
RUN a2enmod remoteip rewrite headers deflate expires && \
    a2disconf security && \
    ln -sf /dev/stdout /var/log/apache2/access.log && \
    ln -sf /dev/stderr /var/log/apache2/error.log && \
    ln -sf /dev/stdout /var/log/apache2/other_vhosts_access.log && \
    mkdir -p /var/lib/php/sessions /var/www/backups && \
    chmod 1777 /var/lib/php/sessions && \
    sed -i -E 's#^(\s*CustomLog .*access\.log combined)\s*$#\1 env=!dockerweb_nolog#' /etc/apache2/sites-available/000-default.conf && \
    grep -q 'env=!dockerweb_nolog' /etc/apache2/sites-available/000-default.conf

# The compose and .env templates default to the rolling tag of this series (php85 for 8.5).
COPY rootfs/ /
RUN chmod 0755 /usr/local/bin/dockerweb /usr/local/bin/dockerweb-entrypoint && \
    sed -i "s/@SERIES_TAG@/php${PHP_SERIES//./}/g" /usr/share/dockerweb/docker-compose.yml /usr/share/dockerweb/env.example && \
    ! grep -q '@SERIES_TAG@' /usr/share/dockerweb/docker-compose.yml /usr/share/dockerweb/env.example && \
    /usr/local/bin/dockerweb-entrypoint --render-only && \
    apache2ctl -t && \
    DOCKERWEB_PROFILE=dev /usr/local/bin/dockerweb-entrypoint --render-only && \
    apache2ctl -t && \
    /usr/local/bin/dockerweb-entrypoint --render-only

ARG IMAGE_VERSION=local
ARG BUILD_DATE=unknown
RUN echo "dockerweb ${IMAGE_VERSION}, PHP $(php -r 'echo PHP_VERSION;'), base php:${PHP_SERIES}-apache@${BASE_DIGEST}, built ${BUILD_DATE}" \
      > /usr/share/dockerweb/build-info

ENV DOCKERWEB_PROFILE=prd \
    TZ=Europe/Vienna

EXPOSE 80
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s --retries=3 \
  CMD curl -fsS -o /dev/null "http://localhost${HEALTHCHECK_PATH:-/dockerweb-health}" || exit 1

ENTRYPOINT ["/usr/local/bin/dockerweb-entrypoint"]
CMD ["apache2-foreground"]
