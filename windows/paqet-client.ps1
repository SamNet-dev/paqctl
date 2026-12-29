#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Paqet/GFK Windows Client v1.1.1 - Bypass Firewall Restrictions

.DESCRIPTION
    This script helps you connect to your server through firewalls that block normal connections.
    It supports two backends:

    PAQET (Recommended for most users)
    ---------------------------------
    * Simple all-in-one solution with built-in SOCKS5 proxy
    * Uses KCP protocol over raw sockets to bypass DPI
    * Works on: Windows (with Npcap)
    * Configuration: Just needs server IP, port, and encryption key
    * Proxy: 127.0.0.1:1080 (SOCKS5)

    GFW-KNOCKER (For heavily restricted networks)
    ---------------------------------------------
    * Uses "violated TCP" packets + QUIC tunnel to evade deep packet inspection
    * More complex but better at evading sophisticated firewalls (like GFW)
    * Works on: Windows (with Npcap + Python)
    * Requires: Xray running on server port 443
    * Proxy: 127.0.0.1:14000 (forwards to server's Xray SOCKS5)

    CAN I RUN BOTH?
    ---------------
    Yes! Both can run simultaneously on different ports:
    * Paqet SOCKS5: 127.0.0.1:1080
    * GFK tunnel:   127.0.0.1:14000
    This lets you have a backup if one method gets blocked.

.NOTES
    Requirements:
    * Administrator privileges (for raw socket access)
    * Npcap (https://npcap.com) - auto-installed if missing
    * Python 3.10+ (GFK only) - auto-installed if missing
#>

param(
    [string]$ServerAddr,
    [string]$Key,
    [string]$Action = "menu",  # menu, run, install, config, stop, status
    [string]$Backend = "",     # paqet, gfk (auto-detect if not specified)
    [switch]$WatchdogCheck
)

$ErrorActionPreference = "Stop"

# Directories and pinned versions (for stability - update after testing new releases)
$ClientVersion = "v1.1.1"
$InstallDir = "C:\paqet"
$PaqetExe = "$InstallDir\paqet_windows_amd64.exe"
$PaqetVersion = "v1.0.0-alpha.21"   # Tested version. Server and all clients must run the same one.
$GfkDir = "$InstallDir\gfk"
$ConfigFile = "$InstallDir\config.yaml"
$SettingsFile = "$InstallDir\settings.conf"

# Npcap (pinned version)
$NpcapVersion = "1.80"
$NpcapUrl = "https://npcap.com/dist/npcap-$NpcapVersion.exe"
$NpcapInstaller = "$env:TEMP\npcap-$NpcapVersion.exe"

# GFK scripts - bundled locally for faster setup (only works when running from downloaded repo)
# When running via "irm | iex", $MyInvocation.MyCommand.Path is null
$ScriptDir = if ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path } else { $null }
$GfkLocalDir = if ($ScriptDir) { "$ScriptDir\..\gfk\client" } else { $null }
$GfkFiles = @("mainclient.py", "quic_client.py", "vio_client.py")  # parameters.py is generated

# Colors
function Write-Info { Write-Host "[INFO] $args" -ForegroundColor Cyan }
function Write-Success { Write-Host "[OK] $args" -ForegroundColor Green }
function Write-Warn { Write-Host "[WARN] $args" -ForegroundColor Yellow }
function Write-Err { Write-Host "[ERROR] $args" -ForegroundColor Red }

# Input validation (security: prevent config injection)
function Test-ValidIP {
    param([string]$IP)
    if ($IP -notmatch '^([0-9]{1,3}\.){3}[0-9]{1,3}$') { return $false }
    foreach ($octet in $IP.Split('.')) { if ([int]$octet -gt 255) { return $false } }
    return $true
}

function Test-ValidMAC {
    param([string]$MAC)
    return $MAC -match '^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$'
}

# Keys and auth codes: same character set as paqctl.sh (safe in YAML, Python and config strings)
function Test-ValidSecret {
    param([string]$s)
    return $s -match '^[A-Za-z0-9._~+/=@:,#%^*-]+$'
}

function Test-ValidPort {
    param([string]$Port)
    return ($Port -match '^[0-9]{1,5}$' -and [int]$Port -ge 1 -and [int]$Port -le 65535)
}

function Test-ValidHostPort {
    param([string]$Address)
    if ($Address -notmatch '^(\[[0-9a-fA-F:]+\]|[0-9a-zA-Z._-]+):([0-9]+)$') { return $false }
    return (Test-ValidPort $Matches[2])
}

# GFK port mappings: local:remote[,local:remote...]
function Test-ValidMappings {
    param([string]$Mappings)
    if ($Mappings -notmatch '^[0-9]+:[0-9]+(,[0-9]+:[0-9]+)*$') { return $false }
    $seen = @()
    foreach ($pair in $Mappings.Split(',')) {
        $local, $remote = $pair.Split(':')
        if (-not (Test-ValidPort $local) -or -not (Test-ValidPort $remote) -or $seen -contains $local) { return $false }
        $seen += $local
    }
    return $true
}

#=======================================================================
# Prerequisite Checks
#=======================================================================

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-Npcap {
    $npcapPath = "C:\Windows\System32\Npcap"
    $wpcapDll = "C:\Windows\System32\wpcap.dll"
    return (Test-Path $npcapPath) -or (Test-Path $wpcapDll)
}

# Python 3.10+ command. The watchdog runs as SYSTEM, which may not have the user's PATH, so it uses the saved path.
function Get-PythonCmd {
    foreach ($cmd in @("python", (Get-Setting -Key "PYTHON_EXE"))) {
        if (-not $cmd) { continue }
        try {
            $version = & $cmd --version 2>&1 | Out-String
            if ($version -match 'Python 3\.([0-9]+)' -and [int]$Matches[1] -ge 10) { return $cmd }
        } catch {}
    }
    return $null
}

function Test-Python {
    return [bool](Get-PythonCmd)
}

function Install-NpcapIfMissing {
    if (Test-Npcap) { return $true }

    Write-Host ""
    Write-Host "===============================================" -ForegroundColor Red
    Write-Host "  NPCAP REQUIRED" -ForegroundColor Red
    Write-Host "===============================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Npcap is required for raw socket access."
    Write-Host ""
    Write-Host "  IMPORTANT: During installation, check:" -ForegroundColor Yellow
    Write-Host "  [x] Install Npcap in WinPcap API-compatible Mode" -ForegroundColor Yellow
    Write-Host ""

    $choice = Read-Host "  Download and install Npcap now? [Y/n]"
    if ($choice -match "^[Nn]") {
        Write-Warn "Please install Npcap from https://npcap.com"
        return $false
    }

    Write-Info "Downloading Npcap $NpcapVersion..."
    try {
        Invoke-WebRequest -Uri $NpcapUrl -OutFile $NpcapInstaller -UseBasicParsing
        Write-Success "Downloaded"
    } catch {
        Write-Err "Download failed. Please install manually from https://npcap.com"
        Start-Process "https://npcap.com/#download"
        return $false
    }

    Write-Info "Launching Npcap installer..."
    Write-Host "  Check: [x] WinPcap API-compatible Mode" -ForegroundColor Yellow
    Start-Process -FilePath $NpcapInstaller -Wait | Out-Null
    Remove-Item $NpcapInstaller -Force -ErrorAction SilentlyContinue

    Start-Sleep -Seconds 2
    if (Test-Npcap) {
        Write-Success "Npcap installed!"
        return $true
    } else {
        Write-Err "Npcap installation failed or cancelled"
        return $false
    }
}

function Install-PythonIfMissing {
    if (Test-Python) { return $true }

    Write-Host ""
    Write-Host "===============================================" -ForegroundColor Red
    Write-Host "  PYTHON 3.10+ REQUIRED" -ForegroundColor Red
    Write-Host "===============================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  GFW-knocker requires Python 3.10 or newer"
    Write-Host ""
    Write-Host "  Please install Python from:" -ForegroundColor Yellow
    Write-Host "  https://www.python.org/downloads/" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  IMPORTANT: Check 'Add Python to PATH' during install!" -ForegroundColor Yellow
    Write-Host ""

    $choice = Read-Host "  Open Python download page? [Y/n]"
    if ($choice -notmatch "^[Nn]") {
        Start-Process "https://www.python.org/downloads/"
    }

    Read-Host "  Press Enter after installing Python" | Out-Null
    # This session still has the old PATH
    $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")

    if (Test-Python) {
        Write-Success "Python detected!"
        return $true
    } else {
        Write-Err "Python not found. Please restart PowerShell after installing."
        return $false
    }
}

function Install-PythonPackages {
    Write-Info "Installing Python packages (scapy, aioquic)..."
    $ErrorActionPreference = "Continue"  # pip prints warnings to stderr, which "Stop" turns into errors
    try {
        $python = Get-PythonCmd
        & $python -m pip install --quiet --upgrade pip 2>&1 | Out-Null
        & $python -m pip install --quiet scapy aioquic 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "pip exited with code $LASTEXITCODE" }
        Write-Success "Python packages installed"
        return $true
    } catch {
        Write-Err "Failed to install Python packages: $_"
        Write-Info "Try manually: pip install scapy aioquic"
        return $false
    }
}

#=======================================================================
# Network Detection
#=======================================================================

function Get-NetworkInfo {
    # Prefer the adapter that has the default route
    $adapter = $null
    $route = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
             Where-Object { $_.NextHop -ne "0.0.0.0" } |
             Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
    if ($route) {
        $adapter = Get-NetAdapter | Where-Object { $_.ifIndex -eq $route.InterfaceIndex } | Select-Object -First 1
    }

    if (-not $adapter) {
        $adapter = Get-NetAdapter | Where-Object {
            $_.Status -eq "Up" -and
            $_.InterfaceDescription -notmatch "Virtual|VirtualBox|VMware|Hyper-V|Loopback"
        } | Select-Object -First 1
    }

    if (-not $adapter) {
        $adapter = Get-NetAdapter | Where-Object { $_.Status -eq "Up" } | Select-Object -First 1
    }

    if (-not $adapter) {
        Write-Err "No active network adapter found"
        return $null
    }

    $ifIndex = $adapter.ifIndex
    $ipConfig = Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.PrefixOrigin -ne "WellKnown" } | Select-Object -First 1
    $gateway = Get-NetRoute -InterfaceIndex $ifIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
               Select-Object -First 1

    if (-not $ipConfig) {
        Write-Err "No IPv4 address found on $($adapter.Name)"
        return $null
    }

    $gatewayIP = if ($gateway) { $gateway.NextHop } else { $null }
    $gatewayMAC = $null

    if ($gatewayIP) {
        $null = Test-Connection -ComputerName $gatewayIP -Count 1 -ErrorAction SilentlyContinue
        $arpEntry = Get-NetNeighbor -IPAddress $gatewayIP -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($arpEntry -and $arpEntry.LinkLayerAddress -and $arpEntry.LinkLayerAddress -notmatch "^(00[-:]?)+$") {
            $gatewayMAC = $arpEntry.LinkLayerAddress -replace "-", ":"
        }
    }

    return @{
        Name = $adapter.Name
        Guid = $adapter.InterfaceGuid
        IP = $ipConfig.IPAddress
        GatewayIP = $gatewayIP
        GatewayMAC = $gatewayMAC
    }
}

