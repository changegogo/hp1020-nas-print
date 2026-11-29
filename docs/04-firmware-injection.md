# HP 1020 Plus 固件自动注入 —— 按需注入方案（最终推荐）

## 为什么用这个方案

CUPS 的 backend wrapper 方案在这台绿联 DH4300 Plus 上一再失败：
- HPLIP 的 `hp:` backend 依赖 D-Bus，容器内 core dumped；
- `usb:` backend wrapper 又卡在 CUPS 调用链 / lp 权限。

唯一被实测成功的是：**root 身份手动执行 libusb 注入命令**，固件进打印机、响一声，随后打印出纸。

**定时注入**（每 2 分钟无条件注入）虽稳，但每次注入打印机都会重新初始化转 3 秒，很吵。**按需注入**是它的改进版：cron 每分钟跑一个"很懒"的脚本，只在检测到打印机重新上电/插拔（USB bus-device 号变化）时才注入一次，平时完全不动、打印机不转；注入失败则下一分钟自动重试。

## 工作原理

- 用 `lsusb | grep 03f0:2b17` 取打印机的 bus-device 号（如 `003-007`）作为签名。
- 签名与上次成功注入时相同 → 直接退出（打印机安静）。
- 签名变化（断电重插导致重新枚举）→ 等 12 秒就绪 → **按宿主机 major/minor 在容器内补建新 USB 节点** → 清残留 backend → 注入固件。
- 注入成功（日志出现 `Sent 126151 bytes`）→ 把签名写入 `.usb-state`。
- 注入失败 → 清状态，下一分钟重试，直到成功。
- 打印机离线 → 清状态，下次上电必然触发注入。

## 前置状态

- 队列 device URI：`usb://HP/LaserJet%201020?serial=SERIALXXXX`（或 `hp:/usb/...` 均可，注入走 libusb 与队列无关）
- 固件：容器内 `/usr/share/foo2zjs/firmware/sihp1020.dl`（124K）
- usb backend：已 setuid 4755（`/usr/lib/cups/backend/usb`）

## 恢复干净的 backend（撤销所有 wrapper 实验）

```bash
docker exec -it cups cp /usr/lib/cups/backend/usb.real /usr/lib/cups/backend/usb
docker exec -it cups chmod 4755 /usr/lib/cups/backend/usb
docker exec -it cups cp /usr/lib/cups/backend/hp.real /usr/lib/cups/backend/hp
docker exec -it cups chmod 755 /usr/lib/cups/backend/hp
```

## 决定性验证（务必先做）

断电 10 秒 → 上电 15 秒后：

```bash
# 1. 手动注入固件（root，已验证成功）
docker exec -it cups sh -c "DEVICE_URI='usb://HP/LaserJet%201020?serial=SERIALXXXX' /usr/lib/cups/backend/usb 1 1 1 1 '' /usr/share/foo2zjs/firmware/sihp1020.dl"
#   期望看到 Sending print file, 126151 bytes / Sent 126151 bytes，打印机响一声

# 2. 立即打印
docker exec -it cups lp -d HP_LaserJet_1020_USB_SERIALXXXX_HPLIP /usr/share/cups/data/testprint
```

出纸 = 基础链路 OK，可以配 cron。不出纸 = 硬件/固件问题，先别配 cron。

## 配置 cron 按需注入（在 NAS 宿主机，root）

> **重要**：不要把注入长命令直接写进 crontab——它含 `"` `'` `>` `&`，从聊天窗口复制会被转义成弯引号 / `&amp;`，导致命令失效。
> 正确做法：把复杂命令封装成脚本（用 base64 写入，杜绝转义），crontab 里只留最简单的一行。

**① 用 base64 生成加固版按需注入脚本（整条命令只有 base64 字符 + 路径，不会被转义）：**

