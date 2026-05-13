#!/bin/bash
# >>> load /etc/moodle-notify.env >>>
[ -f /etc/moodle-notify.env ] && set -a && . /etc/moodle-notify.env && set +a
: "${EMAIL_SENDER:?set in /etc/moodle-notify.env}"
: "${EMAIL_PASSWORD:?set in /etc/moodle-notify.env}"
: "${SMTP_SERVER:=smtp.gmail.com}"
: "${SMTP_PORT:=587}"
# <<< load /etc/moodle-notify.env <<<

# 配置
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587

REPORT_FILE="/home/ubuntu/mysqltuner_$(date +%Y-%m-%d).log"

# 1. 生成报告
mysqltuner > "$REPORT_FILE"

# 2. 用 Python 发送邮件
python3 <<EOF
import smtplib
from email.mime.text import MIMEText
from email.header import Header

with open("$REPORT_FILE", encoding="utf-8") as f:
    content = f.read()

msg = MIMEText(content, "plain", "utf-8")
msg['Subject'] = Header("MySQLTuner Report $(date +%Y-%m-%d)", "utf-8")
msg['From'] = "$EMAIL_SENDER"
msg['To'] = "$EMAIL"

s = smtplib.SMTP("$SMTP_SERVER", $SMTP_PORT)
s.starttls()
s.login("$EMAIL_SENDER", "$EMAIL_PASS")
s.sendmail("$EMAIL_SENDER", ["$EMAIL"], msg.as_string())
s.quit()
EOF
if [ $? -eq 0 ]; then
  echo "[$(date)] Email sent successfully."
else
  echo "[$(date)] ❌ Failed to send email!" >&2
  exit 1
fi
# 3. 清理 30 天前的报告
NUM_DELETED=$(find /home/ubuntu/ -maxdepth 1 -type f -name "mysqltuner_*.log" -mtime +30 | wc -l)
find /home/ubuntu/ -maxdepth 1 -type f -name "mysqltuner_*.log" -mtime +30 -delete
echo "[$(date)] Old mysqltuner reports cleaned up. Files deleted: $NUM_DELETED"
echo "[$(date)] All steps completed."

# End of script