#=======================================================================
# Backend Detection
#=======================================================================

function Get-InstalledBackend {
    if (Test-Path $SettingsFile) {
        $content = Get-Content $SettingsFile -ErrorAction SilentlyContinue
        foreach ($line in $content) {
            if ($line -match '^BACKEND="?(\w+)"?') {
                return $Matches[1]
            }
        }
    }
    if (Test-Path $PaqetExe) { return "paqet" }
    if (Test-Path "$GfkDir\mainclient.py") { return "gfk" }
    return $null
}

function Get-Setting {
    param([string]$Key, [string]$DefaultValue = "")
    if (Test-Path $SettingsFile) {
        $content = Get-Content $SettingsFile -ErrorAction SilentlyContinue
        foreach ($line in $content) {
            if ($line -match "^$Key=(.*)$") {
                $val = $Matches[1] -replace '^"|"$','' -replace "^'|'$",''
                return $val
            }
        }
    }
    return $DefaultValue
}

function Save-Settings {
    param(
        [string]$Backend,
        [string]$ServerAddr = "",
        [string]$SocksPort = "",
        [string]$RoutingMode = "",
        [string]$ForwardPort = "",
        [string]$ForwardTarget = "",
        [string]$KcpProfile = "",
        [string]$KcpMtu = "",
        [string]$TurboEnabled = "",
        [string]$WatchdogEnabled = "",
        [string]$PythonExe = ""
    )

    $existing = @{}
    if (Test-Path $SettingsFile) {
        Get-Content $SettingsFile -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_ -match '^([^=]+)=(.*)$') {
                $existing[$Matches[1]] = ($Matches[2] -replace '^"|"$','' -replace "^'|'$",'')
            }
        }
    }

    if ($Backend) { $existing["BACKEND"] = $Backend }
    if ($ServerAddr) { $existing["SERVER_ADDR"] = $ServerAddr }
    if ($SocksPort) { $existing["SOCKS_PORT"] = $SocksPort }
    if ($RoutingMode) { $existing["ROUTING_MODE"] = $RoutingMode }
    if ($ForwardPort) { $existing["FORWARD_PORT"] = $ForwardPort }
    if ($ForwardTarget) { $existing["FORWARD_TARGET"] = $ForwardTarget }
    if ($KcpProfile) { $existing["KCP_PROFILE"] = $KcpProfile }
    if ($KcpMtu) { $existing["KCP_MTU"] = $KcpMtu }
    if ($PythonExe) { $existing["PYTHON_EXE"] = $PythonExe }
    if ($TurboEnabled) { $existing["TURBO_ENABLED"] = $TurboEnabled }
    if ($WatchdogEnabled) { $existing["WATCHDOG_ENABLED"] = $WatchdogEnabled }

    if (-not (Test-Path $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    }

    $lines = @()
    foreach ($key in $existing.Keys) {
        $lines += "$key=`"$($existing[$key])`""
    }
    [System.IO.File]::WriteAllLines($SettingsFile, $lines)
}

# Read back the GFK config. Returns $null if GFK is not configured.
function Get-GfkParams {
    if (-not (Test-Path "$GfkDir\parameters.py")) { return $null }
    $c = Get-Content "$GfkDir\parameters.py" -Raw
    $p = @{ Server = ""; Auth = ""; Mappings = "14000:443"; Socks = ""; VioPort = "45000"; QuicPort = "25000"; TcpFlags = "AP"; Mtu = "1200" }
    if ($c -match '(?m)^(?:vps_ip|REMOTE_HOST)\s*=\s*["'']([^"'']+)["'']') { $p.Server = $Matches[1] }
    if ($c -match '(?m)^(?:quic_auth_code|AUTH_CODE)\s*=\s*b?["'']([^"'']+)["'']') { $p.Auth = $Matches[1] }
    if ($c -match '(?m)^tcp_port_mapping\s*=\s*\{([^}]+)\}') { $p.Mappings = $Matches[1] -replace '\s', '' }
    if ($c -match '(?m)^socks_port\s*=\s*([0-9]+)') { $p.Socks = $Matches[1] }
    if ($c -match '(?m)^vio_tcp_server_port\s*=\s*([0-9]+)') { $p.VioPort = $Matches[1] }
    if ($c -match '(?m)^quic_server_port\s*=\s*([0-9]+)') { $p.QuicPort = $Matches[1] }
    if ($c -match '(?m)^tcp_flags\s*=\s*["'']([A-Z]+)["'']') { $p.TcpFlags = $Matches[1] }
    if ($c -match '(?m)^quic_mtu\s*=\s*([0-9]+)') { $p.Mtu = $Matches[1] }
    $p.Socks = Get-GfkSocksPort -Mappings $p.Mappings -Wanted $p.Socks
    return $p
}

# Local port of the SOCKS5 mapping. paqctl adds that mapping last.
function Get-GfkSocksPort {
    param([string]$Mappings, [string]$Wanted = "")
    $locals = @($Mappings.Split(',') | ForEach-Object { $_.Split(':')[0] })
    if ($locals -contains $Wanted) { return $Wanted }
    return $locals[-1]
}

# Local SOCKS5 port of a backend
function Get-ProxyPort {
    param([string]$Backend)
    if ($Backend -eq "gfk") {
        $p = Get-GfkParams
        if ($p) { return $p.Socks }
        return "14000"
    }
    return (Get-Setting -Key "SOCKS_PORT" -DefaultValue "1080")
}

#=======================================================================
# Paqet Functions
#=======================================================================

function Install-Paqet {
    Write-Host ""
    Write-Host "  Installing PAQET" -ForegroundColor Green
    Write-Host "  ----------------" -ForegroundColor Green
    Write-Host "  Paqet is an all-in-one proxy solution with built-in SOCKS5."
    Write-Host "  It uses KCP protocol over raw sockets to bypass firewalls."
    Write-Host ""
    Write-Host "  What will be installed:" -ForegroundColor Yellow
    Write-Host "    1. Npcap (for raw socket access)"
    Write-Host "    2. Paqet binary"
    Write-Host ""
    Write-Host "  After setup, configure with your server's IP:port and key."
    Write-Host "  Your proxy will be: 127.0.0.1:1080 (SOCKS5)"
    Write-Host ""

    if (-not (Install-NpcapIfMissing)) {
        Write-Err "Cannot continue without Npcap"
        return $false
    }

    if (-not (Test-Path $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    }

    if (Test-Path $PaqetExe) {
        $installedVer = Get-InstalledPaqetVersion
        if ($installedVer -and $installedVer -ne $PaqetVersion) {
            Write-Info "Replacing paqet $installedVer with the tested version $PaqetVersion..."
            Write-Warn "The server must run paqet $PaqetVersion too."
            if (Get-Process -Name "paqet_windows_amd64" -ErrorAction SilentlyContinue) {
                Stop-Process -Name "paqet_windows_amd64" -Force
                Start-Sleep -Seconds 2
            }
        } else {
            Write-Info "paqet already installed ($(if ($installedVer) { $installedVer } else { 'unknown version' }))"
            return $true
        }
    }

    $zipUrl = "https://github.com/hanselime/paqet/releases/download/$PaqetVersion/paqet-windows-amd64-$PaqetVersion.zip"
    $zipFile = "$env:TEMP\paqet.zip"

    Write-Info "Downloading paqet $PaqetVersion..."
    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipFile -UseBasicParsing
    } catch {
        Write-Err "Download failed: $_"
        return $false
    }

    Write-Info "Extracting..."
    Expand-Archive -Path $zipFile -DestinationPath $InstallDir -Force
    Remove-Item $zipFile -Force

    Write-Success "paqet installed to $InstallDir"
    Save-Settings -Backend "paqet"
    Save-PaqetVersion -Version $PaqetVersion
    return $true
}

# Same values as paqctl.sh. Returns $null for an unknown profile.
function Get-KcpProfile {
    param([string]$Name)
    switch ($Name) {
        "standard"  { return @{ Conn = 2; Mtu = 1200; Wnd = 1024; Buf = 4194304; Mode = "fast" } }
        "highloss"  { return @{ Conn = 4; Mtu = 1200; Wnd = 1024; Buf = 4194304; Mode = "fast" } }
        "cdntunnel" { return @{ Conn = 8; Mtu = 1350; Wnd = 2048; Buf = 8388608; Mode = "fast" } }
        "gaming"    { return @{ Conn = 2; Mtu = 1200; Wnd = 512; Buf = 4194304; Mode = "fast3" } }
    }
    return $null
}

function New-PaqetConfig {
    param(
        [Parameter(Mandatory)][string]$Server,
        [Parameter(Mandatory)][string]$SecretKey,
        [string]$TcpLocalFlag = "PA",
        [string]$TcpRemoteFlag = "PA",
        [string]$RoutingMode = "socks5",
        [string]$SocksPort = "1080",
        [string]$ForwardPort = "14000",
        [string]$ForwardTarget = "127.0.0.1:80",
        [string]$KcpProfile = "standard",
        [int]$KcpMtu = 0   # 0 = MTU of the profile, or the saved MTU if that is lower
    )

    $Server = $Server.Trim(); $SecretKey = $SecretKey.Trim()
    if (-not (Test-ValidHostPort $Server)) { Write-Err "Invalid server address '$Server' (expected IP:PORT)"; return $false }
    if ($Server.StartsWith("[")) { Write-Err "IPv6 servers are not supported by this client"; return $false }
    if (-not (Test-ValidSecret $SecretKey)) { Write-Err "Invalid encryption key (letters, digits and . _ ~ + / = @ : , # % ^ * - only)"; return $false }
    if ($RoutingMode -ne "socks5" -and $RoutingMode -ne "forward") { Write-Err "Invalid routing mode '$RoutingMode'"; return $false }
    if (-not (Test-ValidPort $SocksPort)) { Write-Err "Invalid SOCKS5 port '$SocksPort'"; return $false }
    if (-not (Test-ValidPort $ForwardPort)) { Write-Err "Invalid forward port '$ForwardPort'"; return $false }
    if (-not (Test-ValidHostPort $ForwardTarget)) { Write-Err "Invalid forward target '$ForwardTarget' (expected IP:PORT)"; return $false }
    $kcp = Get-KcpProfile $KcpProfile
    if (-not $kcp) { Write-Err "Unknown performance profile '$KcpProfile'"; return $false }
    if ($KcpMtu -eq 0) {
        $KcpMtu = $kcp.Mtu
        $savedMtu = Get-Setting -Key "KCP_MTU"
        if ($savedMtu -match '^[0-9]{3,4}$' -and [int]$savedMtu -ge 500 -and [int]$savedMtu -lt $KcpMtu) { $KcpMtu = [int]$savedMtu }
    }
    if ($KcpMtu -lt 500 -or $KcpMtu -gt 1500) { Write-Err "Invalid MTU '$KcpMtu' (500-1500)"; return $false }

    # Validate TCP flags (uppercase letters F,S,R,P,A,U,E,C, optionally comma-separated)
    if ($TcpLocalFlag -cnotmatch '^[FSRPAUEC]+(,[FSRPAUEC]+)*$') {
        Write-Warn "Invalid TCP local flag. Using default: PA"
        $TcpLocalFlag = "PA"
    }
    if ($TcpRemoteFlag -cnotmatch '^[FSRPAUEC]+(,[FSRPAUEC]+)*$') {
        Write-Warn "Invalid TCP remote flag. Using default: PA"
        $TcpRemoteFlag = "PA"
    }

    Write-Info "Detecting network..."
    $net = Get-NetworkInfo
    if (-not $net) { return $false }

    Write-Info "  Adapter:     $($net.Name)"
    Write-Info "  Local IP:    $($net.IP)"
    Write-Info "  Gateway MAC: $($net.GatewayMAC)"

    if (-not $net.GatewayMAC) {
        $net.GatewayMAC = Read-Host "  Enter gateway MAC (aa:bb:cc:dd:ee:ff)"
    }
    $net.GatewayMAC = "$($net.GatewayMAC)".Trim() -replace '-', ':'
    if (-not (Test-ValidMAC $net.GatewayMAC)) { Write-Err "Invalid gateway MAC format"; return $false }

    # paqet refuses adapter names longer than 15 bytes
    if ([System.Text.Encoding]::UTF8.GetByteCount($net.Name) -gt 15) {
        Write-Err "Adapter name '$($net.Name)' is too long for paqet (max 15 characters)."
        Write-Info "Rename it, then configure again: Rename-NetAdapter -Name '$($net.Name)' -NewName 'Net0'"
        return $false
    }

    # Convert comma-separated flags to YAML array format: PA,A -> ["PA", "A"]
    $localFlagArray = ($TcpLocalFlag -split ',') | ForEach-Object { "`"$_`"" }
    $remoteFlagArray = ($TcpRemoteFlag -split ',') | ForEach-Object { "`"$_`"" }
    $localFlagYaml = "[" + ($localFlagArray -join ", ") + "]"
    $remoteFlagYaml = "[" + ($remoteFlagArray -join ", ") + "]"

    $guidEscaped = "\\Device\\NPF_$($net.Guid)"

    $routingSection = ""
    if ($RoutingMode -eq "forward") {
        $routingSection = @"
forward:
  - listen: "0.0.0.0:$ForwardPort"
    target: "$ForwardTarget"
    protocol: "tcp"
  - listen: "0.0.0.0:$ForwardPort"
    target: "$ForwardTarget"
    protocol: "udp"
"@
    } else {
        $routingSection = @"
socks5:
  - listen: "127.0.0.1:$SocksPort"
"@
    }

    $config = @"
role: "client"

log:
  level: "info"

$routingSection

network:
  interface: "$($net.Name)"
  guid: "$guidEscaped"
  ipv4:
    addr: "$($net.IP):0"
    router_mac: "$($net.GatewayMAC)"
  tcp:
    local_flag: $localFlagYaml
    remote_flag: $remoteFlagYaml
  pcap:
    sockbuf: $($kcp.Buf)

server:
  addr: "$Server"

transport:
  protocol: "kcp"
  conn: $($kcp.Conn)
  kcp:
    mode: "$($kcp.Mode)"
    key: "$SecretKey"
    mtu: $KcpMtu
    sndwnd: $($kcp.Wnd)
    rcvwnd: $($kcp.Wnd)
    smuxbuf: $($kcp.Buf)
"@

    # Ensure install directory exists
    if (-not (Test-Path $InstallDir)) {
        Write-Err "Paqet is not installed. Please install paqet first (option 1)."
        return $false
    }

    [System.IO.File]::WriteAllText($ConfigFile, $config)
    Save-Settings -Backend "paqet" -ServerAddr $Server -SocksPort $SocksPort -RoutingMode $RoutingMode -ForwardPort $ForwardPort -ForwardTarget $ForwardTarget -KcpProfile $KcpProfile -KcpMtu "$KcpMtu"
    Write-Success "Configuration saved"
    return $true
}

function Start-Paqet {
    Remove-Item -Path "$InstallDir\.stopped" -Force -ErrorAction SilentlyContinue 2>$null
    if (-not (Test-Npcap)) {
        if (-not (Install-NpcapIfMissing)) { return }
    }

    if (-not (Test-Path $PaqetExe)) {
        Write-Err "paqet not installed"
        return
    }

    if (-not (Test-Path $ConfigFile)) {
        Write-Err "Config not found. Configure first."
        return
    }

    $installedVer = Get-InstalledPaqetVersion
    if ($installedVer -and $installedVer -ne $PaqetVersion) {
        Write-Warn "Installed paqet ($installedVer) differs from the tested version ($PaqetVersion)."
        Write-Info "Server and all clients must run the same version. Use option 8 (Update paqet) and update the server too."
        Write-Host ""
    }

    Write-Host ""
    Write-Host "  Starting PAQET" -ForegroundColor Green
    Write-Host "  --------------"
    Write-Host "  Paqet will connect to your server using KCP over raw sockets."
    Write-Host ""
    if ((Get-Setting -Key "ROUTING_MODE") -eq "forward") {
        Write-Host "  Forwarding port $(Get-Setting -Key "FORWARD_PORT") to $(Get-Setting -Key "FORWARD_TARGET")"
    } else {
        Write-Host "  Your SOCKS5 proxy will be: 127.0.0.1:$(Get-ProxyPort 'paqet')"
        Write-Host "  Configure your browser to use this proxy."
    }
    Write-Host ""
    Write-Info "Starting paqet..."
    Write-Info "Press Ctrl+C to stop"
    Write-Host ""

    & $PaqetExe run -c $ConfigFile
}

#=======================================================================
# GFW-knocker Functions
#=======================================================================

function Install-Gfk {
    Write-Host ""
    Write-Host "  Installing GFW-KNOCKER" -ForegroundColor Yellow
    Write-Host "  ----------------------" -ForegroundColor Yellow
    Write-Host "  GFK is an advanced anti-censorship tool designed for heavy DPI."
    Write-Host "  It uses 'violated TCP' packets + QUIC tunneling to evade detection."
    Write-Host ""
    Write-Host "  What will be installed:" -ForegroundColor Yellow
    Write-Host "    1. Npcap (for raw socket access)"
    Write-Host "    2. Python 3.10+ (for QUIC protocol)"
    Write-Host "    3. Python packages: scapy, aioquic"
    Write-Host "    4. GFK client scripts"
    Write-Host ""
    Write-Host "  IMPORTANT: Your server must have Xray running on port 443." -ForegroundColor Cyan
    Write-Host "  GFK is just a tunnel - Xray provides the actual SOCKS5 proxy."
    Write-Host ""
    Write-Host "  After setup, your proxy will be: 127.0.0.1:14000 (SOCKS5)"
    Write-Host ""

    # Check prerequisites
    if (-not (Install-NpcapIfMissing)) { return $false }
    if (-not (Install-PythonIfMissing)) { return $false }
    if (-not (Install-PythonPackages)) { return $false }

    # Create directories
    if (-not (Test-Path $GfkDir)) {
        New-Item -ItemType Directory -Path $GfkDir -Force | Out-Null
    }

    # Copy bundled GFK scripts or download from GitHub
    Write-Info "Setting up GFW-knocker scripts..."
    $GfkGitHubBase = "https://raw.githubusercontent.com/SamNet-dev/paqctl/main/gfk/client"
    foreach ($file in $GfkFiles) {
        $dest = "$GfkDir\$file"
        $src = if ($GfkLocalDir) { "$GfkLocalDir\$file" } else { $null }

        if ($src -and (Test-Path $src)) {
            # Copy from local bundled files (faster)
            Copy-Item -Path $src -Destination $dest -Force
            Write-Info "  Copied $file"
        } else {
            # Download from GitHub (for one-liner installation)
            Write-Info "  Downloading $file..."
            try {
                Invoke-WebRequest -Uri "$GfkGitHubBase/$file" -OutFile $dest -UseBasicParsing
                Write-Info "  Downloaded $file"
            } catch {
                Write-Err "Failed to download $file from GitHub"
                return $false
            }
        }
    }

    Write-Success "GFW-knocker installed to $GfkDir"
    Save-Settings -Backend "gfk"
    return $true
}

function New-GfkConfig {
    param(
        [Parameter(Mandatory)][string]$ServerIP,
        [Parameter(Mandatory)][string]$AuthCode,
        [string]$SocksPort = "",
        [string]$TcpFlags = "AP",
        [string]$PortMappings = "14000:443",
        [string]$VioPort = "45000",
        [string]$QuicPort = "25000",
        [int]$Mtu = 1200
    )

    # Validate inputs (security: prevent config injection)
    $ServerIP = $ServerIP.Trim(); $AuthCode = $AuthCode.Trim(); $PortMappings = $PortMappings -replace '\s', ''
    if (-not (Test-ValidIP $ServerIP)) {
        Write-Err "Invalid server IP format"
        return $false
    }
    if (-not (Test-ValidSecret $AuthCode)) {
        Write-Err "Invalid auth code format"
        return $false
    }
    # Validate TCP flags (uppercase letters only: F,S,R,P,A,U,E,C)
    # The server ignores packets without A and P
    if ($TcpFlags -cnotmatch '^(?=.*A)(?=.*P)[FSRPAUEC]+$') {
        Write-Err "Invalid TCP flags '$TcpFlags' (A and P are required)"
        return $false
    }
    if (-not (Test-ValidMappings $PortMappings)) {
        Write-Err "Invalid port mappings '$PortMappings' (expected local:remote,local:remote)"
        return $false
    }
    if (-not (Test-ValidPort $VioPort) -or -not (Test-ValidPort $QuicPort)) {
        Write-Err "Invalid VIO or QUIC port"
        return $false
    }
    # Python does not accept numbers with a leading zero
    $PortMappings = $PortMappings -replace '(^|[:,])0+(?=[0-9])', '$1'
    $VioPort = [int]$VioPort
    $QuicPort = [int]$QuicPort
    $SocksPort = Get-GfkSocksPort -Mappings $PortMappings -Wanted $SocksPort
    $Mtu = [Math]::Min(1500, [Math]::Max(1200, $Mtu))  # QUIC does not work below 1200

    Write-Info "Detecting network..."
    $net = Get-NetworkInfo
    if (-not $net) { return $false }

    Write-Info "  Adapter:  $($net.Name)"
    Write-Info "  Local IP: $($net.IP)"
    Write-Info "  Gateway:  $($net.GatewayMAC)"

    if (-not $net.GatewayMAC) {
        $net.GatewayMAC = Read-Host "  Enter gateway MAC (aa:bb:cc:dd:ee:ff)"
    }

    # Validate detected network values
    if (-not (Test-ValidIP $net.IP)) {
        Write-Err "Invalid local IP detected"
        return $false
    }
    $net.GatewayMAC = "$($net.GatewayMAC)".Trim() -replace '-', ':'  # scapy needs colons
    if (-not (Test-ValidMAC $net.GatewayMAC)) {
        Write-Err "Invalid gateway MAC format"
        return $false
    }

    # Create parameters.py for GFK (matching expected variable names)
    $params = @"
# GFW-knocker client configuration (auto-generated)
from scapy.all import conf

# Network interface for scapy (Windows Npcap)
conf.iface = r"\Device\NPF_$($net.Guid)"
my_ip = "$($net.IP)"
gateway_mac = "$($net.GatewayMAC)"

# Server settings
vps_ip = "$ServerIP"
xray_server_ip = "127.0.0.1"

# Port mappings (local_port: remote_port)
tcp_port_mapping = {$($PortMappings -replace ':', ': ' -replace ',', ', ')}
udp_port_mapping = {}

# VIO (raw socket) ports
vio_tcp_server_port = $VioPort
vio_tcp_client_port = 40000
vio_udp_server_port = 35000
vio_udp_client_port = 30000

# QUIC tunnel ports
quic_server_port = $QuicPort
quic_client_port = 20000
quic_local_ip = "127.0.0.1"

# QUIC settings
quic_verify_cert = False
quic_idle_timeout = 86400
udp_timeout = 300
quic_mtu = $Mtu
quic_max_data = 1073741824
quic_max_stream_data = 1073741824
quic_auth_code = "$AuthCode"
quic_certificate = "cert.pem"
quic_private_key = "key.pem"

# TCP flags for violated packets (default: AP = ACK+PSH)
tcp_flags = "$TcpFlags"

# SOCKS proxy
socks_port = $SocksPort
"@

    # Ensure GFK directory exists
    if (-not (Test-Path $GfkDir)) {
        Write-Err "GFK is not installed. Please install GFK first (option 2)."
        return $false
    }

    [System.IO.File]::WriteAllText("$GfkDir\parameters.py", $params)
    Save-Settings -Backend "gfk"  # SERVER_ADDR and SOCKS_PORT belong to paqet
    Write-Success "GFK configuration saved"
    return $true
}

function Start-Gfk {
    Remove-Item -Path "$InstallDir\.stopped" -Force -ErrorAction SilentlyContinue 2>$null
    if (-not (Test-Npcap)) {
        if (-not (Install-NpcapIfMissing)) { return }
    }

    $python = Get-PythonCmd
    if (-not $python) {
        Write-Err "Python 3.10+ not found"
        return
    }

    if (-not (Test-Path "$GfkDir\mainclient.py")) {
        Write-Err "GFK not installed"
        return
    }

    if (-not (Test-Path "$GfkDir\parameters.py")) {
        Write-Err "GFK not configured"
        return
    }

    Write-Host ""
    Write-Host "  Starting GFW-KNOCKER" -ForegroundColor Yellow
    Write-Host "  --------------------"
    Write-Host "  This will start:"
    Write-Host "    1. VIO client (raw socket handler)"
    Write-Host "    2. QUIC client (tunnel to server)"
    Write-Host ""
    Write-Host "  Your SOCKS5 proxy will be: 127.0.0.1:$(Get-ProxyPort 'gfk')"
    Write-Host "  Configure your browser to use this proxy."
    Write-Host ""
    Write-Info "Starting GFW-knocker client..."
    Write-Info "This will start the raw socket client + Python SOCKS5 proxy"
    Write-Info "Press Ctrl+C to stop"
    Write-Host ""

    # Two running clients would fight over the same ports
    Get-GfkProcess | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

    # Start GFK client
    Push-Location $GfkDir
    try {
        & $python mainclient.py
    } finally {
        Pop-Location
    }
}

# GFK processes, including the QUIC worker: its command line does not name the script,
# so find it by its parent or by its UDP port (quic_client_port), also after its parent died.
function Get-GfkProcess {
    $all = @(Get-CimInstance Win32_Process -Filter "Name LIKE 'python%'" -ErrorAction SilentlyContinue)
    $ids = @($all | Where-Object { $_.CommandLine -match "mainclient|quic_client|vio_client" } | ForEach-Object { $_.ProcessId })
    $ids += @(Get-NetUDPEndpoint -LocalPort 20000 -ErrorAction SilentlyContinue | ForEach-Object { $_.OwningProcess })
    $all | Where-Object { $ids -contains $_.ProcessId -or $ids -contains $_.ParentProcessId }
}

function Stop-GfkClient {
    New-Item -Path "$InstallDir\.stopped" -ItemType File -Force 2>$null | Out-Null
    $procs = @(Get-GfkProcess)
    if ($procs) {
        $procs | ForEach-Object {
            Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
        }
        Write-Success "GFK client stopped"
    } else {
        Write-Info "GFK client not running"
    }
}

#=======================================================================
# Common Functions
#=======================================================================

function Stop-Client {
    New-Item -Path "$InstallDir\.stopped" -ItemType File -Force 2>$null | Out-Null
    # Stop paqet
    $paqetProc = Get-Process -Name "paqet_windows_amd64" -ErrorAction SilentlyContinue
    if ($paqetProc) {
        Stop-Process -Name "paqet_windows_amd64" -Force
        Write-Success "paqet stopped"
    }

    # Stop GFK
    Stop-GfkClient
}

function Get-ClientStatus {
    Write-Host "`n=== Client Status ===" -ForegroundColor Cyan

    $backend = Get-InstalledBackend
    Write-Host "Backend: $(if ($backend) { $backend } else { 'Not installed' })"

    # Npcap
    if (Test-Npcap) {
        Write-Success "Npcap: Installed"
    } else {
        Write-Err "Npcap: NOT installed"
    }

    # Python (for GFK)
    if ($backend -eq "gfk" -or -not $backend) {
        if (Test-Python) {
            Write-Success "Python: Installed"
        } else {
            Write-Warn "Python: Not found (needed for GFK)"
        }
    }

    # Paqet
    if (Test-Path $PaqetExe) {
        Write-Success "Paqet binary: Found ($(Get-InstalledPaqetVersion))"
    }

    # GFK
    if (Test-Path "$GfkDir\mainclient.py") {
        Write-Success "GFK scripts: Found"
    }

    # Config
    if (Test-Path $ConfigFile) {
        Write-Success "Paqet config: Found"
    }
    if (Test-Path "$GfkDir\parameters.py") {
        Write-Success "GFK config: Found"
    }

    # Running processes
    $paqetRunning = Get-Process -Name "paqet_windows_amd64" -ErrorAction SilentlyContinue
    if ($paqetRunning) {
        Write-Success "Paqet: RUNNING (PID: $($paqetRunning.Id))"
        if ((Get-Setting -Key "ROUTING_MODE") -eq "forward") {
            Write-Info "  Forwarding port $(Get-Setting -Key "FORWARD_PORT") to $(Get-Setting -Key "FORWARD_TARGET")"
        } else {
            Write-Info "  SOCKS5 proxy: 127.0.0.1:$(Get-ProxyPort 'paqet')"
        }
    }
    $gfkRunning = @(Get-GfkProcess)
    if ($gfkRunning) {
        $pids = ($gfkRunning | Select-Object -ExpandProperty ProcessId) -join ", "
        Write-Success "GFK: RUNNING (PIDs: $pids)"
        Write-Info "  SOCKS5 proxy: 127.0.0.1:$(Get-ProxyPort 'gfk')"
    }
    if (-not $paqetRunning -and -not $gfkRunning) {
        Write-Warn "Status: STOPPED (neither Paqet nor GFK is running)"
    }

    Write-Host ""
}

#=======================================================================
# Update Function
#=======================================================================

function Get-InstalledPaqetVersion {
    if (Test-Path $PaqetExe) {
        try {
            $output = & $PaqetExe version 2>&1 | Out-String
            if ($output -match 'Version:\s+([^\r\n]+)') {
                return $Matches[1].Trim()
            }
        } catch {}
    }
    # Check settings file as backup
    if (Test-Path $SettingsFile) {
        $content = Get-Content $SettingsFile -ErrorAction SilentlyContinue
        foreach ($line in $content) {
            if ($line -match '^PAQET_VERSION="?([^"]+)"?') {
                return $Matches[1]
            }
        }
    }
    return $null
}

function Save-PaqetVersion {
    param([string]$Version)

    if (-not (Test-Path $SettingsFile)) {
        return
    }

    $content = Get-Content $SettingsFile -Raw -ErrorAction SilentlyContinue
    if ($content -match 'PAQET_VERSION=') {
        # Update existing
        $content = $content -replace 'PAQET_VERSION="[^"]*"', "PAQET_VERSION=`"$Version`""
    } else {
        # Add new line
        $content = $content.TrimEnd() + "`nPAQET_VERSION=`"$Version`""
    }
    [System.IO.File]::WriteAllText($SettingsFile, $content)
}

function Update-Paqet {
    Write-Host ""
    Write-Host "  CHECKING FOR UPDATES" -ForegroundColor Cyan
    Write-Host "  --------------------" -ForegroundColor Cyan
    Write-Host ""

    # Check if paqet is installed
    if (-not (Test-Path $PaqetExe)) {
        Write-Warn "Paqet is not installed. Use option 1 to install first."
        return $false
    }

    # Get installed version
    $installedVersion = Get-InstalledPaqetVersion
    if (-not $installedVersion) {
        $installedVersion = "unknown"
    }
    $latestVersion = $PaqetVersion

    # Show version info
    Write-Host ""
    Write-Host "  Installed version:  $installedVersion" -ForegroundColor White
    Write-Host "  Tested version:     $latestVersion" -ForegroundColor White
    Write-Host ""

    # Compare versions
    if ($installedVersion -eq $latestVersion) {
        Write-Success "You already have the tested version. Newer paqet versions come with script updates."
        return $true
    }

    # Confirm update
    Write-Host "  The server and all clients must run the same paqet version. Update them together." -ForegroundColor Yellow
    $confirm = Read-Host "  Update to ${latestVersion}? [y/N]"
    if ($confirm -notmatch "^[Yy]") {
        Write-Info "Update cancelled"
        return $false
    }

    # Stop running paqet first
    $paqetProc = Get-Process -Name "paqet_windows_amd64" -ErrorAction SilentlyContinue
    if ($paqetProc) {
        Write-Info "Stopping paqet..."
        Stop-Process -Name "paqet_windows_amd64" -Force
        Start-Sleep -Seconds 2
    }

    # Download new version
    $zipUrl = "https://github.com/hanselime/paqet/releases/download/$latestVersion/paqet-windows-amd64-$latestVersion.zip"
    $zipFile = "$env:TEMP\paqet-update.zip"
    $extractDir = "$env:TEMP\paqet-update"

    Write-Info "Downloading paqet $latestVersion..."
    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipFile -TimeoutSec 120 -UseBasicParsing
    } catch {
        Write-Err "Download failed: $_"
        return $false
    }

    # Validate download
    if (-not (Test-Path $zipFile) -or (Get-Item $zipFile).Length -lt 1000) {
        Write-Err "Downloaded file is invalid or too small"
        return $false
    }

    # Extract
    Write-Info "Extracting..."
    try {
        if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force }
        Expand-Archive -Path $zipFile -DestinationPath $extractDir -Force
    } catch {
        Write-Err "Extraction failed: $_"
        Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
        return $false
    }

    # Find the binary
    $newBinary = Get-ChildItem -Path $extractDir -Filter "paqet_windows_amd64.exe" -Recurse | Select-Object -First 1
    if (-not $newBinary) {
        Write-Err "Could not find paqet binary in archive"
        Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
        Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        return $false
    }

    # Backup old binary
    $backupPath = "$InstallDir\paqet_windows_amd64.exe.bak"
    try {
        Copy-Item $PaqetExe $backupPath -Force
        Write-Info "Backed up old binary"
    } catch {
        Write-Warn "Could not backup old binary: $_"
    }

    # Install new binary
    try {
        Copy-Item $newBinary.FullName $PaqetExe -Force
    } catch {
        Write-Err "Failed to install new binary: $_"
        # Try to restore backup
        if (Test-Path $backupPath) {
            Copy-Item $backupPath $PaqetExe -Force -ErrorAction SilentlyContinue
        }
        return $false
    }

    # Save version to settings
    Save-PaqetVersion -Version $latestVersion

    # Cleanup
    Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
    Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host ""
    Write-Success "Updated to $latestVersion!"
    Write-Host ""
    Write-Info "Restart the client to use the new version"
    Write-Host ""

    return $true
}

