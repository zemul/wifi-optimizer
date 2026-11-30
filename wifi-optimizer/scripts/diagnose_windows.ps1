<#
.SYNOPSIS
  diagnose_windows.ps1 - read-only Wi-Fi diagnostics for Windows (wifi-optimizer skill)

.DESCRIPTION
  只读：只调用查询类命令（netsh wlan show / Get-NetAdapter / Get-NetRoute /
  Get-DnsClientServerAddress / ping 等），不修改任何系统或路由器配置，不需要管理员权限。
  默认对 SSID、MAC/BSSID、IPv4 第三段、IPv6、主机名/用户名、代理地址打码。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\diagnose_windows.ps1 -OutFile report.md

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\diagnose_windows.ps1 -Gateway 192.168.x.1 -Count 60
#>
[CmdletBinding()]
param(
  [string]$OutFile = "",
  [string]$Gateway = "",
  [int]$Count = 40,
  [switch]$NoRedact
)

$ErrorActionPreference = 'Continue'
$lines = New-Object System.Collections.Generic.List[string]
function W([string]$s = '') { $lines.Add($s) }
function Log([string]$s) { Write-Host "[wifi-optimizer] $s" -ForegroundColor Cyan }

function Run-Block([string]$title, [string]$display, [scriptblock]$cmd) {
  W ''; W "### $title"; W ''; W '```'; W "> $display"
  try { $out = (& $cmd 2>&1 | Out-String -Width 220) } catch { $out = "ERROR: $($_.Exception.Message)" }
  W $out.TrimEnd(); W '```'
}

# 从 netsh 文本中按（英文/中文）字段名取值
function Get-Field([string]$text, [string[]]$names) {
  foreach ($n in $names) {
    $m = [regex]::Match($text, "(?m)^\s*" + [regex]::Escape($n) + "\s*:\s*(.+?)\s*$")
    if ($m.Success) { return $m.Groups[1].Value }
  }
  return $null
}

function Get-PingStats([double[]]$rtts, [int]$sent) {
  $n = $rtts.Count
  $r = [ordered]@{ n = $n; loss = 'NA'; min = 'NA'; avg = 'NA'; max = 'NA'; sd = 'NA'; p50 = 'NA'; p95 = 'NA'; gt30 = 'NA'; gt100 = 'NA' }
  if ($sent -gt 0) { $r.loss = '{0:N1}' -f ((($sent - $n) / $sent) * 100) }
  if ($n -eq 0) { return $r }
  $s = $rtts | Sort-Object
  $avg = ($s | Measure-Object -Average).Average
  $var = 0.0; foreach ($v in $s) { $var += ($v - $avg) * ($v - $avg) }; $var = $var / $n
  $r.min = '{0:N3}' -f $s[0]; $r.avg = '{0:N3}' -f $avg; $r.max = '{0:N3}' -f $s[$n - 1]
  $r.sd = '{0:N3}' -f [math]::Sqrt($var)
  $r.p50 = '{0:N3}' -f $s[[int][math]::Floor(($n - 1) * 0.50)]
  $r.p95 = '{0:N3}' -f $s[[int][math]::Floor(($n - 1) * 0.95)]
  $r.gt30 = @($s | Where-Object { $_ -gt 30 }).Count
  $r.gt100 = @($s | Where-Object { $_ -gt 100 }).Count
  return $r
}

# 用 .NET Ping 做 100ms 间隔的高频 ping（Windows ping.exe 无法设置发送间隔）
function Invoke-FastPing([string]$target, [int]$count, [int]$size, [bool]$df, [int]$intervalMs) {
  $p = New-Object System.Net.NetworkInformation.Ping
  $opt = New-Object System.Net.NetworkInformation.PingOptions(64, $df)
  $buf = New-Object byte[] $size
  $rtts = New-Object System.Collections.Generic.List[double]
  $log = New-Object System.Collections.Generic.List[string]
  $spikes = New-Object System.Collections.Generic.List[string]
  for ($i = 0; $i -lt $count; $i++) {
    try { $r = $p.Send($target, 1000, $buf, $opt) } catch { $r = $null }
    if ($r -and $r.Status -eq 'Success') {
      $rtts.Add([double]$r.RoundtripTime)
      $log.Add("seq=$i bytes=$size time=$($r.RoundtripTime) ms")
      if ($r.RoundtripTime -gt 30) { $spikes.Add("$i") }
    } else {
      $st = if ($r) { $r.Status } else { 'Error' }
      $log.Add("seq=$i $st")
    }
    Start-Sleep -Milliseconds $intervalMs
  }
  return @{ rtts = $rtts.ToArray(); log = $log; spikes = ($spikes -join ',') }
}

