#!/bin/bash
# >>> load /etc/moodle-notify.env >>>
[ -f /etc/moodle-notify.env ] && set -a && . /etc/moodle-notify.env && set +a
: "${EMAIL_SENDER:?set in /etc/moodle-notify.env}"
: "${EMAIL_PASSWORD:?set in /etc/moodle-notify.env}"
: "${SMTP_SERVER:=smtp.gmail.com}"
: "${SMTP_PORT:=587}"
# <<< load /etc/moodle-notify.env <<<

# 不使用 -e 以便失败时也能发送汇总邮件
set -u
echo "[$(date)] Starting Moodle file backups..."

BACKUP_DIR="/var/moodlebackups"
S3_BUCKET="demo-moodle-backup"

TODAY=$(date +%Y-%m-%d)
RUN_ID="$(date +%F_%H%M%S)"
DAY_DIR="$BACKUP_DIR/$TODAY"
TAR_NAME="backup-$TODAY.tar.gz"
TAR_PATH="$BACKUP_DIR/$TAR_NAME"

# ===== Email Config (Gmail SMTP) =====
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587

MAIL_TMP="/tmp/backup_mail_${RUN_ID}.eml"

send_mail() {
  local subject="$1"
  local body="$2"
  local attach_path="${3:-}"

  local boundary="====MAIL_BOUNDARY_${RUN_ID}_$$===="
  : > "$MAIL_TMP"

  {
    echo "From: \"$EMAIL_SENDER\" <$EMAIL_SENDER>"
    echo "To: <$EMAIL>"
    echo "Subject: $subject"
    echo "MIME-Version: 1.0"
    if [[ -n "${attach_path:-}" && -s "${attach_path}" ]]; then
      echo "Content-Type: multipart/mixed; boundary=\"$boundary\""
      echo
      echo "--$boundary"
      echo "Content-Type: text/plain; charset=\"UTF-8\""
      echo
      printf "%s\n" "$body"
      echo
      echo "--$boundary"
      echo "Content-Type: text/plain; name=\"$(basename "$attach_path")\""
      echo "Content-Disposition: attachment; filename=\"$(basename "$attach_path")\""
      echo "Content-Transfer-Encoding: base64"
      echo
      base64 "$attach_path"
      echo "--$boundary--"
    else
      echo "Content-Type: text/plain; charset=\"UTF-8\""
      echo
      printf "%s\n" "$body"
    fi
  } >> "$MAIL_TMP"

  curl --silent --show-error --ssl-reqd \
    --url "smtp://${SMTP_SERVER}:${SMTP_PORT}" \
    --user "${EMAIL_SENDER}:${EMAIL_PASS}" \
    --mail-from "${EMAIL_SENDER}" \
    --mail-rcpt "${EMAIL}" \
    --upload-file "$MAIL_TMP" || true

  rm -f "$MAIL_TMP" || true
}

# ===== 生成“今日待备份清单”并移动到日期目录 =====
echo "[$(date)] Creating directory for today's backups: $DAY_DIR"
mkdir -p "$DAY_DIR"

CANDIDATES="/home/ubuntu/backup_candidates_${TODAY}_${RUN_ID}.txt"
echo "[$(date)] Scanning .mbz files generated today..."
# 记录：时间\t字节\t完整路径
find "$BACKUP_DIR" -maxdepth 1 -type f -name "*.mbz" \
  \( -newermt "$TODAY" -o -name "*$(date +%Y%m%d)*" \) \
  -printf "%TY-%Tm-%Td %TH:%TM:%S\t%s\t%p\n" \
  | sort -r > "$CANDIDATES"

CAND_COUNT=$(wc -l < "$CANDIDATES" 2>/dev/null || echo 0)
CAND_BYTES=$(awk -F'\t' '{s+=$2} END{print s+0}' "$CANDIDATES" 2>/dev/null || echo 0)

echo "[$(date)] Moving $CAND_COUNT file(s) to $DAY_DIR"
if [[ "$CAND_COUNT" -gt 0 ]]; then
  awk -F'\t' '{print $3}' "$CANDIDATES" | while IFS= read -r f; do
    [[ -n "$f" && -e "$f" ]] && mv -f -- "$f" "$DAY_DIR"/
  done
else
  echo "[$(date)] No new .mbz files found for today."
fi

# ===== 打包当天目录 =====
PACK_OK=0
echo "[$(date)] Packing directory $DAY_DIR to $TAR_PATH"
tar -czf "$TAR_PATH" -C "$BACKUP_DIR" "$TODAY" && PACK_OK=1

