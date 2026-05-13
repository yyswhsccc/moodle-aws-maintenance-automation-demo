#!/bin/bash
# >>> load /etc/moodle-notify.env >>>
[ -f /etc/moodle-notify.env ] && set -a && . /etc/moodle-notify.env && set +a
: "${EMAIL_SENDER:?set in /etc/moodle-notify.env}"
: "${EMAIL_PASSWORD:?set in /etc/moodle-notify.env}"
: "${SMTP_SERVER:=smtp.gmail.com}"
: "${SMTP_PORT:=587}"
# <<< load /etc/moodle-notify.env <<<
set -Eeuo pipefail

# ===== Config =====
MOODLEDATA_DIR="/home/ubuntu/moodledata"
BACKUP_DIR="/var/moodlebackups"           # 本地归档放这里
S3_BUCKET="demo-moodle-backup"
S3_PREFIX="moodledata"                    # S3 前缀目录
LOG="/home/ubuntu/moodledata_snapshot_backup.log"
LOCK="/tmp/moodledata_snapshot_backup.lock"
RUN_ID="$(date +%F_%H%M%S)"

# 环境
export PATH="/usr/local/bin:/usr/bin:/bin"
export AWS_SHARED_CREDENTIALS_FILE="/home/ubuntu/.aws/credentials"

# 邮件配置
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587
MAIL_TMP="/tmp/moodledata_mail_${RUN_ID}.eml"

# 归档命名
TS="$(date +%Y%m%d_%H%M%S)"
TAR_NAME="moodledata-${TS}.tar.gz"
TAR_PATH="${BACKUP_DIR}/${TAR_NAME}"
S3_URI="s3://${S3_BUCKET}/${S3_PREFIX}/${TAR_NAME}"

# 排除缓存目录，减少包体积
EXCLUDES=(
  "--exclude=${MOODLEDATA_DIR}/cache/*"
  "--exclude=${MOODLEDATA_DIR}/localcache/*"
  "--exclude=${MOODLEDATA_DIR}/temp/*"
  "--exclude=${MOODLEDATA_DIR}/sessions/*"
  "--exclude=${MOODLEDATA_DIR}/trashdir/*"
  "--exclude=${MOODLEDATA_DIR}/muc/*"
)

log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

send_mail(){
  local subject="$1"
  local body="$2"
  local attach="${3:-}"
  local boundary="====MAIL_BOUNDARY_${RUN_ID}_$$===="
  : > "$MAIL_TMP"
  {
    echo "From: \"${EMAIL_SENDER}\" <${EMAIL_SENDER}>"
    echo "To: <${EMAIL}>"
    echo "Subject: ${subject}"
    echo "MIME-Version: 1.0"
    if [[ -n "${attach}" && -s "${attach}" ]]; then
      echo "Content-Type: multipart/mixed; boundary=\"${boundary}\""
      echo
      echo "--${boundary}"
      echo "Content-Type: text/plain; charset=\"UTF-8\""
      echo
      printf "%s\n" "${body}"
      echo
      echo "--${boundary}"
      echo "Content-Type: text/plain; name=\"$(basename "$attach")\""
      echo "Content-Disposition: attachment; filename=\"$(basename "$attach")\""
      echo "Content-Transfer-Encoding: base64"
      echo
      base64 "$attach"
      echo "--${boundary}--"
    else
      echo "Content-Type: text/plain; charset=\"UTF-8\""
      echo
      printf "%s\n" "${body}"
    fi
  } >> "$MAIL_TMP"

  /usr/bin/curl --silent --show-error --ssl-reqd \
    --url "smtp://${SMTP_SERVER}:${SMTP_PORT}" \
    --user "${EMAIL_SENDER}:${EMAIL_PASS}" \
    --mail-from "${EMAIL_SENDER}" \
    --mail-rcpt "${EMAIL}" \
    --upload-file "$MAIL_TMP" >>"$LOG" 2>&1 || true

  rm -f "$MAIL_TMP" || true
}

# ===== Lock 防重入 =====
exec 9>"$LOCK"
flock -n 9 || { log "Another snapshot backup is running. Exit."; exit 0; }

# ===== Preflight =====
log "Starting moodledata snapshot backup..."
[[ -d "$MOODLEDATA_DIR" ]] || { log "ERROR: $MOODLEDATA_DIR not found."; send_mail "moodledata snapshot FAILED (${RUN_ID})" "ERROR: ${MOODLEDATA_DIR} not found." ""; exit 1; }
mkdir -p "$BACKUP_DIR"

command -v aws >/dev/null 2>&1 || { log "ERROR: aws CLI not found."; send_mail "moodledata snapshot FAILED (${RUN_ID})" "ERROR: aws CLI not found in PATH." ""; exit 2; }
command -v tar >/dev/null 2>&1 || { log "ERROR: tar not found."; send_mail "moodledata snapshot FAILED (${RUN_ID})" "ERROR: tar not found in PATH." ""; exit 3; }

# ===== 打包（用 sudo 避免权限问题）=====
log "Creating archive: $TAR_PATH"
sudo tar -czf "$TAR_PATH" -C "$(dirname "$MOODLEDATA_DIR")" "${EXCLUDES[@]}" "$(basename "$MOODLEDATA_DIR")"

# 打包产物改回 ubuntu 所有权，方便你后续清理
sudo chown ubuntu:ubuntu "$TAR_PATH" || true

if [[ ! -s "$TAR_PATH" ]]; then
  log "ERROR: Archive not created or empty: $TAR_PATH"
  send_mail "moodledata snapshot FAILED (${RUN_ID})" "ERROR: Archive not created or empty: ${TAR_PATH}" ""
  exit 4
fi

TAR_BYTES=$(stat -c%s "$TAR_PATH")
TAR_GB=$(awk -v b="$TAR_BYTES" 'BEGIN{printf "%.2f", b/1073741824}')
log "Archive created: ${TAR_PATH} (${TAR_GB} GB)"

# ===== 上传到 S3 =====
log "Uploading to S3: ${S3_URI}"
if aws s3 cp "$TAR_PATH" "$S3_URI"; then
  S3_OK=1
  log "S3 upload completed."
else
  S3_OK=0
  log "ERROR: S3 upload failed."
fi

# ===== 邮件汇总 =====
if [[ "$S3_OK" -eq 1 ]]; then
  STATUS="OK"
  BODY="Moodledata snapshot completed successfully.

- Time: $(date '+%F %T')
- Host: $(hostname)
- Source: ${MOODLEDATA_DIR}
- Local archive: ${TAR_PATH}
- Size: ${TAR_BYTES} bytes (${TAR_GB} GB)
- S3: ${S3_URI}
"
else
  STATUS="FAILED"
  BODY="Moodledata snapshot FAILED during S3 upload.

- Time: $(date '+%F %T')
- Host: $(hostname)
- Source: ${MOODLEDATA_DIR}
- Local archive: ${TAR_PATH}
- Size: ${TAR_BYTES} bytes (${TAR_GB} GB)
- S3 (target): ${S3_URI}

Please check ${LOG} for details."
fi

send_mail "moodledata snapshot ${STATUS} (${RUN_ID})" "$BODY" ""
log "Snapshot backup finished."
