# HP 1020 Plus + 家用 NAS + 飞书远程打印

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

把一台只有 USB 口、断电就丢固件的老式 GDI 打印机，改造成**局域网随时可打、手机异地可打、断电重启自己恢复**的网络打印机。不需要公网 IP，不需要内网穿透，不需要额外打印服务器，也不需要常开一台 PC。

在绿联 DH4300 Plus（UGOS Pro / ARM64）上实测跑通，方案本身通用，其他支持 Docker + USB 的 NAS 照文档即可部署。

## 效果

- 局域网内 Windows / Mac / iPhone / iPad / Android 直接选中打印机打印
- 手机飞书私聊机器人发文件，远程提交打印，人在外面也能打
- Word / Excel / PPT 自动转 PDF 再打印，中文试卷不乱码
- 打印机断电再通电，约 1 分钟自动补节点、注入固件、恢复打印，全程无人值守
- 平时零打扰，只有打印机重新枚举时才注入，不空转

## 快速开始

三步走，共约 1 小时（含下载镜像时间）。

```bash
# 1. 下载 sihp1020.dl 固件，放到 firmware/ 目录（见下方说明）
#    文件名必须是 sihp1020.dl

# 2. 一键部署 CUPS（建容器、建队列、注入固件、配好 cron）
sh one-click-deploy.sh

# 3. 局域网打印验证
#    浏览器打开 http://NAS_IP:631 打印测试页，出纸即成功
```

飞书远程打印是可选增强，配置步骤见 [飞书配置指南](docs/05-feishu-setup.md)。飞书后台建应用那几步需要你在网页手动完成，NAS 侧已做成一键脚本。

> 固件 `sihp1020.dl` 因版权原因不随仓库提供，请自行获取后放入 `firmware/`。搜索关键词 `sihp1020.dl foo2zjs firmware`。

## 文档

| 文档 | 讲什么 |
|---|---|
| [方案说明书](docs/01-solution.md) | 解决什么问题、架构、关键技术、适用场景、验收标准 |
| [完整部署指南](docs/02-deploy-guide.md) | 从零到断电自动注入，换 NAS 照做，含 base64 防转义写入 |
| [短视频脚本](docs/03-video-script.md) | 约 2 分钟的介绍视频，含分镜、口播、拍摄剪辑发布指导 |
| [固件注入原理](docs/04-firmware-injection.md) | cron 按需注入、USB 补节点的来龙去脉与排障 |
| [飞书配置指南](docs/05-feishu-setup.md) | 飞书后台权限、事件订阅、一键部署、手机用法、排障 |

## 目录结构

```
hp1020-nas-print/
├── README.md                 本文件
├── LICENSE                   MIT
├── one-click-deploy.sh       CUPS 一键部署
├── cups/
│   └── docker-compose.yml    CUPS 容器（ARM 兼容镜像）
├── firmware/
│   ├── README.md             固件获取说明
│   ├── inject-on-change.sh   cron 按需注入脚本（含补节点）
│   ├── fix-node-inject.sh    手动应急补节点 + 注入
│   └── deploy-v4.sh          注入脚本一键部署
├── feishu/
│   ├── deploy-feishu.sh      飞书桥接一键部署
│   ├── bridge.py             桥接主程序（长连接 + 下载 + 转换 + 打印）
│   ├── Dockerfile            镜像（含 LibreOffice 与中文字体）
│   ├── docker-compose.yml    容器定义
│   ├── config.example.json   配置模板（复制为 config.json 填密钥）
│   └── requirements.txt      Python 依赖
└── docs/                     五份文档
```

## 关键设计

- **镜像选型** 用 `anujdatar/cups`，ARM64 下能识别 USB；`ydkn/cups` 在该环境识别不到，已弃用。
- **驱动** 用 `foo2zjs-z1`，GDI 打印机不能用手柄 hpcups 或 proprietary plugin。
- **固件注入** 用 CUPS usb backend / libusb 注入，不依赖 `usblp`（UGOS 内核无此模块）。
- **USB 补节点** 绿联 Docker 的 `/dev/bus` 是容器创建时的快照，断电重插后 device 号变化会导致 `code -4`。脚本读宿主机 major/minor，在容器内 `mknod` 补建新节点。
- **飞书长连接** 桥接容器主动连飞书，无需公网 IP 和内网穿透。
- **可移植** 脚本用 `DIR=$(dirname $0)` 推导路径，设备 URI 运行时从 `lpinfo` 读取，换 NAS 不用改脚本。

## 安全提示

CUPS 容器用了 `privileged: true` 和 host 网络，这是自动补 USB 节点的必要代价。建议：部署前把 `CUPSPASSWORD` 占位符换成自己的强密码、不要把 631 端口映射到公网、镜像固定到具体 digest、飞书应用可见范围限制在自己账号内、App Secret 不要外泄。详见 [方案说明书](docs/01-solution.md) 第七节。

`config.json` 含飞书应用密钥，已加入 `.gitignore`，**切勿提交或公开**。

## License

MIT
