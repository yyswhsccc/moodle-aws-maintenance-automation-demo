#!/usr/bin/env bash
# >>> load /etc/moodle-notify.env >>>
[ -f /etc/moodle-notify.env ] && set -a && . /etc/moodle-notify.env && set +a
: "${EMAIL_SENDER:?set in /etc/moodle-notify.env}"
: "${EMAIL_PASSWORD:?set in /etc/moodle-notify.env}"
: "${SMTP_SERVER:=smtp.gmail.com}"
: "${SMTP_PORT:=587}"
# <<< load /etc/moodle-notify.env <<<
set -euo pipefail

REGION="ca-central-1"
INSTANCE="CouragetoactMoodleVersion2"
TODAY_UTC="$(date -u +%F)"
TARGET="manual-${INSTANCE}-${TODAY_UTC}"
RUN_ID="$(date -u +%F_%H%M%S)"

# ===== Email Config =====
EMAIL="ops-team.com"
# MOVED_TO_ENV: EMAIL_SENDER=...
# MOVED_TO_ENV: EMAIL_PASS=...
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587
MAIL_TMP="/tmp/cleanup_mail_${RUN_ID}.eml"

log() { echo "[$(date -u '+%F %T UTC')] $*"; }

send_mail() {
  local subject="$1"
  local body="$2"
  : > "$MAIL_TMP"
  {
    echo "From: \"$EMAIL_SENDER\" <$EMAIL_SENDER>"
    echo "To: <$EMAIL>"
    echo "Subject: $subject"
    echo "MIME-Version: 1.0"
    echo "Content-Type: text/plain; charset=\"UTF-8\""
    echo
    printf "%s\n" "$body"
  } >> "$MAIL_TMP"

  set +e
  curl --silent --show-error --ssl-reqd \
    --url "smtp://${SMTP_SERVER}:${SMTP_PORT}" \
    --user "${EMAIL_SENDER}:${EMAIL_PASS}" \
    --mail-from "${EMAIL_SENDER}" \
    --mail-rcpt "${EMAIL}" \
    --upload-file "$MAIL_TMP" >>/dev/null 2>&1
  local rc=$?
  set -e
  rm -f "$MAIL_TMP" || true
  if [[ $rc -eq 0 ]]; then
    log "Mail sent: \"$subject\""
  else
    log "Mail FAILED (rc=$rc): \"$subject\""
  fi
  return $rc
}

# 将各种格式的时间转成 epoch（整数秒）
to_epoch() {
  local s="${1:-}"
  [[ -z "$s" ]] && return 1
  case "$s" in
    # 纯数字（可能带小数）
    *[!0-9.]*)
      # RFC3339 / 可读时间
      date -u -d "$s" +%s 2>/dev/null || return 1
      ;;
    *)
      # 数字：去掉小数部分
      s="${s%%.*}"
      [[ -z "$s" ]] && return 1
      echo "$s"
      ;;
  esac
}

# 1) 复制“最新自动快照”为“手动快照”
log "Copying auto snapshot to manual: ${TARGET}"
OUT="$(aws lightsail copy-snapshot \
  --region "$REGION" \
  --source-region "$REGION" \
  --source-resource-name "$INSTANCE" \
  --target-snapshot-name "$TARGET" \
  --use-latest-restorable-auto-snapshot
)"

# 解析 operationId 和 createdAt（用 python 避免依赖 jq）
OPID="$(python3 - "$OUT" <<'PY'
import sys, json
j=json.loads(sys.argv[1])
ops=j.get("operations") or []
print(ops[0].get("id","")) if ops else print("")
PY
)"
CREATED_RAW="$(python3 - "$OUT" <<'PY'
import sys, json
j=json.loads(sys.argv[1])
ops=j.get("operations") or []
print(str(ops[0].get("createdAt",""))) if ops else print("")
PY
)"

CREATED_EPOCH="$(to_epoch "$CREATED_RAW" || echo "")"
if [[ -n "$CREATED_EPOCH" ]]; then
  CREATED_HUMAN="$(date -u -d "@$CREATED_EPOCH" '+%F %T UTC')"
else
  CREATED_HUMAN="$CREATED_RAW"
fi
log "CopySnapshot started: opId=${OPID:-N/A}, createdAt=${CREATED_HUMAN}"

echo "Created manual snapshot: $TARGET"

# 2) 清理超过 N 天的手动快照
RETENTION_DAYS=14
cutoff="$(date -u -d "-${RETENTION_DAYS} days" +%s)"
DELETED_LIST=""

# 直接用 JSON 输出，逐个解析
SNAP_JSON="$(aws lightsail get-instance-snapshots --region "$REGION" --output json)"
# 用 python 过滤名字前缀为 manual-INSTANCE- 的条目，输出 name \t createdAt(epoch)
while IFS=$'\t' read -r name epoch; do
  [[ -z "${name:-}" || -z "${epoch:-}" ]] && continue
  if (( epoch < cutoff )); then
    aws lightsail delete-instance-snapshot --region "$REGION" --instance-snapshot-name "$name"
    DELETED_LIST+=$'\n'"- ${name} ($(date -u -d "@$epoch" '+%F %T UTC'))"
  fi
done < <(python3 - "$SNAP_JSON" "$INSTANCE" <<'PY'
import sys, json, re, time, datetime
j=json.loads(sys.argv[1])
inst=sys.argv[2]
prefix=f"manual-{inst}-"
def to_epoch(v):
    if v is None: return ""
    # v 可能是 float/int（epoch）或 RFC3339 字符串
    if isinstance(v,(int,float)):
        return str(int(v))
    s=str(v)
    try:
        return str(int(float(s)))
    except:
        try:
            # 2025-08-19T00:00:00.000Z
            dt=datetime.datetime.fromisoformat(s.replace("Z","+00:00"))
            return str(int(dt.timestamp()))
        except:
            return ""
for snap in j.get("instanceSnapshots",[]):
    name=snap.get("name","")
    if not name.startswith(prefix): continue
    e=to_epoch(snap.get("createdAt"))
    if e:
        print(f"{name}\t{e}")
PY
)

# 3) 发邮件汇总
BODY="Lightsail manual snapshot copy succeeded.

Region: ${REGION}
Instance: ${INSTANCE}
Created snapshot: ${TARGET}
Operation ID: ${OPID:-N/A}
Started at: ${CREATED_HUMAN}

Retention policy: keep ${RETENTION_DAYS} days for manual snapshots.
Deleted old manual snapshots:${DELETED_LIST:-$'\n(none)'}"

send_mail "✅ Lightsail snapshot copied: ${TARGET}" "$BODY" || true


