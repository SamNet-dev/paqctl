#!/bin/bash
#
# ╔═══════════════════════════════════════════════════════════════════╗
# ║      PAQCTL - Paqet Manager v1.1.1                                ║
# ║                                                                   ║
# ║  One-click setup for Paqet raw-socket proxy                       ║
# ║                                                                   ║
# ║  * Installs paqet binary + libpcap                                ║
# ║  * Auto-detects network config                                    ║
# ║  * Configures server or client mode                               ║
# ║  * Manages iptables rules                                         ║
# ║  * Auto-start on boot via systemd/OpenRC/SysVinit                 ║
# ║  * Easy management via CLI or interactive menu                    ║
# ║                                                                   ║
# ║  Paqet: https://github.com/SamNet-dev/paqctl                       ║
# ╚═══════════════════════════════════════════════════════════════════╝
#
# Usage:
# curl -sL https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh | sudo bash
#
# Or: wget paqctl.sh && sudo bash paqctl.sh
#

# Require bash
if [ -z "$BASH_VERSION" ]; then
    echo "Error: This script requires bash. Please run with: bash $0"
    exit 1
fi

set -eo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

# This installer only prepares the system and writes the management script (/usr/local/bin/paqctl).
# The setup questions, downloads and services are in the management script below.
VERSION="1.1.1"

INSTALL_DIR="${INSTALL_DIR:-/opt/paqctl}"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

#═══════════════════════════════════════════════════════════════════════
# Utility Functions
#═══════════════════════════════════════════════════════════════════════

print_header() {
    echo -e "${CYAN}"
    echo "╔════════════════════════════════════════════════════════════════╗"
    echo "║                  PAQCTL - Paqet Manager v${VERSION}                 ║"
    echo "║        Raw-socket encrypted proxy - bypass firewalls           ║"
    echo "╚════════════════════════════════════════════════════════════════╝"
    echo -e "${NC}"
}

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[✓]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[!]${NC} $1"; }
log_error()   { echo -e "${RED}[✗]${NC} $1"; }

check_root() {
    if [ "$EUID" -ne 0 ]; then
        log_error "This script must be run as root (use sudo)"
        exit 1
    fi
}

detect_os() {
    OS="unknown"
    PKG_MANAGER="unknown"
    local _like=""

    if [ -f /etc/os-release ]; then
        # In a subshell, because the file also sets VERSION and NAME
        OS=$(. /etc/os-release && echo "${ID:-unknown}")
        _like=$(. /etc/os-release && echo "${ID_LIKE:-}")
    fi

    case " $OS $_like " in
        *" debian "*|*" ubuntu "*)               PKG_MANAGER="apt" ;;
        *" rhel "*|*" fedora "*|*" centos "*|*" amzn "*) PKG_MANAGER="dnf" ;;
        *" arch "*)                              PKG_MANAGER="pacman" ;;
        *" suse "*|*" opensuse "*|*" sles "*)    PKG_MANAGER="zypper" ;;
        *" alpine "*)                            PKG_MANAGER="apk" ;;
    esac
    # Unknown name, or a name that does not match the tools
    local _cmd="$PKG_MANAGER" _pm
    [ "$_cmd" = "apt" ] && _cmd="apt-get"
    if ! command -v "$_cmd" &>/dev/null; then
        PKG_MANAGER="unknown"
        for _pm in apt-get dnf yum pacman zypper apk; do
            if command -v "$_pm" &>/dev/null; then
                PKG_MANAGER="${_pm%-get}"
                break
            fi
        done
    fi

    log_info "Detected: $OS, Package manager: $PKG_MANAGER"
}

install_package() {
    local package="$1"
    log_info "Installing $package..."

    local _ok=true
    case "$PKG_MANAGER" in
        apt)
            if [ -z "${_APT_UPDATED:-}" ]; then
                apt-get update -q 2>/dev/null || log_warn "apt-get update failed, attempting install anyway..."
                _APT_UPDATED=1
            fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$package" < /dev/null || _ok=false
            ;;
        dnf)    dnf install -y -q "$package" < /dev/null || _ok=false ;;
        yum)    yum install -y -q "$package" < /dev/null || _ok=false ;;
        pacman) pacman -Sy --needed --noconfirm "$package" < /dev/null || _ok=false ;;
        zypper) zypper --non-interactive install "$package" < /dev/null || _ok=false ;;
        apk)    apk add --no-cache "$package" < /dev/null || _ok=false ;;
        *)
            log_warn "Unknown package manager. Please install $package manually."
            return 1
            ;;
    esac
    if [ "$_ok" = false ]; then
        log_error "Failed to install $package"
        return 1
    fi
    log_success "$package installed successfully"
}

# _need command default-package [package-manager=package ...]
_need() {
    local _cmd="$1" _pkg="$2" _alt
    shift 2
    command -v "$_cmd" &>/dev/null && return 0
    for _alt in "$@"; do
        [ "${_alt%%=*}" = "$PKG_MANAGER" ] && _pkg="${_alt#*=}"
    done
    install_package "$_pkg" || log_warn "Could not install $_pkg automatically"
}

check_dependencies() {
    _need curl curl
    _need tar tar
    _need gzip gzip
    _need ip iproute2 dnf=iproute yum=iproute
    _need ss iproute2 dnf=iproute yum=iproute
    _need tc iproute2 dnf=iproute-tc yum=iproute-tc
    _need pgrep procps dnf=procps-ng yum=procps-ng pacman=procps-ng
    _need openssl openssl
    _need clear ncurses apt=ncurses-bin dnf=ncurses yum=ncurses zypper=ncurses-utils

    # Firewall rules: use firewalld if active, otherwise iptables
    if command -v firewall-cmd &>/dev/null && [ "$(firewall-cmd --state 2>/dev/null)" = "running" ]; then
        log_info "firewalld detected - will use firewall-cmd for rules"
    else
        _need iptables iptables dnf=iptables-nft
        _need iptables iptables
    fi

    # Current paqet builds contain libpcap, older ones (rollback) need the library
    install_libpcap || log_warn "libpcap could not be installed. Older paqet versions need it."

    local _cmd _missing=""
    for _cmd in curl tar gzip ip pgrep; do
        command -v "$_cmd" &>/dev/null || _missing="$_missing $_cmd"
    done
    if [ -n "$_missing" ]; then
        log_error "Missing programs:$_missing. Install them and run this installer again."
        exit 1
    fi
}

_have_libpcap() {
    ldconfig -p 2>/dev/null | grep 'libpcap\.so' >/dev/null && return 0
    # BusyBox and musl systems have no ldconfig cache
    ls /usr/lib/libpcap.so.* /lib/libpcap.so.* &>/dev/null
}

install_libpcap() {
    log_info "Checking for libpcap..."
    if _have_libpcap; then
        log_success "libpcap already installed"
        return 0
    fi

    case "$PKG_MANAGER" in
        apt) install_package libpcap0.8 || return 1 ;;
        dnf|yum|pacman|apk) install_package libpcap || return 1 ;;
        zypper) install_package libpcap1 || return 1 ;;
        *) return 1 ;;
    esac
    ldconfig 2>/dev/null || true
}

#═══════════════════════════════════════════════════════════════════════
# Management Script
#═══════════════════════════════════════════════════════════════════════

