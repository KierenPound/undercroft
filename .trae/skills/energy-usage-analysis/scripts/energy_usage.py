#!/usr/bin/env python3
"""Energy report for the UnderCroft energy dashboard.

Two modes:

  electricity (default)
    Pulls /api/usage electricity intervals in 31-day chunks, maps them onto
    Europe/London wall-clock time, subtracts recorded Zappi energy to leave
    house demand, and reports per-night totals for a window such as
    19:00-23:30 with percentiles.

  gas (--gas)
    Reports per-day gas totals (complete days only) and, with --weather,
    adjusts each period for outdoor temperature using heating degree days,
    because gas is dominated by heating and the weather swings more than any
    control change does. Add --window to total only the half-hours inside a
    local wall-clock window, which is how a schedule or setpoint change shows
    up (a few kWh is invisible inside a whole day but obvious in one window).

Stdlib only. Run with --help for usage.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

DEFAULT_BASE = "https://energy-dashboard-708.pages.dev"
TZ = ZoneInfo("Europe/London")
CHUNK_DAYS = 31      # 60-day pulls exceed the Cloudflare Workers subrequest limit
SLOT_MIN = 30
EV_NOISE = 0.01     # kWh below which a Zappi reading is treated as no charging
DEFAULT_INSTALL = "2026-11-27"      # battery install (electricity split)
DEFAULT_GAS_SPLIT = "2026-12-11"    # Hive thermostat install (gas split)
GAS_MIN_SLOTS = 40  # a day with fewer half-hours than this is treated as partial
HDD_BASE = 15.5     # UK heating-degree-day base temperature, degrees C
DEFAULT_POSTCODE = "PH2 0RT"        # household location, used by --weather


# Cloudflare fronts the dashboard and answers 1010 to known bot user agents,
# so the request has to look like a normal client.
HEADERS = {"Accept": "application/json", "User-Agent": "curl/8.7.1"}


def get_json(url, headers=None, timeout=90):
    """GET a JSON document from any endpoint."""
    req = urllib.request.Request(url, headers={**HEADERS, **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as res:
            return json.load(res)
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", "replace")[:200]
        hint = " (Cloudflare blocked the user agent)" if "1010" in body else ""
        raise SystemExit(f"HTTP {exc.code} from {url} — {body}{hint}") from None


def fetch(base, token, frm, to, timeout=180):
    """GET one chunk of /api/usage. Returns the parsed payload."""
    # The ISO offsets carry a literal '+', which urlencode must escape — left
    # alone it arrives as a space and the server returns an empty interval set.
    query = urllib.parse.urlencode({"from": frm, "to": to})
    return get_json(f"{base}/api/usage?{query}",
                    {"X-Project-Token": token}, timeout)


def pull(base, token, start, end):
    """Pull every chunk between two aware datetimes, de-duplicating by slot start."""
    energy, ev = {}, {}
    cursor = start
    while cursor < end:
        stop = min(cursor + timedelta(days=CHUNK_DAYS), end)
        payload = fetch(base, token, cursor.isoformat(), stop.isoformat())
        data = payload.get("data") or {}
        for kind, sink in (("energy", energy), ("ev", ev)):
            block = data.get(kind) or {}
            for row in block.get("intervals") or []:
                start_key = row.get("start")
                if start_key:
                    sink[start_key] = float(row.get("kwh") or 0)
        cursor = stop
    return energy, ev


def pull_gas(base, token, start, end):
    """Pull half-hourly gas, keyed by (local date, minutes).

    Gas is nested under `data.energy.gas` (the Octopus adapter returns
    `{electricity, gas}` for the `energy` kind) and, like electricity, comes
    back as true ISO instants. Returning the raw slots rather than day totals
    lets the caller tally a whole day or a single window.
    """
    gas_slots = {}
    cursor = start
    while cursor < end:
        stop = min(cursor + timedelta(days=CHUNK_DAYS), end)
        payload = fetch(base, token, cursor.isoformat(), stop.isoformat())
        gas = ((payload.get("data") or {}).get("energy") or {}).get("gas") or {}
        if gas.get("error"):
            raise SystemExit(f"gas provider error: {gas['error']}")
        for row in gas.get("intervals") or []:
            if not row.get("start"):
                continue
            key = slot(instant(row["start"]))
            gas_slots[key] = gas_slots.get(key, 0.0) + float(row.get("kwh") or 0)
        cursor = stop
    return gas_slots


def instant(raw):
    """Parse a true ISO instant (Octopus intervals, which carry an offset)."""
    return datetime.fromisoformat(raw.replace("Z", "+00:00")).astimezone(TZ)


def wallclock(raw):
    """Parse a naive-UTC-encoding-local row (myenergi/Zappi intervals).

    myenergi builds `new Date(Date.UTC(yr, mon, dom, hr, min))` from the device's
    local reading, so the suffix is a lie: the wall-clock fields are local time.
    """
    return datetime.fromisoformat(raw.replace("Z", "")).replace(tzinfo=TZ)


def slot(dt):
    """Bucket an aware local datetime to (local date, minutes past midnight)."""
    return dt.date(), (dt.hour * 60 + dt.minute) // SLOT_MIN * SLOT_MIN


def in_window(minutes, start_min, end_min):
    return start_min <= minutes < end_min


def percentile(values, fraction):
    """Nearest-rank percentile: sorted[ceil(p*n)-1]."""
    ordered = sorted(values)
    index = max(1, math.ceil(fraction * len(ordered)))
    return ordered[index - 1]


def summarise(values):
    if not values:
        return None
    return {
        "n": len(values),
        "mean": sum(values) / len(values),
        "median": percentile(values, 0.5),
        "p90": percentile(values, 0.9),
        "p95": percentile(values, 0.95),
        "max": max(values),
        "min": min(values),
    }


def linear_fit(xs, ys):
    """Least-squares fit y = a + b*x. Returns (intercept, slope) or None."""
    n = len(xs)
    if n < 2:
        return None
    mx, my = sum(xs) / n, sum(ys) / n
    sxx = sum((x - mx) ** 2 for x in xs)
    if sxx == 0:                     # no weather variation to fit against
        return None
    slope = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sxx
    return my - slope * mx, slope


def hdd(temp, base=HDD_BASE):
    """Heating degree days: how far below the base temperature a day sat."""
    return max(0.0, base - temp) if temp is not None else None


def geocode(postcode):
    """Resolve a UK postcode to (lat, lon, label) via the free postcodes.io."""
    url = "https://api.postcodes.io/postcodes/" + urllib.parse.quote(postcode.replace(" ", ""))
    result = (get_json(url) or {}).get("result")
    if not result:
        raise SystemExit(f"could not geocode postcode '{postcode}'")
    label = f'{result["postcode"]} ({result.get("admin_district") or "?"})'
    return result["latitude"], result["longitude"], label


def fetch_weather(lat, lon, start, end):
    """Daily mean temperature in Europe/London, {date: celsius}.

    Newer dates live on the forecast endpoint (`past_days`), older ones on the
    archive endpoint, which lags roughly a week behind.
    """
    lookback = (date.today() - start).days + 2
    params = {"latitude": lat, "longitude": lon,
              "daily": "temperature_2m_mean", "timezone": "Europe/London"}
    if lookback <= 92:
        url = "https://api.open-meteo.com/v1/forecast?" + urllib.parse.urlencode(
            {**params, "past_days": lookback, "forecast_days": 1})
    else:
        url = "https://archive-api.open-meteo.com/v1/archive?" + urllib.parse.urlencode(
            {**params, "start_date": start.isoformat(), "end_date": end.isoformat()})
    daily = (get_json(url) or {}).get("daily") or {}
    out = {}
    for day, temp in zip(daily.get("time") or [], daily.get("temperature_2m_mean") or []):
        if temp is not None:
            out[datetime.strptime(day, "%Y-%m-%d").date()] = float(temp)
    return out


def parse_clock(text):
    hour, minute = (int(part) for part in text.split(":"))
    return hour * 60 + minute


def parse_day(text):
    return datetime.strptime(text, "%Y-%m-%d").date()


def run_electricity(args):
    window_text = args.window or "19:00-23:30"
    start_clock, end_clock = window_text.split("-")
    start_min, end_min = parse_clock(start_clock), parse_clock(end_clock)

    first, last = parse_day(args.frm), parse_day(args.to)
    start = datetime.combine(first, datetime.min.time(), tzinfo=TZ)
    end = datetime.combine(last, datetime.min.time(), tzinfo=TZ)

    energy, ev = pull(args.base, args.token, start, end)
    if not energy:
        raise SystemExit("no energy intervals returned — check the token and date range")

    house, car = {}, {}
    for raw, kwh in energy.items():
        key = slot(instant(raw))
        house[key] = house.get(key, 0.0) + kwh
    for raw, kwh in ev.items():
        key = slot(wallclock(raw))
        car[key] = car.get(key, 0.0) + kwh

    # Grid import includes whatever the Zappi pulled, so net it off to leave
    # house demand. A slot can come out negative when the Zappi records more
    # than the meter saw (solar offsetting the car, or a drift between the two
    # feeds); clamp at zero and count those so the distortion stays visible.
    nights, car_by_night, clamped = {}, {}, 0
    for (day, minutes), kwh in house.items():
        if not in_window(minutes, start_min, end_min) or not first <= day < last:
            continue
        drawn = car.get((day, minutes), 0.0)
        net = kwh - drawn
        if net < 0:
            clamped += 1
            net = 0.0
        nights[day] = nights.get(day, 0.0) + net
        # The Zappi emits a row a minute, mostly fractional noise; only treat a
        # night as contaminated when it actually drew something measurable.
        if drawn > EV_NOISE:
            car_by_night[day] = car_by_night.get(day, 0.0) + drawn

    if not nights:
        raise SystemExit("no intervals fell inside the requested window")

    install = parse_day(args.install or DEFAULT_INSTALL)
    groups = {
        "all": list(nights.values()),
        "pre-install": [v for d, v in nights.items() if d < install],
        "post-install": [v for d, v in nights.items() if d >= install],
        # Nights with EV charging inside the window are contaminated whichever
        # way the netting lands, so keep a group that drops them entirely.
        "no-ev": [v for d, v in nights.items() if d not in car_by_night],
    }

    if args.json:
        print(json.dumps({
            "window": window_text,
            "days": len(nights),
            "ev_kwh_in_window": sum(car_by_night.values()),
            "ev_nights": {d.isoformat(): round(v, 3) for d, v in sorted(car_by_night.items())},
            "slots_clamped": clamped,
            "groups": {name: summarise(values) for name, values in groups.items()},
            "by_night": {d.isoformat(): round(v, 3) for d, v in sorted(nights.items())},
        }, indent=2))
        return

    print(f"window {window_text} local, nights {first} → {last - timedelta(days=1)}")
    print(f"Zappi kWh netted off inside the window {sum(car_by_night.values()):.2f} "
          f"across {len(car_by_night)} night(s); {clamped} slot(s) clamped at zero")
    for day, kwh in sorted(car_by_night.items()):
        print(f"  note: {day} had {kwh:.2f} kWh of EV charging inside the window")
    print()
    header = f"{'group':<14}{'n':>4}{'mean':>8}{'median':>8}{'p90':>8}{'p95':>8}{'max':>8}{'min':>8}"
    print(header)
    print("-" * len(header))
    for name, values in groups.items():
        stats = summarise(values)
        if not stats:
            continue
        print(f"{name:<14}{stats['n']:>4}{stats['mean']:>8.2f}{stats['median']:>8.2f}"
              f"{stats['p90']:>8.2f}{stats['p95']:>8.2f}{stats['max']:>8.2f}{stats['min']:>8.2f}")

    if args.by_night:
        print()
        for day, kwh in sorted(nights.items()):
            print(f"{day}  {kwh:>6.2f}")


def gas_summary(rows, weather):
    """Per-period gas stats. `rows` is [(date, kwh)]; weather may be None."""
    values = [kwh for _, kwh in rows]
    out = {"n": len(values), "mean": sum(values) / len(values)}
    if weather:
        pairs = [(hdd(weather[d]), kwh) for d, kwh in rows if weather.get(d) is not None]
        if pairs:
            out["mean_hdd"] = sum(h for h, _ in pairs) / len(pairs)
            out["kwh_per_hdd"] = out["mean"] / out["mean_hdd"] if out["mean_hdd"] else None
            fit = linear_fit([h for h, _ in pairs], [k for _, k in pairs])
            if fit:
                out["intercept"], out["slope"] = fit
    return out


def run_gas(args):
    first, last = parse_day(args.frm), parse_day(args.to)
    start = datetime.combine(first, datetime.min.time(), tzinfo=TZ)
    end = datetime.combine(last, datetime.min.time(), tzinfo=TZ)

    window = None
    if args.window:
        window = tuple(parse_clock(part) for part in args.window.split("-"))

    raw = pull_gas(args.base, args.token, start, end)
    # Tally every complete calendar day; in window mode keep only the slots
    # inside the window. A schedule or setpoint change is a few kWh, invisible
    # inside a whole day but obvious when one window is isolated.
    counts, totals = {}, {}
    for (day, minutes), kwh in raw.items():
        counts[day] = counts.get(day, 0) + 1
        if window and not in_window(minutes, *window):
            continue
        totals[day] = totals.get(day, 0.0) + kwh

    # Keep complete calendar days inside the range; drop the partial ones at the
    # edges (gas has no single "night" and the range rarely lines up with whole days).
    full = {d: totals.get(d, 0.0) for d, n in counts.items()
            if n >= GAS_MIN_SLOTS and first <= d < last}
    if not full:
        raise SystemExit("no complete gas days in the requested range")
    dropped = sorted(d for d in counts if d not in full)

    weather, label = None, None
    if args.weather:
        if args.lat is not None and args.lon is not None:
            lat, lon, label = args.lat, args.lon, f"{args.lat},{args.lon}"
        else:
            lat, lon, label = geocode(args.postcode or DEFAULT_POSTCODE)
        weather = fetch_weather(lat, lon, min(full), max(full))

    split = parse_day(args.install or DEFAULT_GAS_SPLIT)
    groups = {
        "before": [(d, full[d]) for d in sorted(full) if d < split],
        "after": [(d, full[d]) for d in sorted(full) if d >= split],
    }

    if args.json:
        print(json.dumps({
            "gas_days": len(full),
            "split": split.isoformat(),
            "weather": label,
            "hdd_base": HDD_BASE,
            "groups": {name: gas_summary(rows, weather) for name, rows in groups.items()},
            "by_day": {d.isoformat(): round(full[d], 3) for d in sorted(full)},
            "dropped_days": [d.isoformat() for d in dropped],
        }, indent=2))
        return

    scope = f"{args.window} window" if window else "complete days"
    print(f"gas, {scope} {min(full)} → {max(full)}  (split {split})")
    if dropped:
        print(f"dropped {len(dropped)} partial day(s): "
              + ", ".join(d.isoformat() for d in dropped))
    if weather:
        print(f"weather: {label}  HDD base {HDD_BASE}C")
    print()

    if weather:
        print(f"{'date':<12}{'kWh':>7}{'tempC':>7}{'HDD':>7}")
        for d in sorted(full):
            temp = weather.get(d)
            print(f"{d.isoformat():<12}{full[d]:>7.2f}"
                  f"{(f'{temp:.1f}' if temp is not None else 'n/a'):>7}"
                  f"{(f'{hdd(temp):.1f}' if temp is not None else 'n/a'):>7}")
    else:
        print(f"{'date':<12}{'kWh':>7}")
        for d in sorted(full):
            print(f"{d.isoformat():<12}{full[d]:>7.2f}")
    print()

    if weather:
        header = (f"{'group':<8}{'n':>4}{'kWh/day':>9}{'HDD/day':>9}"
                  f"{'kWh/HDD':>9}{'slope':>8}{'base':>8}")
    else:
        header = f"{'group':<8}{'n':>4}{'kWh/day':>9}{'min':>8}{'max':>8}"
    print(header)
    print("-" * len(header))
    for name, rows in groups.items():
        if not rows:
            continue
        stats = gas_summary(rows, weather)
        if weather:
            per_hdd = stats.get("kwh_per_hdd")
            slope = stats.get("slope")
            intercept = stats.get("intercept")
            print(f"{name:<8}{stats['n']:>4}{stats['mean']:>9.2f}"
                  f"{stats.get('mean_hdd', 0):>9.2f}"
                  f"{(f'{per_hdd:.2f}' if per_hdd else 'n/a'):>9}"
                  f"{(f'{slope:.2f}' if slope is not None else 'n/a'):>8}"
                  f"{(f'{intercept:.2f}' if intercept is not None else 'n/a'):>8}")
        else:
            kwhs = [k for _, k in rows]
            print(f"{name:<8}{stats['n']:>4}{stats['mean']:>9.2f}"
                  f"{min(kwhs):>8.2f}{max(kwhs):>8.2f}")

    if args.by_night:
        print()
        for d in sorted(full):
            print(f"{d}  {full[d]:>6.2f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                    formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--from", dest="frm", required=True, help="first day, YYYY-MM-DD")
    parser.add_argument("--to", dest="to", required=True, help="exclusive last day, YYYY-MM-DD")
    parser.add_argument("--window", default=None,
                        help="local wall-clock window; electricity defaults to "
                             "19:00-23:30, gas to the whole day")
    parser.add_argument("--install", default=None,
                        help="split date; defaults to the battery install (electricity) "
                             "or the Hive install %s (gas)" % DEFAULT_GAS_SPLIT)
    parser.add_argument("--token", default=os.environ.get("ENERGY_PROJECT_TOKEN", ""),
                        help="project token (or set ENERGY_PROJECT_TOKEN)")
    parser.add_argument("--base", default=os.environ.get("ENERGY_BASE", DEFAULT_BASE))
    parser.add_argument("--gas", action="store_true",
                        help="report gas per day instead of electricity in a window")
    parser.add_argument("--weather", action="store_true",
                        help="gas only: adjust for temperature via heating degree days")
    parser.add_argument("--postcode",
                        help="gas + --weather: UK postcode for the weather "
                             "(default %s)" % DEFAULT_POSTCODE)
    parser.add_argument("--lat", type=float, help="gas + --weather: latitude override")
    parser.add_argument("--lon", type=float, help="gas + --weather: longitude override")
    parser.add_argument("--by-night", action="store_true", help="print every day's total")
    parser.add_argument("--json", action="store_true", help="emit JSON instead of a table")
    args = parser.parse_args()

    if not args.token:
        raise SystemExit("no project token — pass --token or set ENERGY_PROJECT_TOKEN")

    (run_gas if args.gas else run_electricity)(args)


if __name__ == "__main__":
    main()
