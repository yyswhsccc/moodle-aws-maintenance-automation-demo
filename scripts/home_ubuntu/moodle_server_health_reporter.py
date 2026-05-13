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
from email.mime.text import MIMEText
from email.utils import formataddr
import subprocess
import re

# ---------------- 配置区 -----------------
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASSWORD=...
EMAIL_SMTP_SERVER = "smtp.gmail.com"
EMAIL_SMTP_PORT = 587
EMAIL_RECEIVERS = [
    "ops-team.com"
]
FROM_NAME = "Moodle Security Bot"
# ------------------------------------------

def run_command(cmd):
    try:
        result = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=180)
        return result.stdout + result.stderr
    except Exception as e:
        return f"[!] Failed to run {cmd}: {e}"

def extract_critical_issues(report_txt):
    """提取扫描报告中的重大警告和高危提示（去除误报）"""
    highlights = []
    for line in report_txt.split('\n'):
        line_stripped = line.strip()
        # 重大风险关键词
        if re.search(r'重大漏洞|重大风险|ALERT|FAILED|Reboot.*needed', line, re.I):
            highlights.append(line_stripped)
        # 精确识别 SSH root access，只高亮真正的 "allowed"
        elif (
            re.search(r'Checking if SSH root access is allowed', line)
            and not re.search(r'\[ Not allowed \]', line)
            and (re.search(r'\[ Allowed \]', line) or re.search(r'\[ Warning \]', line))
        ):
            highlights.append(line_stripped)
        # Lynis/WARNING行，只要不是“没警告”那种
        elif (
            (line.lstrip().startswith('!') or '[WARNING]' in line)
            and not re.search(r'No warnings|Test CRYP', line, re.I)
        ):
            highlights.append(line_stripped)
    # 去重并保留顺序
    return list(dict.fromkeys(highlights))

def send_alert_mail(subject, body, receivers):
    msg = MIMEText(body, 'plain', 'utf-8')
    msg['From'] = formataddr((FROM_NAME, EMAIL_SENDER))
    msg['To'] = ", ".join(receivers)
    msg['Subject'] = subject

    try:
        server = smtplib.SMTP(EMAIL_SMTP_SERVER, EMAIL_SMTP_PORT)
        server.starttls()
        server.login(EMAIL_SENDER, EMAIL_PASSWORD)
        server.sendmail(EMAIL_SENDER, receivers, msg.as_string())
        server.quit()
        print(f"[+] Alert email ({subject}) sent successfully to {receivers}")
    except Exception as e:
        print(f"[!] Failed to send alert email: {e}")

if __name__ == "__main__":
    # 执行rkhunter和lynis扫描
    rkhunter_output = run_command("sudo rkhunter --check --sk --nocolors")
    lynis_output = run_command("sudo lynis audit system --quick --no-colors")
    report_txt = f"=== rkhunter 检查结果 ===\n{rkhunter_output}\n\n=== Lynis 检查结果 ===\n{lynis_output}\n"

    # 提取重大风险
    criticals = extract_critical_issues(report_txt)
    highlight_txt = ""
    if criticals:
        highlight_txt = "❗️❗️❗️ 重大风险提醒 ❗️❗️❗️\n" + "\n".join(criticals) + "\n\n"

    # 拼接邮件内容
    mail_subject = "自动安全扫描报告 (rkhunter + Lynis)"
    mail_body = (
        "Hi Yongshan,\n\n"
        + highlight_txt
        + "以下是本次服务器自动安全扫描原始输出（rkhunter + Lynis）：\n\n"
        f"{report_txt}\n\n"
        "如需自动修复脚本或详细解读，随时联系Security Bot。\n"
    )

    # 发送邮件给你
    send_alert_mail(mail_subject, mail_body, EMAIL_RECEIVERS)
    print("[i] Safety report sent to Yongshan.")



