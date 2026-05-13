#!/bin/bash
# >>> load /etc/moodle-notify.env >>>
[ -f /etc/moodle-notify.env ] && set -a && . /etc/moodle-notify.env && set +a
: "${EMAIL_SENDER:?set in /etc/moodle-notify.env}"
: "${EMAIL_PASSWORD:?set in /etc/moodle-notify.env}"
: "${SMTP_SERVER:=smtp.gmail.com}"
: "${SMTP_PORT:=587}"
# <<< load /etc/moodle-notify.env <<<
# Run mysqlcheck, log to file, and email result with attachment.

set -u  # 不用 -e，确保失败也能走到发邮件阶段
RUN_ID="$(date +%F_%H%M%S)"

# ---------- Paths & Config ----------
MYSQLCHECK="/usr/bin/mysqlcheck"
DEFAULTS_EXTRA="/home/ubuntu/.my.cnf"     # 这里面已写好 [client] user/password/host
DB="moodle_db"

LOG="/home/ubuntu/mysqlcheck.log"
OUT="/home/ubuntu/mysqlcheck_${RUN_ID}.txt"

# 超时避免进程卡死（30分钟）
TIMEOUT_CMD="/usr/bin/timeout"
TIME_LIMIT="30m"

# ---------- Concurrency lock ----------
LOCK="/tmp/mysqlcheck.lock"
exec 9>"$LOCK"
{
  flock -n 9
} || {
  echo "[$(date '+%F %T')] Another mysqlcheck is running. Exit." >> "$LOG"
  exit 0
}

# ---------- Mail via Gmail SMTP ----------
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587
MAIL_TMP="/tmp/mysqlcheck_mail_${RUN_ID}.eml"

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

# ---------- Preflight ----------
if [[ ! -x "$MYSQLCHECK" ]]; then
  log "ERROR: $MYSQLCHECK not found or not executable."
fi
if [[ ! -r "$DEFAULTS_EXTRA" ]]; then
  log "ERROR: $DEFAULTS_EXTRA not readable. Create it with your MySQL creds."
fi

# ---------- Run mysqlcheck ----------
CMD="$MYSQLCHECK --defaults-extra-file=$DEFAULTS_EXTRA --auto-repair --optimize --databases $DB"
log "Running: $CMD"

RC=0
if "$TIMEOUT_CMD" "$TIME_LIMIT" $CMD >"$OUT" 2>&1; then
  RC=0
else
  RC=$?
fi

# ---------- Email summary ----------
if [[ $RC -eq 0 ]]; then
  log "mysqlcheck completed successfully. Output: $OUT"
  SUBJECT="mysqlcheck OK (${RUN_ID}) - ${DB}"
  BODY=$(cat <<EOT
mysqlcheck finished successfully.

- Database: ${DB}
- Time: $(date '+%F %T')
- Host: $(hostname)
- Output file: ${OUT}
EOT
)
else
  log "mysqlcheck FAILED with exit code $RC. Output: $OUT"
  SUBJECT="mysqlcheck FAILED (${RUN_ID}) - ${DB} (rc=$RC)"
  BODY=$(cat <<EOT
mysqlcheck FAILED.

- Database: ${DB}
- Time: $(date '+%F %T')
- Host: $(hostname)
- Exit code: ${RC}

See attached output for details.
EOT
)
fi

send_mail "$SUBJECT" "$BODY" "$OUT"
log "Done."

