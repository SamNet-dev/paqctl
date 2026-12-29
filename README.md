```
                            _   _
 _ __   __ _  __ _  ___| |_| |
| '_ \ / _` |/ _` |/ __| __| |
| |_) | (_| | (_| | (__| |_| |
| .__/ \__,_|\__, |\___|\__|_|
|_|             |_|
```

[![Version](https://img.shields.io/badge/version-1.1.1-blue.svg)](https://github.com/SamNet-dev/paqctl/releases)
[![License](https://img.shields.io/badge/license-AGPL--3.0-green.svg)](LICENSE)
[![Server](https://img.shields.io/badge/server-Linux-lightgrey.svg)](https://github.com/SamNet-dev/paqctl)
[![Client](https://img.shields.io/badge/client-Windows%20%7C%20macOS%20%7C%20Linux-green.svg)](https://github.com/SamNet-dev/paqctl)

**Bypass firewall restrictions and access the free internet**

[نسخه فارسی](#نسخه-فارسی)

<p align="center">
  <a href="https://packetspan.com">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/SamNet-dev/SamNet-dev/main/assets/packetspan-dark.png">
      <img src="https://raw.githubusercontent.com/SamNet-dev/SamNet-dev/main/assets/packetspan-light.png" width="640" alt="PacketSpan: learn networking with free CCNA labs in your browser">
    </picture>
  </a>
  <br>
  <sub>From the maker of paqctl: <a href="https://packetspan.com">packetspan.com</a> &nbsp;·&nbsp; <a href="https://packetspan.com/fa">نسخه فارسی</a></sub>
</p>

---

## What is this?

paqctl is a unified management tool for bypass proxies. It helps you connect to a server outside restricted networks (like behind the Great Firewall) and access the internet freely. You run the **server** component on a VPS, and the **client** on your Windows/Mac/Linux machine.

---

## Two Methods

This tool supports **two different bypass methods**. Choose based on your situation:

| | **Paqet** | **GFW-Knocker (GFK)** |
|---|---|---|
| **Difficulty** | Easy ⭐ | Advanced ⭐⭐⭐ |
| **Best for** | Most situations | Heavy censorship (GFW) |
| **Your proxy** | `127.0.0.1:1080` | `127.0.0.1:14000` |
| **Technology** | KCP over raw sockets | Violated TCP + QUIC tunnel |
| **Server needs** | Just paqet | GFK + Xray, Linux with systemd, Python 3.10+ |

### Which should I use?

```
START HERE
     |
     v
+----------------------------------+
| Is your network heavily censored |
| (like Iran or China's GFW)?      |
+----------------------------------+
     |                |
    YES               NO
     |                |
     v                v
+-----------+    +-----------+
| Try GFK   |    | Use Paqet |
| first     |    |           |
+-----------+    +-----------+
```

> **Tip:** You can install BOTH and have a backup! They use different ports.

---

## How It Works

### Paqet (Simple)

```
YOUR COMPUTER                YOUR VPS                   INTERNET
+--------------+            +--------------+           +----------+
|  Browser     |            |    Paqet     |           |  Google  |
|      |       |            |    Server    |           |  YouTube |
|      v       |  ---KCP--> |      |       |  -------> |  etc.    |
|  Paqet       | (raw TCP   |      v       |           |          |
|  Client      |  packets)  |  Connects    |           |          |
+--------------+            +--------------+           +----------+
  127.0.0.1:1080              your.vps.ip
```

**How Paqet bypasses firewalls:**
1. Uses KCP protocol over raw TCP packets with custom TCP flags
2. Sends packets via raw sockets, making them hard to fingerprint
3. DPI systems can't easily identify it as proxy traffic

---

### GFW-Knocker (Advanced)

```
YOUR COMPUTER                YOUR VPS                   INTERNET
+--------------+            +--------------+           +----------+
|  Browser     |            |  GFK Server  |           |  Google  |
|      |       | "Violated  |      |       |           |  YouTube |
|      v       |    TCP"    |      v       |           |  etc.    |
|  GFK Client  | ---------> | QUIC Tunnel  |  -------> |          |
|  (VIO+QUIC)  | (malformed |      |       |           |          |
|      |       |  +QUIC)    |      v       |           |          |
|  Port 14000  |            |    Xray      |           |          |
+--------------+            +--------------+           +----------+
  127.0.0.1:14000             your.vps.ip
```

**How GFK bypasses firewalls:**
1. **Violated TCP**: Sends TCP packets that are intentionally "broken" - they have wrong flags, no proper handshake. Firewalls expect normal TCP and often pass these through.
2. **QUIC Tunnel**: Inside these violated packets, there's a QUIC connection carrying your actual data.
3. **Xray Backend**: On the server, Xray provides the actual SOCKS5 proxy service.

---

<details>
<summary><strong>Click here if you want to set up GFK alongside an Xray panel (3x-ui, Marzban, etc.) — includes server-to-server bridge setup</strong></summary>

If your foreign server already has an Xray panel (3x-ui, Marzban, etc.), paqctl detects it and works alongside it. Your panel stays untouched — paqctl only adds what's needed.

**What paqctl does when it detects Xray:**

| Scenario | What paqctl does |
|---|---|
| **No Xray installed** | Installs Xray with SOCKS5 proxy automatically (nothing to configure) |
| **Xray panel running** | Keeps your panel, adds a SOCKS5 inbound on a free port (e.g. 10443), appends an extra port mapping automatically |
| **Xray installed, but without a config of its own** | Installs its own SOCKS5 (same as fresh install) |

When a panel is detected, paqctl gives you **two connections** automatically:
- **Panel mapping** (`14000:443`) — for server-to-server panel traffic (vmess/vless)
- **SOCKS5 mapping** (`14001:10443`) — for direct proxy use from Windows/Mac (no v2rayN needed)

---

### Setup A: Server-to-Server (Iran panel to Foreign panel)

This is for when you have a panel on **both** servers (Iran + foreign) and want to route the Iran panel's outbound through the GFK tunnel instead of a direct connection.

**1. Install paqctl on the foreign server (server role):**
```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash
```
- Choose **server** role
- Set port mapping: `14000:443` (where `443` is your panel's inbound port)
- paqctl detects Xray and adds SOCKS5 alongside your panel (e.g. `14001:10443`)

**2. Install paqctl on the Iran server (client role):**
```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash
```
- Choose **client** role
- Use the **exact same** port mappings shown in the server output (e.g. `14000:443,14001:10443`)
- Use the same auth code from the server setup

**3. Update your Iran panel outbound to route through GFK:**

In your Iran panel (3x-ui, Marzban, etc.), change the outbound that connects to the foreign server:

**Before** (direct connection — blocked by DPI):
```json
{
  "tag": "vmess_out",
  "protocol": "vmess",
  "settings": {
    "vnext": [{
      "address": "FOREIGN_SERVER_IP",
      "port": 443,
      "users": [{"id": "your-uuid", "security": "auto"}]
    }]
  }
}
```

**After** (routed through GFK tunnel):
```json
{
  "tag": "vmess_out",
  "protocol": "vmess",
  "settings": {
    "vnext": [{
      "address": "127.0.0.1",
      "port": 14000,
      "users": [{"id": "your-uuid", "security": "auto"}]
    }]
  }
}
```

In 3x-ui: go to **Xray Configs → Outbounds → Add Outbound** (or edit existing), and fill in:
- **Address**: `127.0.0.1`
- **Port**: `14000` (the VIO port, NOT the original server port)
- **Protocol/ID/encryption**: keep the same as before (from your foreign panel's inbound)
- **Security**: None (traffic is already encrypted inside the GFK tunnel)

> **Where do I get the UUID?** From your foreign server's panel — go to **Inbounds**, find the inbound you're connecting to, and copy its UUID/ID. If you already had a working outbound before, just change the address and port — everything else stays the same.

**Traffic flow:**
```
End user --> Iran panel inbound --> Iran panel outbound (127.0.0.1:14000)
  --> GFK client (VIO port) --> QUIC tunnel over violated TCP
  --> Foreign GFK server --> 127.0.0.1:443 (foreign panel inbound) --> Internet
```

---

### Setup B: Direct Client (Windows/Mac to Foreign server)

This is for when you **don't have an Iran server** — you connect directly from your Windows or Mac to the foreign server through GFK. paqctl auto-adds a SOCKS5 proxy so you can use it as a simple browser proxy.

**1. Install paqctl on the foreign server** (same as above)

**2. On your Windows/Mac**, install the GFK client and use the SOCKS5 mapping:
- The server output will show something like: `Mappings: 14000:443,14001:10443`
- Use `14001` as your proxy port — this is the direct SOCKS5 (no panel/v2rayN needed)
- Configure your browser or system proxy to `SOCKS5 127.0.0.1:14001`

**Traffic flow:**
```
Browser (SOCKS5 127.0.0.1:14001) --> GFK client
  --> QUIC tunnel over violated TCP
  --> Foreign GFK server --> 127.0.0.1:10443 (SOCKS5 proxy) --> Internet
```

---

**Multiple ports:** If your panel uses multiple ports, map them all:
```
14000:443,14001:8080,14002:2020
```
paqctl will add SOCKS5 on the next available port and append it automatically.

> **Note:** "Firewall: Rules active" (green) in the status is **normal and correct**. GFK's raw socket needs these rules.

</details>

---

## 🚀 What's New in v1.1.0: Simple Setup, Universal Performance Tuning & OS Turbo Mode

> **Changed in v1.1.1:** paqctl now installs and updates to paqet `v1.0.0-alpha.21`. Older paqet versions cannot connect to it, so update the server and all clients together.

**Updating from v1.1.0:** on the server and on every Linux client, run:
```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash -s -- --update-components
sudo paqctl restart
sudo paqctl update
```
The first command updates paqctl and the GFK scripts, and the last one updates paqet. On Windows, download the ZIP again, then use menu option `8` (paqet) or `2` (GFK).

paqctl v1.1.0 introduces powerful automated optimizations while making installation simpler than ever:

- **⚡ Simple 2-Option Setup Wizard**: During setup on Linux and Windows, choose between **SOCKS5 Proxy Mode** (default all-in-one browser proxy) or **Direct Port Forwarding Mode** (advanced raw TCP/UDP forwarding without SOCKS overhead) with clear explanations. Port forwarding sends both TCP and UDP of the local port to one target behind the server.
- **🎛️ Universal Performance Profiles**: Match your connection quality with 4 curated KCP profiles. `conn` is the number of parallel connections and is set on the client:
  - **Standard / Balanced**: Smart defaults for everyday browsing and general internet uplinks (conn 2, MTU 1200, window 1024).
  - **High-Loss / Restricted Uplink**: For severe censorship, packet loss, or heavy DPI (conn 4, MTU 1200, window 1024).
  - **High-Throughput / CDN Tunnel**: More connections and larger buffers for multi-layer CDN routing or Gigabit fiber (conn 8, MTU 1350, window 2048, 8 MB buffers). Its larger packets do not fit every network path; if pages do not open, use another profile.
  - **Low-Latency / Gaming & VOIP**: Faster retransmission for real-time applications (conn 2, MTU 1200, window 512, KCP mode `fast3`).
- **🚀 OS-Level Kernel Turbo Mode**: On Linux, `sudo paqctl turbo` enables **TCP BBR congestion control**, expands OS socket buffers to **32MB**, optimizes TCP window scaling, and increases file descriptor limits. `sudo paqctl turbo-off` turns it off. On Windows, client menu `14` → `3` switches TCP auto-tuning and ECN on or off.
- **🛡️ Self-Healing Watchdog & Auto-Recovery**: Checks every minute and restarts paqet or GFK if its process has stopped (`sudo paqctl watchdog enable`, `disable` or `status`; client menu `14` → `4` on Windows). It does not test the tunnel itself; use `sudo paqctl health` for that.
- **⚡ Smart MTU Auto-Discovery & Auto-Sync Safeguard**: The default MTU is **1200**, which fits most networks. MTU discovery measures the path and keeps 150 bytes free for headers; if ping is blocked it uses 1200. Exported `paqet://` strings carry the server's MTU, and on import the client keeps the lower of the two values (`min(Local_MTU, Server_MTU)`). **The MTU limits only what that side sends.** Downloads depend on the server's MTU, so if a client needs a lower MTU, set it on the **server** too (`sudo paqctl tune`).
- **🖥️ Windows Desktop Shortcuts & Auto-Reconnect**: Create instant desktop shortcuts and persistent auto-reconnect loops directly from the Windows client menu.

---

## Quick Start

### 1. Server Setup (Linux VPS)

Run this on your VPS (requires root):

```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash
```

> The installer downloads the paqet version that this paqctl release was tested with (v1.0.0-alpha.21).
>
> **The server and all clients must run the same paqet version. Update them together.** Different paqet versions cannot connect to each other.

Then open the interactive menu:

```bash
sudo paqctl menu
```

After setup, get your connection info:

```bash
sudo paqctl info
```

This will show you the **Server IP**, **Port**, **Key/Auth Code** and **paqet version** you need for the client.

---

### 2. Client Setup

<details>
<summary><h3>🪟 Windows Client Setup (Click to expand)</h3></summary>

## Windows Client - Complete Guide

### Prerequisites

- Windows 10 or 11
- Administrator access
- Your server's connection info (from `paqctl info` on server)

---

## 🚀 Easy Method (Recommended) - Using .bat Files

The simplest way to get started - just download, double-click, and connect!

### Step 1: Download

1. Go to: https://github.com/SamNet-dev/paqctl
2. Click the green **"Code"** button → **"Download ZIP"**
3. Extract the ZIP file anywhere (e.g., Desktop)
4. Open the `windows` folder inside

### Step 2: Install Protocol

You'll see two `.bat` files:
- `Paqet-Client.bat` - For Paqet protocol (simple, recommended)
- `GFK-Client.bat` - For GFW-knocker protocol (advanced)

**Right-click** your chosen `.bat` file → **"Run as administrator"**

First run will install Npcap (required for raw sockets). Follow the installer prompts.

### Step 3: Configure & Connect

In the menu, press `1` (Paqet) or `2` (GFK) to install, then press `3` and enter your server info:
- **Paqet:** Server address (e.g., `1.2.3.4:8443`) and encryption key
- **GFK:** Server IP and auth code

Enter the values from your server (shown after server setup or via `paqctl info`).

Then press `4` to start the client, and you're done!

### Step 4: Use the Proxy

Configure your browser to use SOCKS5 proxy:
- **Paqet:** `127.0.0.1:1080`
- **GFK:** `127.0.0.1:14000`

To disconnect, press `Ctrl+C` in the window.

---

## 💻 Advanced Method - PowerShell Script

For more control, use the interactive PowerShell menu.

### Step 1: Open PowerShell as Administrator

1. Press `Win + S`, type `PowerShell`
2. Right-click "Windows PowerShell" → **"Run as administrator"**
3. Click "Yes" on the UAC prompt

### Step 2: Run the Script

**Option A: One-liner (downloads and runs automatically)**
```powershell
irm https://raw.githubusercontent.com/SamNet-dev/paqctl/main/windows/paqet-client.ps1 | iex
```

**Option B: Download first, then run**
```powershell
git clone https://github.com/SamNet-dev/paqctl.git
cd paqctl\windows
.\paqet-client.ps1
```

### Step 3: Use the Menu

The interactive menu lets you:
1. Install paqet or GFK
2. Configure connection
3. Start/stop client
4. Check status

---

### Step 4: Allow Script Execution

Windows blocks scripts by default. Run this once:

```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```

Type `Y` and press Enter when prompted.

---

### Step 5: Run the Client

**Option 1: Double-click (Easiest)**
- Double-click `Paqet-Client.bat`
- It will automatically run as Administrator

**Option 2: From PowerShell**
```powershell
.\paqet-client.ps1
```

You'll see an interactive menu:

```
===============================================
  PAQET/GFK CLIENT MANAGER (v1.1.1)
===============================================

  No backend installed yet

  1. Install paqet        (simple, all-in-one SOCKS5)
  2. Install GFW-knocker  (advanced, for heavy DPI)
  3. Configure connection
  4. Start client
  5. Stop client
  6. Show status
  7. Test server connection (Ping)
  8. Update paqet
  9. About (how it works)
  10. Test DNS Leak & Proxy Routing
  11. Speed & Bandwidth Test
  12. Export / Import Config String
  13. System Cleanup & Cache Flush
  14. Performance & KCP Tuning Menu (v1.1.1)
  15. Desktop Shortcut & Auto-Reconnect Setup
  0. Exit

  Select option:
```

---

### Step 6: Install Your Chosen Backend

> **Tip:** For a smoother experience, download and install [Npcap](https://npcap.com/#download) separately first.

#### For Paqet (Recommended for most users):

1. Press `1` and Enter
2. The script will:
   - Download and install **Npcap** (network capture driver)
   - Download the **paqet binary**
3. When Npcap installer opens:
   - Click "I Agree"
   - Keep default options checked
   - Click "Install"
   - Click "Finish"

#### For GFK (If Paqet is blocked):

1. Press `2` and Enter
2. The script will:
   - Install **Npcap**
   - Install **Python 3.10+** (if not present)
   - Install Python packages: `scapy`, `aioquic`
   - Copy GFK client scripts

---

### Step 7: Configure Connection

1. Press `3` and Enter
2. Enter the info from your server:

**For Paqet:**
```
Server address (e.g., 1.2.3.4:8443): <your server IP:port>
Encryption key (16+ chars): <your key from server>
```

**For GFK:**
```
Server IP (e.g., 1.2.3.4): <your server IP>
Auth code (from server setup): <your auth code from server>
Port mappings, same as on the server [14000:443]: <"Mappings" from paqctl info on the server>
```

---

### Step 8: Start the Client

1. Press `4` and Enter
2. The client will start and show logs
3. Keep this window open while using the proxy

---

### Step 9: Configure Your Browser

Now you need to tell your browser to use the proxy.

**Your proxy address is:**
- **Paqet:** `127.0.0.1:1080` (SOCKS5)
- **GFK:** `127.0.0.1:14000` (SOCKS5)

#### Firefox (Recommended):
1. Open Firefox
2. Go to Settings → General → Network Settings → Settings...
3. Select "Manual proxy configuration"
4. In "SOCKS Host": `127.0.0.1`
5. Port: `1080` (for Paqet) or `14000` (for GFK)
6. Select "SOCKS v5"
7. Check "Proxy DNS when using SOCKS v5" ← **Important!**
8. Click OK

#### Chrome (via extension):
Chrome uses Windows proxy settings. Use a browser extension instead:
1. Install "SwitchyOmega" extension
2. Create a new profile
3. Set SOCKS5 proxy: `127.0.0.1:1080` or `127.0.0.1:14000`
4. Activate the profile

---

### Step 10: Test Your Connection

1. Open your browser (with proxy configured)
2. Go to: https://whatismyipaddress.com
3. Your IP should show your **VPS IP**, not your real IP
4. Try accessing blocked sites

---

### Stopping the Client

- Press `Ctrl+C` in the PowerShell window, OR
- Run the script again and choose option `5` (Stop client)

---

### Troubleshooting Windows

<details>
<summary><strong>"Running scripts is disabled" error</strong></summary>

Run this command first:
```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```
</details>

<details>
<summary><strong>"Administrator privileges required"</strong></summary>

You must run PowerShell as Administrator. Right-click PowerShell and select "Run as administrator".
</details>

<details>
<summary><strong>Npcap installation fails</strong></summary>

1. Download manually from https://npcap.com
2. Run the installer as Administrator
3. Make sure "WinPcap API-compatible Mode" is checked
4. Restart your computer after installation
</details>

<details>
<summary><strong>Connection times out</strong></summary>

1. Make sure your server is running (`paqctl status` on server)
2. Check if your VPS firewall allows the port (8443 for Paqet, 45000 for GFK)
3. Make sure the server and the client run the same paqet version
4. Try the other method (if Paqet fails, try GFK)
</details>

<details>
<summary><strong>GFK: "Gateway MAC not found"</strong></summary>

The script couldn't detect your router's MAC address. You'll need to enter it manually:

1. Open Command Prompt
2. Run: `arp -a`
3. Find your gateway IP (usually 192.168.1.1 or 192.168.0.1)
4. Copy the MAC address next to it (format: aa-bb-cc-dd-ee-ff)
5. Enter it when the script asks
</details>

</details>

---

<details>
<summary><h3>🍎 macOS Client Setup (Click to expand)</h3></summary>

## macOS Client - Complete Guide

macOS requires manual setup since there's no automated script yet.

### Prerequisites

- macOS 10.15 (Catalina) or newer
- Administrator access (for sudo)
- Homebrew (recommended)
- Your server's connection info

---

### Option A: Paqet on macOS

#### Step 1: Install Homebrew (if not installed)

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

#### Step 2: Download Paqet Binary

```bash
# Create directory
mkdir -p ~/paqet && cd ~/paqet

# Use the same version as your server (Intel Mac)
curl -LO https://github.com/hanselime/paqet/releases/download/v1.0.0-alpha.21/paqet-darwin-amd64-v1.0.0-alpha.21.tar.gz
tar -xzf paqet-darwin-amd64-v1.0.0-alpha.21.tar.gz

# For Apple Silicon (M1/M2/M3):
# curl -LO https://github.com/hanselime/paqet/releases/download/v1.0.0-alpha.21/paqet-darwin-arm64-v1.0.0-alpha.21.tar.gz
# tar -xzf paqet-darwin-arm64-v1.0.0-alpha.21.tar.gz

# Make executable
chmod +x paqet_darwin_*
```

#### Step 3: Create Config File

```bash
cat > ~/paqet/config.yaml << 'EOF'
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "en0"  # Your network interface (en0 for macOS, eth0 for Linux)
  ipv4:
    addr: "YOUR_LOCAL_IP:0"  # Your local IP, e.g., 192.168.1.100:0
    router_mac: "YOUR_ROUTER_MAC"  # Gateway MAC, e.g., aa:bb:cc:dd:ee:ff

server:
  addr: "YOUR_SERVER_IP:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "YOUR_SECRET_KEY"
    mtu: 1200
EOF
```

Replace the placeholders:
- `YOUR_LOCAL_IP`: Run `ifconfig en0 | grep inet` to find your IP
- `YOUR_ROUTER_MAC`: Run `arp -n $(route -n get default | awk '/gateway/{print $2}')`. Write every part with two digits (`0:1c:42:...` becomes `00:1c:42:...`)
- `YOUR_SERVER_IP` and `YOUR_SECRET_KEY`: Get from your server admin

#### Step 4: Run Paqet

```bash
# Requires sudo for raw socket access
sudo ~/paqet/paqet_darwin_amd64 run -c ~/paqet/config.yaml
```

For Apple Silicon:
```bash
sudo ~/paqet/paqet_darwin_arm64 run -c ~/paqet/config.yaml
```

Your SOCKS5 proxy is now at `127.0.0.1:1080`

---

### Option B: GFK on macOS

GFK requires Python and some setup:

#### Step 1: Install Python 3.10+

```bash
brew install python@3.11
```

#### Step 2: Clone the Repository

```bash
git clone https://github.com/SamNet-dev/paqctl.git
cd paqctl/gfk/client
```

#### Step 3: Install Python Dependencies

```bash
python3.11 -m venv ~/gfk-venv
~/gfk-venv/bin/pip install scapy aioquic
```

#### Step 4: Create parameters.py

```bash
cat > parameters.py << 'EOF'
# GFW-knocker client configuration

# Server settings
vps_ip = "YOUR_SERVER_IP"

# Port mappings (local_port: remote_port)
tcp_port_mapping = {14000: 443}
udp_port_mapping = {}

# VIO (raw socket) ports
vio_tcp_server_port = 45000
vio_tcp_client_port = 40000
vio_udp_server_port = 35000
vio_udp_client_port = 30000

# QUIC tunnel ports
quic_server_port = 25000
quic_client_port = 20000
quic_local_ip = "127.0.0.1"

# QUIC settings
quic_verify_cert = False
quic_idle_timeout = 86400
udp_timeout = 300
quic_mtu = 1200
quic_max_data = 1073741824
quic_max_stream_data = 1073741824
quic_auth_code = "YOUR_AUTH_CODE"

# TCP flags (must match the server)
tcp_flags = "AP"
EOF
```

Replace `YOUR_SERVER_IP` and `YOUR_AUTH_CODE` with your actual values.

#### Step 5: Run GFK Client

```bash
# Requires sudo for raw socket access
sudo ~/gfk-venv/bin/python mainclient.py
```

Your SOCKS5 proxy is now at `127.0.0.1:14000`

---

### Configure macOS to Use Proxy

#### System-wide (all apps):

1. Open **System Preferences** → **Network**
2. Select your connection (Wi-Fi or Ethernet)
3. Click **Advanced** → **Proxies**
4. Check **SOCKS Proxy**
5. Server: `127.0.0.1`
6. Port: `1080` (Paqet) or `14000` (GFK)
7. Click **OK** → **Apply**

#### Firefox only:

Same as Windows - go to Firefox Settings → Network Settings → Manual proxy.

---

### Troubleshooting macOS

<details>
<summary><strong>"Operation not permitted" error</strong></summary>

macOS requires special permissions for raw sockets:

1. Run with `sudo`
2. If still failing, you may need to disable SIP (not recommended) or use a different method
</details>

<details>
<summary><strong>Python package installation fails</strong></summary>

Try using a virtual environment:

```bash
python3 -m venv ~/paqet-venv
source ~/paqet-venv/bin/activate
pip install scapy aioquic
```

Then run GFK from within the venv.
</details>

</details>

---

<details>
<summary><h3>🐧 Linux Client Setup (Click to expand)</h3></summary>

## Linux Client - Complete Guide

### Option A: Paqet

```bash
# Download paqet
mkdir -p ~/paqet && cd ~/paqet
curl -LO https://github.com/hanselime/paqet/releases/download/v1.0.0-alpha.21/paqet-linux-amd64-v1.0.0-alpha.21.tar.gz
tar -xzf paqet-linux-amd64-v1.0.0-alpha.21.tar.gz
chmod +x paqet_linux_amd64

# Create config
cat > config.yaml << 'EOF'
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "eth0"  # Your network interface (ip link show)
  ipv4:
    addr: "YOUR_LOCAL_IP:0"  # Your local IP, e.g., 192.168.1.100:0
    router_mac: "YOUR_ROUTER_MAC"  # Gateway MAC: ip neigh show $(ip route show default | awk '{print $3; exit}')

server:
  addr: "YOUR_SERVER_IP:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "YOUR_SECRET_KEY"
    mtu: 1200
EOF

# Run (requires root for raw sockets)
sudo ./paqet_linux_amd64 run -c config.yaml
```

> **Tip:** Use `paqctl` for automatic configuration - it detects network values for you.

### Option B: GFK

```bash
# Install dependencies (Python 3.10 or newer is required)
sudo apt install python3 python3-venv  # Debian/Ubuntu
# or: sudo dnf install python3 python3-pip  # Fedora

python3 -m venv ~/gfk-venv
~/gfk-venv/bin/pip install scapy aioquic

# Clone and configure
git clone https://github.com/SamNet-dev/paqctl.git
cd paqctl/gfk/client

# Create parameters.py (same as macOS section above)
# Then run:
sudo ~/gfk-venv/bin/python mainclient.py
```

### Configure Browser

Firefox: Settings → Network Settings → Manual proxy → SOCKS5 `127.0.0.1:1080` or `127.0.0.1:14000`

Or use system-wide proxy via environment variables:

```bash
export ALL_PROXY=socks5://127.0.0.1:1080
```

</details>

---

<details>
<summary><h3>📦 Offline/Manual Installation - If GitHub is Blocked (Click to expand)</h3></summary>

## Offline/Manual Installation

Can't download from GitHub? (e.g., behind DPI/firewall in Iran, China, etc.)

No problem! Paqet is just **one small file** (~10MB). Download it somewhere else and copy it over.

---

### Step 1: Get your server info first

On your **server** (VPS), run:
```bash
sudo paqctl info
```

Write down these 4 things:
```
Server IP:    _______________  (e.g., 185.1.2.3)
Port:         _______________  (e.g., 8443)
Key:          _______________  (e.g., mySecretKey12345)
Paqet version: ______________  (e.g., v1.0.0-alpha.21)
```

---

### Step 2: Download paqet binary

Do this on a machine that CAN access GitHub (your VPS, a friend's computer, VPN, etc.)

**Go to:** https://github.com/hanselime/paqet/releases

> **Important:** Download the same version that your server runs (`sudo paqctl version` on the server). Different versions cannot connect to each other. Examples below use v1.0.0-alpha.21.

**Click to download the right file for your CLIENT machine:**

| Your Client OS | Download this file |
|----------------|-------------------|
| Windows | `paqet-windows-amd64-v1.0.0-alpha.21.zip` |
| Linux (most computers) | `paqet-linux-amd64-v1.0.0-alpha.21.tar.gz` |
| Linux (Raspberry Pi 3/4/5, ARM 64-bit) | `paqet-linux-arm64-v1.0.0-alpha.21.tar.gz` |
| Linux (Raspberry Pi 2, ARM 32-bit) | `paqet-linux-arm32-v1.0.0-alpha.21.tar.gz` |
| macOS (Intel) | `paqet-darwin-amd64-v1.0.0-alpha.21.tar.gz` |
| macOS (M1/M2/M3) | `paqet-darwin-arm64-v1.0.0-alpha.21.tar.gz` |

---

### Step 3: Extract the binary

**On Linux/macOS:**
```bash
tar -xzf paqet-linux-amd64-v1.0.0-alpha.21.tar.gz
mv paqet_linux_amd64 paqet
chmod +x paqet
```

**On Windows:**
- Right-click the ZIP file → "Extract All"
- You'll get `paqet_windows_amd64.exe`. Rename it to `paqet.exe`

---

### Step 4: Transfer to your client machine

Pick ONE method:

**Method A - SCP (if you downloaded on your VPS):**
```bash
# Run this FROM your VPS
scp paqet user@CLIENT_IP:/home/user/paqet
```

**Method B - USB Drive:**
1. Copy `paqet` (or `paqet.exe`) to USB
2. Plug USB into client machine
3. Copy file to a folder (e.g., `C:\paqet\` on Windows or `~/paqet/` on Linux)

**Method C - SFTP/FileZilla:**
1. Connect to your client machine
2. Upload the `paqet` file

---

### Step 5: Create config file

On your **client machine**, create a file called `config.yaml` in the same folder as paqet.

**First, find your network info:**

| OS | Find Local IP | Find Router MAC |
|----|---------------|-----------------|
| Linux | `ip addr` or `hostname -I` | `ip neigh show $(ip route show default \| awk '{print $3; exit}')` |
| macOS | `ifconfig en0 \| grep inet` | `arp -n $(route -n get default \| awk '/gateway/{print $2}')` |
| Windows | `ipconfig` | `arp -a` (look for your gateway IP) |

**Copy this and fill in your values:**

```yaml
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "eth0"  # Linux: eth0/wlan0, macOS: en0, Windows: see note below
  ipv4:
    addr: "YOUR_LOCAL_IP:0"       # e.g., 192.168.1.100:0
    router_mac: "YOUR_ROUTER_MAC" # e.g., aa:bb:cc:dd:ee:ff

server:
  addr: "YOUR_SERVER_IP:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "YOUR_SECRET_KEY"
    mtu: 1200
```

> **Windows note:** Install [Npcap](https://npcap.com) first. paqet does not detect the interface by itself: set `interface` to your adapter name and add a `guid` line under it. In PowerShell, `Get-NetAdapter | Select-Object Name, InterfaceGuid` shows both values.
> ```yaml
> network:
>   interface: "Ethernet"
>   guid: '\Device\NPF_{YOUR-INTERFACE-GUID}'
> ```

**Example with real values:**
```yaml
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "eth0"
  ipv4:
    addr: "192.168.1.100:0"
    router_mac: "aa:bb:cc:dd:ee:ff"

server:
  addr: "185.1.2.3:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "mySecretKey12345"
    mtu: 1200
```

---

### Step 6: Run paqet

**Linux/macOS:**
```bash
cd ~/paqet              # Go to the folder with paqet
sudo ./paqet run -c config.yaml
```

**Windows (must run as Administrator):**
1. Open Command Prompt as Administrator
2. Run:
```cmd
cd C:\paqet
paqet.exe run -c config.yaml
```

You should see:
```
[INFO] Starting client...
[INFO] client IPv4:192.168.1.100 IPv6:<nil> -> 185.1.2.3:8443 (1 connections)
[INFO] SOCKS5 server listening on 127.0.0.1:1080
```

These lines appear even if the server does not answer, so do the test in Step 8.

---

### Step 7: Configure your browser

**Firefox:**
1. Settings → Network Settings → Settings...
2. Select "Manual proxy configuration"
3. SOCKS Host: `127.0.0.1`  Port: `1080`
4. Select "SOCKS v5"
5. Check "Proxy DNS when using SOCKS v5"
6. Click OK

**Chrome (use system proxy or extension like SwitchyOmega)**

---

### Step 8: Test it!

1. Go to https://whatismyipaddress.com
2. Your IP should show your **VPS IP**, not your real IP
3. Try accessing blocked sites

---

### Troubleshooting

**"Connection refused" or timeout:**
- Check server is running: `sudo paqctl status` on VPS
- Check IP/port/key are correct in config.yaml
- Check the server runs the same paqet version: `sudo paqctl version` on VPS
- Check firewall allows the port on VPS

**"Permission denied":**
- Linux/macOS: Must run with `sudo`
- Windows: Must run as Administrator

**To stop paqet:**
- Press `Ctrl+C` in the terminal

### Notes

- You don't need `paqctl` script for basic usage - paqet runs standalone
- The server and all clients must run the same paqet version. Update them together
- For GFK, the process is more complex (needs Python) - use paqet if possible

</details>

---

## Server Management

After installing on your VPS, use these commands:

```bash
# Show interactive menu
sudo paqctl menu

# Quick commands
sudo paqctl status      # Check if running
sudo paqctl start       # Start the service
sudo paqctl stop        # Stop the service
sudo paqctl restart     # Restart the service
sudo paqctl info        # Show connection info for clients
sudo paqctl logs        # View logs
sudo paqctl version     # Show paqctl and paqet versions
sudo paqctl update      # Install the tested paqet version (update server and all clients together)

# Diagnostics & Monitoring
sudo paqctl health      # Health check (on a SOCKS5 client it also loads a page through the tunnel)
sudo paqctl monitor     # Recent paqet client addresses, taken from the log (not available for GFK)
sudo paqctl speedtest   # Speed & Bandwidth test (Ookla / speedtest-cli / Cloudflare)
sudo paqctl routing     # DNS Leak & Proxy Routing check

# Security & Access Control
sudo paqctl ban <ip>    # Block an IP in the firewall (does not stop paqet/GFK tunnel clients, use rotate-key for that)
sudo paqctl unban <ip>  # Unban an IP address
sudo paqctl rotate-key  # New encryption key / auth code (every client needs the new one to connect again)

# Performance & Tuning (v1.1.0)
sudo paqctl turbo       # Turn on Kernel Turbo Mode (BBR, Buffer Scaling)
sudo paqctl turbo-off   # Turn off Kernel Turbo Mode
sudo paqctl watchdog enable   # Restart paqet/GFK if its process stops (also: disable, status)
sudo paqctl tune        # Performance & KCP Profile Tuning Menu (Standard, High-Loss, CDN, Gaming)

# Maintenance & QoL
sudo paqctl cleanup     # System Cleanup (clean logs, temp files, drop OS caches)
sudo paqctl export      # Export shareable config string (paqet://... or gfk://...)
sudo paqctl import      # Import config string and start service
```

---

## Security Notes

- **Change default keys/auth codes** - Never use example values in production
- **Keep your VPS IP private** - Don't share it publicly
- **Use strong encryption keys** - At least 16 characters for Paqet. Allowed: letters, digits and `. _ ~ + / = @ : , # % ^ * -`
- **Keep software updated** - Run `sudo paqctl update` periodically, on the server and all clients at the same time

---

## FAQ

<details>
<summary><strong>Can I run both Paqet and GFK at the same time?</strong></summary>

**Yes!** They use different ports:
- Paqet: `127.0.0.1:1080`
- GFK: `127.0.0.1:14000`

This is useful as a backup - if one method gets blocked, switch to the other.
</details>

<details>
<summary><strong>Which VPS provider should I use?</strong></summary>

Any VPS outside your restricted region works. Popular choices:
- DigitalOcean
- Vultr
- Linode
- AWS Lightsail
- Hetzner

Choose a location close to you for better speed (but outside the firewall).
</details>

<details>
<summary><strong>Is this legal?</strong></summary>

This tool is for legitimate privacy and access needs. Laws vary by country. Use responsibly and check your local regulations.
</details>

<details>
<summary><strong>My connection is slow. How can I improve it?</strong></summary>

1. Choose a VPS closer to your location
2. Try the other method (Paqet vs GFK)
3. Check your VPS isn't overloaded
4. Make sure your local network is stable
</details>

<details>
<summary><strong>The server keeps disconnecting</strong></summary>

1. Check server logs: `sudo paqctl logs`
2. Make sure your VPS has enough resources
3. Check if the port is blocked by your ISP
4. Try switching between Paqet and GFK
</details>

<details>
<summary><strong><code>curl: (35) ... unexpected eof while reading</code>, or traffic reaches the server but nothing opens</strong></summary>

The client accepts the connection, but the tunnel or the server closes it. Check these in order:

1. **Same paqet version on both ends.** Run `sudo paqctl version` on the server and on the client. If they differ, run `sudo paqctl update` on both. If you still have v1.1.0, first follow "Updating from v1.1.0" above. On Windows, menu option `8` shows and updates the version. A server log line like `accepted TCP stream 9: ... -> :2824` (no host name) or `failed to read protocol message` means the versions differ.
2. **Same key.** Run `sudo grep key: /opt/paqctl/config.yaml` on both ends and compare. With a wrong key, `tcpdump` on the server shows packets, but the server log shows no `accepted TCP stream` line for them.
3. **MTU 1200 on the SERVER.** Run `sudo grep mtu: /opt/paqctl/config.yaml` on the server. If it is higher than 1200, run `sudo paqctl tune`, choose `1` and then the Standard profile. Changing only the client does not fix downloads. Typical sign: small HTTP pages open, HTTPS fails after 8-16 seconds.
4. **DNS and outbound access on the server.** Run `curl -I https://www.google.com` on the server itself. If it fails, fix the server's DNS or outbound firewall. The server log then shows `failed to establish TCP connection to ...`.

Run `sudo paqctl logs` on the server while you test, and `sudo paqctl health` on the client after each change.
</details>

---

## 📖 Documentation & Guides

For detailed tutorials and related tools, visit SamNet:

- **[What Is a VPN — Complete Guide](https://www.samnet.dev/learn/everyday/what-is-vpn/)** — Understand VPNs, when you need one, and how to build your own with paqctl
- **[SOCKS5 Proxy Setup Guide](https://www.samnet.dev/learn/networking/socks5-proxy-setup/)** — Set up SOCKS5 proxies using SSH, Dante, or Docker
- **[WireGuard VPN Setup](https://www.samnet.dev/learn/cheatsheets/wireguard-setup/)** — Alternative VPN solution with SamNet-WG management tool
- **[3X-UI Panel Setup](https://www.samnet.dev/learn/networking/xui-setup/)** — VLESS, VMess, Reality, Trojan, and CDN configurations
- **[Cloudflare Setup Guide](https://www.samnet.dev/learn/networking/cloudflare-setup/)** — CDN configuration for hiding your server IP
- **[iptables Cheat Sheet](https://www.samnet.dev/learn/cheatsheets/iptables-guide/)** — Firewall rules for protecting your proxy server
- **[Server Hardening Guide](https://www.samnet.dev/learn/security/server-hardening/)** — Secure your VPS before deploying any proxy
- **[VPN Leak Test](https://www.samnet.dev/tools/vpn-leak-test/)** — Check if your proxy is actually hiding your IP

---

## Contributing

Issues and pull requests are welcome at:
https://github.com/SamNet-dev/paqctl

---

## License

AGPL-3.0 License - See [LICENSE](LICENSE) file.

---

## Acknowledgments

- [paqet](https://github.com/hanselime/paqet) - KCP over raw TCP packets with custom flags (original source)
- [paqetNG](https://github.com/AliRezaBeigy/paqetNG) - Android client for paqet
- [GFW-knocker](https://github.com/GFW-knocker/gfw_resist_tcp_proxy) - Violated TCP technique
- [aioquic](https://github.com/aiortc/aioquic) - QUIC protocol implementation
- [scapy](https://scapy.net/) - Packet manipulation library
- [kcptun](https://github.com/xtaci/kcptun) - KCP protocol inspiration

---

## Donate

If you find this project useful and want to support its development, you can donate here:

**[samnet.dev/donate](https://www.samnet.dev/donate/)**

---

---

# نسخه فارسی

## این چیست؟

پاکت‌کنترل یک ابزار مدیریت پروکسی برای دور زدن فایروال است. این ابزار به شما کمک می‌کند تا به سروری خارج از شبکه‌های محدود (مثل پشت فایروال بزرگ) متصل شوید و آزادانه به اینترنت دسترسی داشته باشید.

شما کامپوننت **سرور** را روی VPS و **کلاینت** را روی ویندوز/مک/لینوکس خود اجرا می‌کنید.

---

## دو روش

این ابزار از **دو روش مختلف** پشتیبانی می‌کند:

| | **Paqet** | **GFW-Knocker (GFK)** |
|---|---|---|
| **سختی** | آسان ⭐ | پیشرفته ⭐⭐⭐ |
| **مناسب برای** | اکثر شرایط | سانسور سنگین (GFW) |
| **پروکسی شما** | `127.0.0.1:1080` | `127.0.0.1:14000` |
| **تکنولوژی** | KCP روی raw socket | TCP نقض‌شده + تونل QUIC |
| **نیاز سرور** | فقط paqet | GFK + Xray، لینوکس با systemd و Python 3.10+ |

### کدام را استفاده کنم؟

- اگر شبکه شما سانسور سنگین دارد (مثل ایران یا GFW چین): **ابتدا GFK را امتحان کنید**
- در غیر این صورت: **از Paqet استفاده کنید**

> **نکته:** می‌توانید هر دو را نصب کنید و یک بکاپ داشته باشید! از پورت‌های مختلف استفاده می‌کنند.

---

## نحوه کار

### Paqet (ساده)

```
[Browser] --> [Paqet Client] --KCP/Raw TCP--> [Paqet Server] --> [Internet]
                 127.0.0.1:1080              your.vps.ip
```

**نحوه دور زدن فایروال:**
1. از پروتکل KCP روی پکت‌های TCP خام با فلگ‌های سفارشی استفاده می‌کند
2. بسته‌ها را از طریق raw socket ارسال می‌کند که شناسایی آن‌ها سخت است
3. سیستم‌های DPI نمی‌توانند به راحتی آن را شناسایی کنند

### GFW-Knocker (پیشرفته)

```
[Browser] --> [GFK Client] --Violated TCP--> [GFK Server] --> [Xray] --> [Internet]
              (VIO+QUIC)                      (QUIC Tunnel)    (SOCKS5)
               127.0.0.1:14000                 your.vps.ip
```

**نحوه دور زدن فایروال:**
1. **TCP نقض‌شده**: بسته‌های TCP ارسال می‌کند که عمداً "خراب" هستند
2. **تونل QUIC**: درون این بسته‌ها، یک اتصال QUIC داده‌های واقعی را حمل می‌کند
3. **بکند Xray**: روی سرور، Xray سرویس SOCKS5 را ارائه می‌دهد

---

<details>
<summary><strong>اینجا کلیک کنید اگر می‌خواهید GFK را در کنار پنل Xray نصب کنید (3x-ui، Marzban و غیره) — شامل راه‌اندازی bridge سرور به سرور</strong></summary>

> **آموزش ویدیویی (فارسی):** [آموزش نصب GFK سرور به سرور با تنظیم outbound در پنل Xray — توسط متین](https://www.youtube.com/watch?v=BrONeIH8WPM)

اگر سرور خارج شما از قبل پنل Xray دارد (3x-ui، Marzban و غیره)، paqctl آن را تشخیص می‌دهد و در کنار آن کار می‌کند. پنل شما دست نخورده می‌ماند — paqctl فقط چیزهای لازم را اضافه می‌کند.

**رفتار paqctl هنگام تشخیص Xray:**

| سناریو | عملکرد paqctl |
|---|---|
| **Xray نصب نیست** | Xray با پروکسی SOCKS5 به صورت خودکار نصب می‌شود (نیازی به تنظیم نیست) |
| **پنل Xray در حال اجراست** | پنل را نگه می‌دارد، یک اینباند SOCKS5 روی پورت آزاد اضافه می‌کند (مثلاً 10443)، و یک مپینگ اضافی اضافه می‌شود |
| **Xray نصب شده ولی کانفیگ ندارد** | SOCKS5 خودش را نصب می‌کند (مثل نصب جدید) |

وقتی پنل تشخیص داده می‌شود، paqctl **دو اتصال** به صورت خودکار می‌دهد:
- **مپینگ پنل** (`14000:443`) — برای ترافیک سرور به سرور (vmess/vless)
- **مپینگ SOCKS5** (`14001:10443`) — برای استفاده مستقیم از ویندوز/مک (بدون نیاز به v2rayN)

---

### روش A: سرور به سرور (پنل ایران به پنل خارج)

این روش برای وقتی است که روی **هر دو سرور** (ایران + خارج) پنل دارید و می‌خواهید اوتباند پنل ایران از تونل GFK عبور کند.

**۱. نصب paqctl روی سرور خارج (نقش server):**
```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash
```
- نقش **server** را انتخاب کنید
- مپینگ پورت: `14000:443` (که `443` پورت اینباند پنل شماست)
- paqctl تشخیص می‌دهد Xray در حال اجراست و SOCKS5 را در کنار پنل اضافه می‌کند (مثلاً `14001:10443`)

**۲. نصب paqctl روی سرور ایران (نقش client):**
```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash
```
- نقش **client** را انتخاب کنید
- **دقیقاً همان** مپینگ‌هایی که در خروجی سرور نمایش داده شد را استفاده کنید (مثلاً `14000:443,14001:10443`)
- همان کد احراز هویت سرور را استفاده کنید

**۳. اوتباند پنل ایران را تغییر دهید:**

در پنل ایران (3x-ui، Marzban و غیره)، اوتباندی که به سرور خارج متصل می‌شود را تغییر دهید:

**قبل** (اتصال مستقیم — توسط DPI مسدود می‌شود):
```json
{
  "tag": "vmess_out",
  "protocol": "vmess",
  "settings": {
    "vnext": [{
      "address": "IP_SERVER_KHAREJ",
      "port": 443,
      "users": [{"id": "your-uuid", "security": "auto"}]
    }]
  }
}
```

**بعد** (از طریق تونل GFK):
```json
{
  "tag": "vmess_out",
  "protocol": "vmess",
  "settings": {
    "vnext": [{
      "address": "127.0.0.1",
      "port": 14000,
      "users": [{"id": "your-uuid", "security": "auto"}]
    }]
  }
}
```

در 3x-ui: به **Xray Configs → Outbounds → Add Outbound** بروید (یا اوتباند موجود را ویرایش کنید):
- **Address**: `127.0.0.1`
- **Port**: `14000` (پورت VIO، نه پورت اصلی سرور)
- **Protocol/ID/encryption**: همان تنظیمات قبلی (از اینباند پنل خارج شما)
- **Security**: None (ترافیک قبلاً درون تونل GFK رمزگذاری شده)

> **UUID از کجا بیاورم؟** از پنل سرور خارج — به **Inbounds** بروید، اینباندی که می‌خواهید به آن متصل شوید را پیدا کنید و UUID/ID آن را کپی کنید. اگر قبلاً اوتباند کار می‌کرد، فقط address و port را تغییر دهید — بقیه تنظیمات همان می‌ماند.

**مسیر ترافیک:**
```
کاربر --> اینباند پنل ایران --> اوتباند پنل ایران (127.0.0.1:14000)
  --> GFK client (پورت VIO) --> تونل QUIC روی TCP نقض‌شده
  --> GFK server خارج --> 127.0.0.1:443 (اینباند پنل خارج) --> اینترنت
```

---

### روش B: کلاینت مستقیم (ویندوز/مک به سرور خارج)

این روش برای وقتی است که **سرور ایران ندارید** — مستقیماً از ویندوز یا مک خود به سرور خارج از طریق GFK متصل می‌شوید. paqctl به صورت خودکار یک پروکسی SOCKS5 اضافه می‌کند تا بتوانید به عنوان پروکسی مرورگر استفاده کنید.

**۱. نصب paqctl روی سرور خارج** (مثل بالا)

**۲. روی ویندوز/مک خود** کلاینت GFK را نصب کنید و از مپینگ SOCKS5 استفاده کنید:
- خروجی سرور چیزی شبیه این نشان می‌دهد: `Mappings: 14000:443,14001:10443`
- از `14001` به عنوان پورت پروکسی استفاده کنید — این SOCKS5 مستقیم است (نیازی به پنل/v2rayN نیست)
- پروکسی مرورگر یا سیستم را روی `SOCKS5 127.0.0.1:14001` تنظیم کنید

**مسیر ترافیک:**
```
مرورگر (SOCKS5 127.0.0.1:14001) --> GFK client
  --> تونل QUIC روی TCP نقض‌شده
  --> GFK server خارج --> 127.0.0.1:10443 (پروکسی SOCKS5) --> اینترنت
```

---

**چند پورت:** اگر پنل شما از چند پورت استفاده می‌کند، همه را مپ کنید:
```
14000:443,14001:8080,14002:2020
```
paqctl به صورت خودکار SOCKS5 را روی پورت آزاد بعدی اضافه و مپ می‌کند.

> **توجه:** پیام سبز "Firewall: Rules active" در وضعیت **عادی و صحیح** است. raw socket در GFK به این قوانین نیاز دارد.

</details>

---

## 🚀 امکانات جدید نسخه v1.1.0: راه‌اندازی آسان، بهینه‌سازی هوشمند و حالت توربو

> **تغییر در نسخه v1.1.1:** paqctl حالا نسخه `v1.0.0-alpha.21` از paqet را نصب و آپدیت می‌کند. نسخه‌های قدیمی‌تر paqet به آن وصل نمی‌شوند، پس سرور و همه کلاینت‌ها را با هم آپدیت کنید.

**آپدیت از v1.1.0:** روی سرور و همه کلاینت‌های لینوکس اجرا کنید:
```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash -s -- --update-components
sudo paqctl restart
sudo paqctl update
```
دستور اول paqctl و اسکریپت‌های GFK را آپدیت می‌کند و دستور آخر خود paqet را. در ویندوز فایل ZIP را دوباره دانلود کنید، بعد گزینه `8` (paqet) یا `2` (GFK) را بزنید.

در نسخه v1.1.0، نصب و پیکربندی paqctl ساده‌تر از همیشه شده و ابزارهای قدرتمندی برای بهینه‌سازی سرعت و پایداری اضافه شده است:

- **⚡ نصب ساده با ۲ گزینه کاربردی**: در هنگام راه‌اندازی روی لینوکس و ویندوز، می‌توانید بین **حالت SOCKS5 Proxy** (پروکسی پیش‌فرض و همه‌کاره برای مرورگر و تلگرام) یا **حالت Direct Port Forwarding** (فوروارد مستقیم ترافیک TCP/UDP بدون سربار SOCKS برای پنل‌ها و تانل‌ها) انتخاب کنید. در پورت فوروارد، هم TCP و هم UDP پورت محلی به یک مقصد پشت سرور فرستاده می‌شود.
- **🎛️ پروفایل‌های بهینه‌سازی عملکرد (Performance Profiles)**: بر اساس کیفیت شبکه و نوع اینترنت خود، از ۴ پروفایل آماده استفاده کنید. `conn` تعداد اتصال‌های موازی است و در کلاینت تنظیم می‌شود:
  - **استاندارد / متعادل (Standard)**: تنظیمات هوشمند برای استفاده روزمره و وب‌گردی (conn 2، MTU 1200، window 1024).
  - **ضد پکت‌لاس و محدودیت شدید (High-Loss)**: برای شبکه‌های با محدودیت بالا، فیلترینگ شدید و اختلال (conn 4، MTU 1200، window 1024).
  - **پهنای باند بالا / تانل CDN (High-Throughput)**: کانکشن‌های همزمان بیشتر و بافر بزرگ‌تر برای تانل‌های CDN و فیبر نوری (conn 8، MTU 1350، window 2048، بافر ۸ مگابایت). بسته‌های بزرگ‌تر آن از هر مسیری عبور نمی‌کنند؛ اگر سایت‌ها باز نشدند، پروفایل دیگری انتخاب کنید.
  - **پینگ پایین / گیمینگ و تماس (Gaming & VOIP)**: ارسال مجدد سریع‌تر بسته‌ها برای بازی‌های آنلاین و مکالمات صوتی (conn 2، MTU 1200، window 512، حالت `fast3` در KCP).
- **🚀 حالت توربو سیستم‌عامل (OS Turbo Mode)**: در لینوکس، `sudo paqctl turbo` الگوریتم **TCP BBR** را فعال می‌کند، بافر سوکت‌ها را تا **۳۲ مگابایت** بالا می‌برد و پارامترهای شبکه را بهینه می‌کند. `sudo paqctl turbo-off` آن را خاموش می‌کند. در ویندوز، منوی کلاینت `14` و بعد `3` تنظیمات TCP auto-tuning و ECN را روشن یا خاموش می‌کند.
- **🛡️ واچ‌داگ خودکار (Watchdog)**: هر ۱ دقیقه بررسی می‌کند و اگر پردازش paqet یا GFK متوقف شده باشد، آن را دوباره اجرا می‌کند (`sudo paqctl watchdog enable` یا `disable` یا `status`؛ در ویندوز منوی کلاینت `14` و بعد `4`). خود تانل را تست نمی‌کند؛ برای آن از `sudo paqctl health` استفاده کنید.
- **⚡ تشخیص هوشمند و همگام‌سازی خودکار MTU (Auto-Sync Min-MTU)**: مقدار پیش‌فرض MTU برابر **1200** است که برای بیشتر شبکه‌ها مناسب است. تشخیص MTU مسیر را اندازه می‌گیرد و ۱۵۰ بایت برای هدرها خالی می‌گذارد؛ اگر ping مسدود باشد از 1200 استفاده می‌کند. لینک‌های `paqet://` مقدار MTU سرور را همراه دارند و هنگام ایمپورت، کلاینت مقدار کمتر را نگه می‌دارد (`min(Local_MTU, Server_MTU)`). **MTU فقط اندازه بسته‌هایی را محدود می‌کند که همان طرف می‌فرستد.** دانلود به MTU سرور بستگی دارد، پس اگر کلاینت به MTU کمتری نیاز دارد، آن را روی **سرور** هم تنظیم کنید (`sudo paqctl tune`).
- **🖥️ ساخت شورت‌کات دسکتاپ و اتصال خودکار در ویندوز**: ایجاد شورت‌کات دسکتاپ و فعال‌سازی قابلیت اتصال خودکار از طریق منوی کلاینت ویندوز.

---

## شروع سریع

### ۱. راه‌اندازی سرور (VPS لینوکس)

این دستور را روی VPS خود اجرا کنید (نیاز به root دارد):

```bash
curl -fsSL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash
```

> نصب‌کننده همان نسخه paqet را دانلود می‌کند که این نسخه paqctl با آن تست شده است (v1.0.0-alpha.21).
>
> **سرور و همه کلاینت‌ها باید یک نسخه یکسان از paqet داشته باشند. آن‌ها را با هم آپدیت کنید.** نسخه‌های مختلف paqet به هم وصل نمی‌شوند.

سپس منوی تعاملی را باز کنید:

```bash
sudo paqctl menu
```

بعد از راه‌اندازی، اطلاعات اتصال را دریافت کنید:

```bash
sudo paqctl info
```

این دستور **آی‌پی سرور**، **پورت**، **کلید/کد احراز هویت** و **نسخه paqet** را نشان می‌دهد.

---

### ۲. راه‌اندازی کلاینت

<details>
<summary><h3>🪟 راه‌اندازی کلاینت ویندوز (کلیک کنید)</h3></summary>

## راهنمای کامل کلاینت ویندوز

### پیش‌نیازها

- ویندوز ۱۰ یا ۱۱
- دسترسی Administrator
- اطلاعات اتصال سرور (از دستور `paqctl info` روی سرور)

---

## 🚀 روش آسان (پیشنهادی) - استفاده از فایل‌های .bat

ساده‌ترین روش - فقط دانلود کنید، دوبار کلیک کنید و وصل شوید!

### مرحله ۱: دانلود

1. بروید به: https://github.com/SamNet-dev/paqctl
2. روی دکمه سبز **"Code"** کلیک کنید → **"Download ZIP"**
3. فایل ZIP را در هر جایی استخراج کنید (مثلاً دسکتاپ)
4. وارد پوشه `windows` شوید

### مرحله ۲: نصب پروتکل

دو تا فایل `.bat` می‌بینید:
- `Paqet-Client.bat` - برای پروتکل Paqet (ساده، پیشنهادی)
- `GFK-Client.bat` - برای پروتکل GFW-knocker (پیشرفته)

روی فایل `.bat` مورد نظر **راست‌کلیک** کنید → **"Run as administrator"**

اجرای اول Npcap را نصب می‌کند (برای raw socket لازم است). مراحل نصب را دنبال کنید.

### مرحله ۳: پیکربندی و اتصال

در منو برای نصب `1` (Paqet) یا `2` (GFK) را بزنید، بعد `3` را بزنید و اطلاعات سرور را وارد کنید:
- **Paqet:** آدرس سرور (مثلاً `1.2.3.4:8443`) و کلید رمزنگاری
- **GFK:** آی‌پی سرور و کد احراز هویت

مقادیر را از سرور وارد کنید (بعد از نصب سرور نشان داده می‌شود یا با `paqctl info`).

بعد `4` را بزنید تا کلاینت اجرا شود، و تمام!

### مرحله ۴: استفاده از پروکسی

مرورگر را روی پروکسی SOCKS5 تنظیم کنید:
- **Paqet:** `127.0.0.1:1080`
- **GFK:** `127.0.0.1:14000`

برای قطع اتصال، `Ctrl+C` را در پنجره فشار دهید.

---

## 💻 روش پیشرفته - اسکریپت PowerShell

برای کنترل بیشتر، از منوی تعاملی PowerShell استفاده کنید.

### مرحله ۱: باز کردن PowerShell با دسترسی Administrator

1. کلید `Win + S` را فشار دهید، تایپ کنید `PowerShell`
2. روی "Windows PowerShell" راست‌کلیک → **"Run as administrator"**
3. روی "Yes" در پنجره UAC کلیک کنید

### مرحله ۲: اجرای اسکریپت

**گزینه A: یک خطی (خودکار دانلود و اجرا می‌کند)**
```powershell
irm https://raw.githubusercontent.com/SamNet-dev/paqctl/main/windows/paqet-client.ps1 | iex
```

**گزینه B: اول دانلود، بعد اجرا**
```powershell
git clone https://github.com/SamNet-dev/paqctl.git
cd paqctl\windows
.\paqet-client.ps1
```

### مرحله ۳: استفاده از منو

منوی تعاملی امکان این کارها را می‌دهد:
1. نصب paqet یا GFK
2. پیکربندی اتصال
3. شروع/توقف کلاینت
4. بررسی وضعیت

> **نکته:** اگر خطای "Running scripts is disabled" دیدید، این را یک بار اجرا کنید:
> ```powershell
> Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
> ```

---

### مرحله ۵: اجرای کلاینت

**روش ۱: دوبار کلیک (آسان‌تر)**
- روی فایل `Paqet-Client.bat` دوبار کلیک کنید
- به صورت خودکار با دسترسی Administrator اجرا می‌شود

**روش ۲: از PowerShell**
```powershell
.\paqet-client.ps1
```

یک منوی تعاملی خواهید دید:

```
===============================================
  PAQET/GFK CLIENT MANAGER (v1.1.1)
===============================================

  1. Install paqet        (ساده، SOCKS5 همه‌کاره)
  2. Install GFW-knocker  (پیشرفته، برای DPI سنگین)
  3. Configure connection
  4. Start client
  5. Stop client
  6. Show status
  7. Test server connection (Ping)
  8. Update paqet
  9. About (how it works)
  10. Test DNS Leak & Proxy Routing
  11. Speed & Bandwidth Test
  12. Export / Import Config String
  13. System Cleanup & Cache Flush
  14. Performance & KCP Tuning Menu (v1.1.1)
  15. Desktop Shortcut & Auto-Reconnect Setup
  0. Exit

  Select option:
```

---

### مرحله ۶: نصب بکند انتخابی

> **نکته:** برای تجربه روان‌تر، ابتدا [Npcap](https://npcap.com/#download) را جداگانه دانلود و نصب کنید.

#### برای Paqet (توصیه‌شده):

1. کلید `1` را بزنید و Enter
2. اسکریپت موارد زیر را انجام می‌دهد:
   - دانلود و نصب **Npcap**
   - دانلود **باینری paqet**
3. وقتی نصب‌کننده Npcap باز شد:
   - روی "I Agree" کلیک کنید
   - روی "Install" کلیک کنید
   - روی "Finish" کلیک کنید

#### برای GFK (اگر Paqet مسدود است):

1. کلید `2` را بزنید و Enter
2. اسکریپت موارد زیر را انجام می‌دهد:
   - نصب **Npcap**
   - نصب **Python 3.10+**
   - نصب پکیج‌های Python

---

### مرحله ۷: پیکربندی اتصال

1. کلید `3` را بزنید و Enter
2. اطلاعات سرور خود را وارد کنید:

**برای Paqet:**
```
Server address: <آی‌پی:پورت سرور>
Encryption key: <کلید از سرور>
```

**برای GFK:**
```
Server IP: <آی‌پی سرور>
Auth code: <کد احراز هویت از سرور>
Port mappings: <مقدار Mappings در خروجی paqctl info روی سرور>
```

---

### مرحله ۸: شروع کلاینت

1. کلید `4` را بزنید و Enter
2. کلاینت شروع به کار می‌کند
3. این پنجره را باز نگه دارید

---

### مرحله ۹: پیکربندی مرورگر

**آدرس پروکسی شما:**
- **Paqet:** `127.0.0.1:1080` (SOCKS5)
- **GFK:** `127.0.0.1:14000` (SOCKS5)

#### Firefox (توصیه‌شده):
1. Firefox را باز کنید
2. بروید به Settings → General → Network Settings → Settings...
3. "Manual proxy configuration" را انتخاب کنید
4. در "SOCKS Host": `127.0.0.1`
5. Port: `1080` (برای Paqet) یا `14000` (برای GFK)
6. "SOCKS v5" را انتخاب کنید
7. "Proxy DNS when using SOCKS v5" را تیک بزنید ← **مهم!**
8. روی OK کلیک کنید

#### Chrome:
1. افزونه "SwitchyOmega" را نصب کنید
2. یک پروفایل جدید بسازید
3. پروکسی SOCKS5 را تنظیم کنید: `127.0.0.1:1080` یا `127.0.0.1:14000`
4. پروفایل را فعال کنید

---

### مرحله ۱۰: تست اتصال

1. مرورگر خود را باز کنید
2. بروید به: https://whatismyipaddress.com
3. آی‌پی شما باید **آی‌پی VPS** را نشان دهد
4. سایت‌های مسدود را امتحان کنید

---

### متوقف کردن کلاینت

- در پنجره PowerShell کلید `Ctrl+C` را بزنید، یا
- اسکریپت را دوباره اجرا کنید و گزینه `5` را انتخاب کنید

---

### رفع مشکلات

<details>
<summary><strong>خطای "اجرای اسکریپت غیرفعال است"</strong></summary>

ابتدا این دستور را اجرا کنید:
```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```
</details>

<details>
<summary><strong>"نیاز به دسترسی Administrator"</strong></summary>

باید PowerShell را به عنوان Administrator اجرا کنید. روی PowerShell راست‌کلیک کنید و "Run as administrator" را انتخاب کنید.
</details>

<details>
<summary><strong>نصب Npcap ناموفق است</strong></summary>

1. به صورت دستی از https://npcap.com دانلود کنید
2. نصب‌کننده را به عنوان Administrator اجرا کنید
3. مطمئن شوید "WinPcap API-compatible Mode" تیک خورده است
4. کامپیوتر را ریستارت کنید
</details>

<details>
<summary><strong>اتصال timeout می‌شود</strong></summary>

1. مطمئن شوید سرور در حال اجرا است
2. بررسی کنید که فایروال VPS پورت را اجازه می‌دهد
3. مطمئن شوید سرور و کلاینت یک نسخه یکسان از paqet دارند
4. روش دیگر را امتحان کنید
</details>

<details>
<summary><strong>GFK: "MAC گیت‌وی پیدا نشد"</strong></summary>

1. Command Prompt را باز کنید
2. اجرا کنید: `arp -a`
3. آی‌پی گیت‌وی خود را پیدا کنید (معمولاً 192.168.1.1)
4. آدرس MAC کنار آن را کپی کنید
5. وقتی اسکریپت پرسید آن را وارد کنید
</details>

</details>

---

<details>
<summary><h3>🍎 راه‌اندازی کلاینت مک (کلیک کنید)</h3></summary>

## راهنمای کامل کلاینت macOS

macOS نیاز به راه‌اندازی دستی دارد.

### پیش‌نیازها

- macOS 10.15 یا جدیدتر
- دسترسی Administrator (برای sudo)
- Homebrew (توصیه‌شده)
- اطلاعات اتصال سرور

---

### گزینه A: Paqet روی macOS

#### مرحله ۱: نصب Homebrew

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

#### مرحله ۲: دانلود باینری Paqet

```bash
mkdir -p ~/paqet && cd ~/paqet

# همان نسخه‌ای که روی سرور است
# برای Intel Mac:
curl -LO https://github.com/hanselime/paqet/releases/download/v1.0.0-alpha.21/paqet-darwin-amd64-v1.0.0-alpha.21.tar.gz
tar -xzf paqet-darwin-amd64-v1.0.0-alpha.21.tar.gz

# برای Apple Silicon (M1/M2/M3):
# curl -LO https://github.com/hanselime/paqet/releases/download/v1.0.0-alpha.21/paqet-darwin-arm64-v1.0.0-alpha.21.tar.gz
# tar -xzf paqet-darwin-arm64-v1.0.0-alpha.21.tar.gz

chmod +x paqet_darwin_*
```

#### مرحله ۳: ایجاد فایل پیکربندی

```bash
cat > ~/paqet/config.yaml << 'EOF'
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "en0"  # اینترفیس شبکه (ifconfig برای پیدا کردن)
  ipv4:
    addr: "YOUR_LOCAL_IP:0"  # IP محلی شما، مثلا 192.168.1.100:0
    router_mac: "YOUR_ROUTER_MAC"  # MAC روتر، دستور آن پایین آمده است

server:
  addr: "YOUR_SERVER_IP:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "YOUR_SECRET_KEY"
    mtu: 1200
EOF
```

مقادیر زیر را جایگزین کنید:
- `YOUR_LOCAL_IP`: با `ifconfig en0 | grep inet` پیدا کنید
- `YOUR_ROUTER_MAC`: با `arp -n $(route -n get default | awk '/gateway/{print $2}')` پیدا کنید. هر بخش را دو رقمی بنویسید (`0:1c:42:...` می‌شود `00:1c:42:...`)
- `YOUR_SERVER_IP` و `YOUR_SECRET_KEY`: از ادمین سرور بگیرید

#### مرحله ۴: اجرای Paqet

```bash
sudo ~/paqet/paqet_darwin_amd64 run -c ~/paqet/config.yaml
# یا برای Apple Silicon:
sudo ~/paqet/paqet_darwin_arm64 run -c ~/paqet/config.yaml
```

پروکسی SOCKS5 شما اکنون در `127.0.0.1:1080` است.

---

### گزینه B: GFK روی macOS

#### مرحله ۱: نصب Python

```bash
brew install python@3.11
```

#### مرحله ۲: کلون مخزن

```bash
git clone https://github.com/SamNet-dev/paqctl.git
cd paqctl/gfk/client
```

#### مرحله ۳: نصب وابستگی‌ها

```bash
python3.11 -m venv ~/gfk-venv
~/gfk-venv/bin/pip install scapy aioquic
```

#### مرحله ۴: ایجاد parameters.py

فایل `parameters.py` را با اطلاعات سرور خود بسازید (مشابه بخش انگلیسی بالا).

#### مرحله ۵: اجرا

```bash
sudo ~/gfk-venv/bin/python mainclient.py
```

پروکسی در `127.0.0.1:14000` است.

---

### پیکربندی macOS برای استفاده از پروکسی

1. **System Preferences** → **Network** را باز کنید
2. اتصال خود را انتخاب کنید
3. **Advanced** → **Proxies** را کلیک کنید
4. **SOCKS Proxy** را تیک بزنید
5. Server: `127.0.0.1`
6. Port: `1080` یا `14000`
7. **OK** → **Apply**

</details>

---

<details>
<summary><h3>🐧 راه‌اندازی کلاینت لینوکس (کلیک کنید)</h3></summary>

## راهنمای کامل کلاینت لینوکس

### گزینه A: Paqet

```bash
# دانلود paqet
mkdir -p ~/paqet && cd ~/paqet
curl -LO https://github.com/hanselime/paqet/releases/download/v1.0.0-alpha.21/paqet-linux-amd64-v1.0.0-alpha.21.tar.gz
tar -xzf paqet-linux-amd64-v1.0.0-alpha.21.tar.gz
chmod +x paqet_linux_amd64

# ایجاد config
cat > config.yaml << 'EOF'
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "eth0"  # اینترفیس شبکه (ip link show)
  ipv4:
    addr: "YOUR_LOCAL_IP:0"  # IP محلی شما، مثلا 192.168.1.100:0
    router_mac: "YOUR_ROUTER_MAC"  # MAC روتر: ip neigh show $(ip route show default | awk '{print $3; exit}')

server:
  addr: "YOUR_SERVER_IP:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "YOUR_SECRET_KEY"
    mtu: 1200
EOF

# اجرا (نیاز به root)
sudo ./paqet_linux_amd64 run -c config.yaml
```

> **نکته:** از `paqctl` برای تنظیم خودکار استفاده کنید - مقادیر شبکه را خودش تشخیص می‌دهد.

### گزینه B: GFK

```bash
# نصب وابستگی‌ها (Python 3.10 یا جدیدتر لازم است)
sudo apt install python3 python3-venv  # Debian/Ubuntu
python3 -m venv ~/gfk-venv
~/gfk-venv/bin/pip install scapy aioquic

# کلون و پیکربندی
git clone https://github.com/SamNet-dev/paqctl.git
cd paqctl/gfk/client

# ایجاد parameters.py (مشابه بخش macOS)
# سپس اجرا:
sudo ~/gfk-venv/bin/python mainclient.py
```

### پیکربندی مرورگر

Firefox: Settings → Network Settings → Manual proxy → SOCKS5 `127.0.0.1:1080` یا `127.0.0.1:14000`

</details>

---

<details>
<summary><h3>📦 نصب آفلاین/دستی - اگر GitHub مسدود است (کلیک کنید)</h3></summary>

## نصب آفلاین/دستی

نمی‌توانید از GitHub دانلود کنید؟ (مثلاً پشت فایروال در ایران، چین و غیره)

مشکلی نیست! Paqet فقط **یک فایل کوچک** (~۱۰ مگابایت) است. از جای دیگر دانلود کنید و کپی کنید.

---

### مرحله ۱: اول اطلاعات سرور را بگیرید

روی **سرور** (VPS)، این دستور را بزنید:
```bash
sudo paqctl info
```

این ۴ چیز را یادداشت کنید:
```
آی‌پی سرور:    _______________  (مثلاً 185.1.2.3)
پورت:         _______________  (مثلاً 8443)
کلید:          _______________  (مثلاً mySecretKey12345)
نسخه paqet:    _______________  (مثلاً v1.0.0-alpha.21)
```

---

### مرحله ۲: دانلود باینری paqet

این کار را روی دستگاهی انجام دهید که به GitHub دسترسی دارد (VPS شما، کامپیوتر دوست، VPN و غیره)

**بروید به:** https://github.com/hanselime/paqet/releases

> **مهم:** همان نسخه‌ای را دانلود کنید که روی سرور شما اجرا می‌شود (`sudo paqctl version` روی سرور). نسخه‌های مختلف به هم وصل نمی‌شوند. مثال‌های زیر از v1.0.0-alpha.21 استفاده می‌کنند.

**فایل مناسب سیستم کلاینت خود را دانلود کنید:**

| سیستم کلاینت شما | این فایل را دانلود کنید |
|-----------------|----------------------|
| ویندوز | `paqet-windows-amd64-v1.0.0-alpha.21.zip` |
| لینوکس (اکثر کامپیوترها) | `paqet-linux-amd64-v1.0.0-alpha.21.tar.gz` |
| لینوکس (Raspberry Pi 3/4/5, ARM 64-bit) | `paqet-linux-arm64-v1.0.0-alpha.21.tar.gz` |
| لینوکس (Raspberry Pi 2, ARM 32-bit) | `paqet-linux-arm32-v1.0.0-alpha.21.tar.gz` |
| مک (Intel) | `paqet-darwin-amd64-v1.0.0-alpha.21.tar.gz` |
| مک (M1/M2/M3) | `paqet-darwin-arm64-v1.0.0-alpha.21.tar.gz` |

---

### مرحله ۳: استخراج باینری

**در لینوکس/مک:**
```bash
tar -xzf paqet-linux-amd64-v1.0.0-alpha.21.tar.gz
mv paqet_linux_amd64 paqet
chmod +x paqet
```

**در ویندوز:**
- روی فایل ZIP راست‌کلیک کنید ← "Extract All"
- فایل `paqet_windows_amd64.exe` را خواهید داشت. نام آن را به `paqet.exe` تغییر دهید

---

### مرحله ۴: انتقال به دستگاه کلاینت

یک روش را انتخاب کنید:

**روش A - SCP (اگر روی VPS دانلود کردید):**
```bash
# این را روی VPS خود اجرا کنید
scp paqet user@CLIENT_IP:/home/user/paqet
```

**روش B - فلش USB:**
1. فایل `paqet` (یا `paqet.exe`) را به USB کپی کنید
2. USB را به دستگاه کلاینت وصل کنید
3. فایل را به یک پوشه کپی کنید (مثلاً `C:\paqet\` در ویندوز یا `~/paqet/` در لینوکس)

**روش C - SFTP/FileZilla:**
1. به دستگاه کلاینت متصل شوید
2. فایل `paqet` را آپلود کنید

---

### مرحله ۵: ساخت فایل کانفیگ

روی **دستگاه کلاینت**، یک فایل به نام `config.yaml` در همان پوشه‌ای که paqet است بسازید.

**اول اطلاعات شبکه خود را پیدا کنید:**

| سیستم‌عامل | پیدا کردن IP محلی | پیدا کردن MAC روتر |
|-----------|------------------|-------------------|
| لینوکس | `ip addr` یا `hostname -I` | `ip neigh show $(ip route show default \| awk '{print $3; exit}')` |
| مک | `ifconfig en0 \| grep inet` | `arp -n $(route -n get default \| awk '/gateway/{print $2}')` |
| ویندوز | `ipconfig` | `arp -a` (دنبال IP گیت‌وی بگردید) |

**این را کپی کنید و مقادیر خود را بگذارید:**

```yaml
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "eth0"  # لینوکس: eth0/wlan0، مک: en0، ویندوز: نکته پایین را ببینید
  ipv4:
    addr: "YOUR_LOCAL_IP:0"       # مثلاً 192.168.1.100:0
    router_mac: "YOUR_ROUTER_MAC" # مثلاً aa:bb:cc:dd:ee:ff

server:
  addr: "YOUR_SERVER_IP:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "YOUR_SECRET_KEY"
    mtu: 1200
```

> **نکته ویندوز:** اول [Npcap](https://npcap.com) را نصب کنید. paqet اینترفیس را خودش تشخیص نمی‌دهد: نام کارت شبکه را در `interface` بنویسید و زیر آن یک خط `guid` اضافه کنید. در PowerShell دستور `Get-NetAdapter | Select-Object Name, InterfaceGuid` هر دو مقدار را نشان می‌دهد.
> ```yaml
> network:
>   interface: "Ethernet"
>   guid: '\Device\NPF_{YOUR-INTERFACE-GUID}'
> ```

**مثال با مقادیر واقعی:**
```yaml
role: "client"

log:
  level: "info"

socks5:
  - listen: "127.0.0.1:1080"

network:
  interface: "eth0"
  ipv4:
    addr: "192.168.1.100:0"
    router_mac: "aa:bb:cc:dd:ee:ff"

server:
  addr: "185.1.2.3:8443"

transport:
  protocol: "kcp"
  kcp:
    mode: "fast"
    key: "mySecretKey12345"
    mtu: 1200
```

---

### مرحله ۶: اجرای paqet

**لینوکس/مک:**
```bash
cd ~/paqet              # به پوشه paqet بروید
sudo ./paqet run -c config.yaml
```

**ویندوز (باید به عنوان Administrator اجرا شود):**
1. Command Prompt را به عنوان Administrator باز کنید
2. اجرا کنید:
```cmd
cd C:\paqet
paqet.exe run -c config.yaml
```

باید این را ببینید:
```
[INFO] Starting client...
[INFO] client IPv4:192.168.1.100 IPv6:<nil> -> 185.1.2.3:8443 (1 connections)
[INFO] SOCKS5 server listening on 127.0.0.1:1080
```

این خط‌ها حتی اگر سرور جواب ندهد هم نمایش داده می‌شوند، پس تست مرحله ۸ را انجام دهید.

---

### مرحله ۷: پیکربندی مرورگر

**فایرفاکس:**
1. Settings ← Network Settings ← Settings...
2. "Manual proxy configuration" را انتخاب کنید
3. SOCKS Host: `127.0.0.1`  Port: `1080`
4. "SOCKS v5" را انتخاب کنید
5. تیک "Proxy DNS when using SOCKS v5" را بزنید
6. OK کنید

**کروم (از system proxy یا افزونه SwitchyOmega استفاده کنید)**

---

### مرحله ۸: تست کنید!

1. بروید به https://whatismyipaddress.com
2. آی‌پی شما باید **آی‌پی VPS** باشد، نه آی‌پی واقعی شما
3. سایت‌های مسدود را امتحان کنید

---

### عیب‌یابی

**"Connection refused" یا تایم‌اوت:**
- چک کنید سرور اجرا باشد: `sudo paqctl status` روی VPS
- چک کنید IP/پورت/کلید در config.yaml درست باشد
- چک کنید نسخه paqet سرور همین نسخه باشد: `sudo paqctl version` روی VPS
- چک کنید فایروال VPS پورت را اجازه دهد

**"Permission denied":**
- لینوکس/مک: باید با `sudo` اجرا شود
- ویندوز: باید به عنوان Administrator اجرا شود

**برای توقف paqet:**
- در ترمینال `Ctrl+C` بزنید

</details>

---

## مدیریت سرور

بعد از نصب روی VPS:

```bash
# منوی اصلی و سریع
sudo paqctl menu      # منوی تعاملی
sudo paqctl status    # بررسی وضعیت
sudo paqctl start     # شروع سرویس
sudo paqctl stop      # توقف سرویس
sudo paqctl restart   # ریستارت
sudo paqctl info      # اطلاعات اتصال
sudo paqctl logs      # مشاهده لاگ‌ها
sudo paqctl version   # نمایش نسخه paqctl و paqet
sudo paqctl update    # نصب نسخه تست‌شده paqet (سرور و همه کلاینت‌ها را با هم آپدیت کنید)

# عیب‌یابی و مانیتورینگ
sudo paqctl health      # بررسی سلامت (روی کلاینت SOCKS5 یک صفحه هم از داخل تانل باز می‌کند)
sudo paqctl monitor     # آدرس کلاینت‌های اخیر paqet از روی لاگ (برای GFK در دسترس نیست)
sudo paqctl speedtest   # تست سرعت و پهنای باند سرور
sudo paqctl routing     # بررسی نشت DNS و وضعیت روتینگ

# امنیت و کنترل دسترسی
sudo paqctl ban <ip>    # مسدودسازی آی‌پی در فایروال (کلاینت‌های تانل paqet/GFK را قطع نمی‌کند، برای آن از rotate-key استفاده کنید)
sudo paqctl unban <ip>  # رفع مسدودی آی‌پی
sudo paqctl rotate-key  # کلید رمزنگاری / کد احراز هویت جدید (همه کلاینت‌ها برای اتصال دوباره به مقدار جدید نیاز دارند)

# بهینه‌سازی و توربو (نسخه v1.1.0)
sudo paqctl turbo       # فعال‌سازی حالت توربو هسته سیستم‌عامل (BBR و بافر پرسرعت)
sudo paqctl turbo-off   # خاموش کردن حالت توربو
sudo paqctl watchdog enable   # اجرای دوباره paqet/GFK اگر پردازش آن متوقف شود (همچنین: disable و status)
sudo paqctl tune        # منوی تنظیمات پروفایل‌های بهینه‌سازی KCP (استاندارد، ضد-پکت‌لاس، ترافیک CDN، گیمینگ)

# نگهداری و ابزارهای کاربردی
sudo paqctl cleanup     # پاکسازی کش سیستم، لاگ‌های قدیمی و فایل‌های موقت
sudo paqctl export      # دریافت رشته متنی کانفیگ برای اشتراک‌گذاری سریع
sudo paqctl import      # وارد کردن رشته متنی کانفیگ و راه‌اندازی سریع
```

---

## نکات امنیتی

- **کلیدها را تغییر دهید** - هرگز از مقادیر نمونه استفاده نکنید
- **آی‌پی VPS را خصوصی نگه دارید**
- **از کلیدهای قوی استفاده کنید** - حداقل ۱۶ کاراکتر. مجاز: حروف انگلیسی، اعداد و `. _ ~ + / = @ : , # % ^ * -`
- **به‌روز نگه دارید** - `sudo paqctl update`، روی سرور و همه کلاینت‌ها با هم

---

## سوالات متداول

<details>
<summary><strong>آیا می‌توانم Paqet و GFK را همزمان اجرا کنم؟</strong></summary>

**بله!** از پورت‌های مختلف استفاده می‌کنند:
- Paqet: `127.0.0.1:1080`
- GFK: `127.0.0.1:14000`

اگر یکی مسدود شد، به دیگری سوییچ کنید.
</details>

<details>
<summary><strong>از کدام VPS استفاده کنم؟</strong></summary>

هر VPS خارج از منطقه محدود:
- DigitalOcean
- Vultr
- Linode
- AWS Lightsail
- Hetzner

مکانی نزدیک انتخاب کنید (اما خارج از فایروال).
</details>

<details>
<summary><strong>اتصال کند است</strong></summary>

1. VPS نزدیک‌تر انتخاب کنید
2. روش دیگر را امتحان کنید
3. VPS را بررسی کنید
4. شبکه محلی را بررسی کنید
</details>

<details>
<summary><strong>سرور مدام قطع می‌شود</strong></summary>

1. لاگ‌ها را بررسی کنید: `sudo paqctl logs`
2. منابع VPS را بررسی کنید
3. پورت توسط ISP مسدود نشده باشد
4. بین Paqet و GFK سوییچ کنید
</details>

<details>
<summary><strong>خطای <code>curl: (35) ... unexpected eof while reading</code>، یا ترافیک به سرور می‌رسد ولی چیزی باز نمی‌شود</strong></summary>

کلاینت اتصال را قبول می‌کند، ولی تانل یا سرور آن را می‌بندد. این موارد را به ترتیب بررسی کنید:

1. **نسخه یکسان paqet در دو طرف.** دستور `sudo paqctl version` را روی سرور و کلاینت اجرا کنید. اگر فرق دارند، روی هر دو `sudo paqctl update` را بزنید. اگر هنوز v1.1.0 دارید، اول بخش «آپدیت از v1.1.0» را انجام دهید. در ویندوز گزینه `8` منو نسخه را نشان می‌دهد و آپدیت می‌کند. اگر در لاگ سرور خطی مثل `accepted TCP stream 9: ... -> :2824` (بدون نام سایت) یا `failed to read protocol message` دیدید، نسخه‌ها فرق دارند.
2. **کلید یکسان.** دستور `sudo grep key: /opt/paqctl/config.yaml` را در دو طرف اجرا و مقایسه کنید. با کلید اشتباه، `tcpdump` روی سرور بسته‌ها را نشان می‌دهد ولی در لاگ سرور برای آن‌ها خط `accepted TCP stream` نیست.
3. **MTU برابر 1200 روی سرور.** دستور `sudo grep mtu: /opt/paqctl/config.yaml` را روی سرور اجرا کنید. اگر بیشتر از 1200 است، `sudo paqctl tune` را بزنید، گزینه `1` و بعد پروفایل Standard را انتخاب کنید. تغییر دادن فقط کلاینت مشکل دانلود را حل نمی‌کند. نشانه معمول: صفحه‌های کوچک HTTP باز می‌شوند ولی HTTPS بعد از ۸ تا ۱۶ ثانیه خطا می‌دهد.
4. **DNS و دسترسی خروجی سرور.** دستور `curl -I https://www.google.com` را روی خود سرور اجرا کنید. اگر خطا داد، DNS یا فایروال خروجی سرور را درست کنید. در این حالت لاگ سرور `failed to establish TCP connection to ...` را نشان می‌دهد.

هنگام تست، روی سرور `sudo paqctl logs` را باز نگه دارید و بعد از هر تغییر روی کلاینت `sudo paqctl health` را اجرا کنید.
</details>

---

## 📖 مستندات و راهنماها

برای آموزش‌های مرحله به مرحله و ابزارهای مرتبط:

- **[وی‌پی‌ان چیه و چطور بسازیم](https://www.samnet.dev/learn/everyday/what-is-vpn/?lang=fa)** — راهنمای کامل وی‌پی‌ان و ساخت با paqctl
- **[آموزش پروکسی SOCKS5](https://www.samnet.dev/learn/networking/socks5-proxy-setup/)** — راه‌اندازی SOCKS5 با SSH، Dante یا Docker
- **[آموزش WireGuard VPN](https://www.samnet.dev/learn/cheatsheets/wireguard-setup/)** — راه‌اندازی وی‌پی‌ان با SamNet-WG
- **[آموزش پنل 3X-UI](https://www.samnet.dev/learn/networking/xui-setup/?lang=fa)** — تنظیم VLESS، VMess، Reality، Trojan و CDN
- **[آموزش Cloudflare](https://www.samnet.dev/learn/networking/cloudflare-setup/)** — پنهان کردن آی‌پی سرور با CDN
- **[تست نشتی VPN](https://www.samnet.dev/tools/vpn-leak-test/)** — بررسی مخفی بودن آی‌پی واقعی

---

## مشارکت

مشکلات و pull request در گیت‌هاب:
https://github.com/SamNet-dev/paqctl

---

## قدردانی

- [paqet](https://github.com/hanselime/paqet) - پروکسی مبتنی بر KCP با SOCKS5 داخلی (سورس اصلی)
- [GFW-knocker](https://github.com/GFW-knocker/gfw_resist_tcp_proxy) - تکنیک TCP نقض‌شده
- [aioquic](https://github.com/aiortc/aioquic) - پیاده‌سازی QUIC
- [scapy](https://scapy.net/) - کتابخانه دستکاری بسته
- [kcptun](https://github.com/xtaci/kcptun) - الهام‌بخش پروتکل KCP

---

## حمایت مالی

اگر این پروژه برایتان مفید بوده و می‌خواهید از توسعه آن حمایت کنید، می‌توانید از اینجا کمک کنید:

**[samnet.dev/donate](https://www.samnet.dev/donate/)**