create_management_script() {
    mkdir -p "$INSTALL_DIR/bin" "$INSTALL_DIR/backups" || { log_error "Failed to create $INSTALL_DIR"; return 1; }
    chmod 700 "$INSTALL_DIR/backups" 2>/dev/null || true
    local tmp_script
    tmp_script=$(mktemp "$INSTALL_DIR/paqctl.XXXXXXXX") || { log_error "Failed to create temp file"; return 1; }
    cat > "$tmp_script" << 'MANAGEMENT'
#!/bin/bash
#
# paqctl - Paqet Manager
# https://github.com/SamNet-dev/paqctl
#

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

VERSION="1.1.1"

# Pinned versions for stability (update these after testing new releases).
# paqet releases are not compatible with each other: server and clients need the same one.
PAQET_VERSION_PINNED="v1.0.0-alpha.21"
XRAY_VERSION_PINNED="v26.2.4"

INSTALL_DIR="REPLACE_ME_INSTALL_DIR"
BACKUP_DIR="$INSTALL_DIR/backups"
PAQET_REPO="hanselime/paqet"
GFK_REPO="SamNet-dev/paqctl"
GFK_BRANCH="main"
GFK_RAW_URL="https://raw.githubusercontent.com/${GFK_REPO}/${GFK_BRANCH}/gfk"
GFK_DIR="$INSTALL_DIR/gfk"
_BACKUP_FILES="config.yaml settings.conf gfk/parameters.py gfk/cert.pem gfk/key.pem"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

# Input validation helpers
_validate_port() { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$1" -le 65535 ]; }
_validate_ip() {
    [[ "$1" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || return 1
    local IFS='.'; set -- $1
    [ "$1" -le 255 ] && [ "$2" -le 255 ] && [ "$3" -le 255 ] && [ "$4" -le 255 ]
}
_validate_mac() { [[ "$1" =~ ^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$ ]]; }
_validate_iface() { [[ "$1" =~ ^[a-zA-Z0-9._-]+$ ]] && [ ${#1} -le 64 ]; }
_validate_secret() { [[ "$1" =~ ^[A-Za-z0-9._~+/=@:,#%^*-]+$ ]] && [ ${#1} -le 256 ]; }
_validate_hostport() {
    [[ "$1" =~ ^([0-9A-Za-z._-]+|\[[0-9a-fA-F:]+\]):([0-9]+)$ ]] && _validate_port "${BASH_REMATCH[2]}"
}
_validate_mappings() {
    local _pair _seen=","
    [[ "$1" =~ ^[0-9]+:[0-9]+(,[0-9]+:[0-9]+)*$ ]] || return 1
    for _pair in ${1//,/ }; do
        _validate_port "${_pair%%:*}" && _validate_port "${_pair##*:}" || return 1
        # Each local port can only lead to one target
        [[ "$_seen" == *",${_pair%%:*},"* ]] && return 1
        _seen="${_seen}${_pair%%:*},"
    done
}
# The tunnel only accepts incoming packets that carry both ACK and PSH
_validate_gfk_flags() { [[ "$1" =~ ^[FSRPAUEC]+$ ]] && [[ "$1" == *A* ]] && [[ "$1" == *P* ]]; }
# Which backends are installed, and how services run on this system
_paqet_installed() { [ -f "$INSTALL_DIR/bin/paqet" ]; }
_gfk_installed() {
    if [ "$ROLE" = "server" ]; then [ -f "$GFK_DIR/quic_server.py" ]; else [ -f "$GFK_DIR/quic_client.py" ]; fi
}
_both_installed() { _paqet_installed && _gfk_installed; }
_use_systemd() { command -v systemctl &>/dev/null && [ -d /run/systemd/system ]; }
# True when this process was started by the paqctl service itself (it must not call the service manager again)
_in_service() { [ -n "${PAQCTL_IN_SERVICE:-}" ] || grep -qs '/paqctl\.service' /proc/self/cgroup; }
# A terminal is needed to ask questions
_has_tty() { { : < /dev/tty; } 2>/dev/null; }
_is_private_ip() { [[ "$1" =~ ^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]]; }
# Address clients must use. Cloud servers often only have a private address on the interface.
_public_ip() {
    local _ip="$1" _pub
    if [ -z "$_ip" ] || _is_private_ip "$_ip"; then
        _pub=$(curl -s --max-time 5 https://api.ipify.org 2>/dev/null || true)
        _validate_ip "$_pub" && _ip="$_pub"
    fi
    printf '%s' "$_ip"
}
# Local port of the GFK SOCKS5 mapping on the client
_gfk_socks_port() {
    local _m="${GFK_PORT_MAPPINGS:-14000:443}"
    printf '%s' "${GFK_SOCKS_VIO_PORT:-${_m%%:*}}"
}
_yaml_value() {
    sed -n "s/^[[:space:]]*$1:[[:space:]]*\"\{0,1\}\([^\"]*\)\"\{0,1\}[[:space:]]*\$/\1/p" "$INSTALL_DIR/config.yaml" 2>/dev/null | head -1
}
# Network auto-detection
detect_network() {
    log_info "Auto-detecting network configuration..."
    DETECTED_IFACE=""; DETECTED_IP=""; DETECTED_GATEWAY=""; DETECTED_GW_MAC=""

    # Formats: "default via 192.168.1.1 dev eth0", "default nhid 7 via 192.168.1.1 dev eth0",
    # "default via inet6 fe80::1 dev eth0" and "default dev venet0 scope link" (OpenVZ, no gateway)
    local _route _src
    _route=$(ip -4 route show default 2>/dev/null | awk '/ dev /{print; exit}' || true)
    DETECTED_IFACE=$(echo "$_route" | awk '{for (i=1; i<NF; i++) if ($i=="dev") {print $(i+1); exit}}')
    DETECTED_GATEWAY=$(echo "$_route" | awk '{for (i=1; i<NF; i++) if ($i=="via") {print ($(i+1)=="inet6" ? $(i+2) : $(i+1)); exit}}')

    # Validate detected interface exists
    if [ -n "$DETECTED_IFACE" ] && ! ip link show "$DETECTED_IFACE" &>/dev/null; then
        DETECTED_IFACE=""
    fi
    if [ -z "$DETECTED_IFACE" ]; then
        DETECTED_IFACE=$(ip -o link show 2>/dev/null | awk -F': ' '{sub(/@.*/,"",$2); gsub(/ /,"",$2); print $2}' | { grep -vE '^(lo|docker[0-9]|br-|veth|virbr|tun|tap|wg)' || true; } | head -1 || true)
    fi

    # Local IP: the source address of the default route, then the first address of the interface
    _src=$(ip -4 route get 1.1.1.1 2>/dev/null | awk -v dev="$DETECTED_IFACE" '{for (i=1; i<NF; i++) {if ($i=="dev") d=$(i+1); if ($i=="src") s=$(i+1)}} END {if (d==dev) print s}' || true)
    if _validate_ip "$_src"; then
        DETECTED_IP="$_src"
    elif [ -n "$DETECTED_IFACE" ]; then
        DETECTED_IP=$(ip -4 addr show dev "$DETECTED_IFACE" 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}' || true)
    fi
    if [ -z "$DETECTED_IP" ]; then
        DETECTED_IP=$(ip -4 addr show scope global 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}' || true)
    fi

    # Gateway MAC
    if [ -n "$DETECTED_GATEWAY" ]; then
        DETECTED_GW_MAC=$(ip neigh show "$DETECTED_GATEWAY" 2>/dev/null | awk '{for (i=1; i<NF; i++) if ($i=="lladdr") {print $(i+1); exit}}' || true)
        if [ -z "$DETECTED_GW_MAC" ]; then
            ping -c 1 -W 2 "$DETECTED_GATEWAY" &>/dev/null || true
            sleep 1
            DETECTED_GW_MAC=$(ip neigh show "$DETECTED_GATEWAY" 2>/dev/null | awk '{for (i=1; i<NF; i++) if ($i=="lladdr") {print $(i+1); exit}}' || true)
        fi
        if [ -z "$DETECTED_GW_MAC" ] && command -v arp &>/dev/null; then
            DETECTED_GW_MAC=$(arp -n "$DETECTED_GATEWAY" 2>/dev/null | { grep -oE '([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}' || true; } | head -1 || true)
        fi
    fi

    log_info "Interface: ${DETECTED_IFACE:-unknown}"
    log_info "Local IP:  ${DETECTED_IP:-unknown}"
    log_info "Gateway:   ${DETECTED_GATEWAY:-unknown}"
    log_info "GW MAC:    ${DETECTED_GW_MAC:-unknown}"
}

_load_settings() {
    [ -f "$INSTALL_DIR/settings.conf" ] || return 0
    # Safe settings loading without eval - uses case statement
    while IFS='=' read -r key value; do
        [[ "$key" =~ ^[A-Z_][A-Z_0-9]*$ ]] || continue
        value="${value#\"}"; value="${value%\"}"
        # Skip values with dangerous shell characters
        [[ "$value" =~ [\`\$\(] ]] && continue
        case "$key" in
            BACKEND) BACKEND="$value" ;;
            ROLE) ROLE="$value" ;;
            PAQET_VERSION) PAQET_VERSION="$value" ;;
            PAQCTL_VERSION) PAQCTL_VERSION="$value" ;;
            LISTEN_PORT) [[ "$value" =~ ^[0-9]*$ ]] && LISTEN_PORT="$value" ;;
            SOCKS_PORT) [[ "$value" =~ ^[0-9]*$ ]] && SOCKS_PORT="$value" ;;
            INTERFACE) INTERFACE="$value" ;;
            LOCAL_IP) LOCAL_IP="$value" ;;
            GATEWAY_MAC) GATEWAY_MAC="$value" ;;
            ENCRYPTION_KEY) ENCRYPTION_KEY="$value" ;;
            PAQET_TCP_LOCAL_FLAG) [[ "$value" =~ ^[FSRPAUEC]+(,[FSRPAUEC]+)*$ ]] && PAQET_TCP_LOCAL_FLAG="$value" ;;
            PAQET_TCP_REMOTE_FLAG) [[ "$value" =~ ^[FSRPAUEC]+(,[FSRPAUEC]+)*$ ]] && PAQET_TCP_REMOTE_FLAG="$value" ;;
            REMOTE_SERVER) REMOTE_SERVER="$value" ;;
            GFK_VIO_PORT) [[ "$value" =~ ^[0-9]*$ ]] && GFK_VIO_PORT="$value" ;;
            GFK_VIO_CLIENT_PORT) [[ "$value" =~ ^[0-9]*$ ]] && GFK_VIO_CLIENT_PORT="$value" ;;
            GFK_QUIC_PORT) [[ "$value" =~ ^[0-9]*$ ]] && GFK_QUIC_PORT="$value" ;;
            GFK_QUIC_CLIENT_PORT) [[ "$value" =~ ^[0-9]*$ ]] && GFK_QUIC_CLIENT_PORT="$value" ;;
            GFK_AUTH_CODE) GFK_AUTH_CODE="$value" ;;
            GFK_PORT_MAPPINGS) GFK_PORT_MAPPINGS="$value" ;;
            GFK_SOCKS_PORT) [[ "$value" =~ ^[0-9]*$ ]] && GFK_SOCKS_PORT="$value" ;;
            GFK_SOCKS_VIO_PORT) [[ "$value" =~ ^[0-9]*$ ]] && GFK_SOCKS_VIO_PORT="$value" ;;
            XRAY_PANEL_DETECTED) XRAY_PANEL_DETECTED="$value" ;;
            MICROSOCKS_PORT) [[ "$value" =~ ^[0-9]*$ ]] && MICROSOCKS_PORT="$value" ;;
            GFK_SERVER_IP) GFK_SERVER_IP="$value" ;;
            GFK_TCP_FLAGS) [[ "$value" =~ ^[FSRPAUEC]+$ ]] && GFK_TCP_FLAGS="$value" ;;
            TELEGRAM_BOT_TOKEN) TELEGRAM_BOT_TOKEN="$value" ;;
            TELEGRAM_CHAT_ID) TELEGRAM_CHAT_ID="$value" ;;
            TELEGRAM_INTERVAL) [[ "$value" =~ ^[0-9]+$ ]] && TELEGRAM_INTERVAL="$((10#$value))" ;;
            TELEGRAM_ENABLED) TELEGRAM_ENABLED="$value" ;;
            TELEGRAM_ALERTS_ENABLED) TELEGRAM_ALERTS_ENABLED="$value" ;;
            TELEGRAM_DAILY_SUMMARY) TELEGRAM_DAILY_SUMMARY="$value" ;;
            TELEGRAM_WEEKLY_SUMMARY) TELEGRAM_WEEKLY_SUMMARY="$value" ;;
            TELEGRAM_SERVER_LABEL) TELEGRAM_SERVER_LABEL="$value" ;;
            TELEGRAM_START_HOUR) [[ "$value" =~ ^[0-9]+$ ]] && TELEGRAM_START_HOUR="$((10#$value))" ;;
            ROUTING_MODE) ROUTING_MODE="$value" ;;
            FORWARD_PORT) [[ "$value" =~ ^[0-9]+$ ]] && FORWARD_PORT="$value" ;;
            FORWARD_TARGET) FORWARD_TARGET="$value" ;;
            KCP_PROFILE) KCP_PROFILE="$value" ;;
            KCP_CONN) [[ "$value" =~ ^[0-9]+$ ]] && KCP_CONN="$value" ;;
            KCP_MTU) [[ "$value" =~ ^[0-9]+$ ]] && KCP_MTU="$value" ;;
            KCP_SNDWND) [[ "$value" =~ ^[0-9]+$ ]] && KCP_SNDWND="$value" ;;
            KCP_RCVWND) [[ "$value" =~ ^[0-9]+$ ]] && KCP_RCVWND="$value" ;;
            KCP_NODELAY) [[ "$value" =~ ^[0-9]+$ ]] && KCP_NODELAY="$value" ;;
            KCP_INTERVAL) [[ "$value" =~ ^[0-9]+$ ]] && KCP_INTERVAL="$value" ;;
            KCP_RESEND) [[ "$value" =~ ^[0-9]+$ ]] && KCP_RESEND="$value" ;;
            KCP_NOCONGESTION) [[ "$value" =~ ^[0-9]+$ ]] && KCP_NOCONGESTION="$value" ;;
            KCP_SOCKBUF) [[ "$value" =~ ^[0-9]+$ ]] && KCP_SOCKBUF="$value" ;;
            KCP_SMUXBUF) [[ "$value" =~ ^[0-9]+$ ]] && KCP_SMUXBUF="$value" ;;
            TURBO_ENABLED) TURBO_ENABLED="$value" ;;
            WATCHDOG_ENABLED) WATCHDOG_ENABLED="$value" ;;
        esac
    done < <(grep '^[A-Z_][A-Z_0-9]*=' "$INSTALL_DIR/settings.conf")
    # The key in config.yaml is the one paqet really uses
    local _key
    _key=$(_yaml_value key)
    [ -n "$_key" ] && ENCRYPTION_KEY="$_key"
    return 0
}

# Load settings
_load_settings
ROLE=${ROLE:-server}
PAQET_VERSION=${PAQET_VERSION:-unknown}
LISTEN_PORT=${LISTEN_PORT:-8443}
SOCKS_PORT=${SOCKS_PORT:-1080}
INTERFACE=${INTERFACE:-eth0}
LOCAL_IP=${LOCAL_IP:-}
GATEWAY_MAC=${GATEWAY_MAC:-}
ENCRYPTION_KEY=${ENCRYPTION_KEY:-}
REMOTE_SERVER=${REMOTE_SERVER:-}
TELEGRAM_BOT_TOKEN=${TELEGRAM_BOT_TOKEN:-}
TELEGRAM_CHAT_ID=${TELEGRAM_CHAT_ID:-}
TELEGRAM_INTERVAL=${TELEGRAM_INTERVAL:-6}
TELEGRAM_ENABLED=${TELEGRAM_ENABLED:-false}
TELEGRAM_ALERTS_ENABLED=${TELEGRAM_ALERTS_ENABLED:-true}
TELEGRAM_DAILY_SUMMARY=${TELEGRAM_DAILY_SUMMARY:-true}
TELEGRAM_WEEKLY_SUMMARY=${TELEGRAM_WEEKLY_SUMMARY:-true}
TELEGRAM_SERVER_LABEL=${TELEGRAM_SERVER_LABEL:-}
TELEGRAM_START_HOUR=${TELEGRAM_START_HOUR:-0}
BACKEND=${BACKEND:-paqet}
GFK_VIO_PORT=${GFK_VIO_PORT:-}
GFK_QUIC_PORT=${GFK_QUIC_PORT:-}
GFK_AUTH_CODE=${GFK_AUTH_CODE:-}
GFK_PORT_MAPPINGS=${GFK_PORT_MAPPINGS:-}
GFK_SOCKS_PORT=${GFK_SOCKS_PORT:-}
GFK_SOCKS_VIO_PORT=${GFK_SOCKS_VIO_PORT:-}
XRAY_PANEL_DETECTED=${XRAY_PANEL_DETECTED:-false}
MICROSOCKS_PORT=${MICROSOCKS_PORT:-}
GFK_SERVER_IP=${GFK_SERVER_IP:-}
GFK_TCP_FLAGS=${GFK_TCP_FLAGS:-AP}
ROUTING_MODE=${ROUTING_MODE:-socks5}
TURBO_ENABLED=${TURBO_ENABLED:-false}
WATCHDOG_ENABLED=${WATCHDOG_ENABLED:-false}

# Ensure root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Error: This command must be run as root (use sudo paqctl)${NC}"
    exit 1
fi

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[✓]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[!]${NC} $1"; }
log_error()   { echo -e "${RED}[✗]${NC} $1"; }

_validate_version_tag() {
    # Strict validation: only allow vX.Y.Z or X.Y.Z format with optional -suffix
    [[ "$1" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9._-]+)?$ ]]
}

# Safe sed: escape replacement string to prevent metachar injection
_sed_escape() { printf '%s\n' "$1" | sed 's/[&/\]/\\&/g'; }
_safe_update_setting() {
    local key="$1" value="$2" file="$3"
    value=$(printf '%s' "$value" | tr -d '"$`\\\n\r')
    [ ! -f "$file" ] && (umask 077; touch "$file") 2>/dev/null
    if grep -q "^${key}=" "$file" 2>/dev/null; then
        local escaped_value
        escaped_value=$(_sed_escape "$value")
        if (umask 077; sed "s/^${key}=.*/${key}=\"${escaped_value}\"/" "$file" > "$file.tmp") 2>/dev/null && [ -s "$file.tmp" ]; then
            mv "$file.tmp" "$file"
        else
            rm -f "$file.tmp"
        fi
    else
        echo "${key}=\"${value}\"" >> "$file" 2>/dev/null || true
    fi
    chmod 600 "$file" 2>/dev/null || true
}

print_header() {
    echo -e "${CYAN}"
    echo "╔════════════════════════════════════════════════════════════════╗"
    echo "║                  PAQCTL - Paqet Manager v${VERSION}                   ║"
    echo "║        Raw-socket encrypted proxy - bypass firewalls           ║"
    echo "╚════════════════════════════════════════════════════════════════╝"
    echo -e "${NC}"
}

#═══════════════════════════════════════════════════════════════════════
# Settings Save (management script)
#═══════════════════════════════════════════════════════════════════════

save_settings() {
    # Values are data, never shell code: drop quotes, $, backtick, backslash, ( and control characters
    _clean() { printf '%s' "${1:-}" | tr -d '"$`\\(\000-\037'; }
    local _tmp
    _tmp=$(mktemp "$INSTALL_DIR/settings.conf.XXXXXXXX") || { log_error "Failed to create temp file"; return 1; }
    # A full disk must not replace the settings with an empty file
    if ! cat > "$_tmp" << SEOF || ! grep -q '^WATCHDOG_ENABLED=' "$_tmp" 2>/dev/null
BACKEND="${BACKEND:-paqet}"
ROLE="${ROLE}"
PAQET_VERSION="${PAQET_VERSION:-unknown}"
PAQCTL_VERSION="${VERSION}"
LISTEN_PORT="${LISTEN_PORT:-}"
SOCKS_PORT="${SOCKS_PORT:-}"
INTERFACE="$(_clean "$INTERFACE")"
LOCAL_IP="$(_clean "$LOCAL_IP")"
GATEWAY_MAC="$(_clean "$GATEWAY_MAC")"
ENCRYPTION_KEY="$(_clean "$ENCRYPTION_KEY")"
PAQET_TCP_LOCAL_FLAG="${PAQET_TCP_LOCAL_FLAG:-PA}"
PAQET_TCP_REMOTE_FLAG="${PAQET_TCP_REMOTE_FLAG:-PA}"
REMOTE_SERVER="$(_clean "$REMOTE_SERVER")"
GFK_VIO_PORT="${GFK_VIO_PORT:-}"
GFK_VIO_CLIENT_PORT="${GFK_VIO_CLIENT_PORT:-}"
GFK_QUIC_PORT="${GFK_QUIC_PORT:-}"
GFK_QUIC_CLIENT_PORT="${GFK_QUIC_CLIENT_PORT:-}"
GFK_AUTH_CODE="$(_clean "$GFK_AUTH_CODE")"
GFK_PORT_MAPPINGS="$(_clean "$GFK_PORT_MAPPINGS")"
GFK_SOCKS_PORT="${GFK_SOCKS_PORT:-}"
GFK_SOCKS_VIO_PORT="${GFK_SOCKS_VIO_PORT:-}"
XRAY_PANEL_DETECTED="${XRAY_PANEL_DETECTED:-false}"
MICROSOCKS_PORT="${MICROSOCKS_PORT:-}"
GFK_SERVER_IP="$(_clean "$GFK_SERVER_IP")"
GFK_TCP_FLAGS="${GFK_TCP_FLAGS:-AP}"
TELEGRAM_BOT_TOKEN="$(_clean "$TELEGRAM_BOT_TOKEN")"
TELEGRAM_CHAT_ID="$(_clean "$TELEGRAM_CHAT_ID")"
TELEGRAM_INTERVAL=${TELEGRAM_INTERVAL:-6}
TELEGRAM_ENABLED=${TELEGRAM_ENABLED:-false}
TELEGRAM_ALERTS_ENABLED=${TELEGRAM_ALERTS_ENABLED:-true}
TELEGRAM_DAILY_SUMMARY=${TELEGRAM_DAILY_SUMMARY:-true}
TELEGRAM_WEEKLY_SUMMARY=${TELEGRAM_WEEKLY_SUMMARY:-true}
TELEGRAM_SERVER_LABEL="$(_clean "$TELEGRAM_SERVER_LABEL")"
TELEGRAM_START_HOUR=${TELEGRAM_START_HOUR:-0}
ROUTING_MODE="${ROUTING_MODE:-socks5}"
FORWARD_PORT="${FORWARD_PORT:-14000}"
FORWARD_TARGET="$(_clean "${FORWARD_TARGET:-127.0.0.1:80}")"
KCP_PROFILE="${KCP_PROFILE:-standard}"
KCP_CONN="${KCP_CONN:-2}"
KCP_MTU="${KCP_MTU:-1200}"
KCP_SNDWND="${KCP_SNDWND:-1024}"
KCP_RCVWND="${KCP_RCVWND:-1024}"
KCP_NODELAY="${KCP_NODELAY:-0}"
KCP_INTERVAL="${KCP_INTERVAL:-20}"
KCP_RESEND="${KCP_RESEND:-2}"
KCP_NOCONGESTION="${KCP_NOCONGESTION:-0}"
KCP_SOCKBUF="${KCP_SOCKBUF:-4194304}"
KCP_SMUXBUF="${KCP_SMUXBUF:-4194304}"
TURBO_ENABLED="${TURBO_ENABLED:-false}"
WATCHDOG_ENABLED="${WATCHDOG_ENABLED:-false}"
SEOF
    then
        log_error "Failed to save settings (is the disk full?). The old settings are unchanged."
        rm -f "$_tmp"
        return 1
    fi
    chmod 600 "$_tmp" 2>/dev/null
    if ! mv "$_tmp" "$INSTALL_DIR/settings.conf"; then
        log_error "Failed to save settings"
        rm -f "$_tmp"
        return 1
    fi
}

#═══════════════════════════════════════════════════════════════════════
# Architecture Detection & Paqet Download (management script)
#═══════════════════════════════════════════════════════════════════════

detect_arch() {
    local arch
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64) echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        armv7l|armv7|armhf) echo "arm32" ;;
        mips64el|mips64le) echo "mips64le" ;;
        mips64) echo "mips64" ;;
        mipsel|mipsle) echo "mipsle" ;;
        mips) echo "mips" ;;
        *)
            log_error "Unsupported architecture: $arch" >&2
            return 1
            ;;
    esac
}

download_paqet() {
    local version="$1"
    local arch
    arch=$(detect_arch) || return 1
    local os_name="linux"
    local ext="tar.gz"
    local filename="paqet-${os_name}-${arch}-${version}.${ext}"
    local url="https://github.com/${PAQET_REPO}/releases/download/${version}/${filename}"

    log_info "Downloading paqet ${version} for ${os_name}/${arch}..."

    mkdir -p "$INSTALL_DIR/bin" || { log_error "Failed to create directory"; return 1; }
    local tmp_file
    tmp_file=$(mktemp "/tmp/paqet-download-XXXXXXXX") || { log_error "Failed to create temp file"; return 1; }

    # Try curl first, fallback to wget
    local download_ok=false
    if curl -sL --max-time 180 --retry 3 --retry-delay 5 --fail -o "$tmp_file" "$url" 2>/dev/null; then
        download_ok=true
    elif command -v wget &>/dev/null; then
        log_info "curl failed, trying wget..."
        rm -f "$tmp_file"
        if wget -q --timeout=180 --tries=3 -O "$tmp_file" "$url" 2>/dev/null; then
            download_ok=true
        fi
    fi

    if [ "$download_ok" != "true" ]; then
        log_error "Failed to download: $url"
        log_error "Try manual download: wget '$url' and place binary in $INSTALL_DIR/bin/"
        rm -f "$tmp_file"
        return 1
    fi

    # Validate download
    local fsize
    fsize=$(stat -c%s "$tmp_file" 2>/dev/null || stat -f%z "$tmp_file" 2>/dev/null || wc -c < "$tmp_file" 2>/dev/null || echo 0)
    if [ "$fsize" -lt 1000 ]; then
        log_error "Downloaded file is too small ($fsize bytes)"
        rm -f "$tmp_file"
        return 1
    fi

    # Extract
    log_info "Extracting..."
    local tmp_extract
    tmp_extract=$(mktemp -d "/tmp/paqet-extract-XXXXXXXX") || { log_error "Failed to create temp dir"; return 1; }
    if ! tar -xzf "$tmp_file" -C "$tmp_extract" 2>/dev/null; then
        log_error "Failed to extract archive"
        rm -f "$tmp_file"; rm -rf "$tmp_extract"
        return 1
    fi

    # Find the binary
    local binary_name="paqet_${os_name}_${arch}"
    local found_binary=""
    found_binary=$(find "$tmp_extract" -name "$binary_name" -type f 2>/dev/null | head -1)
    [ -z "$found_binary" ] && found_binary=$(find "$tmp_extract" -name "paqet*" -type f -executable 2>/dev/null | head -1)
    [ -z "$found_binary" ] && found_binary=$(find "$tmp_extract" -name "paqet*" -type f 2>/dev/null | head -1)

    if [ -z "$found_binary" ]; then
        log_error "Could not find paqet binary in archive"
        rm -f "$tmp_file"; rm -rf "$tmp_extract"
        return 1
    fi

    # A running paqet keeps the old file open, so remove it first ("Text file busy")
    rm -f "$INSTALL_DIR/bin/paqet"
    if ! cp "$found_binary" "$INSTALL_DIR/bin/paqet"; then
        log_error "Failed to copy paqet binary"
        rm -f "$tmp_file"; rm -rf "$tmp_extract"
        return 1
    fi
    chmod +x "$INSTALL_DIR/bin/paqet" || { log_error "Failed to make paqet executable"; return 1; }

    rm -f "$tmp_file"; rm -rf "$tmp_extract"

    if "$INSTALL_DIR/bin/paqet" version &>/dev/null; then
        log_success "paqet ${version} installed successfully"
    else
        log_warn "paqet installed but version check failed (may need libpcap)"
    fi
}

#═══════════════════════════════════════════════════════════════════════
# GFK Helper Functions (management script)
#═══════════════════════════════════════════════════════════════════════

_toggle_autostart() {
    local _on="$1"
    if _use_systemd; then
        if [ -z "$_on" ]; then
            if systemctl is-enabled paqctl.service &>/dev/null; then _on=disable; else _on=enable; fi
        fi
        systemctl "$_on" paqctl.service 2>/dev/null || { log_error "Could not change auto-start"; return 1; }
    elif command -v rc-update &>/dev/null; then
        if [ -z "$_on" ]; then
            if rc-update show default 2>/dev/null | grep -q paqctl; then _on=disable; else _on=enable; fi
        fi
        if [ "$_on" = enable ]; then rc-update add paqctl default &>/dev/null; else rc-update del paqctl default &>/dev/null; fi
    else
        log_warn "Auto-start can only be changed with systemd or OpenRC."
        return 1
    fi
    if [ "$_on" = enable ]; then log_success "Auto-start on boot ENABLED"; else log_info "Auto-start on boot DISABLED"; fi
}

_start_all() {
    rm -f "$INSTALL_DIR/.stopped-paqet" "$INSTALL_DIR/.stopped-gfk"
    if ! _both_installed; then start_paqet; return; fi
    local _rc=0
    start_paqet_backend || _rc=1
    start_gfk_backend || _rc=1
    return $_rc
}

# Install packages with the system's package manager. Prints the reason when it fails.
_pkg_install() {
    local _out
    if command -v apt-get &>/dev/null; then
        # Fresh systems have no package lists yet
        [ -z "${_APT_UPDATED:-}" ] && { apt-get update -q &>/dev/null; _APT_UPDATED=1; }
        _out=$(DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$@" 2>&1 < /dev/null) && return 0
    elif command -v dnf &>/dev/null; then _out=$(dnf install -y -q "$@" 2>&1 < /dev/null) && return 0
    elif command -v yum &>/dev/null; then _out=$(yum install -y -q "$@" 2>&1 < /dev/null) && return 0
    elif command -v apk &>/dev/null; then _out=$(apk add --no-cache "$@" 2>&1 < /dev/null) && return 0
    elif command -v pacman &>/dev/null; then _out=$(pacman -Sy --needed --noconfirm "$@" 2>&1 < /dev/null) && return 0
    elif command -v zypper &>/dev/null; then _out=$(zypper --non-interactive install "$@" 2>&1 < /dev/null) && return 0
    else _out="No supported package manager found"
    fi
    log_warn "Could not install $*: $(echo "$_out" | grep -v '^$' | tail -1)"
    return 1
}

# Newest usable Python (GFK needs 3.10 or newer)
_find_python() {
    local _py
    for _py in python3 python3.14 python3.13 python3.12 python3.11 python3.10; do
        if command -v "$_py" &>/dev/null && "$_py" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
            echo "$_py"
            return 0
        fi
    done
    return 1
}

install_python_deps() {
    log_info "Installing Python dependencies..."
    local VENV_DIR="$INSTALL_DIR/venv" _py _out
    if ! command -v python3 &>/dev/null; then
        if command -v pacman &>/dev/null; then _pkg_install python; else _pkg_install python3; fi
    fi
    if ! _py=$(_find_python); then
        # RHEL 9 and openSUSE Leap have newer versions as extra packages
        if command -v zypper &>/dev/null; then
            _pkg_install python311 &>/dev/null
        elif command -v dnf &>/dev/null; then
            _pkg_install python3.12 &>/dev/null || _pkg_install python3.11 &>/dev/null
        fi
        if ! _py=$(_find_python); then
            log_error "GFK needs Python 3.10 or newer. Found: $(python3 --version 2>&1 | head -1). Use a newer system, or the paqet backend."
            return 1
        fi
    fi

    # Use a venv (recreate it if broken or incomplete)
    if ! "$VENV_DIR/bin/python" -m pip --version &>/dev/null; then
        rm -rf "$VENV_DIR"
        if ! "$_py" -m venv "$VENV_DIR" &>/dev/null; then
            rm -rf "$VENV_DIR"
            if command -v apt-get &>/dev/null; then
                _pkg_install "python$("$_py" -c 'import sys; print("%d.%d" % sys.version_info[:2])')-venv" || _pkg_install python3-venv
            elif command -v apk &>/dev/null; then
                _pkg_install py3-pip
            elif ! command -v pacman &>/dev/null; then
                _pkg_install python3-pip
            fi
            if ! _out=$("$_py" -m venv "$VENV_DIR" 2>&1); then
                log_error "Failed to create the Python environment: $(echo "$_out" | tail -1)"
                rm -rf "$VENV_DIR"
                return 1
            fi
        fi
    fi
    "$VENV_DIR/bin/python" -m pip install --quiet --upgrade pip &>/dev/null || true
    if ! _out=$("$VENV_DIR/bin/python" -m pip install --quiet scapy aioquic 2>&1); then
        log_error "Failed to install Python packages: $(echo "$_out" | tail -1)"
        return 1
    fi
    "$VENV_DIR/bin/python" -c "import scapy; import aioquic" 2>/dev/null || { log_error "Python deps verification failed"; return 1; }
    log_success "Python dependencies OK"
}

_fetch_gfk_scripts() {
    # Prints a folder with the verified scripts. An error page or a cut-off file must never replace a working script.
    local _dir _f _src
    _dir=$(mktemp -d) || { log_error "Failed to create temp folder" >&2; return 1; }
    for _f in server/mainserver.py server/quic_server.py server/vio_server.py client/mainclient.py client/quic_client.py client/vio_client.py; do
        _src="$_dir/${_f##*/}"
        if ! curl -fsSL --max-time 60 --retry 3 "$GFK_RAW_URL/$_f" -o "$_src" || \
           ! python3 -c 'import ast,sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$_src" 2>/dev/null || [ ! -s "$_src" ]; then
            log_error "Failed to download ${_f##*/}" >&2
            rm -rf "$_dir"
            return 1
        fi
    done
    echo "$_dir"
}

download_gfk() {
    log_info "Downloading GFW-knocker scripts..."
    # Note: parameters.py is generated by generate_gfk_config(), don't download it
    mkdir -p "$GFK_DIR" || { log_error "Failed to create $GFK_DIR"; return 1; }
    local _dir
    _dir=$(_fetch_gfk_scripts) || return 1
    cp "$_dir"/*.py "$GFK_DIR/" || { rm -rf "$_dir"; return 1; }
    rm -rf "$_dir"
    chmod 600 "$GFK_DIR"/*.py
    log_success "GFW-knocker scripts downloaded"
}

generate_gfk_certs() {
    [ -s "$GFK_DIR/cert.pem" ] && [ -s "$GFK_DIR/key.pem" ] && return 0
    command -v openssl &>/dev/null || _pkg_install openssl
    command -v openssl &>/dev/null || { log_error "openssl is missing"; return 1; }
    log_info "Generating QUIC certificates..."
    if ! (umask 077; openssl req -x509 -newkey rsa:2048 -keyout "$GFK_DIR/key.pem" \
        -out "$GFK_DIR/cert.pem" -days 3650 -nodes -subj "/CN=gfk" 2>/dev/null); then
        log_error "Failed to create the QUIC certificates"
        rm -f "$GFK_DIR/key.pem" "$GFK_DIR/cert.pem"
        return 1
    fi
    log_success "QUIC certificates generated"
}

generate_gfk_config() {
    log_info "Generating GFW-knocker config..."
    local tcp_mapping="${GFK_PORT_MAPPINGS:-14000:443}" _p pair
    if ! _validate_ip "${GFK_SERVER_IP:-}"; then
        log_error "GFK server IP is missing or invalid: ${GFK_SERVER_IP:-(empty)}"
        return 1
    fi
    if ! _validate_mappings "$tcp_mapping"; then
        log_error "Invalid port mappings: $tcp_mapping (example: 14000:443,15000:2096)"
        return 1
    fi
    for _p in "${GFK_VIO_PORT:-45000}" "${GFK_VIO_CLIENT_PORT:-40000}" "${GFK_QUIC_PORT:-25000}" "${GFK_QUIC_CLIENT_PORT:-20000}"; do
        _validate_port "$_p" || { log_error "Invalid port: $_p"; return 1; }
    done
    # Python does not accept numbers with leading zeros
    local mapping_str=""
    for pair in ${tcp_mapping//,/ }; do
        mapping_str="${mapping_str:+$mapping_str, }$((10#${pair%%:*})): $((10#${pair##*:}))"
    done
    # QUIC needs packets of at least 1200 bytes
    local quic_mtu="${KCP_MTU:-1200}"
    [[ "$quic_mtu" =~ ^[0-9]{1,5}$ ]] || quic_mtu=1200
    [ "$quic_mtu" -lt 1200 ] && quic_mtu=1200
    [ "$quic_mtu" -gt 1500 ] && quic_mtu=1500
    # Escape Python strings to prevent code injection
    _esc_py() { local s="$1"; s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/}"; printf '%s' "$s"; }

    local _tmp
    _tmp=$(mktemp "$GFK_DIR/parameters.py.XXXXXXXX") || { log_error "Failed to create temp file"; return 1; }
    if ! cat > "$_tmp" << PYEOF
vps_ip = "${GFK_SERVER_IP}"
xray_server_ip_address = "127.0.0.1"
tcp_port_mapping = {${mapping_str}}
udp_port_mapping = {}
vio_tcp_server_port = $((10#${GFK_VIO_PORT:-45000}))
vio_tcp_client_port = $((10#${GFK_VIO_CLIENT_PORT:-40000}))
vio_udp_server_port = 35000
vio_udp_client_port = 30000
quic_server_port = $((10#${GFK_QUIC_PORT:-25000}))
quic_client_port = $((10#${GFK_QUIC_CLIENT_PORT:-20000}))
quic_local_ip = "127.0.0.1"
quic_idle_timeout = 86400
udp_timeout = 300
quic_mtu = ${quic_mtu}
quic_verify_cert = False
quic_max_data = 1073741824
quic_max_stream_data = 1073741824
quic_auth_code = "$(_esc_py "${GFK_AUTH_CODE:-}")"
quic_cert_filepath = ("$(_esc_py "$GFK_DIR")/cert.pem", "$(_esc_py "$GFK_DIR")/key.pem")
tcp_flags = "${GFK_TCP_FLAGS:-AP}"
PYEOF
    then
        log_error "Failed to write the GFK config"
        rm -f "$_tmp"
        return 1
    fi
    chmod 600 "$_tmp"
    mv "$_tmp" "$GFK_DIR/parameters.py" || { rm -f "$_tmp"; return 1; }
    log_success "GFW-knocker config saved"
}

create_gfk_client_wrapper() {
    local wrapper="$INSTALL_DIR/bin/gfk-client.sh"
    mkdir -p "$INSTALL_DIR/bin"
    cat > "$wrapper" << WEOF
#!/bin/bash
cd "$GFK_DIR" || exit 1
exec "$INSTALL_DIR/venv/bin/python" "$GFK_DIR/mainclient.py"
WEOF
    chmod 755 "$wrapper"
}

#═══════════════════════════════════════════════════════════════════════
# Service Control
#═══════════════════════════════════════════════════════════════════════

is_running() {
    # If both backends installed, return true if EITHER is running
    if _both_installed; then
        is_paqet_running || is_gfk_running
        return
    fi

    # Single backend mode
    if _use_systemd; then
        systemctl is-active paqctl.service &>/dev/null && return 0
    elif [ -f /run/paqctl.pid ]; then
        _pid_is_ours "$(cat /run/paqctl.pid 2>/dev/null)" && return 0
    fi
    # Also check for the process directly
    if [ "$BACKEND" = "gfw-knocker" ]; then
        is_gfk_running
    else
        is_paqet_running
    fi
}

# Check if paqet backend specifically is running
is_paqet_running() {
    pgrep -f "${INSTALL_DIR}/bin/paqet run -c ${INSTALL_DIR}/config.yaml" &>/dev/null && return 0
    return 1
}

# Check if GFK backend specifically is running
# A pid file can be stale, so make sure the process belongs to paqctl
_pid_is_ours() {
    [[ "$1" =~ ^[0-9]+$ ]] && { tr '\0' ' ' < "/proc/$1/cmdline"; } 2>/dev/null | grep -qF "$INSTALL_DIR/"
}

is_gfk_running() {
    if [ "$ROLE" = "server" ]; then
        pgrep -f "${GFK_DIR}/mainserver.py" &>/dev/null && return 0
    else
        pgrep -f "${GFK_DIR}/mainclient.py" &>/dev/null && return 0
        pgrep -f "${INSTALL_DIR}/bin/gfk-client.sh" &>/dev/null && return 0
    fi
    return 1
}

#═══════════════════════════════════════════════════════════════════════
# Paqet v1.1.0 Performance Tuning & Supercharging
#═══════════════════════════════════════════════════════════════════════

# Escape a value for use between double quotes in YAML
_escape_yaml() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
    printf '%s' "$s"
}

_apply_kcp_profile() {
    KCP_NODELAY=0; KCP_INTERVAL=20; KCP_RESEND=2; KCP_NOCONGESTION=0
    KCP_SNDWND=1024; KCP_RCVWND=1024; KCP_SOCKBUF=4194304; KCP_SMUXBUF=4194304
    case "$1" in
        highloss)  KCP_PROFILE="highloss"; KCP_CONN=4; _profile_mtu=1200 ;;
        cdntunnel) KCP_PROFILE="cdntunnel"; KCP_CONN=8; _profile_mtu=1350
                   KCP_SNDWND=2048; KCP_RCVWND=2048; KCP_SOCKBUF=8388608; KCP_SMUXBUF=8388608 ;;
        gaming)    KCP_PROFILE="gaming"; KCP_CONN=2; _profile_mtu=1200
                   KCP_SNDWND=512; KCP_RCVWND=512; KCP_NODELAY=1; KCP_INTERVAL=10; KCP_NOCONGESTION=1 ;;
        *)         KCP_PROFILE="standard"; KCP_CONN=2; _profile_mtu=1200 ;;
    esac
}

generate_paqet_yaml() {
    local target_file="$1"
    local _y_iface _y_ip _y_mac _y_key _y_server _tcp_local_flags _tcp_remote_flags _out
    if [ -z "${LOCAL_IP:-}" ] || [ -z "${GATEWAY_MAC:-}" ] || [ -z "${ENCRYPTION_KEY:-}" ]; then
        log_error "Missing network settings or key. Run: sudo paqctl config"
        return 1
    fi
    if [ "$ROLE" != "server" ] && ! _validate_hostport "${REMOTE_SERVER:-}"; then
        log_error "Server address must be IP:PORT (e.g. 1.2.3.4:8443)"
        return 1
    fi
    _y_iface=$(_escape_yaml "${INTERFACE:-eth0}")
    _y_ip=$(_escape_yaml "$LOCAL_IP")
    _y_mac=$(_escape_yaml "$GATEWAY_MAC")
    _y_key=$(_escape_yaml "$ENCRYPTION_KEY")
    _tcp_local_flags=$(echo "${PAQET_TCP_LOCAL_FLAG:-PA}" | sed 's/,/", "/g; s/.*/["&"]/')
    _tcp_remote_flags=$(echo "${PAQET_TCP_REMOTE_FLAG:-PA}" | sed 's/,/", "/g; s/.*/["&"]/')

    # paqet only reads nodelay/interval/resend/nocongestion in "manual" mode; fast3 has the low-latency values
    local _mode="fast"
    [ "${KCP_NODELAY:-0}" = "1" ] && _mode="fast3"

    local _role_section _bind_port _server_section=""
    if [ "$ROLE" = "server" ]; then
        _bind_port="${LISTEN_PORT:-8443}"
        _role_section="listen:
  addr: \":${_bind_port}\""
    else
        _bind_port=0
        _y_server=$(_escape_yaml "$REMOTE_SERVER")
        _server_section="
server:
  addr: \"${_y_server}\"
"
        if [ "${ROUTING_MODE:-socks5}" = "forward" ]; then
            _role_section="forward:
  - listen: \"0.0.0.0:${FORWARD_PORT:-14000}\"
    target: \"${FORWARD_TARGET:-127.0.0.1:80}\"
    protocol: \"tcp\"
  - listen: \"0.0.0.0:${FORWARD_PORT:-14000}\"
    target: \"${FORWARD_TARGET:-127.0.0.1:80}\"
    protocol: \"udp\""
        else
            _role_section="socks5:
  - listen: \"127.0.0.1:${SOCKS_PORT:-1080}\""
        fi
    fi

    _out=$(mktemp "${target_file}.XXXXXXXX") || { log_error "Failed to create temp file"; return 1; }
    if ! cat > "$_out" << EOF
role: "${ROLE}"

log:
  level: "info"

${_role_section}

network:
  interface: "${_y_iface}"
  ipv4:
    addr: "${_y_ip}:${_bind_port}"
    router_mac: "${_y_mac}"
  tcp:
    local_flag: ${_tcp_local_flags}
    remote_flag: ${_tcp_remote_flags}
  pcap:
    sockbuf: ${KCP_SOCKBUF:-4194304}
${_server_section}
transport:
  protocol: "kcp"
  conn: ${KCP_CONN:-2}
  kcp:
    mode: "${_mode}"
    key: "${_y_key}"
    mtu: ${KCP_MTU:-1200}
    sndwnd: ${KCP_SNDWND:-1024}
    rcvwnd: ${KCP_RCVWND:-1024}
    smuxbuf: ${KCP_SMUXBUF:-4194304}
EOF
    then
        log_error "Failed to write $target_file"
        rm -f "$_out"
        return 1
    fi
    chmod 600 "$_out" 2>/dev/null
    mv "$_out" "$target_file" || { log_error "Failed to write $target_file"; rm -f "$_out"; return 1; }
}

apply_turbo_mode() {
    log_info "Applying OS Kernel Turbo Mode (BBR + 32MB Buffers)..."
    local sysctl_conf="/etc/sysctl.d/99-paqctl-turbo.conf"
    mkdir -p /etc/sysctl.d 2>/dev/null || true
    rm -f "$sysctl_conf" 2>/dev/null || true
    if ! cat > "$sysctl_conf" << 'EOF'
# Paqctl Turbo Mode - High Performance Network Stack
# Not fq: it drops bursts of more than 100 packets per flow, and paqet closes the connection then
net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.core.optmem_max = 65536
net.ipv4.tcp_rmem = 4096 1048576 33554432
net.ipv4.tcp_wmem = 4096 65536 33554432
net.ipv4.udp_rmem_min = 8192
net.ipv4.udp_wmem_min = 8192
net.core.netdev_max_backlog = 16384
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_mtu_probing = 1
fs.file-max = 2097152
EOF
    then
        log_error "Could not write $sysctl_conf"
        return 1
    fi
    chmod 644 "$sysctl_conf" 2>/dev/null || true
    modprobe tcp_bbr 2>/dev/null || true
    # -e skips keys that this kernel does not have (not supported by BusyBox)
    sysctl -e -p "$sysctl_conf" &>/dev/null || sysctl -p "$sysctl_conf" &>/dev/null || true

    local max_nofile="1048576"
    if [ -f "/proc/sys/fs/nr_open" ]; then
        local sys_nr_open=$(cat /proc/sys/fs/nr_open 2>/dev/null || echo "1048576")
        if [ "$sys_nr_open" -lt 1048576 ] 2>/dev/null; then
            max_nofile="$sys_nr_open"
        fi
    fi

    if [ -f "/etc/systemd/system/paqctl.service" ] && _use_systemd; then
        mkdir -p /etc/systemd/system/paqctl.service.d 2>/dev/null || true
        cat > /etc/systemd/system/paqctl.service.d/limits.conf << EOF
[Service]
LimitNOFILE=${max_nofile}
LimitNPROC=51200
EOF
        systemctl daemon-reload 2>/dev/null || true
    else
        mkdir -p /etc/security/limits.d 2>/dev/null || true
        cat > /etc/security/limits.d/99-paqctl.conf << EOF
* soft nofile ${max_nofile}
* hard nofile ${max_nofile}
root soft nofile ${max_nofile}
root hard nofile ${max_nofile}
EOF
        ulimit -n "${max_nofile}" 2>/dev/null || true
    fi
    is_running && restart_paqet

    TURBO_ENABLED="true"
    save_settings 2>/dev/null || true
    if [ "$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)" = "bbr" ]; then
        log_success "Kernel Turbo Mode enabled! BBR congestion control and 32MB buffers active."
    else
        log_warn "Turbo Mode saved, but this kernel did not accept BBR (common in containers and on old kernels)."
    fi
}

remove_turbo_mode() {
    log_info "Removing OS Kernel Turbo Mode..."
    rm -f /etc/sysctl.d/99-paqctl-turbo.conf /etc/security/limits.d/99-paqctl.conf 2>/dev/null || true
    # Only our file, the user can have own overrides in this folder
    rm -f /etc/systemd/system/paqctl.service.d/limits.conf
    rmdir /etc/systemd/system/paqctl.service.d 2>/dev/null
    _use_systemd && systemctl daemon-reload 2>/dev/null
    is_running && restart_paqet
    TURBO_ENABLED="false"
    save_settings 2>/dev/null || true
    log_success "Kernel Turbo Mode disabled. The default kernel values return at the next reboot."
}

_write_watchdog_units() {
    # KillMode=process: a backend that the check restarts must survive the end of the check
    cat > /etc/systemd/system/paqctl-watchdog.service << EOF
[Unit]
Description=Paqctl Watchdog Health Check
After=network.target

[Service]
Type=oneshot
KillMode=process
ExecStart=/usr/local/bin/paqctl watchdog check
EOF
    cat > /etc/systemd/system/paqctl-watchdog.timer << EOF
[Unit]
Description=Run Paqctl Watchdog every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
Unit=paqctl-watchdog.service

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload 2>/dev/null || true
}

_watchdog_check() {
    # Stopped on purpose
    if [ -f "$INSTALL_DIR/.stopped" ] || [ -f "/run/paqctl.stopped" ]; then
        return 0
    fi
    # Auto-start is off and nobody has started it since boot
    if [ ! -e /run/paqctl.started ] && _use_systemd && ! systemctl is-enabled paqctl.service &>/dev/null; then
        return 0
    fi
    local _down=""
    if _both_installed; then
        [ -f "$INSTALL_DIR/.stopped-paqet" ] || is_paqet_running || _down="paqet"
        [ -f "$INSTALL_DIR/.stopped-gfk" ] || is_gfk_running || _down="${_down:+$_down }gfk"
    else
        is_running || _down="$BACKEND"
    fi
    [ -z "$_down" ] && return 0

    if _both_installed; then
        [[ " $_down " == *" paqet "* ]] && start_paqet_backend &>/dev/null
        [[ " $_down " == *" gfk "* ]] && start_gfk_backend &>/dev/null
    else
        start_paqet &>/dev/null
    fi
    if [ "$TELEGRAM_ENABLED" = "true" ] && [ "$TELEGRAM_ALERTS_ENABLED" = "true" ]; then
        telegram_send_message "⚠️ *Paqctl Watchdog Alert*
Service was down (${_down}). Auto-recovery triggered!" &>/dev/null || true
    fi
    return 0
}

manage_watchdog() {
    local action="${1:-status}"
    local timer_file="/etc/systemd/system/paqctl-watchdog.timer"
    local service_file="/etc/systemd/system/paqctl-watchdog.service"
    local cron_file="/etc/cron.d/paqctl-watchdog"
    local cron_cmd="/usr/local/bin/paqctl watchdog check >/dev/null 2>&1"
    local busybox_cron="/etc/crontabs/root"
    local _no_cron=false

    case "$action" in
        enable)
            log_info "Enabling Self-Healing Watchdog (Auto-Recovery)..."
            if _use_systemd; then
                _write_watchdog_units
                systemctl enable paqctl-watchdog.timer &>/dev/null || true
                systemctl restart paqctl-watchdog.timer &>/dev/null || true
            elif [ -d /etc/crontabs ]; then
                # Alpine: BusyBox crond does not read /etc/cron.d
                grep -qsF "paqctl watchdog check" "$busybox_cron" || echo "* * * * * $cron_cmd" >> "$busybox_cron"
                rc-update add crond default &>/dev/null || true
                rc-service crond restart &>/dev/null || true
            else
                mkdir -p /etc/cron.d 2>/dev/null || true
                echo "* * * * * root $cron_cmd" > "$cron_file"
                chmod 644 "$cron_file" 2>/dev/null || true
                if ! command -v cron &>/dev/null && ! command -v crond &>/dev/null; then
                    _no_cron=true
                fi
            fi
            WATCHDOG_ENABLED="true"
            save_settings 2>/dev/null || true
            if [ "$_no_cron" = true ]; then
                log_warn "The watchdog is set up, but it only runs after you install cron."
            else
                log_success "Watchdog enabled! A backend that stops is started again within 60s."
            fi
            ;;
        disable)
            log_info "Disabling Self-Healing Watchdog..."
            if _use_systemd; then
                systemctl disable --now paqctl-watchdog.timer &>/dev/null || true
                rm -f "$timer_file" "$service_file" 2>/dev/null || true
                systemctl daemon-reload 2>/dev/null || true
            fi
            rm -f "$cron_file" 2>/dev/null || true
            [ -f "$busybox_cron" ] && sed -i '/paqctl watchdog check/d' "$busybox_cron"
            WATCHDOG_ENABLED="false"
            save_settings 2>/dev/null || true
            log_success "Watchdog disabled."
            ;;
        check)
            _watchdog_check
            ;;
        status)
            if { _use_systemd && systemctl is-active paqctl-watchdog.timer &>/dev/null; } || \
               { ! _use_systemd && { [ -f "$cron_file" ] || grep -qsF "paqctl watchdog check" "$busybox_cron"; }; }; then
                echo -e "  Watchdog Status: ${GREEN}${BOLD}ACTIVE (Checking every 1m)${NC}"
            else
                echo -e "  Watchdog Status: ${RED}${BOLD}INACTIVE${NC}"
            fi
            echo -e "  ${DIM}Use: sudo paqctl watchdog enable | disable${NC}"
            ;;
        *)
            log_error "Unknown watchdog action: $action (use enable, disable or status)"
            return 1
            ;;
    esac
}

detect_optimal_mtu() {
    echo ""
    log_info "Running Smart MTU Auto-Discovery..."
    local target="8.8.8.8"
    if [ "$ROLE" = "client" ]; then
        local _srv="${REMOTE_SERVER%:*}"
        [ "$BACKEND" = "gfw-knocker" ] && _srv="$GFK_SERVER_IP"
        if [ -n "$_srv" ] && [ "$_srv" != "0.0.0.0" ] && [ "$_srv" != "127.0.0.1" ] && [ "$_srv" != "localhost" ]; then
            target="$_srv"
        fi
    fi
    echo -e "  ${DIM}Testing path MTU to ${target}...${NC}"

    local ping_flag=""
    if ping -c 1 -W 1 -M do -s 64 127.0.0.1 &>/dev/null; then
        ping_flag="-M do"
    elif ping -c 1 -W 1 -D -s 64 127.0.0.1 &>/dev/null; then
        ping_flag="-D"
    fi

    local mtu=1500
    local found=0
    # Without a "do not fragment" flag every size passes, so the result would mean nothing
    if [ -n "$ping_flag" ] && ping -c 1 -W 1 -s 64 "$target" &>/dev/null; then
        while [ $mtu -ge 1200 ]; do
            if ping -c 1 -W 1 ${ping_flag} -s $((mtu - 28)) "$target" &>/dev/null; then
                found=$mtu
                break
            fi
            mtu=$((mtu - 20))
        done
    fi

    echo ""
    if [ "$found" -eq 0 ]; then
        log_warn "ICMP ping probes are blocked on this path. Using the safe MTU: 1200"
        found=1200
    else
        log_success "Physical path MTU detected: ${found}"
        found=$((found - 150))
        log_info "Applying Safe KCP/Tunnel MTU: ${found} (reserved 150 bytes for KCP header & AEAD crypto overhead)"
    fi
    KCP_MTU="$found"
    save_settings 2>/dev/null || true
    if [ "$ROLE" = "client" ]; then
        log_warn "The MTU only limits what THIS side sends. Set ${found} or lower on the server too, or downloads can still fail."
    fi
    return 0
}

select_performance_profile() {
    echo ""
    echo "===================================================================="
    echo "  PERFORMANCE PROFILE SELECTION"
    echo "===================================================================="
    echo "  Note: Select a profile that matches your network link quality."
    echo ""
    echo "  1) Standard / Balanced [DEFAULT - conn: 2, mtu: 1200]"
    echo "     • Smart default for general internet uplinks and everyday usage."
    echo ""
    echo "  2) High-Loss / Restricted Uplink [conn: 4, wnd: 1024, mtu: 1200]"
    echo "     • Optimized for restricted networks, severe packet loss, or heavy DPI."
    echo ""
    echo "  3) High-Throughput / CDN Tunnel [conn: 8, wnd: 2048, mtu: 1350]"
    echo "     • For fast links. Needs a path MTU of 1420 or more."
    echo ""
    echo "  4) Low-Latency / Gaming & VOIP [conn: 2, mtu: 1200, fast3 mode]"
    echo "     • Faster response times for real-time applications."
    echo "===================================================================="
    echo ""
    local p_choice="" _profile_mtu=1200
    read -p "  Select Profile [1-4, default: 1]: " p_choice < /dev/tty || true
    case "$p_choice" in
        2) _apply_kcp_profile highloss ;;
        3) _apply_kcp_profile cdntunnel ;;
        4) _apply_kcp_profile gaming ;;
        *) _apply_kcp_profile standard ;;
    esac
    # Keep a lower MTU that was measured or imported for this path
    if [[ "${KCP_MTU:-}" =~ ^[0-9]+$ ]] && [ "$KCP_MTU" -gt 0 ] && [ "$KCP_MTU" -lt "$_profile_mtu" ]; then
        log_info "Keeping the current lower MTU (${KCP_MTU}). Use MTU Auto-Discovery to change it."
    else
        KCP_MTU="$_profile_mtu"
    fi
    # The installer saves everything at the end
    [ -n "${_WIZARD:-}" ] || save_settings 2>/dev/null || true
}

# Write the tuning values to every installed backend and restart what is running
_apply_tuning() {
    if _paqet_installed && [ -f "$INSTALL_DIR/config.yaml" ]; then
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || return 1
    fi
    if _gfk_installed; then
        generate_gfk_config || return 1
    fi
    if is_running; then
        restart_paqet || return 1
        log_success "$1 and service restarted!"
    else
        log_success "$1. The service is stopped; start it with: sudo paqctl start"
    fi
}

tune_menu() {
    local t_choice
    while true; do
        echo ""
        echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
        echo -e "${BOLD}  PERFORMANCE & SUPERCHARGING MENU (v${VERSION})${NC}"
        echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
        echo ""
        echo -e "  Current Profile : ${GREEN}${BOLD}${KCP_PROFILE:-standard}${NC} (conn: ${KCP_CONN:-2}, mtu: ${KCP_MTU:-1200})"
        echo -e "  Kernel Turbo Mode: $( [ "${TURBO_ENABLED}" = "true" ] && echo -e "${GREEN}${BOLD}ENABLED (BBR + 32MB)${NC}" || echo -e "${RED}DISABLED${NC}" )"
        echo -e "  Watchdog Service : $( [ "${WATCHDOG_ENABLED}" = "true" ] && echo -e "${GREEN}${BOLD}ENABLED (1m Auto-Heal)${NC}" || echo -e "${RED}DISABLED${NC}" )"
        echo ""
        echo "  1. Select Performance Profile (Standard/High-Loss/CDN/Gaming)"
        echo "  2. Run Smart MTU Auto-Discovery"
        echo "  3. Toggle OS Kernel Turbo Mode (BBR + 32MB Buffers)"
        echo "  4. Toggle Self-Healing Watchdog Service"
        echo "  5. Apply & Restart Service with Current Tuning"
        echo "  b. Back to Main Menu"
        echo ""
        read -p "  Choice [1-5/b]: " t_choice < /dev/tty || break
        case "$t_choice" in
            1)
                select_performance_profile
                _apply_tuning "Profile & MTU applied"
                ;;
            2)
                detect_optimal_mtu
                _apply_tuning "Optimal MTU applied"
                ;;
            3)
                if [ "${TURBO_ENABLED}" = "true" ]; then
                    remove_turbo_mode
                else
                    apply_turbo_mode
                fi
                ;;
            4)
                if [ "${WATCHDOG_ENABLED}" = "true" ]; then
                    manage_watchdog disable
                else
                    manage_watchdog enable
                fi
                ;;
            5) _apply_tuning "Tuning applied" ;;
            b|B) break ;;
            "") ;;
            *) echo -e "  ${RED}Invalid choice${NC}" ;;
        esac
    done
}

