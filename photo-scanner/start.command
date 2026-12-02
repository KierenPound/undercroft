#!/bin/bash
# Photo Scanner launcher - double-click this file to start.
cd "$(dirname "$0")" || exit 1

LOG="$PWD/start.log"
: > "$LOG"
exec > >(tee -a "$LOG") 2>&1

VENV=".venv"
READY=0
if [ -x "$VENV/bin/python" ] && "$VENV/bin/python" -c 'import cv2, flask, numpy' 2>/dev/null; then
  READY=1
fi

if [ "$READY" -ne 1 ]; then
  echo "First run: setting up the environment (one time, downloads ~60 MB)..."
  for CAND in python3.13 python3.12 python3.14 python3.15 python3 /usr/bin/python3; do
    command -v "$CAND" >/dev/null 2>&1 || continue
    echo "--- trying $CAND ---"
    rm -rf "$VENV"
    if "$CAND" -m venv "$VENV" \
       && "$VENV/bin/pip" install -q --upgrade pip \
       && "$VENV/bin/pip" install -r requirements.txt; then
      if "$VENV/bin/python" -c 'import cv2, flask, numpy' 2>/dev/null; then
        echo "--- environment ready with $CAND ---"
        READY=1
        break
      fi
    fi
    echo "--- $CAND did not work, trying next ---"
  done
fi

if [ "$READY" -ne 1 ]; then
  echo "SETUP FAILED - could not build the environment. See the messages above."
  echo "Press any key to close."
  read -n 1
  exit 1
fi

echo "Starting Photo Scanner - your browser will open shortly."
echo "Leave this window open while you scan. Press Ctrl+C here to stop."
(sleep 1.5 && open "http://127.0.0.1:8765") &
exec "$VENV/bin/python" app.py
