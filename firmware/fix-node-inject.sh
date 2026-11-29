#!/bin/sh
# Fix stale USB device node inside container, then inject firmware.
# Run on NAS host as root. Portable: device URI read from CUPS at runtime.
D=$(lsusb 2>/dev/null | grep -i '03f0:2b17' | head -1)
if [ -z "$D" ]; then echo "printer not found on USB"; exit 1; fi
B=$(echo "$D" | awk '{print $2}')
N=$(echo "$D" | awk '{print $4}' | tr -d ':')
P=/dev/bus/usb/$B/$N
L=$(ls -l "$P" 2>/dev/null)
if [ -z "$L" ]; then echo "host node missing: $P"; exit 1; fi
A=$(echo "$L" | awk '{print $5}' | tr -d ',')
M=$(echo "$L" | awk '{print $6}')
echo "host node $P major=$A minor=$M"
docker exec cups sh -c "mkdir -p /dev/bus/usb/$B; if [ ! -e $P ]; then mknod $P c $A $M; fi; chown root:lp $P; chmod 664 $P"
docker exec cups ls -l "$P"
docker exec cups killall -9 usb 2>/dev/null
URI=$(docker exec cups lpinfo -v 2>/dev/null | grep -o 'usb://HP/LaserJet%201020[^ ]*' | head -1)
[ -z "$URI" ] && URI='usb://HP/LaserJet%201020?serial=SERIALXXXX'
timeout 35 docker exec cups sh -c "DEVICE_URI=\"$URI\" /usr/lib/cups/backend/usb 1 1 1 1 '' /usr/share/foo2zjs/firmware/sihp1020.dl"
