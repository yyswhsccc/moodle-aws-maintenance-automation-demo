import smtplib
# >>> load /etc/moodle-notify.env >>>
import os, re
def _load_env(path="/etc/moodle-notify.env"):
    try:
        with open(path, "r") as f:
            for line in f:
                m = re.match(r'\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$', line)
                if not m: continue
                k, v = m.group(1), m.group(2).strip()
                if (v.startswith('"') and v.endswith('"')) or (v.startswith("'") and v.endswith("'")):
                    v = v[1:-1]
                os.environ.setdefault(k, v)
    except FileNotFoundError:
        pass
_load_env()
# MOVED_TO_ENV: EMAIL_PASSWORD=...
# MOVED_TO_ENV: EMAIL_PASS=...
# MOVED_TO_ENV: EMAIL_PWD=...
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: SMTP_SERVER=...
try:
    pass
# MOVED_TO_ENV:     SMTP_PORT=...
except Exception:
    pass
# MOVED_TO_ENV:     SMTP_PORT=...
# <<< load /etc/moodle-notify.env <<<
import os
from email.mime.text import MIMEText
from email.header import Header

# ----------------- 配置区 -----------------
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASSWORD=...
EMAIL_SMTP_SERVER = "smtp.gmail.com"
EMAIL_SMTP_PORT = 587
EMAIL_RECEIVERS = [
    "ops-team.com"
]

# 日志路径
CRON_LOG = "/home/ubuntu/moodledata/cron.log"
S3_LOG = "/home/ubuntu/s3_backup.log"
DB_LOG = "/home/ubuntu/moodle_db_backup.log"
PY_LOG = "/home/ubuntu/monitor.log"
PURGE_LOG = "/home/ubuntu/purge_caches.log"

def send_mail(subject, content):
    message = MIMEText(content, 'plain', 'utf-8')
    message['From'] = Header("Moodle Monitoring", 'utf-8')
    message['To'] = Header(", ".join(EMAIL_RECEIVERS), 'utf-8')
    message['Subject'] = Header(subject, 'utf-8')
    try:
        smtpObj = smtplib.SMTP(EMAIL_SMTP_SERVER, EMAIL_SMTP_PORT)
        smtpObj.starttls()
        smtpObj.login(EMAIL_SENDER, EMAIL_PASSWORD)
        smtpObj.sendmail(EMAIL_SENDER, EMAIL_RECEIVERS, message.as_string())
        smtpObj.quit()
    except Exception as e:
        print(f"Error sending email: {e}")

def check_log(logfile, keyword, subject, lines=100, ignore_case=True):
    if not os.path.isfile(logfile):
        return
    with open(logfile, 'r', encoding='utf-8', errors='ignore') as f:
        last_lines = f.readlines()[-lines:]
    match = False
    for line in last_lines:
        if (ignore_case and keyword.lower() in line.lower()) or (not ignore_case and keyword in line):
            match = True
            break
    if not match:
        send_mail(subject, f"[ALERT] {subject}\n\n在日志 {logfile} 中未检测到关键词 '{keyword}'，请检查！")

def check_log_any_error(logfile, error_keywords, subject, lines=20):
    if not os.path.isfile(logfile):
        return
    with open(logfile, 'r', encoding='utf-8', errors='ignore') as f:
        last_lines = f.readlines()[-lines:]
    content = "".join(last_lines)
    for kw in error_keywords:
        if kw.lower() in content.lower():
            send_mail(subject, f"[ALERT] {subject}\n\n{content}")
            break

if __name__ == "__main__":
    # 1. 主 cron

    # 2. S3 备份
    check_log_any_error(S3_LOG, ["error"], "S3 BACKUP ERROR")

    # 3. 数据库备份
    check_log_any_error(DB_LOG, ["error", "fail"], "DB BACKUP ERROR")

    # 4. Python 监控
    check_log_any_error(PY_LOG, ["error", "fail", "traceback"], "PYTHON MONITOR ERROR")

    # 5. 缓存清理
    check_log_any_error(PURGE_LOG, ["error", "fail"], "CACHE PURGE ERROR")
