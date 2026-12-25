# UnderCroft — IHT Modeller and web roadmap

Working task list. Phases 1–3 are built, and so is most of the web work under Phase 4; the rest is not. Tick items off as
they land.

The order below is deliberate: **get the IHT Modeller working in the iOS/Android app first**, because it is the cheapest
thing that has to be built anyway, it needs no auth and no payments, and it proves the model in the place the users
actually are. The web work follows.

---

## Phase 1 — IHT Modeller as a real page in the iOS/Android app

The model was first built and tested as the self-contained page `site/iht-dashboard.html` (26 assertions across the
relief/owner/single-person suites), since retired — see Phase 6. This phase moves it into the app so it persists per
estate, and the Dart port it produced is now the only copy of the rules.

### 1.1 Decide the persistence shape

- [x] Decided: **one JSONB document per estate** rather than one column per field — the plans are a single nested
      object (`owners[]`, `gifts[]`, `assets[]`, `settings{}`) and will keep changing as the rules move. One row per
      estate also means autosave is an upsert on `estate_id`, with no row id to hunt for.
- [x] Decided the **document format is shared** with the web page's Export/Import JSON — same shape, same
      `schema_version`. The page is gone; the shape survives in `lib/models/iht_plan.dart`, and
      `test/iht_calculator_test.dart` still round-trips a plan through it.
- [x] Decided visibility: **any linked member may read it, only owners may write** (the `about_you` / `ad_hoc_data`
      pattern). An executor will need to see the plan; none of them should be quietly re-writing the figures.
      If that is wrong it is a one-line policy change in `0040` — see Open decisions.

### 1.2 Backend

- [x] Migration `supabase/migrations/0040_create_iht_scenarios.sql`: `iht_scenarios` with `estate_id` (UNIQUE),
      `plan jsonb not null default '{}'`, `schema_version int not null default 1`, `created_at`, `updated_at`.
- [x] RLS policies modelled on `0013_create_ad_hoc_data.sql` (select for any linked member, write for owners).
- [x] `schema_version` stored beside the document, so a future shape change can be found by query rather than by
      opening every plan — this is the mistake the page's `normalise()` exists to paper over, and it should not be
      repeated.

### 1.3 App code

- [x] `lib/models/iht_plan.dart` — the document model (`IhtPlan`, `IhtOwner`, `IhtAsset`, `IhtGift`, `IhtSettings`),
      `fromJson` / `toJson` / `normalise`, plus `ihtGbp` money formatting. Named for the document rather than the
      table because it is the page's Export/Import format, not a row.
- [x] `lib/repositories/iht_scenario_repository.dart` — `fetchForEstate` / `save` (upsert), plus the `Provider` and
      `FutureProvider.autoDispose` pair, following `lib/repositories/ad_hoc_data_repository.dart` and reading
      `estateIdProvider`.
- [x] `lib/services/iht_calculator.dart` — **pure Dart port of `compute()`**, no Flutter imports, so it is unit
      testable. This is the single source of truth for the rules, and — the page having been retired — the only copy
      of them.
- [x] Ported the test assertions into `test/iht_calculator_test.dart` (band transfer, taper relief, PET knock-on,
      NRB/RNRB taper, s.567B pension relief, two-owner cap, single-person spouse exemption). Every expected figure was
      taken from running the reference page itself, not hand arithmetic, so the port could not quietly diverge from
      it. Those figures are now the only record of what the rules produced.
- [x] `lib/views/iht_planner_view.dart` — the UI: owners, pensions, residences, cars, savings, gifts, liabilities,
      assumptions, and the outcome panel with the first / second death toggle. Rows are keyed by document id so a
      field cannot lose its text when a sibling row is added or removed.
- [x] All colour comes from `AppPalette.of(context)` — none of the page's hard-coded sage is copied in, so the other
      five schemes and both brightnesses work.
- [x] Autosave on change (700 ms debounce, in-flight writes coalesced), the in-app equivalent of the page's
      `localStorage` autosave.
- [x] **Failed saves are shown; successful ones are not.** There was never a Saving / Saved chip — the plan of record
      said there was, and `_saveState` was set on every load, edit and write but only ever read by `dispose()`. That
      left one hole: after a failure nothing said so, and `dispose()` only flushed a write it thought was *in flight*,
      so leaving the page then dropped the change. `_SaveState` is now `idle` / `owed` / `failed` — named for what the
      write owes rather than for a status line — `dispose()` flushes whenever anything is owed, and a `_SaveFailureBar`
      sits at the top of the page on failure, tappable to retry. Nothing is shown for a save that works, and the public
      build never shows the bar: it has no writes to fail.
