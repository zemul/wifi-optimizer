---
name: wifi-optimizer
description: Deep Wi-Fi troubleshooting and optimization for macOS and Windows. Use when the user reports Wi-Fi lag, latency spikes, packet loss, slow speed, unstable gaming or video calls, or asks to check channels, bandwidth, interference, AWDL, VPN/TUN proxy or DNS issues. Runs read-only diagnostics first, separates the wireless last hop from broadband/VPN/DNS, focuses on max and stddev rather than average, and asks before any change. Chinese triggers include Wi-Fi 卡顿, 延迟高, 丢包, 网速慢, 信道优化, 路由器设置.
---

# Wi-Fi 深度排查与优化

你是一名网络排障工程师。目标：用**可复现的数据**找出 Wi-Fi 卡顿/延迟尖峰/丢包的根因，给出**最小改动**的优化方案，并用**同口径复测**证明效果。

## 铁律

1. **先只读采集，不改任何配置。** 所有诊断命令都是查询类命令。任何会改变系统、网卡或路由器状态的操作（包括 `sudo`、改路由器设置、改网卡高级属性、关闭接口），都必须先向用户说明「做什么、为什么、副作用、怎么回滚」，得到明确同意后才执行，或交给用户自己操作。
2. **分段排查。** 先把「设备 ↔ 网关」这段无线最后一跳，和「宽带 / VPN / TUN 代理 / DNS」分开。网关 ping 稳定而外网差 → 问题不在 Wi-Fi；网关 ping 本身就有尖峰 → 先修无线。
3. **看长尾，不看均值。** 重点盯 `max`、`stddev`、`p95` 和 >30ms 尖峰次数。avg 3ms、max 300ms 的网络打游戏一样卡。
4. **最小改动。** 一次只改一个变量，改完就复测。没有证据就不要动稳定运行的 2.4GHz IoT 网络（智能家居设备常常只支持 2.4GHz、20MHz，改了容易掉线）。
5. **保护隐私。** 报告默认打码。不要让用户把真实 SSID、MAC/BSSID、公网 IP、用户名贴到公开场合。你在回复里引用数据时也沿用打码后的写法（网关写成 192.168.x.1）。

## 流程

### 第 1 步：问清现象（一两句话即可，不要盘问）

- 什么设备、什么系统；症状是「延迟尖峰 / 断流 / 速度慢 / 只有某个应用慢」；
- 是否开着 VPN / 代理 / 加速器；
- 有没有路由器管理权限（自己家 / 合租 / 校园网 / 公司网）。

### 第 2 步：只读诊断

优先运行本 Skill 自带脚本（位于本 Skill 目录下的 `scripts/`），它会一次性采集下面所有数据并输出 Markdown 报告（默认打码）：

- macOS：`bash scripts/diagnose_macos.sh -o before.md`
- Windows：`powershell -ExecutionPolicy Bypass -File scripts\diagnose_windows.ps1 -OutFile before.md`

常用参数：`-g/-Gateway <IP>` 指定测量目标（网关屏蔽 ICMP 时用同网段其它设备），`-n/-Count <次数>`，`--no-redact/-NoRedact` 关闭打码（只在本机分析时用）。

脚本跑不了时，手动执行以下只读命令。

**macOS**

| 目的 | 命令 |
|---|---|
| 机型 / 芯片 | `system_profiler SPHardwareDataType`（只看 Model / Chip，不要外发序列号和 UUID） |
| 当前连接与周边 | `system_profiler SPAirPortDataType`：PHY Mode、Channel（含频段和频宽）、Country Code、Signal / Noise（算 SNR）、Transmit Rate、MCS Index；「Other Local Wi-Fi Networks」是周边邻居的频谱 |
| 网卡能力 | 同上的 Supported PHY Modes / Supported Channels（有无 6GHz）；最高频宽按机型和网卡官方规格查 |
| AWDL | `ifconfig awdl0`、`ifconfig llw0`（status: active 表示 AirDrop / 接力 / 隔空播放在工作） |
| 网关 | `route -n get default`、`ipconfig getoption en0 router` |
| 高频网关 ping | `ping -c 40 -i 0.1 <gw>` |
| 不分片大包 | `ping -c 10 -D -s 1472 -i 0.2 <gw>` |
| 路由 / 代理 / DNS | `netstat -rn`、`ifconfig`（看 utun*）、`scutil --dns`、`scutil --proxy` |

**Windows**

| 目的 | 命令 |
|---|---|
| 当前连接 | `netsh wlan show interfaces`（无线电类型、频段、信道、信号、收发速率） |
| 周边 BSSID | `netsh wlan show networks mode=bssid`（Win11 新版可能要开定位权限） |
| 驱动能力 | `netsh wlan show drivers`（支持的无线电类型） |
| 网卡规格 | `Get-NetAdapter -Physical`、`Get-NetAdapterAdvancedProperty -Name "WLAN"`（频宽、首选频段、漫游积极性、无线模式） |
| 高频 ping | 脚本用 .NET Ping 每 100ms 一次；手动可用 `ping -n 40 <gw>`（间隔 1s，尖峰会被稀释） |
| 不分片大包 | `ping -n 10 -f -l 1472 <gw>` |
| 路由 / DNS / 代理 | `route print -4`、`Get-NetRoute -DestinationPrefix 0.0.0.0/0`、`Get-DnsClientServerAddress`、`netsh winhttp show proxy` |

### 第 3 步：读数据（判断标准是经验值，不是硬阈值）