TAR_BYTES=0
if [[ -f "$TAR_PATH" ]]; then
  TAR_BYTES=$(stat -c%s "$TAR_PATH" 2>/dev/null || echo 0)
fi

if [[ $PACK_OK -eq 1 ]]; then
  echo "[$(date)] Directory packed successfully."
else
  echo "[$(date)] ❌ Failed to pack directory!" >&2
fi

# ===== 上传到 S3 =====
S3_OK=0
if [[ $PACK_OK -eq 1 ]]; then
  echo "[$(date)] Uploading $TAR_PATH to s3://$S3_BUCKET/$TAR_NAME ..."
  if aws s3 cp "$TAR_PATH" "s3://$S3_BUCKET/$TAR_NAME"; then
    S3_OK=1
    echo "[$(date)] S3 upload completed successfully."
  else
    echo "[$(date)] ❌ S3 upload FAILED!" >&2
  fi
else
  echo "[$(date)] Skip S3 upload due to packing failure."
fi

# ===== 清理 7 天前的归档目录和 tar 包 =====
echo "[$(date)] Cleaning up local backup folders and archives older than 7 days..."

OLD_DIRS_LIST="/home/ubuntu/backup_old_dirs_${TODAY}_${RUN_ID}.txt"
OLD_TARS_LIST="/home/ubuntu/backup_old_tars_${TODAY}_${RUN_ID}.txt"
: > "$OLD_DIRS_LIST"
: > "$OLD_TARS_LIST"

# 先列出将删除的内容到清单，再实际删除
find "$BACKUP_DIR" -type d -name "20*" -mtime +7 -print | sort -r > "$OLD_DIRS_LIST"
if [[ -s "$OLD_DIRS_LIST" ]]; then
  echo "[$(date)] The following directories will be deleted:"
  cat "$OLD_DIRS_LIST"
  # 实际删除
  xargs -r -d '\n' rm -rf < "$OLD_DIRS_LIST"
else
  echo "[$(date)] No backup directories older than 7 days found."
fi

find "$BACKUP_DIR" -type f -name "backup-*.tar.gz" -mtime +7 -print | sort -r > "$OLD_TARS_LIST"
if [[ -s "$OLD_TARS_LIST" ]]; then
  echo "[$(date)] The following tar.gz archives will be deleted:"
  cat "$OLD_TARS_LIST"
  # 实际删除
  xargs -r -d '\n' rm -f < "$OLD_TARS_LIST"
else
  echo "[$(date)] No tar.gz archives older than 7 days found."
fi

OLD_DIRS_COUNT=$(wc -l < "$OLD_DIRS_LIST" 2>/dev/null || echo 0)
OLD_TARS_COUNT=$(wc -l < "$OLD_TARS_LIST" 2>/dev/null || echo 0)

# ===== 发送邮件汇总 =====
HUMAN_CAND_GB=$(awk -v b="$CAND_BYTES" 'BEGIN{printf "%.2f", (b/1073741824)}')
HUMAN_TAR_GB=$(awk -v b="$TAR_BYTES" 'BEGIN{printf "%.2f", (b/1073741824)}')

SUBJECT="Moodle daily backup report ${TODAY}: ${CAND_COUNT} file(s), tar $( [[ $PACK_OK -eq 1 ]] && echo OK || echo FAIL ), s3 $( [[ $S3_OK -eq 1 ]] && echo OK || echo FAIL )"

BODY=$(cat <<EOF
Moodle daily backup finished.

- Date: ${TODAY}
- Backup dir: ${BACKUP_DIR}
- S3 bucket: ${S3_BUCKET}

Backup input (.mbz) summary:
- Files: ${CAND_COUNT}
- Total size: ${CAND_BYTES} bytes (${HUMAN_CAND_GB} GB)

Tar archive:
- Path: ${TAR_PATH}
- Size: ${TAR_BYTES} bytes (${HUMAN_TAR_GB} GB)
- Pack status: $( [[ $PACK_OK -eq 1 ]] && echo "OK" || echo "FAIL" )

S3 upload:
- Target: s3://${S3_BUCKET}/${TAR_NAME}
- Status: $( [[ $S3_OK -eq 1 ]] && echo "OK" || echo "FAIL" )

Local cleanup (older than 7 days):
- Removed directories: ${OLD_DIRS_COUNT}
- Removed tar.gz files: ${OLD_TARS_COUNT}

Attachment contains the list of files backed up today (timestamp, bytes, full path).
EOF
)

ATTACHMENT=""
if [[ -s "$CANDIDATES" ]]; then
  ATTACHMENT="$CANDIDATES"
fi

send_mail "$SUBJECT" "$BODY" "$ATTACHMENT"

echo "[$(date)] All steps completed."