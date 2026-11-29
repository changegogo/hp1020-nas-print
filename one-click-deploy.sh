#!/bin/sh
# ============================================================
# HP LaserJet 1020 Plus 一键部署（从零到断电自动可打印）
# 用法：
#   1. 把 sihp1020.dl 放到本脚本同一目录
#   2. root 执行： sh one-click-deploy.sh
# 容器名固定 cups；固件文件名固定 sihp1020.dl。
# ============================================================
set -e
CONTAINER=cups
QUEUE=HP1020
USB_ID=03f0:2b17
DIR=$(cd "$(dirname "$0")" && pwd)
FIRMWARE="$DIR/sihp1020.dl"

echo "=========================================="
echo " HP1020 一键部署"
echo " 目录: $DIR"
echo "=========================================="

# 1) 前置检查
[ -f "$FIRMWARE" ] || { echo "[错误] 缺少 $FIRMWARE，请先下载固件放到此目录"; exit 1; }
ls -lh "$FIRMWARE"
command -v docker >/dev/null || { echo "[错误] 未检测到 docker，请先安装 Docker"; exit 1; }

echo "[信息] 等待打印机就绪（USB 须插好、开机绿灯稳定）..."
for i in 1 2 3 4 5 6; do
  lsusb 2>/dev/null | grep -qi "$USB_ID" && break
  echo "  等待中 ($i/6)..."
  sleep 5
done
lsusb 2>/dev/null | grep -qi "$USB_ID" || { echo "[错误] 未发现打印机 USB ($USB_ID)"; exit 1; }
echo "[OK] 宿主机已识别打印机"

# 2) 目录 + 固件
mkdir -p "$DIR/config" "$DIR/firmware"
cp -f "$FIRMWARE" "$DIR/firmware/sihp1020.dl"
chmod 644 "$DIR/firmware/sihp1020.dl"

# 3) compose
cat > "$DIR/docker-compose.yml" <<'COMPOSE'
services:
  cups:
    image: anujdatar/cups:latest
    container_name: cups
    restart: always
    privileged: true
    network_mode: host
    devices:
      - /dev/bus:/dev/bus
    volumes:
      - /var/run/dbus:/var/run/dbus
      - ./config:/etc/cups
      - ./firmware:/usr/share/foo2zjs/firmware
    environment:
      - CUPSADMIN=admin
      - CUPSPASSWORD=CHANGE_ME_SET_YOUR_OWN
      - TZ=Asia/Shanghai
COMPOSE

