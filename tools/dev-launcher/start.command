#!/bin/bash
# Dev Launcher - double-click this file to start.
cd "$(dirname "$0")" || exit 1

PORT=$(python3 -c "import json;print(json.load(open('config.json')).get('port',8791))" 2>/dev/null || echo 8791)

# A copy started earlier may still hold the port. Closing its window does not
# stop the server, and neither does closing Terminal, so replace it - that way
# double-clicking this file always works.
OLD=$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null)
if [ -n "$OLD" ]; then
  echo "Stopping the launcher already running on port $PORT."
  kill $OLD 2>/dev/null
  for _ in $(seq 1 10); do
    lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t >/dev/null 2>&1 || break
    sleep 0.3
  done
  STILL=$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null)
  [ -n "$STILL" ] && kill -9 $STILL 2>/dev/null
fi

# The Terminal tool is a web terminal served by ttyd. Start it if installed.
if command -v ttyd >/dev/null 2>&1; then
  if ! lsof -nP -iTCP:7681 -sTCP:LISTEN >/dev/null 2>&1; then
    ttyd -p 7681 -i 127.0.0.1 -W zsh >/dev/null 2>&1 &
    echo "Web terminal on http://127.0.0.1:7681"
  fi
else
  echo "Tip: the Terminal tool needs ttyd.  Install it with:  brew install ttyd"
fi

echo "Starting Dev Launcher - the rail appears down the left in a moment."
echo "Leave this window open while you work. Press Ctrl+C here to stop."
exec python3 app.py --open
