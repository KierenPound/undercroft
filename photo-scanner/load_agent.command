#!/bin/bash
# One-shot: load the Photo Scanner LaunchAgent (run in Terminal.app).
PLIST="$HOME/Library/LaunchAgents/com.undercroft.photo-scanner.plist"
/bin/launchctl unload "$PLIST" 2>/dev/null
/bin/launchctl load "$PLIST"
echo "Loaded. Status:"
/bin/launchctl list | grep undercroft || echo "(not listed - check $HOME/Developer/UnderCroft/photo-scanner/launchd.log)"
sleep 4
echo
echo "=== health ==="
curl -s --max-time 10 http://127.0.0.1:8765/api/scanner || echo "not responding yet"
echo
echo "Done. Close this window anytime."
