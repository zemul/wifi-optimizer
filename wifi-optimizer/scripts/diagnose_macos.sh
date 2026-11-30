#!/usr/bin/env bash
# diagnose_macos.sh - read-only Wi-Fi diagnostics for macOS (wifi-optimizer skill)
#
# 只读：本脚本只调用查询类命令（system_profiler / ifconfig / netstat / scutil /
# route get / ping 等），不修改任何系统或路由器配置，不需要 sudo。
#
# 用法:
#   bash diagnose_macos.sh [-o report.md] [-g 网关IP] [-n ping次数] [--no-redact]
#
# 默认会把 MAC/BSSID、SSID、IPv4 第三段、IPv6、主机名/用户名打码。
# 仅在你确定报告不会外发时才使用 --no-redact。

set -u

REDACT=1
OUT=""
GW=""
PING_COUNT=40
BIG_COUNT=10

usage() {
  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --redact) REDACT=1 ;;
    --no-redact) REDACT=0 ;;
    -o|--output) OUT="${2:-}"; shift ;;
    -g|--gateway) GW="${2:-}"; shift ;;
    -n|--count) PING_COUNT="${2:-40}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "此脚本仅适用于 macOS。Windows 请使用 diagnose_windows.ps1。" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/wifi-diag.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
RAW="$TMP/report.md"
: > "$RAW"

log() { printf '[wifi-optimizer] %s\n' "$*" >&2; }
w() { printf '%s\n' "$*" >> "$RAW"; }

# run <title> <command...>  : 执行一条只读命令并以代码块写入报告
run() {
  local title="$1"; shift
  {
    printf '\n### %s\n\n```\n$ %s\n' "$title" "$*"
    "$@" 2>&1
    printf '```\n'
  } >> "$RAW"
}

# ---------- 基础信息 ----------
WIFI_IF="$(networksetup -listallhardwareports 2>/dev/null \
  | awk '/Hardware Port: (Wi-Fi|AirPort)/{getline; print $2; exit}')"
[ -n "$WIFI_IF" ] || WIFI_IF="en0"

DEF_IF="$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')"
if [ -z "$GW" ]; then
  GW="$(ipconfig getoption "$WIFI_IF" router 2>/dev/null)"
fi
if [ -z "$GW" ]; then
  GW="$(route -n get default 2>/dev/null | awk '/gateway:/{print $2; exit}')"
fi

log "Wi-Fi 接口: ${WIFI_IF}，默认路由接口: ${DEF_IF:-未知}"
log "正在采集 system_profiler（约 5-15 秒）..."
system_profiler SPAirPortDataType > "$TMP/sp.txt" 2>&1

# 当前连接字段（只取 Wi-Fi 接口块里第一个 Current Network Information）
cur_field() {
  awk -v key="$1" -v ifc="$WIFI_IF:" '
    $1 == ifc { inif = 1; next }
    inif && /Current Network Information:/ { incur = 1; next }
    incur && /Other Local Wi-Fi Networks:/ { exit }
    incur {
      line = $0; sub(/^[ \t]+/, "", line)
      if (index(line, key ":") == 1) { sub(/^[^:]*:[ \t]*/, "", line); print line; exit }
    }' "$TMP/sp.txt"
}
if_field() {
  awk -v key="$1" -v ifc="$WIFI_IF:" '
    $1 == ifc { inif = 1; next }
    inif {
      line = $0; sub(/^[ \t]+/, "", line)
      if (index(line, key ":") == 1) { sub(/^[^:]*:[ \t]*/, "", line); print line; exit }
    }' "$TMP/sp.txt"
}

CUR_PHY="$(cur_field 'PHY Mode')"
CUR_CH="$(cur_field 'Channel')"
CUR_CC="$(cur_field 'Country Code')"
CUR_SEC="$(cur_field 'Security')"
CUR_SN="$(cur_field 'Signal / Noise')"
CUR_RATE="$(cur_field 'Transmit Rate')"
CUR_MCS="$(cur_field 'MCS Index')"
CARD_PHY="$(if_field 'Supported PHY Modes')"
CARD_TYPE="$(if_field 'Card Type')"
CARD_CHS="$(if_field 'Supported Channels')"