# 4) 注入脚本（base64，避免转义）
cat > "$DIR/inject-on-change.sh.b64" <<'EOF'
IyEvYmluL3NoCiMgSFAgMTAyMCBmaXJtd2FyZSBpbmplY3Qgb24gVVNCIHJlLWVudW1lcmF0aW9uICh2NSBwb3J0YWJsZSkuCiMg
UnVucyBldmVyeSBtaW51dGUgZnJvbSBjcm9uOyBpbmplY3RzIG9ubHkgd2hlbiBwcmludGVyIHJlLWVudW1lcmF0ZXMuCiMgR3Vh
cmRzOiBmbG9jayAobm8gb3ZlcmxhcCksIGtpbGwgc3RhbGUgYmFja2VuZCwgdGltZW91dCAobm8gaGFuZyksCiMgICAgICAgICBS
RUNSRUFURSB0aGUgc3RhbGUgVVNCIGRldmljZSBub2RlIGluc2lkZSB0aGUgY29udGFpbmVyLgojIFBPUlRBQkxFOiBsb2NhbCBw
YXRocyBkZXJpdmVkIGZyb20gc2NyaXB0IGRpcjsgZGV2aWNlIFVSSSByZWFkIGZyb20gbHBpbmZvCiMgICAgICAgICAgIGF0IHJ1
bnRpbWUsIHNvIG5vIGhhcmRjb2RlZCBzZXJpYWwgbnVtYmVyLgpESVI9JChjZCAiJChkaXJuYW1lICIkMCIpIiAmJiBwd2QpCkxP
Rz0kRElSL2Z3LWluamVjdC5sb2cKU1RBVEU9JERJUi8udXNiLXN0YXRlCkxPQ0s9JERJUi8uaW5qZWN0LmxvY2sKCmlmIGNvbW1h
bmQgLXYgZmxvY2sgPi9kZXYvbnVsbCAyPiYxOyB0aGVuCiAgZXhlYyA5PiIkTE9DSyIKICBmbG9jayAtbiA5IHx8IGV4aXQgMApm
aQoKREVWPSQobHN1c2IgMj4vZGV2L251bGwgfCBncmVwIC1pICcwM2YwOjJiMTcnIHwgaGVhZCAtMSkKaWYgWyAteiAiJERFViIg
XTsgdGhlbgogIHJtIC1mICIkU1RBVEUiCiAgZWNobyAiJChkYXRlICcrJUg6JU06JVMnKSBwcmludGVyIG9mZmxpbmUsIHN0YXRl
IGNsZWFyZWQiID4+ICIkTE9HIgogIGV4aXQgMApmaQoKU0lHPSQoZWNobyAiJERFViIgfCBhd2sgJ3twcmludCAkMiItIiQ0fScp
CkxBU1Q9JChjYXQgIiRTVEFURSIgMj4vZGV2L251bGwpCmlmIFsgIiRTSUciID0gIiRMQVNUIiBdOyB0aGVuCiAgZXhpdCAwCmZp
CgplY2hvICIkKGRhdGUgJyslSDolTTolUycpIHJlLWVudW1lcmF0ZWQgKCRTSUcpLCB3YWl0IDEycyB0aGVuIGZpeCBub2RlICsg
aW5qZWN0IiA+PiAiJExPRyIKc2xlZXAgMTIKCkI9JChlY2hvICIkREVWIiB8IGF3ayAne3ByaW50ICQyfScpCk49JChlY2hvICIk
REVWIiB8IGF3ayAne3ByaW50ICQ0fScgfCB0ciAtZCAnOicpClA9L2Rldi9idXMvdXNiLyRCLyROCkhOT0RFPSQobHMgLWwgIiRQ
IiAyPi9kZXYvbnVsbCkKaWYgWyAtbiAiJEhOT0RFIiBdOyB0aGVuCiAgQT0kKGVjaG8gIiRITk9ERSIgfCBhd2sgJ3twcmludCAk
NX0nIHwgdHIgLWQgJywnKQogIE09JChlY2hvICIkSE5PREUiIHwgYXdrICd7cHJpbnQgJDZ9JykKICBkb2NrZXIgZXhlYyBjdXBz
IHNoIC1jICJta2RpciAtcCAvZGV2L2J1cy91c2IvJEI7IGlmIFsgISAtZSAkUCBdOyB0aGVuIG1rbm9kICRQIGMgJEEgJE07IGZp
OyBjaG93biByb290OmxwICRQOyBjaG1vZCA2NjQgJFAiCiAgZWNobyAiJChkYXRlICcrJUg6JU06JVMnKSBub2RlIGZpeGVkOiAk
UCBtYWpvcj0kQSBtaW5vcj0kTSIgPj4gIiRMT0ciCmVsc2UKICBlY2hvICIkKGRhdGUgJyslSDolTTolUycpIGhvc3Qgbm9kZSBt
aXNzaW5nOiAkUCIgPj4gIiRMT0ciCmZpCgpkb2NrZXIgZXhlYyBjdXBzIGtpbGxhbGwgLTkgdXNiIDI+L2Rldi9udWxsCgpVUkk9
JChkb2NrZXIgZXhlYyBjdXBzIGxwaW5mbyAtdiAyPi9kZXYvbnVsbCB8IGdyZXAgLW8gJ3VzYjovL0hQL0xhc2VySmV0JTIwMTAy
MFteIF0qJyB8IGhlYWQgLTEpClsgLXogIiRVUkkiIF0gJiYgVVJJPSd1c2I6Ly9IUC9MYXNlckpldCUyMDEwMjA/c2VyaWFsPVNF
UklBTFhYWFgnCk9VVD0kKHRpbWVvdXQgMzUgZG9ja2VyIGV4ZWMgY3VwcyBzaCAtYyAiREVWSUNFX1VSST1cIiRVUklcIiAvdXNy
L2xpYi9jdXBzL2JhY2tlbmQvdXNiIDEgMSAxIDEgJycgL3Vzci9zaGFyZS9mb28yempzL2Zpcm13YXJlL3NpaHAxMDIwLmRsIiAy
PiYxKQplY2hvICIkT1VUIiA+PiAiJExPRyIKCmlmIGVjaG8gIiRPVVQiIHwgZ3JlcCAtcSAnU2VudCAxMjYxNTEnOyB0aGVuCiAg
ZWNobyAiJFNJRyIgPiAiJFNUQVRFIgogIGVjaG8gIiQoZGF0ZSAnKyVIOiVNOiVTJykgaW5qZWN0IE9LLCBzdGF0ZSBzYXZlZCIg
Pj4gIiRMT0ciCmVsc2UKICBybSAtZiAiJFNUQVRFIgogIGVjaG8gIiQoZGF0ZSAnKyVIOiVNOiVTJykgaW5qZWN0IGZhaWxlZCwg
d2lsbCByZXRyeSBuZXh0IG1pbnV0ZSIgPj4gIiRMT0ciCmZpCg==
EOF
base64 -d "$DIR/inject-on-change.sh.b64" > "$DIR/inject-on-change.sh"
chmod +x "$DIR/inject-on-change.sh"
sh -n "$DIR/inject-on-change.sh" || { echo "[错误] 注入脚本语法错误"; exit 1; }
echo "[OK] 配置文件已就绪"

