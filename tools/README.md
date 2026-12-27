# tools — 分类脚本说明书

`setup/` 只负责电脑端 ADB 安装与修复，`module/` 是 KernelSU 模块和 `usbctl`。本目录放手机侧/目标机侧的可直接调用脚本。

| 目录 | 用途 | 主要入口 |
|---|---|---|
| [http-server/](http-server/) | 手机侧 HTTP 命令服务，不依赖 SSH | `http-server.py`、`win-cmd.sh` |
| [windows-serial/](windows-serial/) | Windows / Linux 主机 CDC-ACM 串口 agent 和 U 盘引导 | `agent-win.ps1`、`acm_agent2.py`、`r.bat`、`make-usbops.sh` |
| [windows-ssh/](windows-ssh/) | 给 Windows 安装 OpenSSH / 经 SSH 执行 PowerShell | `win-enable-ssh.ps1`、`win-ssh.sh` |
| [photo/](photo/) | 查找最新照片/截图，交给 Claude Read | `latest-photo.sh` |

## http-server

负责 HTTP 服务本身：`http-server.py` 提供 `/agent`、`/lagent`、`/cmd.txt`、`/cgi-bin/log`、`/cgi-bin/ack`、`/static/<file>`，并兼容 `win-enable-ssh.ps1` 需要的 `/key.pub` 和 `/win-enable-ssh.ps1`。`win-cmd.sh` 写入命令并读取回传。

网络共享、HID、SSH、串口、U 盘等底层 USB 操作直接使用 `<usbctl>` 或本目录其它分类，不在这里重复实现。完整步骤见 [http-server/README.md](http-server/README.md)。

## windows-serial

Windows 没有 SSH 时用串口通道（Linux 主机同理）：

```bash
bash ./windows-serial/make-usbops.sh     # USBOPS 镜像：r.bat + agent-win.ps1 + acm_agent2.py
```

目标 Windows 挂载 U 盘后，`r.bat` 会提权启动 `agent-win.ps1`（自动选口优先手机的 `VID_18D1`，避开 CH340 等适配器）；agent 通过 COM 口接收命令并回传 `[start] ... [Ns]`。Linux 主机的串口 agent 是 `acm_agent2.py`（内置 ModemManager `EBUSY` 重试和 `CLOCAL`）。手机侧 USB 串口开关/节点直接用 `<usbctl> acm on|dev|send|tail`。`make-usbops.sh` 依赖 `mtools`，手机上用 `bash` 调用（Termux 没有 `/usr/bin/env`）。

## windows-ssh

已有 SSH 通道时：

```bash
./windows-ssh/win-ssh.sh 'Get-Partition | Format-Table'
./windows-ssh/win-ssh.sh -f script.ps1 -t 60
```

目标是 `$WINHOST`（默认 `winbox`）。需要先在 Windows 上安装 OpenSSH：

```powershell
powershell -ep bypass -File win-enable-ssh.ps1 -PhoneIP <手机IP>
```

或由手机通过 HID 启动 `win-enable-ssh.ps1`；配合 `http-server.py` 启动的 HTTP 服务时，脚本会自动从 `/win-enable-ssh.ps1` 和 `/key.pub` 获取自身和公钥。

## photo

```bash
./photo/latest-photo.sh [N] [camera|shot|download|all]
```

输出最新图片的绝对路径，供 Claude Read 工具查看；依赖 `termux-setup-storage` 和共享存储权限。

## 测试与注意

[Windows / Linux 连接操作教程](connection-guide.md)

- 本目录不实现 USB 内核/gadget 逻辑；HID、USB 网络共享、ACM、U 盘一律走 `<usbctl>`。
- HID 敲键前先 `<usbctl> hid probe`；写入前确认 `/dev/hidg0` 是字符设备。
- 串口写完等待约 1 秒，主机侧同一时间只能有一个读取者。
- 目标 Windows 的 PowerShell/COM 口权限与 U 盘卷标（`USBOPS`）会影响串口引导；详见各脚本头部注释。