# ---------- 采集 ----------
Log '采集 netsh wlan 信息...'
$ifText  = (netsh wlan show interfaces | Out-String)
$nbText  = (netsh wlan show networks mode=bssid | Out-String)
$drvText = (netsh wlan show drivers | Out-String)

$wifi = $null
try {
  $wifi = Get-NetAdapter -Physical -ErrorAction Stop |
    Where-Object { $_.NdisPhysicalMedium -eq 9 -or $_.InterfaceDescription -match 'Wi-?Fi|Wireless|WLAN|802\.11' } |
    Sort-Object @{ Expression = { $_.Status -ne 'Up' } } | Select-Object -First 1
} catch { }

$defRoute = $null
try {
  $defRoute = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
    Sort-Object @{ Expression = { $_.RouteMetric + $_.InterfaceMetric } } | Select-Object -First 1
} catch { }
$defIf = if ($defRoute) { $defRoute.InterfaceAlias } else { '未知' }

if (-not $Gateway -and $wifi) {
  try {
    $wr = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -InterfaceIndex $wifi.ifIndex -ErrorAction Stop | Select-Object -First 1
    if ($wr) { $Gateway = $wr.NextHop }
  } catch { }
}
if (-not $Gateway -and $defRoute) { $Gateway = $defRoute.NextHop }
if ($Gateway -eq '0.0.0.0') { $Gateway = '' }

$curSsid  = Get-Field $ifText @('SSID')
$curRadio = Get-Field $ifText @('Radio type', '无线电类型')
$curBand  = Get-Field $ifText @('Band', '波段', '频带')
$curCh    = Get-Field $ifText @('Channel', '信道', '通道')
$curSig   = Get-Field $ifText @('Signal', '信号')
$curRssi  = Get-Field $ifText @('Rssi', 'RSSI')
$curRx    = Get-Field $ifText @('Receive rate (Mbps)', '接收速率(Mbps)', '接收速率 (Mbps)')
$curTx    = Get-Field $ifText @('Transmit rate (Mbps)', '传输速率 (Mbps)', '传输速率(Mbps)', '发送速率 (Mbps)')
$curAuth  = Get-Field $ifText @('Authentication', '身份验证')
$drvRadio = Get-Field $drvText @('Radio types supported', '支持的无线电类型')

$adv = @()
if ($wifi) { try { $adv = @(Get-NetAdapterAdvancedProperty -Name $wifi.Name -ErrorAction Stop) } catch { } }
function Adv([string]$pattern) {
  $hit = $adv | Where-Object { $_.DisplayName -match $pattern } | Select-Object -First 1
  if ($hit) { return "$($hit.DisplayName) = $($hit.DisplayValue)" } else { return $null }
}
$advWidth5 = Adv 'Channel Width.*5|5\s*GHz.*(Width|带宽|频宽)|频道宽度.*5|信道宽度.*5'
$advBand   = Adv 'Preferred Band|首选频段|首选频带'
$advRoam   = Adv 'Roaming Aggressiveness|漫游主动性|漫游敏感度|漫游攻击性'
$advMode   = Adv 'Wireless Mode|无线模式|802\.11.*Mode'

# 周边 BSSID 按信道聚合
$nb = @{}
$curSigPct = $null
foreach ($ln in ($nbText -split "`r?`n")) {
  if ($ln -match '^\s*(Signal|信号)\s*:\s*(\d+)%') { $curSigPct = [int]$Matches[2] }
  elseif ($ln -match '^\s*(Channel|信道|通道)\s*:\s*(\d+)') {
    $ch = [int]$Matches[2]
    if (-not $nb.ContainsKey($ch)) { $nb[$ch] = @{ n = 0; best = 0 } }
    $nb[$ch].n++
    if ($curSigPct -ne $null -and $curSigPct -gt $nb[$ch].best) { $nb[$ch].best = $curSigPct }
    $curSigPct = $null
  }
}
$nbTotal = 0; foreach ($k in $nb.Keys) { $nbTotal += $nb[$k].n }
$curChNum = if ($curCh -match '^(\d+)') { [int]$Matches[1] } else { $null }
$nbSame = if ($curChNum -ne $null -and $nb.ContainsKey($curChNum)) { [math]::Max(0, $nb[$curChNum].n - 1) } else { 0 }