# Start paqet backend only
# Ask for a key until it is valid. Empty input keeps the value in $2.
_ask_secret() {
    local _var="$1" _value="$2" _in
    while true; do
        read -p "  $3: " _in < /dev/tty || _in=""
        [ -z "$_in" ] && _in="$_value"
        if [ -z "$_in" ]; then
            log_error "A value is required."
            return 1
        fi
        if _validate_secret "$_in"; then
            printf -v "$_var" '%s' "$_in"
            return 0
        fi
        [ "$_in" = "$_value" ] && return 1
        log_error "Only letters, digits and . _ ~ + / = @ : , # % ^ * - are allowed (no spaces or quotes)."
    done
}

_ask_routing_mode() {
    local r_choice input
    echo ""
    echo "===================================================================="
    echo "  ROUTING MODE SELECTION"
    echo "===================================================================="
    echo "  Note: Choose how traffic is handled across your proxy tunnel."
    echo ""
    echo "  1) SOCKS5 Proxy Mode [Recommended for most users]"
    echo "     • Creates a standard all-in-one SOCKS5 proxy on port 1080."
    echo "     • Best for direct browser browsing, Telegram, and general apps."
    echo ""
    echo "  2) Direct Port Forwarding Mode [For advanced server-to-server setups]"
    echo "     • Forwards raw TCP/UDP traffic directly without SOCKS5 overhead."
    echo "     • Best for connecting backend Xray/sing-box panels or CDN tunnels."
    echo "===================================================================="
    echo ""
    echo -e "  Current: ${BOLD}${ROUTING_MODE:-socks5}${NC}"
    read -p "  Select Routing Mode [1-2, Enter keeps current]: " r_choice < /dev/tty || true
    case "$r_choice" in
        1) ROUTING_MODE="socks5" ;;
        2) ROUTING_MODE="forward" ;;
        *) ROUTING_MODE="${ROUTING_MODE:-socks5}" ;;
    esac
    if [ "$ROUTING_MODE" = "forward" ]; then
        echo -e "${BOLD}Local Forward Listen Port${NC} [${FORWARD_PORT:-14000}]:"
        read -p "  Port: " input < /dev/tty || true
        FORWARD_PORT="${input:-${FORWARD_PORT:-14000}}"
        _validate_port "$FORWARD_PORT" || { log_warn "Invalid port. Using default 14000."; FORWARD_PORT=14000; }
        echo -e "${BOLD}Target Address as seen from the server (IP:PORT)${NC} [${FORWARD_TARGET:-127.0.0.1:80}]:"
        read -p "  Target: " input < /dev/tty || true
        FORWARD_TARGET="${input:-${FORWARD_TARGET:-127.0.0.1:80}}"
        _validate_hostport "$FORWARD_TARGET" || { log_error "Target must be IP:PORT"; return 1; }
        SOCKS_PORT="${SOCKS_PORT:-1080}"
    else
        echo -e "${BOLD}SOCKS5 Port${NC} [${SOCKS_PORT:-1080}]:"
        read -p "  Port: " input < /dev/tty || true
        SOCKS_PORT="${input:-${SOCKS_PORT:-1080}}"
        _validate_port "$SOCKS_PORT" || { log_warn "Invalid port. Using default 1080."; SOCKS_PORT=1080; }
    fi
}

# Ask for all paqet settings, with the current or detected values as defaults
_ask_paqet_config() {
    local input
    detect_network
    echo ""
    local _iface="${DETECTED_IFACE:-${INTERFACE:-eth0}}" _ip="${DETECTED_IP:-$LOCAL_IP}" _mac="${DETECTED_GW_MAC:-$GATEWAY_MAC}"

    echo -e "${BOLD}Network Interface${NC} [${_iface}]:"
    read -p "  Interface: " input < /dev/tty || true
    INTERFACE="${input:-$_iface}"
    _validate_iface "$INTERFACE" || { log_error "Invalid interface name"; return 1; }
    [ -e "/sys/class/net/$INTERFACE" ] || { log_error "This machine has no interface '${INTERFACE}'. It has: $(ls /sys/class/net 2>/dev/null | tr '\n' ' ')"; return 1; }

    echo -e "${BOLD}Local IP${NC} [${_ip}]:"
    read -p "  IP: " input < /dev/tty || true
    LOCAL_IP="${input:-$_ip}"
    _validate_ip "$LOCAL_IP" || { log_error "Invalid IP address"; return 1; }

    echo -e "${BOLD}Gateway MAC${NC} [${_mac}]:"
    read -p "  MAC: " input < /dev/tty || true
    GATEWAY_MAC="${input:-$_mac}"
    _validate_mac "$GATEWAY_MAC" || { log_error "Invalid MAC address (expected: aa:bb:cc:dd:ee:ff)"; return 1; }

    if [ "$ROLE" = "server" ]; then
        echo -e "${BOLD}Listen Port${NC} [${LISTEN_PORT:-8443}]:"
        read -p "  Port: " input < /dev/tty || true
        LISTEN_PORT="${input:-${LISTEN_PORT:-8443}}"
        _validate_port "$LISTEN_PORT" || { log_warn "Invalid port. Using default 8443."; LISTEN_PORT=8443; }

        local _key="$ENCRYPTION_KEY"
        if [ -z "$_key" ]; then
            _key=$(_new_paqet_key)
            echo ""
            echo -e "${GREEN}${BOLD}  Generated Encryption Key: ${_key}${NC}"
            echo -e "${YELLOW}  IMPORTANT: Save this key! Clients need it to connect.${NC}"
        fi
        echo -e "${BOLD}Encryption Key${NC} [Enter to keep]:"
        _ask_secret ENCRYPTION_KEY "$_key" "Key" || return 1
        REMOTE_SERVER=""
    else
        echo -e "${BOLD}Remote Server${NC} (IP:PORT) [${REMOTE_SERVER:-}]:"
        read -p "  Server: " input < /dev/tty || true
        REMOTE_SERVER="${input:-$REMOTE_SERVER}"
        _validate_hostport "$REMOTE_SERVER" || { log_error "Server address must be IP:PORT (e.g. 1.2.3.4:8443)"; REMOTE_SERVER=""; return 1; }

        echo -e "${BOLD}Encryption Key${NC} (from server)${ENCRYPTION_KEY:+ [Enter to keep]}:"
        _ask_secret ENCRYPTION_KEY "$ENCRYPTION_KEY" "Key" || return 1
        _ask_routing_mode || return 1
    fi
}

_new_paqet_key() {
    local _key
    _key=$("$INSTALL_DIR/bin/paqet" secret 2>/dev/null || true)
    if ! _validate_secret "$_key"; then
        _key=$(openssl rand -base64 48 2>/dev/null | tr -d '=+/\n' | head -c 32)
    fi
    printf '%s' "$_key"
}

start_paqet_backend() {
    if ! _paqet_installed; then
        log_error "paqet binary not installed. Use 'Install additional backend' first."
        return 1
    fi

    # Restore a missing config.yaml from the saved settings, or ask for the values
    if [ ! -f "$INSTALL_DIR/config.yaml" ]; then
        if [ -z "$ENCRYPTION_KEY" ] || [ -z "$LOCAL_IP" ] || [ -z "$GATEWAY_MAC" ] || \
           { [ "$ROLE" != "server" ] && ! _validate_hostport "$REMOTE_SERVER"; }; then
            if ! _has_tty; then
                log_error "config.yaml not found. Run: sudo paqctl config"
                return 1
            fi
            echo ""
            echo -e "${YELLOW}config.yaml not found. Let's configure paqet:${NC}"
            echo ""
            _ask_paqet_config || { _load_settings; return 1; }
            select_performance_profile
        fi
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || return 1
        save_settings 2>/dev/null || true
        log_success "Configuration saved"
    fi

    # With one backend the service manager runs it
    if ! _both_installed && ! _in_service; then
        start_paqet
        return
    fi

    rm -f "$INSTALL_DIR/.stopped" /run/paqctl.stopped "$INSTALL_DIR/.stopped-paqet" 2>/dev/null || true
    if is_paqet_running; then
        log_warn "paqet is already running"
        return 0
    fi

    log_info "Starting paqet backend..."
    BACKEND="paqet" _apply_firewall

    (umask 077; : > /var/log/paqet-backend.log)
    nohup "$INSTALL_DIR/bin/paqet" run -c "$INSTALL_DIR/config.yaml" >> /var/log/paqet-backend.log 2>&1 < /dev/null &
    echo $! > /run/paqet-backend.pid

    sleep 2
    if is_paqet_running; then
        log_success "paqet backend started"
    else
        log_error "paqet failed to start. Check: tail /var/log/paqet-backend.log"
        BACKEND="paqet" _remove_firewall
        return 1
    fi
}

# Stop paqet backend only
# Stop a process by pid file, then everything that matches the patterns
_stop_processes() {
    local _pidfile="$1" _pid _pat _n=0
    shift
    _pid=$(cat "$_pidfile" 2>/dev/null)
    rm -f "$_pidfile"
    _pid_is_ours "$_pid" && kill "$_pid" 2>/dev/null
    for _pat in "$@"; do pkill -f "$_pat" 2>/dev/null; done
    # The GFK main script needs a few seconds to stop its child processes
    while [ $_n -lt 8 ]; do
        local _alive=false
        for _pat in "$@"; do pgrep -f "$_pat" &>/dev/null && _alive=true; done
        [ "$_alive" = false ] && return 0
        sleep 1
        _n=$((_n + 1))
    done
    for _pat in "$@"; do pkill -9 -f "$_pat" 2>/dev/null; done
    sleep 1
}

_stop_paqet_processes() {
    _stop_processes "${1:-/run/paqet-backend.pid}" "${INSTALL_DIR}/bin/paqet run -c"
}

_stop_gfk_processes() {
    _stop_processes "${1:-/run/gfk-backend.pid}" "${GFK_DIR}/mainserver.py" "${GFK_DIR}/mainclient.py" \
        "${INSTALL_DIR}/bin/gfk-client.sh" "${INSTALL_DIR}/bin/microsocks" \
        "${INSTALL_DIR}/venv/bin/python (mainclient|quic_server|vio_server|quic_client|vio_client)\.py"
}

stop_paqet_backend() {
    _paqet_installed || { log_warn "paqet is not installed"; return 0; }
    if ! _both_installed && ! _in_service; then
        stop_paqet
        return
    fi
    # Remember that the user stopped this one, so the watchdog and the next start leave it alone
    [ -z "${_STOPPING_ALL:-}" ] && touch "$INSTALL_DIR/.stopped-paqet" 2>/dev/null
    if is_paqet_running; then
        log_info "Stopping paqet backend..."
        _stop_paqet_processes
        log_success "paqet backend stopped"
    else
        log_warn "paqet is not running"
    fi
    BACKEND="paqet" _remove_firewall
    return 0
}

# Start GFK backend only
start_gfk_backend() {
    if ! _gfk_installed; then
        log_error "gfw-knocker not installed. Use 'Install additional backend' first."
        return 1
    fi
    if [ ! -f "$GFK_DIR/parameters.py" ]; then
        generate_gfk_config || return 1
    fi
    if ! _both_installed && ! _in_service; then
        start_paqet
        return
    fi

    rm -f "$INSTALL_DIR/.stopped" /run/paqctl.stopped "$INSTALL_DIR/.stopped-gfk" 2>/dev/null || true
    if is_gfk_running; then
        log_warn "gfw-knocker is already running"
        return 0
    fi

    log_info "Starting gfw-knocker backend..."
    BACKEND="gfw-knocker" _apply_firewall

    (umask 077; : > /var/log/gfk-backend.log)

    if [ "$ROLE" = "server" ]; then
        # Start Xray if not running
        if check_xray_installed; then
            if ! pgrep -x xray &>/dev/null && ! pgrep -f "xray-linux" &>/dev/null; then
                systemctl start xray 2>/dev/null || nohup xray run -c /usr/local/etc/xray/config.json &>/dev/null < /dev/null &
                sleep 2
            fi
        fi
        (cd "$GFK_DIR" && exec nohup "$INSTALL_DIR/venv/bin/python" "$GFK_DIR/mainserver.py" >> /var/log/gfk-backend.log 2>&1 < /dev/null) &
    else
        (cd "$GFK_DIR" && exec nohup "$INSTALL_DIR/venv/bin/python" "$GFK_DIR/mainclient.py" >> /var/log/gfk-backend.log 2>&1 < /dev/null) &
    fi
    echo $! > /run/gfk-backend.pid

    sleep 2
    if is_gfk_running; then
        log_success "gfw-knocker backend started"
    else
        log_error "gfw-knocker failed to start. Check: tail /var/log/gfk-backend.log"
        BACKEND="gfw-knocker" _remove_firewall
        return 1
    fi
}

# Stop GFK backend only
stop_gfk_backend() {
    _gfk_installed || { log_warn "gfw-knocker is not installed"; return 0; }
    if ! _both_installed && ! _in_service; then
        stop_paqet
        return
    fi
    [ -z "${_STOPPING_ALL:-}" ] && touch "$INSTALL_DIR/.stopped-gfk" 2>/dev/null
    if is_gfk_running; then
        log_info "Stopping gfw-knocker backend..."
        _stop_gfk_processes
        log_success "gfw-knocker backend stopped"
    else
        log_warn "gfw-knocker is not running"
    fi
    BACKEND="gfw-knocker" _remove_firewall
    return 0
}

start_paqet() {
    rm -f "$INSTALL_DIR/.stopped" /run/paqctl.stopped 2>/dev/null || true

    # Both installed: start both, except one that the user stopped on its own
    if _both_installed; then
        if ! is_running && ! _in_service && _use_systemd && [ -f /etc/systemd/system/paqctl.service ]; then
            log_info "Starting backends..."
            systemctl reset-failed paqctl.service 2>/dev/null
            systemctl restart paqctl.service 2>/dev/null
            local _bad=""
            [ -f "$INSTALL_DIR/.stopped-paqet" ] || is_paqet_running || _bad="paqet"
            [ -f "$INSTALL_DIR/.stopped-gfk" ] || is_gfk_running || _bad="${_bad:+$_bad and }gfw-knocker"
            if [ -z "$_bad" ]; then
                log_success "Backends started"
                return 0
            fi
            log_error "${_bad} failed to start. Check logs: sudo paqctl logs"
            return 1
        fi
        local _skip_paqet=false _skip_gfk=false _rc=0
        [ -f "$INSTALL_DIR/.stopped-paqet" ] && _skip_paqet=true
        [ -f "$INSTALL_DIR/.stopped-gfk" ] && _skip_gfk=true
        [ "$_skip_paqet" = true ] && [ "$_skip_gfk" = true ] && { _skip_paqet=false; _skip_gfk=false; }
        [ "$_skip_paqet" = true ] || start_paqet_backend || _rc=1
        [ "$_skip_gfk" = true ] || start_gfk_backend || _rc=1
        # In the service, one working backend is enough to keep the unit up
        _in_service && { is_running; return; }
        return $_rc
    fi

    # Single backend mode
    if is_running; then
        log_warn "${BACKEND} is already running"
        return 0
    fi

    if [ "$BACKEND" = "paqet" ] && [ ! -f "$INSTALL_DIR/config.yaml" ]; then
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || return 1
    fi

    log_info "Starting ${BACKEND}..."
    local _direct_start=false

    if _use_systemd; then
        systemctl reset-failed paqctl.service 2>/dev/null
        systemctl start paqctl.service 2>/dev/null
    elif command -v rc-service &>/dev/null && [ -x /etc/init.d/paqctl ]; then
        # After a crash OpenRC still sees the service as started and refuses to start it
        rc-service paqctl zap &>/dev/null
        rc-service paqctl start
    elif [ -x /etc/init.d/paqctl ]; then
        /etc/init.d/paqctl start
    else
        # Direct start - track for cleanup on failure
        _direct_start=true
        _apply_firewall
        (umask 077; : > /var/log/paqctl.log)
        if [ "$BACKEND" = "gfw-knocker" ]; then
            local _main="mainserver.py"
            [ "$ROLE" = "client" ] && _main="mainclient.py"
            (cd "$GFK_DIR" && exec nohup "$INSTALL_DIR/venv/bin/python" "$GFK_DIR/$_main" >> /var/log/paqctl.log 2>&1 < /dev/null) &
        else
            nohup "$INSTALL_DIR/bin/paqet" run -c "$INSTALL_DIR/config.yaml" >> /var/log/paqctl.log 2>&1 < /dev/null &
        fi
        echo $! > /run/paqctl.pid
    fi

    sleep 2
    if is_running; then
        log_success "${BACKEND} started successfully"
    else
        log_error "${BACKEND} failed to start. Check logs: sudo paqctl logs"
        [ "$_direct_start" = true ] && _remove_firewall
        return 1
    fi
}

stop_paqet() {
    # Tells the watchdog that this stop is intended
    touch "$INSTALL_DIR/.stopped" /run/paqctl.stopped 2>/dev/null || true

    if _both_installed; then
        if ! _in_service && _use_systemd && systemctl is-active paqctl.service &>/dev/null; then
            systemctl stop paqctl.service 2>/dev/null
        fi
        # Also stops backends that were started outside the service
        local _STOPPING_ALL=1 _any=false
        is_paqet_running && { _any=true; stop_paqet_backend; }
        is_gfk_running && { _any=true; stop_gfk_backend; }
        BACKEND="paqet" _remove_firewall
        BACKEND="gfw-knocker" _remove_firewall
        [ "$_any" = false ] && log_info "All backends are stopped"
        return 0
    fi

    # Single backend mode
    if ! is_running; then
        # A service that crashes at every start waits for its next try, and must stop too
        _use_systemd && ! _in_service && systemctl stop paqctl.service 2>/dev/null
        log_warn "${BACKEND} is not running"
        _remove_firewall
        return 0
    fi

    log_info "Stopping ${BACKEND}..."

    if _use_systemd; then
        systemctl stop paqctl.service 2>/dev/null
    elif command -v rc-service &>/dev/null && [ -x /etc/init.d/paqctl ]; then
        rc-service paqctl stop
    elif [ -x /etc/init.d/paqctl ]; then
        /etc/init.d/paqctl stop
    fi
    # Whatever is left was started outside the service
    if [ "$BACKEND" = "gfw-knocker" ]; then
        _stop_gfk_processes /run/paqctl.pid
    else
        _stop_paqet_processes /run/paqctl.pid
    fi
    _remove_firewall

    if is_running; then
        log_error "${BACKEND} is still running"
        return 1
    fi
    log_success "${BACKEND} stopped"
}

restart_paqet() {
    stop_paqet
    sleep 1
    start_paqet
}

#═══════════════════════════════════════════════════════════════════════
# Firewall (internal commands)
#═══════════════════════════════════════════════════════════════════════

# firewall-cmd is slow, so ask it only once per run
_is_firewalld_active() {
    if [ -z "${_FIREWALLD:-}" ]; then
        _FIREWALLD=no
        command -v firewall-cmd &>/dev/null && firewall-cmd --state 2>/dev/null | grep -q '^running' && _FIREWALLD=yes
    fi
    [ "$_FIREWALLD" = yes ]
}

# Network cards that carry the tunnel
_tunnel_ifaces() {
    { [ "$BACKEND" = "paqet" ] && echo "$INTERFACE"
      ip -4 route show default 2>/dev/null | awk '{for (i=1; i<NF; i++) if ($i=="dev") {print $(i+1); exit}}'; } | sort -u
}

# The fq queue (common with BBR) allows 100 waiting packets per flow. The whole tunnel is one flow, so
# larger bursts are dropped, sending fails with "No buffer space available" and downloads break off.
_send_queue_ok() {
    ! tc qdisc show dev "$1" 2>/dev/null | awk '$2=="fq" {for (i=1; i<NF; i++) if ($i=="flow_limit" && $(i+1)+0 < 1000) print}' | grep -q .
}

_fix_send_queue() {
    command -v tc &>/dev/null || return 0
    local _dev _root _class _fq="fq limit 20000 flow_limit 10000"
    for _dev in $(_tunnel_ifaces); do
        _send_queue_ok "$_dev" && continue
        _root=$(tc qdisc show dev "$_dev" 2>/dev/null | awk '/ root /{print $2, $3; exit}')
        case "$_root" in
            "fq "*)
                # shellcheck disable=SC2086
                tc qdisc replace dev "$_dev" root $_fq 2>/dev/null ;;
            "mq "*)
                # Cards with several queues have one fq per queue. The default mq (0:) cannot be changed in place.
                if [ "$_root" = "mq 0:" ]; then
                    tc qdisc replace dev "$_dev" root handle 7a70: mq 2>/dev/null || continue
                fi
                for _class in $(tc class show dev "$_dev" 2>/dev/null | awk '$2=="mq"{print $3}'); do
                    # shellcheck disable=SC2086
                    tc qdisc replace dev "$_dev" parent "$_class" $_fq 2>/dev/null
                done ;;
        esac
    done
    return 0
}

# One line per rule: family, table, chain, then the match
_firewall_rules() {
    local _p _t='-m comment --comment paqctl'
    if [ "$BACKEND" = "gfw-knocker" ]; then
        if [ "$ROLE" = "server" ]; then _p="${GFK_VIO_PORT:-45000}"; else _p="${GFK_VIO_CLIENT_PORT:-40000}"; fi
        echo "ipv4 raw PREROUTING -p tcp --dport $_p $_t -j NOTRACK"
        echo "ipv4 raw OUTPUT -p tcp --sport $_p $_t -j NOTRACK"
        echo "ipv4 filter INPUT -p tcp --dport $_p $_t -j DROP"
        echo "ipv4 filter OUTPUT -p tcp --sport $_p --tcp-flags RST RST $_t -j DROP"
        echo "ipv6 filter INPUT -p tcp --dport $_p $_t -j DROP"
        echo "ipv6 filter OUTPUT -p tcp --sport $_p --tcp-flags RST RST $_t -j DROP"
    elif [ "$ROLE" = "server" ]; then
        _p="${LISTEN_PORT:-8443}"
        local _f
        for _f in ipv4 ipv6; do
            echo "$_f raw PREROUTING -p tcp --dport $_p $_t -j NOTRACK"
            echo "$_f raw OUTPUT -p tcp --sport $_p $_t -j NOTRACK"
            echo "$_f mangle OUTPUT -p tcp --sport $_p --tcp-flags RST RST $_t -j DROP"
        done
    fi
}

# _rule check|add|remove family table chain match...
_rule() {
    local _action="$1" _fam="$2" _table="$3" _chain="$4"
    shift 4
    if _is_firewalld_active; then
        case "$_action" in
            check)  firewall-cmd --direct --query-rule "$_fam" "$_table" "$_chain" 0 "$@" &>/dev/null ;;
            # The permanent copy survives a firewalld reload. Stopping the service removes both.
            add)    firewall-cmd --direct --add-rule "$_fam" "$_table" "$_chain" 0 "$@" &>/dev/null || return 1
                    firewall-cmd --permanent --direct --add-rule "$_fam" "$_table" "$_chain" 0 "$@" &>/dev/null
                    return 0 ;;
            remove) firewall-cmd --direct --remove-rule "$_fam" "$_table" "$_chain" 0 "$@" &>/dev/null
                    firewall-cmd --permanent --direct --remove-rule "$_fam" "$_table" "$_chain" 0 "$@" &>/dev/null ;;
        esac
        return
    fi
    local _ipt="iptables"
    [ "$_fam" = "ipv6" ] && _ipt="ip6tables"
    command -v "$_ipt" &>/dev/null || return 1
    case "$_action" in
        check)  "$_ipt" -w -t "$_table" -C "$_chain" "$@" 2>/dev/null ;;
        add)    "$_ipt" -w -t "$_table" -I "$_chain" 1 "$@" 2>/dev/null ;;
        remove) while "$_ipt" -w -t "$_table" -D "$_chain" "$@" 2>/dev/null; do :; done ;;
    esac
}

_apply_firewall() {
    # Runs at every start. The watchdog looks at this file.
    : > /run/paqctl.started 2>/dev/null
    _fix_send_queue
    local _rules _fam _rest
    _rules=$(_firewall_rules)
    [ -z "$_rules" ] && return 0
    if ! _is_firewalld_active && ! command -v iptables &>/dev/null; then
        echo -e "${YELLOW}[!]${NC} No firewall backend found (iptables or firewalld)." >&2
        return 0
    fi
    modprobe iptable_raw 2>/dev/null || true
    modprobe iptable_mangle 2>/dev/null || true
    while read -r _fam _rest; do
        # shellcheck disable=SC2086
        _rule check "$_fam" $_rest || _rule add "$_fam" $_rest || \
            { [ "$_fam" = "ipv4" ] && echo -e "${YELLOW}[!]${NC} Failed to add firewall rule: $_rest" >&2; }
    done <<< "$_rules"
    return 0
}

_remove_firewall() {
    local _rules _fam _rest
    _rules=$(_firewall_rules)
    [ -z "$_rules" ] && return 0
    while read -r _fam _rest; do
        # shellcheck disable=SC2086
        _rule remove "$_fam" $_rest
        # Early versions added the same rules without the comment
        # shellcheck disable=SC2086
        _is_firewalld_active || _rule remove "$_fam" ${_rest/ -m comment --comment paqctl/}
    done <<< "$_rules"
    return 0
}

# Remove ALL paqctl-tagged firewall rules (for complete uninstall)
# True when every IPv4 rule that this backend and role need is present
_firewall_ok() {
    local _fam _rest
    while read -r _fam _rest; do
        [ "$_fam" = "ipv4" ] || continue
        # shellcheck disable=SC2086
        _rule check "$_fam" $_rest || return 1
    done <<< "$(_firewall_rules)"
    return 0
}

# Remove all paqctl-tagged firewall rules, also for ports that are no longer in use.
# Banned addresses stay banned, unless the argument is "all" (uninstall).
_remove_all_paqctl_firewall_rules() {
    local _tag='--comment "?paqctl"?( |$)'
    [ "${1:-}" = "all" ] && _tag='--comment "?paqctl(-ban)?"?( |$)'
    local _rule_line _ipt _table _perm _file
    if _is_firewalld_active; then
        for _perm in "" "--permanent"; do
            # shellcheck disable=SC2086
            firewall-cmd $_perm --direct --get-all-rules 2>/dev/null | grep -E -- "$_tag" | while IFS= read -r _rule_line; do
                # shellcheck disable=SC2086
                firewall-cmd $_perm --direct --remove-rule $_rule_line &>/dev/null < /dev/null || true
            done
        done
    fi
    for _ipt in iptables ip6tables; do
        command -v "$_ipt" &>/dev/null || continue
        for _table in raw mangle filter; do
            "$_ipt" -w -t "$_table" -S 2>/dev/null | grep -E -- "$_tag" | while read -r _ _rule_line; do
                _rule_line="${_rule_line//\"/}"
                # shellcheck disable=SC2086
                "$_ipt" -w -t "$_table" -D $_rule_line 2>/dev/null < /dev/null || true
            done
        done
    done
    # Older versions saved the rules, so they came back at boot
    for _file in /etc/iptables/rules.v4 /etc/iptables/rules.v6 /etc/iptables/rules-save /etc/iptables/rules6-save \
                 /etc/sysconfig/iptables /etc/sysconfig/ip6tables; do
        [ -f "$_file" ] && sed -i -E "/$_tag/d" "$_file"
    done
    return 0
}

#═══════════════════════════════════════════════════════════════════════
# Status & Info
#═══════════════════════════════════════════════════════════════════════

# Main process of a backend
_backend_pid() {
    if [ "$1" = "gfw-knocker" ]; then
        pgrep -f "${GFK_DIR}/main(server|client).py" 2>/dev/null | head -1
    else
        pgrep -f "${INSTALL_DIR}/bin/paqet run -c" 2>/dev/null | head -1
    fi
}

# "1d 2h 3m" since a process started
_process_uptime() {
    local _ticks _hz _up
    _ticks=$(sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | awk '{print $20}')
    [[ "$_ticks" =~ ^[0-9]+$ ]] || return 1
    _hz=$(getconf CLK_TCK 2>/dev/null || echo 100)
    _up=$(( $(cut -d. -f1 /proc/uptime) - _ticks / _hz ))
    [ "$_up" -ge 86400 ] && printf '%dd ' $((_up / 86400))
    printf '%dh %dm' $(( (_up % 86400) / 3600 )) $(( (_up % 3600) / 60 ))
}

