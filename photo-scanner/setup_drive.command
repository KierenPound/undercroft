#!/bin/bash
# One-time Google Drive sign-in (OAuth). Run in Terminal.app.
# You must first:
#   1. In Google Cloud Console, create an OAuth 2.0 Client ID (type: Desktop app)
#   2. Download the JSON and save it as oauth_credentials.json in this folder
# Then run this script. It opens your browser; log in with the Google account
# that owns the Drive folder. token.json is saved and reused afterwards.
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
from google_auth_oauthlib.flow import InstalledAppFlow

SCOPES = ["https://www.googleapis.com/auth/drive.file"]
flow = InstalledAppFlow.from_client_secrets_file("oauth_credentials.json", SCOPES)
creds = flow.run_local_server(port=0)
with open("token.json", "w") as f:
    f.write(creds.to_json())
print("Signed in successfully. token.json saved.")
PY

echo
echo "Done. Now enable Drive in the app's settings (gear icon) and paste your folder ID."
echo "Press any key to close."
read -n 1
