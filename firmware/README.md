# 固件目录

HP LaserJet 1020 Plus 是 GDI 打印机，固件不固化在机器里。每次断电重启后必须把 `sihp1020.dl` 注入打印机，否则任务显示完成但不出纸。

**固件不随仓库提供**（版权原因）。请自行获取 `sihp1020.dl`（约 124KB），放到本目录，并确保文件名为 `sihp1020.dl`。

获取关键词 `sihp1020.dl foo2zjs firmware`。若拿到的是 `sihp1020.img`，需用 `arm2hpdl` 转换。

本目录脚本

- `inject-on-change.sh` cron 按需注入脚本（含 USB 补节点），部署到 NAS 后每分钟执行
- `fix-node-inject.sh` 手动应急，立即补节点并注入固件
- `deploy-v4.sh` 一键部署 inject-on-change.sh 到 NAS

原理和排障见 `docs/04-firmware-injection.md`。
