#!/bin/bash
# Dev Launcher - double-click this file to start.
cd "$(dirname "$0")" || exit 1

PORT=$(python3 -c "import json;print(json.load(open('config.json')).get('port',8791))" 2>/dev/null || echo 8791)

# The Terminal pane is a web terminal served by ttyd. Start it if installed.
if command -v ttyd >/dev/null 2>&1; then
  if ! lsof -nP -iTCP:7681 -sTCP:LISTEN >/dev/null 2>&1; then
    ttyd -p 7681 -i 127.0.0.1 -W zsh >/dev/null 2>&1 &
    echo "Web terminal on http://127.0.0.1:7681"
  fi
else
  echo "Tip: the Terminal pane needs ttyd.  Install it with:  brew install ttyd"
fi

echo "Starting Dev Launcher - Chrome will open shortly."
echo "Leave this window open while you work. Press Ctrl+C here to stop."
(sleep 1.5 && (open -a "Google Chrome" "http://127.0.0.1:$PORT" 2>/dev/null || open "http://127.0.0.1:$PORT")) &
exec python3 app.py
