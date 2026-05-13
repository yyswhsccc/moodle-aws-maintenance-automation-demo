#!/bin/bash
set -Eeuo pipefail

# ===== Config =====
CODE_DIR="/var/www/html/moodle"
BACKUP_DIR="/var/moodlebackups"
S3_BUCKET="demo-moodle-backup"
S3_PREFIX="code"   # S3 子目录：s3://$S3_BUCKET/$S3_PREFIX/
LOG="/home/ubuntu/moodle_code_backup.log"
LOCK="/tmp/moodle_code_backup.lock"
TS="$(date +%Y%m%d_%H%M%S)"
TAR_NAME="moodle-code-${TS}.tar.gz"
TAR_PATH="${BACKUP_DIR}/${TAR_NAME}"

# 若用凭证文件保留；若改成实例角色，可删
export AWS_SHARED_CREDENTIALS_FILE="/home/ubuntu/.aws/credentials"
export PATH="/usr/local/bin:/usr/bin:/bin"

log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

# 防并发
exec 9>"$LOCK"
flock -n 9 || { log "Another code backup is running. Exit."; exit 0; }

# 预检
[[ -d "$CODE_DIR" ]] || { log "ERROR: $CODE_DIR not found"; exit 1; }
[[ -f "$CODE_DIR/config.php" ]] || { log "ERROR: $CODE_DIR/config.php not found (wrong code dir?)"; exit 1; }
mkdir -p "$BACKUP_DIR"

command -v tar >/dev/null || { log "ERROR: tar not found"; exit 2; }
command -v aws >/dev/null || { log "ERROR: aws CLI not found"; exit 3; }

# 打包（以 CODE_DIR 为根，排除会变动/无关的内容；避免空归档）
log "Creating archive: $TAR_PATH"
sudo tar -czf "$TAR_PATH" \
  --warning=no-file-changed \
  --ignore-failed-read \
  --exclude='./*.log' \
  --exclude='./cron.log' \
  --exclude='./cache/*' \
  --exclude='./localcache/*' \
  --exclude='./temp/*' \
  --exclude='./sessions/*' \
  --exclude='./muc/*' \
  --exclude='./moodledata/*' \
  --exclude='./.git/*' \
  --exclude='./node_modules/*' \
  -C "$CODE_DIR" .

[[ -s "$TAR_PATH" ]] || { log "ERROR: archive empty or not created"; rm -f "$TAR_PATH"; exit 4; }

# 尺寸日志
SZ_GB=$(awk -v b="$(stat -c%s "$TAR_PATH")" 'BEGIN{printf "%.2f", b/1073741824}')
log "Archive created (${SZ_GB} GB): $TAR_PATH"

# 上传 S3
S3_URI="s3://${S3_BUCKET}/${S3_PREFIX}/${TAR_NAME}"
log "Uploading to ${S3_URI}"
aws s3 cp "$TAR_PATH" "$S3_URI" && log "S3 upload OK" || { log "ERROR: S3 upload failed"; exit 5; }

log "Code backup finished successfully."

