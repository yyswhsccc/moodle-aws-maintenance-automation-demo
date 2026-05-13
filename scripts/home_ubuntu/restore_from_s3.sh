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
S3_BUCKET="demo-moodle-backup"
# 可按你实际放置修改前缀；留空表示桶根目录
DATA_PREFIX=""      # 例: "moodledata/" 或 ""
DB_PREFIX=""        # 例: "db/"         或 ""
CODE_PREFIX="code/" # 你之前的代码备份在 code/ 下

RESTORE_DIR="/home/ubuntu/moodle_restore_tmp"
CODE_DIR="/var/www/html/moodle"          # 仅当 RESTORE_CODE=1 时使用
MOODLEDATA_DIR="/home/ubuntu/moodledata"
RESTORE_CODE="${RESTORE_CODE:-0}"        # 1=连代码一起恢复；默认 0
LOG="/home/ubuntu/moodle_restore.log"

DB_NAME="moodle_db"
DB_USER="moodle_user"
DB_PASS="couragetoact123"

EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587

# ===== helpers =====
log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

send_mail(){
  local subject="$1"; local body="$2"
  python3 - <<PY || true
import smtplib
from email.mime.text import MIMEText
m=MIMEText("""$body""",'plain','utf-8')
m['From']='$EMAIL_SENDER'; m['To']='$EMAIL'; m['Subject']='$subject'
s=smtplib.SMTP('$SMTP_SERVER',$SMTP_PORT); s.starttls()
s.login('$EMAIL_SENDER','$EMAIL_PASS'); s.sendmail('$EMAIL_SENDER',['$EMAIL'],m.as_string()); s.quit()
PY
}

fail(){ log "ERROR: $*"; send_mail "❌ Moodle Restore Failure" "$* (see $LOG)"; exit 1; }

# 防并发
exec 9> /tmp/moodle_restore.lock
flock -n 9 || { log "Another restore is running. Exit."; exit 0; }

log "=== Moodle one-click restore start ==="
mkdir -p "$RESTORE_DIR"

# ===== 1) 选最新“数据备份”包（按 LastModified）=====
# 支持 .tar.gz / .tar.zst
log "Query latest data archive from S3..."
LATEST_DATA_KEY=$(aws s3api list-objects-v2 \
  --bucket "$S3_BUCKET" --prefix "$DATA_PREFIX" \
  --query 'reverse(sort_by(Contents, &LastModified))[*].Key' \
  --output text | tr '\t' '\n' | grep -E '\.tar\.gz$|\.tar\.zst$' | head -n1 || true)
[[ -n "${LATEST_DATA_KEY:-}" ]] || fail "No data archive (.tar.gz/.tar.zst) found under s3://$S3_BUCKET/$DATA_PREFIX"

log "Latest data archive: s3://$S3_BUCKET/$LATEST_DATA_KEY"
aws s3 cp "s3://$S3_BUCKET/$LATEST_DATA_KEY" "$RESTORE_DIR/" || fail "S3 data archive download failed"
DATA_FILE="$RESTORE_DIR/$(basename "$LATEST_DATA_KEY")"

# ===== 2) 选最新“数据库”备份（按 LastModified）=====
# 支持 .sql 或 .sql.gz
log "Query latest DB dump from S3..."
LATEST_SQL_KEY=$(aws s3api list-objects-v2 \
  --bucket "$S3_BUCKET" --prefix "$DB_PREFIX" \
  --query 'reverse(sort_by(Contents, &LastModified))[*].Key' \
  --output text | tr '\t' '\n' | grep -E '\.sql(\.gz)?$' | head -n1 || true)
[[ -n "${LATEST_SQL_KEY:-}" ]] || fail "No DB dump (.sql/.sql.gz) found under s3://$S3_BUCKET/$DB_PREFIX"

log "Latest DB dump: s3://$S3_BUCKET/$LATEST_SQL_KEY"
aws s3 cp "s3://$S3_BUCKET/$LATEST_SQL_KEY" "$RESTORE_DIR/" || fail "S3 DB dump download failed"
SQL_FILE="$RESTORE_DIR/$(basename "$LATEST_SQL_KEY")"

# ===== 3) 进入维护模式（若存在 CLI）=====
if [[ -x "$CODE_DIR/admin/cli/maintenance.php" || -f "$CODE_DIR/admin/cli/maintenance.php" ]]; then
  log "Enable maintenance mode"
  php "$CODE_DIR/admin/cli/maintenance.php" --enable || true
fi

# ===== 4) 解包数据并恢复到 moodledata =====
log "Extract data archive: $DATA_FILE"
EXTRACT_DIR="$RESTORE_DIR/_data_extracted"
mkdir -p "$EXTRACT_DIR"

case "$DATA_FILE" in
  *.tar.gz)  tar -xzf "$DATA_FILE" -C "$EXTRACT_DIR" || fail "Extract .tar.gz failed" ;;
  *.tar.zst) tar --zstd -xf "$DATA_FILE" -C "$EXTRACT_DIR" 2>>"$LOG" \
              || { zstd -dc "$DATA_FILE" | tar -xf - -C "$EXTRACT_DIR" || fail "Extract .tar.zst failed"; } ;;
  *)         fail "Unknown data archive type: $DATA_FILE" ;;