$tun = @()
try {
  $tun = @(Get-NetAdapter -ErrorAction Stop | Where-Object {
      $_.InterfaceDescription -match 'TAP|TUN|Wintun|WireGuard|VPN|Clash|Mihomo|sing-box|Tailscale|ZeroTier|OpenVPN|Hyper-V|Virtual' -or
      $_.Name -match 'TAP|TUN|WireGuard|VPN|Clash|Tailscale|ZeroTier' } | Where-Object { $_.Status -eq 'Up' })
} catch { }

# ---------- Ping ----------
$P = $null; $B = $null; $pingRaw = $null; $bigRaw = $null; $bigCmd = $null
if ($Gateway) {
  Log "高频网关 ping：$Count 次，间隔 100ms ..."
  $pingRaw = Invoke-FastPing $Gateway $Count 32 $false 100
  $P = Get-PingStats $pingRaw.rtts $Count
  Log '不分片大包 ping：1472 字节 x 10 ...'
  $bigRaw = Invoke-FastPing $Gateway 10 1472 $true 200
  $B = Get-PingStats $bigRaw.rtts 10
  $bigCmd = (ping -n 10 -f -l 1472 $Gateway 2>&1 | Out-String)
} else {
  Log '未找到网关，跳过 ping（可用 -Gateway 指定）'
}

