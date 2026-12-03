<?php
// dockerweb health check: checks Apache and PHP, not the app (set HEALTHCHECK_PATH=/ for that).
header("Cache-Control: no-store");
echo "ok
";
