#!/bin/zsh
# Schedule the daily run, or change its times, or stop it.
#
#   ./schedule.sh 07:00              one a day
#   ./schedule.sh 07:00 18:00        two a day
#   ./schedule.sh --status           is it on, and when did it last run
#   ./schedule.sh --off              stop it
#
# launchd rather than cron: cron on macOS does not survive sleep well, while
# launchd runs a missed job once the Mac wakes. So a closed lid overnight
# costs nothing, which cron would.

set -u
LABEL="com.lockout.otto-carousel"
DIR="$HOME/Documents/otto-marketing"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

unload() { launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null; }

case "${1:-}" in
  --off)
    unload; rm -f "$PLIST"
    echo "Stopped. Nothing will run on a schedule."
    exit 0 ;;
  --status)
    if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
      echo "Scheduled. Times:"
      /usr/libexec/PlistBuddy -c "Print :StartCalendarInterval" "$PLIST" 2>/dev/null \
        | grep -E 'Hour|Minute' | paste - - | sed 's/Hour = //;s/Minute = //;s/^/  /'
      echo ""
      echo "Last run:"
      tail -3 "$DIR/logs/run.log" 2>/dev/null | sed 's/^/  /' || echo "  never"
    else
      echo "Not scheduled. Turn it on with: ./schedule.sh 07:00"
    fi
    exit 0 ;;
  "")
    echo "Give me at least one time, as HH:MM. Example: ./schedule.sh 07:00 18:00"
    exit 1 ;;
esac

# Build the <dict> per time. launchd takes an array for more than one.
entries=""
for t in "$@"; do
  if [[ ! "$t" =~ ^[0-9]{1,2}:[0-9]{2}$ ]]; then
    echo "Not a time: $t. Use HH:MM, like 07:00."; exit 1
  fi
  h=${t%%:*}; m=${t##*:}
  h=$((10#$h)); m=$((10#$m))
  if (( h > 23 || m > 59 )); then echo "Not a real time: $t"; exit 1; fi
  entries+="    <dict><key>Hour</key><integer>$h</integer><key>Minute</key><integer>$m</integer></dict>
"
done

mkdir -p "$HOME/Library/LaunchAgents" "$DIR/logs"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$DIR/cron.sh</string></array>
  <key>StartCalendarInterval</key>
  <array>
$entries  </array>
  <key>WorkingDirectory</key><string>$DIR</string>
  <key>StandardOutPath</key><string>$DIR/logs/launchd.out</string>
  <key>StandardErrorPath</key><string>$DIR/logs/launchd.err</string>
  <key>RunAtLoad</key><false/>
</dict>
</plist>
PLIST

plutil -lint "$PLIST" >/dev/null || { echo "the plist came out malformed"; exit 1; }

unload
launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null || launchctl load "$PLIST" 2>/dev/null
if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  echo "Scheduled: $*  (every day)"
  echo "One carousel per time. They land in out/ and the queue page rebuilds itself."
  echo ""
  echo "  ./schedule.sh --status     check on it"
  echo "  ./schedule.sh --off        stop it"
else
  echo "launchd did not accept it. Check $PLIST"
  exit 1
fi