```bash
echo 'IyEvYmluL3NoCiMgSFAgMTAyMCBmaXJtd2FyZSBpbmplY3Qgb24gVVNCIHJlLWVudW1lcmF0aW9uICh2NDogKyBzdGFsZSBub2RlIGZpeCkuCiMgUnVucyBldmVyeSBtaW51dGUgZnJvbSBjcm9uOyBpbmplY3RzIG9ubHkgd2hlbiBwcmludGVyIHJlLWVudW1lcmF0ZXMuCiMgR3VhcmRzOiBmbG9jayAobm8gb3ZlcmxhcCksIGtpbGwgc3RhbGUgYmFja2VuZCwgdGltZW91dCAobm8gaGFuZyksCiMgICAgICAgICBSRUNSRUFURSB0aGUgc3RhbGUgVVNCIGRldmljZSBub2RlIGluc2lkZSB0aGUgY29udGFpbmVyLgpMT0c9L3ZvbHVtZTEvZG9ja2VyLXByby9jdXBzL2Z3LWluamVjdC5sb2cKU1RBVEU9L3ZvbHVtZTEvZG9ja2VyLXByby9jdXBzLy51c2Itc3RhdGUKTE9DSz0vdm9sdW1lMS9kb2NrZXItcHJvL2N1cHMvLmluamVjdC5sb2NrCgojIGd1YXJkIDE6IG5ldmVyIHJ1biB0d28gaW5zdGFuY2VzIGF0IG9uY2UKaWYgY29tbWFuZCAtdiBmbG9jayA+L2Rldi9udWxsIDI+JjE7IHRoZW4KICBleGVjIDk+IiRMT0NLIgogIGZsb2NrIC1uIDkgfHwgZXhpdCAwCmZpCgpERVY9JChsc3VzYiAyPi9kZXYvbnVsbCB8IGdyZXAgLWkgJzAzZjA6MmIxNycgfCBoZWFkIC0xKQoKIyBwcmludGVyIHVucGx1Z2dlZCAvIG9mZjogY2xlYXIgc3RhdGUgc28gbmV4dCBwb3dlci1vbiB0cmlnZ2VycyBpbmplY3QKaWYgWyAteiAiJERFViIgXTsgdGhlbgogIHJtIC1mICIkU1RBVEUiCiAgZWNobyAiJChkYXRlICcrJUg6JU06JVMnKSBwcmludGVyIG9mZmxpbmUsIHN0YXRlIGNsZWFyZWQiID4+ICIkTE9HIgogIGV4aXQgMApmaQoKIyBzaWduYXR1cmUgPSBidXMtZGV2aWNlIG51bWJlciwgY2hhbmdlcyBvbiBldmVyeSByZS1lbnVtZXJhdGlvbgpTSUc9JChlY2hvICIkREVWIiB8IGF3ayAne3ByaW50ICQyIi0iJDR9JykKTEFTVD0kKGNhdCAiJFNUQVRFIiAyPi9kZXYvbnVsbCkKCiMgc2FtZSBkZXZpY2UgYXMgbGFzdCBzdWNjZXNzZnVsIGluamVjdDogZG8gbm90aGluZyAocHJpbnRlciBzdGF5cyBxdWlldCkKaWYgWyAiJFNJRyIgPSAiJExBU1QiIF07IHRoZW4KICBleGl0IDAKZmkKCmVjaG8gIiQoZGF0ZSAnKyVIOiVNOiVTJykgcmUtZW51bWVyYXRlZCAoJFNJRyksIHdhaXQgMTJzIHRoZW4gZml4IG5vZGUgKyBpbmplY3QiID4+ICIkTE9HIgpzbGVlcCAxMgoKIyAtLS0tIHY0IEtFWSBGSVg6IGNvbnRhaW5lciAvZGV2L2J1cyBpcyBhIHNuYXBzaG90LCBzdGFsZSBkZXZpY2Ugbm9kZSBzdGF5cwojIGFmdGVyIHJlLWVudW1lcmF0aW9uIChob3N0IDAxMyBidXQgY29udGFpbmVyIHN0aWxsIDAxMikgLT4gYmFja2VuZCBjb2RlIC00LgojIFJlY3JlYXRlIHRoZSBmcmVzaCBub2RlIGluc2lkZSB0aGUgY29udGFpbmVyIHVzaW5nIGhvc3QgbWFqb3IvbWlub3IuIC0tLS0KQj0kKGVjaG8gIiRERVYiIHwgYXdrICd7cHJpbnQgJDJ9JykKTj0kKGVjaG8gIiRERVYiIHwgYXdrICd7cHJpbnQgJDR9JyB8IHRyIC1kICc6JykKUD0vZGV2L2J1cy91c2IvJEIvJE4KSE5PREU9JChscyAtbCAiJFAiIDI+L2Rldi9udWxsKQppZiBbIC1uICIkSE5PREUiIF07IHRoZW4KICBBPSQoZWNobyAiJEhOT0RFIiB8IGF3ayAne3ByaW50ICQ1fScgfCB0ciAtZCAnLCcpCiAgTT0kKGVjaG8gIiRITk9ERSIgfCBhd2sgJ3twcmludCAkNn0nKQogIGRvY2tlciBleGVjIGN1cHMgc2ggLWMgIm1rZGlyIC1wIC9kZXYvYnVzL3VzYi8kQjsgaWYgWyAhIC1lICRQIF07IHRoZW4gbWtub2QgJFAgYyAkQSAkTTsgZmk7IGNob3duIHJvb3Q6bHAgJFA7IGNobW9kIDY2NCAkUCIKICBlY2hvICIkKGRhdGUgJyslSDolTTolUycpIG5vZGUgZml4ZWQ6ICRQIG1ham9yPSRBIG1pbm9yPSRNIiA+PiAiJExPRyIKZWxzZQogIGVjaG8gIiQoZGF0ZSAnKyVIOiVNOiVTJykgaG9zdCBub2RlIG1pc3Npbmc6ICRQIiA+PiAiJExPRyIKZmkKCiMgZ3VhcmQgMjoga2lsbCBzdGFsZSBiYWNrZW5kIHByb2Nlc3NlcyBsZWZ0IGJ5IGFueSBwcmV2aW91cyBodW5nIGluamVjdApkb2NrZXIgZXhlYyBjdXBzIGtpbGxhbGwgLTkgdXNiIDI+L2Rldi9udWxsCiMgZ3VhcmQgMzogdGltZW91dCBwcmV2ZW50cyBiYWNrZW5kIGZyb20gaGFuZ2luZyBmb3JldmVyIG9uIGNvZGUgLTQKT1VUPSQodGltZW91dCAzNSBkb2NrZXIgZXhlYyBjdXBzIHNoIC1jICdERVZJQ0VfVVJJPSJ1c2I6Ly9IUC9MYXNlckpldCUyMDEwMjA/c2VyaWFsPUpMMzlBWDMiIC91c3IvbGliL2N1cHMvYmFja2VuZC91c2IgMSAxIDEgMSAiIiAvdXNyL3NoYXJlL2ZvbzJ6anMvZmlybXdhcmUvc2locDEwMjAuZGwnIDI+JjEpCmVjaG8gIiRPVVQiID4+ICIkTE9HIgoKIyBvbmx5IHNhdmUgc3RhdGUgb24gcmVhbCBzdWNjZXNzOyBvdGhlcndpc2UgcmV0cnkgbmV4dCBtaW51dGUKaWYgZWNobyAiJE9VVCIgfCBncmVwIC1xICdTZW50IDEyNjE1MSc7IHRoZW4KICBlY2hvICIkU0lHIiA+ICIkU1RBVEUiCiAgZWNobyAiJChkYXRlICcrJUg6JU06JVMnKSBpbmplY3QgT0ssIHN0YXRlIHNhdmVkIiA+PiAiJExPRyIKZWxzZQogIHJtIC1mICIkU1RBVEUiCiAgZWNobyAiJChkYXRlICcrJUg6JU06JVMnKSBpbmplY3QgZmFpbGVkLCB3aWxsIHJldHJ5IG5leHQgbWludXRlIiA+PiAiJExPRyIKZmkK' | base64 -d > /volume1/docker-pro/cups/inject-on-change.sh
```