RSSI="$(printf '%s' "$CUR_SN" | awk '{print $1}')"
NOISE="$(printf '%s' "$CUR_SN" | awk -F'/' '{print $2}' | awk '{print $1}')"
SNR=""
case "$RSSI$NOISE" in
  *[0-9]*) SNR="$(awk -v r="$RSSI" -v n="$NOISE" 'BEGIN{ if (r != "" && n != "") print r - n }')" ;;
esac
CUR_CH_NUM="$(printf '%s' "$CUR_CH" | awk '{print $1}')"
CUR_WIDTH="$(printf '%s' "$CUR_CH" | sed -n 's/.*, *\([0-9]*MHz\).*/\1/p')"

HAS_6G="no"
case "$CARD_CHS" in *6GHz*) HAS_6G="yes" ;; esac

# ---------- 邻居频谱统计 ----------
awk -v ifc="$WIFI_IF:" '
  $1 == ifc { inif = 1; next }
  inif && /Other Local Wi-Fi Networks:/ { innb = 1; ind = match($0, /[^ ]/); next }
  innb {
    cur = match($0, /[^ ]/)
    if (cur > 0 && cur <= ind) { exit }
    line = $0; sub(/^[ \t]+/, "", line)
    if (index(line, "Channel:") == 1) { sub(/^Channel:[ \t]*/, "", line); ch = line }
    if (index(line, "Signal / Noise:") == 1) {
      sub(/^Signal \/ Noise:[ \t]*/, "", line); split(line, a, " "); sig = a[1] + 0
      cnt[ch]++
      if (!(ch in best) || sig > best[ch]) best[ch] = sig
      total++
    }
  }
  END {
    for (k in cnt) printf "%s\t%d\t%d\n", k, cnt[k], best[k]
    printf "__TOTAL__\t%d\t0\n", total + 0
  }' "$TMP/sp.txt" | sort -t "$(printf '\t')" -k1,1n > "$TMP/nb.tsv"

NB_TOTAL="$(awk -F'\t' '$1=="__TOTAL__"{print $2}' "$TMP/nb.tsv")"
NB_160_LOW="$(awk -F'\t' '$1 ~ /160MHz/ { split($1, a, " "); c = a[1] + 0; if (c >= 36 && c <= 64) n += $2 } END { print n + 0 }' "$TMP/nb.tsv")"
NB_160_ALL="$(awk -F'\t' '$1 ~ /160MHz/ { n += $2 } END { print n + 0 }' "$TMP/nb.tsv")"
NB_SAME_CH="$(awk -F'\t' -v c="$CUR_CH_NUM" '{ split($1, a, " "); if (a[1] == c) n += $2 } END { print n + 0 }' "$TMP/nb.tsv")"

# ---------- Ping ----------
# ping_stats <file> : 输出 "count loss min avg max stddev p50 p95 gt30 gt100 spikeSeqs"
ping_stats() {
  local f="$1"
  sed -n 's/.*icmp_seq=\([0-9]*\).*time=\([0-9.]*\).*/\1 \2/p' "$f" > "$f.t"
  local loss
  loss="$(sed -n 's/.* \([0-9.]*\)% packet loss.*/\1/p' "$f" | head -n1)"
  sort -k2,2n "$f.t" | awk -v loss="${loss:-NA}" '
    { v[NR] = $2; s += $2; ss += $2 * $2 }
    END {
      n = NR
      if (n == 0) { printf "0 %s NA NA NA NA NA NA NA NA -\n", loss; exit }
      avg = s / n; var = ss / n - avg * avg; if (var < 0) var = 0
      p50 = v[int((n - 1) * 0.50) + 1]; p95 = v[int((n - 1) * 0.95) + 1]
      printf "%d %s %.3f %.3f %.3f %.3f %.3f %.3f", n, loss, v[1], avg, v[n], sqrt(var), p50, p95
    }' > "$f.s"
  local gt30 gt100 seqs
  gt30="$(awk '$2 > 30' "$f.t" | wc -l | tr -d ' ')"
  gt100="$(awk '$2 > 100' "$f.t" | wc -l | tr -d ' ')"
  seqs="$(awk '$2 > 30 { printf "%s%s", sep, $1; sep = "," }' "$f.t")"
  if [ -n "$(cat "$f.s")" ] && ! grep -q '^0 ' "$f.s"; then
    printf '%s %s %s %s\n' "$(cat "$f.s")" "$gt30" "$gt100" "${seqs:--}"
  else
    cat "$f.s"
  fi
}

