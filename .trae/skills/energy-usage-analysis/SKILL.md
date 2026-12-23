---
name: energy-usage-analysis
description: Size battery reserve and analyse half-hourly Octopus, Zappi, Hanchu and gas usage on the UnderCroft energy dashboard. Use for evening kWh, reserve SoC, gas-versus-weather or export economics questions. Do not use for dashboard code changes.
---

# Energy Usage Analysis

Answer ad-hoc questions about the household's real energy data — how much the
evening draws, what battery reserve covers it, whether exporting is worth it —
using the deployed dashboard API. The value of this skill is the list of ways
the raw data misleads; read section *Traps* before computing anything.

## Access

- Base `https://energy-dashboard-708.pages.dev`, endpoint `GET /api/usage?from=<iso>&to=<iso>`.
- Header `X-Project-Token: <token>`. Missing → 401 `Missing X-Project-Token header.`
  Wrong → 404 `Unknown project token.` Revoked → 403.
- Project id `bc7dd821-41f0-4c84-9281-5621724dc886`.
- The token is the one printed on the dashboard page. **It is deliberately not
  stored in this repo** — ask the user for it, or set `ENERGY_PROJECT_TOKEN`.
- Omit `from`/`to` and the page defaults to the last 30 days.
- Two things break a naive client, both handled by `scripts/energy_usage.py`:
  - Cloudflare fronts the site and answers **403 with error code 1010** to bot
    user agents. Send a normal-looking `User-Agent`.
  - ISO offsets contain a literal `+`. Interpolated into a query string by hand
    it arrives as a space, and the API then returns an **empty interval set**
    rather than an error — urlencode the parameters.

### Pull in 31-day chunks

Cloudflare Workers cap subrequests, and the MyEnergi adapter spends one per day,
so a 60-day pull fails while 31 days succeeds. The script chunks for you; if
pulling by hand, do not exceed 31 days per request.

## Response shape

| Path | Contents |
|---|---|
| `data.energy.intervals` | half-hourly grid import `{start, end, kwh}`, true ISO instants with an offset |
| `data.energy.gas.intervals` | half-hourly gas `{start, end, kwh}` (always kWh; `gas.unit` names the source unit, usually `m3`) — nested under `energy`, not a top-level kind |
| `data.ev.intervals` | per-minute Zappi rows `{start, kwh}` |
| `data.battery` | a **live snapshot only** — no history |
| `data.energy.homeMini` | today only |

Intervals arrive **unsorted**; sort or bucket before assuming order.

## Traps

1. **`energy` is grid import, not household consumption.** Before the battery
   went in it equals the whole house; after, it is only the shortfall the
   battery did not cover. Never average the two periods into one series — split
   at the install date (currently `2026-11-27`) and say which group you mean.

2. **The Zappi under-records, so subtracting it does not fully clean the data.**
   Daytime EV charging the Zappi missed inflated pre-install totals by roughly
   20–25% (checked against a Dec 2026 Octopus bill). Treat a pre-install figure
   as an upper bound on house demand and say so. The 19:00–23:30 window was
   clean before install — no EV charging was recorded there on any of the 37
   nights. After install it is not: 27 Nov 2026 drew 0.60 kWh and 5 Dec 2026
   drew 15.16 kWh inside the window, and the netting only partly compensates
   (per-slot it can go negative and clamp at zero). Read the `no-ev` group
   rather than `post-install` when the question is demand.

3. **myenergi timestamps are local wall-clock dressed up as UTC.** The adapter
   does `new Date(Date.UTC(yr, mon, dom, hr, min))`, so strip the `Z` and
   re-attach `Europe/London` rather than converting. Octopus intervals are
   genuine instants and should be converted normally.

4. **Hanchu has no half-hourly history** — only `soc`, `batteryPowerW`,
   `pvPowerW`, `gridPowerW`, `loadPowerW`, `chargeTodayKwh`, `dischargeTodayKwh`
   as live values. Post-install demand cannot be measured directly; infer it
   from the import floor and flag the uncertainty.

5. **Percentiles: use nearest rank** — `sorted[ceil(p*n)-1]`, matching the
   numbers already quoted to the user. Interpolated percentiles will not
   reconcile with earlier answers.

6. **The evening is capacity-limited, not reserve-limited, in winter.** The
   battery is often only half full by 16:00, so there is little above the
   reserve to sell regardless of where the reserve sits.

7. **Gas is weather-driven — never compare two gas periods raw.** Gas heats the
   house, so outdoor temperature dominates it and any control change (a Hive
   thermostat fitted 2026-12-11, say) is swamped by the weather: early Dec 2026
   was mild, mid-Dec turned cold. Normalise with heating degree days before
   concluding anything (`--weather`); a raw rise is normal seasonal drift, not
   evidence of a regression. Gas is also *estimated* as `m3 × 1.02264 × 39.4 / 3.6`
   by the adapter, so trust the shape of a comparison over any single value.

8. **Gas data lags 2–3 days.** The last day or two of a pull is usually missing,
   so "to date" is really "to a few days ago" — check `max(full)` and say so.

## Reference facts

