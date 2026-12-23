---
name: healthcheck
description: Check the UnderCroft Mac's services are up — launchd agents, OrbStack containers, and the SoC sampler, Immich and tunnel endpoints. Use when the user asks to run healthcheck. Do not use to repair them.
---

# Healthcheck

Verify the always-on services on this Mac are running. Run the script:

```bash
bash .trae/skills/healthcheck/scripts/healthcheck.sh
```

It prints one line per service and exits non-zero if anything is down. It is
read-only — it never starts, stops or repairs anything.

## What it checks

| Group | Checks |
|---|---|
| Host | uptime and boot time — a recent boot means the Mac restarted |
| launchd agents | every `com.undercroft.*` job: daemons need a live PID, timers need to be loaded |
| Docker | the four `immich_*` containers running, and healthy rather than `unhealthy` |
| Local HTTP | Immich `:2283`, scanner `:8765`, review `:8799`, Hanchu proxy `:8788/hanchu` |
| Public | `immich.undercroftvault.com` (exercises the whole tunnel) and the energy dashboard |
| Freshness | the sampler log and the Immich backup log have been written within ~26 h |

## Reading the result

- Report FAILs first, then warnings. Never summarise a FAIL away as "mostly up".
- The two freshness checks are the ones a "loaded" timer cannot prove: a job can
  be loaded while never having run. For `energy-sample` a missed slot is
  unrecoverable — Hanchu keeps no history, so that sample is gone.
- A 400 from `:8788/hanchu` is normal without credentials; the proxy is up if it
  answers at all, which is why that check accepts any code.

## If something is down

- Daemon loaded but no PID → `launchctl kickstart -k gui/$(id -u)/<label>`, then re-run.
- Container down or unhealthy → `cd ~/immich-app && docker compose up -d`.
- Tunnel down → read `~/.cloudflared/tunnel.log`, then `launchctl kickstart -k gui/$(id -u)/com.undercroft.immich-tunnel`.
- Public but not local → the tunnel or Cloudflare, not the Mac, is at fault.
- Anything beyond a restart changes the machine rather than checking it — confirm
  with the user before acting.

## Logs

`tools/energy-sample/launchd.log`, `tools/hanchu-proxy/launchd.log`,
`photo-review/launchd.log`, `photo-scanner/launchd.log`,
`~/Documents/Immich/backup.log`, `~/.cloudflared/tunnel.log`.