> **v4 加固点**（含最终根因修复）：① `flock` 防多实例重叠；② 注入前 `killall -9 usb` 清掉残留 backend；③ `timeout 35` 兜底防卡死；④ **关键：容器 `/dev/bus` 是快照，断电重插后宿主机 device 号变了（如 012→013）但容器节点还是旧的，导致 `code: -4`。脚本现在读取宿主机 major/minor，在容器内 `mknod` 补建新节点**，这正是实测成功的一步。

**② 赋予执行权限：**

```bash
chmod +x /volume1/docker-pro/cups/inject-on-change.sh
```

> 脚本源文件见 `firmware/inject-on-change.sh`；日志与状态文件都在脚本内部处理。若 cups 项目目录不是 `/volume1/docker-pro/cups`，把①②里的路径改成实际的（`docker inspect cups` 可查）。

**③ `crontab -e` → `i` → 删除旧的那行，换成下面这一行（每分钟跑，脚本自己判断是否需要注入，平时打印机不转）→ `Esc` → `:wq`：**

```
* * * * * sh /volume1/docker-pro/cups/inject-on-change.sh
```

确认已生效：

```bash
crontab -l
```

> 若不想碰 vim：先 `:q!` 退出，改用 `cat > /tmp/c <<'EOF'` 写入上面那行 → `crontab /tmp/c` → `crontab -l`。

