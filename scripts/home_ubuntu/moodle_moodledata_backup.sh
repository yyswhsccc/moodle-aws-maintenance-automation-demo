#!/bin/bash
set -Eeuo pipefail

MOODLE_CONFIG="/var/www/html/moodle/config.php"
BACKUP_DIR="/var/moodlebackups/moodledata"
S3_URI="s3://demo-moodle-backup/moodledata"
LOG="/home/ubuntu/moodle_moodledata_backup.log"
LOCK="/tmp/moodle_moodledata_backup.lock"
TS="$(date +%Y%m%d_%H%M%S)"

export AWS_SHARED_CREDENTIALS_FILE="/home/ubuntu/.aws/credentials"
export AWS_RETRY_MODE=standard
export AWS_MAX_ATTEMPTS=10
export AWS_REGION=ca-central-1
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

exec 9>"$LOCK"
flock -n 9 || { log "Another moodledata backup is running. Exit."; exit 0; }

[[ -f "$MOODLE_CONFIG" ]] || { log "ERROR: $MOODLE_CONFIG not found"; exit 1; }
command -v aws >/dev/null || { log "ERROR: aws not found"; exit 2; }
command -v tar >/dev/null || { log "ERROR: tar not found"; exit 3; }

DATAROOT="$(sudo php -r 'define("CLI_SCRIPT", true); require "/var/www/html/moodle/config.php"; echo $CFG->dataroot;')"
[[ -n "$DATAROOT" ]] || { log "ERROR: DATAROOT empty"; exit 4; }
[[ -d "$DATAROOT" ]] || { log "ERROR: DATAROOT $DATAROOT not found"; exit 5; }

mkdir -p "$BACKUP_DIR"
OUT="${BACKUP_DIR}/moodledata-${TS}.tar.gz"

log "Backing up moodledata from ${DATAROOT} to ${OUT}"
sudo tar -czf "$OUT" \
  --warning=no-file-changed \
  --ignore-failed-read \
  --exclude='./cache' \
  --exclude='./localcache' \
  --exclude='./sessions' \
  --exclude='./temp' \
  --exclude='./trashdir' \
  -C "$DATAROOT" .

[[ -s "$OUT" ]] || { log "ERROR: archive empty or not created"; rm -f "$OUT"; exit 6; }

gzip -t "$OUT"

log "Uploading to ${S3_URI}/$(basename "$OUT")"
aws s3 cp "$OUT" "${S3_URI}/$(basename "$OUT")"

SIZE_GB="$(awk -v b="$(stat -c%s "$OUT")" 'BEGIN{printf "%.2f", b/1073741824}')"
log "Moodledata backup finished successfully (${SIZE_GB} GB)"

log "S3 upload OK, deleting local file $OUT"
rm -f "$OUT"
