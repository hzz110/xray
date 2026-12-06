#!/bin/bash

# Xray 一键管理脚本 (支持 VLESS-Reality & VLESS-WS CDN 优选)
# 支持: Debian (11/12/13)/Ubuntu/Kali/CentOS/AlmaLinux/Rocky/Fedora

set -e

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

XINXI_CLI="/usr/local/bin/xinxi"
NODE_INFO_FILE="/usr/local/etc/xray/node_info.txt"

declare -A SUPPORTED_DISTROS=(
    ["ubuntu"]="22.04" ["debian"]="11" ["kali"]="2023"
    ["centos"]="9" ["almalinux"]="9" ["rocky"]="9"
    ["fedora"]="39" ["amzn"]="2023"
)
declare -A OS_FAMILY=(
    ["ubuntu"]="debian" ["debian"]="debian" ["kali"]="debian"
    ["centos"]="rhel" ["almalinux"]="rhel" ["rocky"]="rhel"
    ["fedora"]="rhel" ["amzn"]="rhel"
)
declare -A PKG_MANAGER=(["debian"]="apt" ["rhel"]="dnf")

OS_ID="" OS_VERSION="" OS_VERSION_ID="" OS_FAMILY_TYPE="" OS_PKG_MANAGER="" OS_PRETTY_NAME=""

detect_os() {
    OS_ID="" OS_VERSION="" OS_VERSION_ID="" OS_FAMILY_TYPE="" OS_PKG_MANAGER="" OS_PRETTY_NAME=""
    if [[ -e /etc/os-release ]]; then
        source /etc/os-release
        OS_ID="${ID,,}"
        OS_VERSION="$VERSION"
        OS_VERSION_ID="$VERSION_ID"
        OS_PRETTY_NAME="$PRETTY_NAME"
    elif [[ -e /etc/debian_version ]]; then
        OS_ID="debian"
        OS_VERSION_ID=$(cat /etc/debian_version)
    fi
    if [[ -n "${OS_FAMILY[$OS_ID]}" ]]; then
        OS_FAMILY_TYPE="${OS_FAMILY[$OS_ID]}"
        OS_PKG_MANAGER="${PKG_MANAGER[$OS_FAMILY_TYPE]}"
    fi
    [[ -n "$OS_ID" ]]
}

is_os_supported() { [[ -n "${SUPPORTED_DISTROS[$OS_ID]}" ]]; }
get_min_version() { echo "${SUPPORTED_DISTROS[$OS_ID]:-}"; }
version_ge() { [[ "$(printf '%s\n%s' "$1" "$2" | sort -V | head -n1)" == "$2" ]]; }
check_version_requirement() {
    if [[ "$OS_ID" == "debian" && "$OS_VERSION_ID" == "13"* ]]; then
        return 0
    fi
    local min_version=$(get_min_version)
    [[ -z "$min_version" ]] && return 1
    version_ge "$OS_VERSION_ID" "$min_version"
}

# 修复 Debian 11 旧源失效报错 (归档源 + 放宽 Valid-Until)
fix_debian11_sources() {
    if [[ "$OS_ID" == "debian" ]] && [[ "$OS_VERSION_ID" == "11" || "$OS_VERSION_ID" == 11.* ]]; then
        cat > /etc/apt/sources.list <<'EOF'
deb http://archive.debian.org/debian bullseye main contrib non-free
deb http://archive.debian.org/debian-security bullseye-security main contrib non-free
deb http://archive.debian.org/debian bullseye-updates main contrib non-free
EOF
        cat > /etc/apt/apt.conf.d/99no-check-valid-until <<'EOF'
Acquire::Check-Valid-Until "false";
EOF
    fi
}

enable_epel() {
    if [[ "$OS_FAMILY_TYPE" == "rhel" && "$OS_ID" != "fedora" && "$OS_ID" != "amzn" ]]; then
        if ! rpm -q epel-release &>/dev/null; then
            dnf install -y epel-release || true
        fi
    fi
}

