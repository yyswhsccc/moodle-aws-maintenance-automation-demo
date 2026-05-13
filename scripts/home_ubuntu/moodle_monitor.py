#!/usr/bin/env python3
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
import os, sys, time, pathlib, urllib.request, ssl, smtplib
from email.message import EmailMessage

URL = os.getenv("MOODLE_URL", "http://203.0.113.10/moodle")
STATUS_FILE = os.getenv("STATUS_FILE", "/var/lib/moodle-monitor/status")  # 可被 cron 覆盖
TIMEOUT = int(os.getenv("TIMEOUT", "15"))

# --- 发信（沿用你现有的环境变量/机密文件方案即可，若没有就静默） ---
def send_mail(subject, body):
    from_addr = os.getenv("FROM_ADDR")
    app_pass  = os.getenv("APP_PASS")
    to_list   = [t.strip() for t in os.getenv("TO_LIST","").replace(";",",").split(",") if t.strip()]
    from_name = os.getenv("FROM_NAME", "Moodle Notifier")
    host = os.getenv("SMTP_HOST", "smtp.gmail.com"); port = int(os.getenv("SMTP_PORT","587"))
    if not(from_addr and app_pass and to_list):
        return
    msg = EmailMessage()
    msg["Subject"] = subject
    msg["From"] = f"{from_name} <{from_addr}>"
    msg["To"] = ", ".join(to_list)
    msg.set_content(body)
    ctx = ssl.create_default_context()
    with smtplib.SMTP(host, port) as s:
        s.starttls(context=ctx); s.login(from_addr, app_pass); s.send_message(msg)

def check_site(url):
    ctx = ssl.create_default_context()
    req = urllib.request.Request(url, headers={"User-Agent":"healthcheck"})
    with urllib.request.urlopen(req, timeout=TIMEOUT, context=ctx) as r:
        return r.status in (200, 303)
    # 发生异常就抛出去

def safe_write(path, content):
    """可写就写；PermissionError 时回退到 /var/tmp，避免死循环狂报错"""
    p = pathlib.Path(path)
    try:
        p.parent.mkdir(parents=True, exist_ok=True)
        with open(p, "w") as f:
            f.write(content)
        return str(p)
    except PermissionError:
        # 回退
        fallback = pathlib.Path("/var/tmp/moodle_monitor_status")
        with open(fallback, "w") as f:
            f.write(content)
        return str(fallback)

def read_status(path):
    try:
        with open(path, "r") as f:
            return f.read().strip()
    except FileNotFoundError:
        return "UNKNOWN"
    except PermissionError:
        return "UNKNOWN"

def main():
    up = False
    try:
        up = check_site(URL)
    except Exception as e:
        up = False

    prev = read_status(STATUS_FILE)
    now = "UP" if up else "DOWN"

    # 仅在状态变化时发邮件，避免骚扰
    if prev != now:
        subj = f"[NOTICE] Moodle is {now}"
        body = f"[{time.strftime('%Y-%m-%d %H:%M:%SZ', time.gmtime())}] {URL}\nPrevious: {prev}\nCurrent: {now}\n"
        try:
            send_mail(subj, body)
        except Exception:
            pass

    loc = safe_write(STATUS_FILE, now + "\n")
    # 可选：把写入位置打印到stdout，便于你手工跑时看
    print(f"[i] {URL} status={now} (status file: {loc})")

if __name__ == "__main__":
    main()
