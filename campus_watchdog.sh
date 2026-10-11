#!/usr/bin/env bash

# 校园网自动化守护脚本
#
# 断网分两级处理，逐级升级：
#   1. 链路层：检查网卡是否获得 IPv4 地址
#      - 若为无线网卡 (如树莓派 wlan0)：尝试重启 wpa_supplicant，若仍故障则重载无线驱动 (brcmfmac)
#      - 若为有线网卡 (如 enp0s31f6 / eth0)：跳过无线驱动重载，记录日志等待网络恢复
#   2. 认证层：有 IP 但无法访问公网 (ping 223.5.5.5 失败)
#      - 先执行 Soft Reconnect (直接登录)
#      - 失败则执行 Hard Reconnect (下线 -> 冷却40秒避开网关限流 -> 重新登录)

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="$SCRIPT_DIR/watchdog.log"
LOG_TAG="campus-auth-watchdog"

PING_TARGET="223.5.5.5"
DEFAULT_IFACE="$(ip route show default 2>/dev/null | awk 'NR==1 {print $5}')"
NET_IFACE="${DEFAULT_IFACE:-wlan0}"
WPA_UNIT="netplan-wpa-${NET_IFACE}.service"
IW_BIN="/usr/sbin/iw"

# 驱动重载限制频率，防止 AP 故障时无休止重载
DRIVER_RELOAD_COOLDOWN=600
LAST_DRIVER_RELOAD=0

# 强制禁用代理，确保直连认证网关
unset http_proxy https_proxy ftp_proxy all_proxy
export http_proxy=""
export https_proxy=""

log() {
    logger -t "$LOG_TAG" "$1" 2>/dev/null || true
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1"
}

# eportal 脚本输出逐行加时间戳再写入日志
run_eportal() {
    "$@" 2>&1 | while IFS= read -r line; do
        printf '%s - %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$line"
    done >> "$LOG_FILE"
}

check_network() {
    ping -c 2 -W 5 "$PING_TARGET" > /dev/null 2>&1
}

is_wireless() {
    [[ -d "/sys/class/net/$NET_IFACE/wireless" ]] || ("$IW_BIN" dev "$NET_IFACE" info >/dev/null 2>&1)
}

iface_has_ipv4() {
    ip -4 -o addr show dev "$NET_IFACE" scope global 2>/dev/null | grep -q 'inet '
}

wait_for_iface() {
    local i
    for i in $(seq 1 20); do
        [[ -e "/sys/class/net/$NET_IFACE" ]] && return 0
        sleep 1
    done
    return 1
}

# 第 1 级：重启 wpa_supplicant 重新关联
reassociate() {
    systemctl restart "$WPA_UNIT" 2>/dev/null || true
    sleep 15
    iface_has_ipv4
}

# 第 2 级：重载无线驱动 (针对博通无线芯片等设备)
reload_driver() {
    systemctl stop "$WPA_UNIT" 2>/dev/null || true
    sleep 2

    modprobe -r brcmfmac_wcc 2>/dev/null || true
    sleep 1
    modprobe -r brcmfmac 2>/dev/null || true
    sleep 2

    if [[ -d /sys/module/brcmfmac ]]; then
        log "brcmfmac 仍在位（卸载被拒），放弃本次驱动重载。"
        systemctl restart "$WPA_UNIT" 2>/dev/null || true
        return 1
    fi

    if ! modprobe brcmfmac 2>/dev/null; then
        log "加载 brcmfmac 失败。"
        return 1
    fi
    sleep 2
    modprobe brcmfmac_wcc 2>/dev/null || true

    if ! wait_for_iface; then
        log "驱动重载后 $NET_IFACE 未出现。"
        return 1
    fi

    systemctl restart "$WPA_UNIT" 2>/dev/null || true
    sleep 20
    iface_has_ipv4
}

# 链路层恢复
recover_link() {
    if ! is_wireless; then
        log "$NET_IFACE 无 IPv4 地址（有线网卡），跳过无线驱动重载，请检查物理网线或网络配置。"
        return 1
    fi

    log "$NET_IFACE 无 IPv4 地址，判定为无线链路层故障，先做无线恢复..."

    log "第 1 级：尝试重启 wpa_supplicant 重新关联..."
    if reassociate; then
        log "重新关联成功，$NET_IFACE 已拿到 IPv4。"
        return 0
    fi

    local now
    now=$(date +%s)
    if (( now - LAST_DRIVER_RELOAD < DRIVER_RELOAD_COOLDOWN )); then
        log "第 2 级：需要重载无线驱动，但距上次重载不足 ${DRIVER_RELOAD_COOLDOWN}s，跳过本轮。"
        return 1
    fi

    log "第 2 级：重载无线驱动..."
    LAST_DRIVER_RELOAD=$now
    if reload_driver; then
        log "驱动重载成功，$NET_IFACE 已拿到 IPv4。"
        return 0
    fi

    log "链路层恢复失败，需人工检查无线环境。"
    return 1
}

log "开始运行校园网自动化守护脚本..."
if is_wireless; then
    log "$NET_IFACE 省电状态: $("$IW_BIN" dev "$NET_IFACE" get power_save 2>/dev/null || echo '读取失败')"
    if ! systemctl cat "$WPA_UNIT" > /dev/null 2>&1; then
        log "警告：找不到 $WPA_UNIT，无线链路层恢复可能受限。"
    fi
else
    log "检测到有线网络接口: $NET_IFACE"
fi

while true; do
    if check_network; then
        sleep 60
        continue
    fi

    log "检测到网络断开，尝试恢复..."

    if ! iface_has_ipv4; then
        if ! recover_link; then
            log "本轮链路恢复失败，60 秒后重试。"
            sleep 60
            continue
        fi
        sleep 10
        if check_network; then
            log "网络已恢复（链路层恢复成功）。"
            continue
        fi
    fi

    # 有 IP 但上不了外网 —— 走认证层
    log "尝试直接登录 (Soft Reconnect)..."
    run_eportal "$SCRIPT_DIR/eportal_login.sh"
    sleep 10

    if check_network; then
        log "Soft Reconnect 成功，网络已恢复。"
        continue
    fi

    log "Soft Reconnect 失败，执行硬重连策略..."

    log "执行 Logout..."
    run_eportal "$SCRIPT_DIR/eportal_logout.sh"

    # 等待 40 秒（避开认证系统的冷却期）
    log "进入 40s 静默冷却期..."
    sleep 40

    log "执行 Login..."
    run_eportal "$SCRIPT_DIR/eportal_login.sh"

    sleep 10

    if check_network; then
        log "网络已恢复（Hard Reconnect 成功）。"
    else
        log "自动恢复失败，将在下个循环继续尝试。"
    fi
done