function Test-ServerConnection {
    $backend = Get-InstalledBackend
    if (-not $backend) {
        Write-Warn "Install a backend first (option 1 or 2)"
        return
    }

    Write-Host ""
    Write-Host "  TESTING SERVER CONNECTION" -ForegroundColor Cyan
    Write-Host "  -------------------------" -ForegroundColor Cyan
    Write-Host ""

    if ($backend -eq "paqet") {
        if (-not (Test-Path $PaqetExe)) {
            Write-Err "paqet not installed"
            return
        }
        if (-not (Test-Path $ConfigFile)) {
            Write-Err "Config not found. Configure first (option 3)."
            return
        }
        Write-Info "Sending test ping via paqet..."
        try {
            & $PaqetExe ping -c $ConfigFile
        } catch {
            Write-Err "Ping failed: $_"
        }
    } else {
        if (-not (Test-Path "$GfkDir\parameters.py")) {
            Write-Err "GFK config not found. Configure first (option 3)."
            return
        }
        $serverIP = (Get-GfkParams).Server
        if (-not $serverIP) {
            Write-Err "Could not read server IP from parameters.py"
            return
        }
        Write-Info "Testing basic TCP reachability to GFK server (${serverIP}:443)..."
        try {
            $tcp = Test-NetConnection -ComputerName $serverIP -Port 443 -WarningAction SilentlyContinue
            if ($tcp.TcpTestSucceeded) {
                Write-Success "TCP connection to ${serverIP}:443 succeeded!"
            } else {
                Write-Err "TCP connection to ${serverIP}:443 failed. Server or port may be blocked/offline."
            }
        } catch {
            Write-Err "Connection test failed: $_"
        }
    }
    Write-Host ""
}