PING_INTERVAL="0.1"
if [ -n "$GW" ]; then
  log "高频网关 ping：$PING_COUNT 次，间隔 0.1s ..."
  if ! ping -c "$PING_COUNT" -i 0.1 "$GW" > "$TMP/ping.txt" 2>&1; then
    if grep -qi 'only super-user\|Operation not permitted\|invalid' "$TMP/ping.txt"; then
      PING_INTERVAL="0.2"
      log "系统不允许 0.1s 间隔，改用 0.2s"
      ping -c "$PING_COUNT" -i 0.2 "$GW" > "$TMP/ping.txt" 2>&1
    fi
  fi
  log "不分片大包 ping：1472 字节 x $BIG_COUNT ..."
  ping -c "$BIG_COUNT" -D -s 1472 -i 0.2 "$GW" > "$TMP/big.txt" 2>&1
  read -r P_N P_LOSS P_MIN P_AVG P_MAX P_SD P_P50 P_P95 P_GT30 P_GT100 P_SEQS <<EOF
$(ping_stats "$TMP/ping.txt")
EOF
  read -r B_N B_LOSS B_MIN B_AVG B_MAX B_SD _ _ _ _ _ <<EOF
$(ping_stats "$TMP/big.txt")
EOF
else
  log "未找到网关，跳过 ping（可用 -g 指定）"
fi

AWDL_STATUS="$(ifconfig awdl0 2>/dev/null | awk '/status:/{print $2; exit}')"
AWDL_FLAGS="$(ifconfig awdl0 2>/dev/null | head -n1 | sed -n 's/.*<\(.*\)>.*/\1/p')"
UTUNS="$(ifconfig -l 2>/dev/null | tr ' ' '\n' | grep -E '^(utun|ipsec|ppp|tap|tun)' | tr '\n' ' ')"
UTUN_WITH_V4="$(for i in $UTUNS; do ifconfig "$i" 2>/dev/null | grep -q 'inet ' && printf '%s ' "$i"; done)"

# ---------- 写报告 ----------
w "# Wi-Fi 诊断报告（macOS，只读）"
w ""
w "- 生成时间: $(date '+%Y-%m-%d %H:%M')"
w "- 系统: macOS $(sw_vers -productVersion 2>/dev/null) ($(uname -m))"
if [ "$REDACT" -eq 1 ]; then
  w "- 打码: 已开启（MAC/BSSID、SSID、IPv4 第三段、IPv6、主机名/用户名）。版本号等数字串偶尔会被误打码，不影响诊断。"
else
  w "- 打码: **已关闭（--no-redact）**，报告含真实 SSID / MAC / IP，**请勿直接外发**。"