esac

# 识别真正的数据根：优先包含 filedir 的目录
CANDIDATE=$(find "$EXTRACT_DIR" -maxdepth 2 -type d -name 'filedir' -printf '%h\n' | head -n1 || true)
if [[ -z "$CANDIDATE" ]]; then
  # 退化：若解压根目录就有很多子目录，直接用解压根
  CANDIDATE="$EXTRACT_DIR"
fi
log "Detected moodledata root: $CANDIDATE"

# 备份旧目录 -> .old
if [[ -d "$MOODLEDATA_DIR" ]]; then
  log "Backup old moodledata -> $MOODLEDATA_DIR.old"
  sudo rm -rf "${MOODLEDATA_DIR}.old" || true
  sudo mv "$MOODLEDATA_DIR" "${MOODLEDATA_DIR}.old"
fi
sudo mkdir -p "$MOODLEDATA_DIR"
log "Sync extracted -> $MOODLEDATA_DIR"
sudo rsync -aHAX --delete "$CANDIDATE/." "$MOODLEDATA_DIR/" || fail "rsync moodledata failed"

# 权限修正（保守）
sudo chown -R www-data:www-data "$MOODLEDATA_DIR"
# 目录 770，文件 660（必要时放宽）
sudo find "$MOODLEDATA_DIR" -type d -exec chmod 2770 {} \;
sudo find "$MOODLEDATA_DIR" -type f -exec chmod 0660 {} \;

# ===== 5) 可选：恢复代码（从 code/ 取最新 tar.gz）=====
if [[ "$RESTORE_CODE" = "1" ]]; then
  log "(CODE) Query latest code archive from S3..."
  LATEST_CODE_KEY=$(aws s3api list-objects-v2 \
    --bucket "$S3_BUCKET" --prefix "$CODE_PREFIX" \
    --query 'reverse(sort_by(Contents, &LastModified))[*].Key' \
    --output text | tr '\t' '\n' | grep -E '\.tar\.gz$' | head -n1 || true)
  [[ -n "${LATEST_CODE_KEY:-}" ]] || fail "(CODE) No code archive found under s3://$S3_BUCKET/$CODE_PREFIX"

  log "(CODE) Latest: s3://$S3_BUCKET/$LATEST_CODE_KEY"
  aws s3 cp "s3://$S3_BUCKET/$LATEST_CODE_KEY" "$RESTORE_DIR/" || fail "(CODE) download failed"
  CODE_FILE="$RESTORE_DIR/$(basename "$LATEST_CODE_KEY")"

  # 保留 config.php
  TMP_CODE="$RESTORE_DIR/_code"
  rm -rf "$TMP_CODE"; mkdir -p "$TMP_CODE"
  tar -xzf "$CODE_FILE" -C "$TMP_CODE" || fail "(CODE) extract failed"

  if [[ -f "$CODE_DIR/config.php" ]]; then
    log "(CODE) keep original config.php"
    sudo cp -a "$CODE_DIR/config.php" "$TMP_CODE/moodle/config.php"
  fi

  log "(CODE) replace $CODE_DIR"
  sudo rm -rf "${CODE_DIR}.old" || true
  sudo mv "$CODE_DIR" "${CODE_DIR}.old" 2>/dev/null || true
  sudo mkdir -p "$CODE_DIR"
  sudo rsync -aHAX --delete "$TMP_CODE/moodle/." "$CODE_DIR/" || fail "(CODE) rsync failed"
  sudo chown -R www-data:www-data "$CODE_DIR"
fi

# ===== 6) 恢复数据库 =====
log "Restore database from: $SQL_FILE"
if [[ "$SQL_FILE" =~ \.gz$ ]]; then
  zcat "$SQL_FILE" | mysql --protocol=TCP -u"$DB_USER" -p"$DB_PASS" --force "$DB_NAME" || fail "DB restore (gz) failed"
else
  mysql --protocol=TCP -u"$DB_USER" -p"$DB_PASS" --force "$DB_NAME" < "$SQL_FILE" || fail "DB restore failed"
fi

# ===== 7) 清缓存，退出维护 =====
if [[ -f "$CODE_DIR/admin/cli/purge_caches.php" ]]; then
  log "Purge Moodle caches"
  php "$CODE_DIR/admin/cli/purge_caches.php" || true
fi
if [[ -f "$CODE_DIR/admin/cli/maintenance.php" ]]; then
  log "Disable maintenance mode"
  php "$CODE_DIR/admin/cli/maintenance.php" --disable || true
fi

# ===== 8) 重启常见 Web 组件（按需）=====
for s in php8.1-fpm php-fpm nginx apache2; do
  if systemctl is-active --quiet "$s"; then
    log "Restart $s"
    sudo systemctl restart "$s" || true
  fi
done

log "✅ Restore succeeded: data=[$(basename "$DATA_FILE")] db=[$(basename "$SQL_FILE")]"
send_mail "✅ Moodle Restore Succeeded" "Data: $(basename "$DATA_FILE")\nDB: $(basename "$SQL_FILE")\nLog: $LOG"

# 清理
rm -rf "$RESTORE_DIR" || true
log "Temp cleaned. Done."