function Test-ProxyRouting {
    Write-Host ""
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host "  DNS LEAK & PROXY ROUTING VERIFICATION" -ForegroundColor Cyan
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host ""
    $backend = Get-InstalledBackend
    $socksPort = Get-ProxyPort $backend
    if ($backend -eq "paqet" -and (Get-Setting -Key "ROUTING_MODE") -eq "forward") {
        Write-Warn "Port forwarding mode has no SOCKS5 proxy to test."
        return
    }

    Write-Info "1. Checking Direct Public IP (ISP)..."
    try {
        $directIP = (Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 5 -ErrorAction Stop)
        Write-Host "   Direct IP: " -NoNewline; Write-Host "$directIP" -ForegroundColor Yellow
    } catch {
        Write-Err "Could not fetch direct IP: $_"
        $directIP = "failed"
    }
    Write-Host ""
    
    Write-Info "2. Checking Proxy Tunnel IP (via SOCKS5 127.0.0.1:$socksPort)..."
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        try {
            $proxyIP = (& curl.exe -s --max-time 8 --socks5-hostname "127.0.0.1:$socksPort" "https://api.ipify.org")
            if (-not $proxyIP) {
                Write-Err "Proxy tunnel did not respond on port $socksPort. Is the client running?"
            } elseif ($proxyIP -eq $directIP -and $directIP -ne "failed") {
                Write-Host "   Proxy IP: " -NoNewline; Write-Host "$proxyIP" -ForegroundColor Yellow
                Write-Warn "Proxy IP matches direct IP! Check if proxy is connected."
            } else {
                Write-Host "   Proxy IP: " -NoNewline; Write-Host "$proxyIP" -ForegroundColor Green
                Write-Success "Proxy routing verified! Traffic is tunneling properly."
            }
        } catch {
            Write-Err "Proxy test failed: $_"
        }
        Write-Host ""
        Write-Info "3. Checking DNS Resolution via Proxy Tunnel..."
        try {
            $dnsJson = (& curl.exe -s -L --max-time 8 --socks5-hostname "127.0.0.1:$socksPort" "https://edns.ip-api.com/json") | ConvertFrom-Json
            if ($dnsJson.dns.ip) {
                Write-Host "   DNS Resolver IP: " -NoNewline; Write-Host "$($dnsJson.dns.ip)" -ForegroundColor Green
                Write-Success "No DNS leaks detected via socks5-hostname resolution!"
            }
        } catch {
            Write-Warn "Could not reach DNS leak test endpoint."
        }
    } else {
        Write-Warn "curl.exe not found on Windows. Cannot test SOCKS5 proxy routing."
    }
    Write-Host ""
}

