# undercroft

The UnderCroft estate-preparation app, and the websites and local tools that go
with it. One repository because they share a Supabase project, a Cloudflare
account and a single set of deploy scripts — not because they share a build.
Each folder ships on its own, or not at all.

---

## The app

| Path | What it is |
|---|---|
| `lib/` | Flutter source. `main.dart` is the app; `main_iht.dart` is a second entry point with no account and nothing saved, behind the public IHT modeller. |
| `test/` | Flutter tests, run by the web workflow on every push. |
| `android/`, `ios/`, `macos/`, `linux/`, `windows/`, `web/` | Platform shells. `web/` is the browser build's shell, not a website of its own. |
| `supabase/migrations/` | The database, in numbered order (`0001` … `0041`). |
| `supabase/functions/` | Edge functions: store verification, R2 upload/download/delete URLs, ticket and artwork email, estate review reminders. |
| `assets/` | Fonts, default images, the test video list. |

---

## The websites

All on Cloudflare Pages. `site/` is Git-connected with `site` as its build
output directory, so a push to `main` publishes it; the others are published by
the workflows in `.github/workflows/`.

| Path | Serves | Published by |
|---|---|---|
| `site/` | `undercroftvault.com` — marketing, support, terms, privacy, the energy dashboard's customer page, and the deep-link association file | Cloudflare, on push |
| `energy-dashboard/` | The API behind `undercroftvault.com/energy-dashboard`: Pages Functions in front of Supabase, with one adapter each for Octopus, myenergi and Hanchu. See its own `SPEC.md` and `README.md` | `deploy-energy-dashboard.yml` |
| `scotland-campsites/` | Nothing yet — a shared campsite map for two people, on **its own** Supabase project, deliberately kept away from the app's. See its own `README.md` | not yet deployed |

The app's own web builds go up from `lib/`, not from a folder here:
`deploy-web.yml` publishes the app to `app.undercroftvault.com` and the public
IHT modeller to `iht.undercroftvault.com`.

---

## Local tools

Nothing here is deployed or part of a build. Each one runs on this Mac.

| Path | What it is |
|---|---|
| `photo-scanner/` | Turns one flatbed scan into separate, straightened photos — eSCL to the scanner, Google Drive for the results. |
| `photo-review/` | A browser for the photo archive, merging Drive and the SSD into one tree so photos can be sorted and moved. |
| `tools/hanchu-proxy/` | Local proxy for the Hanchu battery's API. |
| `demo_guide/` | The scripted app walkthrough used for demos, and the studio page for editing it. |
| `claude_testing/` | The storage and RLS test scripts from the independent review, with their evidence. |

---

## Scripts

Run these from Terminal.app, not the IDE: signing needs the login keychain,
which a sandboxed agent cannot reach.

| Script | What it does |
|---|---|
| `deploy.sh` | Menu: install on a cabled device (iOS or Android APK), or build the signed App Bundle for Play Console. `--beta` adds the developer tools. |
| `newappios.sh` | Archive, export and upload to App Store Connect. Bumps the build number and commits `pubspec.yaml` itself. |
| `scripts/generate_ios_local_xcconfig.sh` | Writes `ios/Flutter/Local.xcconfig` from the local Supabase config. |

---

## Where the decisions are written down

| Path | |
|---|---|
| `ROADMAP.md` | The phase-by-phase record. The closest thing to a design history; start here. |
| `UNDERCROFT_DESIGN_PRINCIPLES.md` | The rules the app is built to. |
| `MONETISATION.md` | What is paid, what is free, and the state of the store verification. |
| `RESULTS.md` | The storage and RLS test run, pass by pass. |
| `testing/` | Reviewer notes for both stores, test plans, and the independent review documents. |
| `README.md` in each website folder | How that site is set up, and its own caveats. |

---

## Conventions

- **British English** in comments, copy and commit messages.
- **Secrets stay out of the repository.** `supabase_config.json`,
  `appstore_config.json` and `ios/Flutter/Local.xcconfig` are gitignored, and
  the workflows read the same values from repository secrets. Never commit a
  `service_role` key or a store API key.
- **Builds and git writes go through Terminal.app.** See
  `.trae/rules/ignore_builds.md` for why, and for the rest of the file-handling
  rules.