# ---------- 报告 ----------
W '# Wi-Fi 诊断报告（Windows，只读）'
W ''
W "- 生成时间: $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
$os = $null; try { $os = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop) } catch { }
W "- 系统: $(if ($os) { "$($os.Caption) $($os.Version)" } else { [Environment]::OSVersion.VersionString })"
if ($NoRedact) {
  W '- 打码: **已关闭（-NoRedact）**，报告含真实 SSID / MAC / IP，**请勿直接外发**。'
} else {
  W '- 打码: 已开启（SSID、MAC/BSSID、IPv4 第三段、IPv6、主机名/用户名、代理地址、DNS 后缀）。'
}
W '- ⚠️ 分享前请再人工检查一遍，确认没有 SSID、MAC、IP、用户名等个人信息。'
W '- 说明: Windows 的 .NET Ping 计时精度为 1ms；netsh 在 Windows 11 新版本上可能需要开启「定位」权限才能列出周边网络。'
W ''
W '## 摘要'
W ''
W '| 项目 | 值 |'
W '|---|---|'
W "| Wi-Fi 网卡 | $(if ($wifi) { "$($wifi.Name) / $($wifi.InterfaceDescription) / $($wifi.LinkSpeed)" } else { '未找到' }) |"
W "| 默认路由接口 | $defIf |"
W "| 驱动支持的无线电类型 | $drvRadio |"
W "| 当前无线电类型 | $curRadio |"
W "| 当前频段 / 信道 | $curBand / $curCh |"
W "| 信号 / RSSI | $curSig / $curRssi |"
W "| 接收 / 发送速率 | $curRx / $curTx Mbps |"
W "| 认证 | $curAuth |"
W "| 网卡高级属性 | $((@($advMode, $advWidth5, $advBand, $advRoam) | Where-Object { $_ }) -join '；') |"
W "| 周边 BSSID 数 | $nbTotal（与当前同信道的其它 BSSID $nbSame） |"
W "| 隧道/虚拟网卡(Up) | $(if ($tun.Count) { ($tun | ForEach-Object { $_.Name }) -join ', ' } else { '无' }) |"
if ($P) {
  W "| 网关 ping ($($P.n)/$Count, 100ms) | 丢包 $($P.loss)% · min/avg/max/stddev $($P.min)/$($P.avg)/$($P.max)/$($P.sd) ms · p50/p95 $($P.p50)/$($P.p95) ms |"
  W "| 尖峰 (>30ms / >100ms) | $($P.gt30) / $($P.gt100)，出现在 seq: $(if ($pingRaw.spikes) { $pingRaw.spikes } else { '-' }) |"
  W "| 1472B 不分片大包 | 丢包 $($B.loss)% · min/avg/max $($B.min)/$($B.avg)/$($B.max) ms |"
}
W ''
W '### 自动提示（仅供参考，需结合原始数据判断）'
W ''
if ($curChNum -ne $null -and $curChNum -le 14) { W "- 当前连在 2.4GHz（信道 $curChNum），如路由器有 5GHz，优先连 5GHz。" }
if ($curChNum -ne $null -and (@(52,56,60,64,100,104,108,112,116,120,124,128,132,136,140,144) -contains $curChNum)) { W "- 信道 $curChNum 是 DFS 雷达信道，可能因雷达检测跳频/断流。" }
if ($nbSame -ge 3) { W "- 同信道还有 $nbSame 个 BSSID，存在同频竞争。" }
if ($tun.Count) { W '- 有处于 Up 状态的 VPN/TUN/虚拟网卡，可能影响外网延迟；网关 ping 只反映无线最后一跳。' }
if ($defRoute -and $wifi -and $defRoute.InterfaceIndex -ne $wifi.ifIndex) { W "- 默认路由走 $defIf 而不是 Wi-Fi 网卡，流量被 VPN/TUN 或其它网卡接管。" }
if ($P -and $P.loss -eq '100.0') { W '- 网关 ping 100% 丢包：校园网/公司网网关常屏蔽 ICMP，不代表断网。可用 -Gateway 指定同网段能 ping 通的设备。' }
elseif ($B -and $B.loss -ne 'NA' -and [double]$B.loss -gt 0) { W "- 1472B 不分片大包丢包 $($B.loss)%：可能是 MTU 问题或无线重传严重。" }
W ''
W '## 指标（机读，供 compare.sh 对比）'
W ''
W '```metrics'
W 'metric.os = windows'
W "metric.phy = $(if ($curRadio) { $curRadio } else { 'NA' })"
W "metric.channel = $(if ($curChNum -ne $null) { $curChNum } else { 'NA' })"
W 'metric.width = NA'
W "metric.signal_pct = $(if ($curSig) { $curSig -replace '%','' } else { 'NA' })"
W "metric.rssi_dbm = $(if ($curRssi) { $curRssi } else { 'NA' })"
W "metric.tx_rate_mbps = $(if ($curTx) { $curTx } else { 'NA' })"
if ($P) {
  W "metric.gw_ping_count = $($P.n)"
  W "metric.gw_loss_pct = $($P.loss)"
  W "metric.gw_min_ms = $($P.min)"
  W "metric.gw_avg_ms = $($P.avg)"
  W "metric.gw_max_ms = $($P.max)"
  W "metric.gw_stddev_ms = $($P.sd)"
  W "metric.gw_p95_ms = $($P.p95)"
  W "metric.gw_spikes_gt30ms = $($P.gt30)"
  W "metric.big_loss_pct = $($B.loss)"
  W "metric.big_avg_ms = $($B.avg)"
  W "metric.big_max_ms = $($B.max)"
}
W "metric.neighbors_total = $nbTotal"
W "metric.neighbors_same_channel = $nbSame"
W '```'
W ''
W '## 周边频谱（按信道聚合）'
W ''
W '| 信道 | BSSID 数 | 最强信号 % |'
W '|---|---|---|'
foreach ($k in ($nb.Keys | Sort-Object)) { W "| $k | $($nb[$k].n) | $($nb[$k].best) |" }
W ''
W '## 原始数据'
W ''; W '### netsh wlan show interfaces'; W ''; W '```'; W $ifText.TrimEnd(); W '```'
W ''; W '### netsh wlan show networks mode=bssid'; W ''; W '```'; W $nbText.TrimEnd(); W '```'
W ''; W '### netsh wlan show drivers'; W ''; W '```'; W $drvText.TrimEnd(); W '```'
Run-Block '物理网卡' 'Get-NetAdapter -Physical' { Get-NetAdapter -Physical | Format-Table Name, InterfaceDescription, Status, LinkSpeed, MediaType, DriverVersion -AutoSize }
if ($wifi) {
  Run-Block 'Wi-Fi 网卡高级属性（看频宽/首选频段/漫游积极性）' 'Get-NetAdapterAdvancedProperty -Name <Wi-Fi>' { $adv | Format-Table DisplayName, DisplayValue -AutoSize }
}
W '> 网卡最高频宽：以网卡型号的官方规格为准（例如只支持 80MHz 的网卡，路由器开 160MHz 对本机无收益）。'
if ($pingRaw) {
  W ''; W '### 网关高频 ping（.NET Ping, 32B, 100ms 间隔）'; W ''; W '```'; $pingRaw.log | ForEach-Object { W $_ }; W '```'
  W ''; W '### 不分片大包 ping'; W ''; W '```'; W '> ping -n 10 -f -l 1472 <gateway>'; W $bigCmd.TrimEnd(); W '```'
}
Run-Block '默认路由' "Get-NetRoute -DestinationPrefix 0.0.0.0/0" { Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Format-Table InterfaceAlias, NextHop, RouteMetric, InterfaceMetric -AutoSize }
Run-Block 'IPv4 路由表' 'route print -4' { route print -4 }
Run-Block '所有网卡（含虚拟/TUN）' 'Get-NetAdapter' { Get-NetAdapter | Format-Table Name, InterfaceDescription, Status, LinkSpeed -AutoSize }
Run-Block 'DNS 服务器' 'Get-DnsClientServerAddress -AddressFamily IPv4' { Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.ServerAddresses } | Format-Table InterfaceAlias, ServerAddresses -AutoSize }
Run-Block 'WinHTTP 代理' 'netsh winhttp show proxy' { netsh winhttp show proxy }
Run-Block '用户代理设置' 'HKCU Internet Settings' {
  $is = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
  "ProxyEnable   : $($is.ProxyEnable)"
  "ProxyServer   : $(if ($is.ProxyServer) { $is.ProxyServer } else { '' })"
  "AutoConfigURL : $(if ($is.AutoConfigURL) { $is.AutoConfigURL } else { '' })"
}

