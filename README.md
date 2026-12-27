# phone-ops — 手机运维助手

在已 root 的 Android 手机上用 Termux 运行 Claude Code。电脑通过 ADB 准备环境；日常操作见 [SKILL.md](SKILL.md)。

> 面向公开分享。私有运维记忆不在这里。

## 结构

```
SKILL.md                 Claude Code skill 入口（环境/模块安装 + usbctl 用法 + 常用方案 + 踩坑）
setup/                   电脑侧全生命周期环境准备（adb 驱动；日常运维基本不用，损坏/重装时用）
  setup.sh               安装、按阶段修复与体检
  README.md              前置条件、存储权限和恢复步骤
  phone/                 在手机 Termux 内执行的分阶段脚本
    packages.sh          基础包安装
    claude.sh            Claude Code（glibc-runner）安装/升级
  tests/                 电脑侧离线回归测试（不连手机；改脚本后维护者跑）
module/                  KernelSU 模块源码
  install.sh             一键安装/升级（Termux 用户运行，内部 su；--rebuild 重编 shim）
  module.prop
  post-fs-data.sh        停原生 HAL 入口 + 启动 supervisor + 初始化配置
  service.sh             late_start 检查 supervisor
  bin/usbd.sh            supervisor：tmpfs overlay /vendor/lib64 + LD_PRELOAD 跑原生 HAL，失败回退
  bin/nodesd.sh          每秒维持 /dev/hidg0、/dev/ttyGS<N>
  bin/usbctl             命令行：status/hid/acm/storage/tether/media/config/apply/image/log
  bin/hidctl.py          HID 报告发送
  lib/gadgetshim.c       LD_PRELOAD shim（源码）
  lib/hid-kbd.desc       63 字节 boot keyboard 报告描述符
  lib/build.sh           用 Termux clang 编 libgadgetshim.so（.so 不进仓库）
tools/                   宿主侧基础脚本与 USB 通道工具箱
  README.md              分类说明、各脚本作用与用法
  http-server/           HTTP 命令通道
    http-server.py       HTTP 服务与 start/stop/status/run CLI
    win-cmd.sh           命令下发
    payload/             HTTP agent 模板与公钥
  connection-guide.md   Windows / Linux 连接操作教程（实测流程与踩坑）
  windows-serial/       CDC-ACM 串口 agent 与 USBOPS 镜像（Windows + Linux）
    agent-win.ps1        Windows 串口 agent
    acm_agent2.py        Linux 串口 agent（ModemManager 重试 + CLOCAL）
    r.bat                提权启动 agent
    make-usbops.sh       生成 USBOPS FAT 镜像（mformat/mcopy）
  windows-ssh/           Windows SSH 安装与命令脚本
    win-enable-ssh.ps1   安装 OpenSSH 并写入手机公钥
    win-ssh.sh           经 SSH 执行 PowerShell
  photo/                 手机本地图片查找
    latest-photo.sh      找最新照片/截图绝对路径
```

运行时状态在 `/data/adb/usb-gadget/`：`config`、`log`、`acm_dev`。

## 新手机 / 修复：电脑上跑 setup

```bash
./setup/setup.sh          # 初始化
./setup/setup.sh verify   # 只体检
```

阶段与退出码见 [setup/README.md](setup/README.md)。

## 仅手动安装模块（已完成全量初始化则跳过）

```bash
pkg install python clang
./module/install.sh        # 以 Termux 普通用户运行
```

## 首次安装后重启并验证（两种方式通用，手机上执行）

```bash
su -c reboot
su -c '/data/adb/modules/usb-gadget/bin/usbctl status'   # 期望 hal: pid=... shim=yes
```

把本仓库拷到手机 `~/.claude/skills/phone-ops/` 后，对 Claude Code 说“安装 usb-gadget”即可按 `SKILL.md` 自动完成。

## 原理

- post-fs-data 里 `ctl.stop vendor.usb-gadget-hal`，`usbd.sh` 在 busybox `unshare -m` 私有 mount namespace 中用 tmpfs overlay 给 `/vendor/lib64` 放入 `libgadgetshim.so`，再 `LD_PRELOAD` 运行同一个原生 HAL 二进制（Android linker 只允许 vendor 路径下的 preload）。
- HAL 每次写 UDC 绑定时，shim 按配置把 `hid.usb0` / `acm.GS0` / `mass_storage.0` 建好并 symlink 到空闲槽位（高位 15→3，不与 HAL 的 function0..N 冲突），随后 mknod `/dev/hidg0`、`/dev/ttyGS<N>`。
- framework 仍看到原生 HAL：切 USB 共享、adb、MTP、插拔线都会重新绑定，附加功能自动恢复。
- 兜底：configfs 180s 超时或 HAL 连续 3 次秒退，`ctl.start vendor.usb-gadget-hal` 退回原生 HAL。
- 存储镜像须为 FAT，SELinux 标签 `u:object_r:media_rw_data_file:s0`（`usbctl` 自动 `chcon`）。

## 已知边界

- `storage` 一次只支持一个镜像文件。
- `hid alttext` 仅 Windows 有效（NumLock 开）；Linux 用 `hid type`/`key`。
- shim 按文件名 `usb_gadget/g1/UDC` 识别绑定写；系统升级改名需同步改 `gadgetshim.c` 的 `UDC_SUFFIX`。
- 切换功能 / `apply` 会重绑 USB，adb 闪断几秒。
- HID 敲键前先 `hid probe`；永不手改 `/config/usb_gadget`、不 `rmdir` functions 目录（内核死锁）。

## 回滚

- 运行中：`su -c 'touch /data/adb/modules/usb-gadget/disable'` 后重启恢复原生 HAL。
- 严重问题：recovery 下删除 `/data/adb/modules/usb-gadget`（不碰系统分区，删除即恢复）。

## 已验证（2026-12-27，Linux 主机）

1. 开机后 `status`：`shim=yes`、udc 已绑定、adb 正常；重启后附加功能保持。
2. USB 网络共享开关正常，主机通过 DHCP 获取地址。
3. `hid on` + `hid probe` ok；`hid type` 打字正常；`hid alttext` 在 Linux 无效。
4. `storage on` + FAT 镜像 → 主机自动挂载可读；`acm on` → `/dev/ttyACM0` 双向通。
5. 五功能同时在线：ffs.adb + ncm.gs9 + mass_storage.0 + acm.GS0 + hid.usb0。

## Windows 与 Linux 连接实测（2026-12-27）

操作教程（准备、VPN 劫持、HID 输入、HTTP/SSH/ACM/U 盘全流程与踩坑）见 [tools/connection-guide.md](tools/connection-guide.md)。两台测试主机上的结果不代表所有系统版本、驱动和安全策略都兼容。

## 待验证

- 更多 Windows 版本及多设备同时连接的兼容性。
- 关闭模块后原生 HAL 恢复。

## 许可证

[MIT](LICENSE)