- [x] Seed the owners from `about_you` (`lib/models/about_you.dart`) where the names are already recorded — only when
      the plan has never been saved, and only into a blank name, so it can never overwrite a correction.
- [x] A visible **"Estimates only — not advice"** disclaimer, plus a plain-English note that the April 2027 rules and
      the s.567B apportionment are still provisional.

### 1.4 Wiring

- [x] `/iht-planner` route in the `GoRouter` in `lib/main.dart`.
- [x] Entry point on the home dashboard, so the page is findable without knowing the URL.
- [x] Optional: an IHT summary in the print output (`lib/services/estate_print_service.dart` already exists) —
      recomputed from the saved plan with `IhtCalculator.compute`, not read off the screen, and omitted entirely when
      the plan is empty so an unused modeller prints nothing.

### 1.5 Deliberately not built

- **Export / Import JSON in the app.** The plan is persisted per estate in Supabase, so a file is not needed to keep
  it. The page keeps its own Export/Import because it has no account behind it; the app does not need a second copy.
  If a plan ever has to move *into* the app, the shared document format means dropping the page's exported JSON in
  through the API is a `curl` away, and `IhtPlan.fromJson` already accepts it.


---

## Phase 2 — Publish the standalone IHT page — *retired 2026-12-16, see Phase 6*

**Superseded.** The published modeller is now the app's own Flutter view at `iht.undercroftvault.com`, so the HTML page
was deleted and the record below is history. Kept because the reasoning still explains how the format and the rules got
to where they are.

- [x] Deployment: `site/` publishes **automatically via Cloudflare on push** — no workflow or manual
      `wrangler pages deploy` needed. A push to the branch is the deploy.
- [x] Confirm `site/iht-dashboard.html` is reachable at the intended URL — `https://undercroftvault.com/iht-dashboard`
      answered 200 with the 45,609-byte planner; `/iht-dashboard.html` answers **308**, Cloudflare Pages' clean-URL
      redirect to the extensionless path. (Between the app deploy earlier on 2026-12-13 and the hostname fix, this
      page was only reachable from stale edge cache — see *Separate the hostnames* under Phase 4 Slice 1.) Both paths
      now return the 37,482-byte marketing homepage: the page and the file are gone, and the site's catch-all is what
      answers.
- [x] **Import/Export already exists** on the page (Export JSON / Import JSON, plus `localStorage` autosave) — verified
      both round-trip against the shared document format from Phase 1. This caught a real drift: the app had moved the
      pension election onto each pot (`IhtAsset.toBeneficiaries`), while the page still had one global
      `settings.pensionToBeneficiaries` switch that `normalise()` silently dropped on import. The page now uses the
      per-pot switch, so an app → page → app trip keeps each pot's choice. The page's `compute()` was re-run against the
      scenarios the Dart tests pin (£190k pot at the second death: IHT £80,000, income tax £70,933; a £100k pot
      nominated at the first death: chargeable £100,000, transferred NRB £225,000, IHT £120,000) and agrees to the
      penny.
- [x] Check the page at phone width — the rows are `flex-wrap` with 180px-basis fields and the KPI/grid columns collapse
      at 640px, so the row fields stack and the new per-pot switch wraps onto its own line.
- [x] Confirm no secrets, keys or Supabase URLs are present in the page (it should be entirely self-contained) — the only
      script is the page's own inline one: no `src`, no `fetch`/`XHR`, no Supabase URL or key. `localStorage` is the only
      persistence.
- [x] Title / meta description / social preview tags for the published page — `title`, `description`, `og:type/title/
      description/url` and `twitter:card` are all set.

---

## Phase 3 — Link it from the main site page

- [x] Add the IHT Modeller to `site/index.html` — done: a nav link (`IHT Modeller`) and a "A free Inheritance Tax
      modeller" section between "What's inside" and "The parts that aren't admin". `energy-dashboard.html` is still
      not linked from the main page; that is a separate call. On 2026-12-16 both links were repointed at
      `https://iht.undercroftvault.com/`, and the "No account, nothing to sign up for" bullet was reworded — the new
      page stores nothing, so "everything stays in your browser" had stopped being true.