install_dependencies() {
    echo ""
    echo "[1/5] 检查系统环境并修复依赖源..."
    fix_debian11_sources
    if [[ "$OS_FAMILY_TYPE" == "rhel" ]]; then enable_epel; fi

    echo "[1/5] 安装必备依赖 (curl, unzip, openssl, lsof, procps)..."
    case "$OS_PKG_MANAGER" in
        apt)
            export DEBIAN_FRONTEND=noninteractive
            apt-get update
            apt-get install -y --no-install-recommends curl unzip openssl lsof procps ca-certificates
            ;;
        dnf)
            dnf install -y curl unzip openssl lsof procps || true
            ;;
    esac
}

install_xinxi_command() {
    cat > "$XINXI_CLI" <<'EOF'
#!/bin/bash
NODE_INFO_FILE="/usr/local/etc/xray/node_info.txt"

if [[ -f "$NODE_INFO_FILE" ]]; then
    cat "$NODE_INFO_FILE"
else
    echo "⚠️ 未找到已保存的节点信息，请先运行安装脚本生成节点配置。"
    exit 1
fi
EOF
    chmod +x "$XINXI_CLI"
}

download_xray_core() {
    systemctl stop xray >/dev/null 2>&1 || true
    rm -rf /var/log/xray/*
    mkdir -p /var/log/xray /usr/local/etc/xray /usr/local/share/xray
    chmod 777 /var/log/xray
    chmod 755 /usr/local/etc/xray

    echo "[3/5] 直接从 GitHub 下载并安装最新版 Xray 核心..."
    TMP_ZIP=$(mktemp --suffix=.zip)
    curl -L -o "$TMP_ZIP" "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip"
    
    TMP_EXTRACT_DIR=$(mktemp -d)
    unzip -q "$TMP_ZIP" -d "$TMP_EXTRACT_DIR"
    
    mv "$TMP_EXTRACT_DIR/xray" /usr/local/bin/xray
    chmod +x /usr/local/bin/xray
    install_xinxi_command
    
    if [ -f "$TMP_EXTRACT_DIR/geoip.dat" ]; then
        mv "$TMP_EXTRACT_DIR/geoip.dat" /usr/local/share/xray/
    fi
    if [ -f "$TMP_EXTRACT_DIR/geosite.dat" ]; then
        mv "$TMP_EXTRACT_DIR/geosite.dat" /usr/local/share/xray/
    fi
    
    rm -rf "$TMP_ZIP" "$TMP_EXTRACT_DIR"
}

setup_service_and_bbr() {
    local port="$1"
    cat > /etc/systemd/system/xray.service <<EOF
[Unit]
Description=Xray Service
Documentation=https://github.com/xtls
After=network.target nss-lookup.target

[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json
Restart=on-failure
RestartSec=10
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

    echo "[5/5] 启用 BBR 并配置防火墙与启动服务..."
    cat > /etc/sysctl.d/99-xray-bbr.conf <<'SYSCTL'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
SYSCTL
    sysctl -p /etc/sysctl.d/99-xray-bbr.conf >/dev/null 2>&1 || true

    if command -v ufw >/dev/null 2>&1; then ufw allow "${port}/tcp" >/dev/null 2>&1 || true; fi
    if command -v firewall-cmd >/dev/null 2>&1; then firewall-cmd --add-port="${port}/tcp" --permanent >/dev/null 2>&1 || true; firewall-cmd --reload >/dev/null 2>&1 || true; fi
    iptables -I INPUT -p tcp --dport "${port}" -j ACCEPT >/dev/null 2>&1 || true

    systemctl daemon-reload
    systemctl enable xray
    systemctl restart xray
    sleep 3
}

# 模式 1: VLESS + Reality (直连防封专用)
install_xray_reality() {
    install_dependencies

    echo "[2/5] 检查端口可用性..."
    XRAY_PORT=443
    PORT_OCCUPIED=$(ss -tuln | grep -E ':443\s' || true)
    if [[ -n "$PORT_OCCUPIED" ]]; then
        PID_INFO=$(lsof -i :443 -t | head -n 1 || true)
        if [[ -n "$PID_INFO" ]]; then
            PROC_NAME=$(ps -p "$PID_INFO" -o comm= || echo "未知")
            if [[ "$PROC_NAME" != "xray" ]]; then
                echo "⚠️  检测到 443 端口已被 [$PROC_NAME] (PID: $PID_INFO) 占用！"
                echo "💡 自动开启智能避让，将 Xray 端口切换为: 38443"
                XRAY_PORT=38443
            fi
        fi
    fi

    if [[ "$XRAY_PORT" == "443" ]]; then
        echo "✅ 443 端口空闲，使用默认 443 端口。"
    fi

    download_xray_core

    echo "[4/5] 生成 Reality 配置参数..."
    UUID=$(cat /proc/sys/kernel/random/uuid)
    KEYS=$(/usr/local/bin/xray x25519)
    PRIVATE_KEY=$(echo "$KEYS" | grep -iE "^Private\s*key:" | cut -d':' -f2 | tr -d ' ')
    PUBLIC_KEY=$(echo "$KEYS" | grep -iE "^Public\s*key:" | cut -d':' -f2 | tr -d ' ')
    if [[ -z "$PRIVATE_KEY" ]]; then PRIVATE_KEY=$(echo "$KEYS" | grep -E "^PrivateKey:" | cut -d':' -f2 | tr -d ' '); fi
    if [[ -z "$PUBLIC_KEY" ]]; then PUBLIC_KEY=$(echo "$KEYS" | grep -E "^PublicKey:" | cut -d':' -f2 | tr -d ' '); fi
    if [[ -z "$PUBLIC_KEY" ]]; then PUBLIC_KEY=$(echo "$KEYS" | grep -E "^Password" | awk -F': ' '{print $NF}' | tr -d ' '); fi
    SHORT_ID=$(openssl rand -hex 8)

    SERVER_IP=$(curl -4 -s --connect-timeout 5 https://api.ipify.org || curl -6 -s https://api6.ipify.org || hostname -I | awk '{print $1}')
    SERVER_HOST_URL="$SERVER_IP"
    if [[ "$SERVER_IP" == *:* ]]; then SERVER_HOST_URL="[${SERVER_IP}]"; fi

    cat > /usr/local/etc/xray/config.json <<EOF
{
  "log": { 
    "loglevel": "warning", 
    "access": "/var/log/xray/access.log", 
    "error": "/var/log/xray/error.log" 
  },
  "inbounds": [{
    "port": ${XRAY_PORT}, 
    "protocol": "vless", 
    "tag": "vless_reality",
    "settings": { 
      "clients": [{ 
        "id": "$UUID", 
        "flow": "xtls-rprx-vision", 
        "email": "user@example.com" 
      }], 
      "decryption": "none" 
    },
    "streamSettings": {
      "network": "tcp", 
      "security": "reality",
      "sockopt": {
        "tcpFastOpen": true,
        "tcpNoDelay": true,
        "tcpKeepAliveInterval": 30
      },
      "realitySettings": { 
        "show": false, 
        "dest": "gateway.icloud.com:443", 
        "xver": 0, 
        "serverNames": ["gateway.icloud.com"], 
        "privateKey": "$PRIVATE_KEY", 
        "shortIds": ["$SHORT_ID", ""] 
      }
    },
    "sniffing": { 
      "enabled": true, 
      "destOverride": ["http", "tls"] 
    }
  }],
  "outbounds": [
    { 
      "protocol": "freedom", 
      "tag": "direct",
      "streamSettings": {
        "sockopt": {
          "tcpFastOpen": true,
          "tcpNoDelay": true
        }
      }
    }, 
    { 
      "protocol": "blackhole", 
      "tag": "block" 
    }
  ],
  "routing": { 
    "domainStrategy": "AsIs", 
    "rules": [{ 
      "type": "field", 
      "ip": ["geoip:private"], 
      "outboundTag": "block" 
    }] 
  }
}
EOF

    SHARE_LINK="vless://${UUID}@${SERVER_HOST_URL}:${XRAY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=gateway.icloud.com&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp&headerType=none#Xray-Reality"

    cat > "$NODE_INFO_FILE" <<EOF
==========================================
✅ Xray (VLESS-Reality) 安装并启动成功！
==========================================
IP 地址: $SERVER_IP
端口: ${XRAY_PORT}
UUID: $UUID
Public Key: $PUBLIC_KEY
Short ID: $SHORT_ID
SNI: gateway.icloud.com
==========================================
节点分享链接:
$SHARE_LINK
==========================================
💡 以后在终端输入 xinxi 即可随时查看以上节点信息
==========================================
EOF

    setup_service_and_bbr "$XRAY_PORT"

    if systemctl is-active --quiet xray; then
      echo ""
      cat "$NODE_INFO_FILE"
    else
      echo "❌ 启动失败，请检查日志: journalctl -u xray -n 20 --no-pager"
    fi
}

# 模式 2: VLESS + WebSocket (专用于套 Cloudflare CDN / 优选 IP)
install_xray_ws() {
    install_dependencies

    echo ""
    echo "=========================================="
    echo "配置 Cloudflare CDN 优选专属 (VLESS+WS) 模式"
    echo "=========================================="
    read -rp "请输入监听端口 (默认 12345): " INPUT_PORT < /dev/tty
    XRAY_PORT=$(echo "${INPUT_PORT:-12345}" | tr -d '[:space:]')
    if ! [[ "$XRAY_PORT" =~ ^[0-9]+$ ]] || [ "$XRAY_PORT" -lt 1 ] || [ "$XRAY_PORT" -gt 65535 ]; then
        echo "⚠️ 端口无效，已回退为默认端口 12345"
        XRAY_PORT=12345
    fi

    read -rp "请输入解析到本 VPS 的自定义域名 (如 desivps.hezhizhong.com): " CF_DOMAIN < /dev/tty
    CF_DOMAIN=$(echo "$CF_DOMAIN" | tr -d '[:space:]')
    while [[ -z "$CF_DOMAIN" ]]; do
        echo "⚠️ 域名不能为空（用于 CDN 转发 Host 识别）！"
        read -rp "请重新输入域名: " CF_DOMAIN < /dev/tty
        CF_DOMAIN=$(echo "$CF_DOMAIN" | tr -d '[:space:]')
    done

    read -rp "请输入 WebSocket 路径 (默认 /v2ray): " INPUT_PATH < /dev/tty
    WS_PATH=$(echo "${INPUT_PATH:-/v2ray}" | tr -d '[:space:]')
    if [[ "$WS_PATH" != /* ]]; then WS_PATH="/$WS_PATH"; fi

    download_xray_core

    echo "[4/5] 生成 VLESS-WS 配置参数..."
    UUID=$(cat /proc/sys/kernel/random/uuid)

    SERVER_IP=$(curl -4 -s --connect-timeout 5 https://api.ipify.org || curl -6 -s https://api6.ipify.org || hostname -I | awk '{print $1}')
    SERVER_HOST_URL="$SERVER_IP"
    if [[ "$SERVER_IP" == *:* ]]; then SERVER_HOST_URL="[${SERVER_IP}]"; fi

    cat > /usr/local/etc/xray/config.json <<EOF
{
  "log": { 
    "loglevel": "warning", 
    "access": "/var/log/xray/access.log", 
    "error": "/var/log/xray/error.log" 
  },
  "inbounds": [{
    "port": ${XRAY_PORT}, 
    "protocol": "vless", 
    "tag": "vless_ws",
    "settings": { 
      "clients": [{ 
        "id": "$UUID", 
        "email": "user@example.com" 
      }], 
      "decryption": "none" 
    },
    "streamSettings": {
      "network": "ws", 
      "security": "none",
      "wsSettings": {
        "path": "$WS_PATH"
      },
      "sockopt": {
        "tcpFastOpen": true,
        "tcpNoDelay": true,
        "tcpKeepAliveInterval": 30
      }
    },
    "sniffing": { 
      "enabled": true, 
      "destOverride": ["http", "tls"] 
    }
  }],
  "outbounds": [
    { 
      "protocol": "freedom", 
      "tag": "direct",
      "streamSettings": {
        "sockopt": {
          "tcpFastOpen": true,
          "tcpNoDelay": true
        }
      }
    }, 
    { 
      "protocol": "blackhole", 
      "tag": "block" 
    }
  ],
  "routing": { 
    "domainStrategy": "AsIs", 
    "rules": [{ 
      "type": "field", 
      "ip": ["geoip:private"], 
      "outboundTag": "block" 
    }] 
  }
}
EOF

    WS_LINK="vless://${UUID}@${CF_DOMAIN}:443?encryption=none&security=tls&sni=${CF_DOMAIN}&fp=chrome&type=ws&host=${CF_DOMAIN}&path=$(echo "$WS_PATH" | sed 's|/|%2F|g')#Xray-CF-WS"

    cat > "$NODE_INFO_FILE" <<EOF
==========================================
✅ Xray (VLESS+WS) 安装并启动成功！
==========================================
服务器 IP: $SERVER_IP
监听端口: ${XRAY_PORT}
自定义域名: $CF_DOMAIN
UUID: $UUID
WS 路径: $WS_PATH
==========================================
🌟 自动生成的 CDN-WS 节点链接:
$WS_LINK
==========================================
👉 提示: 您可以直接把上面这行链接，粘贴到优选工具网页上的「快捷导入」输入框中，即可自动识别并批量生成优选 IP！
💡 以后在终端输入 xinxi 即可随时查看以上节点信息
==========================================
EOF

    setup_service_and_bbr "$XRAY_PORT"

    if systemctl is-active --quiet xray; then
      echo ""
      cat "$NODE_INFO_FILE"
    else
      echo "❌ 启动失败，请检查日志: journalctl -u xray -n 20 --no-pager"
    fi
}

uninstall_xray_module() {
    echo ""
    echo "🗑️ 正在彻底卸载 Xray 服务并清理环境..."
    
    systemctl stop xray >/dev/null 2>&1 || true
    systemctl disable xray >/dev/null 2>&1 || true

    rm -rf /usr/local/bin/xray
    rm -rf "$XINXI_CLI"
    rm -rf /usr/local/etc/xray
    rm -rf /var/log/xray
    rm -rf /usr/local/share/xray
    rm -f /etc/systemd/system/xray.service
    rm -rf /etc/systemd/system/xray.service.d
    rm -f /etc/sysctl.d/99-xray-bbr.conf
    
    systemctl daemon-reload
    echo "=========================================="
    echo "✅ Xray 已彻底清理完毕！"
    echo "=========================================="
}

install_warp_module() {
    echo ""
    echo "=========================================="
    echo "🌐 正在一键安装 Cloudflare WARP (解锁 Google/Gemini/Netflix)"
    echo "=========================================="
    echo "提示: 安装 WARP IPv6 出口，为原生 VPS 附带纯净双栈，不影响现有 IPv4 与 SSH 连接。"
    echo "=========================================="
    wget -N https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh && bash menu.sh 6
    if systemctl is-active --quiet xray; then
        echo "🔄 检测到 Xray 运行中，正在重启 Xray 以应用双栈出口..."
        systemctl restart xray
    fi
    echo "=========================================="
    echo "✅ WARP 双栈出口配置完成！"
    echo "=========================================="
}

if [ "$EUID" -ne 0 ]; then
  echo "❌ 错误: 请使用 root 权限运行此脚本"
  exit 1
fi

detect_os
if ! is_os_supported || ! check_version_requirement; then
    echo "❌ 错误: 系统不受支持或版本过低"
    exit 1
fi

echo "=========================================="
echo "Xray 一键管理脚本 (多模式集成版)"
echo "=========================================="
echo " 1. 安装 VLESS + Reality (直连防封推荐)"
echo " 2. 安装 VLESS + WebSocket (配合 Cloudflare CDN 优选)"
echo " 3. 一键安装 Cloudflare WARP 双栈出口 (解锁 Google/Gemini/送中送港)"
echo " 4. 彻底卸载 Xray 服务"
echo " 0. 退出"
echo "=========================================="

read -rp "请输入选项 [0-4]: " CHOICE < /dev/tty
CHOICE=$(printf '%s' "$CHOICE" | tr -d '[:space:]')

case "$CHOICE" in
    1)
        install_xray_reality
        ;;
    2)
        install_xray_ws
        ;;
    3)
        install_warp_module
        ;;
    4)
        uninstall_xray_module
        ;;
    0)
        echo "已取消操作。"
        exit 0
        ;;
    *)
        echo "❌ 无效选项，脚本退出。"
        exit 1
        ;;
esac