show_status() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  PAQCTL STATUS (${BACKEND})${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""

    # Running status
    local pid
    if _backend_running "$BACKEND"; then
        echo -e "  Status:     ${GREEN}● Running${NC}"
        pid=$(_backend_pid "$BACKEND")
        if [ -n "$pid" ]; then
            echo -e "  Uptime:     $(_process_uptime "$pid")"
            echo -e "  PID:        $pid"
            local cpu_mem
            cpu_mem=$(ps -p "$pid" -o %cpu=,%mem= 2>/dev/null | head -1)
            if [ -n "$cpu_mem" ]; then
                echo -e "  CPU:        $(echo "$cpu_mem" | awk '{print $1}')%"
                echo -e "  Memory:     $(echo "$cpu_mem" | awk '{print $2}')%"
            fi
        fi
    else
        echo -e "  Status:     ${RED}● Stopped${NC}"
    fi
    if _both_installed; then
        local _other="gfw-knocker"
        [ "$BACKEND" = "gfw-knocker" ] && _other="paqet"
        if _backend_running "$_other"; then
            echo -e "  ${_other}: ${GREEN}● Running${NC} ${DIM}(second backend)${NC}"
        else
            echo -e "  ${_other}: ${RED}● Stopped${NC} ${DIM}(second backend)${NC}"
        fi
    fi

    echo ""
    echo -e "  ${DIM}── Configuration ──${NC}"
    echo -e "  Backend:    ${BOLD}${BACKEND}${NC}"
    echo -e "  Role:       ${BOLD}${ROLE}${NC}"

    if [ "$BACKEND" = "gfw-knocker" ]; then
        echo -e "  Version:    paqctl ${VERSION}"
        echo -e "  Server IP:  ${GFK_SERVER_IP}"
        echo -e "  VIO port:   ${GFK_VIO_PORT:-45000}"
        echo -e "  QUIC port:  ${GFK_QUIC_PORT:-25000}"
        if [ "$ROLE" = "server" ]; then
            if [ "${XRAY_PANEL_DETECTED:-false}" = "true" ] && [ -n "${GFK_SOCKS_VIO_PORT:-}" ]; then
                local _md="" _p
                for _p in ${GFK_PORT_MAPPINGS//,/ }; do
                    if [ "${_p%%:*}" = "${GFK_SOCKS_VIO_PORT}" ]; then
                        _md="${_md:+${_md}, }${_p} (SOCKS5)"
                    else
                        _md="${_md:+${_md}, }${_p} (panel)"
                    fi
                done
                echo -e "  Mappings:   ${_md}"
                echo -e "  SOCKS5:     ${GREEN}127.0.0.1:${GFK_SOCKS_PORT}${NC} (server-side)"
                echo -e "  Client use: ${GREEN}127.0.0.1:${GFK_SOCKS_VIO_PORT}${NC} (set as proxy on client)"
            elif [ "${XRAY_PANEL_DETECTED:-false}" = "true" ]; then
                echo -e "  Mappings:   ${GFK_PORT_MAPPINGS}"
                echo -e "  SOCKS5:     ${YELLOW}not configured${NC}"
            else
                echo -e "  Mappings:   ${GFK_PORT_MAPPINGS}"
                echo -e "  SOCKS5:     ${GREEN}127.0.0.1:$(echo "${GFK_PORT_MAPPINGS:-14000:443}" | cut -d, -f1 | cut -d: -f2)${NC} (server-side)"
                echo -e "  Client use: ${GREEN}127.0.0.1:$(_gfk_socks_port)${NC} (set as proxy on client)"
            fi
            echo -e "  Auth code:  ${GFK_AUTH_CODE:0:4}..."
        else
            echo -e "  Mappings:   ${GFK_PORT_MAPPINGS}"
            echo -e "  Proxy:      ${GREEN}SOCKS5 127.0.0.1:$(_gfk_socks_port)${NC} (set as browser proxy)"
        fi
    else
        echo -e "  Version:    $(_installed_paqet_version)"
        echo -e "  Interface:  ${INTERFACE}"
        echo -e "  Local IP:   ${LOCAL_IP}"
        if [ "$ROLE" = "server" ]; then
            echo -e "  Port:       ${LISTEN_PORT}"
        else
            echo -e "  Server:     ${REMOTE_SERVER}"
            if [ "${ROUTING_MODE:-socks5}" = "forward" ]; then
                echo -e "  Forward:    port ${FORWARD_PORT} -> ${FORWARD_TARGET} (tcp+udp)"
            else
                echo -e "  SOCKS port: ${SOCKS_PORT}"
            fi
        fi
        echo -e "  Key:        ${ENCRYPTION_KEY:0:4}..."
        echo -e "  Profile:    ${KCP_PROFILE:-standard} (conn ${KCP_CONN:-2}, MTU ${KCP_MTU:-1200})"
    fi
    if [ -n "$(_firewall_rules)" ]; then
        if _firewall_ok; then
            echo -e "  Firewall:   ${GREEN}Rules active${NC}"
        else
            echo -e "  Firewall:   ${RED}Rules missing${NC}"
        fi
    fi

    # Telegram
    if [ "$TELEGRAM_ENABLED" = "true" ]; then
        echo -e "  Telegram:   ${GREEN}Enabled${NC}"
    else
        echo -e "  Telegram:   ${DIM}Disabled${NC}"
    fi

    echo ""
}

#═══════════════════════════════════════════════════════════════════════
# Logs
#═══════════════════════════════════════════════════════════════════════

# Create the boot service for the installed backends (systemd, OpenRC or SysVinit)
_setup_service() {
    local _exec_start _working_dir _svc_desc _was_disabled=false
    if _both_installed; then
        _svc_desc="Paqet Combined Proxy Service (Paqet + GFK)"
        _working_dir="${INSTALL_DIR}"
        _exec_start="/usr/local/bin/paqctl start"
        rm -f "$INSTALL_DIR/bin/start-both.sh"
    elif [ "$BACKEND" = "gfw-knocker" ]; then
        _svc_desc="GFW-knocker Proxy Service"
        _working_dir="${GFK_DIR}"
        if [ "$ROLE" = "server" ]; then
            _exec_start="${INSTALL_DIR}/venv/bin/python ${GFK_DIR}/mainserver.py"
        else
            _exec_start="${INSTALL_DIR}/venv/bin/python ${GFK_DIR}/mainclient.py"
        fi
    else
        _svc_desc="Paqet Proxy Service"
        _working_dir="${INSTALL_DIR}"
        _exec_start="${INSTALL_DIR}/bin/paqet run -c ${INSTALL_DIR}/config.yaml"
    fi

    if _use_systemd; then
        local _unit="/etc/systemd/system/paqctl.service" _mode
        [ -f "$_unit" ] && ! systemctl is-enabled paqctl.service &>/dev/null && _was_disabled=true
        if _both_installed; then
            _mode="Type=oneshot
RemainAfterExit=yes
Environment=PAQCTL_IN_SERVICE=1
ExecStart=${_exec_start}
ExecStop=/usr/local/bin/paqctl stop
TimeoutStartSec=120"
        else
            _mode="Type=simple
ExecStartPre=/usr/local/bin/paqctl _apply-firewall
ExecStart=${_exec_start}
ExecStopPost=/usr/local/bin/paqctl _remove-firewall
Restart=on-failure
RestartSec=5"
        fi
        cat > "$_unit" << EOF
[Unit]
Description=${_svc_desc}
After=network-online.target
Wants=network-online.target

[Service]
${_mode}
WorkingDirectory=${_working_dir}
KillMode=mixed
KillSignal=SIGTERM
TimeoutStopSec=30
LimitNOFILE=65535
StandardOutput=journal
StandardError=journal
SyslogIdentifier=paqctl

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload 2>/dev/null || true
        # Keep the choice of a user who turned auto-start off
        [ "$_was_disabled" = true ] || systemctl enable paqctl.service 2>/dev/null || true
        log_success "Systemd service created"

    elif command -v rc-update &>/dev/null; then
        local _openrc_run _body
        _openrc_run=$(command -v openrc-run 2>/dev/null || echo "/sbin/openrc-run")
        [ -f /etc/init.d/paqctl ] && ! rc-update show default 2>/dev/null | grep -q paqctl && _was_disabled=true
        if _both_installed; then
            _body='start() {
    ebegin "Starting paqctl backends"
    PAQCTL_IN_SERVICE=1 /usr/local/bin/paqctl start
    eend $?
}

stop() {
    ebegin "Stopping paqctl backends"
    PAQCTL_IN_SERVICE=1 /usr/local/bin/paqctl stop
    eend $?
}'
        else
            _body="command=\"${_exec_start%% *}\"
command_args=\"${_exec_start#* }\"
command_background=true
directory=\"${_working_dir}\"
pidfile=\"/run/paqctl.pid\"
output_log=\"/var/log/paqctl.log\"
error_log=\"/var/log/paqctl.log\"

start_pre() {
    /usr/local/bin/paqctl _apply-firewall
}

stop_post() {
    /usr/local/bin/paqctl _remove-firewall
}"
        fi
        cat > /etc/init.d/paqctl << EOF
#!${_openrc_run}

name="paqctl"
description="${_svc_desc}"

depend() {
    need net
    after firewall
}

${_body}
EOF
        chmod +x /etc/init.d/paqctl || { log_error "Failed to make init script executable"; return 1; }
        [ "$_was_disabled" = true ] || rc-update add paqctl default &>/dev/null || true
        log_success "OpenRC service created"

    elif [ -d /etc/init.d ]; then
        local _start _stop
        if _both_installed; then
            _start='PAQCTL_IN_SERVICE=1 /usr/local/bin/paqctl start || exit 1'
            _stop='PAQCTL_IN_SERVICE=1 /usr/local/bin/paqctl stop'
        else
            _start="/usr/local/bin/paqctl _apply-firewall
        cd \"${_working_dir}\" || exit 1
        nohup ${_exec_start} >> /var/log/paqctl.log 2>&1 < /dev/null &
        _pid=\$!
        sleep 1
        if kill -0 \"\$_pid\" 2>/dev/null; then
            echo \$_pid > /run/paqctl.pid
        else
            echo \"Failed to start ${BACKEND}\"
            /usr/local/bin/paqctl _remove-firewall
            exit 1
        fi"
            _stop='if [ -f /run/paqctl.pid ]; then
            _pid=$(cat /run/paqctl.pid)
            if grep -q paqctl "/proc/$_pid/cmdline" 2>/dev/null || grep -q "'"$INSTALL_DIR"'" "/proc/$_pid/cmdline" 2>/dev/null; then
                kill "$_pid" 2>/dev/null
                _count=0
                while kill -0 "$_pid" 2>/dev/null && [ $_count -lt 10 ]; do
                    sleep 1
                    _count=$((_count + 1))
                done
                kill -0 "$_pid" 2>/dev/null && kill -9 "$_pid" 2>/dev/null
            fi
            rm -f /run/paqctl.pid
        fi
        /usr/local/bin/paqctl _remove-firewall'
        fi
        cat > /etc/init.d/paqctl << SYSV
#!/bin/bash
### BEGIN INIT INFO
# Provides:          paqctl
# Required-Start:    \$remote_fs \$network \$syslog
# Required-Stop:     \$remote_fs \$network \$syslog
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: ${_svc_desc}
### END INIT INFO

case "\$1" in
    start)
        ${_start}
        ;;
    stop)
        ${_stop}
        ;;
    restart)
        "\$0" stop
        sleep 1
        "\$0" start
        ;;
    status)
        /usr/local/bin/paqctl status
        ;;
    *)
        echo "Usage: \$0 {start|stop|restart|status}"
        exit 1
        ;;
esac
SYSV
        chmod +x /etc/init.d/paqctl || { log_error "Failed to make init script executable"; return 1; }
        if command -v update-rc.d &>/dev/null; then
            update-rc.d paqctl defaults &>/dev/null || true
        elif command -v chkconfig &>/dev/null; then
            chkconfig paqctl on 2>/dev/null || true
        fi
        log_success "SysVinit service created"

    else
        log_warn "Could not set up auto-start. You can start manually with: sudo paqctl start"
    fi
}

