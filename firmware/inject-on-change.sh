#!/bin/sh
# HP 1020 firmware inject on USB re-enumeration (v5 portable).
# Runs every minute from cron; injects only when printer re-enumerates.
# Guards: flock (no overlap), kill stale backend, timeout (no hang),
#         RECREATE the stale USB device node inside the container.
# PORTABLE: local paths derived from script dir; device URI read from lpinfo
#           at runtime, so no hardcoded serial number.
DIR=$(cd "$(dirname "$0")" && pwd)
LOG=$DIR/fw-inject.log
STATE=$DIR/.usb-state
LOCK=$DIR/.inject.lock

if command -v flock >/dev/null 2>&1; then
  exec 9>"$LOCK"
  flock -n 9 || exit 0
fi

DEV=$(lsusb 2>/dev/null | grep -i '03f0:2b17' | head -1)
if [ -z "$DEV" ]; then
  rm -f "$STATE"
  echo "$(date '+%H:%M:%S') printer offline, state cleared" >> "$LOG"
  exit 0
fi

SIG=$(echo "$DEV" | awk '{print $2"-"$4}')
LAST=$(cat "$STATE" 2>/dev/null)
if [ "$SIG" = "$LAST" ]; then
  exit 0
fi

echo "$(date '+%H:%M:%S') re-enumerated ($SIG), wait 12s then fix node + inject" >> "$LOG"
sleep 12

B=$(echo "$DEV" | awk '{print $2}')
N=$(echo "$DEV" | awk '{print $4}' | tr -d ':')
P=/dev/bus/usb/$B/$N
HNODE=$(ls -l "$P" 2>/dev/null)
if [ -n "$HNODE" ]; then
  A=$(echo "$HNODE" | awk '{print $5}' | tr -d ',')
  M=$(echo "$HNODE" | awk '{print $6}')
  docker exec cups sh -c "mkdir -p /dev/bus/usb/$B; if [ ! -e $P ]; then mknod $P c $A $M; fi; chown root:lp $P; chmod 664 $P"
  echo "$(date '+%H:%M:%S') node fixed: $P major=$A minor=$M" >> "$LOG"
else
  echo "$(date '+%H:%M:%S') host node missing: $P" >> "$LOG"
fi

docker exec cups killall -9 usb 2>/dev/null

URI=$(docker exec cups lpinfo -v 2>/dev/null | grep -o 'usb://HP/LaserJet%201020[^ ]*' | head -1)
[ -z "$URI" ] && URI='usb://HP/LaserJet%201020?serial=SERIALXXXX'
OUT=$(timeout 35 docker exec cups sh -c "DEVICE_URI=\"$URI\" /usr/lib/cups/backend/usb 1 1 1 1 '' /usr/share/foo2zjs/firmware/sihp1020.dl" 2>&1)
echo "$OUT" >> "$LOG"

if echo "$OUT" | grep -q 'Sent 126151'; then
  echo "$SIG" > "$STATE"
  echo "$(date '+%H:%M:%S') inject OK, state saved" >> "$LOG"
else
  rm -f "$STATE"
  echo "$(date '+%H:%M:%S') inject failed, will retry next minute" >> "$LOG"
fi
