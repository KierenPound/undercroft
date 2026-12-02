#!/bin/bash
# Photo Review launcher - double-click this file to start.
cd "$(dirname "$0")" || exit 1

PORT=$(python3 -c "import json;print(json.load(open('config.json')).get('port',8799))" 2>/dev/null || echo 8799)

echo "Starting Photo Review - Chrome will open shortly."
echo "Leave this window open while you work. Press Ctrl+C here to stop."
(sleep 1.5 && (open -a "Google Chrome" "http://127.0.0.1:$PORT" 2>/dev/null || open "http://127.0.0.1:$PORT")) &
exec python3 app.py
