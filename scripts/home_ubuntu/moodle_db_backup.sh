#!/bin/bash
set -Eeuo pipefail

MOODLE_CONFIG="/var/www/html/moodle/config.php"
BACKUP_DIR="/var/moodlebackups/db"
S3_URI="s3://demo-moodle-backup/db"
LOG="/home/ubuntu/moodle_db_backup.log"
LOCK="/tmp/moodle_db_backup.lock"
TS="$(date +%Y%m%d_%H%M%S)"

export AWS_SHARED_CREDENTIALS_FILE="/home/ubuntu/.aws/credentials"
export AWS_RETRY_MODE=standard
export AWS_MAX_ATTEMPTS=10
export AWS_REGION=ca-central-1
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

exec 9>"$LOCK"
flock -n 9 || { log "Another DB backup is running. Exit."; exit 0; }

[[ -f "$MOODLE_CONFIG" ]] || { log "ERROR: $MOODLE_CONFIG not found"; exit 1; }
command -v aws >/dev/null || { log "ERROR: aws not found"; exit 2; }
command -v gzip >/dev/null || { log "ERROR: gzip not found"; exit 3; }

DB_NAME="$(sudo php -r 'define("CLI_SCRIPT", true); require "/var/www/html/moodle/config.php"; echo $CFG->dbname;')"
[[ -n "$DB_NAME" ]] || { log "ERROR: DB_NAME empty"; exit 4; }

mkdir -p "$BACKUP_DIR"
OUT="${BACKUP_DIR}/db-${TS}.sql.gz"

log "Backing up database ${DB_NAME} to ${OUT}"
sudo mysqldump --single-transaction --quick -u root "$DB_NAME" | gzip -1 > "$OUT"

[[ -s "$OUT" ]] || { log "ERROR: dump file empty"; rm -f "$OUT"; exit 5; }
gzip -t "$OUT"

log "Uploading to ${S3_URI}/$(basename "$OUT")"
aws s3 cp "$OUT" "${S3_URI}/$(basename "$OUT")"

SIZE_MB="$(awk -v b="$(stat -c%s "$OUT")" 'BEGIN{printf "%.1f", b/1048576}')"
log "DB backup finished successfully (${SIZE_MB} MB)"

log "S3 upload OK, deleting local file $OUT"
rm -f "$OUT"
