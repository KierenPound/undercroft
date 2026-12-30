# Stolen Mac — what to do, in order

There are two Macs: this one and the M4 mini. This covers losing either, and
parts of it apply to a lost phone — worth knowing, because the phone is the
device you will be reading this on.

It lives in a public repository deliberately. A runbook you can only read on the
machine that was stolen is useless. For the same reason there is nothing secret
in this file — no key identifiers, no account addresses, no passwords. Keep it
that way.

## Why losing the mini is the worse of the two

Because FileVault is off and auto-login is on (see
[new-mac-checklist.md](new-mac-checklist.md) §1), the login keychain is unlocked
from boot. A thief has to crack nothing — whatever the keychain holds is
readable, and whatever the mini was signed into is still live. So the bias
throughout is **revoke**, not merely change a password.

What the mini actually ends up holding:

| Item | Where it lives | How bad |
|---|---|---|
| App Store Connect **private key** (`.p8`) | `~/.appstoreconnect/private_keys/` | Can upload builds to your app |
| **Distribution certificate** + its private key | login keychain | Can sign builds as you |
| Its own SSH key and git credentials | `~/.ssh/`, git credential helper | Can push to the repository |
| Chrome profile | Chrome's data | Saved passwords, live Google session |
| Trae login token | `~/.trae/trae-jwt-token` | A live IDE session |
| Microsoft 365 sign-in | Office apps | One device seat on the subscription |
| `supabase_config.json` | repository root | **Harmless.** The anon key already ships inside the app |
| `appstore_config.json` | repository root | Key *identifiers* only — no secret |

The `.p8` and the distribution certificate are the only two that can harm anyone
other than you: they let someone ship a build to your users. Those come first.

## Ten minutes now, before it happens

- Write down both Macs' **serial numbers**, and which Apple ID the mini uses. Find My and any insurance claim need them, and you cannot read a serial off a machine you no longer have.
- Check the mini appears in **Find My** (System Settings → Apple ID → Find My → Find My Mac → on).
- Keep your **second factor on your phone**, not on the mini. Two-factor is a property of the account, not a setting on a machine — but the authenticator app that produces the codes does live on a device, and if that device is the mini, the thief holds your second factor and every step below gets harder. Keep backup codes in a password manager as well.
- Do **not** copy this Mac's `~/.ssh/id_ed25519` **private** key to the mini. Give the mini its own key pair, so revoking one leaves the other working.

## On the day, in this order

### 1. Find My — while it is still on a network

At `icloud.com/find` or in the Find My app:

1. **Mark as Lost** — locks the machine and displays a message.
2. **Erase This Mac** — this only reaches a machine that is on a network, so it is the one genuinely time-critical step in this list.
3. Note the time you did it, for the insurer.

### 2. Revoke the signing keys

- **App Store Connect** → Users and Access → Integrations → App Store Connect API → **revoke** the key the mini held.
- **Developer portal** → Certificates, Identifiers & Profiles → Certificates → **revoke** the Apple Distribution certificate.

Consequence to expect: revoking the certificate invalidates the existing
provisioning profiles, so `newappios.sh` needs a **new** profile, and
`APPSTORE_PROFILE` in that script has to be updated to its new name. Do not
attempt a rebuild before the new certificate and profile are in place — you will
otherwise meet a signing error that looks unrelated.

### 3. Email, because email resets everything below it

- **Google** — change the password, then Security → Your devices → **Sign out of all devices**. Review Third-party apps and remove anything unrecognised, and delete any **app passwords**.
- **Microsoft** — account.microsoft.com → Security → Advanced security options → **Sign out everywhere**. Then Services & subscriptions → **deactivate the stolen device**, which frees the Office seat.

### 4. Apple ID

- Change the password.
- **Remove the mini from the trusted-device list.** A trusted Apple device can approve sign-in prompts, so leaving it there would undermine everything above.
- Revoke **app-specific passwords**; check payment methods and subscriptions.

### 5. GitHub and this repository

- `github.com/settings/tokens` → revoke the token the mini used.
- `github.com/settings/keys` → remove its SSH key. Then the repository → Settings → Deploy keys, same.
- `github.com/settings/sessions` → sign out other sessions.

### 6. Everything else it was signed into

| Service | Action |
|---|---|
| Password manager | Change the master password, revoke the device. This one unlocks the rest — do it early if you use one |
| Chrome | Step 3 signs it out. Also remove the device from Chrome sync |
| Trae | Sign out all sessions, then change the password |
| Cloudflare | If `wrangler` was signed in there, roll the API token and sign out other sessions |
| Supabase | Sign out other sessions. The anon key needs **no** change |
| Sentry | Nothing to do — the DSN is write-only and already public in the app |

### 7. The machine

- Change the mini's account password only if it comes back. While it is gone, nothing depends on it.
- If it **is** recovered: do not trust it. Wipe and reinstall it, and still treat every credential above as compromised even where you already rotated.
- File a police report and notify the insurer — the serial number from the top section is what they will ask for.

## Traps

- A changed password does not end a live session, and does not lock a keychain that was already unlocked. Signing the device out is a separate action, and it is the one that matters.
- Do not rebuild the app before the new certificate and profile exist.
- Do not put fresh keys onto the machine until you have it back and wiped.
