# Energy Dashboard — multi-tenant dashboard (P1 + P2)

Multi-tenant energy dashboard: a customer-facing page in `../site/` plus
Cloudflare Pages Functions in front of Supabase, with pluggable provider
adapters. See [SPEC.md](./SPEC.md).

Zero runtime dependencies — the Worker uses only web-standard APIs
(`fetch`, `crypto.subtle`, `btoa`), and Supabase is reached over PostgREST.

## Layout

```
functions/            Cloudflare Pages Functions (the API)
  _middleware.js      CORS preflight + headers
  api/usage.js        GET  /api/usage            → all provider data
  api/sample.js       POST /api/sample           → record one battery snapshot
  api/project.js      GET/PUT /api/project       → own settings & credentials
  api/admin/projects.js      GET/POST  /api/admin/projects
  api/admin/projects/[id].js PUT/DELETE /api/admin/projects/:id
src/
  adapters/           one file per provider + the registry
    octopus.js        Octopus Energy (energy)
    hanchu.js         Hanchu iESS3 (battery)
    myenergi.js       myenergi / Zappi (EV)
    registry.js       id → adapter lookup
  lib/                crypto, digest, md5, http, supabase, session, providers, auth
test/                 node --test suites
public/               Cloudflare Pages output: a redirect to the customer page
../site/energy-dashboard.html  the customer page (undercroftvault.com/energy-dashboard)
```

## Adding a provider

1. Create `src/adapters/<name>.js` exporting an object `{ id, kind, fetch }`.
2. Register it in `src/adapters/registry.js`.
3. Set a project's `providers.<kind> = { adapter: "<name>", creds: {...} }`.

The page needs no changes.

The Octopus adapter can optionally fetch gas alongside electricity when the
`energy` provider config includes `gasMprn`, `gasSerial`, `gasTariffCode`, and
`gasUnit` (`m3` for cubic-metre readings or `kwh` for meters already reporting
kWh). Gas unit rates and standing charges are fetched from the gas tariff API;
SMETS2 m³ readings are converted to kWh. Octopus gas intervals can lag by a
day or more. Hanchu currently supplies live power readings and daily battery
charge/discharge counters, but not a mapped daily whole-house kWh total.

## Run the tests

```
cd energy-dashboard
npm test
```

## One-off setup

1. **Apply the migration** (adds `energy_projects`, RLS on with no policies):

   ```
   supabase db push
   ```

2. **Install Wrangler** (dev-only): `npm i -D wrangler`

3. **Set the Worker secrets** (see `wrangler.toml` for the four names):
   `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `CREDS_KEY` (the passphrase that
   encrypts credentials — choose a long random string and never lose it),
   `ADMIN_PASSWORD` (installer login).

4. **Run locally**: `npm run dev`

The customer page is [../site/energy-dashboard.html](../site/energy-dashboard.html),
served at `undercroftvault.com/energy-dashboard`. It defaults to
`https://energy-dashboard-708.pages.dev` as the API URL; change that
in the page's connection panel if the Pages project uses a different hostname.
The page stores only the API URL and project token in `localStorage`. Provider
credentials are sent to `/api/project` and encrypted by the Worker before they
reach Supabase.

## API quick reference

All calls need `X-Project-Token`. Admin calls need `X-Admin-Password` instead.

```bash
# Read everything for a project
curl -H 'X-Project-Token: <token>' \
  'http://localhost:8788/api/usage?from=2025-11-01T00:00:00Z&to=2025-12-01T00:00:00Z'

# Create a project (installer)
curl -X POST -H 'X-Admin-Password: <pw>' -H 'Content-Type: application/json' \
  -d '{"customer_name":"Smith","providers":{"energy":{"adapter":"octopus","creds":{"apiKey":"sk_live_…","mpan":"…","serial":"…"}}}}' \
  http://localhost:8788/api/admin/projects
```

A provider that fails is reported inline (`data.<kind>.error`) rather than
failing the whole request.
