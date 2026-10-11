#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/eportal.conf}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  cat <<EOF
配置文件不存在: $CONFIG_FILE

请先复制示例文件并填写账号密码:
  cp "$SCRIPT_DIR/eportal.conf.example" "$SCRIPT_DIR/eportal.conf"
  chmod 600 "$SCRIPT_DIR/eportal.conf"
EOF
  exit 1
fi

# shellcheck disable=SC1090
source "$CONFIG_FILE"

required_vars=(
  EPORTAL_BASE_URL
  EPORTAL_USER_ACCOUNT
  EPORTAL_USER_PASSWORD
)

for var_name in "${required_vars[@]}"; do
  if [[ -z "${!var_name:-}" ]]; then
    echo "缺少配置项: $var_name" >&2
    exit 1
  fi
done

DEFAULT_ROUTE_IFACE="$(ip route show default 2>/dev/null | awk 'NR==1 {print $5}')"
NET_IFACE="${EPORTAL_NET_IFACE:-${DEFAULT_ROUTE_IFACE:-}}"

if [[ -z "$NET_IFACE" ]]; then
  echo "无法自动识别网卡，请在配置文件中设置 EPORTAL_NET_IFACE" >&2
  exit 1
fi

USER_IP="${EPORTAL_WLAN_USER_IP:-$(ip -4 -o addr show dev "$NET_IFACE" scope global 2>/dev/null | awk 'NR==1 {split($4, a, "/"); print a[1]}')}"
if [[ -z "$USER_IP" ]]; then
  echo "无法从网卡 $NET_IFACE 获取 IPv4 地址" >&2
  exit 1
fi

USER_MAC_RAW="$(cat "/sys/class/net/$NET_IFACE/address" 2>/dev/null || true)"
USER_MAC="${EPORTAL_WLAN_USER_MAC:-${USER_MAC_RAW//:/}}"
USER_MAC="${USER_MAC,,}"

if [[ -z "$USER_MAC" ]]; then
  USER_MAC="000000000000"
fi

LOGIN_METHOD="${EPORTAL_LOGIN_METHOD:-0}"
JS_VERSION="${EPORTAL_JS_VERSION:-4.1.3}"
TERMINAL_TYPE="${EPORTAL_TERMINAL_TYPE:-1}"
LANG_CODE="${EPORTAL_LANG:-zh-cn}"
REFERER_URL="${EPORTAL_REFERER:-${EPORTAL_BASE_URL%:801}/}"
CURL_INSECURE_FLAG=()

if [[ "${EPORTAL_CURL_INSECURE:-0}" == "1" ]]; then
  CURL_INSECURE_FLAG+=(--insecure)
fi

CALLBACK="dr$(date +%s)"
RANDOM_V="$((RANDOM % 9000 + 1000))"
LOGIN_URL="${EPORTAL_BASE_URL%/}/eportal/portal/login"

echo "正在通过网卡 $NET_IFACE 发起校园网认证..."
echo "认证地址: $EPORTAL_BASE_URL"
echo "本机 IPv4: $USER_IP"
echo "本机 MAC : $USER_MAC"

send_login_request() {
  local method="$1"
  curl -sS "${CURL_INSECURE_FLAG[@]}" \
    --get \
    --data-urlencode "callback=$CALLBACK" \
    --data-urlencode "login_method=$method" \
    --data-urlencode "user_account=$EPORTAL_USER_ACCOUNT" \
    --data-urlencode "user_password=$EPORTAL_USER_PASSWORD" \
    --data-urlencode "wlan_user_ip=$USER_IP" \
    --data-urlencode "wlan_user_ipv6=${EPORTAL_WLAN_USER_IPV6:-}" \
    --data-urlencode "wlan_user_mac=$USER_MAC" \
    --data-urlencode "wlan_ac_ip=${EPORTAL_WLAN_AC_IP:-}" \
    --data-urlencode "wlan_ac_name=${EPORTAL_WLAN_AC_NAME:-}" \
    --data-urlencode "jsVersion=$JS_VERSION" \
    --data-urlencode "terminal_type=$TERMINAL_TYPE" \
    --data-urlencode "lang=$LANG_CODE" \
    --data-urlencode "v=$RANDOM_V" \
    -H 'Accept: */*' \
    -H "Referer: $REFERER_URL" \
    -H 'User-Agent: Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36' \
    "$LOGIN_URL"
}

RESPONSE="$(send_login_request "$LOGIN_METHOD")"
echo "服务器返回: $RESPONSE"

# 智能容灾：如果遇到 Radius 认证超时（通常是有线网与无线网的 login_method 模式不匹配导致），自动在 0 与 1 之间切换重试
if grep -qiE 'Radius认证超时|"ret_code":\s*8' <<<"$RESPONSE"; then
  FALLBACK_METHOD=""
  if [[ "$LOGIN_METHOD" == "1" ]]; then
    FALLBACK_METHOD="0"
  elif [[ "$LOGIN_METHOD" == "0" ]]; then
    FALLBACK_METHOD="1"
  fi

  if [[ -n "$FALLBACK_METHOD" ]]; then
    echo "检测到 Radius 认证超时（常见于有线/无线模式差异），自动尝试切换 login_method=$FALLBACK_METHOD 重试..."
    FALLBACK_RESPONSE="$(send_login_request "$FALLBACK_METHOD")"
    echo "备用模式返回: $FALLBACK_RESPONSE"
    if grep -qiE 'success|认证成功|成功|"result":\s*1' <<<"$FALLBACK_RESPONSE"; then
      RESPONSE="$FALLBACK_RESPONSE"
    fi
  fi
fi

if grep -qiE 'success|认证成功|成功|"result":\s*1' <<<"$RESPONSE"; then
  exit 0
fi

if grep -qiE 'already|在线|已登录|已认证' <<<"$RESPONSE"; then
  exit 0
fi

if grep -qiE 'fail|error|错误|失败|密码|账号|超时|"result":\s*0' <<<"$RESPONSE"; then
  exit 2
fi

echo "未能明确判断认证结果，请检查上面的服务器返回内容。" >&2
exit 3