fi
w "- ⚠️ 分享前请再人工检查一遍，确认没有 SSID、MAC、IP、用户名等个人信息。"
w ""
w "## 摘要"
w ""
w "| 项目 | 值 |"
w "|---|---|"
w "| Wi-Fi 接口 | $WIFI_IF |"
w "| 默认路由接口 | ${DEF_IF:-未知} |"
w "| 网卡型号 | ${CARD_TYPE:-未知} |"
w "| 网卡支持 PHY | ${CARD_PHY:-未知} |"
w "| 网卡支持 6GHz | $HAS_6G |"
w "| 当前 PHY | ${CUR_PHY:-未知} |"
w "| 当前信道 / 频宽 | ${CUR_CH:-未知} |"
w "| Country Code | ${CUR_CC:-未知} |"
w "| 安全 | ${CUR_SEC:-未知} |"
w "| RSSI / 噪声 / SNR | ${RSSI:-?} dBm / ${NOISE:-?} dBm / ${SNR:-?} dB |"
w "| 发送速率 / MCS | ${CUR_RATE:-?} Mbps / ${CUR_MCS:-?} |"
w "| 周边网络数 | ${NB_TOTAL:-0}（同主信道 ${NB_SAME_CH}；160MHz ${NB_160_ALL}，其中主信道在 36-64 的 ${NB_160_LOW}） |"
w "| AWDL (awdl0) | ${AWDL_STATUS:-不存在} |"
w "| 隧道/代理接口(有 IPv4) | ${UTUN_WITH_V4:-无} |"
if [ -n "$GW" ]; then
  w "| 网关 ping (${P_N:-0} 次, ${PING_INTERVAL}s) | 丢包 ${P_LOSS:-NA}% · min/avg/max/stddev ${P_MIN:-NA}/${P_AVG:-NA}/${P_MAX:-NA}/${P_SD:-NA} ms · p50/p95 ${P_P50:-NA}/${P_P95:-NA} ms |"
  w "| 尖峰 (>30ms / >100ms) | ${P_GT30:-0} / ${P_GT100:-0}，出现在 icmp_seq: ${P_SEQS:--} |"
  w "| 1472B 不分片大包 | 丢包 ${B_LOSS:-NA}% · min/avg/max ${B_MIN:-NA}/${B_AVG:-NA}/${B_MAX:-NA} ms |"
fi
w ""
w "### 自动提示（仅供参考，需结合原始数据判断）"
w ""
hint() { w "- $*"; }
[ -n "$CUR_WIDTH" ] && [ "$CUR_WIDTH" = "160MHz" ] && [ "${NB_160_LOW:-0}" -gt 0 ] && hint "当前 160MHz 且周边有 ${NB_160_LOW} 个 160MHz 邻居在 36-64：频谱重叠，可考虑 149 段 80MHz。"
case "$CUR_CH_NUM" in
  52|56|60|64|100|104|108|112|116|120|124|128|132|136|140|144)
    hint "当前信道 $CUR_CH_NUM 属于 DFS 雷达信道，可能因雷达检测被迫跳频/断流。" ;;
esac
if [ "${NB_160_LOW:-0}" -gt 0 ] && [ "$CUR_CH_NUM" != "" ] && [ "$CUR_CH_NUM" -le 64 ] 2>/dev/null; then
  hint "你在 36-64 段，且该段有 160MHz 邻居；若路由器是“自动信道”，它可能为保 160MHz 而避开了更干净的 149 段。"
fi
[ "$CUR_CH_NUM" != "" ] && [ "$CUR_CH_NUM" -le 14 ] 2>/dev/null && hint "当前连在 2.4GHz（信道 ${CUR_CH_NUM}），延迟和抗干扰通常不如 5GHz；如果路由器有 5GHz，优先连 5GHz。"
[ -n "$SNR" ] && [ "$SNR" -lt 25 ] 2>/dev/null && hint "SNR ${SNR} dB 偏低（<25），先解决距离/遮挡/干扰，再谈信道。"
[ "${NB_SAME_CH:-0}" -ge 3 ] && hint "同主信道邻居 ${NB_SAME_CH} 个，存在同频竞争。"
[ "${AWDL_STATUS:-}" = "active" ] && hint "awdl0 处于 active：AirDrop/接力/隔空播放会让网卡周期性离开当前信道（CN 区常为 149），可能造成约 0.5s 一次的规律尖峰。对照上面的尖峰 icmp_seq 是否等间隔。"
[ -n "$UTUN_WITH_V4" ] && hint "存在带 IPv4 的隧道接口（${UTUN_WITH_V4}），VPN/TUN 代理可能影响外网延迟；但网关 ping 只反映无线最后一跳。"
[ -n "$DEF_IF" ] && [ "$DEF_IF" != "$WIFI_IF" ] && hint "默认路由走 $DEF_IF 而不是 ${WIFI_IF}，说明流量被 VPN/TUN 或其它网卡接管。"
if [ -n "${B_LOSS:-}" ] && [ "${B_LOSS}" != "NA" ] && awk -v l="$B_LOSS" 'BEGIN{exit !(l > 0)}'; then
  if [ "${B_LOSS}" = "100.0" ] && [ "${P_LOSS:-}" = "100.0" ]; then
    :
  else
    hint "1472B 不分片大包有丢包（${B_LOSS}%）：可能是 MTU 问题或无线重传严重。"
  fi
