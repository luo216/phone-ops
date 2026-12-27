---
name: phone-ops
description: 在已 root 的 Android 手机上使用 Termux 和 KernelSU 维护手机环境、检查 USB 状态、查看照片和截图。用于手机初始化、日常运维和故障排查。
---

# phone-ops：手机运维（环境 setup + USB gadget）

连接前先看 [跨平台连接操作教程](tools/connection-guide.md)，切换主机后重新确认设备身份。

手机侧日常运维 skill，附带电脑侧全生命周期环境准备脚本。下文：
- `<SKILL>` = 本 SKILL.md 所在目录（通常 `~/.claude/skills/phone-ops`）
- `<usbctl>` = `su -c '/data/adb/modules/usb-gadget/bin/usbctl'`

所有 USB 操作走 root CLI，**尽量用退出码判断成败**。

## 环境准备与修复（`<SKILL>/setup/`，在电脑上跑）

日常操作不需要重新安装。新机或环境损坏时，在电脑上通过 ADB 运行 `./setup/setup.sh verify`，按 [修复说明](setup/README.md) 处理失败项。

## 模块安装（手机上，Claude Code 可直接执行）

前提：手机已 root（KernelSU），Termux 已装 `python clang`（`setup.sh` 的 `packages` 阶段已装好）。一次安装：

```bash
su -c id                          # 确认 root 可用
"<SKILL>/module/install.sh"       # 以 Termux 普通用户运行（脚本内部用 su），不要整段 su -c
su -c reboot                      # 首次安装 / 改过 shim、usbd.sh、post-fs-data.sh 后需重启
```

重启后验证：

```bash
<usbctl> status                   # 应看到 hal: pid=... shim=yes，udc 已绑定
```

- 升级：把新版 `module/` 同步到 `<SKILL>/module/` 后再跑 `install.sh`（改过 C shim 加 `--rebuild`）。脚本会判断是否需重启。
- 禁用/回滚：`su -c touch /data/adb/modules/usb-gadget/disable && su -c reboot` 恢复原生 HAL；严重问题 recovery 删除 `/data/adb/modules/usb-gadget` 即可（不碰系统分区）。
- 运行时状态在 `/data/adb/usb-gadget/`：`config`、`log`、`acm_dev`。

模块原理：post-fs-data 停原生 HAL，`usbd.sh` 在私有 mount namespace（tmpfs overlay `/vendor/lib64`）里 `LD_PRELOAD=libgadgetshim.so` 跑原生 HAL；shim 每次写 UDC 绑定时把 `hid.usb0`/`acm.GS0`/`mass_storage.0` 建好并 symlink 到空槽位，再 mknod `/dev/hidg0`、`/dev/ttyGS<N>`；framework 仍看到原生 HAL，**adb/MTP/USB 共享、插拔线、系统重绑都不会丢附加功能**。HAL 超时或连续崩溃自动退回原生 HAL。

## 先看状态

```bash
<usbctl> status
```

关注 `hal: pid=... shim=yes`（`shim=no` 说明不是模块在跑 HAL）、`udc:` 非 none、`links` 列表、`hidg: /dev/hidg0 ok`。`<usbctl> log 40` 看日志。

## 命令速查

### USB 网络共享
```bash
<usbctl> tether on | off | status
```
切换 USB 网络共享时系统自动分配地址，ADB 会短暂断开。不要手动改 ncm0 接口、路由或 DHCP。

### HID 键盘
```bash
<usbctl> hid on                 # 打开（重绑 USB）
<usbctl> hid probe              # ok / no-device / not-read；不是 ok 别盲敲
<usbctl> hid type "hello"       # 普通打字（US 布局，可见 ASCII）
<usbctl> hid key "WIN+r"        # 组合键 CTRL/SHIFT/ALT/WIN + 键名或字母
<usbctl> hid key ENTER          # 键名 ENTER ESC BACKSPACE TAB SPACE CAPS NUMLOCK F1..F12 方向键等
<usbctl> hid alttext "abc"      # Alt+小键盘码，绕过输入法；仅 Windows 有效，需 NumLock 开（切换用 hid key NUMLOCK，先确认主机状态）
<usbctl> hid off
```
目标机开中文输入法时 `type` 的 Shift 组合可能被输入法截走，Windows 优先 `alttext`；Linux 不认 Alt 码。

### HID + HTTP（优先于串口）

