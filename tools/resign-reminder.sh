#!/bin/bash
# 重签到期提醒：每天中午跑一次，剩余 ≤2 天时弹系统通知（不抢焦点、不开窗口）
set -uo pipefail
LOG=/tmp/deskpanel-resign-reminder.log
STATUS=/tmp/deskpanel-resign-status.json
PROF_DIR="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin

say(){ echo "[$(date '+%F %T')] $*" >>"$LOG"; }

expdays() {
  # 取最新一份描述文件，打印剩余天数；失败则输出空
  local f
  f=$(ls -t "$PROF_DIR"/*.mobileprovision 2>/dev/null | head -1) || return 0
  [ -z "${f:-}" ] && return 0
  local exp
  exp=$(security cms -D -i "$f" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null) || return 0
  [ -z "${exp:-}" ] && return 0
  local e
  e=$(date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$exp" +%s 2>/dev/null) || return 0
  echo $(( (e - $(date +%s)) / 86400 ))
}

notify(){ /usr/bin/osascript -e "display notification \"$2\" with title \"$1\"" >/dev/null 2>&1 || true; }

DAYS="${FORCE_DAYS:-$(expdays)}"
if [ -z "${DAYS:-}" ]; then
  # 兜底：按描述文件创建时间 + 7 天估算（免费账号有效期固定 7 天）
  F=$(ls -t "$PROF_DIR"/*.mobileprovision 2>/dev/null | head -1)
  if [ -n "${F:-}" ]; then
    AGE=$(( ($(date +%s) - $(stat -f %m "$F")) / 86400 ))
    DAYS=$(( 7 - AGE ))
    say "有效期读取失败，按文件年龄估算：剩余 $DAYS 天"
  fi
fi
if [ -z "${DAYS:-}" ]; then
  say "无法读取描述文件有效期（稍后重试）"
  printf '{"ok":false,"daysLeft":null,"checkedAt":"%s"}\n' "$(date -u '+%FT%TZ')" >"$STATUS"
  exit 0
fi

printf '{"ok":true,"daysLeft":%s,"checkedAt":"%s"}\n' "$DAYS" "$(date -u '+%FT%TZ')" >"$STATUS"
say "剩余 $DAYS 天"

if [ "$DAYS" -le 0 ]; then
  notify "AXIOM 证书已过期" "App 现在点开就闪退。打开 Xcode ⌘R 重装一次。"
elif [ "$DAYS" -le 2 ]; then
  notify "AXIOM 证书还剩 $DAYS 天" "找空档打开 Xcode（选 iPhone 12）按 ⌘R 重装一次，约 1 分钟。"
fi
exit 0