function Test-ServerSpeed {
    Write-Host ""
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host "  SERVER SPEED & BANDWIDTH TEST" -ForegroundColor Cyan
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host ""
    $backend = Get-InstalledBackend
    $socksPort = Get-ProxyPort $backend
    if ($backend -eq "paqet" -and (Get-Setting -Key "ROUTING_MODE") -eq "forward") {
        Write-Warn "Port forwarding mode has no SOCKS5 proxy to test."
        return
    }

    Write-Info "Testing download speed over proxy tunnel (127.0.0.1:$socksPort)..."
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        try {
            & curl.exe -o NUL --progress-bar --socks5-hostname "127.0.0.1:$socksPort" -w "  Download Speed: %{speed_download} bytes/sec (Time: %{time_total}s)\n" "https://speed.cloudflare.com/__down?bytes=25000000"
        } catch {
            Write-Err "Speed test failed. Ensure your proxy client is running and connected."
        }
    } else {
        Write-Warn "curl.exe not found. Cannot perform speed test."
    }
    Write-Host ""
}

function Show-MtuNote {
    Write-Info "The MTU limits only what this PC sends. If you need a lower MTU, set it on the server too."
}

function Manage-ConfigString {
    Write-Host ""
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host "  CONFIG IMPORT / EXPORT STRING" -ForegroundColor Cyan
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  1. Export current config to string"
    Write-Host "  2. Import config from string"
    Write-Host "  b. Back"
    Write-Host ""
    $opt = Read-Host "  Select option"
    if ($opt -eq "1") {
        $backend = Get-InstalledBackend
        if ($backend -eq "paqet") {
            if (-not (Test-Path $ConfigFile)) { Write-Err "Config file not found."; return }
            $content = Get-Content $ConfigFile -Raw
            $server = ""; $key = ""
            if ($content -match 'server:\s*addr:\s*["'']?([^"''\s]+)["'']?') { $server = $Matches[1] }
            if ($content -match 'key:\s*["'']?([^"''\s]+)["'']?') { $key = $Matches[1] }
            if (-not $server -or -not $key) { Write-Err "Could not parse server/key from config."; return }
            $rmode = Get-Setting -Key "ROUTING_MODE" -DefaultValue "socks5"
            $fport = Get-Setting -Key "FORWARD_PORT" -DefaultValue "14000"
            $ftgt = Get-Setting -Key "FORWARD_TARGET" -DefaultValue "127.0.0.1:80"
            $prof = Get-Setting -Key "KCP_PROFILE" -DefaultValue "standard"
            $mtu = Get-Setting -Key "KCP_MTU" -DefaultValue ""
            if (-not $mtu -and $content -match 'mtu:\s*(\d+)') { $mtu = $Matches[1] }
            if (-not $mtu) { $mtu = "1200" }
            $ip = $server; $port = "8443"
            if ($server -match '^([0-9a-zA-Z\.\-_]+|\[[0-9a-fA-F:]+\]):([0-9]+)$') {
                $ip = $Matches[1]; $port = $Matches[2]
            }
            $socksPort = Get-Setting -Key "SOCKS_PORT" -DefaultValue "1080"
            $raw = "paqet|$ip|$port|$key|$socksPort|$rmode|$fport|$ftgt|$prof|$mtu"
            $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($raw))
            Write-Host "  Shareable Paqet String (v2 format):" -ForegroundColor White
            Write-Host "  paqet://$b64" -ForegroundColor Green
            Write-Host "  paqet version: $(Get-InstalledPaqetVersion) (server and all clients must run the same version)"
        } elseif ($backend -eq "gfk") {
            if (-not (Test-Path "$GfkDir\parameters.py")) { Write-Err "GFK config not found."; return }
            $p = Get-GfkParams
            if (-not $p.Server -or -not $p.Auth) { Write-Err "Could not parse server/auth from GFK config."; return }
            $raw = "gfk|$($p.Server)|$($p.Auth)|$($p.Mappings)|$($p.Socks)"
            $extra = "$($p.VioPort)|$($p.QuicPort)|$($p.TcpFlags)|$($p.Mtu)"
            if ($extra -cne "45000|25000|AP|1200") { $raw += "|$extra" }
            $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($raw))
            Write-Host "  Shareable GFK String:" -ForegroundColor White
            Write-Host "  gfk://$b64" -ForegroundColor Green
        } else {
            Write-Warn "No active backend installed."
        }
    } elseif ($opt -eq "2") {
        $str = Read-Host "  Paste config string (paqet://... or gfk://...)"
        if (-not $str) { return }
        $str = $str.Trim()
        if ($str -match '^paqet://(.+)$') {
            $b64 = $Matches[1] -replace '\s', '' -replace '-', '+' -replace '_', '/'
            switch ($b64.Length % 4) { 2 { $b64 += "==" } 3 { $b64 += "=" } }
            try {
                $decoded = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
            } catch { Write-Err "Invalid or corrupted base64 string."; return }
            $parts = $decoded -split '\|'
            if ($parts.Length -lt 3 -or $parts[0] -ne "paqet") { Write-Err "Invalid paqet string."; return }
            if ($parts[1] -match '^([0-9a-zA-Z\.\-_]+|\[[0-9a-fA-F:]+\]):([0-9]+)$') {
                # 8-part or 9-part combined format: paqet|IP:PORT|KEY|SOCKS|RMODE|FPORT|FTGT|PROF|MTU
                $server = $parts[1]; $key = $parts[2]
                $socks = if ($parts.Length -gt 3 -and $parts[3]) { $parts[3] } else { "1080" }
                $rmode = if ($parts.Length -gt 4 -and $parts[4]) { $parts[4] } else { "socks5" }
                $fport = if ($parts.Length -gt 5 -and $parts[5]) { $parts[5] } else { "14000" }
                $ftgt = if ($parts.Length -gt 6 -and $parts[6]) { $parts[6] } else { "127.0.0.1:80" }
                $prof = if ($parts.Length -gt 7 -and $parts[7]) { $parts[7] } else { "standard" }
                $mtu = if ($parts.Length -gt 8 -and $parts[8]) { $parts[8] } else { "0" }
            } else {
                # 9-part or 10-part separate format: paqet|IP|PORT|KEY|SOCKS|RMODE|FPORT|FTGT|PROF|MTU
                $server = "$($parts[1]):$($parts[2])"; $key = $parts[3]
                $socks = if ($parts.Length -gt 4 -and $parts[4]) { $parts[4] } else { "1080" }
                $rmode = if ($parts.Length -gt 5 -and $parts[5]) { $parts[5] } else { "socks5" }
                $fport = if ($parts.Length -gt 6 -and $parts[6]) { $parts[6] } else { "14000" }
                $ftgt = if ($parts.Length -gt 7 -and $parts[7]) { $parts[7] } else { "127.0.0.1:80" }
                $prof = if ($parts.Length -gt 8 -and $parts[8]) { $parts[8] } else { "standard" }
                $mtu = if ($parts.Length -gt 9 -and $parts[9]) { $parts[9] } else { "0" }
            }

            Write-Info "Importing Paqet config ($server)..."
            if (-not $key) { Write-Err "The string has no key."; return }
            if ($mtu -ne "0" -and ($mtu -notmatch '^[0-9]{3,4}$' -or [int]$mtu -lt 500 -or [int]$mtu -gt 1500)) { Write-Err "Invalid MTU '$mtu' in the string."; return }
            $savedMtu = Get-Setting -Key "KCP_MTU"
            if ($savedMtu -match '^[0-9]{3,4}$' -and [int]$savedMtu -ge 500 -and [int]$savedMtu -lt [int]$mtu) {
                Write-Info "Keeping the lower local MTU ($savedMtu) instead of the imported one ($mtu)."
                $mtu = $savedMtu
            }
            if (-not (Test-Path $InstallDir)) { New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null }
            if (New-PaqetConfig -Server $server -SecretKey $key -RoutingMode $rmode -SocksPort $socks -ForwardPort $fport -ForwardTarget $ftgt -KcpProfile $prof -KcpMtu $mtu) {
                Write-Success "Paqet config imported (MTU $(Get-Setting -Key 'KCP_MTU')). Starting..."
                Write-Info "The server must run paqet $PaqetVersion too."
                Show-MtuNote
                Start-Paqet
            }
        } elseif ($str -match '^gfk://(.+)$') {
            $b64 = $Matches[1] -replace '\s', '' -replace '-', '+' -replace '_', '/'
            switch ($b64.Length % 4) { 2 { $b64 += "==" } 3 { $b64 += "=" } }
            try {
                $decoded = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
            } catch { Write-Err "Invalid or corrupted base64 string."; return }
            $parts = $decoded -split '\|'
            if ($parts.Length -lt 3 -or $parts[0] -ne "gfk") { Write-Err "Invalid gfk string."; return }
            $server = $parts[1]; $auth = $parts[2]
            if (-not $server -or -not $auth) { Write-Err "Invalid gfk string."; return }
            # gfk|IP|AUTH|MAPPINGS|SOCKSPORT[|VIOPORT|QUICPORT|TCPFLAGS|MTU]
            $map = if ($parts.Length -gt 3 -and $parts[3]) { $parts[3] } else { "14000:443" }
            $socks = if ($parts.Length -gt 4) { $parts[4] } else { "" }
            $vio = if ($parts.Length -gt 5 -and $parts[5]) { $parts[5] } else { "45000" }
            $quic = if ($parts.Length -gt 6 -and $parts[6]) { $parts[6] } else { "25000" }
            $flags = if ($parts.Length -gt 7 -and $parts[7]) { $parts[7] } else { "AP" }
            $mtu = if ($parts.Length -gt 8 -and $parts[8]) { $parts[8] } else { "1200" }
            if ($socks -and -not (Test-ValidPort $socks)) { Write-Err "Invalid SOCKS port '$socks' in the string."; return }
            # The first mapping is SOCKS5 when an old string names a port without a mapping
            if ($socks -and (",$map," -notlike "*,${socks}:*")) { $socks = $map.Split(':')[0] }
            # A value below 1200 is raised to 1200 in New-GfkConfig
            if ($mtu -notmatch '^[0-9]{3,4}$' -or [int]$mtu -gt 1500) { Write-Err "Invalid MTU '$mtu' in the string."; return }
            Write-Info "Importing GFK config ($server)..."
            if (New-GfkConfig -ServerIP $server -AuthCode $auth -PortMappings $map -SocksPort $socks -VioPort $vio -QuicPort $quic -TcpFlags $flags -Mtu $mtu) {
                Write-Success "GFK config imported! Starting service..."
                Show-MtuNote
                Start-Gfk
            }
        } else {
            Write-Err "Unknown protocol prefix."
        }
    }
    Write-Host ""
}

