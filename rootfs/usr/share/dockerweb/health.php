<?php
// Healthcheck von dockerweb: prueft Apache und PHP, nicht die App (dafuer HEALTHCHECK_PATH=/ setzen).
header("Cache-Control: no-store");
echo "ok\n";
