#!/bin/sh
#
# Take one battery sample for the evening-reserve analysis.
#
# Run by com.undercroft.energy-sample (the .plist beside this script) three
# times a day, at 16:00, 19:00 and 23:25 local time. It asks the
# energy-dashboard API to read the battery and record one row in the
# `energy_samples` table. The API holds the Hanchu credentials and the Supabase
# service-role key, so this script needs only the project token.
#
# Why sample at all: Hanchu keeps no history, so the state of charge at 16:00 /
# 19:00 / 23:25 cannot be fetched afterwards. Anything not sampled is lost.
#
# Setup (once):
#   1. Create config.env beside this script, containing:
#        ENERGY_BASE=https://energy-dashboard-708.pages.dev
#        ENERGY_PROJECT_TOKEN=<the project token>
#      config.env is gitignored — never commit it.
#   2. cp com.undercroft.energy-sample.plist ~/Library/LaunchAgents/
#   3. cp com.undercroft.energy-awake.plist ~/Library/LaunchAgents/
#   4. launchctl load -w ~/Library/LaunchAgents/com.undercroft.energy-sample.plist
#   5. launchctl load -w ~/Library/LaunchAgents/com.undercroft.energy-awake.plist
#
# Check:  launchctl list | grep -E 'energy-sample|energy-awake'
# Logs:   tools/energy-sample/launchd.log
#
# Companion job: com.undercroft.energy-awake runs `caffeinate` from 19:00 to
# 23:30. Without it the Mac drops into maintenance sleep on an idle evening and
# launchd fires the missed 23:25 run on the next dark wake, landing minutes late
# (it landed at 23:32 on 2026-12-22).
#
# Note: launchd fires a missed interval when the Mac wakes, so a slot can still
# land late if the Mac is asleep for another reason. Every row records its own
# captured_at, so the analysis can ignore anything too far from its slot.

set -eu

DIR=$(cd "$(dirname "$0")" && pwd)
. "$DIR/config.env"

curl -sS --max-time 20 -X POST \
  -H "X-Project-Token: $ENERGY_PROJECT_TOKEN" \
  "$ENERGY_BASE/api/sample"
echo
