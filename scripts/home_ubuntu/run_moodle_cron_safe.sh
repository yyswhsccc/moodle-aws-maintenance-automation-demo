#!/bin/bash
set -euo pipefail

LOG="/var/www/html/moodle/cron.log"
LOCK="/tmp/moodle_cron.lock"
PHP="/usr/bin/php"
CRON_PHP="/var/www/html/moodle/admin/cli/cron.php"
MYSQLADMIN="/usr/bin/mysqladmin"

log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

# 单实例
exec 9>"$LOCK"
flock -n 9 || { log "Another cron is running. Skip."; exit 0; }

# 等待 MySQL 就绪（最多 60 秒）
for i in {1..30}; do
  if $MYSQLADMIN ping >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

if ! $MYSQLADMIN ping >/dev/null 2>&1; then
  log "MySQL not ready after wait. Skip this run."
  exit 0
fi

# 跑 cron
log "Running Moodle cron..."
$PHP "$CRON_PHP" >> "$LOG" 2>&1 || true
log "Moodle cron finished."