function Clear-SystemCache {
    Write-Host ""
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host "  SYSTEM CLEANUP & CACHE FLUSH" -ForegroundColor Cyan
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Info "Flushing Windows DNS Resolver Cache..."
    try {
        & ipconfig /flushdns | Out-Null
        Write-Success "DNS cache flushed successfully."
    } catch {
        Write-Err "Failed to flush DNS cache: $_"
    }
    Write-Info "Cleaning up temporary log files..."
    if (Test-Path "$InstallDir\*.log") {
        Remove-Item "$InstallDir\*.log" -Force -ErrorAction SilentlyContinue
        Write-Success "Old log files removed."
    }
    Write-Host ""
}

#=======================================================================
# Paqet v1.1.1 Performance Tuning, Watchdog & Shortcuts
#=======================================================================

# Write the saved settings to the config of the active backend. Returns $true if there was a config to update.
function Apply-ClientConfig {
    param([switch]$NewMtu)  # the saved MTU was just changed (GFK keeps its own MTU otherwise)
    $backend = Get-InstalledBackend
    $savedMtu = Get-Setting -Key "KCP_MTU"
    if ($savedMtu -notmatch '^[0-9]{3,4}$') { $savedMtu = "0" }
    if ($backend -eq "paqet") {
        $server = Get-Setting -Key "SERVER_ADDR"
        $key = ""; $localFlag = "PA"; $remoteFlag = "PA"
        if (Test-Path $ConfigFile) {
            $content = Get-Content $ConfigFile -Raw
            if ($content -match 'server:\s*addr:\s*["'']?([^"''\s]+)["'']?') { $server = $Matches[1] }
            if ($content -match 'key:\s*["'']?([^"''\s]+)["'']?') { $key = $Matches[1] }
            if ($content -match 'local_flag:\s*\[([^\]]+)\]') { $localFlag = $Matches[1] -replace '["\s]', '' }
            if ($content -match 'remote_flag:\s*\[([^\]]+)\]') { $remoteFlag = $Matches[1] -replace '["\s]', '' }
        }
        if ($server -and $key) {
            $rmode = Get-Setting -Key "ROUTING_MODE" -DefaultValue "socks5"
            $socks = Get-Setting -Key "SOCKS_PORT" -DefaultValue "1080"
            $fport = Get-Setting -Key "FORWARD_PORT" -DefaultValue "14000"
            $ftgt = Get-Setting -Key "FORWARD_TARGET" -DefaultValue "127.0.0.1:80"
            $prof = Get-Setting -Key "KCP_PROFILE" -DefaultValue "standard"
            return (New-PaqetConfig -Server $server -SecretKey $key -TcpLocalFlag $localFlag -TcpRemoteFlag $remoteFlag -RoutingMode $rmode -SocksPort $socks -ForwardPort $fport -ForwardTarget $ftgt -KcpProfile $prof -KcpMtu $savedMtu)
        }
    } elseif ($backend -eq "gfk") {
        $p = Get-GfkParams
        if ($p) {
            if (-not $NewMtu -or $savedMtu -eq "0") { $savedMtu = $p.Mtu }
            return (New-GfkConfig -ServerIP $p.Server -AuthCode $p.Auth -PortMappings $p.Mappings -SocksPort $p.Socks -VioPort $p.VioPort -QuicPort $p.QuicPort -TcpFlags $p.TcpFlags -Mtu $savedMtu)
        }
    }
    Write-Warn "The client is not configured yet. Your choice is saved."
    return $false
}

function Restart-ClientService {
    Write-Info "Restarting Client Service..."
    Stop-Client
    Start-Sleep -Seconds 1
    $backend = Get-InstalledBackend
    if ($backend -eq "paqet") { Start-Paqet } elseif ($backend -eq "gfk") { Start-Gfk }
}

function Select-PerformanceProfile {
    Write-Host ""
    Write-Host "====================================================================" -ForegroundColor Cyan
    Write-Host "  PERFORMANCE PROFILE SELECTION" -ForegroundColor Cyan
    Write-Host "====================================================================" -ForegroundColor Cyan
    Write-Host "  Note: Select a profile that matches your network link quality."
    Write-Host ""
    Write-Host "  1) Standard / Balanced [DEFAULT - conn: 2, mtu: 1200]"
    Write-Host "     * Smart default for general internet uplinks and everyday usage."
    Write-Host ""
    Write-Host "  2) High-Loss / Restricted Uplink [conn: 4, wnd: 1024, mtu: 1200]"
    Write-Host "     * Optimized for restricted networks, severe packet loss, or heavy DPI."
    Write-Host ""
    Write-Host "  3) High-Throughput / CDN Tunnel [conn: 8, wnd: 2048, mtu: 1350, sockbuf: 8MB]"
    Write-Host "     * Maximized concurrency for multi-layer CDN routing or Gigabit fiber."
    Write-Host ""
    Write-Host "  4) Low-Latency / Gaming & VOIP [conn: 2, wnd: 512, mtu: 1200, mode: fast3]"
    Write-Host "     * Ultra-fast response times for real-time applications."
    Write-Host "====================================================================" -ForegroundColor Cyan
    Write-Host ""
    $pChoice = Read-Host "  Select Profile [1-4, default: 1]"
    $profile = "standard"
    switch ($pChoice) {
        "2" { $profile = "highloss" }
        "3" { $profile = "cdntunnel" }
        "4" { $profile = "gaming" }
    }
    Save-Settings -Backend (Get-InstalledBackend) -KcpProfile $profile -KcpMtu (Get-KcpProfile $profile).Mtu
    Write-Info "Performance Profile set to: $profile"
}