_setup_logrotate() {
    command -v logrotate &>/dev/null || return 0
    # copytruncate: the backends keep their log file open
    cat > /etc/logrotate.d/paqctl << 'LOGROTATE'
/var/log/paqctl.log
/var/log/paqet-backend.log
/var/log/gfk-backend.log
/var/log/xray.log
{
    daily
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
LOGROTATE
    log_success "Log rotation configured (7 days, compressed)"
}

# Bring generated files of an existing installation up to date after an update
_refresh_components() {
    [ -f "$INSTALL_DIR/settings.conf" ] || return 0
    save_settings
    if _gfk_installed && [ "$ROLE" = "client" ]; then create_gfk_client_wrapper; fi
    # Forwarding configs of older versions have no protocol, and paqet refuses to start with them
    if [ "$BACKEND" = "paqet" ] && [ "$ROLE" = "client" ] && [ "${ROUTING_MODE:-}" = "forward" ] && \
       [ -f "$INSTALL_DIR/config.yaml" ] && ! grep -q '^    protocol:' "$INSTALL_DIR/config.yaml"; then
        generate_paqet_yaml "$INSTALL_DIR/config.yaml"
    fi
    # Older turbo versions used fq, which breaks tunnel downloads
    [ -f /etc/sysctl.d/99-paqctl-turbo.conf ] && sed -i 's/^net.core.default_qdisc = fq$/net.core.default_qdisc = fq_codel/' /etc/sysctl.d/99-paqctl-turbo.conf
    _fix_send_queue
    if [ -f /etc/systemd/system/paqctl.service ] || [ -f /etc/init.d/paqctl ]; then _setup_service; fi
    [ -f /etc/logrotate.d/paqctl ] && _setup_logrotate
    if [ -f /etc/systemd/system/paqctl-watchdog.timer ] || [ -f /etc/cron.d/paqctl-watchdog ]; then
        manage_watchdog enable
    fi
    if [ -f "$INSTALL_DIR/paqctl-telegram.sh" ]; then
        telegram_generate_notify_script
        if _use_systemd && systemctl is-active paqctl-telegram.service &>/dev/null; then
            setup_telegram_service
        fi
    fi
    # 'paqctl update' has already updated these
    if [ -z "${PAQCTL_BACKENDS_DONE:-}" ] && _gfk_installed && [ -x "$INSTALL_DIR/venv/bin/python" ]; then
        update_gfk || return 1
    fi
    return 0
}

show_logs() {
    echo ""
    log_info "Showing ${BACKEND} logs (Ctrl+C to return to menu)..."
    echo ""

    # Ctrl+C ends the log view, not the menu
    trap 'trap - INT; echo ""; return 0' INT

    if _both_installed; then
        # Both backends write to their own file
        tail -f -n 50 /var/log/paqet-backend.log /var/log/gfk-backend.log 2>/dev/null
    elif command -v journalctl &>/dev/null && [ -d /run/systemd/system ]; then
        journalctl -u paqctl.service -f --no-pager -n 50
    elif [ -f /var/log/paqctl.log ]; then
        tail -f -n 50 /var/log/paqctl.log
    else
        log_warn "No logs found. Is ${BACKEND} running?"
    fi

    trap - INT
}

#═══════════════════════════════════════════════════════════════════════
# Health Check
#═══════════════════════════════════════════════════════════════════════

_check_ok()   { echo -e "  ${GREEN}✓${NC} $1"; }

_check_note() { echo -e "  ${YELLOW}!${NC} $1"; }

_check_bad()  { echo -e "  ${RED}✗${NC} $1"; issues=$((issues + 1)); }

_port_listening() { ss -tln 2>/dev/null | grep -q ":$1 "; }

# Load a page through the local SOCKS5 port
_tunnel_works() {
    local _url
    for _url in https://api.ipify.org https://www.google.com/generate_204 https://cloudflare.com/cdn-cgi/trace; do
        curl -fs -o /dev/null --max-time 15 --socks5-hostname "127.0.0.1:$1" "$_url" 2>/dev/null && return 0
    done
    return 1
}

_health_tunnel() {
    echo -e "  ${DIM}Loading a page through the tunnel...${NC}"
    if _tunnel_works "$1"; then
        _check_ok "Tunnel works: a page was loaded through 127.0.0.1:$1"
        return 0
    fi
    _check_bad "No page could be loaded through the tunnel"
    if [ "$BACKEND" = "gfw-knocker" ]; then
        echo -e "      ${DIM}- Is the server running, with the same auth code, ports and mappings?${NC}"
        echo -e "      ${DIM}- Is VIO port ${GFK_VIO_PORT:-45000} (TCP) open in the provider's firewall?${NC}"
        echo -e "      ${DIM}- If the port leads to your own panel (vless, vmess), this test does not apply: test with the panel's client${NC}"
    else
        echo -e "      ${DIM}- The server and this client must run the same paqet version (here: $(_installed_paqet_version))${NC}"
        echo -e "      ${DIM}- The key must match the server exactly${NC}"
        echo -e "      ${DIM}- The port must be open in the server provider's firewall${NC}"
        echo -e "      ${DIM}- If only large pages fail: on the SERVER run 'sudo paqctl tune' and select Standard (MTU 1200)${NC}"
    fi
    return 1
}

health_check() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  HEALTH CHECK (${BACKEND})${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""

    local issues=0 _up=false _p
    _backend_running "$BACKEND" && _up=true

    if [ "$BACKEND" = "gfw-knocker" ]; then
        if [ -f "$GFK_DIR/mainserver.py" ] && [ -f "$GFK_DIR/mainclient.py" ]; then
            _check_ok "GFW-knocker scripts found"
        else
            _check_bad "GFW-knocker scripts missing from $GFK_DIR"
        fi
        if [ -x "$INSTALL_DIR/venv/bin/python" ] && "$INSTALL_DIR/venv/bin/python" -c "import scapy; import aioquic" 2>/dev/null; then
            _check_ok "Python dependencies OK (scapy, aioquic)"
        else
            _check_bad "Python dependencies missing (venv not setup)"
        fi
        if [ -f "$GFK_DIR/parameters.py" ]; then
            _check_ok "GFK configuration found"
        else
            _check_bad "GFK configuration missing"
        fi
        if [ "$ROLE" = "server" ]; then
            if [ -f "$GFK_DIR/cert.pem" ] && [ -f "$GFK_DIR/key.pem" ]; then
                _check_ok "QUIC certificates found"
            else
                _check_bad "QUIC certificates missing"
            fi
        fi
    else
        if [ -x "$INSTALL_DIR/bin/paqet" ] && [ "$(_installed_paqet_version)" != "unknown" ]; then
            _check_ok "paqet binary works ($(_installed_paqet_version))"
        elif [ -x "$INSTALL_DIR/bin/paqet" ]; then
            _check_bad "paqet binary does not start (is libpcap installed?)"
        else
            _check_bad "paqet binary not found at $INSTALL_DIR/bin/paqet"
        fi
        if [ -f "$INSTALL_DIR/config.yaml" ]; then
            _check_ok "Configuration file found"
        else
            _check_bad "Configuration file missing"
        fi
    fi

    if [ "$_up" = true ]; then
        _check_ok "${BACKEND} is running"
    else
        _check_bad "${BACKEND} is not running"
    fi

    if [ -n "$(_firewall_rules)" ]; then
        if _firewall_ok; then
            _check_ok "Firewall rules in place"
        elif [ "$_up" = true ]; then
            _check_bad "Firewall rules missing (fix: sudo paqctl restart)"
        else
            _check_note "Firewall rules are not active while the service is stopped"
        fi
    fi

    for _p in $(_tunnel_ifaces); do
        _send_queue_ok "$_p" || _check_bad "The send queue of $_p (fq) is too short, so downloads can break off (fix: sudo paqctl restart)"
    done

    if [ "$_up" = true ]; then
        if [ "$BACKEND" = "gfw-knocker" ] && [ "$ROLE" = "server" ]; then
            for _p in ${GFK_PORT_MAPPINGS//,/ }; do
                if _port_listening "${_p##*:}"; then
                    _check_ok "Target port ${_p##*:} is listening"
                else
                    _check_bad "Nothing listens on target port ${_p##*:} (mapping $_p). Is Xray or your panel running?"
                fi
            done
        elif [ "$BACKEND" = "gfw-knocker" ]; then
            _p=$(_gfk_socks_port)
            # The port opens when the client is connected, which can take some seconds after a start
            for _ in {1..15}; do _port_listening "$_p" && break; sleep 1; done
            if _port_listening "$_p"; then
                _check_ok "Local port $_p is listening"
                # With a panel, another mapping can be the SOCKS5 one
                local _m
                for _m in ${GFK_PORT_MAPPINGS//,/ }; do
                    [ "${_m%%:*}" != "$_p" ] && curl -s -o /dev/null --max-time 10 --socks5-hostname "127.0.0.1:${_m%%:*}" https://api.ipify.org && { _p="${_m%%:*}"; break; }
                done
                _health_tunnel "$_p"
            else
                _check_bad "Local port $_p is not listening: no connection to the server yet"
            fi
        elif [ "$ROLE" = "client" ] && [ "${ROUTING_MODE:-socks5}" = "forward" ]; then
            if _port_listening "${FORWARD_PORT:-14000}"; then
                _check_ok "Forward port ${FORWARD_PORT:-14000} is listening (target: ${FORWARD_TARGET})"
            else
                _check_bad "Forward port ${FORWARD_PORT:-14000} is not listening"
            fi
        elif [ "$ROLE" = "client" ]; then
            if _port_listening "$SOCKS_PORT"; then
                _check_ok "SOCKS5 port $SOCKS_PORT is listening"
                _health_tunnel "$SOCKS_PORT"
            else
                _check_bad "SOCKS5 port $SOCKS_PORT is not listening"
            fi
        fi
    fi
    if [ "$BACKEND" = "paqet" ] && [ "${KCP_MTU:-1200}" -gt 1200 ] 2>/dev/null; then
        _check_note "MTU is ${KCP_MTU}. If pages stop halfway, select the Standard profile (MTU 1200): sudo paqctl tune"
    fi

    # Internet access without the tunnel
    if curl -s -o /dev/null --max-time 5 https://api.ipify.org || curl -s -o /dev/null --max-time 5 https://www.google.com/generate_204; then
        _check_ok "Internet connectivity: OK"
    else
        _check_note "Test sites cannot be reached without the tunnel (normal on a restricted network)"
    fi

    # Service
    if _use_systemd; then
        if systemctl is-enabled paqctl.service &>/dev/null; then
            _check_ok "Auto-start on boot: enabled"
        else
            _check_note "Auto-start on boot: disabled"
        fi
    fi

    echo ""
    if [ "$issues" -eq 0 ]; then
        echo -e "  ${GREEN}${BOLD}All checks passed!${NC}"
    else
        echo -e "  ${RED}${BOLD}$issues issue(s) found${NC}"
    fi
    echo ""
    [ "$issues" -eq 0 ]
}

#═══════════════════════════════════════════════════════════════════════
# Update
#═══════════════════════════════════════════════════════════════════════

update_gfk() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  UPDATE GFW-KNOCKER${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""

    log_info "Downloading latest GFW-knocker scripts..."
    local tmp_dir f changed=false
    tmp_dir=$(_fetch_gfk_scripts) || return 1
    for f in "$tmp_dir"/*.py; do
        diff -q "$f" "$GFK_DIR/$(basename "$f")" &>/dev/null || changed=true
    done

    local was_running=false
    is_gfk_running && was_running=true
    if [ "$changed" = true ]; then
        # Backup old scripts
        mkdir -p "$BACKUP_DIR"
        for f in "$tmp_dir"/*.py; do
            cp "$GFK_DIR/$(basename "$f")" "$BACKUP_DIR/$(basename "$f").$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
        done
        cp "$tmp_dir"/*.py "$GFK_DIR/" || { log_error "Failed to install the new scripts"; rm -rf "$tmp_dir"; return 1; }
        chmod 600 "$GFK_DIR"/*.py
        log_success "GFW-knocker scripts updated"
    else
        log_success "GFW-knocker scripts are already up to date"
    fi
    rm -rf "$tmp_dir"
    "$INSTALL_DIR/venv/bin/python" -m pip install --quiet --upgrade scapy aioquic 2>/dev/null || true

    # Regenerate client wrapper (removes legacy microsocks startup)
    [ "$ROLE" = "client" ] && create_gfk_client_wrapper
    [ "$was_running" = true ] && [ "$changed" = true ] && _restart_backend gfw-knocker
    echo ""
}

# Restart one backend without touching the other one
_restart_backend() {
    if ! _both_installed; then
        restart_paqet
    elif [ "$1" = "gfw-knocker" ]; then
        stop_gfk_backend; start_gfk_backend
    else
        stop_paqet_backend; start_paqet_backend
    fi
}

_backend_running() {
    if [ "$1" = "gfw-knocker" ]; then is_gfk_running; else is_paqet_running; fi
}

update_paqet() {
    # First this script, because the new one knows which paqet version was tested
    update_management_script
    # Then continue with the new script
    "$INSTALL_DIR/paqctl" _update-backends
    local _rc=$?
    _load_settings
    return $_rc
}

_update_backends() {
    local _rc=0
    if _gfk_installed && [ -x "$INSTALL_DIR/venv/bin/python" ]; then update_gfk || _rc=1; fi
    if _paqet_installed; then _update_paqet_binary || _rc=1; fi
    return $_rc
}

_installed_paqet_version() {
    local _v
    _v=$("$INSTALL_DIR/bin/paqet" version 2>/dev/null | awk '/^Version:/{print $2; exit}')
    printf '%s' "${_v:-unknown}"
}

_update_paqet_binary() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  UPDATE PAQET${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""

    local current target="$PAQET_VERSION_PINNED"
    current=$(_installed_paqet_version)

    echo -e "  Installed version:  ${BOLD}${current}${NC}"
    echo -e "  Tested version:     ${BOLD}${target}${NC}"
    echo -e "  ${DIM}Release notes: https://github.com/${PAQET_REPO}/releases/tag/${target}${NC}"

    if [ "$current" = "$target" ]; then
        echo ""
        log_success "paqet is up to date"
        echo ""
        _has_tty || return 0
        echo -e "  ${DIM}Options:${NC}"
        echo "  1. Force reinstall current version"
        echo "  2. Rollback to previous version"
        echo "  b. Back"
        echo ""
        local up_choice
        read -p "  Choice: " up_choice < /dev/tty || true
        case "$up_choice" in
            1) _download_and_install_binary "$target" ;;
            2) rollback_paqet ;;
        esac
        return
    fi

    echo ""
    echo -e "  ${YELLOW}${BOLD}⚠ Update the server and ALL clients together.${NC}"
    echo -e "  ${YELLOW}Different paqet versions cannot talk to each other.${NC}"
    echo -e "  You can go back with: ${BOLD}sudo paqctl rollback${NC}"
    echo ""
    local confirm=""
    read -p "  Update to ${target}? [y/N]: " confirm < /dev/tty || true
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        log_info "paqet update cancelled"
        return 0
    fi
    _download_and_install_binary "$target"
}

_download_and_install_binary() {
    local target_tag="$1" old_ver backup="" was_running=false
    is_paqet_running && was_running=true

    # Backup old binary with version tag for rollback
    if [ -f "$INSTALL_DIR/bin/paqet" ]; then
        mkdir -p "$BACKUP_DIR" || { log_error "Failed to create backup directory"; return 1; }
        old_ver=$(_installed_paqet_version)
        backup="$BACKUP_DIR/paqet.${old_ver}.$(date +%Y%m%d%H%M%S)"
        cp -p "$INSTALL_DIR/bin/paqet" "$backup" || { log_error "Failed to back up the current binary"; return 1; }
    fi

    if ! download_paqet "$target_tag" || [ "$(_installed_paqet_version)" = "unknown" ]; then
        log_error "Update failed"
        if [ -n "$backup" ]; then
            if cmp -s "$backup" "$INSTALL_DIR/bin/paqet"; then
                rm -f "$backup"
            else
                rm -f "$INSTALL_DIR/bin/paqet"
                cp -p "$backup" "$INSTALL_DIR/bin/paqet" && log_info "Previous version restored"
            fi
        fi
        [ "$was_running" = true ] && ! is_paqet_running && _restart_backend paqet
        return 1
    fi

    PAQET_VERSION="$target_tag"
    _safe_update_setting "PAQET_VERSION" "$target_tag" "$INSTALL_DIR/settings.conf"
    log_success "paqet updated to ${target_tag}"
    [ "$was_running" = true ] && _restart_backend paqet
    return 0
}

rollback_paqet() {
    echo ""
    if [ ! -d "$BACKUP_DIR" ]; then
        log_warn "No backups found"
        return 1
    fi

    local backups=()
    local i=1
    echo -e "  ${BOLD}Available binary backups:${NC}"
    echo ""
    for f in "$BACKUP_DIR"/paqet.*; do
        [ -f "$f" ] || continue
        backups+=("$f")
        local bname=$(basename "$f")
        local bsize=$(stat -c%s "$f" 2>/dev/null || stat -f%z "$f" 2>/dev/null || wc -c < "$f" 2>/dev/null || echo "?")
        echo "  $i. $bname  (${bsize} bytes)"
        i=$((i + 1))
    done

    if [ ${#backups[@]} -eq 0 ]; then
        log_warn "No binary backups found in $BACKUP_DIR"
        return 1
    fi

    echo ""
    echo "  0. Cancel"
    echo ""
    local choice=""
    read -p "  Select backup to restore [0-${#backups[@]}]: " choice < /dev/tty || true
    if [ "$choice" = "0" ] || [ -z "$choice" ]; then
        log_info "Cancelled"
        return 0
    fi
    if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt ${#backups[@]} ]; then
        log_error "Invalid choice"
        return 1
    fi

    local selected="${backups[$((choice-1))]}"
    log_info "Rolling back to: $(basename "$selected")"

    local was_running=false
    is_paqet_running && was_running=true

    # Copy first, so a full disk cannot leave us without a binary
    if ! cp "$selected" "$INSTALL_DIR/bin/paqet.new" || ! mv -f "$INSTALL_DIR/bin/paqet.new" "$INSTALL_DIR/bin/paqet"; then
        log_error "Failed to restore backup"
        rm -f "$INSTALL_DIR/bin/paqet.new"
        return 1
    fi
    chmod +x "$INSTALL_DIR/bin/paqet"

    # Verify restored binary
    if ! "$INSTALL_DIR/bin/paqet" version &>/dev/null; then
        log_warn "Restored binary failed verification (may need libpcap)"
    fi

    # Try to extract version from the filename (format: paqet.vX.Y.Z.TIMESTAMP)
    local restored_ver=""
    local _bname
    _bname=$(basename "$selected")
    # Extract version: remove 'paqet.' prefix and '.YYYYMMDDHHMMSS' timestamp suffix
    restored_ver=$(echo "$_bname" | sed 's/^paqet\.//' | sed 's/\.[0-9]\{14\}$//')
    # Validate extracted version looks reasonable
    if [ -n "$restored_ver" ] && [ "$restored_ver" != "backup" ] && [ "$restored_ver" != "$_bname" ]; then
        if _validate_version_tag "$restored_ver"; then
            PAQET_VERSION="$restored_ver"
            _safe_update_setting "PAQET_VERSION" "$restored_ver" "$INSTALL_DIR/settings.conf"
            log_info "Restored version: $restored_ver"
        else
            log_warn "Could not determine version from backup filename, keeping current version setting"
        fi
    else
        log_warn "Could not extract version from backup filename"
    fi

    log_success "Rolled back successfully"
    log_warn "The other side of the tunnel must run the same paqet version."

    if [ "$was_running" = true ]; then _restart_backend paqet; fi
}

update_management_script() {
    local update_url="https://raw.githubusercontent.com/SamNet-dev/paqctl/main/paqctl.sh"
    local tmp_script
    tmp_script=$(mktemp "/tmp/paqctl-update-XXXXXXXX") || { log_warn "Could not create a temp file"; return 0; }

    log_info "Checking for management script updates..."
    if ! curl -fsSL --max-time 60 --max-filesize 2097152 -o "$tmp_script" "$update_url" 2>/dev/null; then
        log_warn "Could not check for script updates"
        rm -f "$tmp_script"
        return 0
    fi

    # Validate: must contain our markers, be a bash script, and pass syntax check
    if head -n 1 "$tmp_script" 2>/dev/null | grep -q "^#!.*bash" && \
       grep -q "PAQET_REPO=" "$tmp_script" && \
       grep -q "create_management_script" "$tmp_script" && \
       grep -q "PAQCTL_VERSION=" "$tmp_script" && \
       bash -n "$tmp_script" 2>/dev/null; then
        local _update_output
        if _update_output=$(PAQCTL_BACKENDS_DONE=1 INSTALL_DIR="$INSTALL_DIR" bash "$tmp_script" --update-components 2>&1); then
            log_success "Management script is up to date (v$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$tmp_script" | head -1))"
        else
            log_warn "Management script update execution failed: ${_update_output:-unknown error}"
        fi
    else
        log_warn "Downloaded script failed validation, skipping"
    fi
    rm -f "$tmp_script"
}

#═══════════════════════════════════════════════════════════════════════
# Secret Key Generation
#═══════════════════════════════════════════════════════════════════════

generate_secret() {
    echo ""
    echo -e "  ${GREEN}${BOLD}New encryption key: $(_new_paqet_key)${NC}"
    echo ""
    echo -e "  ${DIM}This only prints a key. To use a new key on this server: sudo paqctl rotate-key${NC}"
    echo ""
}

#═══════════════════════════════════════════════════════════════════════
# Firewall Display
#═══════════════════════════════════════════════════════════════════════

show_firewall() {
    if [ -z "$(_firewall_rules)" ]; then
        echo ""
        log_info "Firewall rules only apply in server mode or GFK client mode"
        echo ""
        _has_tty && read -n 1 -s -r -p "  Press any key..." < /dev/tty
        return 0
    fi

    local redraw=true fw_choice _fam _rest
    while true; do
        if [ "$redraw" = true ]; then
            echo ""
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo -e "${BOLD}  FIREWALL RULES${NC}"
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo ""

            local _fw_backend="iptables"
            _is_firewalld_active && _fw_backend="firewalld"
            echo -e "  ${DIM}Firewall: ${_fw_backend}${NC}"
            echo ""
            echo -e "  ${BOLD}Required rules for ${BACKEND}:${NC}"
            echo ""
            while read -r _fam _rest; do
                # shellcheck disable=SC2086
                if _rule check "$_fam" $_rest; then
                    echo -e "  ${GREEN}✓${NC} ${_fam} ${_rest/ -m comment --comment paqctl/}"
                elif [ "$_fam" = "ipv6" ]; then
                    echo -e "  ${YELLOW}!${NC} ${_fam} ${_rest/ -m comment --comment paqctl/}  ${DIM}missing (only needed for IPv6)${NC}"
                else
                    echo -e "  ${RED}✗${NC} ${_fam} ${_rest/ -m comment --comment paqctl/}  ${DIM}MISSING${NC}"
                fi
            done <<< "$(_firewall_rules)"

            echo ""
            echo -e "  ${DIM}The service adds these rules when it starts and removes them when it stops.${NC}"
            echo ""
            echo -e "  ${BOLD}Actions:${NC}"
            echo "  1. Apply missing rules"
            echo "  2. Remove all rules"
            echo "  b. Back"
            echo ""
            redraw=false
        fi

        read -p "  Choice: " fw_choice < /dev/tty || break
        case "$fw_choice" in
            1)
                _apply_firewall
                if _firewall_ok; then log_success "Firewall rules applied"; else log_error "Some rules could not be applied"; fi
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            2)
                _remove_firewall
                log_success "Firewall rules removed until the next service start"
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            b|B) return ;;
            "") ;;
            *) echo -e "  ${RED}Invalid choice${NC}" ;;
        esac
    done
}

#═══════════════════════════════════════════════════════════════════════
# Configuration
#═══════════════════════════════════════════════════════════════════════

_change_config_gfk() {
    local input
    if [ "$ROLE" = "server" ]; then
        echo -e "${BOLD}Server public IP${NC} [${GFK_SERVER_IP}]:"
    else
        echo -e "${BOLD}Server IP${NC} [${GFK_SERVER_IP}]:"
    fi
    read -p "  IP: " input < /dev/tty || true
    GFK_SERVER_IP="${input:-$GFK_SERVER_IP}"
    _validate_ip "$GFK_SERVER_IP" || { log_error "Invalid IP address"; GFK_SERVER_IP=""; return 1; }

    local _ports="GFK_VIO_PORT:VIO_TCP_port_of_the_server:45000 GFK_QUIC_PORT:QUIC_port_of_the_server:25000"
    [ "$ROLE" = "client" ] && _ports="$_ports GFK_VIO_CLIENT_PORT:Local_VIO_client_port:40000 GFK_QUIC_CLIENT_PORT:Local_QUIC_client_port:20000"
    local _item _name _label _default
    for _item in $_ports; do
        IFS=: read -r _name _label _default <<< "$_item"
        _default="${!_name:-$_default}"
        echo -e "${BOLD}${_label//_/ }${NC} [${_default}]:"
        read -p "  Port: " input < /dev/tty || true
        _validate_port "${input:-$_default}" || { log_error "Invalid port number"; return 1; }
        printf -v "$_name" '%s' "${input:-$_default}"
    done

    if [ -z "$GFK_AUTH_CODE" ] && [ "$ROLE" = "server" ]; then
        GFK_AUTH_CODE=$(openssl rand -hex 8 2>/dev/null)
        echo ""
        echo -e "${GREEN}${BOLD}  Generated Auth Code: ${GFK_AUTH_CODE}${NC}"
        echo -e "${YELLOW}  IMPORTANT: Save this code! Clients need it to connect.${NC}"
    fi
    echo -e "${BOLD}Auth code${NC}${GFK_AUTH_CODE:+ [Enter to keep]}:"
    _ask_secret GFK_AUTH_CODE "$GFK_AUTH_CODE" "Code" || return 1

    echo -e "${BOLD}Port mappings${NC} (same on server and client) [${GFK_PORT_MAPPINGS:-14000:443}]:"
    read -p "  Mappings: " input < /dev/tty || true
    input="${input:-${GFK_PORT_MAPPINGS:-14000:443}}"
    _validate_mappings "$input" || { log_error "Invalid mappings. Example: 14000:443,15000:2096"; return 1; }
    if [ "$ROLE" = "server" ] && [[ ",$input," == *":${GFK_VIO_PORT},"* ]]; then
        log_error "The VIO port (${GFK_VIO_PORT}) cannot be a target port in the mappings, because direct access to it is blocked."
        return 1
    fi
    # The SOCKS5 mapping keeps its server port when only the client port changes
    local _socks_target="${GFK_SOCKS_PORT:-}"
    if [ -z "$_socks_target" ] && [[ ",$GFK_PORT_MAPPINGS," == *",${GFK_SOCKS_VIO_PORT:-none}:"* ]]; then
        _socks_target=",$GFK_PORT_MAPPINGS,"
        _socks_target="${_socks_target#*,${GFK_SOCKS_VIO_PORT}:}"
        _socks_target="${_socks_target%%,*}"
    fi
    GFK_PORT_MAPPINGS="$input"
    if [[ ",$GFK_PORT_MAPPINGS," != *",${GFK_SOCKS_VIO_PORT:-none}:${_socks_target:-none},"* ]]; then
        GFK_SOCKS_VIO_PORT=""
        if [ -n "$_socks_target" ] && [[ ",$GFK_PORT_MAPPINGS," =~ ,([0-9]+):${_socks_target}, ]]; then
            GFK_SOCKS_VIO_PORT="${BASH_REMATCH[1]}"
        fi
    fi

    echo -e "${BOLD}Outgoing TCP flags${NC} [${GFK_TCP_FLAGS:-AP}]:"
    echo -e "  ${DIM}Must include A(ACK) and P(PSH), or the other side ignores the packets (default: AP)${NC}"
    echo -e "  ${DIM}Optional extra flags: S(SYN) R(RST) F(FIN) U(URG) E(ECE) C(CWR)${NC}"
    read -p "  Flags: " input < /dev/tty || true
    input="${input:-${GFK_TCP_FLAGS:-AP}}"
    _validate_gfk_flags "$input" || { log_error "Invalid flags. Use uppercase letters and include A and P (e.g. AP)"; return 1; }
    GFK_TCP_FLAGS="$input"
}

_ask_paqet_flags() {
    local input
    echo -e "${BOLD}TCP local flag${NC} [${PAQET_TCP_LOCAL_FLAG:-PA}]:"
    echo -e "  ${DIM}Controls TCP flags on outgoing packets (default: PA = PSH+ACK)${NC}"
    echo -e "  ${DIM}Valid flags: S(SYN) A(ACK) P(PSH) R(RST) F(FIN) U(URG) E(ECE) C(CWR)${NC}"
    echo -e "  ${DIM}Multiple values: PA,A (tries PA first, then A)${NC}"
    read -p "  Flag: " input < /dev/tty || true
    if [ -n "$input" ] && ! [[ "$input" =~ ^[FSRPAUEC]+(,[FSRPAUEC]+)*$ ]]; then
        log_warn "Invalid flags. Use: FSRPAUEC (e.g., PA or PA,A). Keeping current value."
        input=""
    fi
    [ -n "$input" ] && PAQET_TCP_LOCAL_FLAG="$input"

    echo -e "${BOLD}TCP remote flag${NC} [${PAQET_TCP_REMOTE_FLAG:-PA}]:"
    echo -e "  ${DIM}Controls expected TCP flags on incoming packets (default: PA)${NC}"
    echo -e "  ${DIM}Should match the server/client counterpart's local flag${NC}"
    read -p "  Flag: " input < /dev/tty || true
    if [ -n "$input" ] && ! [[ "$input" =~ ^[FSRPAUEC]+(,[FSRPAUEC]+)*$ ]]; then
        log_warn "Invalid flags. Use: FSRPAUEC (e.g., PA or PA,A). Keeping current value."
        input=""
    fi
    [ -n "$input" ] && PAQET_TCP_REMOTE_FLAG="$input"
    return 0
}

change_config() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  CHANGE CONFIGURATION${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  ${YELLOW}This changes the ${BACKEND} settings and restarts ${BACKEND}.${NC}"
    echo ""
    local confirm="" role_choice=""
    read -p "  Continue? [y/N]: " confirm < /dev/tty || true
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        return 0
    fi

    # Before the role changes, because each role runs another program
    local was_running=false
    is_running && was_running=true

    echo ""
    echo -e "${BOLD}Select role${NC} [current: ${ROLE}]:"
    echo "  1. Server"
    echo "  2. Client"
    echo ""
    read -p "  Enter choice [1/2, Enter keeps current]: " role_choice < /dev/tty || true
    case "$role_choice" in
        1) ROLE="server" ;;
        2) ROLE="client" ;;
    esac

    # Ask first. Nothing is stopped or changed until every answer is valid.
    local _ok=true
    if [ "$BACKEND" = "gfw-knocker" ]; then
        _change_config_gfk || _ok=false
    else
        _ask_paqet_config && _ask_paqet_flags || _ok=false
    fi
    if [ "$_ok" = false ]; then
        _load_settings
        log_warn "Nothing was changed. The previous configuration is still active."
        return 1
    fi

    # Stop with the old settings, because they hold the old role and ports
    [ "$was_running" = true ] && "$INSTALL_DIR/paqctl" stop
    _remove_all_paqctl_firewall_rules

    if [ "$BACKEND" = "gfw-knocker" ]; then
        # Our own Xray must listen on the mapped port. A panel is left alone.
        if [ "$ROLE" = "server" ] && { ! check_xray_installed || _own_xray_only; }; then
            setup_xray_for_gfk || _ok=false
        fi
        [ "$_ok" = true ] && { generate_gfk_certs && generate_gfk_config || _ok=false; }
        [ "$ROLE" = "client" ] && create_gfk_client_wrapper
    else
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || _ok=false
    fi
    if [ "$_ok" = false ]; then
        _load_settings
        [ "$was_running" = true ] && start_paqet
        return 1
    fi
    save_settings || return 1
    _sync_other_backend
    _setup_service
    log_success "Configuration updated"
    if [ "$was_running" = true ]; then start_paqet; fi
}

#═══════════════════════════════════════════════════════════════════════
# Backup & Restore
#═══════════════════════════════════════════════════════════════════════

backup_config() {
    (umask 077; mkdir -p "$BACKUP_DIR")
    chmod 700 "$BACKUP_DIR" 2>/dev/null
    local ts=$(date +%Y%m%d%H%M%S)
    local backup_file="$BACKUP_DIR/paqctl-backup-${ts}.tar.gz"
    local _f _files=()
    for _f in $_BACKUP_FILES; do
        [ -f "$INSTALL_DIR/$_f" ] && _files+=("$_f")
    done

    if [ ${#_files[@]} -eq 0 ] || ! (umask 077; tar -czf "$backup_file" -C "$INSTALL_DIR" "${_files[@]}" 2>/dev/null); then
        log_error "Failed to create backup archive"
        rm -f "$backup_file"
        return 1
    fi
    echo ""
    log_success "Backup saved to: $backup_file"
    echo ""
}

restore_config() {
    echo ""
    if [ ! -d "$BACKUP_DIR" ] || [ -z "$(ls -A "$BACKUP_DIR"/*.tar.gz 2>/dev/null)" ]; then
        log_warn "No backups found in $BACKUP_DIR"
        return 1
    fi

    echo -e "${BOLD}Available backups:${NC}"
    echo ""
    local i=1 f choice=""
    local backups=()
    for f in "$BACKUP_DIR"/*.tar.gz; do
        backups+=("$f")
        echo "  $i. $(basename "$f")"
        i=$((i + 1))
    done
    echo ""
    echo "  0. Cancel"
    echo ""
    read -p "  Select backup [0-${#backups[@]}]: " choice < /dev/tty || true
    if [ "$choice" = "0" ] || [ -z "$choice" ]; then
        log_info "Cancelled"
        return 0
    fi
    if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt ${#backups[@]} ]; then
        log_error "Invalid choice"
        return 1
    fi

    local selected="${backups[$((choice-1))]}"
    log_info "Restoring from: $(basename "$selected")"

    # Unpack to a private folder and take only the files that a backup contains
    local tmp_dir
    tmp_dir=$(mktemp -d "$INSTALL_DIR/restore.XXXXXXXX") || { log_error "Failed to create temp folder"; return 1; }
    if ! (umask 077; tar -xzf "$selected" -C "$tmp_dir" --no-same-owner 2>/dev/null || tar -xzf "$selected" -C "$tmp_dir" 2>/dev/null) || \
       [ ! -f "$tmp_dir/settings.conf" ] || [ -L "$tmp_dir/settings.conf" ]; then
        log_error "Backup archive is damaged. Nothing was changed."
        rm -rf "$tmp_dir"
        return 1
    fi

    local was_running=false
    is_running && was_running=true
    [ "$was_running" = true ] && stop_paqet
    _remove_all_paqctl_firewall_rules

    for f in $_BACKUP_FILES; do
        if [ -f "$tmp_dir/$f" ] && [ ! -L "$tmp_dir/$f" ] && [ -d "$(dirname "$INSTALL_DIR/$f")" ]; then
            cp "$tmp_dir/$f" "$INSTALL_DIR/$f"
            chown root:root "$INSTALL_DIR/$f" 2>/dev/null
            chmod 600 "$INSTALL_DIR/$f"
        fi
    done
    rm -rf "$tmp_dir"

    _load_settings
    if _gfk_installed && [ "$ROLE" = "server" ] && _own_xray_only; then
        # Our own Xray must listen on the restored port
        if setup_xray_for_gfk; then save_settings; else log_warn "Xray does not listen on the restored port. Run: sudo paqctl config"; fi
    fi
    # Older backups do not contain the GFK config
    _gfk_installed && [ -n "$GFK_AUTH_CODE" ] && generate_gfk_config
    _setup_service
    log_success "Configuration restored"

    if [ "$was_running" = true ]; then start_paqet; fi
}

#═══════════════════════════════════════════════════════════════════════
# Diagnostics, Monitoring, Security & Maintenance
#═══════════════════════════════════════════════════════════════════════

show_active_clients() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  RECENT CLIENTS${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    _load_settings
    if [ "$ROLE" != "server" ]; then
        log_warn "This list is only available on the server."
        return 0
    fi
    if [ "$BACKEND" = "gfw-knocker" ]; then
        log_warn "GFW-knocker does not record client addresses, so there is no list for this backend."
        return 0
    fi
    # Raw-socket tunnels do not show up in 'ss' or 'netstat', so read the paqet log
    local _log
    if [ -s /var/log/paqet-backend.log ] && _both_installed; then
        _log=$(tail -n 5000 /var/log/paqet-backend.log 2>/dev/null)
    elif _use_systemd; then
        _log=$(journalctl -u paqctl.service --no-pager -n 5000 -o short-iso 2>/dev/null)
    else
        _log=$(tail -n 5000 /var/log/paqctl.log 2>/dev/null)
    fi
    local _list
    _list=$(echo "$_log" | sed -n 's/.*accepted new connection from \(.*\):[0-9]* (local.*/\1/p' | sort | uniq -c | sort -rn | head -30)
    echo -e "  ${BOLD}Port:${NC} ${LISTEN_PORT:-8443}"
    echo ""
    if [ -z "$_list" ]; then
        echo "  No client connected in the recent log."
    else
        echo -e "  ${YELLOW}Connections  Client IP${NC}  ${DIM}(from the recent log, not only live ones)${NC}"
        echo "$_list" | awk '{printf "  %11s  %s\n", $1, $2}'
    fi
    echo ""
}

run_speedtest() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  INTERNET SPEED TEST${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  ${DIM}This tests the direct connection of this machine, not the tunnel.${NC}"
    if command -v speedtest-cli &>/dev/null; then
        log_info "Running speedtest-cli..."
        speedtest-cli --simple 2>/dev/null && { echo ""; return 0; }
        log_warn "speedtest-cli failed, using Cloudflare instead."
    elif command -v speedtest &>/dev/null; then
        log_info "Running Ookla speedtest..."
        speedtest 2>/dev/null && { echo ""; return 0; }
        log_warn "Ookla speedtest failed, using Cloudflare instead."
    fi
    log_info "Downloading 25 MB from Cloudflare..."
    local _bps
    _bps=$(curl -fs -o /dev/null --max-time 60 -w '%{speed_download}' "https://speed.cloudflare.com/__down?bytes=25000000" 2>/dev/null)
    if [ -n "$_bps" ] && [ "${_bps%%.*}" -gt 0 ] 2>/dev/null; then
        echo "$_bps" | awk '{printf "  Download speed: %.1f Mbit/s (%.1f MB/s)\n", $1*8/1000000, $1/1000000}'
    else
        log_warn "Speed test failed. Cloudflare may be unreachable."
        return 1
    fi
    echo ""
}

check_proxy_routing() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  DNS LEAK & PROXY ROUTING VERIFICATION${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    _load_settings
    if [ "$ROLE" != "client" ]; then
        log_warn "Run this on the client. The server has no local proxy to test."
        return 0
    fi
    if [ "$BACKEND" = "paqet" ] && [ "${ROUTING_MODE:-socks5}" = "forward" ]; then
        log_warn "Port forwarding mode has no SOCKS5 proxy to test. Test your target on port ${FORWARD_PORT:-14000}."
        return 0
    fi
    local socks_port="${SOCKS_PORT:-1080}"
    [ "$BACKEND" = "gfw-knocker" ] && socks_port=$(_gfk_socks_port)

    echo -e "  ${BOLD}1. Checking Direct Public IP (ISP):${NC}"
    local direct_ip=$(curl -s --max-time 5 https://api.ipify.org 2>/dev/null || echo "failed")
    echo -e "     Direct IP: ${YELLOW}${direct_ip}${NC}"
    echo ""

    echo -e "  ${BOLD}2. Checking Proxy Tunnel IP (via SOCKS5 127.0.0.1:$socks_port):${NC}"
    local proxy_ip
    proxy_ip=$(curl -s --max-time 20 --socks5-hostname "127.0.0.1:$socks_port" https://api.ipify.org 2>/dev/null)
    if [ -z "$proxy_ip" ]; then
        echo -e "     Proxy IP:  ${RED}failed/unreachable${NC}"
        log_warn "No answer through the tunnel on port $socks_port. Run: sudo paqctl health"
        echo ""
        return 1
    elif [ "$proxy_ip" = "$direct_ip" ]; then
        echo -e "     Proxy IP:  ${YELLOW}${proxy_ip}${NC}"
        log_warn "Proxy IP matches the direct IP, so traffic does not leave through another server."
    else
        echo -e "     Proxy IP:  ${GREEN}${proxy_ip}${NC}"
        log_success "Proxy routing verified! Traffic is tunneling properly."
    fi
    echo ""
    echo -e "  ${BOLD}3. Checking DNS Resolution via Proxy:${NC}"
    local dns_ip
    dns_ip=$(curl -sL --max-time 20 --socks5-hostname "127.0.0.1:$socks_port" https://edns.ip-api.com/json 2>/dev/null | \
        sed -n 's/.*"dns"[^}]*"ip"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    if [ -n "$dns_ip" ]; then
        echo -e "     DNS Resolver IP via tunnel: ${GREEN}${dns_ip}${NC}"
        echo -e "     ${DIM}Apps that use socks5h (remote DNS) resolve names on the server.${NC}"
    else
        echo -e "     ${DIM}DNS check endpoint unreachable or timed out.${NC}"
    fi
    echo ""
}

manage_ip_ban() {
    local action="$1"
    local target_ip="$2"

    if [ -z "$action" ]; then
        echo ""
        echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
        echo -e "${BOLD}  IP BAN MANAGER${NC}"
        echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
        echo ""
        echo "  1. Ban an IP address (Drop traffic)"
        echo "  2. Unban an IP address"
        echo "  3. List currently banned IPs"
        echo "  b. Back"
        echo ""
        local ban_choice
        read -p "  Choice: " ban_choice < /dev/tty || return
        case "$ban_choice" in
            1)
                read -p "  Enter IP address to ban: " target_ip < /dev/tty
                [ -z "$target_ip" ] && return
                action="ban"
                ;;
            2)
                read -p "  Enter IP address to unban: " target_ip < /dev/tty
                [ -z "$target_ip" ] && return
                action="unban"
                ;;
            3)
                action="list"
                ;;
            *) return ;;
        esac
    fi

    if [ "$action" = "list" ] || [ "$target_ip" = "list" ] || [ -z "$target_ip" ]; then
        echo ""
        echo -e "  ${YELLOW}Currently blocked IPs:${NC}"
        if _is_firewalld_active; then
            firewall-cmd --direct --get-all-rules 2>/dev/null | grep -E "INPUT.* -s .*DROP" || echo "  None."
        elif command -v iptables &>/dev/null; then
            iptables -S INPUT 2>/dev/null | grep -E -- "-s .*-j DROP" || echo "  None."
        fi
        echo ""
        return
    fi

    if ! _validate_ip "$target_ip"; then
        log_error "Invalid IPv4 address: ${target_ip:-(empty)}"
        return 1
    fi

    local _tagged="-s $target_ip -m comment --comment paqctl-ban -j DROP"
    if [ "$action" = "ban" ]; then
        # shellcheck disable=SC2086
        if _rule check ipv4 filter INPUT $_tagged; then
            log_info "IP $target_ip is already banned."
        elif _rule add ipv4 filter INPUT $_tagged; then
            log_success "IP $target_ip is banned: normal connections to this machine are dropped."
        else
            log_error "Could not add the firewall rule."
            return 1
        fi
        log_warn "A ban does not stop tunnel clients: the tunnel reads packets before the firewall does."
        log_warn "To lock out a tunnel client, change the key: sudo paqctl rotate-key"
    elif [ "$action" = "unban" ]; then
        # shellcheck disable=SC2086
        _rule remove ipv4 filter INPUT $_tagged
        # Rules from older versions have no comment
        _rule remove ipv4 filter INPUT -s "$target_ip" -j DROP
        log_success "IP $target_ip has been unbanned."
    fi
}

rotate_key() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  ONE-CLICK ENCRYPTION KEY / AUTH CODE ROTATION${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    _load_settings
    if [ "$ROLE" != "server" ]; then
        log_warn "Key rotation is performed on the server. On clients, use 'Change configuration' or 'Config Import'."
        return 1
    fi
    echo -e "  ${YELLOW}⚠️ WARNING: Rotating the encryption key / auth code will disconnect${NC}"
    echo -e "  ${YELLOW}   all currently connected clients until they update their key!${NC}"
    echo ""
    local confirm=""
    read -p "  Are you sure you want to rotate credentials? [y/N]: " confirm < /dev/tty || return
    [[ ! "$confirm" =~ ^[yY]$ ]] && { log_info "Rotation cancelled."; return; }

    local _new _name _old_key="$ENCRYPTION_KEY" _old_auth="$GFK_AUTH_CODE" _ok=true
    if [ "$BACKEND" = "gfw-knocker" ]; then
        _name="Auth Code"
        _new=$(openssl rand -hex 8 2>/dev/null)
    else
        _name="Encryption Key"
        _new=$(_new_paqet_key)
    fi
    if [ ${#_new} -lt 16 ]; then
        log_error "Could not generate a new key. Nothing was changed."
        return 1
    fi
    if [ "$BACKEND" = "gfw-knocker" ]; then
        GFK_AUTH_CODE="$_new"
        generate_gfk_config || _ok=false
    else
        ENCRYPTION_KEY="$_new"
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || _ok=false
    fi
    if [ "$_ok" = false ] || ! save_settings; then
        ENCRYPTION_KEY="$_old_key"; GFK_AUTH_CODE="$_old_auth"
        log_error "Rotation failed. The old key is still active."
        return 1
    fi
    if _backend_running "$BACKEND"; then
        _restart_backend "$BACKEND" || return 1
    fi
    log_success "${_name} rotated. The old one no longer works."
    echo -e "  ${GREEN}${BOLD}New ${_name}: ${_new}${NC}"
    export_config_string
}

system_cleanup() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  SYSTEM MAINTENANCE & CLEANUP${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    log_info "Cleaning up paqctl logs and temporary files..."
    rm -f /var/log/paqctl*.gz /var/log/paqctl*.old /var/log/paqet-backend*.gz /var/log/gfk-backend*.gz 2>/dev/null || true
    rm -f /tmp/paqctl-update-* /tmp/paqet-download-* "$INSTALL_DIR"/.tg_curl.* 2>/dev/null || true
    rm -rf /tmp/paqet-extract-* /tmp/paqet-update-* 2>/dev/null || true
    log_success "Old paqctl log archives and temporary files removed."

    sync && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null && log_success "PageCache, dentries, and inodes freed."
    echo ""
    log_success "System cleanup completed!"
    echo ""
}

export_config_string() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  CONFIG EXPORT / STRING SHARING${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    _load_settings
    local raw_str _proto _ip
    if [ "$BACKEND" = "gfw-knocker" ]; then
        _proto="gfk"
        _ip="$GFK_SERVER_IP"
        [ "$ROLE" = "server" ] && _ip=$(_public_ip "$_ip")
        raw_str="gfk|${_ip}|${GFK_AUTH_CODE}|${GFK_PORT_MAPPINGS:-14000:443}|$(_gfk_socks_port)"
        # Only added when needed, so older versions can still read the usual string
        local _extra="${GFK_VIO_PORT:-45000}|${GFK_QUIC_PORT:-25000}|${GFK_TCP_FLAGS:-AP}|${KCP_MTU:-1200}"
        [ "$_extra" = "45000|25000|AP|1200" ] || raw_str="${raw_str}|${_extra}"
        echo -e "  ${BOLD}Shareable GFK Client String:${NC}"
    else
        _proto="paqet"
        local port="${LISTEN_PORT:-8443}"
        if [ "$ROLE" = "server" ]; then
            _ip=$(_public_ip "$LOCAL_IP")
        else
            _ip="${REMOTE_SERVER%:*}"
            port="${REMOTE_SERVER##*:}"
        fi
        if [ -z "$ENCRYPTION_KEY" ]; then
            log_error "No encryption key found. Run: sudo paqctl config"
            return 1
        fi
        raw_str="paqet|${_ip}|${port}|${ENCRYPTION_KEY}|${SOCKS_PORT:-1080}|${ROUTING_MODE:-socks5}|${FORWARD_PORT:-14000}|${FORWARD_TARGET:-127.0.0.1:80}|${KCP_PROFILE:-standard}|${KCP_MTU:-1200}"
        echo -e "  ${BOLD}Shareable Paqet Client String (v2 format):${NC}"
    fi
    echo -e "  ${GREEN}${_proto}://$(printf '%s' "$raw_str" | base64 | tr -d '\r\n')${NC}"
    echo ""
    if [ "$_proto" = "paqet" ]; then
        echo -e "  paqet version here: ${BOLD}$(_installed_paqet_version)${NC} ${YELLOW}(clients must run the same version)${NC}"
    fi
    echo -e "  ${DIM}You can copy this string and use 'Import Config' on client devices.${NC}"
    echo ""
}

import_config_string() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  CONFIG IMPORT FROM STRING${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    _load_settings
    if [ "$ROLE" = "server" ]; then
        log_error "This machine is a server. Import the string on the client, or change the role first: sudo paqctl config"
        return 1
    fi
    local input_str
    read -r -p "  Paste config string (paqet://... or gfk://...): " input_str < /dev/tty || return
    input_str="${input_str//[[:space:]]/}"
    [ -z "$input_str" ] && return

    local proto="${input_str%%://*}" b64 decoded
    if [ "$proto" != "paqet" ] && [ "$proto" != "gfk" ]; then
        log_error "Unknown string (expected paqet:// or gfk://)"
        return 1
    fi
    b64=$(printf '%s' "${input_str#*://}" | tr -d '=' | tr '_-' '/+')
    while [ $(( ${#b64} % 4 )) -ne 0 ]; do b64="${b64}="; done
    decoded=$(printf '%s' "$b64" | base64 -d 2>/dev/null | tr -d '\0')
    if [[ "$decoded" != "$proto|"* ]] || [[ "$decoded" == *$'\n'* ]]; then
        log_error "Invalid or corrupted config string."
        return 1
    fi

    local _f
    IFS='|' read -r -a _f <<< "$decoded"
    if [ "$proto" = "paqet" ]; then
        if ! _paqet_installed; then
            log_error "This string needs the paqet backend, which is not installed here."
            return 1
        fi
        # Old strings hold IP:PORT in one field
        [[ "${_f[1]}" =~ :[0-9]+$ ]] && [[ "${_f[1]}" != *: ]] && _validate_hostport "${_f[1]}" && \
            _f=("paqet" "${_f[1]%:*}" "${_f[1]##*:}" "${_f[@]:2}")
        local _server="${_f[1]}:${_f[2]}" _key="${_f[3]}" _socks="${_f[4]:-1080}" _rmode="${_f[5]:-socks5}"
        local _fport="${_f[6]:-14000}" _ftgt="${_f[7]:-127.0.0.1:80}" _profile="${_f[8]:-standard}" _mtu="${_f[9]:-1200}"
        if ! _validate_hostport "$_server" || ! _validate_secret "$_key" || ! _validate_port "$_socks" || \
           ! [[ "$_rmode" =~ ^(socks5|forward)$ ]] || ! _validate_port "$_fport" || ! _validate_hostport "$_ftgt" || \
           ! [[ "$_profile" =~ ^(standard|highloss|cdntunnel|gaming)$ ]] || \
           ! [[ "$_mtu" =~ ^[0-9]{3,4}$ ]] || [ "$_mtu" -lt 500 ] || [ "$_mtu" -gt 1500 ]; then
            log_error "The config string contains an invalid value. Nothing was changed."
            return 1
        fi
        log_info "Importing Paqet Client Config (Server: $_server)..."
        if [[ "${KCP_MTU:-}" =~ ^[0-9]+$ ]] && [ "$KCP_MTU" -gt 0 ] && [ "$KCP_MTU" -lt "$_mtu" ]; then
            log_info "Keeping the lower local MTU (${KCP_MTU}) instead of ${_mtu}. Set it on the server too if downloads fail."
            _mtu="$KCP_MTU"
        fi
        local _profile_mtu
        _apply_kcp_profile "$_profile"
        REMOTE_SERVER="$_server"; ENCRYPTION_KEY="$_key"; SOCKS_PORT="$_socks"; KCP_MTU="$_mtu"
        ROUTING_MODE="$_rmode"; FORWARD_PORT="$_fport"; FORWARD_TARGET="$_ftgt"

        if [ -z "$INTERFACE" ] || [ -z "$LOCAL_IP" ] || [ -z "$GATEWAY_MAC" ]; then
            detect_network
            INTERFACE="${DETECTED_IFACE:-$INTERFACE}"
            LOCAL_IP="${DETECTED_IP:-$LOCAL_IP}"
            GATEWAY_MAC="${DETECTED_GW_MAC:-$GATEWAY_MAC}"
        fi
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || { _load_settings; return 1; }
        save_settings || return 1
        log_success "Paqet client configuration imported! Restarting service..."
        echo -e "  paqet version here: ${BOLD}$(_installed_paqet_version)${NC} ${YELLOW}(the server must run the same version)${NC}"
        _restart_backend paqet
    else
        if ! _gfk_installed; then
            log_error "This string needs the gfw-knocker backend, which is not installed here."
            return 1
        fi
        local _ip="${_f[1]}" _auth="${_f[2]}" _map="${_f[3]:-14000:443}"
        local _socks="${_f[4]:-${_map%%:*}}" _vio="${_f[5]:-45000}" _quic="${_f[6]:-25000}" _flags="${_f[7]:-AP}" _mtu="${_f[8]:-1200}"
        if ! _validate_ip "$_ip" || ! _validate_secret "$_auth" || ! _validate_mappings "$_map" || ! _validate_port "$_socks" || \
           ! _validate_port "$_vio" || ! _validate_port "$_quic" || ! _validate_gfk_flags "$_flags" || \
           ! [[ "$_mtu" =~ ^[0-9]{3,4}$ ]] || [ "$_mtu" -gt 1500 ]; then
            log_error "The config string contains an invalid value. Nothing was changed."
            return 1
        fi
        # Older versions always wrote 14000 here, also when no mapping used it
        [[ ",$_map," == *",${_socks}:"* ]] || _socks="${_map%%:*}"
        log_info "Importing GFK Client Config (Server: $_ip)..."
        GFK_SERVER_IP="$_ip"; GFK_AUTH_CODE="$_auth"; GFK_PORT_MAPPINGS="$_map"; GFK_SOCKS_VIO_PORT="$_socks"
        GFK_VIO_PORT="$_vio"; GFK_QUIC_PORT="$_quic"; GFK_TCP_FLAGS="$_flags"
        if ! [[ "${KCP_MTU:-}" =~ ^[0-9]+$ ]] || [ "$_mtu" -lt "$KCP_MTU" ]; then KCP_MTU="$_mtu"; fi
        generate_gfk_config || { _load_settings; return 1; }
        save_settings || return 1
        log_success "GFK client configuration imported! Restarting service..."
        _restart_backend gfw-knocker
    fi
    echo ""
}

#═══════════════════════════════════════════════════════════════════════
# Telegram Integration
#═══════════════════════════════════════════════════════════════════════

# Secure Telegram API curl - writes token to temp file to avoid /proc exposure
_telegram_api_curl() {
    local endpoint="$1"
    shift
    local _tg_tmp
    _tg_tmp=$(mktemp "${INSTALL_DIR}/.tg_curl.XXXXXXXX") || return 1
    chmod 600 "$_tg_tmp" 2>/dev/null
    printf 'url = "https://api.telegram.org/bot%s/%s"\n' "$TELEGRAM_BOT_TOKEN" "$endpoint" > "$_tg_tmp"
    local _result
    _result=$(curl -s --max-time 10 --max-filesize 1048576 -K "$_tg_tmp" "$@" 2>/dev/null)
    local _exit=$?
    rm -f "$_tg_tmp"
    [ $_exit -eq 0 ] && echo "$_result"
    return $_exit
}

escape_telegram_markdown() {
    local text="$1"
    text="${text//\\/\\\\}"
    text="${text//\*/\\*}"
    text="${text//_/\\_}"
    text="${text//\`/\\\`}"
    text="${text//\[/\\[}"
    text="${text//\]/\\]}"
    echo "$text"
}

telegram_send_message() {
    local message="$1"
    { [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$TELEGRAM_CHAT_ID" ]; } && return 1
    local label="${TELEGRAM_SERVER_LABEL:-$(hostname 2>/dev/null || echo 'unknown')}"
    label=$(escape_telegram_markdown "$label")
    local _ip=$(curl -s --max-time 3 https://api.ipify.org 2>/dev/null || echo "")
    if [ -n "$_ip" ]; then
        message="[${label} | ${_ip}] ${message}"
    else
        message="[${label}] ${message}"
    fi
    local response
    response=$(_telegram_api_curl "sendMessage" \
        -X POST \
        --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" \
        --data-urlencode "text=$message" \
        --data-urlencode "parse_mode=Markdown")
    [ $? -ne 0 ] && return 1
    echo "$response" | grep -q '"ok":true' && return 0
    return 1
}

telegram_get_chat_id() {
    local response
    response=$(_telegram_api_curl "getUpdates")
    [ -z "$response" ] && return 1
    echo "$response" | grep -q '"ok":true' || return 1
    local chat_id=""
    if command -v python3 &>/dev/null; then
        chat_id=$(python3 -c "
import json,sys
try:
    d=json.loads(sys.stdin.read())
    ids=[u['message']['chat']['id'] for u in d.get('result',[]) if 'message' in u]
    if ids:
        print(ids[-1])
except: pass
" <<< "$response" 2>/dev/null)
    fi
    if [ -z "$chat_id" ]; then
        chat_id=$(echo "$response" | grep -o '"chat"[[:space:]]*:[[:space:]]*{[[:space:]]*"id"[[:space:]]*:[[:space:]]*-\?[0-9]\+' | grep -o -- '-\?[0-9]\+$' | tail -1 2>/dev/null)
    fi
    if [ -n "$chat_id" ] && echo "$chat_id" | grep -qE '^-?[0-9]+$'; then
        TELEGRAM_CHAT_ID="$chat_id"
        return 0
    fi
    return 1
}

telegram_build_report() {
    local report="📊 *${BACKEND} Status Report*"$'\n'
    report+="🕐 $(date '+%Y-%m-%d %H:%M %Z')"$'\n\n'

    if _backend_running "$BACKEND"; then
        report+="✅ Status: Running"$'\n'
    else
        report+="❌ Status: Stopped"$'\n'
    fi
    report+="📡 Role: ${ROLE}"$'\n'
    if [ "$BACKEND" = "gfw-knocker" ]; then
        report+="🔌 VIO port: ${GFK_VIO_PORT:-45000}"$'\n'
    else
        report+="📦 Version: $(_installed_paqet_version)"$'\n'
        if [ "$ROLE" = "server" ]; then
            report+="🔌 Port: ${LISTEN_PORT}"$'\n'
        else
            report+="🔗 Server: $(escape_telegram_markdown "$REMOTE_SERVER")"$'\n'
            if [ "${ROUTING_MODE:-socks5}" = "forward" ]; then
                report+="↪️ Forward: port ${FORWARD_PORT}"$'\n'
            else
                report+="🧦 SOCKS: port ${SOCKS_PORT}"$'\n'
            fi
        fi
    fi
    if [ -n "$(_firewall_rules)" ]; then
        if _firewall_ok; then
            report+="🛡 Firewall: Rules active"$'\n'
        else
            report+="⚠️ Firewall: Rules missing"$'\n'
        fi
    fi

    local pid cpu_mem
    pid=$(_backend_pid "$BACKEND")
    if [ -n "$pid" ]; then
        report+="⏱ Uptime: $(_process_uptime "$pid")"$'\n'
        cpu_mem=$(ps -p "$pid" -o %cpu=,%mem= 2>/dev/null | head -1)
        [ -n "$cpu_mem" ] && report+="💻 CPU: $(echo "$cpu_mem" | awk '{print $1}')% | RAM: $(echo "$cpu_mem" | awk '{print $2}')%"$'\n'
    fi

    echo "$report"
}

telegram_test_message() {
    local interval_label="${TELEGRAM_INTERVAL:-6}"
    local report=$(telegram_build_report)
    local backend_name="${BACKEND:-paqet}"

    # Backend-specific description
    local tech_desc=""
    if [ "$BACKEND" = "gfw-knocker" ]; then
        tech_desc="🔗 *What is GFW-Knocker?*
An advanced anti-censorship tool using 'violated TCP' packets + QUIC tunneling.
Designed for heavy DPI environments like the Great Firewall.
• Raw socket layer bypasses kernel TCP stack
• QUIC tunnel provides encrypted transport
• Requires Xray on server for SOCKS5 proxy"
    else
        tech_desc="🔗 *What is Paqet?*
A raw-socket encrypted proxy using KCP protocol.
Simple all-in-one solution with built-in SOCKS5 proxy.
• KCP over raw TCP packets with custom flags bypasses DPI
• Built-in SOCKS5 proxy (no extra software needed)
• Easy setup with just IP, port, and key"
    fi

    local message="✅ *paqctl Connected!*

📦 *About paqctl*
A unified management tool for bypass proxies.
Supports two backends for different network conditions:
• *paqet* — Simple KCP-based proxy (recommended)
• *gfw-knocker* — Advanced violated-TCP + QUIC tunnel

━━━━━━━━━━━━━━━━━━━━
${tech_desc}

📬 *What this bot sends you every ${interval_label}h:*
• Service status & uptime
• CPU & RAM usage
• Configuration summary
• Firewall rule status

⚠️ *Alerts:*
If the service goes down or is restarted, you will receive an immediate alert.

━━━━━━━━━━━━━━━━━━━━
🎮 *Available Commands:*
━━━━━━━━━━━━━━━━━━━━
/status — Full status report
/health — Run health check
/restart — Restart ${backend_name}
/stop — Stop ${backend_name}
/start — Start ${backend_name}
/version — Show version info

━━━━━━━━━━━━━━━━━━━━
📊 *Your first report:*
━━━━━━━━━━━━━━━━━━━━

${report}"
    telegram_send_message "$message"
}

telegram_generate_notify_script() {
    local script_path="$INSTALL_DIR/paqctl-telegram.sh"
    local _tmp
    _tmp=$(mktemp "${script_path}.XXXXXXXX") || { log_error "Failed to create temp file"; return 1; }
    cat > "$_tmp" << 'TGSCRIPT'
#!/bin/bash
# paqctl Telegram notification daemon

INSTALL_DIR="REPLACE_ME_INSTALL_DIR"
GFK_DIR="$INSTALL_DIR/gfk"
is_running() { [ -n "$(get_main_pid)" ]; }

# Safe settings loader - parses key=value with validation
_load_settings() {
    [ -f "$INSTALL_DIR/settings.conf" ] || return 0
    while IFS='=' read -r key value; do
        [[ "$key" =~ ^[A-Z_][A-Z_0-9]*$ ]] || continue
        value="${value#\"}"; value="${value%\"}"
        # Skip values with dangerous shell characters
        [[ "$value" =~ [\`\$\(] ]] && continue
        case "$key" in
            BACKEND|ROLE|PAQET_VERSION|PAQCTL_VERSION|INTERFACE|LOCAL_IP|GATEWAY_MAC|\
            ENCRYPTION_KEY|REMOTE_SERVER|GFK_AUTH_CODE|GFK_PORT_MAPPINGS|GFK_SERVER_IP|\
            XRAY_PANEL_DETECTED|\
            TELEGRAM_BOT_TOKEN|TELEGRAM_CHAT_ID|TELEGRAM_SERVER_LABEL|\
            TELEGRAM_ENABLED|TELEGRAM_ALERTS_ENABLED|TELEGRAM_DAILY_SUMMARY|TELEGRAM_WEEKLY_SUMMARY)
                export "$key=$value" ;;
            LISTEN_PORT|SOCKS_PORT|GFK_VIO_PORT|GFK_VIO_CLIENT_PORT|GFK_QUIC_PORT|GFK_QUIC_CLIENT_PORT|MICROSOCKS_PORT|\
            GFK_SOCKS_PORT|GFK_SOCKS_VIO_PORT|\
            TELEGRAM_INTERVAL|TELEGRAM_START_HOUR)
                [[ "$value" =~ ^[0-9]*$ ]] && export "$key=$value" ;;
        esac
    done < <(grep '^[A-Z_][A-Z_0-9]*=' "$INSTALL_DIR/settings.conf")
}
_load_settings

TELEGRAM_BOT_TOKEN=${TELEGRAM_BOT_TOKEN:-}
TELEGRAM_CHAT_ID=${TELEGRAM_CHAT_ID:-}
TELEGRAM_INTERVAL=${TELEGRAM_INTERVAL:-6}
TELEGRAM_ALERTS_ENABLED=${TELEGRAM_ALERTS_ENABLED:-true}
TELEGRAM_DAILY_SUMMARY=${TELEGRAM_DAILY_SUMMARY:-true}
TELEGRAM_WEEKLY_SUMMARY=${TELEGRAM_WEEKLY_SUMMARY:-true}
TELEGRAM_START_HOUR=${TELEGRAM_START_HOUR:-0}

{ [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$TELEGRAM_CHAT_ID" ]; } && exit 1

escape_telegram_markdown() {
    local text="$1"
    text="${text//\\/\\\\}"
    text="${text//\*/\\*}"
    text="${text//_/\\_}"
    text="${text//\`/\\\`}"
    text="${text//\[/\\[}"
    text="${text//\]/\\]}"
    echo "$text"
}

# Secure Telegram API curl - writes token to temp file to avoid /proc exposure
_tg_api_curl() {
    local endpoint="$1"
    shift
    local _tg_tmp
    _tg_tmp=$(mktemp "${INSTALL_DIR}/.tg_curl.XXXXXXXX") || return 1
    chmod 600 "$_tg_tmp" 2>/dev/null
    printf 'url = "https://api.telegram.org/bot%s/%s"\n' "$TELEGRAM_BOT_TOKEN" "$endpoint" > "$_tg_tmp"
    local _result
    _result=$(curl -s --max-time 10 --max-filesize 1048576 -K "$_tg_tmp" "$@" 2>/dev/null)
    local _exit=$?
    rm -f "$_tg_tmp"
    [ $_exit -eq 0 ] && echo "$_result"
    return $_exit
}

send_message() {
    local message="$1"
    { [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$TELEGRAM_CHAT_ID" ]; } && return 1
    local label="${TELEGRAM_SERVER_LABEL:-$(hostname 2>/dev/null || echo 'unknown')}"
    label=$(escape_telegram_markdown "$label")
    local _ip=$(curl -s --max-time 3 https://api.ipify.org 2>/dev/null || echo "")
    [ -n "$_ip" ] && message="[${label} | ${_ip}] ${message}" || message="[${label}] ${message}"
    local response
    response=$(_tg_api_curl "sendMessage" \
        -X POST \
        --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" \
        --data-urlencode "text=$message" \
        --data-urlencode "parse_mode=Markdown")
    [ $? -ne 0 ] && return 1
    echo "$response" | grep -q '"ok":true' && return 0
    return 1
}

get_main_pid() {
    if [ -f /run/paqctl.pid ]; then
        local _pid=$(cat /run/paqctl.pid 2>/dev/null)
        if [[ "$_pid" =~ ^[0-9]+$ ]] && kill -0 "$_pid" 2>/dev/null; then
            echo "$_pid"
            return 0
        fi
    fi
    if command -v systemctl &>/dev/null && [ -d /run/systemd/system ] && systemctl is-active paqctl.service &>/dev/null; then
        local _pid=$(systemctl show -p MainPID paqctl.service 2>/dev/null | cut -d= -f2)
        if [[ "$_pid" =~ ^[0-9]+$ ]] && [ "$_pid" -gt 0 ]; then
            echo "$_pid"
            return 0
        fi
    fi
    if [ "$BACKEND" = "gfw-knocker" ]; then
        if [ "$ROLE" = "server" ]; then
            pgrep -f "${GFK_DIR}/mainserver.py" 2>/dev/null | head -1
        else
            pgrep -f "${GFK_DIR}/mainclient.py|${INSTALL_DIR}/bin/gfk-client.sh" 2>/dev/null | head -1
        fi
    else
        pgrep -f "${INSTALL_DIR}/bin/paqet run -c ${INSTALL_DIR}/config.yaml" 2>/dev/null | head -1
    fi
}

version_line() {
    [ "$BACKEND" = "gfw-knocker" ] || printf 'paqet %s | ' "${PAQET_VERSION:-unknown}"
    echo "paqctl ${PAQCTL_VERSION:-unknown}"
}

build_report() {
    local report="📊 *${BACKEND} Status Report*"$'\n'
    report+="🕐 $(date '+%Y-%m-%d %H:%M %Z')"$'\n\n'
    if is_running; then
        report+="✅ Status: Running"
    else
        report+="❌ Status: Stopped"
    fi
    report+=$'\n'"📡 Role: ${ROLE:-unknown}"$'\n'
    report+="📦 Version: $(version_line)"$'\n'
    local pid=$(get_main_pid)
    if [ -n "$pid" ]; then
        local cpu_mem=$(ps -p "$pid" -o %cpu=,%mem= 2>/dev/null | head -1)
        if [ -n "$cpu_mem" ]; then
            local cpu=$(echo "$cpu_mem" | awk '{print $1}')
            local mem=$(echo "$cpu_mem" | awk '{print $2}')
            report+="💻 CPU: ${cpu}% | RAM: ${mem}%"$'\n'
        fi
    fi
    echo "$report"
}

LAST_COMMAND_TIME=0
COMMAND_COOLDOWN=5

check_commands() {
    local response
    response=$(_tg_api_curl "getUpdates" \
        -X POST \
        --data-urlencode "offset=${LAST_UPDATE_ID:-0}" \
        --data-urlencode "limit=10")
    [ -z "$response" ] && return
    echo "$response" | grep -q '"ok":true' || return

    if command -v python3 &>/dev/null; then
        local cmds
        local _safe_chat_id
        _safe_chat_id=$(printf '%s' "$TELEGRAM_CHAT_ID" | tr -cd '0-9-')
        [ -z "$_safe_chat_id" ] && return
        cmds=$(python3 -c "
import json,sys
try:
    d=json.loads(sys.stdin.read())
    chat_id=sys.argv[1]
    if not chat_id: sys.exit(0)
    for r in d.get('result',[]):
        uid=r['update_id']
        txt=r.get('message',{}).get('text','').replace('|','')
        cid=str(r.get('message',{}).get('chat',{}).get('id',''))
        if cid==chat_id and txt.startswith('/'):
            print(f'{uid}|{txt.splitlines()[0]}')
        else: print(f'{uid}|')
except: pass
" "$_safe_chat_id" <<< "$response" 2>/dev/null)

        while IFS='|' read -r uid cmd; do
            [ -z "$uid" ] && continue
            # Validate uid is numeric
            [[ "$uid" =~ ^[0-9]+$ ]] || continue
            LAST_UPDATE_ID=$((uid + 1))
            [ -z "$cmd" ] && continue
            cmd="${cmd%% *}"; cmd="${cmd%%@*}"  # strip arguments and @botname

            # Rate limiting
            local _now
            _now=$(date +%s)
            if [ $((_now - LAST_COMMAND_TIME)) -lt $COMMAND_COOLDOWN ]; then
                sleep $((COMMAND_COOLDOWN - _now + LAST_COMMAND_TIME))
            fi
            LAST_COMMAND_TIME=$(date +%s)

            case "$cmd" in
                /status)  send_message "$(build_report)" ;;
                /health)  send_message "$(escape_telegram_markdown "$(/usr/local/bin/paqctl health 2>&1 | sed $'s/\033\\[[0-9;]*m//g' | head -40)")" ;;
                /restart) if /usr/local/bin/paqctl restart 2>&1; then send_message "🔄 Service restarted"; else send_message "❌ Restart failed. Check: sudo paqctl logs"; fi ;;
                /stop)    if /usr/local/bin/paqctl stop 2>&1; then send_message "⏹ Service stopped"; else send_message "❌ Stop failed"; fi ;;
                /start)   if /usr/local/bin/paqctl start 2>&1; then send_message "▶️ Service started"; else send_message "❌ Start failed. Check: sudo paqctl logs"; fi ;;
                /version) send_message "📦 Version: $(version_line)" ;;
                /config|/info)
                    local _ip _port="${LISTEN_PORT:-8443}"
                    if [ "$ROLE" = "client" ]; then
                        _ip="${REMOTE_SERVER%:*}"; _port="${REMOTE_SERVER##*:}"
                    else
                        # Cloud servers often only have a private address on the interface
                        _ip=$(curl -s --max-time 3 https://api.ipify.org 2>/dev/null)
                        [[ "$_ip" =~ ^[0-9.]+$ ]] || _ip="${LOCAL_IP:-unknown}"
                    fi
                    local _cfg="⚙️ *Connection Configuration*"$'\n\n'
                    if [ "$BACKEND" = "gfw-knocker" ]; then
                        _cfg+="🔹 *Backend:* GFW-knocker"$'\n'
                        _cfg+="🌐 *Server IP:* \`${GFK_SERVER_IP:-$_ip}\`"$'\n'
                        _cfg+="🔑 *Auth Code:* \`${GFK_AUTH_CODE:-not set}\`"$'\n'
                        _cfg+="🔌 *Port Mappings:* \`${GFK_PORT_MAPPINGS:-14000:443}\`"$'\n'
                        _cfg+="🧦 *Client SOCKS5:* \`127.0.0.1:${GFK_SOCKS_VIO_PORT:-${GFK_PORT_MAPPINGS%%:*}}\`"
                    else
                        _cfg+="🔹 *Backend:* Paqet"$'\n'
                        _cfg+="🌐 *Server IP:* \`$_ip\`"$'\n'
                        _cfg+="🔌 *Port:* \`${_port}\`"$'\n'
                        _cfg+="🔑 *Key:* \`${ENCRYPTION_KEY:-not set}\`"$'\n'
                        _cfg+="🧦 *Client SOCKS5:* \`127.0.0.1:${SOCKS_PORT:-1080}\`"
                    fi
                    send_message "$_cfg"
                    ;;
            esac
        done <<< "$cmds"
    fi
}

# Alert state
LAST_STATE="unknown"
LAST_REPORT=0
LAST_DAILY=0
LAST_WEEKLY=0
LAST_UPDATE_ID=0

# Initialize update offset
init_response=$(_tg_api_curl "getUpdates" \
    -X POST \
    --data-urlencode "offset=-1")
if command -v python3 &>/dev/null; then
    LAST_UPDATE_ID=$(python3 -c "
import json,sys
try:
    d=json.loads(sys.stdin.read())
    r=d.get('result',[])
    if r: print(r[-1]['update_id']+1)
    else: print(0)
except: print(0)
" <<< "$init_response" 2>/dev/null)
fi
LAST_UPDATE_ID=${LAST_UPDATE_ID:-0}

# Send startup notification
send_message "🚀 *Telegram notifications started*"$'\n'"Reports every ${TELEGRAM_INTERVAL}h | Alerts: ${TELEGRAM_ALERTS_ENABLED}"

while true; do
    # Reload settings periodically (safe parser, no code execution)
    _load_settings

    # Check commands from Telegram
    check_commands

    # Service state alerts
    current_state="stopped"
    is_running && current_state="running"

    if [ "$TELEGRAM_ALERTS_ENABLED" = "true" ]; then
        if [ "$LAST_STATE" = "running" ] && [ "$current_state" = "stopped" ]; then
            send_message "🚨 *ALERT:* ${BACKEND} service has stopped!"
        elif [ "$LAST_STATE" = "stopped" ] && [ "$current_state" = "running" ]; then
            send_message "✅ ${BACKEND} service is back up"
        fi

        # High CPU alert
        _pid=$(get_main_pid)
        if [ -n "$_pid" ]; then
            _cpu=$(ps -p "$_pid" -o %cpu= 2>/dev/null | awk '{printf "%.0f", $1}')
            if [ "${_cpu:-0}" -gt 80 ] 2>/dev/null && [ $(( $(date +%s) - ${LAST_CPU_ALERT:-0} )) -ge 3600 ]; then
                LAST_CPU_ALERT=$(date +%s)
                send_message "⚠️ High CPU usage: ${_cpu}%"
            fi
        fi
    fi
    LAST_STATE="$current_state"

    # Periodic reports
    _now=$(date +%s)
    _interval_secs=$(( ${TELEGRAM_INTERVAL:-6} * 3600 ))
    if [ $((_now - LAST_REPORT)) -ge "$_interval_secs" ]; then
        send_message "$(build_report)"
        LAST_REPORT=$_now
    fi

    # Daily summary
    _hour=$(date +%H)
    _day_of_week=$(date +%u)
    if [ "$TELEGRAM_DAILY_SUMMARY" = "true" ] && [ "$_hour" = "$(printf '%02d' ${TELEGRAM_START_HOUR:-0})" ]; then
        if [ $((_now - LAST_DAILY)) -ge 86400 ]; then
            send_message "📅 *Daily Summary*"$'\n'"$(build_report)"
            LAST_DAILY=$_now
        fi
    fi

    # Weekly summary (Monday)
    if [ "$TELEGRAM_WEEKLY_SUMMARY" = "true" ] && [ "$_day_of_week" = "1" ] && [ "$_hour" = "$(printf '%02d' ${TELEGRAM_START_HOUR:-0})" ]; then
        if [ $((_now - LAST_WEEKLY)) -ge 604800 ]; then
            send_message "📆 *Weekly Summary*"$'\n'"$(build_report)"
            LAST_WEEKLY=$_now
        fi
    fi

    sleep 30
done
TGSCRIPT

    sed "s#REPLACE_ME_INSTALL_DIR#$INSTALL_DIR#g" "$_tmp" > "$_tmp.sed" && mv "$_tmp.sed" "$_tmp"
    if ! chmod +x "$_tmp"; then
        log_error "Failed to make Telegram script executable"
        rm -f "$_tmp"
        return 1
    fi
    if ! mv "$_tmp" "$script_path"; then
        log_error "Failed to install Telegram script"
        rm -f "$_tmp"
        return 1
    fi
}

setup_telegram_service() {
    # The bot reads commands with python3
    if ! command -v python3 &>/dev/null; then
        local _py=python3
        command -v pacman &>/dev/null && _py=python
        _pkg_install "$_py" || log_warn "python3 is missing: reports work, but the bot ignores commands."
    fi
    telegram_generate_notify_script || return 1

    if _use_systemd; then
        cat > /etc/systemd/system/paqctl-telegram.service << EOF
[Unit]
Description=paqctl Telegram Notification Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
KillMode=process
ExecStart=$(command -v bash) ${INSTALL_DIR}/paqctl-telegram.sh
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload 2>/dev/null || true
        systemctl enable paqctl-telegram.service 2>/dev/null || true
        # restart, so a changed bot token is used
        systemctl restart paqctl-telegram.service 2>/dev/null || true
        log_success "Telegram service started"
    else
        log_warn "Systemd not available. Run the Telegram daemon manually:"
        log_info "  nohup bash $INSTALL_DIR/paqctl-telegram.sh &"
    fi
}

stop_telegram_service() {
    if _use_systemd; then
        systemctl stop paqctl-telegram.service 2>/dev/null || true
        systemctl disable paqctl-telegram.service 2>/dev/null || true
    fi
    pkill -f "$INSTALL_DIR/paqctl-telegram.sh" 2>/dev/null || true
    log_success "Telegram service stopped"
}

show_telegram_menu() {
    local redraw=true
    while true; do
        if [ "$redraw" = true ]; then
            clear
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo -e "${BOLD}  TELEGRAM NOTIFICATIONS${NC}"
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo ""

            if [ "$TELEGRAM_ENABLED" = "true" ]; then
                echo -e "  Status: ${GREEN}Enabled${NC}"
                if command -v systemctl &>/dev/null && systemctl is-active paqctl-telegram.service &>/dev/null; then
                    echo -e "  Service: ${GREEN}Running${NC}"
                else
                    echo -e "  Service: ${RED}Stopped${NC}"
                fi
            else
                echo -e "  Status: ${DIM}Disabled${NC}"
            fi

            echo ""
            echo "  1. Setup / Change bot"
            echo "  2. Test notification"
            echo "  3. Enable & start service"
            echo "  4. Disable & stop service"
            echo "  5. Set check interval (currently: ${TELEGRAM_INTERVAL}h)"
            echo "  6. Set server label (currently: ${TELEGRAM_SERVER_LABEL:-hostname})"
            echo "  7. Toggle alerts (currently: ${TELEGRAM_ALERTS_ENABLED})"
            echo "  b. Back"
            echo ""
            redraw=false
        fi

        read -p "  Choice: " tg_choice < /dev/tty || break
        case "$tg_choice" in
            1)
                echo ""
                echo -e "${BOLD}Telegram Bot Setup${NC}"
                echo ""
                echo "  1. Open Telegram and message @BotFather"
                echo "  2. Send /newbot and follow the steps"
                echo "  3. Copy the bot token"
                echo ""
                read -p "  Enter bot token: " input < /dev/tty || true
                input="${input//[[:space:]]/}"
                if [ -n "$input" ] && ! [[ "$input" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
                    log_error "This does not look like a bot token (example: 123456789:ABCdef...)"
                    read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                elif [ -n "$input" ]; then
                    TELEGRAM_BOT_TOKEN="$input"
                    echo ""
                    echo "  Now send any message to your bot in Telegram..."
                    echo ""
                    for _i in $(seq 15 -1 1); do
                        printf "\r  Waiting: %2ds " "$_i"
                        sleep 1
                    done
                    printf "\r                    \r"
                    if telegram_get_chat_id; then
                        log_success "Chat ID detected: $TELEGRAM_CHAT_ID"
                        # Save
                        _safe_update_setting "TELEGRAM_BOT_TOKEN" "$TELEGRAM_BOT_TOKEN" "$INSTALL_DIR/settings.conf"
                        _safe_update_setting "TELEGRAM_CHAT_ID" "$TELEGRAM_CHAT_ID" "$INSTALL_DIR/settings.conf"
                    else
                        log_error "Could not detect chat ID. Make sure you sent a message to the bot."
                        echo ""
                        read -p "  Enter chat ID manually (or press Enter to cancel): " input < /dev/tty || true
                        if [[ "$input" =~ ^-?[0-9]+$ ]]; then
                            TELEGRAM_CHAT_ID="$input"
                            _safe_update_setting "TELEGRAM_BOT_TOKEN" "$TELEGRAM_BOT_TOKEN" "$INSTALL_DIR/settings.conf"
                            _safe_update_setting "TELEGRAM_CHAT_ID" "$TELEGRAM_CHAT_ID" "$INSTALL_DIR/settings.conf"
                        else
                            [ -n "$input" ] && log_error "A chat ID is a number. Nothing was saved."
                            _load_settings
                        fi
                    fi
                    if _use_systemd && systemctl is-active paqctl-telegram.service &>/dev/null; then
                        setup_telegram_service
                    fi
                    read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                fi
                redraw=true
                ;;
            2)
                if [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$TELEGRAM_CHAT_ID" ]; then
                    log_error "Bot not configured. Run setup first."
                else
                    if telegram_test_message; then
                        log_success "Test message sent!"
                    else
                        log_error "Failed to send. Check token and chat ID."
                    fi
                fi
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            3)
                if [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$TELEGRAM_CHAT_ID" ]; then
                    log_error "Bot not configured. Run setup first."
                else
                    TELEGRAM_ENABLED=true
                    _safe_update_setting "TELEGRAM_ENABLED" "true" "$INSTALL_DIR/settings.conf"
                    setup_telegram_service
                fi
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            4)
                TELEGRAM_ENABLED=false
                _safe_update_setting "TELEGRAM_ENABLED" "false" "$INSTALL_DIR/settings.conf"
                stop_telegram_service
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            5)
                echo ""
                read -p "  Check interval in hours [1-24]: " input < /dev/tty || true
                if [[ "$input" =~ ^[0-9]+$ ]] && [ "$input" -ge 1 ] && [ "$input" -le 24 ]; then
                    input=$((10#$input))
                    TELEGRAM_INTERVAL="$input"
                    _safe_update_setting "TELEGRAM_INTERVAL" "$input" "$INSTALL_DIR/settings.conf"
                    log_success "Interval set to ${input}h"
                    # Restart service if running
                    if command -v systemctl &>/dev/null && systemctl is-active paqctl-telegram.service &>/dev/null; then
                        telegram_generate_notify_script
                        systemctl restart paqctl-telegram.service 2>/dev/null || true
                    fi
                else
                    log_warn "Invalid value"
                fi
                redraw=true
                ;;
            6)
                echo ""
                read -p "  Server label: " input < /dev/tty || true
                input=$(printf '%s' "$input" | tr -d '"$`\\(\000-\037')
                if [ -n "$input" ]; then
                    TELEGRAM_SERVER_LABEL="$input"
                    _safe_update_setting "TELEGRAM_SERVER_LABEL" "$input" "$INSTALL_DIR/settings.conf"
                    log_success "Label set to: $input"
                fi
                redraw=true
                ;;
            7)
                if [ "$TELEGRAM_ALERTS_ENABLED" = "true" ]; then
                    TELEGRAM_ALERTS_ENABLED=false
                else
                    TELEGRAM_ALERTS_ENABLED=true
                fi
                _safe_update_setting "TELEGRAM_ALERTS_ENABLED" "$TELEGRAM_ALERTS_ENABLED" "$INSTALL_DIR/settings.conf"
                log_info "Alerts: $TELEGRAM_ALERTS_ENABLED"
                redraw=true
                ;;
            b|B) return ;;
            "") ;;
            *) echo -e "  ${RED}Invalid choice${NC}" ;;
        esac
    done
}

#═══════════════════════════════════════════════════════════════════════
# Switch Backend
#═══════════════════════════════════════════════════════════════════════

switch_backend() {
    local current_backend="${BACKEND:-paqet}" new_backend="paqet"
    [ "$current_backend" = "paqet" ] && new_backend="gfw-knocker"

    if ! _both_installed; then
        echo ""
        echo -e "${YELLOW}${new_backend} is not installed.${NC}"
        echo ""
        echo "  Use 'Install additional backend' option to install it first."
        echo ""
        read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
        return 0
    fi

    echo ""
    echo -e "${BOLD}Switch active backend from ${current_backend} to ${new_backend}?${NC}"
    echo ""
    echo "  This will:"
    echo "  - Stop ${current_backend}"
    echo "  - Start ${new_backend}"
    echo ""
    local confirm=""
    read -p "  Proceed? [y/N]: " confirm < /dev/tty || true
    [[ "$confirm" =~ ^[Yy]$ ]] || { log_info "Cancelled"; return 0; }

    stop_paqet
    BACKEND="$new_backend"
    save_settings
    # The marker keeps the old backend off, also after a reboot
    if [ "$new_backend" = "gfw-knocker" ]; then
        touch "$INSTALL_DIR/.stopped-paqet"; rm -f "$INSTALL_DIR/.stopped-gfk"
    else
        touch "$INSTALL_DIR/.stopped-gfk"; rm -f "$INSTALL_DIR/.stopped-paqet"
    fi
    _setup_service
    if start_paqet; then
        log_success "Switched to ${new_backend}"
    fi
    echo -e "  ${DIM}To run both at the same time: sudo paqctl start-all${NC}"
    read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
}

install_additional_backend() {
    local current_backend="${BACKEND:-paqet}" new_backend="paqet" confirm="" input _ok=true
    [ "$current_backend" = "paqet" ] && new_backend="gfw-knocker"

    if _both_installed; then
        echo ""
        echo -e "${GREEN}${new_backend} is already installed.${NC}"
        echo ""
        echo "  Use 'Switch backend' to change the active backend."
        echo ""
        read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
        return 0
    fi

    echo ""
    echo -e "${BOLD}Install ${new_backend} alongside ${current_backend}?${NC}"
    echo ""
    echo "  This will:"
    echo "  - Keep ${current_backend} running"
    echo "  - Install ${new_backend} as an additional option"
    echo "  - You can switch between them anytime"
    echo ""
    read -p "  Proceed? [y/N]: " confirm < /dev/tty || true
    [[ "$confirm" =~ ^[Yy]$ ]] || { log_info "Cancelled"; return 0; }

    echo ""
    log_info "Installing ${new_backend}..."
    local _marker=".stopped-paqet"
    [ "$new_backend" = "gfw-knocker" ] && _marker=".stopped-gfk"
    local was_running=false
    is_running && was_running=true

    if [ "$new_backend" = "gfw-knocker" ]; then
        echo ""
        if [ "$ROLE" = "client" ]; then
            echo -e "${BOLD}GFK Client Configuration${NC}"
            echo -e "${DIM}(these must match your server settings)${NC}"
            [ -z "$GFK_SERVER_IP" ] && _validate_ip "${REMOTE_SERVER%:*}" && GFK_SERVER_IP="${REMOTE_SERVER%:*}"
        else
            echo -e "${BOLD}GFK Server Configuration${NC}"
            echo -e "${DIM}(press Enter to use the value in brackets)${NC}"
            [ -z "$GFK_SERVER_IP" ] && GFK_SERVER_IP=$(_public_ip "$LOCAL_IP")
        fi
        echo ""
        _change_config_gfk || _ok=false
        [ "$_ok" = true ] && { _install_gfk_components || _ok=false; }
    else
        _install_paqet_components || _ok=false
    fi
    if [ "$_ok" = false ]; then
        log_error "Failed to install ${new_backend}"
        # Without this the half installed backend would count as installed
        [ "$new_backend" = "gfw-knocker" ] && rm -f "$GFK_DIR"/quic_*.py
        read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
        return 1
    fi

    # The new backend stays off until the user starts it or switches to it
    touch "$INSTALL_DIR/$_marker"
    if [ "$was_running" = true ]; then
        # From now on one service starts both, so the running one moves into the new unit
        log_info "Restarting ${current_backend} in the combined service..."
        if [ "$current_backend" = "gfw-knocker" ]; then _stop_gfk_processes /run/paqctl.pid; else _stop_paqet_processes /run/paqctl.pid; fi
        _use_systemd && systemctl stop paqctl.service 2>/dev/null
        rm -f /run/paqctl.pid
        _setup_service
        start_paqet
    else
        _setup_service
    fi

    echo ""
    log_success "${new_backend} installed successfully!"
    echo ""
    echo "  Use 'Switch backend' to activate it, or run both: sudo paqctl start-all"
    echo ""
    read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
}

_install_paqet_components() {
    log_info "Using paqet ${PAQET_VERSION_PINNED}"
    if ! download_paqet "$PAQET_VERSION_PINNED"; then
        log_error "Failed to download paqet"
        return 1
    fi
    PAQET_VERSION="$PAQET_VERSION_PINNED"

    if [ ! -f "$INSTALL_DIR/config.yaml" ]; then
        echo ""
        echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
        echo -e "${BOLD}  PAQET CONFIGURATION${NC}"
        echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
        echo ""
        if ! _ask_paqet_config; then
            _load_settings
            # Without a config the backend would count as installed but never start
            rm -f "$INSTALL_DIR/bin/paqet"
            return 1
        fi
        select_performance_profile
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || return 1
        log_success "Configuration saved to $INSTALL_DIR/config.yaml"
    fi
    save_settings
}

check_xray_installed() {
    command -v xray &>/dev/null && return 0
    [ -x /usr/local/bin/xray ] && return 0
    [ -x /usr/local/x-ui/bin/xray-linux-amd64 ] && return 0
    return 1
}

XRAY_CONFIG_DIR="/usr/local/etc/xray"
XRAY_CONFIG_FILE="$XRAY_CONFIG_DIR/config.json"

install_xray() {
    if check_xray_installed; then
        log_info "Xray is already installed"
        return 0
    fi
    if ! _use_systemd; then
        log_error "The Xray installer needs systemd. Install Xray yourself, or use the paqet backend."
        return 1
    fi

    log_info "Installing Xray ${XRAY_VERSION_PINNED}..."

    local tmp_script
    tmp_script=$(mktemp) || return 1
    if ! curl -fsSL --max-time 60 https://github.com/XTLS/Xray-install/raw/main/install-release.sh -o "$tmp_script"; then
        log_error "Failed to download Xray installer"
        rm -f "$tmp_script"
        return 1
    fi

    if ! bash "$tmp_script" install --version "$XRAY_VERSION_PINNED" 2>/dev/null; then
        log_error "Failed to install Xray"
        rm -f "$tmp_script"
        return 1
    fi
    rm -f "$tmp_script"

    log_success "Xray ${XRAY_VERSION_PINNED} installed"
}

configure_xray_socks() {
    local listen_port="${1:-443}"
    log_info "Configuring Xray SOCKS5 proxy on port $listen_port..."
    mkdir -p "$XRAY_CONFIG_DIR"
    # Never overwrite a config that paqctl did not write
    if grep -qs '"protocol"' "$XRAY_CONFIG_FILE" && ! _is_paqctl_standalone_xray; then
        cp -p "$XRAY_CONFIG_FILE" "$XRAY_CONFIG_FILE.paqctl-bak.$(date +%s)" || return 1
    fi
    cat > "$XRAY_CONFIG_FILE" << EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "tag": "socks-in",
    "port": ${listen_port},
    "listen": "127.0.0.1",
    "protocol": "socks",
    "settings": { "auth": "noauth", "udp": true },
    "sniffing": { "enabled": true, "destOverride": ["http", "tls"] }
  }],
  "outbounds": [{ "tag": "direct", "protocol": "freedom", "settings": {} }]
}
EOF
    chmod 644 "$XRAY_CONFIG_FILE"
    log_success "Xray configured (SOCKS5 on 127.0.0.1:$listen_port)"
}

_is_paqctl_standalone_xray() {
    [ -f "$XRAY_CONFIG_FILE" ] || return 1
    command -v python3 &>/dev/null || return 1
    python3 -c "
import json, sys
try:
    with open(sys.argv[1]) as f:
        cfg = json.load(f)
    inbounds = cfg.get('inbounds', [])
    if not inbounds:
        sys.exit(1)
    for i in inbounds:
        if i.get('protocol') != 'socks' or i.get('tag') not in ('socks-in', 'gfk-socks') or \\
           i.get('listen') != '127.0.0.1' or i.get('settings', {}).get('auth') != 'noauth':
            sys.exit(1)
    if any(o.get('protocol') != 'freedom' for o in cfg.get('outbounds', [])):
        sys.exit(1)
    sys.exit(0)
except Exception:
    sys.exit(1)
" "$XRAY_CONFIG_FILE" 2>/dev/null
}

# Only paqctl uses Xray here. A running x-ui panel has its own Xray program next to it.
_own_xray_only() {
    _is_paqctl_standalone_xray && ! pgrep -f "xray-linux" &>/dev/null
}

_add_xray_gfk_socks() {
    local port="$1"
    python3 -c "
import json, sys
port = int(sys.argv[1])
config_path = sys.argv[2]
try:
    with open(config_path, 'r') as f:
        cfg = json.load(f)
except FileNotFoundError:
    cfg = {'inbounds': [], 'outbounds': [{'tag': 'direct', 'protocol': 'freedom', 'settings': {}}]}
cfg.setdefault('inbounds', [])
cfg['inbounds'] = [i for i in cfg['inbounds'] if i.get('tag') != 'gfk-socks']
cfg['inbounds'].append({
    'tag': 'gfk-socks', 'port': port, 'listen': '127.0.0.1', 'protocol': 'socks',
    'settings': {'auth': 'noauth', 'udp': True},
    'sniffing': {'enabled': True, 'destOverride': ['http', 'tls']}
})
if not any(o.get('protocol') == 'freedom' for o in cfg.get('outbounds', [])):
    cfg.setdefault('outbounds', []).append({'tag': 'direct', 'protocol': 'freedom', 'settings': {}})
with open(config_path, 'w') as f:
    json.dump(cfg, f, indent=2)
" "$port" "$XRAY_CONFIG_FILE" 2>/dev/null
    if [ $? -ne 0 ]; then
        log_error "Failed to add SOCKS5 inbound to existing Xray config"
        return 1
    fi
    log_success "Added GFK SOCKS5 inbound on 127.0.0.1:$port"
}

start_xray() {
    log_info "Starting Xray service..."
    if command -v systemctl &>/dev/null && [ -d /run/systemd/system ]; then
        systemctl stop xray 2>/dev/null || true
        sleep 1
        systemctl daemon-reload 2>/dev/null || true
        systemctl enable xray 2>/dev/null || true
        local attempt
        for attempt in 1 2 3; do
            systemctl start xray 2>/dev/null
            sleep 2
            if systemctl is-active --quiet xray; then
                log_success "Xray started"
                return 0
            fi
            [ "$attempt" -lt 3 ] && sleep 1
        done
        log_error "Failed to start Xray after 3 attempts"
        return 1
    else
        local _xray_bin
        _xray_bin=$(command -v xray)
        [ -z "$_xray_bin" ] && [ -x /usr/local/bin/xray ] && _xray_bin="/usr/local/bin/xray"
        [ -z "$_xray_bin" ] && [ -x /usr/local/x-ui/bin/xray-linux-amd64 ] && _xray_bin="/usr/local/x-ui/bin/xray-linux-amd64"
        if [ -n "$_xray_bin" ]; then
            pkill -x xray 2>/dev/null || true
            sleep 1
            nohup "$_xray_bin" run -c "$XRAY_CONFIG_FILE" > /var/log/xray.log 2>&1 &
            sleep 2
            if pgrep -f "xray" &>/dev/null; then
                log_success "Xray started"
                return 0
            fi
        fi
        log_error "Failed to start Xray"
        return 1
    fi
}

setup_xray_for_gfk() {
    # Drop the SOCKS5 mapping that an earlier run added, so it is not added twice
    local _pair _kept=""
    if [ -n "${GFK_SOCKS_VIO_PORT:-}" ] && [ -n "${GFK_SOCKS_PORT:-}" ]; then
        for _pair in ${GFK_PORT_MAPPINGS//,/ }; do
            [ "$_pair" = "${GFK_SOCKS_VIO_PORT}:${GFK_SOCKS_PORT}" ] || _kept="${_kept:+$_kept,}$_pair"
        done
        GFK_PORT_MAPPINGS="$_kept"
    fi
    GFK_PORT_MAPPINGS="${GFK_PORT_MAPPINGS:-14000:443}"
    XRAY_PANEL_DETECTED=false

    local target_port first_vio
    target_port=$(echo "$GFK_PORT_MAPPINGS" | cut -d: -f2 | cut -d, -f1)
    first_vio="${GFK_PORT_MAPPINGS%%:*}"

    # A panel, or an Xray config that paqctl did not write (also when Xray is stopped right now)
    if { pgrep -x xray &>/dev/null || pgrep -f "xray-linux" &>/dev/null || grep -qs '"protocol"' "$XRAY_CONFIG_FILE"; } && \
       ! _own_xray_only; then
        XRAY_PANEL_DETECTED=true
        log_info "Existing Xray detected — adding SOCKS5 alongside panel..."

        # Clean up any leftover standalone GFK xray from prior installs
        pkill -f "xray run -c.*gfk-socks.json" 2>/dev/null || true
        rm -f "${XRAY_CONFIG_DIR}/gfk-socks.json" 2>/dev/null

        # Check all existing target ports from mappings
        for _pair in ${GFK_PORT_MAPPINGS//,/ }; do
            if ss -tln 2>/dev/null | grep -q ":${_pair##*:} "; then
                log_success "Port ${_pair##*:} is listening — GFK will forward VIO port ${_pair%%:*} to this port"
            else
                log_warn "Port ${_pair##*:} is NOT listening — make sure your panel inbound is on port ${_pair##*:}"
            fi
        done

        # Keep the SOCKS5 port of an earlier run, otherwise find a free one from 10443
        local socks_port="${GFK_SOCKS_PORT:-10443}"
        while [ "$socks_port" != "${GFK_SOCKS_PORT:-}" ] && ss -tln 2>/dev/null | grep -q ":${socks_port} "; do
            socks_port=$((socks_port + 1))
        done

        # Remember how this Xray was, to put it back when the SOCKS5 port cannot be added
        local _copy="" _was_enabled=true _was_active=false _added=false
        pgrep -x xray &>/dev/null && _was_active=true
        _use_systemd && ! systemctl is-enabled xray &>/dev/null && _was_enabled=false
        if [ ! -f "$XRAY_CONFIG_FILE" ]; then
            _add_xray_gfk_socks "$socks_port" && start_xray && _added=true
        elif _copy=$(mktemp "${XRAY_CONFIG_FILE}.XXXXXX") && cp -p "$XRAY_CONFIG_FILE" "$_copy"; then
            _add_xray_gfk_socks "$socks_port" && start_xray && _added=true
        fi
        if [ "$_added" = true ]; then
            [ -n "$_copy" ] && rm -f "$_copy"
        else
            if [ -z "$_copy" ]; then
                rm -f "$XRAY_CONFIG_FILE"
            elif [ -s "$_copy" ]; then
                mv -f "$_copy" "$XRAY_CONFIG_FILE"
            else
                rm -f "$_copy"
            fi
            if [ "$_was_active" = true ]; then
                start_xray
            elif _use_systemd; then
                systemctl stop xray 2>/dev/null
            fi
            [ "$_was_enabled" = false ] && systemctl disable xray &>/dev/null
            GFK_SOCKS_PORT=""
            GFK_SOCKS_VIO_PORT=""
            log_warn "Could not add SOCKS5 to this Xray — panel-only mode"
            log_warn "For panel-to-panel: configure Iran panel outbound to 127.0.0.1:${first_vio}"
            return 0
        fi

        # Next VIO port (highest existing + 1) for the SOCKS5 mapping
        local max_vio=0
        for _pair in ${GFK_PORT_MAPPINGS//,/ }; do
            [ "${_pair%%:*}" -gt "$max_vio" ] && max_vio="${_pair%%:*}"
        done
        local socks_vio=$((max_vio + 1))
        GFK_PORT_MAPPINGS="${GFK_PORT_MAPPINGS},${socks_vio}:${socks_port}"
        GFK_SOCKS_PORT="$socks_port"
        GFK_SOCKS_VIO_PORT="$socks_vio"

        log_success "SOCKS5 proxy added on port $socks_port (VIO port $socks_vio)"
        echo ""
        log_info "Port mappings updated: ${GFK_PORT_MAPPINGS}"
        log_warn "Use these SAME mappings on the client side"
        echo ""
        log_warn "For panel-to-panel: configure Iran panel outbound to 127.0.0.1:${first_vio}"
        log_warn "For direct SOCKS5: use 127.0.0.1:${socks_vio} as your proxy on client"
        return 0
    fi

    GFK_SOCKS_PORT=""
    GFK_SOCKS_VIO_PORT=""
    # Our own Xray may already hold the port
    if ss -tln 2>/dev/null | grep -q ":${target_port} " && \
       ! { pgrep -x xray &>/dev/null && _own_xray_only && grep -q "\"port\": ${target_port}," "$XRAY_CONFIG_FILE"; }; then
        log_error "Port ${target_port} on this server is already used by another program."
        log_error "Use another target port in the mapping, for example 14000:10443 (on the server and the clients)."
        return 1
    fi
    install_xray || return 1
    configure_xray_socks "$target_port" || return 1
    start_xray || return 1
}

_install_gfk_components() {
    log_info "Installing GFK components..."
    if [ "$ROLE" = "server" ] && ! check_xray_installed && ! _use_systemd; then
        log_error "A GFK server needs systemd, because the Xray installer requires it. Use the paqet backend here."
        return 1
    fi

    # Auto-detect server IP if not set (clients connect to it)
    if [ -z "${GFK_SERVER_IP:-}" ] && [ "$ROLE" = "server" ]; then
        GFK_SERVER_IP="${LOCAL_IP:-}"
        if [ -z "$GFK_SERVER_IP" ]; then
            detect_network
            GFK_SERVER_IP="$DETECTED_IP"
        fi
        GFK_SERVER_IP=$(_public_ip "$GFK_SERVER_IP")
        if _validate_ip "$GFK_SERVER_IP"; then
            log_info "Auto-detected server IP: ${GFK_SERVER_IP}"
        else
            log_error "Could not detect the server IP."
            GFK_SERVER_IP=""
            return 1
        fi
    fi

    # Auto-generate auth code if not set
    if [ -z "${GFK_AUTH_CODE:-}" ] || [ "$GFK_AUTH_CODE" = "not set" ]; then
        GFK_AUTH_CODE=$(openssl rand -hex 8 2>/dev/null || head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')
        log_info "Generated GFK auth code: ${GFK_AUTH_CODE}"
    fi
    GFK_PORT_MAPPINGS="${GFK_PORT_MAPPINGS:-14000:443}"
    GFK_VIO_PORT="${GFK_VIO_PORT:-45000}"
    GFK_QUIC_PORT="${GFK_QUIC_PORT:-25000}"

    # Install Python dependencies (venv + scapy + aioquic)
    install_python_deps || return 1

    # Setup Xray (server only — adds SOCKS5 alongside panel if detected)
    if [ "$ROLE" = "server" ]; then
        setup_xray_for_gfk || return 1
    fi

    # Download GFK scripts (server and client)
    download_gfk || return 1
    [ "$ROLE" = "client" ] && create_gfk_client_wrapper

    # Generate TLS certificates for QUIC
    generate_gfk_certs || return 1

    # Generate parameters.py config
    generate_gfk_config || return 1

    save_settings || return 1

    log_success "GFK components installed"
}

#═══════════════════════════════════════════════════════════════════════
# Uninstall
#═══════════════════════════════════════════════════════════════════════

uninstall_paqctl() {
    echo ""
    echo -e "${RED}${BOLD}  UNINSTALL PAQCTL${NC}"
    echo ""
    echo -e "  This will remove:"
    _paqet_installed && echo "  - paqet binary"
    _gfk_installed && echo "  - GFW-knocker scripts and Python packages"
    echo "  - All configuration files and backups in ${INSTALL_DIR}"
    echo "  - Services, watchdog, turbo mode and log files"
    echo "  - Firewall rules"
    echo "  - Telegram service"
    echo ""
    local confirm=""
    read -p "  Are you sure? [y/N]: " confirm < /dev/tty || true
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        log_info "Cancelled"
        return 1
    fi

    # The watchdog first, or it starts the tunnel again
    manage_watchdog disable
    stop_paqet
    _stop_paqet_processes
    _stop_gfk_processes
    stop_telegram_service

    # Stop standalone GFK xray and clean up config
    pkill -f "xray run -c.*gfk-socks.json" 2>/dev/null || true
    rm -f /usr/local/etc/xray/gfk-socks.json 2>/dev/null
    # If xray is paqctl's standalone install, stop and disable it entirely
    if _is_paqctl_standalone_xray; then
        log_info "Stopping paqctl's standalone Xray..."
        if _use_systemd; then
            systemctl stop xray 2>/dev/null || true
            systemctl disable xray 2>/dev/null || true
        else
            pkill -x xray 2>/dev/null || true
        fi
        rm -f "$XRAY_CONFIG_FILE"
        log_info "The Xray program itself stays installed (stopped)."
    elif grep -qs 'gfk-socks' "$XRAY_CONFIG_FILE" && command -v python3 &>/dev/null; then
        # Remove only our inbound from the panel's Xray config
        if python3 -c "
import json, os, sys
p = sys.argv[1]
with open(p) as f:
    cfg = json.load(f)
cfg['inbounds'] = [i for i in cfg.get('inbounds', []) if i.get('tag') != 'gfk-socks']
text = json.dumps(cfg, indent=2)
with open(p, 'w') as f:
    f.write(text)
" "$XRAY_CONFIG_FILE" 2>/dev/null; then
            _use_systemd && systemctl restart xray 2>/dev/null
        fi
    fi

    # Remove ALL paqctl firewall rules (tagged with "paqctl" comment)
    log_info "Removing firewall rules..."
    _remove_all_paqctl_firewall_rules all

    # Remove services
    if _use_systemd; then
        systemctl stop paqctl.service 2>/dev/null || true
        systemctl disable paqctl.service 2>/dev/null || true
        rm -rf /etc/systemd/system/paqctl.service /etc/systemd/system/paqctl.service.d
        rm -f /etc/systemd/system/paqctl-telegram.service
        systemctl daemon-reload 2>/dev/null || true
        systemctl reset-failed paqctl.service paqctl-telegram.service 2>/dev/null || true
    fi
    if [ -f /etc/init.d/paqctl ]; then
        if command -v rc-update &>/dev/null; then
            rc-update del paqctl default &>/dev/null || true
        elif command -v chkconfig &>/dev/null; then
            chkconfig --del paqctl &>/dev/null || true
        fi
        rm -f /etc/init.d/paqctl
        command -v update-rc.d &>/dev/null && update-rc.d paqctl remove &>/dev/null
    fi

    # System files that paqctl wrote
    rm -f /etc/sysctl.d/99-paqctl-turbo.conf /etc/security/limits.d/99-paqctl.conf /etc/logrotate.d/paqctl
    rm -f /run/paqctl.stopped /run/paqctl.started /run/paqctl.pid /run/paqet-backend.pid /run/gfk-backend.pid
    rm -f /var/log/paqctl.log* /var/log/paqet-backend.log* /var/log/gfk-backend.log*

    # Remove symlink and install directory
    rm -f /usr/local/bin/paqctl
    rm -rf "${INSTALL_DIR:?}"

    echo ""
    log_success "paqctl has been completely uninstalled"
    [ "${TURBO_ENABLED:-false}" = "true" ] && log_info "The default kernel network values return at the next reboot."
    echo ""
}

#═══════════════════════════════════════════════════════════════════════
# Help
#═══════════════════════════════════════════════════════════════════════

show_help() {
    echo ""
    echo -e "${BOLD}paqctl${NC} - Paqet Manager v${VERSION}"
    echo ""
    echo -e "${BOLD}Usage:${NC} sudo paqctl <command>"
    echo ""
    echo -e "${BOLD}Service:${NC}"
    echo "  menu          Interactive menu (default)"
    echo "  status        Show service status and configuration"
    echo "  start         Start the installed backend(s)"
    echo "  stop          Stop everything"
    echo "  restart       Restart"
    echo "  enable        Start automatically at boot"
    echo "  disable       Do not start at boot"
    echo "  logs          View logs (live)"
    echo "  health        Run health check diagnostics (also tests the tunnel)"
    echo ""
    echo -e "${BOLD}With both backends installed:${NC}"
    echo "  start-paqet   Start paqet only"
    echo "  stop-paqet    Stop paqet only"
    echo "  start-gfk     Start GFK only"
    echo "  stop-gfk      Stop GFK only"
    echo "  start-all     Start both backends"
    echo "  stop-all      Stop both backends"
    echo ""
    echo -e "${BOLD}Configuration:${NC}"
    echo "  config        Change configuration"
    echo "  info          Show what a client needs to connect"
    echo "  export        Print a config string for clients"
    echo "  import        Set up this client from a config string"
    echo "  secret        Print a random key (does not change anything)"
    echo "  rotate-key    Replace the server's key or auth code"
    echo "  backup        Backup configuration"
    echo "  restore       Restore from backup"
    echo "  firewall      Show and repair firewall rules"
    echo "  telegram      Telegram notification settings"
    echo ""
    echo -e "${BOLD}Performance:${NC}"
    echo "  tune          Profiles, MTU, turbo mode and watchdog"
    echo "  turbo         Turn kernel turbo mode on (BBR + larger buffers)"
    echo "  turbo-off     Turn kernel turbo mode off"
    echo "  watchdog      enable | disable | status"
    echo "  speedtest     Test this machine's internet speed (not the tunnel)"
    echo ""
    echo -e "${BOLD}Tools:${NC}"
    echo "  clients       Recent client addresses (paqet server)"
    echo "  routing       Check the proxy IP and DNS (client)"
    echo "  ban IP        Drop normal connections from an IP (also: unban IP, ban list)"
    echo "  ping          Send a test packet (paqet ping)"
    echo "  dump          Capture packets for diagnostics (paqet dump)"
    echo "  cleanup       Remove old logs and temporary files"
    echo ""
    echo -e "${BOLD}Maintenance:${NC}"
    echo "  update        Check for and install updates"
    echo "  rollback      Go back to a previous paqet version"
    echo "  uninstall     Remove paqctl completely"
    echo "  version       Show version info"
    echo "  help          Show this help"
    echo ""
    echo -e "${BOLD}Project:${NC} https://github.com/SamNet-dev/paqctl"
    echo ""
}

show_version() {
    echo ""
    echo -e "  paqctl version:  ${BOLD}${VERSION}${NC}"
    if _paqet_installed; then
        echo -e "  paqet version:   ${BOLD}$(_installed_paqet_version)${NC}"
        echo -e "  ${YELLOW}The server and all clients must run the same paqet version.${NC}"
    fi
    if _gfk_installed; then
        echo -e "  gfw-knocker:     ${BOLD}installed${NC} ($("$INSTALL_DIR/venv/bin/python" --version 2>/dev/null || echo "Python unknown"))"
    fi
    echo ""
    echo -e "  ${DIM}paqctl by SamNet-dev: https://github.com/SamNet-dev/paqctl${NC}"
    echo ""
}

#═══════════════════════════════════════════════════════════════════════
# Paqet Diagnostic Tools (ping / dump)
#═══════════════════════════════════════════════════════════════════════

run_ping() {
    echo ""
    if [ "$BACKEND" = "gfw-knocker" ]; then
        log_warn "ping diagnostic is only available for paqet backend"
        return 0
    fi
    if [ ! -x "$INSTALL_DIR/bin/paqet" ]; then
        log_error "paqet binary not found"
        return 1
    fi
    if [ ! -f "$INSTALL_DIR/config.yaml" ]; then
        log_error "config.yaml not found. Run: sudo paqctl config"
        return 1
    fi
    log_info "Running paqet ping (Ctrl+C to stop)..."
    echo ""
    "$INSTALL_DIR/bin/paqet" ping -c "$INSTALL_DIR/config.yaml" 2>&1 || true
    echo ""
}

run_dump() {
    echo ""
    if [ "$BACKEND" = "gfw-knocker" ]; then
        log_warn "dump diagnostic is only available for paqet backend"
        return 0
    fi
    if [ ! -x "$INSTALL_DIR/bin/paqet" ]; then
        log_error "paqet binary not found"
        return 1
    fi
    if [ ! -f "$INSTALL_DIR/config.yaml" ]; then
        log_error "config.yaml not found. Run: sudo paqctl config"
        return 1
    fi
    log_info "Running paqet dump — packet capture diagnostic (Ctrl+C to stop)..."
    echo -e "${DIM}  This shows raw packets being sent and received by paqet.${NC}"
    echo ""
    "$INSTALL_DIR/bin/paqet" dump -c "$INSTALL_DIR/config.yaml" 2>&1 || true
    echo ""
}

#═══════════════════════════════════════════════════════════════════════
# Settings Menu
#═══════════════════════════════════════════════════════════════════════

show_settings_menu() {
    local redraw=true
    while true; do
        if [ "$redraw" = true ]; then
            clear
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo -e "${BOLD}  SETTINGS & TOOLS${NC}"
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo ""
            echo "  1. Change configuration"
            echo "  2. Manage firewall rules"
            echo "  3. Generate encryption key"
            echo "  4. Backup configuration"
            echo "  5. Restore from backup"
            echo "  6. Health check"
            echo "  7. Telegram notifications"
            echo "  8. Version info"
            echo "  9. Rollback to previous version"
            echo "  p. Ping test (connectivity)"
            echo "  d. Packet dump (diagnostics)"
            echo "  c. Recent Clients"
            echo "  t. Internet Speed Test"
            echo "  r. DNS Leak & Routing Check"
            echo "  f. IP Ban Manager"
            echo "  k. Rotate Encryption Key / Auth Code"
            echo "  l. System Cleanup & Cache Flush"
            echo "  e. Export Config String"
            echo "  m. Import Config String"
            echo "  a. Install additional backend"
            echo "  s. Switch backend (current: ${BACKEND})"
            echo "  0. Performance Tuning & Supercharging (Turbo, Watchdog, MTU)"
            echo "  u. Uninstall"
            echo ""
            echo "  b. Back to main menu"
            echo ""
            redraw=false
        fi

        read -p "  Choice: " s_choice < /dev/tty || break
        case "$s_choice" in
            1) change_config; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            2) show_firewall; redraw=true ;;
            3) generate_secret; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            4) backup_config; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            5) restore_config; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            6) health_check; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            7) show_telegram_menu; redraw=true ;;
            8) show_version; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            9) rollback_paqet; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            p|P) run_ping; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            d|D) run_dump; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            c|C) show_active_clients; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            t|T) run_speedtest; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            r|R) check_proxy_routing; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            f|F) manage_ip_ban; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            k|K) rotate_key; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            l|L) system_cleanup; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            e|E) export_config_string; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            m|M) import_config_string; read -n 1 -s -r -p "  Press any key..." < /dev/tty || true; redraw=true ;;
            a|A) install_additional_backend; redraw=true ;;
            s|S) switch_backend; redraw=true ;;
            0) tune_menu; redraw=true ;;
            u|U) uninstall_paqctl && exit 0; redraw=true ;;
            b|B) return ;;
            "") ;;
            *) echo -e "  ${RED}Invalid choice${NC}" ;;
        esac
    done
}

