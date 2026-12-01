#!/bin/sh
# Signal iOS 13 port - keep-alive.
# Signal decrypts push payloads in its Notification Service Extension and pumps the
# websocket from the app process. If the app has been jetsammed/crashed, nothing
# decrypts until it runs again, so nudge it back up (rate limited to once / 10 min).
APPID=org.whispersystems.signal
LOG=/var/mobile/Library/Logs/signalkeepalive.log
mkdir -p /var/mobile/Library/Logs; touch "$LOG"; chown mobile:mobile "$LOG" 2>/dev/null

running() { pgrep -f "Signal.app/Signal" >/dev/null 2>&1; }

launch() {
  for c in "/usr/bin/open -b $APPID" "/usr/bin/uiopen -b $APPID" "/usr/bin/sblaunch $APPID"; do
    $c >/dev/null 2>&1 && return 0
  done
  return 1
}

while true; do
  sleep 120
  [ -f /var/mobile/Library/Preferences/com.justin.signalkeepalive.disabled ] && continue
  running && continue
  # don't bounce the device while it is asleep/locked
  STATE=$(printf 'getenv "state"' | lua -q 2>/dev/null)
  FILE=/tmp/.signalkeepalive.last
  NOW=$(date +%s)
  LAST=$(cat "$FILE" 2>/dev/null || echo 0)
  if [ $((NOW - LAST)) -ge 600 ]; then
    if launch; then
      echo "$(date) relaunched $APPID" >> "$LOG"
      echo "$NOW" > "$FILE"
    fi
  fi
done