function Find-OptimalMtu {
    Write-Info "Running Smart MTU Auto-Discovery..."
    $server = Get-Setting -Key "SERVER_ADDR"
    if ((Get-InstalledBackend) -eq "gfk") { $server = (Get-GfkParams).Server }
    $target = ($server -split ':')[0]
    if (-not $target -or $target -eq "0.0.0.0" -or $target -eq "127.0.0.1" -or $target -eq "localhost") { $target = "8.8.8.8" }
    Write-Info "  Testing path MTU to $target..."
    $mtu = 1500
    $found = 0
    while ($mtu -ge 1200) {
        $bufferSize = $mtu - 28
        $res = ping -n 1 -w 1000 -f -l $bufferSize $target 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0 -and ($res -match "TTL=|ttl=|time=|Reply from|bytes=$bufferSize")) {
            $found = $mtu
            break
        }
        $mtu -= 20
    }
    Write-Host ""
    if ($found -eq 0) {
        Write-Warn "ICMP ping blocked by network or firewall. Using the safe MTU: 1200"
        $found = 1200
    } else {
        Write-Host "  Physical path MTU detected: " -NoNewline; Write-Host "$found" -ForegroundColor Green
        $found = $found - 150
        Write-Host "  Applying Safe Tunnel MTU:   " -NoNewline; Write-Host "$found" -ForegroundColor Cyan
    }
    Write-Host "  (Reserved 150 bytes for KCP/AEAD encapsulation overhead to prevent 'Message too large' errors)" -ForegroundColor DarkGray
    if ((Get-InstalledBackend) -eq "gfk" -and $found -lt 1200) { Write-Warn "GFK cannot use an MTU below 1200. It will use 1200." }
    Save-Settings -Backend (Get-InstalledBackend) -KcpMtu "$found"
    Show-MtuNote
}

function Toggle-WindowsTurbo {
    $turbo = Get-Setting -Key "TURBO_ENABLED" -DefaultValue "false"
    if ($turbo -eq "true") {
        Write-Info "Disabling Windows Turbo Mode..."
        netsh int tcp set global autotuninglevel=normal 2>$null
        netsh int tcp set global ecncapability=disabled 2>$null
        netsh int tcp set global timestamps=disabled 2>$null
        Save-Settings -Backend (Get-InstalledBackend) -TurboEnabled "false"
        Write-Info "Windows Turbo Mode disabled."
    } else {
        Write-Info "Enabling Windows Turbo Mode (TCP Window Scaling & ECN)..."
        netsh int tcp set global autotuninglevel=experimental 2>$null
        if ($LASTEXITCODE -ne 0) { netsh int tcp set global autotuninglevel=restricted 2>$null }
        netsh int tcp set global ecncapability=enabled 2>$null
        netsh int tcp set global timestamps=enabled 2>$null
        netsh int tcp set global fastopen=enabled 2>$null
        Save-Settings -Backend (Get-InstalledBackend) -TurboEnabled "true"
        Write-Host "  Windows Turbo Mode enabled! TCP Auto-Tuning and ECN active." -ForegroundColor Green
    }
}

