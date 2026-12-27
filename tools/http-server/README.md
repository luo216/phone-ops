# tools/http-server — HTTP 命令通道

本目录只实现手机侧 HTTP 命令服务。USB 网络共享、HID 键盘、SSH 和 CDC-ACM 串口已经分别由 `usbctl` 和 `tools/` 下脚本提供，这里不重复实现。

## 使用

```bash
# 1. 用现有 usbctl 准备网络和 HID
<usbctl> tether on
<usbctl> hid on
<usbctl> hid probe                 # 必须返回 ok 再敲键

# 2. 启动 HTTP 服务（8080，2 小时后自动关闭）
python3 -I http-server.py start
python3 -I http-server.py status

# 3. 用 HID 在目标机启动 agent 后，下发命令
./win-cmd.sh "hostname" 30
./win-cmd.sh --tail

# 4. 结束
python3 -I http-server.py stop
```

`win-cmd.sh` 直接读写本目录的 `payload/cmd.txt` 和 `.agent.log`。HTTP 服务启动后按请求的 `Host` 头动态渲染 agent 的 IP/端口，避免 IP 变化后重做模板；启动/停止/状态也可直接用 `http-server.py` 的 `start` / `stop` / `status` / `run` / `tail` 子命令。

### 端点

| 路径 | 作用 |
|---|---|
| `/agent`、`/a` | 渲染 PowerShell agent 模板 |
| `/lagent` | 渲染 Linux bash agent 模板 |
| `/cmd.txt` | 读取命令槽 |
| `/cgi-bin/log?d=...` | 追加输出 |
| `/cgi-bin/ack` | 清空命令槽 |
| `/static/<file>` | 白名单文件（`key.pub`，可选 `OpenSSH-Win64.zip`） |
| `/key.pub` | 兼容 `win-enable-ssh.ps1` 的公钥地址 |
| `/win-enable-ssh.ps1` | 兼容 `win-enable-ssh.ps1` 的自举地址 |

SSH 使用 `tools/windows-ssh/win-enable-ssh.ps1` / `win-ssh.sh`；串口使用 `<usbctl> acm ...`；HID 和 USB 网络共享使用 `<usbctl>`。HTTP 服务同时兼容 `win-enable-ssh.ps1` 请求的 `/key.pub` 和 `/win-enable-ssh.ps1`。完整 USB 操作见 [SKILL.md](../../SKILL.md) 和 [tools/README.md](../README.md)。

运行时文件：`.agent.log`、`.httpd.log`、`.httpd.pid`、`payload/cmd.txt`（均被 `.gitignore` 忽略）。
