#!/bin/sh
# ============================================================
# 飞书打印桥接 一键部署
# 前提：已在飞书开放平台建好应用，拿到 App ID / App Secret。
# 用法：
#   1. 编辑同目录 config.json，填入 app_id / app_secret
#   2. root 执行： sh deploy-feishu.sh
# 脚本会自动检测 CUPS 队列名并写入 config.json，然后构建并启动桥接容器。
# ============================================================
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
cd "$DIR"

echo "=========================================="
echo " 飞书打印桥接部署"
echo "=========================================="

# 1) docker 检查
command -v docker >/dev/null || { echo "[错误] 未检测到 docker，请先安装 Docker"; exit 1; }

# 2) config.json 检查
if [ ! -f config.json ]; then
  cp config.example.json config.json
  echo "[提示] 已由模板生成 config.json，请填入真实 App ID / App Secret 后重新运行本脚本"
  exit 1
fi
if grep -q 'cli_xxxxxxxx' config.json; then
  echo "[错误] config.json 仍为模板，请先填入真实 App ID / App Secret"
  echo "  编辑命令： vi $DIR/config.json"
  exit 1
fi

# 3) 自动检测 CUPS 队列名并写入 config.json
QUEUE=$(docker exec cups lpstat -p 2>/dev/null | awk '{print $2}' | head -1 || true)
if [ -n "$QUEUE" ]; then
  sed -i "s/\"printer_name\": *\"[^\"]*\"/\"printer_name\": \"$QUEUE\"/" config.json
  echo "[OK] 已自动设置打印队列: $QUEUE"
else
  echo "[警告] 未检测到 CUPS 队列；请确认 cups 容器在运行，否则用 config.json 里的 printer_name"
fi

# 4) 构建并启动
echo "[信息] 构建并启动飞书桥接容器（首次需联网下载 LibreOffice + lark-oapi，约 200~400MB / 5~15 分钟，请耐心等）..."
docker compose up -d --build

# 5) 等待启动
sleep 6
if docker ps --format '{{.Names}}' | grep -qx 'feishu-print'; then
  echo "[OK] 容器 feishu-print 已启动"
else
  echo "[错误] 容器启动失败，日志："
  docker logs feishu-print 2>&1 | tail -30
  exit 1
fi

echo ""
echo "--- 启动日志（确认长连接是否建立）---"
docker logs feishu-print 2>&1 | tail -20
echo ""
echo "=========================================="
echo " 下一步："
echo " 1. 上面日志出现 'connected to wss://...' = 长连接已建立"
echo " 2. 回飞书后台：事件订阅 → 订阅方式选'使用长连接接收事件'→ 保存"
echo " 3. 添加事件 im.message.receive_v1，然后发布版本"
echo " 4. 手机飞书私聊机器人，发一个 PDF 或 Word(docx) 测试打印（Office 会自动转 PDF）"
echo " 查看实时日志： docker logs -f feishu-print"
echo "=========================================="