#═══════════════════════════════════════════════════════════════════════
# Info Menu
#═══════════════════════════════════════════════════════════════════════

show_info_menu() {
    local redraw=true
    while true; do
        if [ "$redraw" = true ]; then
            clear
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo -e "${BOLD}  INFO & HELP${NC}"
            echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
            echo ""
            echo "  1. How Paqet Works"
            echo "  2. Server vs Client Mode"
            echo "  3. Firewall Rules Explained"
            echo "  4. Troubleshooting"
            echo "  5. About"
            echo ""
            echo "  b. Back"
            echo ""
            redraw=false
        fi

        read -p "  Choice: " i_choice < /dev/tty || break
        case "$i_choice" in
            1)
                clear
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo -e "${BOLD}  HOW PAQET WORKS${NC}"
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo ""
                echo -e "  ${BOLD}Overview:${NC}"
                echo "  Paqet is a bidirectional packet-level proxy written in Go."
                echo "  Unlike traditional proxies (Shadowsocks, V2Ray, etc.) that"
                echo "  operate at the application or transport layer, paqet works"
                echo "  at the raw socket level — below the OS network stack."
                echo ""
                echo -e "  ${BOLD}How it works step by step:${NC}"
                echo ""
                echo "  1. PACKET CRAFTING"
                echo "     Paqet uses gopacket + libpcap to craft TCP packets"
                echo "     directly, bypassing the kernel's TCP/IP stack entirely."
                echo "     This means the OS doesn't even know there's a connection."
                echo ""
                echo "  2. KCP ENCRYPTED TRANSPORT"
                echo "     All traffic between client and server is encrypted using"
                echo "     the KCP protocol with AES symmetric key encryption."
                echo "     KCP provides reliable, ordered delivery over raw packets"
                echo "     with built-in error correction and retransmission."
                echo ""
                echo "  3. CONNECTION MULTIPLEXING"
                echo "     Multiple connections are multiplexed over a single KCP"
                echo "     session using smux, reducing overhead and improving"
                echo "     performance for concurrent requests."
                echo ""
                echo "  4. FIREWALL BYPASS"
                echo "     Because it operates below the OS network stack, paqet"
                echo "     bypasses traditional firewalls (ufw, firewalld) and"
                echo "     kernel-level connection tracking (conntrack). The OS"
                echo "     firewall never sees the traffic as a 'connection'."
                echo ""
                echo "  5. SOCKS5 PROXY (Client)"
                echo "     On the client side, paqet exposes a standard SOCKS5"
                echo "     proxy that any application can use. Traffic enters"
                echo "     the SOCKS5 port, gets encrypted and sent via raw"
                echo "     packets to the server, which forwards it to the"
                echo "     destination on the open internet."
                echo ""
                echo -e "  ${DIM}Technical stack: Go, gopacket, libpcap, KCP, smux, AES${NC}"
                echo -e "  ${DIM}Project: https://github.com/SamNet-dev/paqctl${NC}"
                echo ""
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            2)
                clear
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo -e "${BOLD}  SERVER VS CLIENT MODE${NC}"
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo ""
                echo -e "  ${GREEN}${BOLD}SERVER MODE${NC}"
                echo -e "  ${DIM}─────────────────────────────────────────────${NC}"
                echo "  The server is the exit node. It receives encrypted raw"
                echo "  packets from clients, decrypts them, and forwards the"
                echo "  traffic to the open internet. Responses are encrypted"
                echo "  and sent back to the client."
                echo ""
                echo "  Requirements:"
                echo "  - A server with a public IP address"
                echo "  - Root access (raw sockets need it)"
                echo "  - libpcap installed"
                echo "  - iptables NOTRACK + RST DROP rules (auto-managed)"
                echo "  - An open port (paqctl manages firewall rules, but you"
                echo "    may need to allow the port in your cloud provider's"
                echo "    security group / network firewall)"
                echo ""
                echo "  After setup, share with your clients:"
                echo "    - Server IP and port (e.g. 1.2.3.4:8443)"
                echo "    - Encryption key (generated during setup)"
                echo ""
                echo -e "  ${CYAN}${BOLD}CLIENT MODE${NC}"
                echo -e "  ${DIM}─────────────────────────────────────────────${NC}"
                echo "  The client connects to a paqet server and provides a"
                echo "  local SOCKS5 proxy. Applications on your machine connect"
                echo "  to the SOCKS5 port, and traffic is tunneled through"
                echo "  paqet's encrypted raw-socket connection to the server."
                echo ""
                echo "  Requirements:"
                echo "  - Server IP:PORT and encryption key from the server admin"
                echo "  - Root access (raw sockets need it)"
                echo "  - libpcap installed"
                echo ""
                echo "  Usage after setup:"
                echo "    Browser:  Set SOCKS5 proxy to 127.0.0.1:1080"
                echo "    curl:     curl --proxy socks5h://127.0.0.1:1080 URL"
                echo "    System:   Configure system proxy to SOCKS5 127.0.0.1:1080"
                echo ""
                echo -e "  ${BOLD}Data flow:${NC}"
                echo "    App -> SOCKS5(:1080) -> paqet client -> raw packets"
                echo "    -> internet -> paqet server -> destination website"
                echo ""
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            3)
                clear
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo -e "${BOLD}  FIREWALL RULES EXPLAINED${NC}"
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo ""
                echo "  Paqet requires specific iptables rules on the SERVER."
                echo "  These rules are needed because paqet crafts raw TCP"
                echo "  packets, and without them the kernel interferes."
                echo ""
                echo -e "  ${BOLD}Rule 1: PREROUTING NOTRACK${NC}"
                echo "  iptables -t raw -A PREROUTING -p tcp --dport PORT -j NOTRACK"
                echo ""
                echo "  WHY: Tells the kernel's connection tracker (conntrack) to"
                echo "  ignore incoming packets on the paqet port. Without this,"
                echo "  conntrack tries to match packets to connections it doesn't"
                echo "  know about and may drop them."
                echo ""
                echo -e "  ${BOLD}Rule 2: OUTPUT NOTRACK${NC}"
                echo "  iptables -t raw -A OUTPUT -p tcp --sport PORT -j NOTRACK"
                echo ""
                echo "  WHY: Same as above but for outgoing packets. Prevents"
                echo "  conntrack from tracking paqet's outbound raw packets."
                echo ""
                echo -e "  ${BOLD}Rule 3: RST DROP${NC}"
                echo "  iptables -t mangle -A OUTPUT -p tcp --sport PORT"
                echo "           --tcp-flags RST RST -j DROP"
                echo ""
                echo "  WHY: When the kernel sees incoming TCP SYN packets on a"
                echo "  port with no listening socket, it sends TCP RST (reset)"
                echo "  back. This would kill paqet connections. This rule drops"
                echo "  those RST packets so paqet can handle them instead."
                echo ""
                echo -e "  ${DIM}These rules are auto-managed by paqctl:${NC}"
                echo -e "  ${DIM}  - Applied on service start (ExecStartPre)${NC}"
                echo -e "  ${DIM}  - Removed on service stop (ExecStopPost)${NC}"
                echo -e "  ${DIM}  - Added again by the service after a reboot${NC}"
                echo ""
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            4)
                clear
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo -e "${BOLD}  TROUBLESHOOTING${NC}"
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo ""
                echo -e "  ${BOLD}Service won't start:${NC}"
                echo "  1. Check logs:        sudo paqctl logs"
                echo "  2. Run health check:  sudo paqctl health"
                echo "  3. Verify libpcap:    ldconfig -p | grep libpcap"
                echo "  4. Check config:      cat /opt/paqctl/config.yaml"
                echo "  5. Test binary:       sudo /opt/paqctl/bin/paqet version"
                echo ""
                echo -e "  ${BOLD}Client can't connect to server:${NC}"
                echo "  1. Verify server IP and port are correct"
                echo "  2. Check encryption key matches exactly"
                echo "  3. Ensure server iptables rules are active:"
                echo "       sudo paqctl firewall  (on server)"
                echo "  4. Check cloud security group allows the port"
                echo "  5. Test raw connectivity:"
                echo "       sudo /opt/paqctl/bin/paqet ping -c /opt/paqctl/config.yaml"
                echo "  6. Run packet dump to see what's happening:"
                echo "       sudo /opt/paqctl/bin/paqet dump -c /opt/paqctl/config.yaml"
                echo ""
                echo -e "  ${BOLD}SOCKS5 not working (client side):${NC}"
                echo "  1. Verify client is running:  sudo paqctl status"
                echo "  2. Test the proxy directly:"
                echo "       curl -v --proxy socks5h://127.0.0.1:1080 https://httpbin.org/ip"
                echo "  3. Check SOCKS port is listening:"
                echo "       ss -tlnp | grep 1080"
                echo "  4. Check if paqet output shows errors:"
                echo "       sudo paqctl logs"
                echo ""
                echo -e "  ${BOLD}High CPU / Memory:${NC}"
                echo "  1. Check process stats:  sudo paqctl status"
                echo "  2. Restart the service:  sudo paqctl restart"
                echo "  3. Check for latest version: sudo paqctl update"
                echo ""
                echo -e "  ${BOLD}After system reboot:${NC}"
                echo "  1. paqctl auto-starts via systemd (check: systemctl status paqctl)"
                echo "  2. iptables rules are re-applied by ExecStartPre"
                echo "  3. If rules are missing: sudo paqctl firewall -> Apply"
                echo ""
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            5)
                clear
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo -e "${BOLD}  ABOUT${NC}"
                echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
                echo ""
                echo -e "  ${BOLD}paqctl v${VERSION}${NC} - Paqet Management Tool"
                echo ""
                echo -e "  ${CYAN}── Paqet ──${NC}"
                echo ""
                echo -e "  ${BOLD}Creator:${NC}    hanselime"
                echo -e "  ${BOLD}Repository:${NC} https://github.com/SamNet-dev/paqctl"
                echo -e "  ${BOLD}License:${NC}    AGPL-3.0 - Copyright (C) 2026 SamNet Technologies"
                echo -e "  ${BOLD}Language:${NC}   Go"
                echo -e "  ${BOLD}Contact:${NC}    Signal @hanselime.11"
                echo ""
                echo "  Paqet is a bidirectional packet-level proxy that uses"
                echo "  KCP over raw TCP packets with custom TCP flags."
                echo "  It operates below the OS TCP/IP stack to bypass"
                echo "  firewalls and deep packet inspection."
                echo ""
                echo "  Features:"
                echo "  - Raw TCP packet crafting via gopacket"
                echo "  - KCP + AES symmetric encryption"
                echo "  - SOCKS5 proxy for dynamic connections"
                echo "  - Connection multiplexing via smux"
                echo "  - Cross-platform (Linux, macOS, Windows)"
                echo "  - Android client: github.com/AliRezaBeigy/paqetNG"
                echo ""
                echo -e "  ${CYAN}── paqctl Management Tool ──${NC}"
                echo ""
                echo -e "  ${BOLD}Built by:${NC}   SamNet-dev"
                echo -e "  ${BOLD}Repository:${NC} https://github.com/SamNet-dev/paqctl"
                echo -e "  ${BOLD}License:${NC}    AGPL-3.0 - Copyright (C) 2026 SamNet Technologies"
                echo ""
                echo "  paqctl provides one-click installation, configuration,"
                echo "  service management, auto-updates, health monitoring,"
                echo "  and Telegram notifications for paqet."
                echo ""
                echo -e "  ${DIM}Original paqet by hanselime, improved by SamNet.${NC}"
                echo ""
                read -n 1 -s -r -p "  Press any key..." < /dev/tty || true
                redraw=true
                ;;
            b|B) return ;;
            "") ;;
            *) echo -e "  ${RED}Invalid choice${NC}" ;;
        esac
    done
}

