# wifi-optimizer · Wi-Fi 深度排查与优化 Skill

让 AI 助手（Claude Code / Codex / OpenClaw / WorkBuddy 等）像网络工程师一样排查 Wi-Fi：**先只读采集数据，再定位根因，最后用最小改动优化，并用同口径复测证明效果。**

适用症状：打游戏/视频会议时延迟忽高忽低、远程桌面卡顿、Wi-Fi 信号满格但网速慢、偶尔断流、不知道路由器信道和频宽该怎么设。

## 能做什么

- **一键只读诊断**（macOS / Windows），输出一份 Markdown 报告，默认把 SSID、MAC/BSSID、IP、主机名打码。
- **分段排查**：先测「设备 ↔ 网关」这一段无线最后一跳，再看宽带、VPN/TUN 代理、DNS，不混在一起猜。
- **看长尾**：重点看网关 ping 的 max、stddev、p95 和尖峰次数，而不是平均值。
- **交叉定位常见根因**：周边 160MHz 邻居占用 36-64 信道、DFS 雷达信道、路由器「自动」模式为保 160MHz 避开了干净的 149 信道、终端网卡只支持 80MHz、macOS AWDL 离频带来约 0.5s 一次的周期尖峰、VPN/TUN 接管路由等。
- **没有路由器权限也能优化**（校园网、合租、公司）：给出本机能做的兜底方案。
- **复测对比**：`compare.sh` 自动生成优化前后对比表。

## 效果示例

> ⚠️ 以下是**示意数据**，用于说明报告的读法，不是真实测量结果。你的网络会不一样。

场景：MacBook，5GHz，路由器「自动信道」选了 52 信道 160MHz，周边有 3 个 160MHz 邻居；网卡最高只支持 80MHz；AirDrop 开着。改为手动 149 信道 + 80MHz，并临时关闭 AirDrop 后复测（网关 192.168.x.1，`ping -c 40 -i 0.1`）：

| 指标 | 优化前（示例） | 优化后（示例） |
|---|---|---|
| 信道 / 频宽 | 52 (DFS) / 160MHz | 149 / 80MHz |
| 网关 ping avg | 11.4 ms | 3.1 ms |
| 网关 ping max | 212.4 ms | 9.6 ms |
| 网关 ping stddev | 33.9 ms | 1.4 ms |
| >30ms 尖峰次数 | 4 / 40 | 0 / 40 |
| 丢包 | 2.5% | 0% |
| 1472B 不分片大包 | 丢包 10%，max 180 ms | 丢包 0%，max 11 ms |

优化前 avg 11ms 看起来还能接受，但 max 212ms、stddev 34ms 才是「卡」的来源；优化后长尾基本消失。

## 超短版 Prompt（可直接转发）

不想安装 Skill 的话，把下面这段发给任意能执行命令的 AI 助手即可：

```text
当网络工程师，帮我排查并优化 Wi-Fi。规则：先只读采集，未经同意不改配置。1. 查网卡型号、当前信道、频宽、PHY、国家码、RSSI、SNR、速率和周边信道占用；Mac 再看 awdl0。2. 对网关做 40 次 0.1 秒间隔 ping 和 1472 字节不分片 ping，看 max、stddev 和尖峰规律，不看均值。3. 查路由、VPN/TUN 和 DNS，把无线最后一跳和宽带问题分开。4. 对照 160MHz 邻居占道、DFS 信道、路由器自动选道、网卡频宽上限、AWDL 离频找根因。5. 给最小改动方案和回滚方法，我确认后再改，改完同法复测出对比表。SSID、MAC、IP 要打码。
```

## 仓库结构

```
wifi-optimizer/                  ← Skill 本体（复制这个文件夹即可）
├── SKILL.md                     ← Skill 说明与完整排查流程
└── scripts/
    ├── diagnose_macos.sh        ← macOS 只读诊断，输出 Markdown 报告
    ├── diagnose_windows.ps1     ← Windows 只读诊断，输出 Markdown 报告
    ├── compare.sh               ← 对比两份报告，生成优化前后表格
    └── retest_template.md       ← 手工填写的同口径复测表
scripts/package_workbuddy.sh     ← 打包 dist/wifi-optimizer.zip（给 WorkBuddy 等导入）
```

## 安装与使用

先拿到代码：

```bash
git clone https://github.com/zemul/wifi-optimizer.git
cd wifi-optimizer
```

### Claude Code

```bash
# 个人级（所有项目可用）
mkdir -p ~/.claude/skills && cp -R wifi-optimizer ~/.claude/skills/
# 或项目级：cp -R wifi-optimizer <你的项目>/.claude/skills/
```

