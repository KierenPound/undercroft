# New Mac — the parts a script cannot do

For the M4 mini. It spends its time two ways: at home it sits **headless**, with
no monitor, reached over SSH to run the heavy builds; in the motorhome it is an
ordinary desktop with a monitor on it. Either way it has two jobs:

- **A second build machine.** Faster than this Mac, so the CPU-heavy work runs
  there instead — the iOS archive, the Android bundle, `flutter analyze`,
  `flutter test`, and any test web server. §1 reaches it over SSH; §3–§5 make it
  able to sign. The one thing that cannot move is `deploy.sh` options 1 and 2:
  they install onto a **cabled** phone, so the phone has to be plugged into
  whichever machine is building.
- **An everyday PC.** Email, browsing and streaming. §4 covers the sign-ins,
  §7 the web and streaming sites and §8 the Dev Launcher.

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

## 1. Let me reach it — Remote Login, then a key

On the **mini**: System Settings → General → Sharing → **Remote Login** → on.
Note the name it shows (usually `name.local`) and the account.

While that pane is open, turn on **Screen Sharing** too. At home, with no
monitor on the mini, that is the only way to see its desktop; in the motorhome
it has its own screen and you need it less.

Then, from this Mac:

```bash
ssh <account>@<name>.local
```

Once that answers, I can run the setup script over SSH myself and report what
it found — you do not have to copy anything until you are ready.

### Give me a key, not a password

I cannot answer a password prompt, so the connection has to be key-based. This
Mac already has a key at `~/.ssh/id_ed25519`; put its public half on the mini:

```bash
# from THIS Mac
ssh-copy-id <account>@<name>.local
```

Then a short host entry in `~/.ssh/config` on this Mac, so commands can just say
`mini`:

```
Host mini
  HostName <name>.local
  User <account>
  IdentityFile ~/.ssh/id_ed25519
```

With that in place everything runs unattended:

```bash
ssh -o BatchMode=yes mini sw_vers
```

### Keep it awake

A mini that is asleep answers nothing. This Mac is already set to never sleep
and to come back after a power cut; give the mini the same:

```bash
sudo pmset -a sleep 0 womp 1 autorestart 1
```

`womp` wakes it for network traffic, `autorestart` brings it back after a power
failure — worth having in a motorhome.

### Signing does not need a desktop login

It looks as though an archive over SSH needs the **login** keychain unlocked by
a desktop login. It does not, and a GUI unlock never reaches an SSH build: the
unlocked state belongs to the desktop's security session, and `sshd` runs in a
session of its own, so from there `security unlock-keychain` still answers *User
interaction is not allowed* no matter how recently you logged in.

That is why `newappios.sh` no longer signs with the **Apple Development**
identity out of `login`. It signs with the **Apple Distribution** identity from
a separate `undercroft-signing` keychain, which §4c puts on the search list and
unlocks from a password file — unattended, with nobody logged in. §5 moves that
keychain and the profile across.

Staying logged in is still worth having: auto-login gives the GUI tools (Xcode,
Android Studio, the Dev Launcher) a desktop to draw on. It is just not what
makes an archive sign.

### Encryption and auto-login — decided

FileVault stays **off** and auto-login goes **on**, so a reboot comes back to a
logged-in desktop with nobody there to type a password. At home that is the
whole point: the mini is headless and the builds are kicked off over SSH, with
nobody sitting at it. Decided 2026-12-30.

Two settings, on the mini:

- System Settings → Privacy & Security → FileVault → **off**
- System Settings → Users & Groups → **Automatically log in as** → your account

Keep a real password on the account. Auto-login stores that password and hands
it to the session; a *blank* password is a different thing, and leaves the login
keychain locked.

The reason this combination matters is the desktop, not the keychain. Auto-login
gives the mini a logged-in session for the GUI tools with nobody there to type a
password. Signing is independent of it — see above — so a locked screen, or a
reboot that stops at the login window, no longer breaks a build.

Accepted deliberately: the disk is readable by whoever has the machine. Note
that the mini ends up holding live signing material — the distribution
certificate, the App Store Connect key and `supabase_config.json` — so keeping
sensitive things on the main Mac cannot extend to those; the build role needs
them. If the mini goes missing, work through
[stolen-mac-checklist.md](stolen-mac-checklist.md) — the key revocation is step 2
there, and there is more to it than the key.