- [x] Match the existing card/section styling and the Sage palette already defined in that page's `:root` — the
      section reuses `.section` / `.section-title` / `.section-lede` / `.panel` / `.trust-list` / `.demo-btn`, so
      there are no new colours or bespoke styles.
- [x] Decide the framing — the copy leads on it being free and needing no account, and the caveat ("estimates only,
      and not advice") sits under the button rather than buried in the footer.

---

## Phase 4 — The web app (the seven slices)

The IHT Modeller (old slice 5) is delivered in Phase 1 — a Flutter page that also happens to prove the web build. The
remaining slices, in order:

| # | Slice | Risk | Depends on |
|---|-------|------|------------|
| 1 | **Web plumbing** — deploy `build/web`; mirror the Pages job in `.github/workflows/deploy-energy-dashboard.yml` | Low | — |
| 2 | **Auth in a browser** — Supabase redirect allow-list, `/login-callback`, session storage, 2FA, lock page | Medium | 1 |
| 3 | **Executor read-only surface** — reuses the existing `role = 'executor'`; this is UI treatment, not a new permissions model | Medium | 1, 2 |
| 4 | **Attachments read / download / print on web** — the executor's main need, and genuinely better on a desk than on a phone | Medium | 2, 3 |
| 6 | **Uploads on web** — the bytes-based picker path already exists in `lib/views/widgets/attachments_section.dart` | Medium | 4 |
| 7 | **Payments / unlock on web** — the real wall: `lib/services/payment_service.dart` returns `unavailable` on web, and App Store Guideline 3.1.1 restricts pointing at an external checkout. Separate decision. | **High** | later |
| 8 | **Desktop desk (wide web)** — the rail + fixed-width content layout for laptop and large desktop screens (see below). Makes the browser build *look right*, not merely work. | Medium | 2, and 4 for attachments in a pane |

### Slice 1 — Web plumbing

- [x] Add a deploy workflow for `build/web` (Pages project + `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID`) —
      `.github/workflows/deploy-web.yml`, mirroring the energy-dashboard job. The Pages project is named by the
      repository variable `CLOUDFLARE_PAGES_PROJECT`, which is **required and deliberately not defaulted**, because a
      wrong guess is silent: `wrangler pages deploy --project-name` creates a project that does not exist, and on
      2026-12-13 the old `|| 'undercroft'` default turned out to be exactly the wrong guess — `undercroft` is the
      **site's** Pages project, so the app was deployed on top of the marketing site (see the hostname item below).
      It also needs `SUPABASE_URL` / `SUPABASE_ANON_KEY` as repository secrets, since `supabase_config.json` is
      gitignored — both **are** set: the bundle the workflow built at `ab7564d` contains
      `https://mpsygpgaakdtlgjzmbtr.supabase.co` and the `sb_publishable_…` anon key.
- [x] Decide the hostname — `app.undercroftvault.com`, as a custom domain on the app's Pages project. A
      subdomain rather than a path, so the Flutter build needs no `--base-href` and the site and the app deploy
      independently.
- [x] **A third hostname for the public modeller** — `iht.undercroftvault.com`, on its own Pages project
      `undercroft-iht-modeller`, built from `lib/main_iht.dart`. See Phase 6.
- [x] **Separate the hostnames, so the site answers on `undercroftvault.com` and the app on its own subdomain.**
      Found and fixed 2026-12-13. The diagnosis, from the Cloudflare dashboard:
  * The Pages project is named **`undercroft`** (`undercroft-7fv.pages.dev` plus three custom domains) and it is
    **Git-connected to `KierenPound/undercroft`** — production branch `main`, automatic deployments on, build output
    directory **`site`**. So the site already publishes itself on every push; a `site/**` workflow is *not* wanted,
    and would only put a second publisher on the same project.
  * The app is in that same project because `CLOUDFLARE_PAGES_PROJECT` was unset and the old `|| 'undercroft'`
    default picked the site's project. Both publishers write a **production** deployment on `main`, and a Pages
    deployment replaces the whole site, so each one erases the other. The workflow ran on the push of `ab7564d`
    (2 h before this check) and the app won: `/` is 1,921 bytes, which is HEAD's `web/index.html` (1,938 bytes) with
    the 18-character `$FLUTTER_BASE_HREF` replaced by `/`, and `/manifest.json` is 916 bytes, matching
    `web/manifest.json` at HEAD exactly. `undercroftvault.com/`, `app.undercroftvault.com/` and
    `undercroft-7fv.pages.dev/` are all byte-identical (SHA-256 `19d04a2e…cdfe`).
  * `/privacy`, `/iht-dashboard` and `/undercroft_demo` still look right only because they are **stale edge-cache
    copies** from before that push — `age: 105824` seconds (≈ 29 h) against a 7-day `s-maxage`, with
    `x-robots-tag: noindex`; adding `?cb=1` returns the app shell, so the files are not in the deployment. Everything
    else returns **200 + the app shell**: `/support`, `/terms`, `/energy-dashboard`, `/octopus-usage`, every `*.html`
    URL, every `site/assets/` image, and any nonsense path.
  * Where that catch-all is defined is **not visible from the repository**: no `_redirects` has ever been tracked,
    and `web/` holds only `index.html`, `manifest.json`, `favicon.png` and `icons/`. Look in the project's latest
    deployment file list before assuming it will disappear by itself. It is not needed by the app either way —
    `lib/main.dart`'s `GoRouter` uses Flutter's default hash strategy (there is no `usePathUrlStrategy()` call), so
    routes live after `/#/` and never reach the server.
  * Done, all in the dashboard: `undercroft` stayed the **site** project and kept `undercroftvault.com`; the app was
    moved to a **new** project, `undercroft-app`, with `app.undercroftvault.com` as its custom domain;
    `CLOUDFLARE_PAGES_PROJECT` was set to that name; and the edge cache was purged. Verified afterwards:
    `undercroftvault.com/` is 37,376 bytes of the marketing homepage, `app.undercroftvault.com/` is the 2,078-byte
    Flutter shell with a 5,128,638-byte `main.dart.js`, and `/iht-dashboard`, `/privacy` and `/support` are all back
    to real site pages.
  * `CLOUDFLARE_PAGES_PROJECT` had to be a repository **variable**, not a secret: `vars.*` and `secrets.*` are disjoint
    namespaces, so the first re-run after the split failed at the guard step because the name had been created under
    *Secrets*. The guard behaved correctly — it stopped the job before wrangler ran, so nothing was overwritten.
  * One thing the fix did **not** change: an unknown path on the site still returns **200 + the marketing homepage**
    (`/nonsense-abc-123` is byte-identical to `/`) rather than a 404. That catch-all belongs to the `undercroft`
    project and predates today. It is cosmetic, but it means a broken link is not obviously broken.
- [x] Confirm the build carries the Supabase defines (`SUPABASE_URL`, `SUPABASE_ANON_KEY`) the way `deploy.sh` does.
      Confirmed against the deployed bundle: `main.dart.js` at `app.undercroftvault.com` contains
      `https://mpsygpgaakdtlgjzmbtr.supabase.co` and the `sb_publishable_...` anon key, so both `--dart-define` flags
      reached the build.
- [x] Smoke-test the app in a browser at `https://app.undercroftvault.com/` — the shell and its `/#/…` routes
      render, and signing in with email and password works inside a browser: the IHT Modeller was used there from an
      iPhone (2026-12-15), in a private tab, with the estate's own owners loaded. The earlier expectation that sign-in
      had to wait for Slice 2 was wrong for that path. What is still Slice 2's is the **emailed-link** leg, because
      `SupabaseService.authRedirectUrl` is the `com.kierenpound.undercroft://` scheme a browser cannot follow.
      Desktop widths are covered by the Slice 8 smoke test below.

### Slice 2 — Auth in a browser

- [ ] Allow-list the web origin in Supabase's redirect URLs.
- [ ] Verify `/login-callback` completes in a browser (it already exists; route it to `/`).
- [ ] Decide session storage: `sessionStorage` (closing the tab logs you out — better on a shared machine) vs
      `localStorage` (convenient, survives restarts).
- [ ] Enable 2FA (Supabase TOTP) for owners — the mitigation for remembered logins.
- [ ] Lock page: cover the UI and require re-auth; add an **idle timeout** and lock on tab-hidden. Be clear it is a
      soft, client-side lock — it stops someone at an unattended laptop, not a determined attacker.
- [ ] Confirm `BiometricLockGate` is not expected to do anything on web (`lib/services/biometric_lock_service.dart`
      returns `false` there).

### Slice 3 — Executor surface on web (read-mostly)

- [ ] Confirm the executor landing experience in a browser.
- [ ] Hide edit affordances for executors (or make the whole web surface read-only).
- [x] Checklist is **already read/write for executors** — `supabase/migrations/0002_allow_executor_checklist_toggle.sql`
      grants UPDATE to both roles (it calls `get_allowed_estate_ids()` with no role filter), and
      `lib/views/widgets/checklist_section.dart` deliberately leaves the tick target live for everyone. Only
      add / rename / delete are owner-only. No change needed.
- [ ] Decide whether the **web** portal keeps that, or is stricter. Note the enforcement difference: hiding the tick in
      the browser is client-side only (executors still hold UPDATE and could write via the API), whereas revoking it in
      RLS would remove it on mobile too.

### Slice 4 — Attachments on web

- [ ] Read, download and print attachments in the browser.
- [ ] Check the signed-URL flow and CORS on the R2 functions in `supabase/functions/`.
- [ ] Watch the video upload cap. **Stale doc:** `0034_set_video_limit_to_50mb.sql` says 50 MB, but the live cap is
      **150 MB** — `maxVideoBytes` / `maxAttachmentBytes` in `lib/repositories/sections_repository.dart` and
      `lib/services/media_storage_service.dart` all read 150 MB. The migration name is historical; the code is truth.

### Slice 6 — Uploads on web

- [ ] `file_picker` / `image_picker` return bytes rather than paths on web — the branch already exists in
      `attachments_section.dart`, so this is mostly verification.
- [ ] No on-device video compression on web (that path is deliberately device-side); decide whether it matters.

### Slice 7 — Payments

- [ ] Decide the shape before building: IAP inside the app only, or Stripe on web. Guideline 3.1.1 governs whether a
      web purchase may unlock inside the iOS app, and 3.1.3(b) is the multi-platform rule that applies.

### Slice 8 — Desktop desk (wide web)

Slices 1–4 make the app *work* in a browser; this one makes it *look right* on a laptop or desktop. A direct port of
the phone layout strands one 900px-wide column in well over a thousand pixels of empty space — the diagnosis Kieren
arrived at first, and confirmed by rendering it. The fix is a different **shell** for wide screens; no section changes
behaviour, and the phone layout is untouched.

Design agreed 2026-12-14/15 and previewed as a throwaway mockup, then deleted once signed off (never committed).
Settled details:

- **Left rail, 260px, fixed**, listing all 12 dashboard entries in dashboard order (Readiness first, owners only), each
  keeping its existing section colour as a letter badge. The rail replaces the phone's 12-card grid, and that is what
  frees the width. Rail labels must stay on one line at 260px.
- **Top strip** = shield + wordmark on the left, then Print / Settings / Sign out on the right, as icons with labels.
  There is no `AppBar` to inherit at this width. Print keeps its present "print the whole estate" behaviour.
- **One fixed-width, centred content column**, 900px, up to 1899px. From **1900px, two panes of 820px**, each with its
  own scroll container. 1900 is where rail + two comfortable columns stop fitting on a 1440px laptop.
- **Jurisdiction is not desk chrome.** It stays in Settings, set once by the owner. The desk only reflects it: the rail
  entry reads `Confirmation` or `Probate`, and must re-render if the setting changes while the desk is open.
- **Song for the page stays at the bottom of its section**, as it is today.
- **Media uses the extra width** — photos, the letter video and song artwork render larger than a phone thumbnail.
- Out of scope: remembering open sections between visits, bookmarkable pane URLs, user-resizable panes, and any
  iPad/tablet layout. A narrow browser window falls back to the existing single-column phone layout.

- [x] **Pull the chrome out of the section views.** Each view now takes a `bool embedded` (default `false`): it
      returns its inner body unwrapped when `embedded`, and keeps its `Scaffold`/`AppBar` otherwise, so phone, tablet
      and pushed-route rendering are untouched. Done for `section_detail_view`, `my_letter_view`, `my_songs_view`,
      `iht_planner_view`, `ad_hoc_data_view`, `who_to_notify_list_view` and `who_to_notify_detail_view`.
- [x] Build the rail and the host: `lib/views/desk_view.dart` — a fixed 260px rail, the focused-pane state, and the
      1900px breakpoint (`DeskView.twoPaneMinWidth`). `RootHome` picks the desk above 1200px on web, else the phone
      dashboard.
- [x] Mount the four route-backed sections in a pane instead of pushing a route: `who-to-notify`, `my-songs`,
      `ad-hoc-data`, `iht-planner`. Who to Notify expands the organisation detail in place (an expanding `_EntryCard`
      that embeds `WhoToNotifyDetailView(embedded: true)`); the pushed route still exists for the phone layout.
- [x] **Focus indicator** on the focused pane: a 2px section-coloured edge plus a "Focused" pill in the pane header.
      The rail loads into whichever pane has focus, and a narrowing window falls back focus to pane 0.
- [x] Convert sections: done in one pass. The `embedded` flag defaults to `false`, so mobile rendering is unchanged —
      the risk the incrementality guarded against.
- [ ] Smoke-test at real widths: 1440 and 1512 (single column), 1920 and 2240 (two panes), and a narrow window
      falling back to the phone layout. (`flutter analyze` clean; a `flutter build web` compile check confirms the
      web build. Visual width check still to do in a browser.)
- [x] The `desk_mockup.html` demo was deleted after sign-off — it was a design reference, not a deliverable. The
      settled design above is the spec.

---

## Phase 5 — Ship the revised app to the Play Store and the App Store — *App Store approved 2026-12-20*

**Done.** Both stores went in on 2026-12-19. Apple completed the iOS review the next day, and both listings are now
live. Nothing below is outstanding.

| Store | Build | State |
|---|---|---|
| App Store | `1.0.2 (61)` | Live — approved 2026-12-20, submitted 12:58 the day before — [apps.apple.com/app/undercroft/id6830135667](https://apps.apple.com/app/undercroft/id6830135667) |
| Play | `1.0.2 (60)` + Data safety | Live — [play.google.com/store/apps/details?id=com.kierenpound.undercroft](https://play.google.com/store/apps/details?id=com.kierenpound.undercroft) |
| App Store | `1.0.3 (67)` | **Not shipped** — TestFlight since 2026-12-25 (`./newappios.sh --beta`). (66) added contact import, (67) gives iPad and the unfolded Duo the desk layout. Not submitted for review |
| Play | `1.0.3 (66)` | **Not shipped** — built locally 2026-12-25 (`./deploy.sh`), not uploaded; the Data safety form must be amended first (see below) |

Submission ID `926d03b4-0620-4a89-b5c0-e191cdca42e4`, one item: App Version 1.0.2 for iOS.

State to resume from, if one comes back rejected:

- The two build numbers diverged, and that is expected rather than a mistake. Android went up as `1.0.2+60`, read from
  `pubspec.yaml`; iOS became `+61` because `./newappios.sh` bumps the build number itself on a successful upload, and
  commits that bump. The stores advance independently — do not resync them.
- A rejection would be metadata-level, not binary-level: both uploads passed each store's own validation.
- Play's internal-testing **email list would not save** — "Your changes couldn't be saved" on typed addresses, and the
  same failure on CSV upload, across two browsers and several retries, which points at the session rather than the
  input. Internal testing was therefore left with no testers and the release was promoted straight to production
  instead. `~/Downloads/undercroft_testers.csv` holds the single address for another attempt; sign out of Play Console
  and back in before retrying.
- The App Store listing's Support URL now points at `undercroftvault.com/support`, and its Marketing URL at
  `undercroftvault.com`. The Support URL previously pointed at `crabkingslair.com/support`, which resolves but belongs
  to a different brand — the listing, the privacy policy and the Play listing now agree.
- The App Store's Notes and What's New are pasted from `testing/app_store_review_notes.md` §1 and §7.1, and the demo
  credentials are `apple_owner@test.com` / `test1234`.

- [x] Bump `version` in `pubspec.yaml` — done, to `1.0.2+60` for the Android build; `newappios.sh` took iOS to
      `1.0.2+61` on its own.
- [x] Populate the demo account's estate with an IHT plan, so the new page has content a reviewer can see — the
      `Apple Test` estate has 9 sections, 31 checklist items, and a plan holding assets, liabilities and gifts, so the
      modeller opens on real figures rather than an empty plan.
- [x] Update `testing/app_store_review_notes.md` with a short IHT Modeller paragraph — done: it is an
      estimate rather than advice, the April 2027 rules and the s.567B apportionment are still
      provisional, and the modeller is free and ungated.
- [x] **App Privacy (App Store Connect):** the declarations match §6.1, including **Financial Info → Other Financial
      Info** — the plan holds assets, liabilities, gifts and pension values, which is squarely "other financial
      information". Linked to the user; **not** used for tracking.
- [x] **Play Console → Data safety:** the same data type, **Financial info → Other financial info** —
      collected, not shared, encrypted in transit, deletable in-app via "Delete my account". The
      paste-ready row is in `testing/app_store_review_notes.md` §6.2.
- [x] Confirm the still-outstanding Sentry declaration (Crash Data / Diagnostics) is in **both** forms,
      and that the [privacy policy](https://undercroftvault.com/privacy) names Sentry — it does, and as of this
      revision the policy also names the IHT figures, photos and media capture, and the YouTube embed. Verified by
      fetching the live URL, not just by reading
      [site/privacy.html](file:///Users/kierenpound/Developer/UnderCroft/site/privacy.html): the reviewer reads the
      published copy, and `site/` only reaches that host on a push to `main`.
- [x] Android: build the signed App Bundle (`android/RELEASE_SIGNING.md`; key from
      `android/key.properties`), upload to Play Console, staged rollout — `1.0.2 (60)`, promoted to
      production at 100%.
- [x] iOS: archive and upload to App Store Connect, then submit for review — `1.0.2 (61)`.
- [x] Content / age rating: **unchanged.** App Store Connect raised its new age-ratings banner ("answers aren't
      required until Jan 15, 2027, unless you are submitting a new version"), but App Information already answered
      everything it asks, so there was nothing to change and no Save to make.
- [x] Check the store listing copy and screenshots still describe what the app does — the screenshots carried over
      from `1.0.1` unchanged. A modeller screenshot was considered and deliberately skipped: adding one to a single
      display size risks an uneven set, the populated demo estate shows the page live to the reviewer, and it belongs
      in a full screenshot refresh rather than a single swap. The modeller is called out in What's New instead.
- [x] Confirm no new permissions are declared (`ios/Runner/Info.plist`, `AndroidManifest.xml`) — the IHT work adds
      none. The existing photo library, camera and microphone prompts are unchanged, and the app still does not use
      location.
- [ ] **Next Play release — amend Play's store notes for contact import.** The Android build now requests
      `READ_CONTACTS` when a contact field's "Import" button opens the device picker (without it Android returns the
      name only), so Play's *Data safety* form and its Contacts declaration need reviewing before the next Android
      upload. Nothing is needed for the App Store: a picked contact becomes ordinary estate data and the address book
      is never read in bulk, so its App Privacy form stays as it is. Wording to reuse is in
      `testing/app_store_review_notes.md` §6.3 and §1.

---

## Phase 6 — The public modeller as the app's own view — *built 2026-12-16*

The HTML page (Phase 2) was retired in favour of reusing `IhtPlannerView`, so the tax rules exist once. Live at
**`iht.undercroftvault.com`**. The reasoning, in one line: a second implementation of the rules was the real cost, and
the app is where the figures should be kept; the page is the shop window, and it says so.

- [x] `lib/main_iht.dart` — a second entry point with **no Supabase, no router, no auth**. The sign-in redirect that
      gates the app lives in `lib/main.dart`'s `GoRouter`, and this build never constructs a router, so there is nothing
      to bypass. The view's own failure paths already behave correctly with no repository behind them: `_load()` catches
      and falls back to `IhtPlan.fresh()`, `_write()` returns early when there is no estate, and the owner-name and
      jurisdiction seeds swallow their own errors — so the only new code is the entry point and the notice.
- [x] Read the theme directly (`AppTheme.light()`) rather than through `ThemeController`, so `SharedPreferences` is not
      pulled into the bundle for a per-device colour preference that means nothing to a visitor.
- [x] `IhtPlannerView` gained a `standalone` flag: a `_SaveNotice` hoisted **above the fold** ("Nothing here is saved —
      install the UnderCroft app to keep your figures"), the folded intro card's "Everything is saved to this estate as
      you type" suppressed, and the **"Clear this model" menu dropped** — the page starts blank every visit, so there
      is no model to clear and no estate to clear it from.
- [x] The notice **is the page's call to action**: the whole box is a link to `undercroftvault.com`, whose first screen
      carries the App Store and Google Play buttons, opened with `launchUrl` in a **new tab** — handing the page over
      would throw away figures that are stored nowhere. The link phrase is underlined with a trailing `open_in_new`
      icon, and the whole box is tappable because four words are a small target on a phone.
- [x] Pages project `undercroft-iht-modeller`; custom domain `iht.undercroftvault.com` attached in the dashboard, which
      is the only place it could be done — the Mac has a wrangler login but no Cloudflare API token. Verified answering
      200.
- [x] **Built alongside the app** in `.github/workflows/deploy-web.yml`: after the app's own deploy, the same job builds
      `-t lib/main_iht.dart` — deliberately **without** the Supabase defines, which is the point of the build — and
      deploys it to `undercroft-iht-modeller`. It runs second because a Flutter web build always writes to `build/web`.
- [x] `site/index.html` links to `https://iht.undercroftvault.com/` (both the nav link and the section button), and
      `site/iht-dashboard.html` is deleted. No `_redirects` rule: the retired path falls through to the site's catch-all
      and returns the homepage, which is left as it is.
- [x] Comments that called the deleted page the reference implementation were rewritten: `iht_calculator.dart`,
      `iht_plan.dart`, `iht_planner_view.dart` (two), `iht_calculator_test.dart`, `iht_outcome_lines_test.dart`, and the
      note in migration `0040`.
- [ ] Measure the page over a throttled 4G connection. The figures below are computed, not measured. `main.dart.js`
      gzips to 851,627 bytes and `canvaskit.wasm` to 2,929,717, so the cold critical path is ≈3.8 MB gzip — about **74×**
      the **50,806 bytes** of the HTML page it replaced. The script's wider sweep of `build/web` (5,379,250 bytes,
      counting `skwasm.wasm`, which this build never loads) puts a cold first load at ≈3.6 s on 4G and ≈0.4 s on 5G.
      Accepted on the grounds that visitors are on phones on wifi or 5G and the page is free and gives real
      information.
- [ ] Look at it at desktop width on a Mac. The view is built for a phone and no desk shell (Slice 8) is mounted here,
      so a wide window gives one centred column rather than a broken layout — but it has not been looked at.

---

## Platform hardening (do alongside, not as a separate project)

- [ ] Replace unconditional `import 'dart:io';` with conditional imports where the file has a web path. Note: this
      **compiles** fine for web today — the risk is a runtime `UnsupportedError` from `Platform.isXYZ`, not a build
      failure.
- [ ] Audit the existing `kIsWeb` guards for the code paths nothing has exercised yet.

---

## Open decisions

- [ ] IHT plan visibility: owner-only, or shared with executors?
- [ ] Whether the web portal mirrors the app (executors can tick the checklist) or is strictly read-only — and if
      strictly, whether that is honest, given enforcement would be client-side only.
- [ ] Session storage policy on web, and what the lock actually is. `sessionStorage` (closing the tab logs you out) is
      nearly equivalent to the "lock button" idea on its own; a lock page adds little on top of it. Note both are
      client-side and stop an unattended laptop, not a determined attacker.
- [ ] **Desk: which section it opens on** — Readiness (the app's first dashboard entry, owner-only) or What to Do First
      (what the mockup showed). *Current build opens on **What to Do First** (`DeskView._initialPanes`).*
- [ ] **Desk: what the second pane holds** above 1900px — a second section, as mocked up, or the same section's
      secondary content (attachments, notes, song) beside the steps. *Current build opens pane 2 on **Who to Notify**.*
- [ ] **Desk: owners, executors, or both.** The executor is the more obvious beneficiary of a desk, but Slice 3
      (hiding edit affordances) is unbuilt, and Readiness does not exist for them. *Current build shows both, with
      Readiness in the rail for owners only.*
- [ ] Desk: confirm the 1900px two-pane threshold, or tune it after seeing it on a 16" MacBook (2056px). *Kept at
      **1900px** for now.*
- [ ] Payments: IAP only, or Stripe on web too.
- [ ] Who maintains the rules — the April 2027 regime and the still-provisional s.567B apportionment both need an
      owner.