$report = ($lines -join "`r`n")

# ---------- 打码 ----------
if (-not $NoRedact) {
  $ssidMap = @{}
  $report = [regex]::Replace($report, '(?m)^(\s*(?:SSID(?: \d+)?|Profile|配置文件)\s*:\s*)(\S.*?)\s*$', {
      param($m)
      $name = $m.Groups[2].Value
      if (-not $ssidMap.ContainsKey($name)) { $ssidMap[$name] = "<SSID-$($ssidMap.Count + 1)>" }
      return $m.Groups[1].Value + $ssidMap[$name]
    })
  foreach ($name in $ssidMap.Keys) {
    if ($name.Length -ge 4) { $report = $report.Replace($name, $ssidMap[$name]) }
  }
  $report = [regex]::Replace($report, '(?i)\b(?:[0-9a-f]{1,4}:){7}[0-9a-f]{1,4}(?:%\d+)?\b', '<ipv6>')
  $report = [regex]::Replace($report, '(?i)(?<![\w:])(?:[0-9a-f]{1,4}(?::[0-9a-f]{1,4})*)?::(?:[0-9a-f]{1,4}(?::[0-9a-f]{1,4})*)?(?:%\d+)?(?![\w:])', '<ipv6>')
  $report = [regex]::Replace($report, '\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', 'xx-xx-xx-xx-xx-xx')
  $report = [regex]::Replace($report, '\b(\d{1,3}\.\d{1,3})\.\d{1,3}\.(\d{1,3})\b', '$1.x.$2')
  $report = [regex]::Replace($report, '(?m)^((?:ProxyServer|AutoConfigURL)\s*:\s*)\S.*$', '$1<proxy>')
  $report = [regex]::Replace($report, '(?mi)^(\s*(?:Proxy Server\(s\)|代理服务器)\s*:\s*)\S.*$', '$1<proxy>')
  foreach ($s in @($env:COMPUTERNAME, $env:USERNAME, $env:USERDOMAIN, $env:USERDNSDOMAIN)) {
    if ($s -and $s.Length -ge 3) { $report = [regex]::Replace($report, [regex]::Escape($s), '<redacted>', 'IgnoreCase') }
  }
}

if ($OutFile) {
  $report | Out-File -FilePath $OutFile -Encoding utf8
  Log "报告已写入: $OutFile"
} else {
  $report
}
Log '完成。分享前请检查是否还有个人信息。'