### Locking the screen — decided

A mini that never locks is a mini anybody can walk up to and use, which starts to
matter once it lives in the motorhome. It is set up like an ordinary Mac:

- System Settings → Lock Screen → **Turn display off when inactive** → *30 minutes*
- System Settings → Lock Screen → **Require password after screen saver begins or
  display is turned off** → *5 minutes*

Two things to know about those numbers. They add up — the password delay is
counted from the moment the display goes off, so the mini locks 35 minutes after
the last keystroke, not five. And only the *display* sleeps: `sleep 0` above still
stands, so SSH, `newappios.sh` and a build kicked off from the iMac are untouched.
Over VNC you are now asked for the account password before you see the desktop,
which is the point of it.

Do not try to script these. On macOS 27 they are not in `com.apple.screensaver`
(that domain holds only `tokenRemovalAction`), and writing the classic
`askForPassword` / `askForPasswordDelay` keys with `defaults` is ignored by the
pane — it reads and writes somewhere else. Set them by hand, then confirm the
display half with `pmset -g` (`displaysleep 30`). Decided 2027-01-01.

### Running a test web server there

`flutter run -d chrome` would open Chrome on the *mini's* screen. To use it from
your own machine, serve it instead:

```bash
ssh mini 'cd Developer/UnderCroft && flutter run -d web-server --web-port=8080'
```

then open `http://mini.local:8080`. Add the usual `--dart-define` values, as
`deploy.sh` does. If the sign-in link bounces, Supabase's URL allowlist probably
has `localhost` but not `mini.local:8080` — add it under Authentication → URL
Configuration.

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

It installs the nine command-line tools, the six apps and the repository's
packages, then runs `flutter doctor` and prints whatever is still missing. Safe
to re-run.

### Clear the quarantine flag off the casks

Homebrew installs a cask from a download, so everything inside it — for Flutter,
`impellerc` and `font-subset` under `bin/cache` among them — carries macOS's
`com.apple.quarantine` flag. From the desktop that is harmless: the first run
asks *"… wants to run this"* and you click **Open**. Over SSH there is no window
to put that prompt in, so Gatekeeper refuses the process instead of asking, and
the failure is opaque. A Flutter archive dies in the asset phase with only:

```
IconTreeShakerException: Font subsetting failed with exit code -9.
```

The system log says what happened, if you know to look:

```
syspolicyd: Prompt could not be shown: … (id: font-subset)
kernel (AppleSystemPolicy) ASP: Security policy would not allow process: …/font-subset
```

Clear the flag once, after the setup script has installed the casks:

```bash
# on the MINI
xattr -dr com.apple.quarantine /opt/homebrew/share/flutter
```

`-r` walks the whole SDK in one go; a few read-only `.git` pack files may refuse
and that does not matter. Any *other* cask whose binary you run over SSH wants
the same treatment. GUI apps do not: approve those once by hand and macOS
records it.

`adb` is deliberately **not** a cask. It comes from the Android SDK that Android
Studio installs, and that copy is not quarantined; `new-mac-setup.sh` puts its
`platform-tools` directory on `PATH` instead. Installing the
`android-platform-tools` cask as well would leave two `adb` binaries about —
the setup script used to, and `flutter doctor` warned about exactly that.

## 4. Things only you can do, on the mini

Each of these wants a GUI, an Apple ID, or a licence acceptance.

