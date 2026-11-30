#!/usr/bin/env bash
# compare.sh - 对比两份诊断报告（优化前 / 优化后）的机读指标，输出 Markdown 表格
#
# 用法:
#   bash compare.sh before.md after.md [> compare.md]
#
# 两份报告需由 diagnose_macos.sh 或 diagnose_windows.ps1 生成（含 "metric.xxx = 值" 行）。
# 为保证同口径：同一台设备、同一位置、同样的 ping 次数与间隔、相近的时段。
set -eu

if [ $# -ne 2 ] || [ ! -f "$1" ] || [ ! -f "$2" ]; then
  sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
fi

# Windows 生成的报告可能是 CRLF 换行，先统一清洗
clean() { tr -d '\r' < "$1" | grep -E '^metric\.[A-Za-z0-9_]+ = ' || true; }

clean "$1" > "${TMPDIR:-/tmp}/.wifi_cmp_a.$$"
clean "$2" > "${TMPDIR:-/tmp}/.wifi_cmp_b.$$"
trap 'rm -f "${TMPDIR:-/tmp}/.wifi_cmp_a.$$" "${TMPDIR:-/tmp}/.wifi_cmp_b.$$"' EXIT

echo "| 指标 | 优化前 | 优化后 | 变化 | |"
echo "|---|---|---|---|---|"
awk '
  FNR == 1 { file++ }
  {
    key = $1; sub(/^metric\./, "", key)
    val = $0; sub(/^[^=]*= /, "", val)
    if (file == 1) { a[key] = val; order[++n] = key }
    else { b[key] = val; if (!(key in a)) order[++n] = key }
  }
  function isnum(x) { return x ~ /^-?[0-9]+(\.[0-9]+)?$/ }
  END {
    # 越低越好 / 越高越好
    split("gw_loss_pct gw_min_ms gw_avg_ms gw_max_ms gw_stddev_ms gw_p95_ms gw_spikes_gt30ms big_loss_pct big_avg_ms big_max_ms neighbors_same_channel neighbors_160mhz_36_64", lo, " ")
    split("rssi_dbm snr_db tx_rate_mbps signal_pct", hi, " ")
    for (i in lo) low[lo[i]] = 1
    for (i in hi) high[hi[i]] = 1
    for (i = 1; i <= n; i++) {
      k = order[i]; x = (k in a) ? a[k] : "-"; y = (k in b) ? b[k] : "-"
      d = ""; mark = ""
      if (k == "channel" || k == "os") { if (x != y) d = "变更" }
      else if (isnum(x) && isnum(y)) {
        diff = y - x; d = sprintf("%+.3g", diff)
        if (x + 0 != 0 && (k ~ /_ms$/)) d = d sprintf(" (%+.0f%%)", diff / x * 100)
        if ((k in low && diff < 0) || (k in high && diff > 0)) mark = "✅"
        else if ((k in low && diff > 0) || (k in high && diff < 0)) mark = "⚠️"
      } else if (x != y) { d = "变更" }
      printf "| %s | %s | %s | %s | %s |\n", k, x, y, d, mark
    }
  }' "${TMPDIR:-/tmp}/.wifi_cmp_a.$$" "${TMPDIR:-/tmp}/.wifi_cmp_b.$$"
echo
echo "> 重点看 gw_max_ms、gw_stddev_ms、gw_spikes_gt30ms（长尾），而不是 gw_avg_ms。"