HTTP 服务只在 `<SKILL>/tools/http-server/`；HID、USB 网络共享、SSH、串口直接用下面已有的 `usbctl` 或 `<SKILL>/tools/` 脚本，不重复实现：

```bash
<usbctl> tether on                    # USB 网络共享
<usbctl> hid on && <usbctl> hid probe # HID，确认 ok 再敲
<SKILL>/tools/http-server/http-server.py start   # 启动 HTTP 服务（8080，默认 2 小时 TTL）
<SKILL>/tools/http-server/win-cmd.sh "hostname" 30
<SKILL>/tools/http-server/http-server.py stop
```

服务端点：`/agent`（或 `/a`）、`/lagent`、`/cmd.txt`、`/cgi-bin/log`、`/cgi-bin/ack`、`/static/<file>`；按请求 `Host` 动态渲染 agent 的 IP/端口。用 HID 在目标机启动 agent 后，命令经 `win-cmd.sh` 下发。SSH 用 `<SKILL>/tools/windows-ssh/win-enable-ssh.ps1` / `<SKILL>/tools/windows-ssh/win-ssh.sh`；串口用上面的 `usbctl acm` 命令。详见 [tools/http-server/README.md](tools/http-server/README.md)。

### CDC-ACM 串口（COM）
```bash
<usbctl> acm on                 # 重绑 USB；Linux 出现 /dev/ttyACM*，Windows 出 COM 口
<usbctl> acm dev                # 手机侧节点，如 /dev/ttyGS3
<usbctl> acm send "ls -l"$'\n'  # 写入（内部已 stty raw -echo）
<usbctl> acm tail 3             # 听 3 秒主机回显
<usbctl> acm off
```
串口坑：先 `acm tail` 再 `acm send`（同时间只能一个读取者，agent 启动消息没听就丢）；写完等 ~1s 再读；`su -c '…'` 里的 `$` 会被外层 sh 展开（写 `\$` 或把命令放单引号里）；命令必须以换行结尾；`no ttyGS device` 偶发（节点重建，usbctl 已内置 ~2s 重试）；`sh -i` 不响应 SIGTERM。

### U 盘（mass storage）
镜像须是 FAT 文件（手机没有 mkfs.vfat，先在别处做好推到手机）：
```bash
<usbctl> media insert /data/adb/usb-gadget/storage.img   # 设镜像 + 打开 + 重绑（自动 chcon）
<usbctl> media state
<usbctl> media eject
<usbctl> storage ro | rw
```
镜像 SELinux 标签须为 `u:object_r:media_rw_data_file:s0`（`usbctl` 自动处理）。一次只支持一个镜像。

### 配置与重绑
```bash
<usbctl> config hid=1 acm=1 storage=1 storage_ro=1   # 批量改配置，不重绑
<usbctl> apply                                       # svc usb resetUsbGadget，重绑一次（保留 tether）
```
on/off/apply 都会让 USB 重新枚举、adb 闪断。改完等几秒看 `status` 的 links 确认生效。

## 运维脚本

HTTP 服务在 `<SKILL>/tools/http-server/`；SSH 用 `<SKILL>/tools/windows-ssh/win-ssh.sh` / `win-enable-ssh.ps1`，U 盘镜像用 `<SKILL>/tools/windows-serial/make-usbops.sh`。HID、网络共享、ACM 串口、存储等 USB 操作直接使用 `<usbctl>`（见上方命令速查）或 `<SKILL>/tools/` 下脚本；不再保留重复的 `ops/` 实现。

## 小工具（`<SKILL>/tools/`）

```bash
<SKILL>/tools/photo/latest-photo.sh [N] [camera|shot|download]   # 最新照片/截图绝对路径 → 交给 Read 看图
<SKILL>/tools/windows-serial/make-usbops.sh                               # 生成 USBOPS FAT 镜像
```

- 看照片：用户报错时可能拍照/截图；用户会说清数量和来源，没说就拿最新 1 张、看不清往前多翻几张。

## 硬性禁忌（踩过坑）

- **永远不要手改 `/config/usb_gadget`，尤其不要 `rmdir` functions 下的目录**（内核死锁）。只用 `usbctl`。
- `/dev/hidg0` 绝不能是普通文件；`nodesd.sh` 负责维护节点。
- HID 敲键前先 `hid probe`。
- 改 shim / `usbd.sh` / `post-fs-data.sh` 后须重启手机生效。
