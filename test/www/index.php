<?php
header('Content-Type: text/plain');
$need = ['bcmath', 'bz2', 'curl', 'exif', 'ffi', 'gd', 'gettext', 'iconv', 'intl', 'mbstring', 'mysqli',
         'pdo_mysql', 'pdo_pgsql', 'pgsql', 'SimpleXML', 'snmp', 'soap', 'sockets', 'zip', 'Zend OPcache'];
$missing = array_filter($need, fn($e) => !extension_loaded($e));
echo $missing ? 'ext missing ' . implode(',', $missing) : 'ext ok', "\n";
echo 'php ', PHP_VERSION, "\n";
foreach (['memory_limit', 'max_input_vars', 'display_errors', 'opcache.jit', 'date.timezone', 'session.cookie_secure'] as $k) {
    echo $k, ' ', ini_get($k), "\n";
}
$st = function_exists('opcache_get_status') ? opcache_get_status(false) : false;
echo 'opcache.enable ', ($st && $st['opcache_enabled']) ? '1' : '0', "\n";
echo 'asset_version ', getenv('PASSWORDSH_ASSET_VERSION') ?: '', "\n";
$gd = gd_info();
echo 'gd avif ', !empty($gd['AVIF Support']) ? 'ja' : 'nein', ', webp ', !empty($gd['WebP Support']) ? 'ja' : 'nein', "\n";