fi
if [ "${P_LOSS:-}" = "100.0" ]; then
  hint "网关 ping 100% 丢包：很多校园网/公司网的网关屏蔽 ICMP，这不代表断网。可用 -g 指定一个同网段能 ping 通的设备（如另一台电脑/NAS）作为最后一跳的测量目标。"
fi
w ""

# 机读指标（compare.sh 使用，键名与 Windows 脚本一致）
w "## 指标（机读，供 compare.sh 对比）"
w ""
w '```metrics'
w "metric.os = macos"
w "metric.phy = ${CUR_PHY:-NA}"
w "metric.channel = ${CUR_CH_NUM:-NA}"
w "metric.width = ${CUR_WIDTH:-NA}"
w "metric.rssi_dbm = ${RSSI:-NA}"
w "metric.noise_dbm = ${NOISE:-NA}"
w "metric.snr_db = ${SNR:-NA}"
w "metric.tx_rate_mbps = ${CUR_RATE:-NA}"
w "metric.gw_ping_count = ${P_N:-NA}"
w "metric.gw_loss_pct = ${P_LOSS:-NA}"
w "metric.gw_min_ms = ${P_MIN:-NA}"
w "metric.gw_avg_ms = ${P_AVG:-NA}"
w "metric.gw_max_ms = ${P_MAX:-NA}"
w "metric.gw_stddev_ms = ${P_SD:-NA}"
w "metric.gw_p95_ms = ${P_P95:-NA}"
w "metric.gw_spikes_gt30ms = ${P_GT30:-NA}"
w "metric.big_loss_pct = ${B_LOSS:-NA}"
w "metric.big_avg_ms = ${B_AVG:-NA}"
w "metric.big_max_ms = ${B_MAX:-NA}"
w "metric.neighbors_total = ${NB_TOTAL:-NA}"
w "metric.neighbors_same_channel = ${NB_SAME_CH:-NA}"
w "metric.neighbors_160mhz_36_64 = ${NB_160_LOW:-NA}"
w "metric.awdl = ${AWDL_STATUS:-NA}"
w '```'
w ""

w "## 周边频谱（按主信道/频宽聚合）"
w ""
w "| 信道 (频段, 频宽) | 网络数 | 最强信号 dBm |"
w "|---|---|---|"
awk -F'\t' '$1 != "__TOTAL__" { printf "| %s | %s | %s |\n", $1, $2, $3 }' "$TMP/nb.tsv" >> "$RAW"
w ""

w "## 原始数据"
run "硬件概况" bash -c "system_profiler SPHardwareDataType 2>/dev/null | grep -E 'Model Name|Model Identifier|Chip|Processor Name|Memory'"
{
  printf '\n### Wi-Fi（system_profiler SPAirPortDataType）\n\n```\n'
  cat "$TMP/sp.txt"
  printf '```\n'
} >> "$RAW"
w ""
w "> 网卡最高频宽：system_profiler 不直接给出，需按「网卡型号 / Mac 机型」查官方规格（例如部分机型只支持到 80MHz，此时路由器开 160MHz 对本机无收益）。"
run "AWDL 接口" ifconfig awdl0
run "LLW 接口" ifconfig llw0
if [ -n "$GW" ]; then
  {
    printf '\n### 网关高频 ping\n\n```\n$ ping -c %s -i %s <gateway>\n' "$PING_COUNT" "$PING_INTERVAL"
    cat "$TMP/ping.txt"
    printf '```\n'
    printf '\n### 不分片大包 ping\n\n```\n$ ping -c %s -D -s 1472 -i 0.2 <gateway>\n' "$BIG_COUNT"
    cat "$TMP/big.txt"
    printf '```\n'
  } >> "$RAW"
