#!/usr/bin/env bash
# =============================================================================
#  Backhaul Free - Tunnel Manager
#  Version : 1.1.1
#  Author  : Community Project
#  Supports: TCP | TCPMUX | WSMUX | WSSMUX
#  Roles   : Iran (Server) | Kharej (Client)
#  Features: Direct SSH Config Sync, Advanced Monitoring, Preset Tuning
# =============================================================================
set -uo pipefail

# ─── Global role ─────────────────────────────────────────────────────────────
SERVER_ROLE=""

# ─── Colors & Symbols ────────────────────────────────────────────────────────
RED='\033[0;31m';    LRED='\033[1;31m'
GREEN='\033[0;32m';  LGREEN='\033[1;32m'
YELLOW='\033[1;33m'; LYELLOW='\033[0;33m'
BLUE='\033[0;34m';   LBLUE='\033[1;34m'
CYAN='\033[0;36m';   LCYAN='\033[1;36m'
MAGENTA='\033[0;35m';LMAGENTA='\033[1;35m'
WHITE='\033[1;37m';  GRAY='\033[0;37m'
DIM='\033[2m';       BOLD='\033[1m'
NC='\033[0m'

OK="${LGREEN}✔${NC}"; FAIL="${LRED}✘${NC}"; WARN="${YELLOW}⚠${NC}"
INFO="${LBLUE}ℹ${NC}"; ARROW="${CYAN}›${NC}"; BULLET="${MAGENTA}•${NC}"

# ─── Paths & Defaults ────────────────────────────────────────────────────────
INSTALL_DIR="/etc/backhaul"
BINARY="/usr/local/bin/backhaul"
CERT_DIR="$INSTALL_DIR/certs"
SERVICE_DIR="/etc/systemd/system"
BACKUP_DIR="$INSTALL_DIR/backups"
SYNC_SSH_KEY="$INSTALL_DIR/.sync_key"
SYNC_REMOTE_USER="root"
SYNC_REMOTE_PORT="22"

# ─── Helpers ─────────────────────────────────────────────────────────────────
die()        { echo -e "${FAIL} ${LRED}$*${NC}" >&2; exit 1; }
info()       { echo -e "${INFO} ${CYAN}$*${NC}"; }
success()    { echo -e "${OK}  ${LGREEN}$*${NC}"; }
warn()       { echo -e "${WARN} ${YELLOW}$*${NC}"; }
prompt()     { echo -ne "${ARROW} ${WHITE}$* ${NC}"; }
section()    { echo -e "\n${BOLD}${LBLUE}══ $* ══${NC}"; }
separator()  { echo -e "${DIM}$(printf '─%.0s' {1..60})${NC}"; }
press_enter(){ echo -e "\n${DIM}Press [Enter] to continue...${NC}"; read -r _; }

require_root() {
    [[ $EUID -eq 0 ]] || die "This script must be run as root."
}

check_binary() {
    if [[ ! -x "$BINARY" ]]; then
        warn "Backhaul binary not found. Please install it first (Main Menu → Option 7)."
        press_enter
        return 1
    fi
}

detect_role() {
    if systemctl list-units --type=service --state=running 2>/dev/null | grep -q "backhaul-iran"; then
        echo "iran"
    elif systemctl list-units --type=service --state=running 2>/dev/null | grep -q "backhaul-kharej"; then
        echo "kharej"
    else
        if find "$INSTALL_DIR" -maxdepth 1 -name "iran-*.toml" 2>/dev/null | head -1 | grep -q .; then
            echo "iran"
        elif find "$INSTALL_DIR" -maxdepth 1 -name "kharej-*.toml" 2>/dev/null | head -1 | grep -q .; then
            echo "kharej"
        else
            echo "unknown"
        fi
    fi
}

get_local_ip() {
    hostname -I 2>/dev/null | awk '{print $1}' || ip route get 1 2>/dev/null | awk '{print $7}' || echo "unknown"
}

service_status_color() {
    local svc="$1"
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
        echo -e "${LGREEN}● RUNNING${NC}"
    elif systemctl is-enabled --quiet "$svc" 2>/dev/null; then
        echo -e "${YELLOW}○ STOPPED${NC}"
    else
        echo -e "${RED}✗ UNKNOWN${NC}"
    fi
}

port_in_use() {
    local port="$1"
    if command -v ss &>/dev/null; then
        ss -tlnp 2>/dev/null | grep -q "[: ]${port}[[:space:]]" && return 0
    fi
    if command -v netstat &>/dev/null; then
        netstat -tlnp 2>/dev/null | grep -q "[:.]${port}[[:space:]]" && return 0
    fi
    return 1
}

is_valid_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 ))
}

is_valid_bool() {
    [[ "$1" == "true" ]] || [[ "$1" == "false" ]]
}

is_valid_ip() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

