# wifi-optimizer · Deep Wi-Fi Troubleshooting Skill

English | [简体中文](README.zh-CN.md)

Let your AI agent (Claude Code / Codex / OpenClaw, etc.) troubleshoot Wi-Fi like a network engineer: **collect data read-only first, then pin down the root cause, then fix it with the smallest change, and prove the result with a like-for-like retest.**

Good for: latency spikes in games or video calls, laggy remote desktop, full signal bars but slow speeds, occasional drops, or not knowing which channel and width to set on your router.

## What it does

- **Read-only diagnostics** (macOS / Windows): the agent runs only built-in query commands and ping, installs nothing, and masks SSIDs, MAC/BSSIDs and IPs when quoting output.
- **Segment by segment**: test the wireless last hop (device ↔ gateway) first, then broadband, VPN/TUN proxies and DNS, instead of guessing at everything at once.
- **Tail latency first**: focus on gateway ping max, stddev, p95 and spike count, not the average.
- **Cross-checks common root causes**: neighbors using 160MHz on channels 36-64, DFS radar channels, a router in "auto" mode that keeps 160MHz and skips the clean channel 149, a client card limited to 80MHz, macOS AWDL off-channel hopping causing a spike roughly every 0.5s, VPN/TUN taking over routes, and more.
- **Works without router access** (campus, shared flat, office): gives fallbacks you can apply on your own machine.
- **Before/after comparison**: after a change, retest with the same commands and fill in a before/after table.

## Example results

> ⚠️ The numbers below are **illustrative sample data** to show how to read the report, not real measurements. Your network will differ.

Scenario: MacBook on 5GHz; the router's "auto channel" picked channel 52 at 160MHz, with three 160MHz neighbors nearby; the client card only supports 80MHz; AirDrop is on. After switching to channel 149 at 80MHz manually and turning AirDrop off temporarily, retest (gateway 192.168.x.1, `ping -c 40 -i 0.1`):

| Metric | Before (sample) | After (sample) |
|---|---|---|
| Channel / width | 52 (DFS) / 160MHz | 149 / 80MHz |
| Gateway ping avg | 11.4 ms | 3.1 ms |
| Gateway ping max | 212.4 ms | 9.6 ms |
| Gateway ping stddev | 33.9 ms | 1.4 ms |
| Spikes >30ms | 4 / 40 | 0 / 40 |
| Packet loss | 2.5% | 0% |
| 1472B don't-fragment ping | 10% loss, max 180 ms | 0% loss, max 11 ms |

An 11ms average looks fine, but the 212ms max and 34ms stddev are what you feel as lag; after the fix the long tail is basically gone.

## Usage

Send this to your AI agent (Claude Code / Codex / OpenClaw, etc.):

```
Follow https://raw.githubusercontent.com/zemul/wifi-optimizer/main/SKILL.md to troubleshoot and optimize my Wi-Fi
```

To keep it as a skill, ask the agent to save the file into its skills directory (e.g. `~/.claude/skills/wifi-optimizer/SKILL.md`).

## Privacy

- Diagnostic output contains real SSIDs, MAC/BSSIDs and IPs. The skill tells the agent to mask them when quoting (SSID → `<SSID-n>`, MAC → `xx:xx:xx:xx:xx:xx`, gateway → 192.168.x.1).
- **Before sharing anything publicly, check it again yourself and mask MACs and SSIDs.**

## Disclaimer

- Diagnostics are **read-only**: only query commands and ping; no system, adapter or router settings are changed.
- Before any change (router settings, adapter properties, `sudo ifconfig awdl0 down`, etc.) the skill requires the agent to **explain the impact and how to roll back, and get your explicit consent**; we suggest you run anything needing sudo or the router admin page yourself.
- Changing wireless settings can briefly drop your connection or knock 2.4GHz-only smart-home devices offline. Do it at a convenient time and note your original settings.
- On campus or company networks, follow that network's rules.
- Provided "as is" under the MIT License, without liability for any consequences of use.