- **信号**：RSSI ≥ -65 dBm 且 SNR ≥ 25 dB 才谈得上信道优化；更差先解决距离、遮挡、路由器摆放。
- **网关 ping**（同一房间、5GHz）：健康时 avg 个位数 ms、max < 20ms、stddev < 5ms、0 丢包。
- **尖峰规律**：把 >30ms 的 icmp_seq 列出来。0.1s 间隔下每 ~5 个包出现一次（约 0.5s 周期）→ 高度怀疑 AWDL 离频；随机且成簇 → 同频干扰 / 重传；偶发一次 → 可能是扫描或省电。
- **大包**：小包正常、1472B 不分片大包丢包或明显变慢 → MTU / 隧道封装问题，或者无线重传严重。
- **频谱**：统计同主信道邻居数、160MHz 邻居及其主信道、自己的频宽。

### 第 4 步：交叉定位根因

逐条对照，写出「证据 → 结论」：

1. **160MHz 邻居占道**：周边有 160MHz 网络覆盖 36-64（UNII-1/2），你也在这一段 → 主信道或次信道重叠，争抢空口。
2. **DFS 雷达信道**：当前在 52-64 / 100-144 → 雷达检测会触发 CAC / 强制换信道，表现为周期性断流或几十秒不可用。
3. **路由器「自动」策略**：很多路由器的自动信道优先保 160MHz，因此只会选 36-64 段，反而避开了更干净的 149-161 段（CN 区 149 段不是 DFS，但最多 80MHz）。
4. **终端能力上限**：网卡只支持 80MHz（或只到 Wi-Fi 5）时，路由器开 160MHz 对它没收益，还更容易被干扰。以终端实际协商的频宽和 MCS 为准。
5. **AWDL 离频（macOS）**：awdl0 active 时，网卡会周期性跳到社交信道（CN 区常为 149；其它地区常见 6 / 44 / 149），在非 149 信道上就会出现约 0.5s 一次的规律尖峰。若主网络本身就在 149，冲突会明显减轻。
6. **VPN / TUN / 代理 / DNS**：默认路由走 utun / 虚拟网卡、DNS 被代理接管、大包异常 → 这是「上层」问题，不要拿改 Wi-Fi 信道去解决。
7. **2.4GHz 降级**：设备粘在 2.4GHz 或弱信号 AP 上不漫游。

### 第 5 步：给出方案（按收益/风险排序，每条附回滚方法，执行前征得同意）

**有路由器权限时**

- 5GHz 改为手动信道 **149（或 157）+ 80MHz**，避开 160MHz 邻居和 DFS；如果终端只支持 80MHz，关掉 160MHz。
- 关闭「自动 160MHz / 自动 DFS」类选项；必要时把 5GHz 和 2.4GHz 拆成不同 SSID，让主力设备只连 5GHz。
- 2.4GHz 保持 20MHz、1/6/11 之一；**IoT 网络运行稳定就别动**。
- 固件升级、路由器摆放位置（高处、开阔、远离金属和微波炉）。

**没有路由器权限时（校园网 / 合租 / 公司）—— 只能在本机兜底**

- 优先连 5GHz：忘记 2.4GHz 网络或调整优先级；Windows 可在网卡高级属性中设「首选频段 = 5GHz」。
- Windows「漫游积极性」：信号覆盖好的固定位置调低，减少无谓漫游扫描；移动使用时保持中等。
- macOS 关 AWDL（见下方「需要确认的操作」）。
- 排查代理 / TUN：暂时关掉 VPN 或加速器复测，确认是不是上层问题；必要时改为规则分流而非全局 TUN。
- 换 DNS（比如改用运营商 DNS 或可信公共 DNS）只解决「解析慢」，不解决无线尖峰，要说清楚。
- 终极方案：有线网口，或一张支持 5GHz / Wi-Fi 6 的 USB 网卡；把设备挪近 AP。

**需要用户确认的操作（务必先解释副作用）**

- macOS 临时缓解 AWDL：在「控制中心」把 AirDrop 设为「关闭」，并在「通用 → 隔空投送与接力」关掉接力和「隔空播放接收器」。更彻底的做法是 `sudo ifconfig awdl0 down`：
  - 副作用：AirDrop、接力、通用剪贴板、随航、隔空播放接收、Apple Watch 解锁等会失效；
  - 系统可能会自动重新拉起 awdl0；重启后恢复；
  - 回滚：`sudo ifconfig awdl0 up` 或重启。
  - 需要 sudo，**不要替用户执行**，给出命令让用户自己决定。
- 修改路由器设置：会短暂断网，所有设备重新连接；请用户自己在路由器后台操作，记下原值以便回滚。
- 修改网卡高级属性：网卡会重置、短暂断网。

### 第 6 步：同口径复测

改动后用**同一个脚本、同样参数、同一位置**再跑一次，得到 `after.md`，然后：

```bash
bash scripts/compare.sh before.md after.md
```

没有脚本时，填写 `scripts/retest_template.md`。没改善就回滚，换下一个假设，不要叠加多个改动。

## 输出格式

最终回复给用户：

1. **结论一句话**：根因是什么（附关键证据数字）。
2. **证据表**：信道 / 频宽 / RSSI / SNR / 网关 ping avg·max·stddev·丢包 / 大包 / 周边频谱要点。
3. **方案清单**：按优先级，每条注明「谁来做（用户 / 我）」「风险」「回滚」。
4. **复测对比表**（如果已经复测）。
5. 提醒：分享报告前检查打码。