然后在 Claude Code 里直接说「我的 Wi-Fi 打游戏老是卡，帮我排查一下」，或输入 `/wifi-optimizer`。

### Codex

```bash
mkdir -p ~/.agents/skills && cp -R wifi-optimizer ~/.agents/skills/
# 或仓库级：cp -R wifi-optimizer <你的仓库>/.agents/skills/
```

重启 Codex 后用自然语言触发，或在输入框里用 `$wifi-optimizer` 显式调用。路径以 [Codex 官方 Skills 文档](https://developers.openai.com/codex/skills) 为准，旧版本可能使用其它目录。

### OpenClaw

```bash
# 全局（所有本地 agent 可见）
mkdir -p ~/.openclaw/skills && cp -R wifi-optimizer ~/.openclaw/skills/
# 或者用 CLI 安装本地目录：openclaw skills install ./wifi-optimizer
```

具体以 [OpenClaw Skills 文档](https://docs.openclaw.ai/tools/skills) 为准。

### WorkBuddy

```bash
bash scripts/package_workbuddy.sh   # 生成 dist/wifi-optimizer.zip
```

在 WorkBuddy 的 Skill 管理里选择上传本地 Skill 包，选 `dist/wifi-optimizer.zip`（zip 解压后的根目录是 `wifi-optimizer/`）。企业版是否允许成员自行上传由管理员策略决定，入口名称以 WorkBuddy 当前版本为准。

### 不用 AI，直接跑脚本

```bash
# macOS（不需要 sudo）
bash wifi-optimizer/scripts/diagnose_macos.sh -o before.md
# ……按建议调整后……
bash wifi-optimizer/scripts/diagnose_macos.sh -o after.md
bash wifi-optimizer/scripts/compare.sh before.md after.md
```

```powershell
# Windows（不需要管理员）
powershell -ExecutionPolicy Bypass -File .\wifi-optimizer\scripts\diagnose_windows.ps1 -OutFile before.md
```

常用参数：

| macOS | Windows | 作用 |
|---|---|---|
| `-o FILE` | `-OutFile FILE` | 报告写到文件（默认打印到终端） |
| `-g IP` | `-Gateway IP` | 指定 ping 目标（网关屏蔽 ICMP 时用同网段其它设备） |
| `-n N` | `-Count N` | 高频 ping 次数（默认 40） |
| `--no-redact` | `-NoRedact` | 关闭打码，仅限本机自己看 |

## 隐私

- 报告默认打码：SSID → `<SSID-n>`，MAC/BSSID → `xx:xx:xx:xx:xx:xx`，IPv4 第三段 → `x`（如 192.168.x.1），IPv6、主机名、用户名、DNS 搜索域、代理地址也会替换。
- 自动打码不可能覆盖所有情况，**分享报告前请自己再看一遍**。
- `.gitignore` 已忽略 `before.md` / `after.md` / `report*.md`，避免误提交真实数据。

## 免责声明

- 诊断脚本**只读**：只调用查询类命令和 ping，不修改系统、网卡或路由器配置。
- Skill 要求 AI 在任何改动（改路由器设置、改网卡属性、`sudo ifconfig awdl0 down` 等）之前**先说明影响和回滚方法，并取得你的明确同意**；涉及 sudo 或路由器后台的操作建议你自己执行。
- 改无线设置可能导致短暂断网，或让只支持 2.4GHz 的智能家居设备掉线。请在可接受的时间操作，并记下原设置。
- 校园网、公司网请遵守所在网络的管理规定。
- 本项目按 MIT 许可证「按原样」提供，不对使用后果承担责任。

## English (short)

**wifi-optimizer** is an agent skill for deep Wi-Fi troubleshooting on macOS and Windows. It runs read-only diagnostics (channel, width, PHY, RSSI/SNR, neighbor spectrum, AWDL, high-rate gateway ping, DF large-packet ping, routes/VPN/DNS), separates the wireless last hop from upstream issues, focuses on tail latency (max/stddev) rather than averages, proposes minimal changes with rollback steps, and only applies changes after explicit user confirmation. Reports redact SSIDs, MACs and IPs by default.

Install: copy the `wifi-optimizer/` folder into your agent's skills directory (`~/.claude/skills/` for Claude Code, `~/.agents/skills/` for Codex, `~/.openclaw/skills/` for OpenClaw), or upload `dist/wifi-optimizer.zip` (built by `scripts/package_workbuddy.sh`) to WorkBuddy.

License: MIT.
