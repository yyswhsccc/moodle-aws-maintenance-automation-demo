#!/usr/bin/env python3
import os, shutil, subprocess, smtplib, re
from email.mime.text import MIMEText
from email.utils import formataddr

ENV_FILE = "/etc/moodle-notify.env"

def load_env(path=ENV_FILE):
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

def human_gb(bytes_):
    return bytes_ / (1024 ** 3)

def run(cmd):
    return subprocess.run(cmd, shell=True, text=True, capture_output=True)

def inode_stats(mount="/"):
    # 用 statvfs 拿 inode
    st = os.statvfs(mount)
    total, free = st.f_files, st.f_ffree
    used = total - free
    pct_free = (free / total * 100) if total else 100.0
    return total, used, pct_free

def du_h(path):
    r = run(f"du -sh {path} 2>/dev/null | awk '{{print $1}}'")
    return (r.stdout.strip() or "N/A")

def top_level_table():
    # 和你之前逻辑一致：用 du 统计 / 下各一级目录（不跨文件系统）
    r = run("du -x -B1 --max-depth=1 / 2>/dev/null || true")
    entries = []
    for line in r.stdout.strip().splitlines():
        parts = line.split("\t")
        if len(parts) != 2: 
            continue
        size_bytes, path = parts
        try:
            size_gb = float(size_bytes)/ (1024**3)
        except:
            continue
        if path == "/": 
            continue
        name = path.split("/")[-1] or "/"
        entries.append((name, size_gb))
    # 按占用从大到小
    entries.sort(key=lambda x: x[1], reverse=True)
    # 渲染 Markdown 表
    out = ["【各一级目录/文件占用一览】（从大到小）：",
           "| 目录/文件 | 占用空间 (GB) |",
           "|---|---|"]
    for name, gb in entries:
        out.append(f"| {name} | {gb:.2f} |")
    return "\n".join(out)

def build_mail():
    total, used, free = shutil.disk_usage("/")
    total_gb = human_gb(total)
    used_gb  = human_gb(used)
    free_gb  = human_gb(free)
    dyn_threshold = max(15.0, round(total_gb * 0.20, 1))

    status_line = "✅ 空间充足" if free_gb >= dyn_threshold else f"❗️磁盘空间报警：剩余仅 {free_gb:.1f} GB！"

    # inode 体检
    itotal, iused, ifree_pct = inode_stats("/")
    inode_line = f"- 总 inode: {itotal:,}\n- 已用 inode: {iused:,}\n- 可用比例: {ifree_pct:.1f}%   {'✅ inode 充足' if ifree_pct>=20 else '⚠️ inode 偏低(<20%)'}"

    # /var 三个关键目录
    var_moodle = du_h("/var/moodledata")
    var_mysql  = du_h("/var/lib/mysql")
    var_log    = du_h("/var/log")

    # 顶层占用表
    toplevel = top_level_table()

    body = f"""Hi Yongshan,

{status_line}

当前服务器磁盘空间状况：
- 总空间: {total_gb:.1f} GB
- 已用:   {used_gb:.1f} GB
- 剩余:   {free_gb:.1f} GB
- 报警阈值(当前): {dyn_threshold:.1f} GB  (max(15 GB, 20% 总盘))

[ inode 体检 (/ ) ]
{inode_line}

[ /var 重点目录占用 ]
- /var/moodledata: {var_moodle}
- /var/lib/mysql : {var_mysql}
- /var/log       : {var_log}

{toplevel}

请留意空间变化，避免空间不足导致服务中断。
"""
    subject = f"磁盘空间日报：剩余 {free_gb:.1f} GB / 共 {total_gb:.1f} GB"
    return subject, body

def send_mail(subject, body):
    sender = os.getenv("EMAIL_SENDER", "moodle-alerts.com")
    pwd    = os.getenv("EMAIL_PASSWORD", os.getenv("EMAIL_PASS", ""))
    to     = os.getenv("EMAIL_TO") or os.getenv("RECIPIENTS") or os.getenv("DEFAULT_EMAIL_TO", "")
    from_name = os.getenv("EMAIL_FROM_NAME", "Moodle Bot")
    smtp_host = os.getenv("SMTP_SERVER", os.getenv("SMTP_HOST", "smtp.gmail.com"))
    smtp_port = int(os.getenv("SMTP_PORT", "587"))

    if not (sender and pwd and to):
        print("[!] Missing email config; check /etc/moodle-notify.env")
        return

    msg = MIMEText(body, 'plain', 'utf-8')
    msg['From'] = formataddr((from_name, sender))
    msg['To'] = to
    msg['Subject'] = subject

    try:
        s = smtplib.SMTP(smtp_host, smtp_port, timeout=20)
        s.starttls()
        s.login(sender, pwd)
        s.sendmail(sender, [to], msg.as_string())
        s.quit()
        print(f"[+] Alert email sent: {subject}")
    except Exception as e:
        print(f"[!] Failed to send alert email: {e}")

def main():
    load_env()
    subject, body = build_mail()
    send_mail(subject, body)

if __name__ == "__main__":
    main()
