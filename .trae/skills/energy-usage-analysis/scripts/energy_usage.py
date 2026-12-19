#!/usr/bin/env python3
"""Half-hourly energy window report for the UnderCroft energy dashboard.

Pulls /api/usage in 31-day chunks, maps every interval onto Europe/London
local wall-clock time, subtracts recorded Zappi energy to leave house demand,
and reports per-night totals for a window such as 19:00-23:30 with percentiles.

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
DEFAULT_INSTALL = "2026-11-27"


# Cloudflare fronts the dashboard and answers 1010 to known bot user agents,
# so the request has to look like a normal client.
HEADERS = {"Accept": "application/json", "User-Agent": "curl/8.7.1"}


def fetch(base, token, frm, to, timeout=180):
    """GET one chunk of /api/usage. Returns the parsed payload."""
    # The ISO offsets carry a literal '+', which urlencode must escape — left
    # alone it arrives as a space and the server returns an empty interval set.
    query = urllib.parse.urlencode({"from": frm, "to": to})
    url = f"{base}/api/usage?{query}"
    req = urllib.request.Request(url, headers={**HEADERS, "X-Project-Token": token})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as res:
            payload = json.load(res)
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", "replace")[:200]
        hint = " (Cloudflare blocked the user agent)" if "1010" in body else ""
        raise SystemExit(f"HTTP {exc.code} from {url} — {body}{hint}") from None
    for kind, message in (payload.get("errors") or {}).items():
        print(f"warning: provider {kind} failed — {message}", file=sys.stderr)
    return payload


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


def parse_clock(text):
    hour, minute = (int(part) for part in text.split(":"))
    return hour * 60 + minute


def parse_day(text):
    return datetime.strptime(text, "%Y-%m-%d").date()


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                    formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--from", dest="frm", required=True, help="first night, YYYY-MM-DD")
    parser.add_argument("--to", dest="to", required=True, help="exclusive last night, YYYY-MM-DD")
    parser.add_argument("--window", default="19:00-23:30", help="local wall-clock window")
    parser.add_argument("--install", default=DEFAULT_INSTALL,
                        help="battery install date, splits pre/post groups")
    parser.add_argument("--token", default=os.environ.get("ENERGY_PROJECT_TOKEN", ""),
                        help="project token (or set ENERGY_PROJECT_TOKEN)")
    parser.add_argument("--base", default=os.environ.get("ENERGY_BASE", DEFAULT_BASE))
    parser.add_argument("--by-night", action="store_true", help="print every night's total")
    parser.add_argument("--json", action="store_true", help="emit JSON instead of a table")
    args = parser.parse_args()

    if not args.token:
        raise SystemExit("no project token — pass --token or set ENERGY_PROJECT_TOKEN")

    start_clock, end_clock = args.window.split("-")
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

    install = parse_day(args.install)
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
            "window": args.window,
            "days": len(nights),
            "ev_kwh_in_window": sum(car_by_night.values()),
            "ev_nights": {d.isoformat(): round(v, 3) for d, v in sorted(car_by_night.items())},
            "slots_clamped": clamped,
            "groups": {name: summarise(values) for name, values in groups.items()},
            "by_night": {d.isoformat(): round(v, 3) for d, v in sorted(nights.items())},
        }, indent=2))
        return

    print(f"window {args.window} local, nights {first} → {last - timedelta(days=1)}")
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


if __name__ == "__main__":
    main()