# 5) 启动容器
echo "[信息] 启动 CUPS 容器..."
cd "$DIR"
docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
if docker compose version >/dev/null 2>&1; then
  docker compose up -d
else
  docker-compose up -d
fi
sleep 15
docker ps --format '{{.Names}}' | grep -qx "$CONTAINER" || { echo "[错误] 容器启动失败"; docker logs "$CONTAINER" | tail -20; exit 1; }
echo "[OK] 容器已启动"
docker exec "$CONTAINER" chmod 4755 /usr/lib/cups/backend/usb 2>/dev/null || true

# 6) 等 CUPS 识别 USB
echo "[信息] 等待 CUPS 识别 USB 设备..."
DEV_URI=""
for i in 1 2 3 4 5 6; do
  DEV_URI=$(docker exec "$CONTAINER" lpinfo -v 2>/dev/null | grep -o 'usb://HP/LaserJet%201020[^ ]*' | head -1 || true)
  [ -n "$DEV_URI" ] && break
  sleep 5
done
if [ -z "$DEV_URI" ]; then
  echo "[错误] CUPS 未识别到 USB 设备，当前 lpinfo -v："
  docker exec "$CONTAINER" lpinfo -v 2>/dev/null | grep -i -E 'usb|hp' || true
  echo "处理：拔插 USB、绿灯稳定 60 秒后重跑本脚本；或换 USB 口/数据线"
  exit 1
fi
echo "[OK] 设备 URI: $DEV_URI"

# 7) 命令行添加打印队列（无需网页）
PPD=$(docker exec "$CONTAINER" lpinfo -m 2>/dev/null | grep -i '1020' | grep -i 'foo2zjs' | head -1 | awk '{print $1}' || true)
[ -z "$PPD" ] && PPD=$(docker exec "$CONTAINER" lpinfo -m 2>/dev/null | grep -i 'LaserJet_1020' | head -1 | awk '{print $1}' || true)
echo "[信息] 驱动 PPD: $PPD"
docker exec "$CONTAINER" lpadmin -p "$QUEUE" -E -v "$DEV_URI" -m "$PPD" -o PageSize=A4 2>&1 || echo "[警告] 自动建队列失败，请到 CUPS 网页手动添加"
docker exec "$CONTAINER" cupsenable "$QUEUE" 2>/dev/null || true
docker exec "$CONTAINER" cupsaccept "$QUEUE" 2>/dev/null || true
echo "[OK] 队列 $QUEUE 就绪"

# 8) 补节点 + 注入固件
echo "[信息] 补建 USB 节点并注入固件..."
HD=$(lsusb 2>/dev/null | grep -i "$USB_ID" | head -1)
B=$(echo "$HD" | awk '{print $2}')
N=$(echo "$HD" | awk '{print $4}' | tr -d ':')
P=/dev/bus/usb/$B/$N
L=$(ls -l "$P" 2>/dev/null)
if [ -n "$L" ]; then
  A=$(echo "$L" | awk '{print $5}' | tr -d ',')
  M=$(echo "$L" | awk '{print $6}')
  docker exec "$CONTAINER" sh -c "mkdir -p /dev/bus/usb/$B; if [ ! -e $P ]; then mknod $P c $A $M; fi; chown root:lp $P; chmod 664 $P"
fi
docker exec "$CONTAINER" killall -9 usb 2>/dev/null || true
timeout 35 docker exec "$CONTAINER" sh -c "DEVICE_URI=\"$DEV_URI\" /usr/lib/cups/backend/usb 1 1 1 1 '' /usr/share/foo2zjs/firmware/sihp1020.dl" 2>&1 || true

# 9) 打印测试页
echo "[信息] 打印测试页（请确认出纸）..."
docker exec "$CONTAINER" lp -d "$QUEUE" /usr/share/cups/data/testprint 2>&1 || true

# 10) cron 自动注入
if ! crontab -l 2>/dev/null | grep -q inject-on-change; then
  (crontab -l 2>/dev/null; echo "* * * * * sh $DIR/inject-on-change.sh") | crontab -
fi
echo "[OK] cron 自动注入已配置"

echo "=========================================="
echo " 部署完成！刚才应打印出一张测试页。"
echo " 断电/重插后约 1 分钟自动注入，无需手动。"
echo " 日志: tail -f $DIR/fw-inject.log"
echo "=========================================="
