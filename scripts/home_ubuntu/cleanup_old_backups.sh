#!/bin/bash
# >>> load /etc/moodle-notify.env >>>
[ -f /etc/moodle-notify.env ] && set -a && . /etc/moodle-notify.env && set +a
: "${EMAIL_SENDER:?set in /etc/moodle-notify.env}"
: "${EMAIL_PASSWORD:?set in /etc/moodle-notify.env}"
: "${SMTP_SERVER:=smtp.gmail.com}"
: "${SMTP_PORT:=587}"
# <<< load /etc/moodle-notify.env <<<
set -euo pipefail

# ===== Config =====
BACKUP_DIR="/var/moodlebackups"
RETENTION_DAYS=3
RUN_ID="$(date +%F_%H%M%S)"
LOG="/home/ubuntu/cleanup_backups.log"
MANIFEST="/home/ubuntu/cleanup_backups_manifest_${RUN_ID}.txt"          # 合并后的候选清单（文件+目录）
DELETED_MANIFEST="/home/ubuntu/cleanup_backups_deleted_${RUN_ID}.txt"   # 实际删除清单（含字节数）
FAILED_LIST="/home/ubuntu/cleanup_backups_failed_${RUN_ID}.txt"
DRY_RUN="${DRY_RUN:-0}"   # 1 = dry-run, 0 = delete

# ===== Email Config (Gmail SMTP) =====
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587

MAIL_TMP="/tmp/cleanup_mail_${RUN_ID}.eml"

# ===== logging =====
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG"; }

# ---- Concurrency lock（避免重复触发）----
exec 9> /tmp/cleanup_backups.lock
flock -n 9 || { log "Another cleanup is running. Exit."; exit 0; }

# ---- Preflight：路径/权限自检 ----
preflight() {
  # 1) 目录存在
  if [[ ! -d "$BACKUP_DIR" ]]; then
    log "ERROR: $BACKUP_DIR does not exist."; exit 1
  fi
  # 2) 备份目录可写
  if ! sudo -u ubuntu bash -lc "touch '$BACKUP_DIR/.perm_test' && rm -f '$BACKUP_DIR/.perm_test'"; then
    log "WARN: Fixing ACL/permissions on $BACKUP_DIR ..."
    sudo chown -R ubuntu:ubuntu "$BACKUP_DIR" || true
    sudo chmod 775 "$BACKUP_DIR" || true
    command -v setfacl >/dev/null 2>&1 && {
      sudo setfacl -R  -m u:www-data:rwx "$BACKUP_DIR" || true
      sudo setfacl -dR -m u:www-data:rwx "$BACKUP_DIR" || true
      sudo setfacl -dR -m u:ubuntu:rwx    "$BACKUP_DIR" || true
    }
    if ! sudo -u ubuntu bash -lc "touch '$BACKUP_DIR/.perm_test' && rm -f '$BACKUP_DIR/.perm_test'"; then
      log "ERROR: $BACKUP_DIR is not writable even after fix. Abort."
      exit 1
    fi
  fi
  # 3) 日志可写
  if ! sudo -u ubuntu bash -lc "touch '$LOG'"; then
    log "ERROR: $LOG not writable."; exit 1
  fi
}
preflight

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
    if [[ -n "${attach_path}" && -s "${attach_path}" ]]; then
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

  set +e
  curl --silent --show-error --ssl-reqd \
    --url "smtp://${SMTP_SERVER}:${SMTP_PORT}" \
    --user "${EMAIL_SENDER}:${EMAIL_PASS}" \
    --mail-from "${EMAIL_SENDER}" \
    --mail-rcpt "${EMAIL}" \
    --upload-file "$MAIL_TMP" 2>>"$LOG"
  local rc=$?
  set -e
  if [[ $rc -eq 0 ]]; then
    log "Email sent to ${EMAIL} with subject: \"$subject\""
  else
    log "Failed to send email (exit $rc). See log for details."
  fi
  rm -f "$MAIL_TMP" || true
}

log "Starting cleanup in $BACKUP_DIR (items older than ${RETENTION_DAYS} days) ..."
log "Mode: $( [[ "$DRY_RUN" -eq 1 ]] && echo "DRY-RUN (no deletions)" || echo "EXECUTE (delete)")"

