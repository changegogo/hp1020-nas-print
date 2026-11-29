# 飞书手机远程打印配置指南

手机飞书发一个 PDF/图片/**Word/Excel/PPT** → 机器人收到 → 下载文件 →（Office 自动转 PDF）→ 提交 CUPS → HP 1020 出纸。

> **Office 文件（doc/docx/xls/xlsx/ppt/pptx）已支持自动转换**：桥接容器内置 LibreOffice，收到后自动转成 PDF 再打印，手机端**不用再手动另存为 PDF**。中文试卷用 Noto CJK 字体，转出来不乱码。

**无需公网 IP、无需内网穿透**：NAS 上的桥接程序主动连飞书（WebSocket 长连接），飞书把消息推给它。

## 前置条件

- CUPS 容器已跑通，能正常打印（见 `DEPLOY-GUIDE.md`），打印队列名记下来（如 `HP1020`）
- 有一个飞书账号，能创建企业自建应用（个人版飞书也可创建自建应用）

---

## 第一部分：飞书开放平台配置（网页操作）

### 1. 创建应用

1. 打开 https://open.feishu.cn/app ，用飞书扫码登录
2. 「创建企业自建应用」→ 填名称（如 `打印机`）→ 创建
3. 进入应用 →「添加应用能力」→ 添加「**机器人**」

### 2. 拿凭证

「凭证与基础信息」页记下：
- **App ID**：`cli_xxxxxxxx`
- **App Secret**：`xxxxxxxx`（只显示一次，复制保存好）

### 3. 开通权限

「权限管理」→ 开通以下权限（搜名字勾选）：

| 权限 | 用途 |
|---|---|
| `im:message` | **下载消息里的文件资源**（最关键，缺了报 400 / code 99991672） |
| `im:resource` | 下载文件/图片资源本体（缺了下载会 403） |
| `im:message.p2p_msg:readonly` | 读取单聊消息（私聊发文件） |
| `im:message.group_at_msg:readonly` | 读取群聊中 @机器人 的消息 |
| `im:message:send_as_bot` | 以机器人身份回消息（回执） |

> `im:message` 是下载文件的前置权限，必须开。若找不到某个权限名，把包含 `im:message`、`im:resource` 的相关权限都勾上即可。
> **每次新增/修改权限后，必须重新「创建版本 → 发布」，否则不生效。**

### 4. 关键顺序：先启动桥接，再订阅事件

> ⚠️ **飞书后台保存"长连接"订阅方式时，会探测你的客户端是否在线。顺序反了会保存失败。**
> 所以：**先部署并启动桥接容器（见第二部分），看到日志 `connected to wss://...` 后，再回到这里做订阅。**

### 5. 订阅事件（接上一步之后）

1. 「事件与回调 / 事件订阅」→ 订阅方式选「**使用长连接接收事件**」→ 保存
2. 「添加事件」→ 搜 `im.message.receive_v1`（接收消息 v2.0）→ 添加

### 6. 发布版本（必须）

「版本管理与发布」→ 创建版本 → 填版本号 → **发布**。
> 不发布，权限和事件订阅都不生效！

---

## 第二部分：部署桥接程序（NAS 上操作）

### 1. 放配置文件

把 `feishu/` 整个目录放到 NAS（与 `cups/` 同级即可）。编辑 `config.json` 填入凭证：

```json
{
  "app_id": "cli_你的AppID",
  "app_secret": "你的AppSecret",
  "printer_name": "HP1020",
  "allowed_ext": [".pdf", ".png", ".jpg", ".jpeg", ".txt", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx"],
  "auto_print": true,
  "reply_on_print": true
}
```

> `printer_name` 会被部署脚本自动检测覆盖为你 CUPS 里的实际队列名，也可手动填。

### 2. 一键部署

```bash
cd <feishu目录>
sh deploy-feishu.sh
```

脚本会：检测 CUPS 队列名 → 构建镜像（首次联网装 `lark-oapi`）→ 启动容器 → 打印启动日志。
看到 `connected to wss://...` = 长连接已建立。

### 3. 回到飞书后台完成订阅

按第一部分第 4、5、6 步：保存长连接订阅 → 添加 `im.message.receive_v1` → 发布版本。

---

## 第三部分：手机使用

1. 飞书搜索你建的机器人（如 `打印机`）→ 进入**私聊**
2. 直接发一个 **PDF / 图片 / TXT / Word(doc/docx) / Excel(xls/xlsx) / PPT(ppt/pptx)** 文件
3. 机器人回一条「已提交打印：xxx（已自动转 PDF）」= 成功，打印机出纸

> **群聊**：需在群里 @机器人 并引用文件；私聊最省事，推荐私聊。
> **Office 文件直接发就行**，桥接程序会自动转 PDF（约十几秒），无需手动另存。手机端发 docx 试卷即可直接打印。

---

## 常见问题

| 现象 | 原因 | 解决 |
|---|---|---|
| 飞书后台保存长连接失败 | 桥接客户端没在线 | 先跑 `deploy-feishu.sh`，看到 `connected to wss://...` 再保存 |
| 搜不到机器人 | 应用未发布 / 机器人能力没加 | 完成第一部分第 1、6 步 |
| 收到消息没反应 | 事件没订阅 / 没发文件 | 确认 `im.message.receive_v1` 已订阅、发的是文件/图片消息 |
| 下载报 403 | 缺 `im:resource` 权限 | 开通该权限并重新发布版本 |
| 下载报 400 / `code 99991672`（Access denied，需要 `im:message.history:readonly` 等） | 缺 `im:message` 权限 | 开通 `im:message`（或 `im:message:readonly`）→ **重新发布版本** → 重发文件 |
| 提示「类型不支持」 | 扩展名不在白名单 | 支持 pdf/图片/txt/doc/docx/xls/xlsx/ppt/pptx；其他格式请先转 PDF |
| Office 打印失败：`Office 转 PDF 失败` | LibreOffice 未装好 / 文件损坏 | 确认镜像含 libreoffice（重建镜像）；或先把文件另存为 PDF 再发 |
| 转出的 PDF 中文乱码 | 缺中文字体 | 镜像已含 `fonts-noto-cjk`；若仍乱码，重建镜像 |
| 提示「打印失败: lp 提交失败」 | CUPS 队列名不对 / 队列不存在 | `docker exec cups lpstat -p` 看队列名，改 config.json 重启容器 |
| 提交了但不出纸 | 固件丢失（断电重启过） | 等 cron 自动注入（约 1 分钟），或跑 `fix-node-inject.sh` |
| 打印重复 | 飞书 3 秒超时重推 | 已内置 message_id 去重，若仍重复看日志 |

查看实时日志：

```bash
docker logs -f feishu-print
```

改配置后重启生效：

```bash
cd <feishu目录> && docker compose restart
```

---

## 原理与文件

```
手机飞书发文件
   │ WebSocket 长连接（无需公网IP）
   ▼
桥接容器 feishu-print
   ├─ 收到事件 → 线程池异步处理（3秒内先返回，避免重推）
   ├─ REST API 下载文件（im:resource 权限）
   ├─ Office 文件 → LibreOffice 自动转 PDF（含中文字体）
   ├─ lp -h localhost:631 -d <队列> 提交到 CUPS
   └─ REST API 回执消息
   ▼
CUPS 容器 → HP 1020 出纸
```

```
feishu/
├── FEISHU-SETUP.md       本指南
├── deploy-feishu.sh      一键部署脚本
├── bridge.py             桥接主程序（长连接+下载+打印+回执+去重）
├── config.example.json   配置模板
├── config.json           你的配置（填凭证，勿外泄）
├── docker-compose.yml    容器定义（host 网络 + CUPS_SERVER=localhost:631）
├── Dockerfile            镜像（python:3.11-slim + cups-client + LibreOffice + 中文字体）
└── requirements.txt      lark-oapi + requests
```

> 安全：App Secret 不要外泄，config.json 不要传到公开仓库。
