# win-enable-ssh.ps1
# Enable OpenSSH Server on Windows and install the phone's SSH public key.
# Auto-elevates via UAC when not run as Administrator.
#
# Usage (from the phone over USB HID, with tools/http-server running):
#   tools/http-server/http-server.py start   # serves /win-enable-ssh.ps1 and /key.pub
#   Win+R -> powershell -nop -ep bypass -c "iex(iwr http://<PHONE_IP>:8080/win-enable-ssh.ps1 -useb)"
# Or run locally as Administrator:
#   powershell -ep bypass -File win-enable-ssh.ps1 -PhoneIP <PHONE_IP> [-PhonePort 8080]

$PhoneIP = ''
$PhonePort = 8080
for ($i = 0; $i -lt $args.Count; $i++) {
    switch ("$($args[$i])".ToLower()) {
        '-phoneip'   { if ($i + 1 -lt $args.Count) { $PhoneIP = "$($args[$i + 1])"; $i++ } }
        '-phoneport' { if ($i + 1 -lt $args.Count) { $PhonePort = [int]$args[$i + 1]; $i++ } }
    }
}

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# Force TLS 1.2 (PowerShell 5.1 defaults to TLS 1.0; GitHub/Windows Update fail)
try {
    [Net.ServicePointManager]::SecurityProtocol = `
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

# If not told, assume the phone is the gateway of the USB tethering adapter.
if (-not $PhoneIP) {
    try {
        $nic = Get-NetIPConfiguration |
            Where-Object { $_.NetAdapter.InterfaceDescription -match 'RNDIS|Remote NDIS|USB Ethernet|Android|Google' } |
            Select-Object -First 1
        if ($nic -and $nic.IPv4DefaultGateway) {
            $PhoneIP = $nic.IPv4DefaultGateway.NextHop
        }
    } catch { }
}

$KeyUrl  = ''
$SelfUrl = ''
if ($PhoneIP) {
    $KeyUrl  = "http://${PhoneIP}:${PhonePort}/key.pub"
    $SelfUrl = "http://${PhoneIP}:${PhonePort}/win-enable-ssh.ps1"
}

function Say($msg, $color = 'Gray') { Write-Host $msg -ForegroundColor $color }

Say ""
Say "==================================================" 'Cyan'
Say "  USB gadget - Windows SSH 引导" 'Cyan'
Say "==================================================" 'Cyan'
Say "  主机: $env:COMPUTERNAME   用户: $env:USERNAME"
Say ""

# ---------- 0. 管理员检查 / 自动提权 ----------
$isAdmin = ([Security.Principal.WindowsPrincipal] `
            [Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Say "[!] 当前非管理员，正在请求提权（请在弹窗中点『是』）..." 'Yellow'
    try {
        if ($MyInvocation.MyCommand.Path) {
            $ea = @('-nop','-ep','bypass','-File',$PSCommandPath)
            if ($PhoneIP) { $ea += @('-PhoneIP',$PhoneIP,'-PhonePort',"$PhonePort") }
            Start-Process powershell -Verb RunAs -ArgumentList $ea
        } elseif ($SelfUrl) {
            Start-Process powershell -Verb RunAs -ArgumentList '-nop','-ep','bypass','-c',"iex(iwr '$SelfUrl' -UseBasicParsing)"
        } else {
            throw "无法确定脚本路径，请以管理员身份运行 PowerShell"
        }
        Say "[OK] 已弹出 UAC 窗口，请点『是』，新窗口会继续。" 'Green'
    } catch {
        Say "[X] 提权失败: $_" 'Red'
        Say "    请手动以管理员身份运行 PowerShell，再执行:" 'Yellow'
        if ($SelfUrl) { Say "      iex(iwr $SelfUrl -UseBasicParsing)" 'White' }
    }
    Start-Sleep -Seconds 2
    exit
}

Say "[OK] 管理员权限确认" 'Green'
Say ""

# ---------- 1. 安装 OpenSSH Server ----------
Say "[1/6] 检查 OpenSSH Server ..."
$cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' -ErrorAction SilentlyContinue
$have = $false
if ($cap -and $cap.State -eq 'Installed') {
    Say "      已安装" 'Green'
    $have = $true
} elseif ($cap) {
    Say "      正在安装（可能需要几分钟）..." 'Yellow'
    try {
        Add-WindowsCapability -Online -Name $cap.Name -ErrorAction Stop | Out-Null
        Say "      安装完成" 'Green'
        $have = $true
    } catch {
        Say "      安装失败: $_" 'Red'
    }
} else {
    Say "      未找到 OpenSSH.Server 能力" 'Red'
}

if (-not $have) {
    Say "      尝试从 GitHub 下载便携版..." 'Yellow'
    $zip = "$env:TEMP\openssh-win64.zip"
    $dst = "C:\Program Files\OpenSSH"
    try {
        $rel = Invoke-RestMethod 'https://api.github.com/repos/PowerShell/Win32-OpenSSH/releases/latest' -UseBasicParsing
        $asset = $rel.assets | Where-Object { $_.name -like '*OpenSSH-Win64.zip' } | Select-Object -First 1
        Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
        Expand-Archive -Path $zip -DestinationPath "$env:TEMP\ossh" -Force
        New-Item -ItemType Directory -Force -Path $dst | Out-Null
        Copy-Item "$env:TEMP\ossh\OpenSSH-Win64\*" $dst -Recurse -Force
        & "$dst\install-sshd.ps1"
        $have = $true
        Say "      便携版安装完成" 'Green'
    } catch {
        Say "      回退方案也失败: $_" 'Red'
    }
}

if (-not $have) {
    Say ""
    Say "[X] OpenSSH Server 安装失败。" 'Red'
    Read-Host "按回车关闭"
    exit 1
}
Say ""

# ---------- 2. 服务 ----------
Say "[2/6] 启动 sshd 并设为开机自启 ..."
try {
    Set-Service   -Name sshd -StartupType Automatic -ErrorAction SilentlyContinue
    Start-Service -Name sshd -ErrorAction SilentlyContinue
    Restart-Service -Name sshd -ErrorAction SilentlyContinue
    $svc = Get-Service sshd
    Say "      状态: $($svc.Status)   启动类型: $($svc.StartType)" 'Green'
} catch {
    Say "      服务操作失败: $_" 'Red'
}
Say ""

# ---------- 3. 防火墙 ----------
Say "[3/6] 防火墙放行 22 端口 ..."
try {
    $rule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
    if (-not $rule) {
        New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' `
            -DisplayName 'OpenSSH Server (sshd)' `
            -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
        Say "      已创建规则" 'Green'
    } else {
        Say "      规则已存在" 'Green'
    }
} catch {
    Say "      防火墙配置失败: $_" 'Red'
}
Say ""

# ---------- 4. 公钥 ----------
Say "[4/6] 安装运维公钥 ..."
$key = ''
if ($KeyUrl) {
    try {
        $fetched = (Invoke-WebRequest $KeyUrl -UseBasicParsing -TimeoutSec 5).Content.Trim()
        if ($fetched -like 'ssh-*') { $key = $fetched }
    } catch { }
}

if (-not $key) {
    Say "      未获取到公钥（需要 -PhoneIP 且 HTTP 服务目录里有 key.pub），跳过公钥安装" 'Yellow'
} else {
    $fp = $key.Split(' ')[1]

    # 管理员用户走 administrators_authorized_keys
    $adminKeys = "$env:ProgramData\ssh\administrators_authorized_keys"
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $adminKeys) | Out-Null
        if (-not (Test-Path $adminKeys)) { New-Item -Path $adminKeys -ItemType File -Force | Out-Null }
        $cur = Get-Content $adminKeys -Raw -ErrorAction SilentlyContinue
        if ($cur -notmatch [regex]::Escape($fp)) { Add-Content -Path $adminKeys -Value $key }
        icacls.exe $adminKeys /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null
        Say "      已写入 administrators_authorized_keys" 'Green'
    } catch {
        Say "      写入失败: $_" 'Red'
    }

    # 当前用户也放一份
    try {
        $userDir = "$env:USERPROFILE\.ssh"
        New-Item -ItemType Directory -Force -Path $userDir | Out-Null
        $userKeys = "$userDir\authorized_keys"
        if (-not (Test-Path $userKeys)) { New-Item -Path $userKeys -ItemType File -Force | Out-Null }
        $cur = Get-Content $userKeys -Raw -ErrorAction SilentlyContinue
        if ($cur -notmatch [regex]::Escape($fp)) { Add-Content -Path $userKeys -Value $key }
        Say "      已写入 $userKeys" 'Green'
    } catch {
        Say "      写入失败: $_" 'Red'
    }
}
Say ""

# ---------- 5. sshd_config ----------
Say "[5/6] 检查 sshd_config ..."
$cfg = "$env:ProgramData\ssh\sshd_config"
if (Test-Path $cfg) {
    $c = Get-Content $cfg -Raw
    if ($c -notmatch '(?m)^\s*PubkeyAuthentication\s+yes') {
        Add-Content -Path $cfg -Value "`r`nPubkeyAuthentication yes"
        Say "      已开启 PubkeyAuthentication" 'Green'
    } else {
        Say "      PubkeyAuthentication 已开启" 'Green'
    }
    Restart-Service -Name sshd -ErrorAction SilentlyContinue
} else {
    Say "      未找到 sshd_config" 'Yellow'
}
Say ""

# ---------- 6. 报告 ----------
Say "[6/6] 完成" 'Green'
Say ""
Say "==================================================" 'Cyan'
Say "  SSH 已就绪" 'Green'
Say "==================================================" 'Cyan'
Say "  主机名 : $env:COMPUTERNAME"
Say "  用户名 : $env:USERNAME"
Say ""
Say "  IPv4 地址:"
try {
    Get-NetIPAddress -AddressFamily IPv4 |
        Where-Object { $_.IPAddress -ne '127.0.0.1' } |
        ForEach-Object { Say "    $($_.IPAddress)   [$($_.InterfaceAlias)]" 'White' }
} catch {
    ipconfig | Select-String 'IPv4'
}
Say ""
Say "  手机可尝试:  ssh $env:USERNAME@<USB网段地址>" 'Gray'
Say "  停用服务:    Stop-Service sshd" 'DarkGray'
Say "  彻底移除:    Remove-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0" 'DarkGray'
Say ""
Read-Host "按回车关闭此窗口"
