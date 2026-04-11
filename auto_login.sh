#!/bin/ash
#-------------------------
# 0 4 * * * /root/login.sh
#-------------------------

TAG="******-auth"
SEP="------------"

TEST_URL="http://baidu.com"
CHECK_URL="http://www.google.cn/generate_204"

PORTAL_HOST="******"
LOGIN_URL="http://${PORTAL_HOST}/eportal/InterFace.do?method=login"
REFERER_URL="http://${PORTAL_HOST}/eportal/index.jsp"

UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36'

USER_ID="******"
PASSWORD="******"
SERVICE="******"

CURL_TIMEOUT=8
WAIT_IP_MAX=30

log() {
  local msg="$*"
  [ -z "$msg" ] && msg="(empty)"
  logger -t "$TAG" -- "$msg"
  echo "$TAG: $msg" >&2
}
step() { log "$SEP $*"; }

qs_preview() {
  local qs="$1"
  local len head tail
  len=$(printf "%s" "$qs" | wc -c | awk '{print $1}')
  head=$(printf "%s" "$qs" | awk '{print substr($0,1,16)}')
  tail=$(printf "%s" "$qs" | awk -v L="$len" '{ if (L>16) print substr($0,L-15,16); else print $0 }')
  echo "len=${len}, head=${head}..., tail=...${tail}"
}

dhcp_iface_of() {
  case "$1" in
    wan)  echo "wan0" ;;
    wan1) echo "vwan1" ;;
    wan2) echo "vwan2" ;;
    *)    echo "$1" ;;
  esac
}

get_ipv4_of_iface() {
  # Extract IPv4 from ifconfig output, handle "inet addr:1.2.3.4" or "inet 1.2.3.4"
  local ifc="$1"
  ifconfig "$ifc" 2>/dev/null \
    | awk '
        /inet addr:/ {sub("addr:","",$2); print $2; exit}
        /inet / && $2 !~ /addr:/ {print $2; exit}
      '
}

wait_ip_on_iface() {
  local ifc="$1"
  local t=0 ip=""
  while [ $t -lt "$WAIT_IP_MAX" ]; do
    ip="$(get_ipv4_of_iface "$ifc")"
    if [ -n "$ip" ] && [ "$ip" != "0.0.0.0" ]; then
      echo "$ip"
      return 0
    fi
    sleep 1
    t=$((t+1))
  done
  return 1
}

check_online_by_iface_once() {
  local ifname="$1"
  local code

  code="$(curl -sS -I -m 10 --interface "$ifname" -o /dev/null -w '%{http_code}' "$CHECK_URL" 2>/dev/null)" || code="000"
  log "iface=${ifname} online-check http_code=${code}"
  [ "$code" = "204" ]
}

check_online_by_iface_retry() {
  local ifname="$1"
  local max_times="${2:-5}"   
  local sleep_s="${3:-2}"
  local i=1

  step "iface=${ifname} online-check retry begin (max_times=${max_times}, sleep=${sleep_s}s)"
  while [ "$i" -le "$max_times" ]; do
    if check_online_by_iface_once "$ifname"; then
      step "iface=${ifname} ONLINE (attempt=${i}/${max_times})"
      return 0
    fi
    log "iface=${ifname} offline (attempt=${i}/${max_times})"
    i=$((i+1))
    [ "$i" -le "$max_times" ] && sleep "$sleep_s"
  done

  step "iface=${ifname} OFFLINE after ${max_times} attempts"
  return 1
}

extract_querystring_from_response() {
  local response="$1"
  echo "$response" | sed -n "s/.*top\.self\.location\.href='http:\/\/${PORTAL_HOST}\/eportal\/index\.jsp?\([^']*\)'.*/\1/p" | head -n 1
}

get_query_string_from_iface() {
  local ifc="$1"
  local response qs

  step "iface=${ifc} curl baidu to get portal response (for queryString)"
  response="$(curl -s --interface "$ifc" -m "$CURL_TIMEOUT" "$TEST_URL")"

  qs="$(extract_querystring_from_response "$response")"
  echo "$qs"
}

do_login_iface() {
  local ifc="$1"
  local dhcp_ifc ip qs enc1 enc2 post_data login_resp msg

  dhcp_ifc="$(dhcp_iface_of "$ifc")"

  step "iface=${ifc} OFFLINE -> reset dhcp via ifdown/ifup ${dhcp_ifc}"
  ifdown "$dhcp_ifc" 2>/dev/null
  sleep 1
  ifup "$dhcp_ifc" 2>/dev/null

  step "iface=${ifc} wait IP (loop ifconfig until inet appears)"
  ip="$(wait_ip_on_iface "$ifc")" || {
    step "iface=${ifc} no IP after ${WAIT_IP_MAX}s, abort"
    return 1
  }
  log "iface=${ifc} got IP=${ip}"

  sleep 5

  qs="$(get_query_string_from_iface "$ifc")"
  if [ -z "$qs" ]; then
    step "iface=${ifc} queryString not found (portal html changed / not captive)"
    return 1
  fi
  step "iface=${ifc} queryString acquired: $(qs_preview "$qs")"

  enc1="${qs//&/%2526}"
  enc2="${enc1//=/%253D}"

  post_data="userId=${USER_ID}&password=${PASSWORD}&service=${SERVICE}&queryString=${enc2}&operatorPwd=&operatorUserId=&validcode=&passwordEncrypt=false"

  step "iface=${ifc} POST login to eportal"
  login_resp="$(curl -s --interface "$ifc" -m "$CURL_TIMEOUT" -X POST "$LOGIN_URL" \
    -H "User-Agent: $UA" \
    -H "Referer: $REFERER_URL" \
    -H "Accept: */*" \
    -H "Content-Type: application/x-www-form-urlencoded; charset=UTF-8" \
    --data "$post_data")"

  if echo "$login_resp" | grep -q '"result":"success"'; then
    step "iface=${ifc} login SUCCESS"
    return 0
  fi

  msg="$(echo "$login_resp" | sed -n 's/.*"message":"\([^"]*\)".*/\1/p' | head -n 1)"
  step "iface=${ifc} login FAILED message=${msg:-unknown}"
  return 1
}

# ---- Main ----
IFACES="** ** ** **"

step "begin: check ifaces=$IFACES"
for ifc in $IFACES; do
  step "iface=${ifc} check online"
  if check_online_by_iface_retry "$ifc" 4 2; then
    step "iface=${ifc} ONLINE (skip login)"
    continue
  fi

  do_login_iface "$ifc"

  step "iface=${ifc} re-check online"
  sleep 3
  if check_online_by_iface_retry "$ifc" 2 2; then
    step "iface=${ifc} ONLINE after login"
  else
    step "iface=${ifc} still OFFLINE after login"
  fi
done

step "done"
exit 0