# ===== 构建候选清单（文件/链接/目录，均限定在 BACKUP_DIR，且不跟随外部链接）=====
# 说明：
# - 不使用 -L（不跟随符号链接），避免清到备份目录之外
# - 先列出文件与符号链接，再列出目录；清单第三列为类型：FILE / SYMLINK / DIR
TMP_FILES="$(mktemp)"
TMP_DIRS="$(mktemp)"

log "Building manifest..."
find -P "$BACKUP_DIR" -mindepth 1 -maxdepth 5 \
  \( -type f -o -xtype l \) -mtime +"$RETENTION_DAYS" \
  -printf "%TY-%Tm-%Td %TH:%TM:%S\t%s\t%p\t%s\n" \
  | awk -F'\t' '{t=($4 ~ /^l/) ? "SYMLINK":"FILE"; printf "%s\t%s\t%s\t%s\n",$1,$2,t,$3}' \
  | sort -r > "$TMP_FILES"

# 目录：先只记录，大小在删除前用 du -sb 计算（目录 mtime > N 天即纳入）
find -P "$BACKUP_DIR" -mindepth 1 -maxdepth 5 -type d -mtime +"$RETENTION_DAYS" \
  -printf "%TY-%Tm-%Td %TH:%TM:%S\t0\tDIR\t%p\n" \
  | sort -r > "$TMP_DIRS"

# 合并（时间逆序）
cat "$TMP_FILES" "$TMP_DIRS" | sort -r > "$MANIFEST"
rm -f "$TMP_FILES" "$TMP_DIRS"

if [[ ! -s "$MANIFEST" ]]; then
  log "No candidates found (nothing older than ${RETENTION_DAYS} days)."

  # 也要清理空目录（不看天数）
  log "Pruning empty directories under $BACKUP_DIR ..."
  PRUNED_COUNT=$(
    find "$BACKUP_DIR" -depth -mindepth 1 -type d -empty -print -delete 2>>"$LOG" | tee -a "$LOG" | wc -l
  )

  SUBJECT="Moodle backup cleanup report (${RUN_ID}) - 0 items deleted, ${PRUNED_COUNT} empty dirs pruned"
  BODY=$(
    cat <<EOF
Cleanup finished.

- Mode: $( [[ "$DRY_RUN" -eq 1 ]] && echo "DRY-RUN" || echo "EXECUTE")
- Backup dir: $BACKUP_DIR
- Retention days: $RETENTION_DAYS
- Deleted items: 0
- Pruned empty dirs: ${PRUNED_COUNT}

No files/directories older than ${RETENTION_DAYS} days, but empty directories were pruned.
EOF
  )
  send_mail "$SUBJECT" "$BODY" ""
  log "Done."
  exit 0
fi


COUNT=$(wc -l < "$MANIFEST")
log "Matched $COUNT item(s) older than $RETENTION_DAYS days."
log "Listing candidates (time  size(GB)  type  path):"
awk -F'\t' '{gb=$2/1073741824; printf "%s  %.2f GB  %s  %s\n", $1, gb, $3, $4}' "$MANIFEST" | tee -a "$LOG"

# ===== DRY-RUN：只发清单，不删除 =====
if [[ "$DRY_RUN" -eq 1 ]]; then
  SUBJECT="DRY-RUN: Moodle backup cleanup report (${RUN_ID}) - $COUNT item(s) would be deleted"
  TOTAL_BYTES=$(awk -F'\t' '{sum+=$2} END{print sum+0}' "$MANIFEST")
  BODY=$(
    cat <<EOF
DRY-RUN finished. No deletions.

- Mode: DRY-RUN
- Backup dir: $BACKUP_DIR
- Retention days: $RETENTION_DAYS
- Candidates: $COUNT
- Total size (bytes, files only): $TOTAL_BYTES

Attached is the list of items (files/dirs) that would be deleted.
EOF
  )
  send_mail "$SUBJECT" "$BODY" "$MANIFEST"
  log "Dry-run finished. Manifest: $MANIFEST"
  exit 0
fi

