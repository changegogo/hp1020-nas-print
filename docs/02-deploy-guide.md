# HP LaserJet 1020 Plus 网络打印完整部署指南

> 从零安装 CUPS 到「断电通电自动注入固件、可直接打印」的全过程。
> 面向**任意支持 Docker 的 ARM64 / x86 NAS**（绿联、群晖、威联通、铁威马、unRAID 等）。
> 已在绿联 DH4300 Plus（UGOS Pro / RK3588 / ARM64）上实测跑通。

---

## 一键方案（推荐，换 NAS 首先用这个）

如果嫌分步操作繁琐，用 `one-click-deploy.sh` 一条命令完成全部部署（建目录、写配置、起容器、命令行建打印队列、注入固件、打测试页、配 cron）。

**用法：**

```bash
# 1. 把固件 sihp1020.dl 放到脚本同一目录
# 2. root 执行：
sh <脚本目录>/one-click-deploy.sh
```

脚本会自动等待打印机就绪、检测 USB、用 `lpadmin` 建好队列（无需碰网页），最后打一张测试页。看到出纸即全部完成。断电/重插后由 cron 自动注入，无需手动。

> 一键脚本要求容器名为 `cups`、固件名为 `sihp1020.dl`（与本包一致）。若你的环境不同，用下面的分步方案，或改脚本顶部的变量。
> 一键脚本做了什么、每步的原理，见下方分步说明——**出问题排查时务必看分步章节**。

---

## 目录

