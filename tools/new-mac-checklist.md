# New Mac — the parts a script cannot do

For the M4 mini that will build UnderCroft releases from the motorhome.

`new-mac-setup.sh` installs everything a terminal can install. This checklist is
the rest: the handful of things that need your hands on the machine, your Apple
ID, or a password. Work down it once, on the day the mini joins the Wi-Fi.

Run the script first (or first `--check` to see what is missing):

```bash
cd ~/Developer/UnderCroft        # the repository root
./tools/new-mac-setup.sh --check # change nothing, just report
./tools/new-mac-setup.sh         # install what is missing
```

---

## 1. Let me reach it — Remote Login

On the **mini**: System Settings → General → Sharing → **Remote Login** → on.
Note the name it shows (usually `name.local`) and the account.

Then, from this Mac:

```bash
ssh <account>@<name>.local
```

Once that answers, I can run the setup script over SSH myself and report what
it found — you do not have to copy anything until you are ready.

## 2. Homebrew

The script needs Homebrew, and Homebrew's installer wants your password, so it
is a prerequisite rather than a step. If `brew --version` fails on the mini,
run the installer it prints — it is one line, pasted into Terminal on the mini:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

## 3. Run the setup script

From the repository root, on the mini:

```bash
./tools/new-mac-setup.sh
```

It installs the nine command-line tools, the six apps, the repository's packages
and the iOS pods, then runs `flutter doctor` and prints whatever is still
missing. Safe to re-run.

## 4. Things only you can do, on the mini

Each of these wants a GUI, an Apple ID, or a licence acceptance.

| # | What | Why it is manual |
|---|---|---|
| 1 | **Xcode** — App Store, then open it once | Accepting the licence and installing the iOS platform needs the GUI. Signing in to Xcode → Settings → Accounts is **not** required for `newappios.sh` — the App Store Connect API key covers signing and upload both — but the certificate, profile and `.p8` must be on the machine. §5 covers them. |
| 2 | **Android Studio** — open it once | First run installs the Android SDK. Then `flutter doctor --android-licenses` in Terminal and answer `y` to each. |
| 3 | **Google Chrome** — sign in | Sign in and turn on sync so bookmarks, extensions and passwords follow you. |
| 4 | **Microsoft Office** — activate | Sign in with the 365 subscription. Word/Excel/Outlook install from the App Store or Microsoft, not Homebrew. |
| 5 | **Trae** — sign in | Your account, so your settings and the agent come back. See §6 about the project memory. |
| 6 | **Android signing** — check `android/key.properties` | If you release Android from the mini, the upload keystore must be there too. §5 covers the copy. |

## 5. Copy the files that are never committed

Four files are gitignored on purpose — they hold credentials and are not in the
repository, so a fresh clone does not have them. Copy them from this Mac:

```bash
# from THIS Mac, once the mini answers on the network
cd ~/Developer/UnderCroft
rsync -avz supabase_config.json appstore_config.json \
  ios/Flutter/Local.xcconfig \
  <account>@<name>.local:Developer/UnderCroft/

# android/key.properties, plus the keystore it names
rsync -avz android/key.properties \
  <account>@<name>.local:Developer/UnderCroft/android/
rsync -avz android/<the .jks named in that file> \
  <account>@<name>.local:Developer/UnderCroft/android/
```

Also copy, if you build iOS from the mini, the App Store Connect key:

```bash
rsync -avz ~/.appstoreconnect/ <account>@<name>.local:.appstoreconnect/
```

`newappios.sh` reads `ASC_KEY_ID`/`ASC_ISSUER_ID` from `appstore_config.json`
and the `.p8` from `~/.appstoreconnect/private_keys/`.

### The iOS signing identity

`newappios.sh` signs with a named provisioning profile rather than letting Xcode
manage signing, so the profile and its certificate must be on the mini. It is
not enough to have them in your Apple account.

On this Mac, in Keychain Access → **login** keychain → *My Certificates*:
**Apple Distribution: Kieren Pound (WB7569A54X)**. Right-click it → Export →
save as `undercroft-distribution.p12` with a password. Then:

```bash
# copy the .p12 and the Xcode profiles over
rsync -avz ~/Developer/undercroft-distribution.p12 \
  <account>@<name>.local:
rsync -avz "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/" \
  <account>@<name>.local:"Library/Developer/Xcode/UserData/Provisioning Profiles/"

# on the MINI: import the identity into the login keychain
security import ~/undercroft-distribution.p12 -k ~/Library/Keychains/login.keychain-db
security find-identity -v -p codesigning     # should list the Distribution identity
```

The profile `newappios.sh` expects by name is `UnderCroft App Store 2026-12-15`.
If a newer one is issued, update `APPSTORE_PROFILE` in `newappios.sh` to match,
or copy the current profile and keep the name the same.

## 6. Trae project knowledge does **not** follow you

Trae keys its memory by the **absolute path** of the project, under
`~/.trae/memory/projects/<slugified-path>/`. On this Mac the UnderCroft folder is
about 2.9 MB of memory keyed to `/Users/kierenpound/Developer/UnderCroft`. If the
mini's folder sits at the same path (same username, same `~/Developer/UnderCroft`)
you can carry it over:

```bash
# from THIS Mac
rsync -avz ~/.trae/memory/ <account>@<name>.local:.trae/memory/
```

If the path is different, the memory lands under a different key and is not seen.
The agent's account is separate too — sign in again in Trae on the mini.

## 7. Streaming — nothing to install

Netflix, Channel 4, Disney+, Apple TV, Amazon Prime Video and BBC iPlayer are
**websites**, not applications. Chrome on Apple silicon already has the Widevine
DRM they need. There is no download, no plugin.

Turn each into an app-like window in Chrome:

1. Visit the site and sign in.
2. Chrome menu → **Cast, save and share** → **Install page as app…**
   (or the install icon in the address bar).
3. Give it a name; it appears in Launchpad and the Dock, opens in its own window.

That is how the existing `Google Docs.app` / `Microsoft 365 Copilot Shim.app`
shortcuts on this Mac were made.

| Site | Address |
|---|---|
| Netflix | netflix.com |
| Channel 4 | channel4.com |
| Disney+ | disneyplus.com |
| Apple TV | tv.apple.com |
| Amazon Prime Video | primevideo.com |
| BBC iPlayer | bbc.co.uk/iplayer |

iPlayer and Channel 4 are UK-only; they may want you on a UK connection.

## 8. Verify

On the mini:

```bash
./tools/new-mac-setup.sh --check   # should report little or nothing missing
flutter doctor                     # Xcode and Android SDK should both be green
```

If `flutter doctor` is unhappy about Xcode, it is almost always §4 row 1 — the
licence not accepted, or no Apple ID in Xcode → Settings → Accounts.
