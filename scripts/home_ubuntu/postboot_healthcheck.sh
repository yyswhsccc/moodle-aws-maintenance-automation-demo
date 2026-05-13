#!/bin/bash
# >>> load /etc/moodle-notify.env >>>
[ -f /etc/moodle-notify.env ] && set -a && . /etc/moodle-notify.env && set +a
: "${EMAIL_SENDER:?set in /etc/moodle-notify.env}"
: "${EMAIL_PASSWORD:?set in /etc/moodle-notify.env}"
: "${SMTP_SERVER:=smtp.gmail.com}"
: "${SMTP_PORT:=587}"
# <<< load /etc/moodle-notify.env <<<
# Post-boot health check + email report
set -u

RUN_ID="$(date +%F_%H%M%S)"
LOG="/home/ubuntu/postboot_healthcheck.log"
REPORT="/home/ubuntu/health_report_${RUN_ID}.txt"
FLAG="/home/ubuntu/.pending_reboot"   # 由重启脚本创建

# ---- Mail via Gmail SMTP ----
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587
MAIL_TMP="/tmp/health_mail_${RUN_ID}.eml"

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

# ===== 等待关键服务就绪（最多5分钟）=====
wait_for(){
  local desc="$1"; shift
  local cmd="$*"
  local deadline=$(( $(date +%s) + 300 ))
  until eval "$cmd" >/dev/null 2>&1; do
    if (( $(date +%s) > deadline )); then
      log "TIMEOUT waiting for: $desc"
      return 1
    fi
    sleep 5
  done
  log "Ready: $desc"
  return 0
}

log "Post-boot healthcheck started (RUN_ID=$RUN_ID)."

# 1) 网络
wait_for "network-online" "ping -c1 -W1 8.8.8.8"
# 2) Apache
wait_for "apache2" "systemctl is-active --quiet apache2"
# 3) MySQL
wait_for "mysql" "mysqladmin ping -h localhost"
# 4) Prometheus (9090)
wait_for "prometheus:9090" "curl -sf http://127.0.0.1:9090/-/healthy"
# 5) Alertmanager (9093)
wait_for "alertmanager:9093" "curl -sf http://127.0.0.1:9093/-/healthy"

# ===== 采集报告 =====
{
  echo "==== HEALTH REPORT ($RUN_ID) ===="
  echo "Host: $(hostname -f)   Time: $(date '+%F %T %Z')"
  echo

  echo "== Services =="
  systemctl is-active apache2 || true
  systemctl is-active mysql || true
  systemctl is-active prometheus || true
  systemctl is-active alertmanager || true
  echo

  echo "== HTTP =="
  curl -I http://127.0.0.1 2>/dev/null | head -n 1 || true
  echo

  echo "== MySQL =="
  mysql -e "SELECT VERSION();" || true
  echo

  echo "== Prometheus =="
  curl -sf http://127.0.0.1:9090/-/healthy || true; echo
  echo

  echo "== Alertmanager =="
  curl -sf http://127.0.0.1:9093/-/healthy || true; echo
  echo

  echo "== Disk =="
  df -h / || true
  echo

  echo "== Memory =="
  free -h || true
  echo

  echo "== Recent cron logs (tail) =="
  tail -n 50 /home/ubuntu/cleanup_backups.log 2>/dev/null || echo "(no cleanup_backups.log)"
  tail -n 50 /home/ubuntu/s3_backup.log 2>/dev/null || echo "(no s3_backup.log)"
  tail -n 50 /home/ubuntu/cron_health_report.log 2>/dev/null || echo "(no cron_health_report.log)"
  tail -n 50 /var/www/html/moodle/cron.log 2>/dev/null || echo "(no moodle cron.log)"
  echo

} > "$REPORT"

# ===== 邮件发送 =====
SUBJECT="Post-boot health report - $(hostname) - $RUN_ID"
BODY="Server rebooted and health checks completed. See attached report."

send_mail "$SUBJECT" "$BODY" "$REPORT"
log "Report sent: $REPORT"

# 清理重启标记（如果存在）
if [[ -f "$FLAG" ]]; then
  rm -f "$FLAG"
  log "Pending reboot flag cleared."
fi

log "Post-boot healthcheck finished."