1. [先读懂原理（重要）](#1-先读懂原理重要)
2. [适用范围与准备](#2-适用范围与准备)
3. [第一步：安装 Docker 与准备目录](#3-第一步安装-docker-与准备目录)
4. [第二步：准备固件 sihp1020.dl](#4-第二步准备固件-sihp1020dl)
5. [第三步：部署 CUPS 容器](#5-第三步部署-cups-容器)
6. [第四步：确认 USB 设备已被容器识别](#6-第四步确认-usb-设备已被容器识别)
7. [第五步：CUPS 网页添加打印机](#7-第五步cups-网页添加打印机)
8. [第六步：验证打印 + 确认驱动](#8-第六步验证打印--确认驱动)
9. [第七步：配置断电自动注入（核心）](#9-第七步配置断电自动注入核心)
10. [第八步：客户端连接](#10-第八步客户端连接)
11. [验证清单与日常运维](#11-验证清单与日常运维)
12. [故障排查](#12-故障排查)
13. [附录：文件清单与变量速查](#13-附录文件清单与变量速查)

---

## 1. 先读懂原理（重要）

这套方案要解决两个问题，理解了后面每一步为什么这么做就一目了然：

**问题一：HP 1020 Plus 是 GDI 打印机，固件不固化。**
每次打印机断电再上电，固件 `sihp1020.dl` 会丢失。不注入固件时，打印任务会显示"已完成"但**不出纸**。所以每次上电后必须把固件推给打印机。

**问题二：Docker 容器的 `/dev/bus` 是"快照"。**
容器用 `-v /dev/bus:/dev/bus`（或 `--device`）映射 USB 总线时，只把**容器创建那一刻**存在的设备节点拍进容器。打印机断电重插后，USB device 号会变（如 `012 → 013`），宿主机节点是新的，但容器里还留着旧节点，导致 CUPS backend 打不开设备，报 `Failed to open device, code: -4`。

**解决方案（本指南的核心）：**
- CUPS 容器负责网络打印服务（IPP / AirPrint）。
- 宿主机上跑一个 cron 脚本，每分钟检查打印机是否"重新枚举"（device 号变化）：
  - 没变化 → 什么都不做（打印机安静，不吵）。
  - 变化了 → 等 12 秒 → **从宿主机读取新 USB 节点的 major/minor，在容器内 `mknod` 补建节点** → 清掉残留进程 → 用 libusb 注入固件 → 出纸。
- 注入脚本用"自身所在目录"推导所有路径，所以拷到任何 NAS 的任意目录都能跑。

```
  手机/电脑(局域网)              可选：飞书机器人(外网)
        │                              │
   AirPrint / IPP                WebSocket 长连接
        └────────────┬─────────────────┘
                     ▼
         NAS Docker 主机
          ├─ 容器 cups  → CUPS 打印服务（foo2zjs-z1 驱动）
          └─ cron 脚本 inject-on-change.sh → 检测重新枚举→补节点→注入固件
                     │ USB
                     ▼
            HP LaserJet 1020 Plus
```

---

## 2. 适用范围与准备

| 项目 | 要求 |
|---|---|
| NAS | 任意支持 Docker 的机型（ARM64 或 x86_64 均可） |
| 内存 | 建议 ≥ 2GB 可用 |
| 打印机 | HP LaserJet 1020 / 1020 Plus（USB 连接），USB ID `03f0:2b17` |
| 网络 | NAS 与打印客户端在同一局域网 |
| 权限 | 能在 NAS 上以 root 运行命令、编辑 crontab |
| 固件 | `sihp1020.dl`（124KB），需自行获取 |
| 镜像 | `anujdatar/cups`（ARM64 实测可用）；x86 平台也可换其他含 foo2zjs 的 CUPS 镜像 |

> **镜像选择说明**：`anujdatar/cups` 内置 foo2zjs 驱动和 CUPS usb backend，实测能让 1020 的 `usb://` 设备出现在 `lpinfo -v`。
> 群晖/威联通等若用官方 Docker，镜像名相同；若你的平台拉不到该镜像，可用任何包含 `foo2zjs` + CUPS + `/usr/lib/cups/backend/usb` 的镜像替代（后续脚本路径需相应调整）。

---

## 3. 第一步：安装 Docker 与准备目录

1. 在 NAS 套件中心/应用商店安装 **Docker**（群晖叫 Container Manager，威联通叫 Container Station）。
2. 建立一个专用目录，例如 `<你的Docker根目录>/cups`：
   - 绿联示例：`/volume1/docker-pro/cups`
   - 群晖示例：`/volume1/docker/cups`
   - 威联通示例：`/share/Container/cups`
3. 在该目录下建立子目录结构（下文统一用 `$CUPS_DIR` 指代这个目录）：

```bash
CUPS_DIR=/volume1/docker-pro/cups   # ← 改成你的实际路径
mkdir -p "$CUPS_DIR/config" "$CUPS_DIR/firmware"
```

> 下文所有命令里的 `<CUPS_DIR>` / `/volume1/docker-pro/cups` 都指这个目录，请按你的实际情况替换。

---

## 4. 第二步：准备固件 sihp1020.dl

固件是打印机的"驱动本体"，必须放到 `$CUPS_DIR/firmware/sihp1020.dl`。

获取方式（任选其一）：
- 从 foo2zjs 项目下载 `sihp1020.tar.gz`，解包后若得到 `sihp1020.img`，用 `arm2hpdl sihp1020.img > sihp1020.dl` 转换。
- 直接从社区/网盘搜现成的 `sihp1020.dl`（约 124KB）。

放入目录：

```bash
ls -l "$CUPS_DIR/firmware/sihp1020.dl"   # 确认文件存在，约 124K
```

> 文件名必须是 `sihp1020.dl`，脚本里写死了这个名字。

---

## 5. 第三步：部署 CUPS 容器

在 `$CUPS_DIR` 下创建 `docker-compose.yml`，内容如下：

```yaml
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
```

关键参数说明：

| 参数 | 作用 |
|---|---|
| `image: anujdatar/cups` | 内置 foo2zjs 驱动，识别 1020 的 usb backend |
| `privileged: true` | 容器访问 USB 硬件必需 |
| `network_mode: host` | 用主机网络，IPP/AirPrint 端口 631 直接可达 |
| `devices: /dev/bus:/dev/bus` | 映射 USB 总线。**注意**：映射整个 `/dev/bus` 而非 `/dev/bus/usb` 子目录（部分 NAS 上子目录映射不生效） |
| `volumes ./config` | CUPS 配置持久化（打印机队列定义不会丢） |
| `volumes ./firmware` | 固件挂载到容器，注入脚本从这里读 |
| `CUPSADMIN/PASSWORD` | CUPS 网页管理账号，默认 admin / 你设置的强密码 |

> **部署前先改口令** 把 compose 里的 `CUPSPASSWORD=CHANGE_ME_SET_YOUR_OWN` 换成你自己的强密码（至少 12 位，字母数字混合），再用网页登录管理。这个占位符只是提醒，直接部署会导致用占位符当密码。

### 容器创建时机（关键）

> **打印机必须先把 USB 插好、开机、绿灯稳定 60 秒，再创建容器。**
> 因为容器创建时才把当时的 USB 节点拍进快照。若打印机没就绪就建容器，容器里看不到设备；后续即使补节点也能救，但省事起见按顺序来。

在 NAS Docker 图形界面里「创建项目/Compose」粘贴上述内容，或命令行：

```bash
cd "$CUPS_DIR"
docker compose up -d
```

---

## 6. 第四步：确认 USB 设备已被容器识别

先在宿主机确认打印机在总线上：

```bash
lsusb | grep -i hp
# 期望：Bus 003 Device xxx: ID 03f0:2b17 HP, Inc LaserJet 1020
```

进入容器确认 CUPS 能看到 USB 设备：

```bash
docker exec -it cups lpinfo -v | grep -i -E 'usb|hp'
```

期望看到类似：

```
direct hp:/usb/HP_LaserJet_1020?serial=SERIALXXXX
direct usb://HP/LaserJet%201020?serial=SERIALXXXX
```

- 有 `usb://HP/LaserJet%201020` → 成功，继续下一步。
- 只有 `direct hp` / `direct hpfax`，没有 `usb://` → 见 [故障排查](#12-故障排查) 的"识别不到 USB"。

> **不要选 `CUPS-BRF`**：那是 CUPS 自带的虚拟盲文打印机，不是你的 HP1020。

---

## 7. 第五步：CUPS 网页添加打印机

1. 浏览器打开 `http://<NAS的IP>:631`
2. 点 **Administration** → 账号 `admin` / 密码 `CHANGE_ME_SET_YOUR_OWN`（部署前务必替换）
3. **Add Printer** → 在 Local Printers 里选 `HP LaserJet 1020 USB <serial> HPLIP`（选带 usb:// 的那个）
4. Name 填一个好记的名字，例如 `HP1020`，**勾选 Share This Printer**
5. Make/Model 页选 **`HP LaserJet 1020 Foomatic/foo2zjs-z1 (recommended)`**
6. 设置默认选项：A4、单面 → 完成

添加成功后，记住队列名（下文用 `HP1020` 举例）。

---

## 8. 第六步：验证打印 + 确认驱动

### 8.1 先手动注入一次固件（必须）

新装的容器还没注入过固件，先手动推一次：

```bash
docker exec -it cups sh -c "DEVICE_URI='usb://HP/LaserJet%201020?serial=SERIALXXXX' /usr/lib/cups/backend/usb 1 1 1 1 '' /usr/share/foo2zjs/firmware/sihp1020.dl"
```

成功标志：输出 `Sent 126151 bytes`，打印机**响一声**。

> 若报 `Failed to open device, code: -4`，说明容器内 USB 节点不对，直接跑应急脚本 `fix-node-inject.sh`（见附录）补节点再注入。

### 8.2 打印测试页

```bash
docker exec -it cups lp -d HP1020 /usr/share/cups/data/testprint
```

出纸 = 基础链路 OK。

### 8.3 确认驱动正确

```bash
docker exec -it cups lpoptions -p HP1020 -l | head
# 或看 PPD：
docker exec -it cups sh -c "grep -i 'NickName' /etc/cups/ppd/HP1020.ppd"
```

期望看到 `*NickName: "HP LaserJet 1020 Foomatic/foo2zjs-z1 (recommended)"`。看到它说明驱动对了。

> 这一步很关键：用错驱动（如 hpcups / proprietary plugin）会导致 1020 这种 GDI 机器打不出东西。

---

## 9. 第七步：配置断电自动注入（核心）

这一步做到：断电/重启/拔插 USB 后，固件自动重新注入，无需手动干预。

### 9.1 部署注入脚本（推荐用 base64，避免命令行转义）

脚本源码见 `firmware/inject-on-change.sh`（本包内已有）。它会自动读取自身所在目录来存日志和状态，所以放哪都能跑。

> **为什么用 base64**：脚本里含 `"` `'` `>` `&`，从聊天窗口直接复制到 SSH 会被转义成弯引号导致失效。用 base64 传输可完全避免。

把下面整块复制到 NAS 终端（root）执行（`<CUPS_DIR>` 换成你的实际路径，如 `/volume1/docker-pro/cups`）：

```bash
CUPS_DIR=/volume1/docker-pro/cups   # ← 改成你的实际路径

cat > "$CUPS_DIR/inject-on-change.sh.b64" <<'EOF'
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

base64 -d "$CUPS_DIR/inject-on-change.sh.b64" > "$CUPS_DIR/inject-on-change.sh"
chmod +x "$CUPS_DIR/inject-on-change.sh"
sh -n "$CUPS_DIR/inject-on-change.sh" && echo "脚本语法 OK"
```

### 9.2 配置 cron（每分钟运行）

```bash
# 已有则跳过，没有则添加（注意路径用你自己的）
crontab -l | grep -q inject-on-change || \
  (crontab -l 2>/dev/null; echo "* * * * * sh $CUPS_DIR/inject-on-change.sh") | crontab -

crontab -l   # 确认任务已加入
```

> 若 NAS 不支持 crontab（少数系统），可用「计划任务/定时任务」功能，每分钟执行 `sh <CUPS_DIR>/inject-on-change.sh`。

### 9.3 验证自动注入

1. 先看日志：

```bash
tail -f "$CUPS_DIR/fw-inject.log"
```

2. **打印机断电 10 秒 → 上电**。等约 60 秒（绿灯稳定），日志应出现：

```
20:xx:xx re-enumerated (003-013:), wait 12s then fix node + inject
20:xx:xx node fixed: /dev/bus/usb/003/013 major=189 minor=xxx
20:xx:xx ... Sent 126151 bytes ...
20:xx:xx inject OK, state saved
```

3. 直接打印测试页，出纸即成功：

```bash
docker exec -it cups lp -d HP1020 /usr/share/cups/data/testprint
```

4. 之后再观察几分钟：日志**不再新增**、打印机安静 = 脚本判断没必要注入，这正是期望行为（按需注入，不吵）。

---

## 10. 第八步：客户端连接

客户端用 IPP 协议连接队列 `http://<NAS的IP>:631/printers/HP1020`。

**Windows**
设置 → 蓝牙和设备 → 打印机和扫描仪 → 添加打印机 → "我需要的打印机不在列表中" → 按名称选择共享打印机 → 输入：
```
http://<NAS的IP>:631/printers/HP1020
```
按提示装 HP 1020 官方驱动。

**iPhone / iPad / Mac**
同 WiFi 下 AirPrint 通常自动发现。Mac 手动添加：系统设置 → 打印机与扫描仪 → + → IP 选项卡，协议 IPP，地址填 NAS IP，队列 `/printers/HP1020`。

**Android / 鸿蒙**
系统打印服务（Mopria）搜索，或装第三方打印 App。

> 客户端连不上时，先确认 CUPS 网页里打印机已勾选 **Share This Printer**，且 631 端口未被防火墙拦截。

---

## 11. 验证清单与日常运维

部署完成后，逐项打勾确认：

- [ ] `lsusb | grep -i hp` 看到 `03f0:2b17`
- [ ] `docker exec cups lpinfo -v` 看到 `usb://HP/LaserJet%201020?serial=...`
- [ ] CUPS 网页已添加打印机，驱动为 `foo2zjs-z1`
- [ ] 手动注入后 `Sent 126151 bytes`，打印测试页出纸
- [ ] cron 任务已配置（`crontab -l` 有 inject-on-change.sh）
- [ ] 打印机断电重插后，日志出现 `node fixed` + `inject OK`，且能直接打印

**日常运维要点：**

| 事项 | 说明 |
|---|---|
| 固件别删 | `<CUPS_DIR>/firmware/sihp1020.dl` 必须一直存在 |
| cron 别删 | 那条每分钟任务不能停 |
| 看日志 | `tail -f <CUPS_DIR>/fw-inject.log` |
| 容器重建 | 打印机先开机绿灯稳定 60 秒，再 `docker compose up -d` |
| 队列 URI | 用 `usb://HP/LaserJet%201020?serial=...`，按序列号匹配，device 号变化不影响 |

---

## 12. 故障排查

| 现象 | 原因 | 解决 |
|---|---|---|
| 任务"完成"但不出纸 | 固件未注入（最常见） | 手动注入一次；若报 code -4 跑 `fix-node-inject.sh` |
| 断电重插后失效 | 固件丢失 + 容器内 USB 节点是旧快照 | cron 脚本 v4 自动补节点+注入，约 1 分钟生效；急用跑 `fix-node-inject.sh` |
| 注入报 `Failed to open device, code: -4` | libusb 打不开设备，节点过期/有残留 backend | 跑 `fix-node-inject.sh` 补节点并 `killall -9 usb` |
| `lpinfo -v` 只有 `direct hp`/`hpfax` | 镜像不对或容器创建时打印机未就绪 | 换 `anujdatar/cups`；打印机开机 60 秒后删容器重建 |
| 容器里看不到 USB 节点 | 设备映射路径不对 | 用 `/dev/bus:/dev/bus`，不要 `/dev/bus/usb` 子目录；确认 `privileged: true` |
| `modprobe usblp` 报 Module not found | NAS 内核无 usblp 模块 | 正常，本方案走 lib/usb backend，不需要 usblp |
| 看不到 HP1020，只有 CUPS-BRF | 选错设备 | CUPS-BRF 是虚拟盲文打印机，选带 `usb://` 的 HP LaserJet 1020 |
| 手机搜不到打印机 | AirPrint/共享未开 | 确认 `network_mode: host`、打印机勾选 Share、631 端口可达 |
| 注入脚本没执行 | cron 未运行/路径错 | `crontab -l` 确认；手动 `sh <CUPS_DIR>/inject-on-change.sh` 看是否报错 |
| 每分钟都注入、很吵 | 状态文件被清 | 检查脚本目录可写、`.usb-state` 是否正常保存 |

### 冷启动兜底（v4 脚本仍失败时）

1. `docker stop cups && docker rm cups`（配置在 volume，不丢）
2. 打印机拔 USB + 关电源，等 30 秒
3. 重新接线、上电，等**绿灯稳定 60 秒**
4. `docker compose up -d` 重建容器
5. `docker exec -it cups lpinfo -v | grep -i usb` 应重新出现 `usb://HP/LaserJet%201020?serial=...`
6. 若还不行：换 USB 口（后置 USB-A ↔ 前置 Type-C）、换一根 1 米内能传数据的 USB 线

> 注意：device 号会变（002 → 007 → 013），但序列号 `SERIALXXXX` 不变，队列 URI 按序列号匹配，所以不用改 URI。

---

## 13. 附录：文件清单与变量速查

### 配置包文件清单

```
nas-print-kit/
├── DEPLOY-GUIDE.md              本完整部署指南 ★
├── README.md                    总说明（含飞书远程打印方案）
├── one-click-deploy.sh          一键部署脚本（放好固件后 root 执行）★
├── cups/
│   └── docker-compose.yml       CUPS 容器配置
└── firmware/
    ├── CRON-SOLUTION.md         固件注入方案细节与排障
    ├── inject-on-change.sh      cron 按需注入脚本（v4 补节点，通用版）★
    ├── fix-node-inject.sh       手动应急：补节点+注入
    ├── cron-inject.sh           早期每 2 分钟定时注入（备用）
    ├── libusb-inject.sh         纯 libusb 注入命令封装
    ├── preprint-inject.sh       打印前注入尝试（实验）
    ├── usb-wrapper.sh           usb backend wrapper（实验，勿用）
    └── sihp1020.dl              固件（需自行放入，124K）
```

### 变量速查表（换 NAS 时只需确认这几项）

| 变量 | 说明 | 绿联实测值 |
|---|---|---|
| `<CUPS_DIR>` | CUPS 配置目录 | `/volume1/docker-pro/cups` |
| 容器名 | inject 脚本里 `docker exec cups` 用到 | `cups` |
| USB ID | 脚本 grep 的打印机 ID | `03f0:2b17` |
| 队列 URI | 注入命令里的 DEVICE_URI | `usb://HP/LaserJet%201020?serial=SERIALXXXX` |
| 固件路径 | 容器内固件位置 | `/usr/share/foo2zjs/firmware/sihp1020.dl` |
| CUPS 账号 | 网页管理 | `admin` / `CHANGE_ME_SET_YOUR_OWN`（部署前务必替换） |

> 若你的容器名不是 `cups`，把 `inject-on-change.sh` 和 `fix-node-inject.sh` 里的 `docker exec cups` 改成实际容器名。
> 若打印机序列号不是 `SERIALXXXX`，把脚本里 DEVICE_URI 的 `serial=` 改成实际值（`lsusb -v` 可查）。

### 一键应急命令（断电后没自动出纸时）

```bash
# 补节点 + 注入固件（root 执行）
sh <CUPS_DIR>/fix-node-inject.sh

# 然后打印测试页
docker exec -it cups lp -d HP1020 /usr/share/cups/data/testprint
```
