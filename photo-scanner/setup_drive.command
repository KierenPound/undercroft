#!/bin/bash
# Google Drive sign-in (OAuth). Run in Terminal.app.
# Signs in once and writes fresh tokens for BOTH apps:
#   photo-scanner/token.json          scanner uploads
#   photo-scanner/token.cleanup.json  bootstrap for photo-review
#   photo-review/token.json           photo-review browsing / moving
# Re-run this after changing your Google password, which revokes saved tokens.
set -e
cd "$(dirname "$0")"

if [ ! -f oauth_credentials.json ]; then
  echo "ERROR: oauth_credentials.json not found in this folder."
  echo "Steps:"
  echo "  1. console.cloud.google.com -> APIs & Services -> Credentials"
  echo "  2. Create Credentials -> OAuth client ID -> Desktop app"
  echo "  3. Download JSON, rename to oauth_credentials.json, put it here."
  echo
  echo "Press any key to close."
  read -n 1
  exit 1
fi

echo "Signing in to Google Drive (a browser window will open)..."
./.venv/bin/python - <<'PY'
import pathlib
from google_auth_oauthlib.flow import InstalledAppFlow

SCOPES = ["https://www.googleapis.com/auth/drive"]
flow = InstalledAppFlow.from_client_secrets_file("oauth_credentials.json", SCOPES)
creds = flow.run_local_server(port=0)
token_json = creds.to_json()

for target in ("token.json", "token.cleanup.json", "../photo-review/token.json"):
    path = pathlib.Path(target)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(token_json)
    print(f"signed in, wrote {path}")
PY

echo
echo "Done. Restart both services so they pick up the new tokens."
echo "Press any key to close."
read -n 1