toml_escape() {
    local s="$1"
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\r'/\\r}
    s=${s//$'\n'/\\n}
    s=${s//$'\t'/\\t}
    printf '%s' "$s"
}

get_service_config_path() {
    local svc="$1"
    local unit="${svc%.service}"
    local cfg=""

    if [[ "$unit" =~ ^backhaul-(iran|kharej)-([a-z0-9]+)-([0-9]+)$ ]]; then
        cfg="$INSTALL_DIR/${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}.toml"
        if [[ -f "$cfg" ]]; then
            printf '%s\n' "$cfg"
            return 0
        fi
    fi

    local exec_line
    exec_line=$(systemctl cat "$svc" 2>/dev/null \
        | awk -F'ExecStart=' '/^[[:space:]]*ExecStart=/{print $2; exit}')
    [[ -z "$exec_line" ]] && return 1
    [[ "$exec_line" == *" -c "* ]] || return 1

    cfg="${exec_line##* -c }"
    cfg="${cfg%%[[:space:]]*}"

    if [[ "$cfg" == "$INSTALL_DIR"/*.toml ]] && [[ -f "$cfg" ]]; then
        printf '%s\n' "$cfg"
        return 0
    fi
    return 1
}

backup_config() {
    local file="$1"
    [[ -f "$file" ]] || return
    mkdir -p "$BACKUP_DIR"
    local ts
    ts=$(date +%Y%m%d-%H%M%S)
    cp "$file" "$BACKUP_DIR/$(basename "$file").bak.${ts}"
}

generate_ssl_cert() {
    mkdir -p "$CERT_DIR"
    if [[ ! -f "$CERT_DIR/wssmux.crt" ]] || [[ ! -f "$CERT_DIR/wssmux.key" ]]; then
        info "Generating self-signed TLS certificate for WSSMUX..."
        if openssl req -x509 -newkey rsa:2048 -keyout "$CERT_DIR/wssmux.key" \
            -out "$CERT_DIR/wssmux.crt" -days 3650 -nodes \
            -subj "/CN=backhaul-wssmux" 2>/dev/null; then
        success "TLS certificate generated."
    else
        die "Failed to generate TLS certificate. Is openssl installed?"
    fi
    fi
}

# ─── DIRECT SYNC FUNCTIONS ───────────────────────────────────────────────────
_setup_ssh_key() {
    if [[ ! -f "$SYNC_SSH_KEY" ]]; then
        info "Generating dedicated SSH key for sync..."
        ssh-keygen -t ed25519 -f "$SYNC_SSH_KEY" -N "" -q || die "Failed to generate SSH key."
        success "Sync key generated at $SYNC_SSH_KEY"
    fi
}

_sync_config_to_peer() {
    local local_cfg="$1"
    local peer_ip="$2"
    local svc_name="$3"

    _setup_ssh_key

    info "Testing SSH connection to $peer_ip..."
    if ! ssh -i "$SYNC_SSH_KEY" -o StrictHostKeyChecking=no -o ConnectTimeout=5 \
             -p "$SYNC_REMOTE_PORT" "${SYNC_REMOTE_USER}@${peer_ip}" "echo ok" &>/dev/null; then

        warn "SSH access denied or unreachable."
        echo -e "  ${DIM}Please copy this public key to the peer server manually:${NC}"
        echo -e "  ${LYELLOW}$(cat "${SYNC_SSH_KEY}.pub")${NC}"
        echo -e "  ${DIM}Run on peer: mkdir -p ~/.ssh && echo 'KEY_ABOVE' >> ~/.ssh/authorized_keys${NC}"
        press_enter
        return 1
    fi

    info "Syncing config to $peer_ip:$INSTALL_DIR/..."
    scp -i "$SYNC_SSH_KEY" -o StrictHostKeyChecking=no -P "$SYNC_REMOTE_PORT" \
        "$local_cfg" "${SYNC_REMOTE_USER}@${peer_ip}:${INSTALL_DIR}/$(basename "$local_cfg")" \
        || { warn "Failed to transfer config file."; return 1; }

    info "Restarting service '$svc_name' on peer..."
    ssh -i "$SYNC_SSH_KEY" -o StrictHostKeyChecking=no -p "$SYNC_REMOTE_PORT" \
        "${SYNC_REMOTE_USER}@${peer_ip}" "systemctl restart '$svc_name' && systemctl is-active --quiet '$svc_name'" \
        || { warn "Peer service failed to start after sync."; return 1; }

    success "Config synced and service restarted on $peer_ip successfully."
    return 0
}

menu_sync_configs() {
    section "Direct Config Sync (SSH)"
    check_binary || return

    local configs=()
    while IFS= read -r f; do configs+=("$f"); done \
        < <(find "$INSTALL_DIR" -maxdepth 1 -name "*.toml" 2>/dev/null | sort)

    if [[ ${#configs[@]} -eq 0 ]]; then
        warn "No config files found to sync."
        press_enter; return
    fi

    echo -e "  ${BOLD}${WHITE}Select config to sync:${NC}"
    local i=1
    for cfg in "${configs[@]}"; do
        echo -e "  ${WHITE}[$i]${NC} ${CYAN}$(basename "$cfg")${NC}"
        ((i++))
    done
    echo -e "  ${WHITE}[0]${NC} Back"
    separator
    prompt "Choice:"; read -r sel
    [[ "$sel" == "0" ]] && return

    if ! [[ "$sel" =~ ^[0-9]+$ ]] || (( sel < 1 || sel > ${#configs[@]} )); then
        warn "Invalid selection"; return
    fi

    local chosen="${configs[$((sel-1))]}"
    prompt "Enter PEER server IP address:"; read -r peer_ip
    [[ -z "$peer_ip" ]] && { warn "IP cannot be empty."; return; }

    local base; base=$(basename "$chosen" .toml)
    local target_svc="backhaul-${base}.service"

    echo ""
    echo -e "  ${BULLET} Source : ${DIM}$chosen${NC}"
    echo -e "  ${BULLET} Target : ${WHITE}${peer_ip}:${INSTALL_DIR}/${base}.toml${NC}"
    echo -e "  ${BULLET} Service: ${CYAN}$target_svc${NC}"
    separator
    prompt "Confirm sync? [y/N]:"; read -r confirm
    [[ "${confirm,,}" != "y" ]] && return

    _sync_config_to_peer "$chosen" "$peer_ip" "$target_svc"
    press_enter
}

# ─── Ask & Set Server Role ───────────────────────────────────────────────────
_print_logo() {
    echo -e "${BOLD}${LCYAN}"
    cat << 'LOGO'
██████╗  █████╗  ██████╗██╗  ██╗██╗  ██╗ █████╗ ██╗   ██╗██╗     
██╔══██╗██╔══██╗██╔════╝██║ ██╔╝██║  ██║██╔══██╗██║   ██║██║     
██████╔╝███████║██║     █████╔╝ ███████║███████║██║   ██║██║     
██╔══██╗██╔══██║██║     ██╔═██╗ ██╔══██║██╔══██║██║   ██║██║     
██████╔╝██║  ██║╚██████╗██║  ██╗██║  ██║██║  ██║╚██████╔╝███████╗
╚═════╝ ╚═╝  ╚═╝ ╚═════╝╚═╝  ╚═╝╚═╝  ╚═╝╚═╝  ╚═╝ ╚═════╝╚══════╝
LOGO
    echo -e "${NC}"
}

ask_server_role() {
    clear
    _print_logo
    echo -e "  ${DIM}Backhaul Free Tunnel Manager v1.1.1${NC}"
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    
    local auto_role
    auto_role=$(detect_role)

    echo -e "\n${BOLD}${WHITE}Which server is this?${NC}"
    echo -e "  ${DIM}This setting applies to all tunnel operations in this session.${NC}\n"
    echo -e "  ${WHITE}[1]${NC} ${LGREEN}IRAN${NC}   — Server inside Iran   ${DIM}(acts as listener / server side)${NC}"
    echo -e "  ${WHITE}[2]${NC} ${LBLUE}KHAREJ${NC} — Server outside Iran  ${DIM}(acts as connector / client side)${NC}"

    if [[ "$auto_role" != "unknown" ]]; then
        echo -e "\n${DIM}  Auto-detected from existing services: ${LYELLOW}${auto_role}${NC}"
        echo -e "  ${DIM}  Press Enter to accept auto-detected role.${NC}"
    fi

    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    prompt "Choice [1/2]:"; read -r _rc

    if [[ -z "$_rc" ]] && [[ "$auto_role" != "unknown" ]]; then
        SERVER_ROLE="$auto_role"
    else
        case "$_rc" in
            1) SERVER_ROLE="iran" ;;
            2) SERVER_ROLE="kharej" ;;
            *)
                warn "Invalid choice${_rc:+" — got '${_rc}'"}${auto_role:+, defaulting to auto-detect or Iran.}"
                if [[ "$auto_role" != "unknown" ]]; then
                    SERVER_ROLE="$auto_role"
                else
                    SERVER_ROLE="iran"
                fi
                ;;
        esac
    fi

    if [[ "$SERVER_ROLE" != "iran" ]] && [[ "$SERVER_ROLE" != "kharej" ]]; then
        SERVER_ROLE="iran"
    fi

    success "Server role set to: ${BOLD}${SERVER_ROLE^^}${NC}"
    sleep 0.8
}

# ─── Header ──────────────────────────────────────────────────────────────────
print_header() {
    clear
    local ip
    ip=$(get_local_ip)
    local role_label role_color
    case "$SERVER_ROLE" in
        iran)   role_label="IRAN  (Server)"; role_color="$LGREEN" ;;
        kharej) role_label="KHAREJ (Client)"; role_color="$LBLUE" ;;
        *)      role_label="NOT SET";         role_color="$YELLOW" ;;
    esac

    _print_logo
    echo -e "  ${DIM}Backhaul Free Tunnel Manager v1.1.1${NC}"
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "  ${GRAY}IP   : ${WHITE}$ip${NC}   ${GRAY}Role : ${role_color}${BOLD}$role_label${NC}"
    if [[ -x "$BINARY" ]]; then
        local ver
        ver=$("$BINARY" --version 2>/dev/null | head -1 || echo "v0.7.x")
        echo -e "  ${GRAY}Binary: ${WHITE}$ver${NC}   ${GRAY}Path : ${DIM}$BINARY${NC}"
    fi
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
}

# ─── INSTALL ─────────────────────────────────────────────────────────────────
menu_install() {
    section "Install / Update Backhaul Binary"
    mkdir -p "$INSTALL_DIR" "$BACKUP_DIR"

    local arch
    arch=$(uname -m)
    local gh_asset
    case "$arch" in
        x86_64)  gh_asset="backhaul_linux_amd64.tar.gz" ;;
        aarch64|arm64) gh_asset="backhaul_linux_arm64.tar.gz" ;;
        *) gh_asset="backhaul_linux_amd64.tar.gz" ;;
    esac

    local gh_url="https://github.com/Musixal/Backhaul/releases/latest/download/${gh_asset}"
    local dest_archive="$INSTALL_DIR/$gh_asset"
    local source_archive=""
    local custom_url=""

    if [[ -x "$BINARY" ]]; then
        local cur_ver
        cur_ver=$("$BINARY" --version 2>/dev/null | head -1 || echo 'unknown')
        echo -e "  ${DIM}Current version: ${cur_ver}${NC}\n"
    fi

    echo -e "  ${BOLD}${WHITE}Select installation source:${NC}\n"
    echo -e "  ${WHITE}[1]${NC} ${LGREEN}GitHub${NC}      — Download latest release automatically"
    echo -e "            ${DIM}(${gh_url})${NC}"
    echo -e "  ${WHITE}[2]${NC} ${LYELLOW}Mirror URL${NC}  — Enter a custom download URL manually"
    echo -e "  ${WHITE}[3]${NC} ${LCYAN}Local file${NC}  — Use a file already on this server"
    echo -e "            ${DIM}(e.g. /root/backhaul_linux_amd64.tar.gz)${NC}"
    echo -e "  ${WHITE}[0]${NC} Cancel"
    separator
    prompt "Choice:"; read -r dl_choice

    case "$dl_choice" in
        1) custom_url="$gh_url" ;;
        2)
            prompt "Enter mirror/custom URL:"; read -r custom_url
            [[ -z "$custom_url" ]] && { warn "No URL entered."; return; }
            ;;
        3)
            prompt "Full path to archive [/root/backhaul_linux_amd64.tar.gz]:"; read -r local_path
            local_path="${local_path:-/root/backhaul_linux_amd64.tar.gz}"
            if [[ ! -f "$local_path" ]]; then
                warn "File not found: $local_path"
                return
            fi
            source_archive="$local_path"
            ;;
        0) return ;;
        *) warn "Invalid choice"; return ;;
    esac

    if [[ -n "$custom_url" ]]; then
        info "Downloading: $custom_url"
        if command -v wget &>/dev/null; then
            wget -q --show-progress -O "$dest_archive" "$custom_url" \
                || { warn "Download failed."; return; }
        elif command -v curl &>/dev/null; then
            curl -L --progress-bar -o "$dest_archive" "$custom_url" \
                || { warn "Download failed."; return; }
        else
            warn "Neither wget nor curl found. Install one and retry."
            return
        fi
        source_archive="$dest_archive"
    fi

    if [[ -x "$BINARY" ]]; then
        local ts
        ts=$(date +%Y%m%d-%H%M%S)
        mkdir -p "$BACKUP_DIR"
        cp "$BINARY" "$BACKUP_DIR/backhaul.bak.${ts}"
        info "Previous binary backed up to $BACKUP_DIR"
    fi

    local tmp_dir
    tmp_dir=$(mktemp -d)
    trap 'rm -rf "$tmp_dir"' RETURN

    info "Extracting archive..."
    tar -xzf "$source_archive" -C "$tmp_dir" 2>/dev/null \
        || { warn "Extraction failed. Is the file a valid tar.gz?"; return; }

    local extracted_bin
    extracted_bin=$(find "$tmp_dir" -type f -name "backhaul" | head -1)
    if [[ -z "$extracted_bin" ]]; then
        warn "Could not find 'backhaul' binary inside the archive."
        return
    fi

    cp "$extracted_bin" "$BINARY"
    chmod +x "$BINARY"

    local new_ver
    new_ver=$("$BINARY" --version 2>/dev/null | head -1 || echo 'OK')
    success "Backhaul installed successfully — $new_ver"
    echo -e "  ${BULLET} Binary : ${CYAN}$BINARY${NC}"
    echo -e "  ${BULLET} Configs: ${DIM}$INSTALL_DIR${NC}"
    press_enter
}

# ─── PRESET DEFAULTS ─────────────────────────────────────────────────────────
PRESET_IRAN_KEEPALIVE=75
PRESET_IRAN_NODELAY=true
PRESET_IRAN_HEARTBEAT=40
PRESET_IRAN_CHANNEL_SIZE=4096
PRESET_IRAN_MUX_CON=8
PRESET_IRAN_MUX_VERSION=1
PRESET_IRAN_MUX_FRAMESIZE=32768
PRESET_IRAN_MUX_RECVBUF=4194304
PRESET_IRAN_MUX_STREAMBUF=65536
PRESET_IRAN_SNIFFER=false
PRESET_IRAN_WEB_PORT=0
PRESET_IRAN_LOG_LEVEL_TCP="info"
PRESET_IRAN_LOG_LEVEL_MUX="info"
PRESET_IRAN_MSS=1360
PRESET_IRAN_SO_RCVBUF=4194304
PRESET_IRAN_SO_SNDBUF=4194304

PRESET_KHAREJ_CONN_POOL=8
PRESET_KHAREJ_AGGRESSIVE_POOL=false
PRESET_KHAREJ_KEEPALIVE=75
PRESET_KHAREJ_DIAL_TIMEOUT=10
PRESET_KHAREJ_RETRY_INTERVAL=3
PRESET_KHAREJ_NODELAY=true
PRESET_KHAREJ_MUX_VERSION=1
PRESET_KHAREJ_MUX_FRAMESIZE=32768
PRESET_KHAREJ_MUX_RECVBUF=4194304
PRESET_KHAREJ_MUX_STREAMBUF=65536
PRESET_KHAREJ_SNIFFER=false
PRESET_KHAREJ_WEB_PORT=0
PRESET_KHAREJ_LOG_LEVEL_TCP="info"
PRESET_KHAREJ_LOG_LEVEL_MUX="info"
PRESET_KHAREJ_MSS=1360
PRESET_KHAREJ_SO_RCVBUF=4194304
PRESET_KHAREJ_SO_SNDBUF=4194304

_show_preset_summary() {
    local role="$1" transport="$2"
    echo -e "\n${BOLD}${WHITE}Preset values that will be applied:${NC}"
    separator
    if [[ "$role" == "iran" ]]; then
        echo -e "  ${BULLET} keepalive_period  = ${LYELLOW}${PRESET_IRAN_KEEPALIVE}${NC}s"
        echo -e "  ${BULLET} nodelay           = ${LYELLOW}${PRESET_IRAN_NODELAY}${NC}"
        echo -e "  ${BULLET} heartbeat         = ${LYELLOW}${PRESET_IRAN_HEARTBEAT}${NC}s"
        echo -e "  ${BULLET} channel_size      = ${LYELLOW}${PRESET_IRAN_CHANNEL_SIZE}${NC}"
        local _ll_iran
        if [[ "$transport" == "tcp" ]]; then
            _ll_iran="$PRESET_IRAN_LOG_LEVEL_TCP"
        else
            _ll_iran="$PRESET_IRAN_LOG_LEVEL_MUX"
        fi
        if [[ "$transport" != "tcp" ]]; then
            echo -e "  ${BULLET} mux_con           = ${LYELLOW}${PRESET_IRAN_MUX_CON}${NC}"
            echo -e "  ${BULLET} mux_version       = ${LYELLOW}${PRESET_IRAN_MUX_VERSION}${NC}"
            echo -e "  ${BULLET} mux_framesize     = ${LYELLOW}${PRESET_IRAN_MUX_FRAMESIZE}${NC} (32KB)"
            echo -e "  ${BULLET} mux_recievebuffer = ${LYELLOW}${PRESET_IRAN_MUX_RECVBUF}${NC} (4MB)"
            echo -e "  ${BULLET} mux_streambuffer  = ${LYELLOW}${PRESET_IRAN_MUX_STREAMBUF}${NC} (64KB)"
        fi
        echo -e "  ${BULLET} log_level         = ${LYELLOW}${_ll_iran}${NC}"
        if [[ "$transport" == "tcp" ]] || [[ "$transport" == "tcpmux" ]]; then
            echo -e "  ${BULLET} mss               = ${LYELLOW}${PRESET_IRAN_MSS}${NC}"
            echo -e "  ${BULLET} so_rcvbuf         = ${LYELLOW}${PRESET_IRAN_SO_RCVBUF}${NC} (4MB)"
            echo -e "  ${BULLET} so_sndbuf         = ${LYELLOW}${PRESET_IRAN_SO_SNDBUF}${NC} (4MB)"
        fi
        echo -e "  ${BULLET} sniffer           = ${LYELLOW}${PRESET_IRAN_SNIFFER}${NC}"
        echo -e "  ${BULLET} web_port          = ${LYELLOW}${PRESET_IRAN_WEB_PORT}${NC} (disabled)"
    else
        local _ll_kharej
        if [[ "$transport" == "tcp" ]]; then
            _ll_kharej="$PRESET_KHAREJ_LOG_LEVEL_TCP"
        else
            _ll_kharej="$PRESET_KHAREJ_LOG_LEVEL_MUX"
        fi
        echo -e "  ${BULLET} connection_pool   = ${LYELLOW}${PRESET_KHAREJ_CONN_POOL}${NC}"
        echo -e "  ${BULLET} aggressive_pool   = ${LYELLOW}${PRESET_KHAREJ_AGGRESSIVE_POOL}${NC}"
        echo -e "  ${BULLET} keepalive_period  = ${LYELLOW}${PRESET_KHAREJ_KEEPALIVE}${NC}s"
        echo -e "  ${BULLET} dial_timeout      = ${LYELLOW}${PRESET_KHAREJ_DIAL_TIMEOUT}${NC}s"
        echo -e "  ${BULLET} retry_interval    = ${LYELLOW}${PRESET_KHAREJ_RETRY_INTERVAL}${NC}s"
        echo -e "  ${BULLET} nodelay           = ${LYELLOW}${PRESET_KHAREJ_NODELAY}${NC}"
        if [[ "$transport" != "tcp" ]]; then
            echo -e "  ${BULLET} mux_version       = ${LYELLOW}${PRESET_KHAREJ_MUX_VERSION}${NC}"
            echo -e "  ${BULLET} mux_framesize     = ${LYELLOW}${PRESET_KHAREJ_MUX_FRAMESIZE}${NC} (32KB)"
            echo -e "  ${BULLET} mux_recievebuffer = ${LYELLOW}${PRESET_KHAREJ_MUX_RECVBUF}${NC} (4MB)"
            echo -e "  ${BULLET} mux_streambuffer  = ${LYELLOW}${PRESET_KHAREJ_MUX_STREAMBUF}${NC} (64KB)"
        fi
        echo -e "  ${BULLET} log_level         = ${LYELLOW}${_ll_kharej}${NC}"
        if [[ "$transport" == "tcp" ]] || [[ "$transport" == "tcpmux" ]]; then
            echo -e "  ${BULLET} mss               = ${LYELLOW}${PRESET_KHAREJ_MSS}${NC}"
            echo -e "  ${BULLET} so_rcvbuf         = ${LYELLOW}${PRESET_KHAREJ_SO_RCVBUF}${NC} (4MB)"
            echo -e "  ${BULLET} so_sndbuf         = ${LYELLOW}${PRESET_KHAREJ_SO_SNDBUF}${NC} (4MB)"
        fi
        echo -e "  ${BULLET} sniffer           = ${LYELLOW}${PRESET_KHAREJ_SNIFFER}${NC}"
        echo -e "  ${BULLET} web_port          = ${LYELLOW}${PRESET_KHAREJ_WEB_PORT}${NC} (disabled)"
    fi
    separator
}

_validate_uint() {
    [[ "$1" =~ ^[0-9]+$ ]]
}

_validate_int() {
    [[ "$1" =~ ^-?[0-9]+$ ]]
}

_ask_value() {
    local var_name="$1" prompt_text="$2" default_val="$3" val_type="$4"
    shift 4
    local valid_options=("$@")
    local input
    while true; do
        prompt "${prompt_text} [${default_val}]:"; read -r input
        input="${input:-$default_val}"
        case "$val_type" in
            uint)
                if _validate_uint "$input"; then
                    printf -v "$var_name" '%s' "$input"
                    return
                fi
                ;;
            int)
                if _validate_int "$input"; then
                    printf -v "$var_name" '%s' "$input"
                    return
                fi
                ;;
            bool)
                if is_valid_bool "$input"; then
                    printf -v "$var_name" '%s' "$input"
                    return
                fi
                ;;
            loglevel)
                local opt
                for opt in "${valid_options[@]}"; do
                    [[ "$input" == "$opt" ]] && { printf -v "$var_name" '%s' "$input"; return; }
                done
                echo -e "  ${WARN} Must be one of: ${valid_options[*]}${NC}"
                continue
                ;;
            *)
                printf -v "$var_name" '%s' "$input"
                return
                ;;
        esac
        echo -e "  ${WARN} Invalid input for type '${val_type}'${NC}"
    done
}

_ask_advanced_iran() {
    local transport="$1"
    _ask_value ADV_KEEPALIVE "keepalive_period" "$PRESET_IRAN_KEEPALIVE" uint
    _ask_value ADV_NODELAY "nodelay" "$PRESET_IRAN_NODELAY" bool
    _ask_value ADV_HEARTBEAT "heartbeat" "$PRESET_IRAN_HEARTBEAT" uint
    _ask_value ADV_CHANNEL_SIZE "channel_size" "$PRESET_IRAN_CHANNEL_SIZE" uint

    if [[ "$transport" != "tcp" ]]; then
        _ask_value ADV_MUX_CON "mux_con" "$PRESET_IRAN_MUX_CON" uint
        _ask_value ADV_MUX_VERSION "mux_version" "$PRESET_IRAN_MUX_VERSION" uint
        _ask_value ADV_MUX_FRAMESIZE "mux_framesize" "$PRESET_IRAN_MUX_FRAMESIZE" uint
        _ask_value ADV_MUX_RECVBUF "mux_recievebuffer" "$PRESET_IRAN_MUX_RECVBUF" uint
        _ask_value ADV_MUX_STREAMBUF "mux_streambuffer" "$PRESET_IRAN_MUX_STREAMBUF" uint
    else
        ADV_MUX_CON="$PRESET_IRAN_MUX_CON"; ADV_MUX_VERSION="$PRESET_IRAN_MUX_VERSION"
        ADV_MUX_FRAMESIZE="$PRESET_IRAN_MUX_FRAMESIZE"; ADV_MUX_RECVBUF="$PRESET_IRAN_MUX_RECVBUF"
        ADV_MUX_STREAMBUF="$PRESET_IRAN_MUX_STREAMBUF"
    fi

    local _def_ll
    if [[ "$transport" == "tcp" ]]; then
        _def_ll="$PRESET_IRAN_LOG_LEVEL_TCP"
    else
        _def_ll="$PRESET_IRAN_LOG_LEVEL_MUX"
    fi
    echo -e "  ${DIM}log_level options: panic | fatal | error | warn | info | debug | trace${NC}"
    _ask_value ADV_LOG_LEVEL "log_level" "$_def_ll" loglevel panic fatal error warn info debug trace
    _ask_value ADV_MSS "mss" "$PRESET_IRAN_MSS" uint
    _ask_value ADV_SO_RCVBUF "so_rcvbuf" "$PRESET_IRAN_SO_RCVBUF" uint
    _ask_value ADV_SO_SNDBUF "so_sndbuf" "$PRESET_IRAN_SO_SNDBUF" uint
    _ask_value ADV_SNIFFER "sniffer (true/false)" "$PRESET_IRAN_SNIFFER" bool
    _ask_value ADV_WEB_PORT "web_port (0=disable)" "$PRESET_IRAN_WEB_PORT" uint
}

_ask_advanced_kharej() {
    local transport="$1"
    _ask_value ADV_CONN_POOL "connection_pool" "$PRESET_KHAREJ_CONN_POOL" uint
    _ask_value ADV_AGGRESSIVE_POOL "aggressive_pool (true/false)" "$PRESET_KHAREJ_AGGRESSIVE_POOL" bool
    _ask_value ADV_KEEPALIVE "keepalive_period" "$PRESET_KHAREJ_KEEPALIVE" uint
    _ask_value ADV_DIAL_TIMEOUT "dial_timeout" "$PRESET_KHAREJ_DIAL_TIMEOUT" uint
    _ask_value ADV_RETRY_INTERVAL "retry_interval" "$PRESET_KHAREJ_RETRY_INTERVAL" uint
    _ask_value ADV_NODELAY "nodelay (true/false)" "$PRESET_KHAREJ_NODELAY" bool

    if [[ "$transport" != "tcp" ]]; then
        _ask_value ADV_MUX_VERSION "mux_version" "$PRESET_KHAREJ_MUX_VERSION" uint
        _ask_value ADV_MUX_FRAMESIZE "mux_framesize" "$PRESET_KHAREJ_MUX_FRAMESIZE" uint
        _ask_value ADV_MUX_RECVBUF "mux_recievebuffer" "$PRESET_KHAREJ_MUX_RECVBUF" uint
        _ask_value ADV_MUX_STREAMBUF "mux_streambuffer" "$PRESET_KHAREJ_MUX_STREAMBUF" uint
    else
        ADV_MUX_VERSION="$PRESET_KHAREJ_MUX_VERSION"; ADV_MUX_FRAMESIZE="$PRESET_KHAREJ_MUX_FRAMESIZE"
        ADV_MUX_RECVBUF="$PRESET_KHAREJ_MUX_RECVBUF"; ADV_MUX_STREAMBUF="$PRESET_KHAREJ_MUX_STREAMBUF"
    fi

    local _def_ll
    if [[ "$transport" == "tcp" ]]; then
        _def_ll="$PRESET_KHAREJ_LOG_LEVEL_TCP"
    else
        _def_ll="$PRESET_KHAREJ_LOG_LEVEL_MUX"
    fi
    echo -e "  ${DIM}log_level options: panic | fatal | error | warn | info | debug | trace${NC}"
    _ask_value ADV_LOG_LEVEL "log_level" "$_def_ll" loglevel panic fatal error warn info debug trace
    _ask_value ADV_MSS "mss" "$PRESET_KHAREJ_MSS" uint
    _ask_value ADV_SO_RCVBUF "so_rcvbuf" "$PRESET_KHAREJ_SO_RCVBUF" uint
    _ask_value ADV_SO_SNDBUF "so_sndbuf" "$PRESET_KHAREJ_SO_SNDBUF" uint
    _ask_value ADV_SNIFFER "sniffer (true/false)" "$PRESET_KHAREJ_SNIFFER" bool
    _ask_value ADV_WEB_PORT "web_port (0=disable)" "$PRESET_KHAREJ_WEB_PORT" uint
}

_write_iran_config() {
    local config_file="$1" transport="$2" tunnel_port="$3" token="$4"
    shift 4
    local ports=("$@")
    local token_e
    token_e=$(toml_escape "$token")

    {
        echo "[server]"
        echo "bind_addr = \"0.0.0.0:${tunnel_port}\""
        echo "transport = \"${transport}\""
        [[ "$transport" == "tcp" ]] && echo "accept_udp = false"
        echo "token = \"${token_e}\""
        echo "keepalive_period = ${ADV_KEEPALIVE}"
        echo "nodelay = ${ADV_NODELAY}"
        echo "heartbeat = ${ADV_HEARTBEAT}"
        echo "channel_size = ${ADV_CHANNEL_SIZE}"

        if [[ "$transport" != "tcp" ]]; then
            echo "mux_con = ${ADV_MUX_CON}"
            echo "mux_version = ${ADV_MUX_VERSION}"
            echo "mux_framesize = ${ADV_MUX_FRAMESIZE}"
            echo "mux_recievebuffer = ${ADV_MUX_RECVBUF}"
            echo "mux_streambuffer = ${ADV_MUX_STREAMBUF}"
        fi

        if [[ "$transport" == "wssmux" ]]; then
            echo "tls_cert = \"${CERT_DIR}/wssmux.crt\""
            echo "tls_key = \"${CERT_DIR}/wssmux.key\""
        fi

        echo "sniffer = ${ADV_SNIFFER}"
        echo "web_port = ${ADV_WEB_PORT}"
        echo "log_level = \"${ADV_LOG_LEVEL}\""

        if [[ "$transport" == "tcp" ]] || [[ "$transport" == "tcpmux" ]]; then
            echo "mss = ${ADV_MSS}"
            echo "so_rcvbuf = ${ADV_SO_RCVBUF}"
            echo "so_sndbuf = ${ADV_SO_SNDBUF}"
        fi

        echo "ports = ["
        local last_idx=$(( ${#ports[@]} - 1 ))
        local idx=0 p p_e
        for p in "${ports[@]}"; do
            p_e=$(toml_escape "$p")
            if [[ $idx -lt $last_idx ]]; then
                echo "  \"$p_e\","
            else
                echo "  \"$p_e\""
            fi
            idx=$(( idx + 1 ))
        done
        echo "]"
    } > "$config_file"
}

_write_kharej_config() {
    local config_file="$1" transport="$2" tunnel_port="$3" iran_ip="$4" token="$5"
    local iran_ip_e token_e
    iran_ip_e=$(toml_escape "$iran_ip")
    token_e=$(toml_escape "$token")

    {
        echo "[client]"
        echo "remote_addr = \"${iran_ip_e}:${tunnel_port}\""
        if [[ "$transport" == "wsmux" ]] || [[ "$transport" == "wssmux" ]]; then
            echo "edge_ip = \"\""
        fi
        echo "transport = \"${transport}\""
        echo "token = \"${token_e}\""
        echo "connection_pool = ${ADV_CONN_POOL}"
        echo "aggressive_pool = ${ADV_AGGRESSIVE_POOL}"
        echo "keepalive_period = ${ADV_KEEPALIVE}"
        echo "nodelay = ${ADV_NODELAY}"
        echo "retry_interval = ${ADV_RETRY_INTERVAL}"
        echo "dial_timeout = ${ADV_DIAL_TIMEOUT}"

        if [[ "$transport" != "tcp" ]]; then
            echo "mux_version = ${ADV_MUX_VERSION}"
            echo "mux_framesize = ${ADV_MUX_FRAMESIZE}"
            echo "mux_recievebuffer = ${ADV_MUX_RECVBUF}"
            echo "mux_streambuffer = ${ADV_MUX_STREAMBUF}"
        fi

        echo "sniffer = ${ADV_SNIFFER}"
        echo "web_port = ${ADV_WEB_PORT}"
        echo "log_level = \"${ADV_LOG_LEVEL}\""

        if [[ "$transport" == "tcp" ]] || [[ "$transport" == "tcpmux" ]]; then
            echo "mss = ${ADV_MSS}"
            echo "so_rcvbuf = ${ADV_SO_RCVBUF}"
            echo "so_sndbuf = ${ADV_SO_SNDBUF}"
        fi
    } > "$config_file"
}

_wait_for_service() {
    local svc="$1"
    local max_attempts="$2"
    local attempt=0
    while (( attempt < max_attempts )); do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            return 0
        fi
        sleep 1
        attempt=$(( attempt + 1 ))
    done
    return 1
}

menu_create_tunnel() {
    section "Create New Tunnel"
    check_binary || return

    local ROLE="$SERVER_ROLE"
    local role_label role_color
    case "$ROLE" in
        iran)   role_label="IRAN (Server)";   role_color="$LGREEN" ;;
        kharej) role_label="KHAREJ (Client)"; role_color="$LBLUE" ;;
        *)      warn "Invalid server role. Please restart the script and select Iran or Kharej."; return ;;
    esac

    echo -e "  ${DIM}Server role: ${role_color}${BOLD}${role_label}${NC}"
    separator

    echo -e "\n${BOLD}${WHITE}Step 1 of 3 — Transport Protocol${NC}"
    echo -e "  ${WHITE}[1]${NC} ${LYELLOW}TCP${NC}    — Simple & lightweight, no multiplexing"
    echo -e "  ${WHITE}[2]${NC} ${LYELLOW}TCPMUX${NC} — TCP + SMUX multiplexing"
    echo -e "  ${WHITE}[3]${NC} ${LYELLOW}WSMUX${NC}  — WebSocket + mux, works through CDN/proxies"
    echo -e "  ${WHITE}[4]${NC} ${LYELLOW}WSSMUX${NC} — WebSocket Secure (TLS) + mux, encrypted ${LGREEN}(recommended)${NC}"
    separator
    prompt "Choice [1-4]:"; read -r proto_choice

    local TRANSPORT
    case "$proto_choice" in
        1) TRANSPORT="tcp" ;;
        2) TRANSPORT="tcpmux" ;;
        3) TRANSPORT="wsmux" ;;
        4) TRANSPORT="wssmux" ;;
        *) warn "Invalid choice"; return ;;
    esac

    echo -e "\n${BOLD}${WHITE}Step 2 of 3 — Essential Settings${NC}"
    separator
    local default_tunnel_port
    case "$TRANSPORT" in
        tcp)    default_tunnel_port=8443 ;;
        tcpmux) default_tunnel_port=9443 ;;
        wsmux)  default_tunnel_port=9643 ;;
        wssmux) default_tunnel_port=9743 ;;
    esac

    prompt "Tunnel listen/connect port [${default_tunnel_port}]:"; read -r TUNNEL_PORT
    TUNNEL_PORT="${TUNNEL_PORT:-$default_tunnel_port}"
    if ! is_valid_port "$TUNNEL_PORT"; then
        warn "Invalid tunnel port: $TUNNEL_PORT"
        return
    fi

    local IRAN_IP=""
    if [[ "$ROLE" == "iran" ]]; then
        echo -e "  ${DIM}(Iran server listens — no peer IP needed on server side)${NC}"
    else
        prompt "Iran server IP address:"; read -r IRAN_IP
        [[ -z "$IRAN_IP" ]] && { warn "Iran server IP is required."; return; }
        if ! is_valid_ip "$IRAN_IP"; then
            if ! [[ "$IRAN_IP" =~ ^[A-Za-z0-9._:-]+$ ]]; then
                warn "Invalid Iran server address. Use an IP address or domain name."
                return
            fi
        fi
    fi

    local generated_token
    generated_token=$(cat /proc/sys/kernel/random/uuid 2>/dev/null \
        || tr -dc 'a-zA-Z0-9' < /dev/urandom | head -c 32)
    echo -e "  ${DIM}Generated token: ${LYELLOW}${generated_token}${NC}"
    echo -e "  ${DIM}Press Enter to use it, or type your own token.${NC}"
    prompt "Authentication token:"; read -r TOKEN
    TOKEN="${TOKEN:-$generated_token}"
    if [[ "$TOKEN" == *$'\n'* ]] || [[ "$TOKEN" == *$'\r'* ]]; then
        warn "Token must be a single line."
        return
    fi

    local PORTS=()
    if [[ "$ROLE" == "iran" ]]; then
        echo -e "\n${BOLD}${WHITE}Port Forwarding Rules${NC}"
        echo -e "  ${DIM}Format : ${WHITE}listen_port=target_ip:target_port${NC}"
        echo -e "  ${DIM}Example: ${WHITE}443=127.0.0.1:443${NC}   ${DIM}or${NC}   ${WHITE}9191=127.0.0.1:9191${NC}"
        echo -e "  ${DIM}Shortcut: just a port number like ${WHITE}443${NC}${DIM} → auto-expands to ${WHITE}443=127.0.0.1:443${NC}"
        echo -e "  ${DIM}Empty line to finish.${NC}"
        separator

        local pm_idx=1 pm listen_port target target_host target_port
        while true; do
            prompt "  Mapping #${pm_idx} (Enter to finish):"; read -r pm
            [[ -z "$pm" ]] && break

            if [[ "$pm" =~ ^[0-9]+$ ]]; then
                pm="${pm}=127.0.0.1:${pm}"
                echo -e "  ${DIM}  → expanded to: ${WHITE}${pm}${NC}"
            fi

            if [[ ! "$pm" =~ ^[0-9]+=.+:[0-9]+$ ]]; then
                warn "Invalid format: '${pm}' — use port=ip:port (e.g. 443=127.0.0.1:443)"
                continue
            fi

            listen_port="${pm%%=*}"
            target="${pm#*=}"
            target_host="${target%:*}"
            target_port="${target##*:}"

            if ! is_valid_port "$listen_port" || ! is_valid_port "$target_port" || [[ -z "$target_host" ]]; then
                warn "Invalid port mapping: '${pm}'"
                continue
            fi

            if ! [[ "$target_host" =~ ^[A-Za-z0-9._:-]+$ ]]; then
                warn "Invalid target host in mapping: '${target_host}'"
                continue
            fi

            if port_in_use "$listen_port"; then
                warn "Listen port $listen_port is already in use!"
                prompt "  Continue with this mapping anyway? [y/N]:"; read -r cont
                [[ "${cont,,}" != "y" ]] && continue
            fi

            PORTS+=("$pm")
            pm_idx=$(( pm_idx + 1 ))
        done
        [[ ${#PORTS[@]} -eq 0 ]] && { warn "At least one port mapping is required on Iran side."; return; }
    fi

    echo -e "\n${BOLD}${WHITE}Step 3 of 3 — Tuning Parameters${NC}"
    separator
    echo -e "  ${WHITE}[1]${NC} ${LGREEN}Preset${NC}   — Apply recommended default values automatically"
    echo -e "  ${WHITE}[2]${NC} ${LYELLOW}Advanced${NC} — Configure every parameter manually ${DIM}(defaults shown in brackets)${NC}"
    separator
    prompt "Choice [1/2]:"; read -r mode_choice

    local ADV_KEEPALIVE ADV_NODELAY ADV_HEARTBEAT ADV_CHANNEL_SIZE
    local ADV_MUX_CON ADV_MUX_VERSION ADV_MUX_FRAMESIZE ADV_MUX_RECVBUF ADV_MUX_STREAMBUF
    local ADV_LOG_LEVEL ADV_MSS ADV_SO_RCVBUF ADV_SO_SNDBUF ADV_SNIFFER ADV_WEB_PORT
    local ADV_CONN_POOL ADV_AGGRESSIVE_POOL ADV_DIAL_TIMEOUT ADV_RETRY_INTERVAL

    local _log_level_default
    if [[ "$ROLE" == "iran" ]]; then
        if [[ "$TRANSPORT" == "tcp" ]]; then
            _log_level_default="$PRESET_IRAN_LOG_LEVEL_TCP"
        else
            _log_level_default="$PRESET_IRAN_LOG_LEVEL_MUX"
        fi
        ADV_KEEPALIVE="$PRESET_IRAN_KEEPALIVE"; ADV_NODELAY="$PRESET_IRAN_NODELAY"
        ADV_HEARTBEAT="$PRESET_IRAN_HEARTBEAT"; ADV_CHANNEL_SIZE="$PRESET_IRAN_CHANNEL_SIZE"
        ADV_MUX_CON="$PRESET_IRAN_MUX_CON"; ADV_MUX_VERSION="$PRESET_IRAN_MUX_VERSION"
        ADV_MUX_FRAMESIZE="$PRESET_IRAN_MUX_FRAMESIZE"; ADV_MUX_RECVBUF="$PRESET_IRAN_MUX_RECVBUF"
        ADV_MUX_STREAMBUF="$PRESET_IRAN_MUX_STREAMBUF"; ADV_LOG_LEVEL="$_log_level_default"
        ADV_MSS="$PRESET_IRAN_MSS"; ADV_SO_RCVBUF="$PRESET_IRAN_SO_RCVBUF"
        ADV_SO_SNDBUF="$PRESET_IRAN_SO_SNDBUF"; ADV_SNIFFER="$PRESET_IRAN_SNIFFER"
        ADV_WEB_PORT="$PRESET_IRAN_WEB_PORT"
        ADV_CONN_POOL="$PRESET_KHAREJ_CONN_POOL"; ADV_AGGRESSIVE_POOL="$PRESET_KHAREJ_AGGRESSIVE_POOL"
        ADV_DIAL_TIMEOUT="$PRESET_KHAREJ_DIAL_TIMEOUT"; ADV_RETRY_INTERVAL="$PRESET_KHAREJ_RETRY_INTERVAL"
    else
        if [[ "$TRANSPORT" == "tcp" ]]; then
            _log_level_default="$PRESET_KHAREJ_LOG_LEVEL_TCP"
        else
            _log_level_default="$PRESET_KHAREJ_LOG_LEVEL_MUX"
        fi
        ADV_CONN_POOL="$PRESET_KHAREJ_CONN_POOL"; ADV_AGGRESSIVE_POOL="$PRESET_KHAREJ_AGGRESSIVE_POOL"
        ADV_KEEPALIVE="$PRESET_KHAREJ_KEEPALIVE"; ADV_DIAL_TIMEOUT="$PRESET_KHAREJ_DIAL_TIMEOUT"
        ADV_RETRY_INTERVAL="$PRESET_KHAREJ_RETRY_INTERVAL"; ADV_NODELAY="$PRESET_KHAREJ_NODELAY"
        ADV_MUX_VERSION="$PRESET_KHAREJ_MUX_VERSION"; ADV_MUX_FRAMESIZE="$PRESET_KHAREJ_MUX_FRAMESIZE"
        ADV_MUX_RECVBUF="$PRESET_KHAREJ_MUX_RECVBUF"; ADV_MUX_STREAMBUF="$PRESET_KHAREJ_MUX_STREAMBUF"
        ADV_LOG_LEVEL="$_log_level_default"; ADV_MSS="$PRESET_KHAREJ_MSS"
        ADV_SO_RCVBUF="$PRESET_KHAREJ_SO_RCVBUF"; ADV_SO_SNDBUF="$PRESET_KHAREJ_SO_SNDBUF"
        ADV_SNIFFER="$PRESET_KHAREJ_SNIFFER"; ADV_WEB_PORT="$PRESET_KHAREJ_WEB_PORT"
        ADV_HEARTBEAT="$PRESET_IRAN_HEARTBEAT"; ADV_CHANNEL_SIZE="$PRESET_IRAN_CHANNEL_SIZE"
        ADV_MUX_CON="$PRESET_IRAN_MUX_CON"
    fi

    case "$mode_choice" in
        1)
            _show_preset_summary "$ROLE" "$TRANSPORT"
            echo -e "\n${OK} Preset values will be applied."
            ;;
        2)
            echo -e "\n${BOLD}${WHITE}Advanced Configuration${NC}"
            echo -e "  ${DIM}Press Enter on any field to keep the default value shown in [brackets].${NC}"
            separator
            if [[ "$ROLE" == "iran" ]]; then
                _ask_advanced_iran "$TRANSPORT"
            else
                _ask_advanced_kharej "$TRANSPORT"
            fi
            ;;
        *)
            warn "Invalid choice — preset values will be used."
            _show_preset_summary "$ROLE" "$TRANSPORT"
            ;;
    esac

    local SVC_NAME="backhaul-${ROLE}-${TRANSPORT}-${TUNNEL_PORT}"
    local CONFIG_FILE="$INSTALL_DIR/${ROLE}-${TRANSPORT}-${TUNNEL_PORT}.toml"
    local SERVICE_FILE="$SERVICE_DIR/${SVC_NAME}.service"

    if [[ -f "$CONFIG_FILE" ]] || [[ -f "$SERVICE_FILE" ]]; then
        echo ""
        warn "A tunnel with this name already exists: ${CYAN}$SVC_NAME${NC}"
        prompt "Overwrite? [y/N]:"; read -r ow
        [[ "${ow,,}" == "y" ]] || return
        backup_config "$CONFIG_FILE"
    fi

    if [[ "$ROLE" == "iran" ]] && port_in_use "$TUNNEL_PORT"; then
        warn "Port $TUNNEL_PORT appears to be in use already!"
        prompt "Continue anyway? [y/N]:"; read -r cont
        [[ "${cont,,}" == "y" ]] || return
    fi

    [[ "$TRANSPORT" == "wssmux" ]] && generate_ssl_cert

    if [[ "$ROLE" == "iran" ]]; then
        _write_iran_config "$CONFIG_FILE" "$TRANSPORT" "$TUNNEL_PORT" "$TOKEN" "${PORTS[@]}"
    else
        _write_kharej_config "$CONFIG_FILE" "$TRANSPORT" "$TUNNEL_PORT" "$IRAN_IP" "$TOKEN"
    fi

    local DESCRIPTION
    case "$TRANSPORT" in
        tcp)    DESCRIPTION="Backhaul TCP Tunnel" ;;
        tcpmux) DESCRIPTION="Backhaul TCPMUX Tunnel" ;;
        wsmux)  DESCRIPTION="Backhaul WSMUX Tunnel" ;;
        wssmux) DESCRIPTION="Backhaul WSSMUX Tunnel (TLS)" ;;
    esac

    cat > "$SERVICE_FILE" << SERVICE
[Unit]
Description=${DESCRIPTION} - ${ROLE^} port ${TUNNEL_PORT}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${INSTALL_DIR}
ExecStart=${BINARY} -c ${CONFIG_FILE}
Restart=always
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
SERVICE

    systemctl daemon-reload
    systemctl enable "$SVC_NAME" 2>/dev/null \
        || warn "Failed to enable $SVC_NAME (may already be enabled)"

    local start_ok=0
    if systemctl restart "$SVC_NAME" 2>/dev/null || systemctl start "$SVC_NAME" 2>/dev/null; then
        if _wait_for_service "$SVC_NAME" 10; then
            start_ok=1
        else
            warn "Service was created but is not active after 10s."
            echo -e "  ${DIM}Last service logs:${NC}"
            journalctl -u "$SVC_NAME" -n 30 --no-pager 2>/dev/null || true
        fi
    else
        warn "Service was created but systemctl could not start it."
        echo -e "  ${DIM}Last service logs:${NC}"
        journalctl -u "$SVC_NAME" -n 30 --no-pager 2>/dev/null || true
    fi

    if [[ "$start_ok" -ne 1 ]]; then
        press_enter
        return
    fi

    local local_ip
    local_ip=$(get_local_ip)
    local svc_status
    svc_status=$(service_status_color "$SVC_NAME")

    echo ""
    echo -e "${BOLD}${LGREEN}  ╔══════════════════════════════════════════════════════╗${NC}"
    echo -e "${BOLD}${LGREEN}  ║            Tunnel Created Successfully!              ║${NC}"
    echo -e "${BOLD}${LGREEN}  ╚══════════════════════════════════════════════════════╝${NC}"
    echo ""

    if [[ "$ROLE" == "iran" ]]; then
        echo -e "  ${BOLD}${LGREEN}[ THIS SERVER — IRAN (Listener) ]${NC}"
    else
        echo -e "  ${BOLD}${LBLUE}[ THIS SERVER — KHAREJ (Connector) ]${NC}"
    fi

    echo -e "  ${BULLET} IP          : ${WHITE}${local_ip}${NC}"
    echo -e "  ${BULLET} Service     : ${CYAN}${SVC_NAME}${NC}"
    echo -e "  ${BULLET} Status      : ${svc_status}"
    echo -e "  ${BULLET} Config file : ${DIM}${CONFIG_FILE}${NC}"
    echo -e "  ${BULLET} Transport   : ${LYELLOW}${TRANSPORT^^}${NC}  |  Port: ${WHITE}${TUNNEL_PORT}${NC}"
    echo -e "  ${BULLET} Token       : ${WHITE}${TOKEN}${NC}"

    if [[ "$ROLE" == "iran" ]]; then
        echo -e "  ${BULLET} Forwarding  :"
        for p in "${PORTS[@]}"; do
            echo -e "               ${DIM}${p}${NC}"
        done
    fi

    [[ "$TRANSPORT" == "wssmux" ]] && \
        echo -e "  ${BULLET} TLS cert    : ${DIM}${CERT_DIR}/wssmux.crt${NC}"

    separator
    echo ""

    if [[ "$ROLE" == "iran" ]]; then
        echo -e "  ${BOLD}${LBLUE}[ OTHER SERVER — KHAREJ (run this script there) ]${NC}"
        echo -e "  ${BULLET} Role        : ${LBLUE}KHAREJ${NC}"
        echo -e "  ${BULLET} Transport   : ${LYELLOW}${TRANSPORT^^}${NC}"
        echo -e "  ${BULLET} Iran IP     : ${WHITE}${local_ip}${NC}  port ${WHITE}${TUNNEL_PORT}${NC}"
        echo -e "  ${BULLET} Token       : ${WHITE}${TOKEN}${NC}"
        echo ""
        echo -e "  ${DIM}On the Kharej server, run this script → Create Tunnel${NC}"
        echo -e "  ${DIM}→ Role: KHAREJ | Transport: ${TRANSPORT^^} | Iran IP: ${local_ip}:${TUNNEL_PORT} | Token: ${TOKEN}${NC}"
    else
        echo -e "  ${BOLD}${LGREEN}[ OTHER SERVER — IRAN (run this script there) ]${NC}"
        echo -e "  ${BULLET} Role        : ${LGREEN}IRAN${NC}"
        echo -e "  ${BULLET} Transport   : ${LYELLOW}${TRANSPORT^^}${NC}"
        echo -e "  ${BULLET} Listen port : ${WHITE}${TUNNEL_PORT}${NC}"
        echo -e "  ${BULLET} Token       : ${WHITE}${TOKEN}${NC}"
        echo ""
        echo -e "  ${DIM}On the Iran server, run this script → Create Tunnel${NC}"
        echo -e "  ${DIM}→ Role: IRAN | Transport: ${TRANSPORT^^} | Port: ${TUNNEL_PORT} | Token: ${TOKEN}${NC}"
    fi

    separator
    echo ""
    press_enter
}

list_tunnels() {
    local -n _result=$1
    _result=()
    while IFS= read -r svc; do
        _result+=("$svc")
    done < <(systemctl list-unit-files --type=service 2>/dev/null \
        | grep -o 'backhaul[^ ]*\.service' | sort -u)
}

pick_tunnel() {
    local -n _picked=$1
    local prompt_msg="${2:-Select a tunnel}"
    local svcs=()
    list_tunnels svcs

    if [[ ${#svcs[@]} -eq 0 ]]; then
        warn "No Backhaul tunnels found."
        _picked=""
        return
    fi

    echo -e "\n${BOLD}${WHITE}Available Tunnels:${NC}"
    local i=1 svc stat
    for svc in "${svcs[@]}"; do
        stat=$(service_status_color "$svc")
        echo -e "  ${WHITE}[$i]${NC} ${CYAN}$svc${NC}  $stat"
        i=$(( i + 1 ))
    done
    echo -e "  ${WHITE}[0]${NC} Cancel"
    separator
    prompt "$prompt_msg [0-$((i-1))]:"; read -r sel

    [[ "$sel" == "0" ]] && { _picked=""; return; }

    if [[ "$sel" =~ ^[0-9]+$ ]] && [[ "$sel" -ge 1 ]] && [[ "$sel" -lt "$i" ]]; then
        _picked="${svcs[$((sel-1))]}"
    else
        warn "Invalid selection"
        _picked=""
    fi
}

_tunnel_conn_status() {
    local svc="$1"
    local since_ts
    since_ts=$(systemctl show -p ActiveEnterTimestamp --value "$svc" 2>/dev/null)
    local last_logs

    if [[ -n "$since_ts" ]] && [[ "$since_ts" != "n/a" ]]; then
        last_logs=$(journalctl -u "$svc" --no-pager -o cat --since "$since_ts" 2>/dev/null | tail -80)
    else
        last_logs=$(journalctl -u "$svc" --no-pager -o cat -n 80 2>/dev/null)
    fi

    if ! systemctl is-active --quiet "$svc" 2>/dev/null; then
        echo -e "${GRAY}— STOPPED${NC}"
        return
    fi

    local last_state
    last_state=$(echo "$last_logs" | grep -i \
        'control channel.*established\|listener started\|attempting to establish\|restarting client\|failed to.*connect\|fatal\|no route to host\|connection refused' \
        | tail -1)

    case "${last_state,,}" in
        *"control channel successfully established"*|*"control channel established successfully"*)
            local rtt
            rtt=$(echo "$last_logs" | grep -i 'round trip\|RTT' | tail -1 | grep -oE '[0-9]+ ms' || true)
            [[ -n "$rtt" ]] && echo -e "${LGREEN}✔ CONNECTED${NC} ${DIM}RTT: ${rtt}${NC}" \
                || echo -e "${LGREEN}✔ CONNECTED${NC}"
            ;;
        *"listener started"*)
            echo -e "${LGREEN}✔ CONNECTED${NC} ${DIM}(listener active)${NC}"
            ;;
        *"attempting to establish"*|*"restarting client"*)
            echo -e "${YELLOW}◎ CONNECTING${NC} ${DIM}(establishing...)${NC}"
            ;;
        *"failed to"*|*"fatal"*|*"no route"*|*"connection refused"*)
            echo -e "${LRED}✘ DISCONNECTED${NC}"
            ;;
        *)
            if echo "$last_logs" | grep -qi 'server started successfully\|waiting for.*control channel'; then
                echo -e "${YELLOW}◎ LISTENING${NC} ${DIM}(waiting for client)${NC}"
            else
                echo -e "${YELLOW}◎ STARTING${NC}"
            fi
            ;;
    esac
}

menu_tunnel_manage() {
    local svc="$1"
    local cfg=""
    cfg=$(get_service_config_path "$svc" || true)

    while true; do
        print_header
        local svc_status
        svc_status=$(service_status_color "$svc")
        local conn_status
        conn_status=$(_tunnel_conn_status "$svc")
        local pid
        pid=$(systemctl show -p MainPID --value "$svc" 2>/dev/null || echo "0")
        local cpu="—" mem="—" uptime_str="—"

        if [[ "$pid" != "0" ]] && [[ -n "$pid" ]] && [[ -d "/proc/$pid" ]]; then
            cpu=$(ps -p "$pid" -o %cpu= 2>/dev/null | tr -d ' ' || echo "—")
            mem=$(ps -p "$pid" -o rss= 2>/dev/null | awk '{printf "%.1fM", $1/1024}' || echo "—")
            uptime_str=$(ps -p "$pid" -o etime= 2>/dev/null | tr -d ' ' || echo "—")
        fi

        echo -e "  ${BOLD}${WHITE}Tunnel: ${CYAN}${svc}${NC}"
        echo -e "  ${DIM}Config : ${cfg:-not found}${NC}"
        separator
        echo -e "  Service : ${svc_status}   CPU: ${LYELLOW}${cpu}%${NC}   Mem: ${LYELLOW}${mem}${NC}   Uptime: ${DIM}${uptime_str}${NC}"
        echo -e "  Tunnel  : ${conn_status}"
        separator
        echo ""
        echo -e "  ${LGREEN}[1]${NC}  Start"
        echo -e "  ${YELLOW}[2]${NC}  Stop"
        echo -e "  ${LCYAN}[3]${NC}  Restart"
        echo -e "  ${LBLUE}[4]${NC}  View Logs  ${DIM}(live)${NC}"
        echo -e "  ${MAGENTA}[5]${NC}  Edit Config"
        echo -e "  ${RED}[6]${NC}  Delete Tunnel"
        echo -e "  ${GRAY}[0]${NC}  Back"
        separator
        prompt "Choice:"; read -r sub_choice

        case "$sub_choice" in
            1)
                if systemctl start "$svc" 2>/dev/null; then
                    success "Started: $svc"
                else
                    warn "Failed to start $svc"
                fi
                sleep 1
                ;;
            2)
                if systemctl stop "$svc" 2>/dev/null; then
                    success "Stopped: $svc"
                else
                    warn "Failed to stop $svc"
                fi
                sleep 1
                ;;
            3)
                if systemctl restart "$svc" 2>/dev/null; then
                    success "Restarted: $svc"
                else
                    warn "Failed to restart $svc"
                fi
                sleep 1
                ;;
            4)
                clear
                echo -e "${BOLD}${WHITE}  Live Logs — ${CYAN}${svc}${NC}"
                separator
                echo -e "  ${WHITE}[1]${NC} All logs"
                echo -e "  ${WHITE}[2]${NC} Last 50 lines then follow"
                echo -e "  ${WHITE}[3]${NC} Errors & Warnings only"
                separator
                prompt "Filter [1-3]:"; read -r lf

                echo -e "\n${DIM}  Streaming live — Press Ctrl+C to return to menu${NC}\n"
                local _color_filter
                _color_filter="s/\[INFO\]/$(printf '\033[0;32m')[INFO]$(printf '\033[0m')/g;s/\[ERROR\]/$(printf '\033[0;31m')[ERROR]$(printf '\033[0m')/g;s/\[WARN\]/$(printf '\033[1;33m')[WARN]$(printf '\033[0m')/g;s/\[DEBUG\]/$(printf '\033[2m')[DEBUG]$(printf '\033[0m')/g"
                (
                    trap 'exit 0' INT
                    if [[ "$lf" == "3" ]]; then
                        journalctl -u "$svc" -f --no-pager 2>/dev/null \
                            | grep --line-buffered -i 'error\|fail\|warn' \
                            | sed "$_color_filter"
                    elif [[ "$lf" == "2" ]]; then
                        journalctl -u "$svc" -n 50 -f --no-pager 2>/dev/null | sed "$_color_filter"
                    else
                        journalctl -u "$svc" -f --no-pager 2>/dev/null | sed "$_color_filter"
                    fi
                )
                echo -e "\n${DIM}  Returned to menu.${NC}"
                sleep 0.5
                ;;
            5)
                if [[ -z "$cfg" ]] || [[ ! -f "$cfg" ]]; then
                    warn "Config file not found."
                    press_enter; continue
                fi
                backup_config "$cfg"
                local editor="${EDITOR:-nano}"
                command -v "$editor" &>/dev/null || editor="vi"
                "$editor" "$cfg"

                prompt "Restart service to apply changes? [Y/n]:"; read -r do_restart
                if [[ "${do_restart,,}" != "n" ]]; then
                    systemctl restart "$svc" 2>/dev/null
                    info "Waiting for service to stabilize..."
                    if _wait_for_service "$svc" 10; then
                        success "Restarted: $svc"
                    else
                        warn "Service did not become active after restart — check logs."
                    fi
                fi
                ;;
            6)
                echo ""
                echo -e "  ${LRED}${BOLD}WARNING: This will permanently delete:${NC}"
                echo -e "  ${BULLET} Service : ${CYAN}$svc${NC}"
                [[ -n "$cfg" ]] && echo -e "  ${BULLET} Config  : ${DIM}$cfg${NC}"
                echo ""
                prompt "Type 'yes' to confirm:"; read -r confirm

                if [[ "$confirm" == "yes" ]]; then
                    systemctl stop "$svc" 2>/dev/null || true
                    systemctl disable "$svc" 2>/dev/null || true
                    rm -f "$SERVICE_DIR/$svc"
                    systemctl daemon-reload

                    if [[ -n "$cfg" ]] && [[ -f "$cfg" ]]; then
                        backup_config "$cfg"
                        rm -f "$cfg"
                    fi
                    success "Tunnel deleted: $svc"
                    press_enter
                    return
                else
                    info "Cancelled."
                    sleep 1
                fi
                ;;
            0) return ;;
            *)
                warn "Invalid option"
                sleep 1
                ;;
        esac
    done
}

menu_manage_tunnels() {
    while true; do
        print_header
        section "Manage Tunnels"
        local svcs=()
        list_tunnels svcs

        if [[ ${#svcs[@]} -eq 0 ]]; then
            warn "No Backhaul tunnels found. Create one first."
            press_enter; return
        fi

        echo -e "  ${BOLD}${WHITE}Select a tunnel to manage:${NC}\n"
        local i=1 svc stat
        for svc in "${svcs[@]}"; do
            stat=$(service_status_color "$svc")
            echo -e "  ${WHITE}[$i]${NC}  ${CYAN}${svc}${NC}  ${stat}"
            i=$(( i + 1 ))
        done
        echo ""
        echo -e "  ${WHITE}[0]${NC}  Back"
        separator
        prompt "Choice [0-$((i-1))]:"; read -r sel

        [[ "$sel" == "0" ]] && return

        if [[ "$sel" =~ ^[0-9]+$ ]] && [[ "$sel" -ge 1 ]] && [[ "$sel" -lt "$i" ]]; then
            menu_tunnel_manage "${svcs[$((sel-1))]}"
        else
            warn "Invalid selection"
            sleep 1
        fi
    done
}

menu_backup() {
    section "Backup & Restore"
    echo -e "  ${WHITE}[1]${NC} Backup all configs now"
    echo -e "  ${WHITE}[2]${NC} List backups"
    echo -e "  ${WHITE}[3]${NC} Restore a backup"
    echo -e "  ${WHITE}[0]${NC} Back"
    separator
    prompt "Choice:"; read -r bk_choice
    mkdir -p "$BACKUP_DIR"

    case "$bk_choice" in
        1)
            local ts
            ts=$(date +%Y%m%d-%H%M%S)
            local count=0 f
            while IFS= read -r f; do
                cp "$f" "$BACKUP_DIR/$(basename "$f").bak.${ts}"
                count=$(( count + 1 ))
            done < <(find "$INSTALL_DIR" -maxdepth 1 -name "*.toml" 2>/dev/null)
            success "Backed up $count config file(s) → $BACKUP_DIR"
            ;;
        2)
            echo -e "\n${BOLD}${WHITE}Backups in $BACKUP_DIR:${NC}"
            local bk_files_list
            bk_files_list=$(find "$BACKUP_DIR" -maxdepth 1 -type f -name "*.bak.*" 2>/dev/null | head -20)
            if [[ -z "$bk_files_list" ]]; then
                warn "No backups found or directory is empty."
            else
                ls -lh "$BACKUP_DIR" 2>/dev/null | tail -n +2 | \
                    awk '{print "  " $NF "  \033[2m" $5 "  " $6 " " $7"\033[0m"}'
            fi
            ;;
        3)
            local bk_files=()
            while IFS= read -r f; do bk_files+=("$f"); done \
                < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name "*.bak.*" -printf '%T@ %p\n' 2>/dev/null || true | sort -rn | awk '{print $2}')
            [[ ${#bk_files[@]} -eq 0 ]] && { warn "No backups found."; press_enter; return; }

            local i=1 f
            for f in "${bk_files[@]}"; do
                echo -e "  ${WHITE}[$i]${NC} ${CYAN}$(basename "$f")${NC}"
                i=$(( i + 1 ))
            done
            echo -e "  ${WHITE}[0]${NC} Cancel"
            separator
            prompt "Select backup to restore:"; read -r bk_sel
            [[ "$bk_sel" == "0" ]] && return

            if [[ "$bk_sel" =~ ^[0-9]+$ ]] && [[ "$bk_sel" -ge 1 ]] && [[ "$bk_sel" -lt "$i" ]]; then
                local chosen="${bk_files[$((bk_sel-1))]}"
                local orig_name
                orig_name=$(basename "$chosen" | sed 's/\.bak\.[0-9-]*$//')
                cp "$chosen" "$INSTALL_DIR/$orig_name"
                success "Restored: $orig_name"
            fi
            ;;
        0) return ;;
    esac
    press_enter
}

menu_firewall() {
    section "Firewall Helper"
    local ports_to_open=()
    while IFS= read -r toml; do
        local bp
        bp=$(grep -m1 'bind_addr' "$toml" 2>/dev/null | grep -oE ':[0-9]+' | tr -d ':')
        if [[ -n "$bp" ]]; then
            ports_to_open+=("$bp/tcp")
        else
            bp=$(grep -m1 'remote_addr' "$toml" 2>/dev/null | grep -oE ':[0-9]+' | tr -d ':')
            [[ -n "$bp" ]] && ports_to_open+=("$bp/tcp")
        fi
    done < <(find "$INSTALL_DIR" -maxdepth 1 -name "*.toml" 2>/dev/null)

    if [[ ${#ports_to_open[@]} -eq 0 ]]; then
        warn "No tunnel ports detected in config files."
        echo ""
    else
        echo -e "  ${BOLD}${WHITE}Detected tunnel ports:${NC}"
        local p
        for p in "${ports_to_open[@]}"; do
            echo -e "  ${BULLET} ${LYELLOW}$p${NC}"
        done
    fi

    echo ""
    echo -e "  ${WHITE}[1]${NC} Open all tunnel ports with UFW"
    echo -e "  ${WHITE}[2]${NC} Open all tunnel ports with iptables"
    echo -e "  ${WHITE}[3]${NC} Open a custom port"
    echo -e "  ${WHITE}[0]${NC} Back"
    separator
    prompt "Choice:"; read -r fw_choice

    case "$fw_choice" in
        1)
            command -v ufw &>/dev/null || die "UFW not installed."
            for p in "${ports_to_open[@]}"; do
                ufw allow "$p" 2>/dev/null && echo -e "  ${OK} Allowed $p"
            done
            success "UFW rules applied."
            ;;
        2)
            local port
            for p in "${ports_to_open[@]}"; do
                port="${p%%/*}"
                iptables -I INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null \
                    && echo -e "  ${OK} iptables: allowed $p"
            done
            success "iptables rules applied."
            ;;
        3)
            prompt "Port (e.g. 8443/tcp):"; read -r custom_port
            [[ -z "$custom_port" ]] && return
            custom_port="${custom_port,,}"

            local port="" proto="tcp"
            if [[ "$custom_port" =~ ^([0-9]+)(/(tcp|udp))?$ ]]; then
                port="${BASH_REMATCH[1]}"
                proto="${BASH_REMATCH[3]:-tcp}"
            fi

            if ! is_valid_port "$port"; then
                warn "Invalid port format. Use 8443, 8443/tcp, or 8443/udp."
                press_enter; return
            fi

            if command -v ufw &>/dev/null; then
                ufw allow "${port}/${proto}" && success "UFW: allowed ${port}/${proto}"
            else
                iptables -I INPUT -p "$proto" --dport "$port" -j ACCEPT \
                    && success "iptables: allowed ${port}/${proto}"
            fi
            ;;
        0) return ;;
    esac
    press_enter
}

menu_info() {
    section "System & Tunnel Info"
    local ip
    ip=$(get_local_ip)

    echo -e "  ${BOLD}${WHITE}System:${NC}"
    echo -e "  ${BULLET} Hostname  : ${CYAN}$(hostname)${NC}"
    echo -e "  ${BULLET} IP        : ${CYAN}$ip${NC}"
    echo -e "  ${BULLET} Role      : ${LYELLOW}${SERVER_ROLE}${NC}"

    local os_string=""
    if command -v lsb_release &>/dev/null; then
        os_string=$(lsb_release -ds 2>/dev/null)
    elif [[ -f /etc/os-release ]]; then
        os_string=$(grep -oP 'PRETTY_NAME="\K[^"]+' /etc/os-release 2>/dev/null)
    elif [[ -f /etc/issue ]]; then
        os_string=$(head -1 /etc/issue 2>/dev/null | sed 's/\\[a-zA-Z]//g')
    fi
    echo -e "  ${BULLET} OS        : ${DIM}${os_string:-Unknown}${NC}"
    echo -e "  ${BULLET} Kernel    : ${DIM}$(uname -r)${NC}"
    echo -e "  ${BULLET} Load      : ${DIM}$(cut -d' ' -f1-3 /proc/loadavg)${NC}"
    echo -e "  ${BULLET} Memory    : ${DIM}$(free -h | awk '/^Mem:/{print $3 " used / " $2}')${NC}"
    echo -e "  ${BULLET} Disk (/)  : ${DIM}$(df -h / | awk 'NR==2{print $3 " used / " $2}')${NC}"

    echo -e "\n${BOLD}${WHITE}Backhaul Binary:${NC}"
    if [[ -x "$BINARY" ]]; then
        echo -e "  ${BULLET} Path    : ${CYAN}$BINARY${NC}"
        echo -e "  ${BULLET} Version : ${LYELLOW}$("$BINARY" --version 2>/dev/null | head -1 || echo 'unknown')${NC}"
        echo -e "  ${BULLET} Size    : ${DIM}$(du -sh "$BINARY" | cut -f1)${NC}"
    else
        echo -e "  ${WARN} Binary not found at $BINARY"
    fi

    echo -e "\n${BOLD}${WHITE}Active Ports:${NC}"
    if command -v ss &>/dev/null; then
        ss -tlnp 2>/dev/null | grep backhaul | while read -r line; do
            echo -e "  ${BULLET} ${DIM}$line${NC}"
        done
    else
        netstat -tlnp 2>/dev/null | grep backhaul | while read -r line; do
            echo -e "  ${BULLET} ${DIM}$line${NC}"
        done
    fi
    press_enter
}

menu_monitor() {
    echo -e "\n${DIM}Live dashboard — Press Ctrl+C to exit${NC}"
    while true; do
        clear
        print_header
        section "Live Monitor"
        local svcs=()
        list_tunnels svcs

        printf "  %-38s %-16s %-8s %-10s %-18s\n" \
            "${BOLD}${WHITE}Service${NC}" "${BOLD}${WHITE}Status${NC}" \
            "${BOLD}${WHITE}CPU%${NC}" "${BOLD}${WHITE}Mem${NC}" "${BOLD}${WHITE}Uptime${NC}"
        separator

        local svc status cpu mem uptime pid
        for svc in "${svcs[@]}"; do
            status=$(service_status_color "$svc")
            pid=$(systemctl show -p MainPID --value "$svc" 2>/dev/null || echo "0")

            if [[ "$pid" != "0" ]] && [[ -n "$pid" ]] && [[ -d "/proc/$pid" ]]; then
                cpu=$(ps -p "$pid" -o %cpu= 2>/dev/null | tr -d ' ' || echo "—")
                mem=$(ps -p "$pid" -o rss= 2>/dev/null | awk '{printf "%.1fM", $1/1024}' || echo "—")
                uptime=$(ps -p "$pid" -o etime= 2>/dev/null | tr -d ' ' || echo "—")
            else
                cpu="—"; mem="—"; uptime="—"
            fi

            printf "  %-38s %-24s %-8s %-10s %-18s\n" \
                "${CYAN}$svc${NC}" "$status" "$cpu" "$mem" "$uptime"
        done
        separator
        echo -e "\n${DIM}Last updated: $(date '+%H:%M:%S') — refreshing every 5s${NC}"
        echo -e "  ${DIM}Press Ctrl+C to exit${NC}"
        sleep 5
    done
}

cleanup() {
    echo -e "\n${DIM}Exiting...${NC}"
    exit 0
}

menu_uninstall() {
    section "Uninstall Backhaul"
    echo -e "  ${LRED}${BOLD}⚠  WARNING: This will permanently remove:${NC}"
    echo -e "  ${BULLET} Binary     : ${CYAN}$BINARY${NC}"
    echo -e "  ${BULLET} Configs    : ${CYAN}$INSTALL_DIR${NC}"
    echo -e "  ${BULLET} Certificates : ${CYAN}$CERT_DIR${NC}"
    echo -e "  ${BULLET} Backups    : ${CYAN}$BACKUP_DIR${NC}"
    echo -e "  ${BULLET} Services   : ${CYAN}all backhaul-*.service${NC}"
    separator

    local svcs=()
    list_tunnels svcs
    if [[ ${#svcs[@]} -gt 0 ]]; then
        echo -e "  ${BULLET} Active services to remove: ${#svcs[@]}"
    fi
    echo ""
    prompt "Type ${LRED}UNINSTALL${NC} (all caps) to confirm:"; read -r confirm
    [[ "$confirm" != "UNINSTALL" ]] && { info "Aborted."; press_enter; return; }

    info "Stopping and removing all services..."
    for svc in "${svcs[@]}"; do
        systemctl stop "$svc" 2>/dev/null || true
        systemctl disable "$svc" 2>/dev/null || true
        rm -f "$SERVICE_DIR/$svc"
    done
    systemctl daemon-reload

    info "Removing configs and certificates..."
    rm -rf "$INSTALL_DIR"

    info "Removing binary..."
    rm -f "$BINARY"

    success "Backhaul полностью удален."
    echo -e "\n${DIM}Directories and files removed:${NC}"
    echo -e "  ${BULLET} ${DIM}$BINARY${NC}"
    echo -e "  ${BULLET} ${DIM}$INSTALL_DIR${NC}"
    echo -e "  ${BULLET} ${DIM}${#svcs[@]} service file(s) from $SERVICE_DIR${NC}"
    echo ""
    press_enter
    echo -e "\n${DIM}Bye!${NC}\n"
    exit 0
}

main_menu() {
    trap 'cleanup' INT TERM

    while true; do
        print_header
        echo -e "  ${BOLD}${WHITE}Main Menu${NC}\n"
        echo -e "  ${LGREEN}[1]${NC}  Create New Tunnel"
        echo -e "  ${LCYAN}[2]${NC}  Manage Tunnels"
        echo -e "            ${DIM}(start / stop / restart / logs / edit / delete)${NC}"
        echo -e "  ${MAGENTA}[3]${NC}  Backup & Restore Configs"
        echo -e "  ${MAGENTA}[4]${NC}  Firewall Helper"
        echo -e "  ${LBLUE}[5]${NC}  Sync Config to Peer ${DIM}(Direct SSH)${NC}"
        echo -e "  ${GRAY}[6]${NC}  System Info"
        echo -e "  ${GRAY}[7]${NC}  Install / Update Binary"
        echo -e "  ${LCYAN}[8]${NC}  Live Monitor ${DIM}(refresh every 5s)${NC}"
        echo -e "  ${LRED}[9]${NC}  Uninstall ${DIM}(remove all)${NC}"
        echo -e "  ${RED}[0]${NC}  Exit"
        separator
        prompt "Choice:"; read -r main_choice

        case "$main_choice" in
            1) menu_create_tunnel ;;
            2) menu_manage_tunnels ;;
            3) menu_backup ;;
            4) menu_firewall ;;
            5) menu_sync_configs ;;
            6) menu_info ;;
            7) menu_install ;;
            8) menu_monitor ;;
            9) menu_uninstall ;;
            0)
                echo -e "\n${DIM}Bye!${NC}\n"
                exit 0
                ;;
            *)
                warn "Invalid option"
                sleep 1
                ;;
        esac
    done
}

# ─── CLI Flags ───────────────────────────────────────────────────────────────
if [[ $# -gt 0 ]]; then
    case "$1" in
        --uninstall|-u)
            require_root
            menu_uninstall
            ;;
        --help|-h)
            echo -e "${BOLD}Backhaul Tunnel Manager v1.1.1${NC}"
            echo ""
            echo -e "  ${BOLD}Usage:${NC}"
            echo -e "    bash tunnel.sh              ${DIM}Run interactive menu${NC}"
            echo -e "    bash tunnel.sh --uninstall  ${DIM}Remove Backhaul completely${NC}"
            echo -e "    bash tunnel.sh --help       ${DIM}Show this help${NC}"
            echo ""
            echo -e "  ${BOLD}One-liner install:${NC}"
            echo -e "    bash <(curl -s https://raw.githubusercontent.com/hemansadeghi/Backhaul-t/main/tunnel.sh)"
            echo ""
            exit 0
            ;;
        *)
            echo -e "${FAIL} ${LRED}Unknown flag: $1${NC}"
            echo -e "  ${DIM}Use --help for usage info${NC}"
            exit 1
            ;;
    esac
fi

# ─── Entry Point ─────────────────────────────────────────────────────────────
if [[ ! -v BASH_VERSION ]]; then
    echo "This script must be run with bash, not sh." >&2
    exit 1
fi

require_root
ask_server_role
main_menu