#═══════════════════════════════════════════════════════════════════════
# Connection Info Display
#═══════════════════════════════════════════════════════════════════════

_print_connection_info() {
    if _paqet_installed; then
        local _server="$REMOTE_SERVER"
        [ "$ROLE" = "server" ] && _server="$(_public_ip "$LOCAL_IP"):${LISTEN_PORT:-8443}"
        echo -e "  ${GREEN}${BOLD}━━━ PAQET ━━━${NC}"
        echo ""
        echo -e "  ${YELLOW}╔═══════════════════════════════════════════════════════════╗${NC}"
        echo -e "  ${YELLOW}║${NC}  Server:  ${BOLD}${_server:-not set}${NC}"
        echo -e "  ${YELLOW}║${NC}  Key:     ${BOLD}${ENCRYPTION_KEY:-not set}${NC}"
        echo -e "  ${YELLOW}║${NC}  Version: ${BOLD}$(_installed_paqet_version)${NC} (must be the same on server and clients)"
        echo -e "  ${YELLOW}╚═══════════════════════════════════════════════════════════╝${NC}"
        echo ""
        if [ "$ROLE" = "client" ] && [ "${ROUTING_MODE:-socks5}" = "forward" ]; then
            echo -e "  ${DIM}Port forwarding: port ${FORWARD_PORT:-14000} -> ${FORWARD_TARGET} (tcp+udp)${NC}"
        else
            echo -e "  ${DIM}Client proxy: 127.0.0.1:${SOCKS_PORT:-1080} (SOCKS5)${NC}"
        fi
        echo ""
    fi

    if _gfk_installed; then
        local gfk_ip="$GFK_SERVER_IP"
        [ "$ROLE" = "server" ] && gfk_ip=$(_public_ip "$gfk_ip")
        echo -e "  ${MAGENTA}${BOLD}━━━ GFW-KNOCKER ━━━${NC}"
        echo ""
        echo -e "  ${YELLOW}╔═══════════════════════════════════════════════════════════╗${NC}"
        echo -e "  ${YELLOW}║${NC}  Server IP:  ${BOLD}${gfk_ip:-not set}${NC}"
        echo -e "  ${YELLOW}║${NC}  Auth Code:  ${BOLD}${GFK_AUTH_CODE:-not set}${NC}"
        echo -e "  ${YELLOW}║${NC}  Mappings:   ${BOLD}${GFK_PORT_MAPPINGS:-14000:443}${NC}"
        echo -e "  ${YELLOW}╚═══════════════════════════════════════════════════════════╝${NC}"
        echo ""
        echo -e "  ${DIM}VIO port: ${GFK_VIO_PORT:-45000} | QUIC port: ${GFK_QUIC_PORT:-25000} | TCP flags: ${GFK_TCP_FLAGS:-AP}${NC}"
        echo -e "  ${DIM}Client proxy: 127.0.0.1:$(_gfk_socks_port) (SOCKS5)${NC}"
        echo ""
    fi
    if _paqet_installed || _gfk_installed; then export_config_string; fi
}