| Item | Value |
|---|---|
| Battery capacity | 18.8 kWh (dashboard setting) |
| Discharge efficiency | 90% assumed → delivered = stored × 0.9 |
| Charge rate | 3.68 kW, off-peak 23:30–05:30 |
| Force-discharge rate | 3.6 kW → ~10.8 kWh max over a 3 h window |
| Solar array | 4.5 kWp (10 × 450 W), ~18–22 kWh generated on a good summer day |
| Import tariff | 32.8498p standard, 7.619p night (23:30–05:30) |
| Octopus Prime export | 18p 16:00–19:00, 9p otherwise (flat 12p alternative, no exit fees) |
| Inverter behaviour | house served from battery first, only surplus exported |
| Gas source | Octopus half-hourly smart meter, m³ converted to kWh by the adapter |
| Hive thermostat fitted | 2026-12-11 |
| Heating schedule (Hive) | 09:30–22:00 to 2026-12-22; 09:30–21:00 from 2026-12-23 (an earlier off-time under test) |
| Household postcode | PH2 0RT (Perth and Kinross) — the script's `--weather` default |
| Gas tariff | G-1R-VAR-22-11-01-P, ~7.87–8.29p/kWh (the API returns two overlapping entries) |
| HDD base | 15.5 °C (UK standard) |

Reserve maths: `delivered = capacity × soc/100 × 0.9`. A 30% reserve is 5.64 kWh
stored, 5.08 kWh delivered.

## Method

Run the script:

```bash
ENERGY_PROJECT_TOKEN=… python3 .trae/skills/energy-usage-analysis/scripts/energy_usage.py \
  --from 2026-10-21 --to 2026-12-19 --window 19:00-23:30 --by-night
```

Then:

- The script prints four groups — `all`, `pre-install`, `post-install`, `no-ev`
  — and names any night with EV charging inside the window. Add `--by-night`
  to see every night, `--json` for machine-readable output.
- Report the **pre-install** group as house demand, the post-install group only
  as a cross-check, and never merge them.
- Express the answer the user asked for — a reserve percentage, a window's kWh,
  or a pence-per-night trade-off — not just raw stats.
- State assumptions (capacity, efficiency, which window) before the conclusion.

### Gas mode

```bash
ENERGY_PROJECT_TOKEN=… python3 .trae/skills/energy-usage-analysis/scripts/energy_usage.py \
  --gas --from 2026-12-01 --to 2026-12-24 --weather
```

- `--gas` totals gas per complete local day (partial edge days are dropped and
  named) and splits the periods at `--install`, which defaults to the Hive
  install `2026-12-11`.
- `--weather` geocodes the household postcode (`--postcode`, defaulting to the
  one in the reference table; `--lat`/`--lon` override) through postcodes.io and
  pulls daily mean temperature from Open-Meteo, then adds an HDD column (base
  15.5 °C) and a least-squares fit of gas against HDD for each period.
- Read the **slope** (kWh per HDD — the weather response) and the **intercept**
  (weather-independent baseload), not the raw `kWh/day`. If the two slopes
  match, the weather explains the whole difference and the control change has
  done nothing — which is the honest answer, not a null result.
- To test a schedule or setpoint change, compare the affected local **window**
  (e.g. 21:00–22:00) per day rather than the whole day: a 2–3 kWh change is
  invisible inside a ~58 kWh day but obvious in the window. Check the following
  morning's ramp too, since ending earlier lets the house cool longer.

## Economics

Value a stored kWh by its best alternative use, not in isolation:

- Displacing standard-rate import in 19:00–23:30 is worth ~29.6p delivered.
- Exporting in the 16:00–19:00 window earns 18p.
- Anything above the evening reserve otherwise only replaces 7.62p night import.
- So the reserve should be sized for the evening, and only the surplus sold.
- Break-even between reserve levels depends on the **peak-to-export price
  ratio** (~6.5–7 here), not on how many nights you draw peak — at 30% you will
  draw peak on roughly a third of cold nights, so that is not a useful trigger.

Force-discharge must be pinned to 16:00–19:00 only. Running it later sells at 9p
energy that then has to be bought back at 32.85p.

## Baseline numbers

Compare a new run against these before concluding anything has changed.

Pre-install, 19:00–23:30, 37 nights (21 Oct – 26 Nov 2026), reproduced by the
script on 20 Dec 2026: n 37, mean 3.45, median 3.75, p90 5.22, p95 6.19,
max 6.40, min ~0.7. Last 14 of those nights: mean 4.61, p90 6.19.

Post-install, same window, 22 nights: mean 1.00, median 0.22, p90 2.50,
max 5.68. This is a **floor**, not demand.

Because of the unrecorded EV charging the pre-install figures are an upper bound,
and the working estimate of real winter evening demand is about 3.5 kWh mean /
4.7 kWh p90 delivered — roughly 5.2 kWh stored, i.e. a **28–30% reserve**.

Recommendation in force: reserve 30% year-round, force-discharge on in the
16:00–19:00 window only, review each April and October.

## Do not

- Treat pre-install import as post-install household consumption.
- Quote a post-install figure as demand — it is a floor set by the reserve.
- Attribute a gas change to a thermostat or boiler change without first
  normalising for weather.
- Commit the project token into the repository.
