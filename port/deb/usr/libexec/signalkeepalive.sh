#!/bin/sh
# Signal iOS 13 port - keep-alive.
# Signal decrypts push payloads in its Notification Service Extension and pumps the
# websocket from the app process. If the app has been jetsammed/crashed, nothing
# decrypts until it runs again, so nudge it back up (rate limited to once / 10 min).
APPID=org.whispersystems.signal
LOG=/var/mobile/Library/Logs/signalkeepalive.log
mkdir -p /var/mobile/Library/Logs; touch "$LOG"; chown mobile:mobile "$LOG" 2>/dev/null

# PORT: the Odyssey/Procursus bootstrap on the target has no pgrep (and no lua), so the
# old pgrep check always said "not running": uiopen yanked Signal to the foreground every
# 2 min, even while it was open, and since the post-launch check failed too, the 10-min
# rate limit was never recorded. ps(1) and grep are present.
running() { ps -A -o command= 2>/dev/null | grep -q '[S]ignal\.app/Signal$'; }

# uiopen is present on this device; open/sblaunch are not.
# It needs --bundleid: a bare "uiopen <id>" exits 0 and launches nothing.
launch() {
  /usr/bin/uiopen --bundleid "$APPID" >/dev/null 2>&1 || return 1
  sleep 5; running
}

FILE=/tmp/.signalkeepalive.last
while true; do
  sleep 120
  [ -f /var/mobile/Library/Preferences/com.justin.signalkeepalive.disabled ] && continue
  running && continue
  NOW=$(date +%s)
  LAST=$(cat "$FILE" 2>/dev/null || echo 0)
  [ $((NOW - LAST)) -ge 600 ] || continue
  # rate-limit every attempt, not only successful ones (a locked phone fails every time)
  echo "$NOW" > "$FILE"
  if launch; then
    echo "$(date) relaunched $APPID" >> "$LOG"
  else
    echo "$(date) relaunch failed (phone locked?)" >> "$LOG"
  fi
done
