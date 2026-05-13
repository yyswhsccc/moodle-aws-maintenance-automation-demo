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
FLAG="/home/ubuntu/.pending_reboot"
NOTE="${1:-manual-trigger}"
MAX_FAILS=3
FAIL_COUNT_FILE="/tmp/healthcheck_fail_count"
LOG="/home/ubuntu/auto_reboot_healthcheck.log"

# ---- Mail via Gmail SMTP ----
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587
RUN_ID="$(date +%F_%H%M%S)"
MAIL_TMP="/tmp/reboot_mail_${RUN_ID}.eml"

log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

send_mail(){
  local subject="$1"
  local body="$2"
  local attach="${3:-}"
  local boundary="====MAIL_BOUNDARY_${RUN_ID}_$$===="
  : > "$MAIL_TMP"
  {
    echo "From: \"$EMAIL_SENDER\" <$EMAIL_SENDER>"
    echo "To: <$EMAIL>"
    echo "Subject: $subject"
    echo "MIME-Version: 1.0"
    if [[ -n "${attach}" && -s "${attach}" ]]; then
      echo "Content-Type: multipart/mixed; boundary=\"$boundary\""
      echo
      echo "--$boundary"
      echo "Content-Type: text/plain; charset=\"UTF-8\""
      echo
      printf "%s\n" "$body"
      echo
      echo "--$boundary"
      echo "Content-Type: text/plain; name=\"$(basename "$attach")\""
      echo "Content-Disposition: attachment; filename=\"$(basename "$attach")\""
      echo "Content-Transfer-Encoding: base64"
      echo
      base64 "$attach"
      echo "--$boundary--"
    else
      echo "Content-Type: text/plain; charset=\"UTF-8\""
      echo
      printf "%s\n" "$body"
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

# ===== Health check (Apache + MySQL) =====
check_health() {
  curl -s --max-time 5 http://localhost >/dev/null || return 1
  mysql -e "SELECT 1;" >/dev/null || return 1
  return 0
}

# 初始化失败计数
if [[ ! -f "$FAIL_COUNT_FILE" ]]; then
  echo 0 > "$FAIL_COUNT_FILE"
fi

if check_health; then
  echo 0 > "$FAIL_COUNT_FILE"
  log "Health check passed. No reboot."
  exit 0
fi

# 失败路径
FAILS=$(cat "$FAIL_COUNT_FILE")
FAILS=$((FAILS + 1))
echo "$FAILS" > "$FAIL_COUNT_FILE"
log "Health check failed (${FAILS}/${MAX_FAILS})."

if [[ "$FAILS" -ge "$MAX_FAILS" ]]; then
  log "Consecutive failures reached ${MAX_FAILS}. Preparing to reboot..."

  # 写标记文件
  {
    echo "[$(date '+%F %T')] reboot requested ($NOTE)"
    echo "host: $(hostname -f 2>/dev/null || hostname)"
    echo "kernel: $(uname -r)"
    echo "uptime: $(uptime -p 2>/dev/null || uptime)"
  } > "$FLAG"

  # 发告警邮件（附上标记文件）
  SUBJECT="[ALERT] Server will reboot now (threshold reached)"
  BODY=$(cat <<EOF
Health check failed ${FAILS}/${MAX_FAILS} times.

Host: $(hostname -f 2>/dev/null || hostname)
Time: $(date '+%F %T')
Reason: ${NOTE}

This server will reboot now to self-recover.
EOF
)
  send_mail "$SUBJECT" "$BODY" "$FLAG"

  # 立刻重启
  sync
  sleep 3
  sudo /sbin/reboot
  exit 0
fi

log "Health check failed but not rebooting yet (${FAILS}/${MAX_FAILS})."
# 可选：在未达阈值时也发通知（默认不发）
# send_mail "Health check failure ${FAILS}/${MAX_FAILS}" "Will reboot if failures reach ${MAX_FAILS}." ""



