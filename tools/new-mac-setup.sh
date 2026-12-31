#!/usr/bin/env bash
#
# Bootstrap a Mac as an UnderCroft build machine.
#
#   ./tools/new-mac-setup.sh --check    report what is missing; change nothing
#   ./tools/new-mac-setup.sh            install the missing pieces
#
# Idempotent, so it is safe to re-run. Run it from the repository root.
# It covers everything that can be done from a terminal; the rest — Apple IDs,
# App Store downloads, signing in to apps, and copying the files that are
# deliberately never committed — is in the companion checklist,
# tools/new-mac-checklist.md.
#
# This file is committed, and the repository is public, so keep anything
# personal out of it.

set -uo pipefail

CHECK_ONLY=0
MISSING=0

usage() {
  cat <<'EOF'
Bootstrap a Mac as an UnderCroft build machine.

  new-mac-setup.sh --check    report what is missing; change nothing
  new-mac-setup.sh            install the missing pieces

Idempotent. Run it from the repository root.
EOF
}

case "${1:-}" in
  -c | --check) CHECK_ONLY=1 ;;
  -h | --help) usage; exit 0 ;;
  '') ;;
  *)
    printf 'unknown option: %s\n\n' "$1" >&2
    usage >&2
    exit 2
    ;;
esac

ok() { printf '  ok     %s\n' "$1"; }
miss() {
  printf '  MISS   %s\n' "$1"
  MISSING=$((MISSING + 1))
}
step() { printf '\n%s\n' "$1"; }

# want <label> <probe> -- <install command...>
#
# The probe decides whether anything is needed. When it fails we install,
# unless we are only checking.
want() {
  local label=$1 probe=$2
  shift 2
  [ "${1:-}" = '--' ] && shift

  if eval "$probe" >/dev/null 2>&1; then
    ok "$label"
  elif [ "$CHECK_ONLY" = 1 ]; then
    miss "$label"
  else
    printf '  ....   %s\n' "$label"
    if "$@"; then ok "$label"; else miss "$label"; fi
  fi
}

# report <path> <how to get it>
#
# For things no script can install, so we only ever say what is missing.
report() {
  if [ -e "$1" ]; then ok "$(basename "$1")"; else miss "$2"; fi
}

step 'Host'
printf '  %s %s, %s\n' "$(sw_vers -productName)" "$(sw_vers -productVersion)" "$(uname -m)"
if [ "$(uname -m)" != arm64 ]; then
  printf '  note: this assumes Apple silicon, where Homebrew lives in /opt/homebrew\n'
fi

step 'Prerequisites'
if xcode-select -p >/dev/null 2>&1; then
  ok 'Xcode command line tools'
else
  miss 'Xcode command line tools — on the Mac itself: xcode-select --install'
fi

# Homebrew's installer wants your password, which a script cannot answer, so
# it is a prerequisite rather than a step.
if command -v brew >/dev/null 2>&1; then
  ok "Homebrew $(brew --version 2>/dev/null | head -1 | awk '{print $2}') at $(brew --prefix)"
else
  miss 'Homebrew'
  printf '\n  Install Homebrew first, then run this again:\n\n'
  printf '    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"\n\n'
  exit 1
fi

step 'Apps that only you can install'
# xcodebuild rather than a path, because Xcode need not live in /Applications —
# on this Mac it sits on an external volume and xcode-select points at it.
if xcodebuild -version >/dev/null 2>&1; then
  ok "Xcode $(xcodebuild -version 2>/dev/null | head -1)"
else
  miss 'Xcode — App Store, then open it once'
fi
report '/Applications/Microsoft Word.app' 'Microsoft Office — your 365 subscription'

step 'Command line tools (Homebrew)'
for formula in cloudflared cocoapods deno gh python ruby supabase ttyd yt-dlp; do
  want "formula $formula" "brew list --formula $formula" -- brew install "$formula"
done
# node may already be here from the official installer or nvm, where Homebrew
# cannot see it — any node will do, so probe the command rather than brew.
want 'node' 'command -v node' -- brew install node

step 'Apps (Homebrew casks)'
want 'Flutter SDK (cask)' 'command -v flutter' -- brew install --cask flutter
want 'Google Chrome' '[ -d "/Applications/Google Chrome.app" ]' -- brew install --cask google-chrome
want 'Trae' '[ -d "/Applications/Trae.app" ]' -- brew install --cask trae
want 'Android Studio' '[ -d "/Applications/Android Studio.app" ]' -- brew install --cask android-studio
want 'Android platform tools (adb)' 'command -v adb' -- brew install --cask android-platform-tools
want 'OrbStack' '[ -d "/Applications/OrbStack.app" ]' -- brew install --cask orbstack
# BetterDisplay manages the mini's display both ways round: scaled HiDPI
# resolutions and brightness for the monitor in the motorhome, and a stand-in
# display when the mini is headless at home so Screen Sharing gets a usable
# resolution.
want 'BetterDisplay' '[ -d "/Applications/BetterDisplay.app" ]' -- brew install --cask betterdisplay

step 'Repository'
if [ ! -f pubspec.yaml ] || [ ! -d lib ]; then
  miss 'not the repository root — cd to it and run this again'
  exit 1
fi
ok "working tree at $(pwd)"

if [ "$CHECK_ONLY" = 0 ]; then
  printf '  ....   flutter pub get\n'
  flutter pub get || miss 'flutter pub get'
fi
want 'iOS pods (ios/Pods)' '[ -d ios/Pods ]' -- bash -c 'cd ios && pod install'

step 'Files that are never committed, so they must be carried across'
for file in supabase_config.json appstore_config.json android/key.properties ios/Flutter/Local.xcconfig; do
  if [ -f "$file" ]; then ok "$file"; else miss "$file"; fi
done

if [ "$CHECK_ONLY" = 0 ]; then
  printf '\nFlutter doctor\n'
  flutter doctor || true
fi

step 'Left to do by hand'
cat <<'EOF'
  Xcode        Open it once to accept the licence and install the iOS
               platform, then Settings > Accounts and sign in with the same
               Apple ID so the distribution certificate comes down.
  Android SDK  Open Android Studio once to install the SDK, then run
               flutter doctor --android-licenses.
  Sign-ins     Chrome (profile sync), Office (activation), and any other
               app that wants an account.
  Streaming    Nothing to install — the sites are just websites, installed
               as Chrome apps. See the checklist.
EOF

if [ "$MISSING" -gt 0 ]; then
  printf '\n%s item(s) still to do.\n' "$MISSING"
  exit 1
fi

printf '\nEverything this script can install is in place.\n'