## 效果与权衡

- **平时零打扰**：打印机不重新枚举就不会注入，不会每隔几分钟转一次。
- 断电/重启/拔插后，固件会在约 1 分钟内自动补上（脚本检测到 bus-device 号变化 → 等 12 秒 → 注入一次），期间若立即打印且固件已丢失会无响应，稍等片刻即可。
- 注入成功时打印机只转这一次；注入失败会下一分钟自动重试，直到成功。
- 急用且刚断电时，手动跑上面「决定性验证」第 1 条立即注入。

## 若要恢复 D-Bus 无关的稳定打印队列

保持 device URI 为 `usb://`，驱动 `foo2zjs-z1` 不变。usb backend 为标准 CUPS backend，不依赖 HPLIP/D-Bus。

## 排障：注入报 `Failed to open device, code: -4`

`-4` = libusb 打不开设备。设备节点在容器里、宿主机 `lsusb` 也看得到，但 CUPS backend 枚举不到，说明断电重插后 USB 进入了坏状态。

> **首选：v4 脚本已内置补节点**（`inject-on-change.sh` 会在注入前用宿主机 major/minor 在容器内 `mknod` 补建新节点）。断电重插后等约 1 分钟，脚本自动补节点 + 注入，无需手动。只有 v4 仍失败时才走下面的冷启动流程。

**冷启动流程（v4 失败时的兜底）**：

1. 停并删容器：`docker stop cups` → `docker rm cups`（配置在 volume，不丢）
2. 打印机拔 USB 线 + 关电源，等 30 秒
3. 重新接线、上电，等**绿灯稳定 60 秒**（1020 冷启动慢，15 秒远远不够）
4. 重建容器（用最终 compose，自动装 usb wrapper）
5. 验证：`docker exec -it cups lpinfo -v | grep -i usb`，应重新出现 `usb://HP/LaserJet%201020?serial=SERIALXXXX`

**还不行就是硬件层 USB 兼容问题**：
- 换 USB 口（后置 USB-A ↔ 前置 Type-C）
- 换一根 1 米内的、确认能传数据的 USB 线

**注意**：设备重新枚举后 device number 会变（如 002 → 007），但序列号 `SERIALXXXX` 不变，device URI 用序列号匹配，所以 URI 无需改。

## 验证 cron 是否真的在执行

注入脚本 `inject-on-change.sh` 已自带日志（cron 以 root 执行，写日志无权限问题），直接查看：

```bash
tail -f /volume1/docker-pro/cups/fw-inject.log
```
- 刚部署的第一分钟：`re-enumerated (...) → inject OK, state saved`（打印机转一次，建立状态）
- 之后日志**不再新增** = 脚本判断没必要注入，打印机安静（这正是期望行为）
- 断电重插后：新增一条 `re-enumerated (...) → inject OK`，只转这一次
- `inject failed, will retry next minute` = 设备未就绪（`code: -4`），下一分钟自动重试
- `ls -l fw-inject.log` 的修改时间 = 上次实际注入时间

> 注意：这个方案日志不会每分钟都增长，因为它默认"什么都不做"。判断它在不在跑，用 `crontab -l` 看任务在不在，以及断电重插后日志有没有新记录。

**方法 2：cron 服务日志（部分系统有）**
```bash
grep -i cron /var/log/syslog 2>/dev/null | tail -20
```
UGOS Pro 可能没有此日志，没有就用方法 1。

**方法 3：物理验证**——注入成功时打印机会响一声，观察 2 分钟听到响动即证明 cron 在跑。