fi
run "默认路由" route -n get default
run "IPv4 路由表" netstat -rn -f inet
run "隧道 / 代理类接口" bash -c "for i in $UTUNS; do ifconfig \"\$i\" 2>/dev/null; done; true"
run "DNS" bash -c "scutil --dns | sed -n '1,80p'"
run "系统代理设置" scutil --proxy
run "网络服务顺序" networksetup -listnetworkserviceorder

# ---------- 打码 ----------
redact() {
  # 1) SSID：网络名所在行（以冒号结尾、下一行是 PHY Mode）替换为 <SSID-n>
  awk '
    function flush() { if (have) print prev; have = 0 }
    {
      if (have && $0 ~ /PHY Mode:/ && prev ~ /:[ \t]*$/ && prev !~ /Information:|Networks:|Interfaces:/) {
        ind = prev; sub(/[^ \t].*$/, "", ind)
        name = prev; sub(/^[ \t]+/, "", name)
        if (name == "<redacted>:") print prev; else printf "%s<SSID-%d>:\n", ind, ++n
        have = 0
      } else { flush() }
      prev = $0; have = 1
    }
    END { flush() }'
}
redact_common() {
  sed -E \
    -e 's/[0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4}){7}(%[A-Za-z0-9]+)?/<ipv6>/g' \
    -e 's/[0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4})*::([0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4})*)?(%[A-Za-z0-9]+)?/<ipv6>/g' \
    -e 's/([0-9A-Fa-f]{1,2}[:-]){5}[0-9A-Fa-f]{1,2}/xx:xx:xx:xx:xx:xx/g' \
    -e 's/([0-9]{1,3}\.[0-9]{1,3})\.[0-9]{1,3}\.([0-9]{1,3})/\1.x.\2/g' \
    -e 's/(search domain\[[0-9]+\][ \t]*:[ \t]*).*/\1<domain>/' \
    -e 's/^([ \t]*(HTTPS?Proxy|SOCKSProxy|FTPProxy|RTSPProxy|GopherProxy|ProxyAutoConfigURLString)[ \t]*:[ \t]*).*/\1<proxy-host>/' \
  | awk '
    # DNS resolver 的 domain 字段：保留 local / *.arpa，其它（公司/学校域名）打码
    /^[ \t]*domain[ \t]+:/ { v = $0; sub(/^[^:]*:[ \t]*/, "", v)
      if (v != "local" && v !~ /\.arpa$/) { sub(/:[ \t]*.*$/, ": <domain>") } }
    { print }' \
  | awk -v u="${USER:-}" -v h1="$(scutil --get ComputerName 2>/dev/null)" \
        -v h2="$(scutil --get LocalHostName 2>/dev/null)" -v h3="$(hostname -s 2>/dev/null)" '
    function rep(s, from, to,   i, out) {
      if (length(from) < 3) return s
      out = ""
      while ((i = index(s, from)) > 0) { out = out substr(s, 1, i - 1) to; s = substr(s, i + length(from)) }
      return out s
    }
    { $0 = rep($0, h1, "<host>"); $0 = rep($0, h2, "<host>"); $0 = rep($0, h3, "<host>"); $0 = rep($0, u, "<user>"); print }'
}

if [ "$REDACT" -eq 1 ]; then
  redact < "$RAW" | redact_common > "$TMP/final.md"
else
  cp "$RAW" "$TMP/final.md"
fi

if [ -n "$OUT" ]; then
  cp "$TMP/final.md" "$OUT"
  log "报告已写入: $OUT"
else
  cat "$TMP/final.md"
fi
log "完成。分享前请检查是否还有个人信息。"