# ===== 真删除：文件/链接先删，再删目录（避免非空目录失败） =====
log "Deleting items from manifest..."
: > "$DELETED_MANIFEST"
: > "$FAILED_LIST"

# 安全：只允许删除 BACKUP_DIR 下的路径，且不得等于 BACKUP_DIR 本身
is_safe_path() {
  local p="$1"
  [[ -n "$p" ]] || return 1
  # 规范化去掉多余的 //（简化判断）
  case "$p" in
    "$BACKUP_DIR" ) return 1 ;;
    "$BACKUP_DIR"/* ) return 0 ;;
    * ) return 1 ;;
  esac
}

# 先删文件/链接
awk -F'\t' '$3=="FILE" || $3=="SYMLINK"{print $0}' "$MANIFEST" | \
while IFS=$'\t' read -r ts bytes type path; do
  if is_safe_path "$path" && [[ -e "$path" || -L "$path" ]]; then
    if rm -f -- "$path"; then
      echo -e "${ts}\t${bytes}\t${type}\t${path}" >> "$DELETED_MANIFEST"
      echo "[deleted] $type $path" >> "$LOG"
    else
      echo "[failed]  $type $path" >> "$LOG"
      echo "$path" >> "$FAILED_LIST"
    fi
  fi
done

# 再删目录（递归），删除前用 du -sb 获取真实字节数（统计用）
awk -F'\t' '$3=="DIR"{print $0}' "$MANIFEST" | \
while IFS=$'\t' read -r ts _bytes type path; do
  if is_safe_path "$path" && [[ -d "$path" ]]; then
    size_bytes=$(du -sb --apparent-size "$path" 2>/dev/null | awk '{print $1+0}')
    if rm -rf -- "$path"; then
      echo -e "${ts}\t${size_bytes}\t${type}\t${path}" >> "$DELETED_MANIFEST"
      echo "[deleted] $type $path (bytes=${size_bytes})" >> "$LOG"
    else
      echo "[failed]  $type $path" >> "$LOG"
      echo "$path" >> "$FAILED_LIST"
    fi
  fi
done

# 汇总
DELETED_COUNT=0
TOTAL_BYTES=0
if [[ -s "$DELETED_MANIFEST" ]]; then
  DELETED_COUNT=$(wc -l < "$DELETED_MANIFEST")
  TOTAL_BYTES=$(awk -F'\t' '{sum+=$2} END{print sum+0}' "$DELETED_MANIFEST")
fi
FAILED_COUNT=0
[[ -s "$FAILED_LIST" ]] && FAILED_COUNT=$(wc -l < "$FAILED_LIST")

HUMAN_GB=$(awk -v b="$TOTAL_BYTES" 'BEGIN{printf "%.2f", (b/1073741824)}')
SUBJECT="Moodle backup cleanup report (${RUN_ID}) - ${DELETED_COUNT} deleted, ${FAILED_COUNT} failed"
BODY=$(
  cat <<EOF
Cleanup finished.

- Mode: EXECUTE
- Backup dir: $BACKUP_DIR
- Retention days: $RETENTION_DAYS
- Deleted items: $DELETED_COUNT
- Total size: ${TOTAL_BYTES} bytes (${HUMAN_GB} GB)
- Failed deletions: $FAILED_COUNT

Attachment lists actually deleted items (timestamp, bytes, type, path).
EOF
)
ATTACHMENT=""
[[ -s "$DELETED_MANIFEST" ]] && ATTACHMENT="$DELETED_MANIFEST"
send_mail "$SUBJECT" "$BODY" "$ATTACHMENT"

# 善后
if [[ -s "$DELETED_MANIFEST" ]]; then
  rm -f "$DELETED_MANIFEST" || true
fi
if [[ -s "$FAILED_LIST" ]]; then
  log "Some deletions failed. See $LOG and $FAILED_LIST for details."
else
  rm -f "$FAILED_LIST" || true
fi
rm -f "$MANIFEST" || true

# NEW: 同步清理所有空目录（不看天数），深度优先，确保父级也能被删
log "Pruning empty directories under $BACKUP_DIR ..."
find "$BACKUP_DIR" -depth -mindepth 1 -type d -empty -print -delete 2>>"$LOG" || true

log "Done."