| # | What | Why it is manual |
|---|---|---|
| 1 | **Xcode** — App Store, then open it once | Accepting the licence and installing the iOS platform needs the GUI. Signing in to Xcode → Settings → Accounts is **not** required for `newappios.sh` — the App Store Connect API key covers signing and upload both — but the certificate, profile and `.p8` must be on the machine. §5 covers them. |
| 2 | **Android Studio** — open it once | First run installs the Android SDK. Then `flutter doctor --android-licenses` in Terminal and answer `y` to each. |
| 3 | **Google Chrome** — sign in | Sign in and turn on sync so bookmarks, extensions and passwords follow you. |
| 4 | **Trae** — sign in | Your account, so your settings and the agent come back. See §6 about the project memory and the three-device limit. |
| 5 | **Android signing** — check `android/key.properties` | If you release Android from the mini, the upload keystore must be there too. §5 covers the copy. |
| 6 | **Git identity and GitHub** — `git config`, then `gh auth login` | `newappios.sh` refuses to upload without a committer identity, so set `user.name` and `user.email` on the mini. To push from there, sign in `gh` — or better, give the mini **its own** SSH key (`ssh-keygen -t ed25519`) and add it as a repository deploy key. Do **not** copy this Mac's private key across: with separate keys, losing or revoking one costs you one machine rather than both. |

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

`newappios.sh` signs with the **Apple Distribution** identity and a named
provisioning profile rather than letting Xcode manage signing, so both have to
be on the mini. Neither is in the repository, and it is not enough to have them
in your Apple account.

The identity lives in a keychain of its own, `undercroft-signing`, not in
`login`. That is deliberate — §1 explains why a copy in `login` cannot sign over
SSH. `newappios.sh` §4c puts the keychain on the search list and unlocks it from
a password file, so the archive signs with nobody logged in. Both files travel:

```bash
# from THIS Mac
rsync -avz "$HOME/Library/Keychains/undercroft-signing.keychain-db" \
          "$HOME/Library/Keychains/undercroft-signing.pass" \
  <account>@<name>.local:Library/Keychains/
```

The `.pass` file is the keychain's password in plain text, readable by the
account. That is the trade these unattended builds make — see §1 on what the
mini ends up holding.

Then the profile the archive is signed against:

```bash
rsync -avz "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/" \
  <account>@<name>.local:"Library/Developer/Xcode/UserData/Provisioning Profiles/"
```

Check it on the mini — §9 repeats this:

```bash
security find-identity -v -p codesigning \
  ~/Library/Keychains/undercroft-signing.keychain-db
```

That should list **Apple Distribution: Kieren Pound (WB7569A54X)** and nothing
else. If a second, same-named distribution certificate is listed, delete the
stray: Xcode picks between duplicate certificates itself, so the copy it chooses
may not be the one the profile holds, and the export then stops at *"doesn't
include signing certificate"* even though the right certificate is present.
`security find-identity` prints the SHA-1 to use:

```bash
security delete-certificate -Z <sha1> ~/Library/Keychains/login.keychain-db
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

### The account allows three devices at once

Trae will not sign in if the account already has three devices listed: it shows
**Device limit reached** instead, a *Sign out* button against each device, and
*Log in on this device* underneath. A freshly wiped Mac is a **new** device — its
machine id changed — so free a slot before expecting Trae to come up.

The list shows each device's **first** login, not its latest, so it rarely names
the machine you are sitting at. Match the times against the file Trae writes on
its first run:

```bash
ls -lT ~/.trae/argv.json
```

`2026-10-02 10:27:56` is this Mac's own first run, which lines up with the
`2026/10/02 10:27:54` entry to within seconds — so that entry is the machine in
front of you. Sign out one of the others, never that one: signing out the
current machine logs it out there and then.

## 7. Web apps and streaming — nothing to install

Outlook on the web (OWA) and the streaming sites — Netflix, Channel 4, Disney+,
Apple TV, Amazon Prime Video, BBC iPlayer — are **websites**, not applications.
Chrome on Apple silicon already has the Widevine DRM the streaming ones need.
There is no download, no plugin, no licence.

Turn each into an app-like window in Chrome:

1. Visit the site and sign in.
2. Chrome menu → **Cast, save and share** → **Install page as app…**
   (or the install icon in the address bar).
3. Give it a name; it appears in Launchpad and the Dock, opens in its own window.

Do not be misled by the similarly-named apps already in `/Applications` on this
Mac — none of them was made this way, and none should be copied to the mini:

- `Google Docs.app` is a shortcut created by **Google Drive for Desktop**
  (bundle id `com.google.drivefs.shortcuts.docs`, signed by Google LLC).
- `Microsoft 365 Copilot Shim.app` and `Microsoft Defender Shim.app` are
  Microsoft-signed background helpers (`LSUIElement`, so no Dock icon) dropped
  in by Microsoft's own installers. They are inert without the full Microsoft
  apps behind them, so they are no use for Office-on-the-web either.

OWA (`outlook.office.com`) belongs in the table below as an ordinary web app.

| Site | Address |
|---|---|
| Outlook (OWA) | outlook.office.com |
| Netflix | netflix.com |
| Channel 4 | channel4.com |
| Disney+ | disneyplus.com |
| Apple TV | tv.apple.com |
| Amazon Prime Video | primevideo.com |
| BBC iPlayer | bbc.co.uk/iplayer |

iPlayer and Channel 4 are UK-only; they may want you on a UK connection.

## 8. The Dev Launcher

A narrow rail of the development tools down the left edge — Terminal, Trae,
Supabase, Cloudflare, GitHub and Xcode. Click a tool and a correctly sized and
placed window opens in the space beside the rail. Clicking the rail afterwards
does not push anything out of the way, because the rail is a strip on the edge
and the tools live in their own windows.

The rail is itself a Chrome app window, 200 points wide and full height, which
the service shapes on load. Each web tool (Terminal, Supabase, Cloudflare,
GitHub) then opens as a Chrome app window of its own — no tabs, no address bar.
The first tool takes the left half of the space beside the rail, the second the
right half, and anything after that goes back to the left and stacks on top of
the ones already there — so two tools sit side by side and the rest pile up. A
tool that is already open is brought forward **where it is**, not moved or opened
a second time. Xcode and Trae are launched as normal apps, in whatever window
position they last used, because moving another app's window would need
Accessibility permission.

Placement is decided by what is already open, so there is nothing to configure
per tool. The rail's "open" badges come from asking the machine — the service
reads what Chrome has up and whether the native apps are running — rather than
from what was clicked, so a badge goes out as soon as its window is closed, and
survives nothing across a restart.

It lives in the repository at `tools/dev-launcher/`, so a clone already has it;
there is nothing to install except `ttyd` (the setup script installs that for
you).

One file differs per Mac — `tools/dev-launcher/config.json`. On this Mac Xcode
lives at `/Volumes/KierenSSD/Xcode.app`; on the mini it will be
`/Applications/Xcode.app`. Change that one entry, and any other app path that
differs:

```bash
# on the MINI, after the repository is in place
./tools/dev-launcher/start.command     # starts ttyd + the launcher, opens the rail
```

or `python3 tools/dev-launcher/app.py --open` (without `--open`, it prints the
rail's URL instead of opening it).

`start.command` stops a copy that is already running first, and re-uses the rail
window if it is open, so double-clicking it twice does not leave a stale server
holding the port or a second rail stacked on the first. If ttyd was started
earlier it is left alone, so an open terminal is not interrupted.

The first launch raises a one-off macOS prompt — *"… wants to control Google
Chrome"*. Approve it once; the service needs it to read the screen size and to
place the windows.

### Keep it on the machine

The launcher can start native apps, so it binds to `127.0.0.1` only — nothing
off the Mac can reach it, and it must **never** be added to a Cloudflare tunnel.
The tunnel forwards one named local port each (the Immich one on this Mac
forwards Immich); the launcher's port, `8791`, and ttyd's, `7681`, are not among
them and must not become so. Same rule on the mini if it ever runs a tunnel of
its own.

## 9. Verify

On the mini:

```bash
./tools/new-mac-setup.sh --check   # should report little or nothing missing
flutter doctor                     # Xcode and Android SDK should both be green
```

If `flutter doctor` is unhappy about Xcode, it is almost always §4 row 1 — the
licence not accepted, or the iOS platform not installed.

Then the build-machine test, from this Mac. The identity is in the
`undercroft-signing` keychain rather than `login`, so name it:

```bash
ssh -o BatchMode=yes mini security find-identity -v -p codesigning \
  Library/Keychains/undercroft-signing.keychain-db
```

If that lists **Apple Distribution: Kieren Pound (WB7569A54X)** the mini can
sign over SSH and can take the releases. If it lists nothing, the keychain or
its password file did not arrive — see §5.