function Toggle-Watchdog {
    $watchdog = Get-Setting -Key "WATCHDOG_ENABLED" -DefaultValue "false"
    $taskName = "PaqetClientWatchdog"
    if ($watchdog -eq "true") {
        Write-Info "Disabling Auto-Reconnect Watchdog..."
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        Save-Settings -Backend (Get-InstalledBackend) -WatchdogEnabled "false"
        Write-Info "Watchdog disabled and scheduled task removed."
    } else {
        Write-Info "Enabling Auto-Reconnect Watchdog (Scheduled Task)..."
        $backend = Get-InstalledBackend
        if (-not $backend) {
            Write-Warn "No backend installed. Cannot enable watchdog."
            return
        }
        if (-not $PSScriptRoot) {
            Write-Err "The watchdog needs this script on disk. Download the ZIP from GitHub and run it from there."
            return
        }
        if ($backend -eq "gfk") {
            $python = Get-PythonCmd
            if (-not $python) { Write-Err "Python 3.10+ not found"; return }
            $pythonExe = & $python -c "import sys; print(sys.executable)"
            Save-Settings -PythonExe $pythonExe
        }
        $scriptPath = "$PSScriptRoot\paqet-client.ps1"
        $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`" -WatchdogCheck"
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero)
        try {
            Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -User "NT AUTHORITY\SYSTEM" -RunLevel Highest -Force -ErrorAction Stop | Out-Null
        } catch {
            Write-Err "Could not create the scheduled task: $_"
            return
        }

        Save-Settings -Backend $backend -WatchdogEnabled "true"
        Write-Host "  Watchdog enabled! Every minute Windows restarts the client if it is not running." -ForegroundColor Green
    }
}

function New-DesktopShortcut {
    if (-not $PSScriptRoot) {
        Write-Err "The shortcut needs this script on disk. Download the ZIP from GitHub and run it from there."
        return
    }
    Write-Info "Creating Desktop Shortcut..."
    $desktopPath = [Environment]::GetFolderPath("Desktop")
    $shortcutPath = "$desktopPath\Paqet Client.lnk"
    $batPath = "$PSScriptRoot\Paqet-Client.bat"
    
    $WshShell = New-Object -ComObject WScript.Shell
    $shortcut = $WshShell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $batPath
    $shortcut.WorkingDirectory = $PSScriptRoot
    $shortcut.Description = "Paqet/GFK Client Manager (v1.1.1)"
    $shortcut.Save()
    Write-Host "  Desktop shortcut created at: $shortcutPath" -ForegroundColor Green
}

function Show-TuningMenu {
    while ($true) {
        $profile = Get-Setting -Key "KCP_PROFILE" -DefaultValue "standard"
        $turbo = Get-Setting -Key "TURBO_ENABLED" -DefaultValue "false"
        $watchdog = Get-Setting -Key "WATCHDOG_ENABLED" -DefaultValue "false"
        $mtu = Get-Setting -Key "KCP_MTU" -DefaultValue "1200"
        $kcp = Get-KcpProfile $profile
        $conn = if ($kcp) { $kcp.Conn } else { "?" }

        Write-Host ""
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host "  PERFORMANCE & SUPERCHARGING MENU (v1.1.1)" -ForegroundColor Cyan
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  Current Profile : " -NoNewline; Write-Host "$profile" -ForegroundColor Green -NoNewline; Write-Host " (conn: $conn, mtu: $mtu)"
        Write-Host "  Windows Turbo   : " -NoNewline; if ($turbo -eq "true") { Write-Host "ENABLED (TCP Window/Buffer Scaling)" -ForegroundColor Green } else { Write-Host "DISABLED" -ForegroundColor Red }
        Write-Host "  Watchdog Monitor: " -NoNewline; if ($watchdog -eq "true") { Write-Host "ENABLED (Auto-Reconnect Task)" -ForegroundColor Green } else { Write-Host "DISABLED" -ForegroundColor Red }
        Write-Host ""
        Write-Host "  1. Select Performance Profile (Standard/High-Loss/CDN/Gaming)"
        Write-Host "  2. Run Smart MTU Auto-Discovery"
        Write-Host "  3. Toggle Windows Turbo Mode (TCP Auto-Tuning & Buffer Scaling)"
        Write-Host "  4. Toggle Auto-Reconnect Watchdog (Scheduled Task)"
        Write-Host "  5. Apply & Restart Client Service"
        Write-Host "  0. Back to Main Menu"
        Write-Host ""
        $choice = Read-Host "  Select option [1-5/0]"
        switch ($choice) {
            "1" { Select-PerformanceProfile; if (Apply-ClientConfig -NewMtu) { Restart-ClientService } }
            "2" { Find-OptimalMtu; if (Apply-ClientConfig -NewMtu) { Restart-ClientService } }
            "3" { Toggle-WindowsTurbo }
            "4" { Toggle-Watchdog }
            "5" { if (Apply-ClientConfig) { Restart-ClientService } }
            "0" { return }
            default { Write-Warn "Invalid option" }
        }
    }
}

function Show-ShortcutAndWatchdogMenu {
    while ($true) {
        $watchdog = Get-Setting -Key "WATCHDOG_ENABLED" -DefaultValue "false"
        Write-Host ""
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host "  DESKTOP SHORTCUT & AUTO-RECONNECT SETUP" -ForegroundColor Cyan
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  Watchdog Status : " -NoNewline; if ($watchdog -eq "true") { Write-Host "ENABLED (1m Auto-Reconnect Task)" -ForegroundColor Green } else { Write-Host "DISABLED" -ForegroundColor Red }
        Write-Host ""
        Write-Host "  1. Create / Update Desktop Shortcut"
        Write-Host "  2. Toggle Auto-Reconnect Watchdog (Scheduled Task)"
        Write-Host "  0. Back to Main Menu"
        Write-Host ""
        $choice = Read-Host "  Select option [1-2/0]"
        switch ($choice) {
            "1" { New-DesktopShortcut }
            "2" { Toggle-Watchdog }
            "0" { return }
            default { Write-Warn "Invalid option" }
        }
    }
}

#=======================================================================
# Interactive Menu
#=======================================================================

function Show-Menu {
    param([string]$InitBackend = "")

    # Use passed backend parameter, or detect if not specified
    $backend = if ($InitBackend) { $InitBackend } else { Get-InstalledBackend }
    # The other menus read the backend from the settings file
    if ($InitBackend -and (Test-Path $SettingsFile)) { Save-Settings -Backend $InitBackend }

    while ($true) {
        Write-Host ""
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host "  PAQET/GFK CLIENT MANAGER (v1.1.1)" -ForegroundColor Cyan
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host ""
        if ($backend) {
            Write-Host "  Active backend: " -NoNewline
            Write-Host "$backend" -ForegroundColor Green
            if ($backend -eq "paqet") {
                if ((Get-Setting -Key "ROUTING_MODE") -eq "forward") {
                    Write-Host "  Forwarding port $(Get-Setting -Key "FORWARD_PORT") to $(Get-Setting -Key "FORWARD_TARGET")" -ForegroundColor DarkGray
                } else {
                    Write-Host "  Proxy: 127.0.0.1:$(Get-ProxyPort 'paqet') (SOCKS5)" -ForegroundColor DarkGray
                }
            } else {
                Write-Host "  Proxy: 127.0.0.1:$(Get-ProxyPort 'gfk') (SOCKS5 via tunnel)" -ForegroundColor DarkGray
            }
        } else {
            Write-Host "  No backend installed yet" -ForegroundColor Yellow
        }
        Write-Host ""
        Write-Host "  1. Install paqet        (simple, all-in-one SOCKS5)"
        Write-Host "  2. Install GFW-knocker  (advanced, for heavy DPI)"
        Write-Host "  3. Configure connection"
        Write-Host "  4. Start client"
        Write-Host "  5. Stop client"
        Write-Host "  6. Show status"
        Write-Host "  7. Test server connection (Ping)"
        Write-Host "  8. Update paqet"
        Write-Host "  9. About (how it works)"
        Write-Host "  10. Test DNS Leak & Proxy Routing"
        Write-Host "  11. Speed & Bandwidth Test"
        Write-Host "  12. Export / Import Config String"
        Write-Host "  13. System Cleanup & Cache Flush"
        Write-Host "  14. Performance & KCP Tuning Menu (v1.1.1)" -ForegroundColor Green
        Write-Host "  15. Desktop Shortcut & Auto-Reconnect Setup" -ForegroundColor Green
        Write-Host "  0. Exit"
        Write-Host ""

        $choice = Read-Host "  Select option"

        switch ($choice) {
            "1" {
                if (Install-Paqet) { $backend = "paqet" }
            }
            "2" {
                if (Install-Gfk) { $backend = "gfk" }
            }
            "3" {
                if (-not $backend) {
                    Write-Warn "Install a backend first (option 1 or 2)"
                    continue
                }

                if ($backend -eq "paqet") {
                    Write-Host ""
                    Write-Host "  PAQET CONFIGURATION" -ForegroundColor Green
                    Write-Host "  Get these values from your server admin or 'paqctl info' on server"
                    Write-Host ""
                    $server = Read-Host "  Server address (e.g., 1.2.3.4:8443)"
                    $key = Read-Host "  Encryption key (16+ chars)"

                    # Advanced options (hidden by default - just press Enter)
                    Write-Host ""
                    Write-Host "  Advanced options (press Enter for defaults - recommended):" -ForegroundColor DarkGray
                    Write-Host "    TCP flags must match your server config. Only change if server admin says so." -ForegroundColor DarkGray
                    Write-Host "    Valid flags: S A P R F U E C  |  Multiple: PA,A" -ForegroundColor DarkGray
                    $tcpLocal = Read-Host "  TCP local flag [PA]"
                    $tcpRemote = Read-Host "  TCP remote flag [PA]"
                    if (-not $tcpLocal) { $tcpLocal = "PA" }
                    if (-not $tcpRemote) { $tcpRemote = "PA" }

                    if ($server -and $key) {
                        Write-Host ""
                        Write-Host "====================================================================" -ForegroundColor Cyan
                        Write-Host "  ROUTING MODE SELECTION" -ForegroundColor Cyan
                        Write-Host "====================================================================" -ForegroundColor Cyan
                        Write-Host "  Note: Choose how traffic is handled across your proxy tunnel."
                        Write-Host ""
                        Write-Host "  1) SOCKS5 Proxy Mode [DEFAULT - Recommended for most users]"
                        Write-Host "     * Creates a standard all-in-one SOCKS5 proxy on port 1080."
                        Write-Host "     * Best for direct browser browsing, Telegram, and general apps."
                        Write-Host ""
                        Write-Host "  2) Direct Port Forwarding Mode [For advanced server-to-server setups]"
                        Write-Host "     * Forwards raw TCP/UDP traffic directly without SOCKS5 overhead."
                        Write-Host "     * Best for connecting backend Xray/sing-box panels or CDN tunnels."
                        Write-Host "====================================================================" -ForegroundColor Cyan
                        Write-Host ""
                        $rChoice = Read-Host "  Select Routing Mode [1-2, default: 1]"
                        $rmode = "socks5"; $socks = "1080"; $fport = "14000"; $ftgt = "127.0.0.1:80"
                        if ($rChoice -eq "2") {
                            $rmode = "forward"
                            $inputPort = Read-Host "  Local Forward Listen Port [14000]"
                            if ($inputPort) { $fport = $inputPort }
                            $inputTgt = Read-Host "  Target Address (IP:PORT) [127.0.0.1:80]"
                            if ($inputTgt) { $ftgt = $inputTgt }
                        } else {
                            $inputSocks = Read-Host "  SOCKS5 Port [1080]"
                            if ($inputSocks) { $socks = $inputSocks }
                        }

                        Write-Host ""
                        Write-Host "====================================================================" -ForegroundColor Cyan
                        Write-Host "  PERFORMANCE PROFILE SELECTION" -ForegroundColor Cyan
                        Write-Host "====================================================================" -ForegroundColor Cyan
                        Write-Host "  1) Standard / Balanced [DEFAULT]"
                        Write-Host "  2) High-Loss / Restricted Uplink"
                        Write-Host "  3) High-Throughput / CDN Tunnel"
                        Write-Host "  4) Low-Latency / Gaming & VOIP"
                        Write-Host "====================================================================" -ForegroundColor Cyan
                        $pChoice = Read-Host "  Select Profile [1-4, default: 1]"
                        $prof = "standard"
                        switch ($pChoice) {
                            "2" { $prof = "highloss" }
                            "3" { $prof = "cdntunnel" }
                            "4" { $prof = "gaming" }
                        }

                        if (New-PaqetConfig -Server $server -SecretKey $key -TcpLocalFlag $tcpLocal -TcpRemoteFlag $tcpRemote -RoutingMode $rmode -SocksPort $socks -ForwardPort $fport -ForwardTarget $ftgt -KcpProfile $prof) {
                            Write-Host ""
                            if ($rmode -eq "forward") {
                                Write-Host "  Port Forwarding active on: 0.0.0.0:$fport -> $ftgt" -ForegroundColor Green
                            } else {
                                Write-Host "  Your SOCKS5 proxy: 127.0.0.1:$socks" -ForegroundColor Green
                            }
                        }
                    }
                } else {
                    Write-Host ""
                    Write-Host "  GFK CONFIGURATION" -ForegroundColor Yellow
                    Write-Host "  Get these values from your server admin or 'paqctl info' on server"
                    Write-Host ""
                    $server = Read-Host "  Server IP (e.g., 1.2.3.4)"
                    $auth = Read-Host "  Auth code (from server setup)"
                    $map = Read-Host "  Port mappings, same as on the server [14000:443]"
                    if (-not $map) { $map = "14000:443" }
                    $socks = ""
                    if ($map -match ",") {
                        $socks = Read-Host "  Local port of the SOCKS5 mapping [$(Get-GfkSocksPort -Mappings $map)]"
                    }

                    # Advanced options (hidden by default - just press Enter)
                    Write-Host ""
                    Write-Host "  Advanced options (press Enter for defaults - recommended):" -ForegroundColor DarkGray
                    Write-Host "    TCP flags must match your server config. Only change if server admin says so." -ForegroundColor DarkGray
                    Write-Host "    Valid flags: S A P R F U E C" -ForegroundColor DarkGray
                    $tcpFlags = Read-Host "  TCP flags [AP]"
                    if (-not $tcpFlags) { $tcpFlags = "AP" }

                    if ($server -and $auth) {
                        if (New-GfkConfig -ServerIP $server -AuthCode $auth -PortMappings $map -SocksPort $socks -TcpFlags $tcpFlags) {
                            Write-Host ""
                            Write-Host "  Your SOCKS5 proxy: 127.0.0.1:$(Get-ProxyPort 'gfk')" -ForegroundColor Green
                        }
                    }
                }
            }
            "4" {
                if (-not $backend) {
                    Write-Warn "Install a backend first"
                    continue
                }
                if ($backend -eq "paqet") {
                    Start-Paqet
                } else {
                    Start-Gfk
                }
            }
            "5" { Stop-Client }
            "6" { Get-ClientStatus }
            "7" { Test-ServerConnection }
            "8" { Update-Paqet | Out-Null }
            "9" { Show-About }
            "10" { Test-ProxyRouting }
            "11" { Test-ServerSpeed }
            "12" { Manage-ConfigString; $backend = Get-InstalledBackend }
            "13" { Clear-SystemCache }
            "14" { Show-TuningMenu }
            "15" { Show-ShortcutAndWatchdogMenu }
            "0" { return }
            default { Write-Warn "Invalid option" }
        }
    }
}

function Show-About {
    Write-Host ""
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host "  HOW IT WORKS (v1.1.1)" -ForegroundColor Cyan
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  This tool helps bypass firewall restrictions"
    Write-Host "  by disguising your traffic. You have TWO options:"
    Write-Host ""
    Write-Host "  --- PAQET - Simple and Fast ---" -ForegroundColor Green
    Write-Host "  How: Uses KCP protocol over raw sockets"
    Write-Host "  Proxy: 127.0.0.1:1080 (SOCKS5)"
    Write-Host "  Best for: Most situations, easy setup"
    Write-Host ""
    Write-Host "  --- GFW-KNOCKER - Advanced Anti-DPI ---" -ForegroundColor Yellow
    Write-Host "  How: Violated TCP packets + QUIC tunnel"
    Write-Host "  Proxy: 127.0.0.1:14000 (SOCKS5 via Xray)"
    Write-Host "  Best for: When paqet is blocked, heavy censorship"
    Write-Host ""
    Write-Host "  --- CAN I RUN BOTH? ---" -ForegroundColor Magenta
    Write-Host "  YES! They use different ports:"
    Write-Host "    - Paqet: 127.0.0.1:1080"
    Write-Host "    - GFK:   127.0.0.1:14000"
    Write-Host "  Install both as backup - if one gets blocked, use the other!"
    Write-Host ""
    Write-Host "  Press Enter to continue..." -ForegroundColor DarkGray
    Read-Host | Out-Null
}

#=======================================================================
# Main Entry Point
#=======================================================================

if (-not (Test-Admin)) {
    Write-Err "Administrator privileges required"
    Write-Info "Right-click PowerShell -> Run as Administrator"
    if ($PSCommandPath) { exit 1 } else { return }  # "exit" would close the window after irm | iex
}

if ($WatchdogCheck) {
    if (Test-Path "$InstallDir\.stopped") {
        exit 0
    }
    $backend = Get-InstalledBackend
    if ($backend -eq "paqet") {
        $running = Get-Process -Name "paqet_windows_amd64" -ErrorAction SilentlyContinue
        if (-not $running) { Start-Paqet }
    } elseif ($backend -eq "gfk") {
        $running = Get-GfkProcess | Where-Object { $_.CommandLine -match "mainclient" }
        if (-not $running) { Start-Gfk }
    }
    exit 0
}

# Auto-detect backend if not specified
if (-not $Backend) {
    $Backend = Get-InstalledBackend
}

switch ($Action.ToLower()) {
    "turbo" { Toggle-WindowsTurbo }
    "watchdog" { Toggle-Watchdog }
    "tune" { Show-TuningMenu }
    "shortcut" { New-DesktopShortcut }
    "install" {
        $ok = if ($Backend -eq "gfk") { Install-Gfk } else { Install-Paqet }
        if (-not $ok) { exit 1 }
    }
    "config" {
        if ($Backend -eq "gfk") {
            if (-not $ServerAddr -or -not $Key) {
                Write-Err "Usage: -Action config -ServerAddr [ip] -Key [authcode]"
                exit 1
            }
            if (-not (New-GfkConfig -ServerIP $ServerAddr -AuthCode $Key)) { exit 1 }
        } else {
            if (-not $ServerAddr -or -not $Key) {
                Write-Err "Usage: -Action config -ServerAddr [ip:port] -Key [key]"
                exit 1
            }
            if (-not (New-PaqetConfig -Server $ServerAddr -SecretKey $Key)) { exit 1 }
        }
    }
    "run" {
        if ($ServerAddr -and $Key) {
            if ($Backend -eq "gfk") {
                if ((Install-Gfk) -and (New-GfkConfig -ServerIP $ServerAddr -AuthCode $Key)) { Start-Gfk } else { exit 1 }
            } else {
                if ((Install-Paqet) -and (New-PaqetConfig -Server $ServerAddr -SecretKey $Key)) { Start-Paqet } else { exit 1 }
            }
        } else {
            if ($Backend -eq "gfk") {
                Start-Gfk
            } else {
                Start-Paqet
            }
        }
    }
    "start" {
        if ($Backend -eq "gfk") { Start-Gfk } else { Start-Paqet }
    }
    "stop" { Stop-Client }
    "status" { Get-ClientStatus }
    "menu" { Show-Menu -InitBackend $Backend }
    default { Show-Menu -InitBackend $Backend }
}