show_connection_info() {
    _has_tty && clear 2>/dev/null
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  CLIENT CONNECTION INFO${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""

    _load_settings

    _print_connection_info
    if ! _paqet_installed && ! _gfk_installed; then
        echo -e "  ${YELLOW}No backends installed yet.${NC}"
        echo ""
        echo "  Run 'sudo paqctl menu' and select 'Settings & Tools'"
        echo "  to install a backend."
        echo ""
    fi

    _has_tty && read -n 1 -s -r -p "  Press any key to return..." < /dev/tty
    return 0
}

#═══════════════════════════════════════════════════════════════════════
# Interactive Menu
#═══════════════════════════════════════════════════════════════════════

# With two backends and a new role, the other backend's config is for the old role
_sync_other_backend() {
    if [ "$BACKEND" = "gfw-knocker" ]; then
        _paqet_installed && [ -f "$INSTALL_DIR/config.yaml" ] || return 0
        [ "$(_yaml_value role)" = "$ROLE" ] && return 0
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" &>/dev/null && return 0
        rm -f "$INSTALL_DIR/config.yaml"
        touch "$INSTALL_DIR/.stopped-paqet"
        log_warn "paqet needs new settings for the ${ROLE} role. Start it with: sudo paqctl start-paqet"
    else
        _gfk_installed || return 0
        [ -n "$GFK_AUTH_CODE" ] && generate_gfk_config &>/dev/null && return 0
        rm -f "$GFK_DIR/parameters.py"
        touch "$INSTALL_DIR/.stopped-gfk"
        log_warn "gfw-knocker needs new settings for the ${ROLE} role."
    fi
}

_wizard() {
    local input
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  PAQCTL CONFIGURATION WIZARD${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "${BOLD}Select backend:${NC}"
    echo "  1. paqet       (Go/KCP, built-in SOCKS5, single binary)"
    echo "  2. gfw-knocker (Python/QUIC, port forwarding + SOCKS5)"
    echo ""
    input=""
    read -p "  Enter choice [1/2]: " input < /dev/tty || true
    if [ "$input" = "2" ]; then BACKEND="gfw-knocker"; else BACKEND="paqet"; fi
    echo ""
    log_info "Selected backend: $BACKEND"
    echo ""

    echo -e "${BOLD}Select role:${NC}"
    echo "  1. Server  (accept connections from clients)"
    echo "  2. Client  (connect to a server, provides SOCKS5 proxy)"
    echo ""
    input=""
    read -p "  Enter choice [1/2]: " input < /dev/tty || true
    case "$input" in
        1) ROLE="server" ;;
        2) ROLE="client" ;;
        *) log_warn "No valid choice. Defaulting to server."; ROLE="server" ;;
    esac
    echo ""
    log_info "Selected role: $ROLE"
    echo ""

    if [ "$BACKEND" = "gfw-knocker" ]; then
        if [ "$ROLE" = "server" ] && ! check_xray_installed && ! _use_systemd; then
            log_error "A GFK server needs systemd, because the Xray installer requires it. Use the paqet backend here."
            return 1
        fi
        if [ "$ROLE" = "server" ] && [ -z "$GFK_SERVER_IP" ]; then
            detect_network
            GFK_SERVER_IP=$(_public_ip "$DETECTED_IP")
            echo ""
        fi
        _change_config_gfk || return 1
    else
        _ask_paqet_config || return 1
        select_performance_profile
    fi

    echo ""
    input=""
    read -p "  Enable OS Kernel Turbo Mode (BBR + 32MB Buffers)? [Y/n]: " input < /dev/tty || true
    if [[ "$input" =~ ^[nN] ]]; then TURBO_ENABLED="false"; else TURBO_ENABLED="true"; fi
    input=""
    read -p "  Enable Self-Healing Watchdog (Auto-Recovery Service)? [Y/n]: " input < /dev/tty || true
    if [[ "$input" =~ ^[nN] ]]; then WATCHDOG_ENABLED="false"; else WATCHDOG_ENABLED="true"; fi
    echo ""
    return 0
}

# A reinstall that fails must not leave the old tunnel stopped
_install_failed() {
    if [ "$_was_running" = true ]; then
        log_info "Starting the previous setup again..."
        "$INSTALL_DIR/paqctl" start
    fi
    exit 1
}

# Steps 3 to 7 of the installer
install_paqctl() {
    local _try=1 _started=true choice="" _had_settings=false _was_running=false _had_gfk=false
    [ -f "$INSTALL_DIR/settings.conf" ] && _had_settings=true
    is_running && _was_running=true
    _gfk_installed && _had_gfk=true

    log_info "Step 3/7: Configuration..."
    # Nothing is saved until every answer is valid
    _WIZARD=1
    until _wizard; do
        _load_settings
        if [ $_try -ge 3 ] || ! _has_tty; then
            log_error "Setup was not completed. Run the installer again."
            exit 1
        fi
        _try=$((_try + 1))
        log_warn "Please answer the questions again."
    done
    unset _WIZARD

    log_info "Step 4/7: Setting up ${BACKEND} backend..."
    if [ "$_had_settings" = true ]; then
        # Stop with the saved settings, because they hold the old role, ports and backend
        "$INSTALL_DIR/paqctl" stop &>/dev/null || true
    fi
    if [ "$BACKEND" = "gfw-knocker" ]; then
        if ! _install_gfk_components; then
            log_error "The GFK setup failed. Fix the problem above and run the installer again."
            # Without this the half installed backend would count as installed
            [ "$_had_gfk" = false ] && rm -f "$GFK_DIR"/quic_*.py
            _install_failed
        fi
        _paqet_installed && touch "$INSTALL_DIR/.stopped-paqet"
        rm -f "$INSTALL_DIR/.stopped-gfk"
    else
        if [ "$(_installed_paqet_version)" = "$PAQET_VERSION_PINNED" ]; then
            log_success "paqet ${PAQET_VERSION_PINNED} is already installed"
        elif ! download_paqet "$PAQET_VERSION_PINNED"; then
            log_error "paqet could not be installed. Fix the problem above and run the installer again."
            _install_failed
        fi
        PAQET_VERSION="$PAQET_VERSION_PINNED"
        generate_paqet_yaml "$INSTALL_DIR/config.yaml" || _install_failed
        log_success "Configuration saved to $INSTALL_DIR/config.yaml"
        _gfk_installed && touch "$INSTALL_DIR/.stopped-gfk"
        rm -f "$INSTALL_DIR/.stopped-paqet"
    fi
    save_settings || exit 1
    _sync_other_backend
    echo ""

    log_info "Step 5/7: Firewall setup..."
    # Rules of an earlier role or port
    _remove_all_paqctl_firewall_rules
    if [ -n "$(_firewall_rules)" ]; then
        log_info "The service adds the needed rules at every start"
    else
        log_info "Client mode - no firewall rules needed"
    fi
    echo ""

    log_info "Step 6/7: Setting up service..."
    _setup_service
    _setup_logrotate
    if [ "$TURBO_ENABLED" = "true" ]; then
        apply_turbo_mode
    elif [ -f /etc/sysctl.d/99-paqctl-turbo.conf ]; then
        remove_turbo_mode
    fi
    if [ "$WATCHDOG_ENABLED" = "true" ]; then
        manage_watchdog enable
    elif [ "$_had_settings" = true ]; then
        manage_watchdog disable
    fi
    echo ""

    log_info "Step 7/7: Starting ${BACKEND}..."
    start_paqet || _started=false

    echo ""
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    if [ "$_started" = true ]; then
        echo -e "${GREEN}${BOLD}  INSTALLATION COMPLETE!${NC}"
    else
        echo -e "${RED}${BOLD}  INSTALLED, BUT ${BACKEND} DID NOT START${NC}"
        echo -e "  Check: ${BOLD}sudo paqctl logs${NC} and ${BOLD}sudo paqctl health${NC}"
    fi
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  Backend:    ${BOLD}${BACKEND}${NC}"
    echo -e "  Role:       ${BOLD}${ROLE}${NC}"
    if [ "$ROLE" = "server" ]; then
        if [ "$BACKEND" = "gfw-knocker" ]; then
            if [ "${XRAY_PANEL_DETECTED:-false}" = "true" ]; then
                echo -e "  Xray:       ${BOLD}existing panel, reachable on the client at 127.0.0.1:${GFK_PORT_MAPPINGS%%:*}${NC}"
            else
                echo -e "  Xray:       ${BOLD}SOCKS5 proxy installed${NC}"
            fi
            echo -e "  ${YELLOW}Allow TCP port ${GFK_VIO_PORT} in your provider's firewall.${NC}"
        else
            echo -e "  ${YELLOW}Allow TCP port ${LISTEN_PORT} in your provider's firewall.${NC}"
        fi
        echo ""
        echo -e "${YELLOW}${BOLD}  CLIENT CONNECTION INFO - SAVE THIS!${NC}"
        echo ""
        _print_connection_info
    else
        if [ "$BACKEND" = "paqet" ] && [ "$ROUTING_MODE" = "forward" ]; then
            echo -e "  Server:     ${BOLD}${REMOTE_SERVER}${NC}"
            echo -e "  Forward:    ${BOLD}port ${FORWARD_PORT} -> ${FORWARD_TARGET} (tcp+udp)${NC}"
        else
            local _port="$SOCKS_PORT" _server="$REMOTE_SERVER"
            [ "$BACKEND" = "gfw-knocker" ] && _port=$(_gfk_socks_port) && _server="$GFK_SERVER_IP"
            echo -e "  Server:     ${BOLD}${_server}${NC}"
            echo -e "  SOCKS5:     ${BOLD}127.0.0.1:${_port}${NC}"
        fi
        [ "$BACKEND" = "paqet" ] && echo -e "  Version:    ${BOLD}$(_installed_paqet_version)${NC} ${YELLOW}(the server must run the same version)${NC}"
        echo ""
        echo -e "  ${YELLOW}Test your connection:${NC}  ${BOLD}sudo paqctl health${NC}"
    fi

    echo ""
    echo -e "  ${CYAN}Management commands:${NC}"
    echo "    sudo paqctl menu       Interactive menu"
    echo "    sudo paqctl status     Check status"
    echo "    sudo paqctl health     Health check"
    echo "    sudo paqctl logs       View logs"
    echo "    sudo paqctl info       Connection info for clients"
    echo "    sudo paqctl update     Check for updates"
    echo "    sudo paqctl help       All commands"
    echo ""
    if _has_tty; then
        echo -e "  ${CYAN}Press Y to open the management menu, or any other key to exit...${NC}"
        read -n 1 -r choice < /dev/tty || true
        echo ""
        [[ "$choice" =~ ^[Yy]$ ]] && exec "$INSTALL_DIR/paqctl" menu
    fi
    echo -e "  ${GREEN}Run 'sudo paqctl menu' when ready.${NC}"
    echo ""
    [ "$_started" = true ]
}

show_menu() {
    # Auto-fix systemd service if in failed state
    if command -v systemctl &>/dev/null && [ -d /run/systemd/system ]; then
        local svc_state=$(systemctl is-active paqctl.service 2>/dev/null)
        if [ "$svc_state" = "failed" ]; then
            systemctl reset-failed paqctl.service 2>/dev/null || true
        fi
    fi

    # Reload settings
    _load_settings

    local paqet_installed=false
    local gfk_installed=false
    local redraw=true

    while true; do
        if [ "$redraw" = true ]; then
            # Another terminal may have changed something
            _load_settings
            # Re-check what's installed each redraw
            paqet_installed=false
            gfk_installed=false
            [ -f "$INSTALL_DIR/bin/paqet" ] && paqet_installed=true
            if [ "$ROLE" = "server" ]; then
                [ -d "$GFK_DIR" ] && [ -f "$GFK_DIR/quic_server.py" ] && gfk_installed=true
            else
                [ -d "$GFK_DIR" ] && [ -f "$GFK_DIR/quic_client.py" ] && gfk_installed=true
            fi

            clear
            print_header

            # Status line showing both backends
            local boot_badge=""
            if command -v systemctl &>/dev/null && [ -d /run/systemd/system ]; then
                if systemctl is-enabled paqctl.service &>/dev/null; then
                    boot_badge="  |  Boot: ${GREEN}enabled${NC}"
                else
                    boot_badge="  |  Boot: ${YELLOW}disabled${NC}"
                fi
            fi
            echo -e "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
            echo -e "  ${BOLD}BACKEND STATUS${NC}  (Role: ${ROLE})${boot_badge}"
            echo -e "${CYAN}─────────────────────────────────────────────────────────────────${NC}"

            # Paqet status
            if [ "$paqet_installed" = true ]; then
                local _paqet_info=""
                if [ "$ROLE" = "server" ]; then
                    _paqet_info="Port: ${LISTEN_PORT:-8443}"
                else
                    _paqet_info="Server: ${REMOTE_SERVER:-N/A}  |  SOCKS5: 127.0.0.1:${SOCKS_PORT:-1080}"
                    [ "${ROUTING_MODE:-socks5}" = "forward" ] && _paqet_info="Server: ${REMOTE_SERVER:-N/A}  |  Forward: ${FORWARD_PORT:-14000}"
                fi
                if is_paqet_running; then
                    echo -e "  Paqet:       ${GREEN}● Running${NC}  |  ${_paqet_info}"
                else
                    echo -e "  Paqet:       ${RED}○ Stopped${NC}  |  ${_paqet_info}"
                fi
            else
                echo -e "  Paqet:       ${DIM}not installed${NC}"
            fi

            # GFK status
            if [ "$gfk_installed" = true ]; then
                if is_gfk_running; then
                    local _gfk_info=""
                    [ "$ROLE" = "client" ] && _gfk_info="  |  SOCKS5: 127.0.0.1:$(_gfk_socks_port)"
                    echo -e "  GFK:         ${GREEN}● Running${NC}  |  VIO: ${GFK_VIO_PORT:-45000}${_gfk_info}"
                else
                    echo -e "  GFK:         ${RED}○ Stopped${NC}  |  VIO: ${GFK_VIO_PORT:-45000}"
                fi
            else
                echo -e "  GFK:         ${DIM}not installed${NC}"
            fi

            echo -e "${CYAN}─────────────────────────────────────────────────────────────────${NC}"

            echo ""
            echo -e "  ${CYAN}MAIN MENU${NC}"
            echo ""
            echo "  1. View status"
            echo "  2. View logs"
            echo "  3. Health check"
            echo "  4. Update"
            echo ""

            # Paqet controls
            if [ "$paqet_installed" = true ]; then
                if is_paqet_running; then
                    echo -e "  p. ${RED}Stop${NC} Paqet"
                else
                    echo -e "  p. ${GREEN}Start${NC} Paqet"
                fi
            fi

            # GFK controls
            if [ "$gfk_installed" = true ]; then
                if is_gfk_running; then
                    echo -e "  g. ${RED}Stop${NC} GFK"
                else
                    echo -e "  g. ${GREEN}Start${NC} GFK"
                fi
            fi

            # Start/Stop all
            if [ "$paqet_installed" = true ] && [ "$gfk_installed" = true ]; then
                echo ""
                if is_paqet_running && is_gfk_running; then
                    echo -e "  a. ${RED}Stop ALL${NC} backends"
                elif ! is_paqet_running && ! is_gfk_running; then
                    echo -e "  a. ${GREEN}Start ALL${NC} backends"
                else
                    echo "  a. Toggle ALL backends"
                fi
            fi

            echo ""
            echo "  r. Quick Restart Service"
            echo "  b. Toggle Auto-start on Boot"
            echo "  8. Settings & Tools"
            echo -e "  ${GREEN}t. Performance Tuning & Supercharging${NC}"
            echo -e "  ${YELLOW}c. Connection Info${NC}"
            echo "  i. Info & Help"
            echo -e "  ${RED}u. Uninstall${NC}"
            echo "  0. Exit"
            echo -e "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
            echo ""
            redraw=false
        fi

        echo -n "  Select option: "
        if ! read choice < /dev/tty 2>/dev/null; then
            log_error "Cannot read input. If piped, run: sudo paqctl menu"
            exit 1
        fi

        case "$choice" in
            1) show_status; read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true; redraw=true ;;
            2) show_logs; redraw=true ;;
            3) health_check; read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true; redraw=true ;;
            4) update_paqet; read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true; redraw=true ;;
            p|P)
                if [ "$paqet_installed" = true ]; then
                    if is_paqet_running; then
                        stop_paqet_backend
                    else
                        start_paqet_backend
                    fi
                    read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true
                else
                    echo -e "  ${YELLOW}Paqet not installed${NC}"
                fi
                redraw=true
                ;;
            g|G)
                if [ "$gfk_installed" = true ]; then
                    if is_gfk_running; then
                        stop_gfk_backend
                    else
                        start_gfk_backend
                    fi
                    read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true
                else
                    echo -e "  ${YELLOW}GFK not installed${NC}"
                fi
                redraw=true
                ;;
            a|A)
                if [ "$paqet_installed" = true ] && [ "$gfk_installed" = true ]; then
                    if is_paqet_running && is_gfk_running; then
                        stop_paqet
                    elif ! is_paqet_running && ! is_gfk_running; then
                        _start_all
                    else
                        # Mixed state - ask user
                        echo ""
                        echo "  1. Start all backends"
                        echo "  2. Stop all backends"
                        echo -n "  Choice: "
                        local subchoice=""
                        read subchoice < /dev/tty || true
                        case "$subchoice" in
                            1) _start_all ;;
                            2) stop_paqet ;;
                        esac
                    fi
                    read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true
                fi
                redraw=true
                ;;
            r|R) restart_paqet; read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true; redraw=true ;;
            b|B) _toggle_autostart; read -n 1 -s -r -p "  Press any key to return..." < /dev/tty || true; redraw=true ;;
            8) show_settings_menu; redraw=true ;;
            t|T) tune_menu; redraw=true ;;
            c|C) show_connection_info; redraw=true ;;
            i|I) show_info_menu; redraw=true ;;
            u|U) uninstall_paqctl && exit 0; redraw=true ;;
            0) echo "  Exiting."; exit 0 ;;
            "") ;;
            *) echo -e "  ${RED}Invalid choice: ${NC}${YELLOW}$choice${NC}" ;;
        esac
    done
}

#═══════════════════════════════════════════════════════════════════════
# CLI Command Router
#═══════════════════════════════════════════════════════════════════════

case "${1:-menu}" in
    status)           show_status ;;
    start)            start_paqet ;;
    stop)             stop_paqet ;;
    restart)          restart_paqet ;;
    start-paqet)      start_paqet_backend ;;
    stop-paqet)       stop_paqet_backend ;;
    start-gfk)        start_gfk_backend ;;
    stop-gfk)         stop_gfk_backend ;;
    start-all)        _start_all ;;
    stop-all)         stop_paqet ;;
    logs)             show_logs ;;
    health)           health_check ;;
    update)           update_paqet ;;
    config)           change_config ;;
    secret)           generate_secret ;;
    firewall)         show_firewall ;;
    rollback)         rollback_paqet ;;
    ping)             run_ping ;;
    dump)             run_dump ;;
    backup)           backup_config ;;
    restore)          restore_config ;;
    top|monitor|clients) show_active_clients ;;
    speed|speedtest)  run_speedtest ;;
    dns|routing|check-dns) check_proxy_routing ;;
    ban|unban)        manage_ip_ban "$1" "$2" ;;
    rotate|rotate-key) rotate_key ;;
    clean|cleanup)    system_cleanup ;;
    export|share)     export_config_string ;;
    import)           import_config_string ;;
    turbo)            apply_turbo_mode ;;
    turbo-off)        remove_turbo_mode ;;
    watchdog)         manage_watchdog "${2:-status}" ;;
    tune|tuning)      tune_menu ;;
    info|details|client) show_connection_info ;;
    enable|boot-enable)   _toggle_autostart enable ;;
    disable|boot-disable) _toggle_autostart disable ;;
    telegram)         show_telegram_menu ;;
    uninstall)        uninstall_paqctl ;;
    version)          show_version ;;
    help|--help|-h)   show_help ;;
    menu)             show_menu ;;
    # Internal commands, used by the services, the installer and the updater
    _apply-firewall)  rm -f "$INSTALL_DIR/.stopped" /run/paqctl.stopped; _apply_firewall ;;
    _remove-firewall) _remove_firewall ;;
    _remove-all-firewall) _remove_all_paqctl_firewall_rules ;;
    _setup-service)   _setup_service ;;
    _setup-logrotate) _setup_logrotate ;;
    _refresh)         _refresh_components ;;
    _install)         install_paqctl ;;
    _update-backends) _update_backends ;;
    *)
        echo -e "${RED}Unknown command: $1${NC}"
        echo "Run 'sudo paqctl help' for usage."
        exit 1
        ;;
esac
MANAGEMENT

    # Replace the placeholder. A full disk must not replace a working script with a cut-off one
    if ! sed "s#REPLACE_ME_INSTALL_DIR#$INSTALL_DIR#g" "$tmp_script" > "$tmp_script.sed" || \
       ! mv "$tmp_script.sed" "$tmp_script" || ! bash -n "$tmp_script" 2>/dev/null || ! chmod 755 "$tmp_script"; then
        log_error "Failed to write the management script (is the disk full?)"
        rm -f "$tmp_script" "$tmp_script.sed"
        return 1
    fi
    if ! mv -f "$tmp_script" "$INSTALL_DIR/paqctl"; then
        log_error "Failed to install management script"
        rm -f "$tmp_script"
        return 1
    fi

    # Create symlink
    mkdir -p /usr/local/bin
    if ! ln -sf "$INSTALL_DIR/paqctl" /usr/local/bin/paqctl; then
        log_error "Failed to create /usr/local/bin/paqctl"
        return 1
    fi

    log_success "Management script installed → /usr/local/bin/paqctl"
}

#═══════════════════════════════════════════════════════════════════════
# Main Installation Flow
#═══════════════════════════════════════════════════════════════════════

main() {
    check_root
    print_header

    # Check if already installed
    if [ -f "$INSTALL_DIR/settings.conf" ] && { [ -x "$INSTALL_DIR/bin/paqet" ] || [ -f "$INSTALL_DIR/gfk/mainserver.py" ]; }; then
        log_info "paqctl is already installed."
        echo ""
        echo "  1. Reinstall / Reconfigure"
        echo "  2. Open menu  (same as: sudo paqctl menu)"
        echo "  3. Exit"
        echo ""
        local choice=""
        { : < /dev/tty; } 2>/dev/null || { log_warn "No terminal to ask on. Nothing was changed."; exit 0; }
        read -p "  Choice [1-3]: " choice < /dev/tty || true
        case "$choice" in
            1) log_info "Reinstalling..." ;;
            2) exec "$INSTALL_DIR/paqctl" menu ;;
            *) exit 0 ;;
        esac
    fi

    log_info "Step 1/7: Detecting operating system..."
    detect_os
    echo ""

    log_info "Step 2/7: Installing dependencies..."
    check_dependencies
    create_management_script || exit 1
    echo ""

    # Steps 3 to 7: questions, downloads, service
    exec "$INSTALL_DIR/paqctl" _install
}

# Handle command line arguments
case "${1:-}" in
    --update-components)
        # Called by 'paqctl update'
        check_root
        create_management_script || exit 1
        "$INSTALL_DIR/paqctl" _refresh || log_warn "Some generated files could not be refreshed"
        ;;
    menu)
        check_root
        if [ ! -x "$INSTALL_DIR/paqctl" ]; then
            log_error "paqctl is not installed. Run the installer first."
            exit 1
        fi
        exec "$INSTALL_DIR/paqctl" menu
        ;;
    *)
        main "$@"
        ;;
esac
