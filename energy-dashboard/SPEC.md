# Energy Dashboard — Multi-tenant Spec

Short specs for serving the Octopus/Hanchu dashboard to many customers from
Cloudflare, with credentials held in Supabase and selected by a project token.

> **Status:** P1 (backend) and P2 (token-mode page) are built. Deployment and live
> integration checks remain — see [README.md](./README.md) and `npm test`.

## 1. Goal

- One dashboard, many customers.
- The browser holds **no credentials** — only a **project token**.
- Installer sets a customer up; the customer can later view/edit their own details.
- Not tied to one vendor: energy, EV and battery providers are pluggable.

## 2. Current state (what exists today)

| Piece | Where | Fate |
|---|---|---|
| Dashboard page | `site/octopus-usage.html` | kept for comparison; superseded by the new page |
| Hanchu battery | `tools/hanchu-proxy/hanchu_proxy.py` (local proxy) | retired in favour of a server-side adapter |
| Zappi EV | local proxy on the Mac | same — moves server-side |
| Octopus | called directly from the browser | moves behind the Worker |

## 3. Target architecture

```
Browser (energy-dashboard.html)
  │  GET /api/usage            (header: x-project-token)
  ▼
Cloudflare Pages Function  /api/*
  │  1. validate token → project row
  │  2. decrypt provider creds (KEY is a Worker secret, never in DB)
  │  3. call provider APIs server-side (no CORS, no browser secrets)
  │  4. normalise + cache (KV/edge)
  ▼
Browser receives: { energy:{...}, battery:{...}, ev:{...} }   ← no secrets
```

Why a Worker: removes CORS entirely, hides credentials, and gives one place to
add providers without touching the page.

## 4. Supabase — data model

New table `energy_projects` (RLS **on** with **no policies**, and `anon` /
`authenticated` revoked, so only the service role can touch it):

| column | type | notes |
|---|---|---|
| `id` | uuid | pk, default `gen_random_uuid()` |
| `token` | text | unique, indexed; URL-safe random (32+ chars) |
| `customer_name` | text | display only |
| `installer_id` | uuid | who set it up |
| `providers` | jsonb | `{ energy:{adapter,creds}, ev:{...}, battery:{...} }` |
| `settings` | jsonb | thresholds, manual rates, display prefs |
| `created_at` / `last_used_at` | timestamptz | audit |
| `revoked_at` | timestamptz | disable a token without deleting |

Credentials are AES-GCM ciphertext produced by the Worker (Web Crypto), stored as
`{ v, iv, ct }` inside each provider entry. The passphrase lives **only** as a
Worker secret (`CREDS_KEY`), so a Supabase breach alone exposes no provider
credentials.

Installer accounts: reuse `auth.users` (or a small `installers` table) — see §7.

## 5. Worker API (Cloudflare Pages Functions, `/api/*`)

| route | method | auth | returns |
|---|---|---|---|
| `/api/usage` | GET | token | normalised energy + battery + ev readings |
| `/api/prices` | GET | token | Octopus tariff / unit rates |
| `/api/project` | GET | token | own non-secret settings |
| `/api/project` | PUT | token | update **own** provider creds/settings |
| `/api/admin/projects` | GET/POST | admin password | list / create customers |
| `/api/admin/projects/:id` | PUT | admin password | edit any customer |

All credentials are written server-side so encryption always happens in the Worker.

## 6. Provider adapters

One interface, one file per provider (`functions/_adapters/<name>.ts`):

```ts
export interface EnergyAdapter {
  id: string;                                    // "octopus"
  fetchUsage(creds): Promise<Usage>;
  fetchPrices?(creds): Promise<Prices>;
}
export interface BatteryAdapter { id: string; fetchStatus(creds): Promise<Battery>; }
export interface EvAdapter     { id: string; fetchStatus(creds): Promise<Ev>; }
```

The provider area is the core abstraction: an **energy supplier is itself an
adapter**, so Octopus and any other supplier are interchangeable to the page.

- **Energy (start here):** `octopus` first — it has a good documented API and is
  the most common. Other suppliers differ wildly (e.g. Scottish Power/Scottish
  Energy), so each gets its own adapter later; nothing in the page changes.
- **Battery:** `hanchu` (replaces the local proxy).
- **EV:** `myenergi` (direct to `api.myenergi.net` — **no local proxy**).

Adding a provider = add one adapter file + a key in `providers`; the page is
untouched. Until a supplier has an adapter, it simply has no energy entry.

## 7. Auth model

- **Installer** — hardcoded password for now, checked **server-side only** in the
  Worker (constant in env). Grants admin routes.
- **Customer** — their project token. Grants read of their data and write of
  **their own** creds/settings only.
- Token stored in `localStorage` on the page (no token in the URL/history).
- `revoked_at` gives instant rotation if a token leaks.

## 8. New page

- New file: `site/energy-dashboard.html` — a **separate copy**, so
  `site/octopus-usage.html` stays untouched for side-by-side comparison.
- Behaviour:
  - No token → prompt "Enter project key"; store in `localStorage`.
  - Token present → call `/api/*` instead of hitting providers directly.
  - Existing charts/KPIs/savings cards are reused; only the data source changes.

## 9. Phases

1. **P1 — Backend**: Worker skeleton + **Octopus energy adapter first** (the
   provider abstraction itself), then `hanchu` + `myenergi`; `projects` migration
   + admin create/list endpoints.
2. **P2 — New page**: `site/energy-dashboard.html` in token mode, falling back to
   nothing (page and old page both usable).
3. **P3 — Onboard more suppliers**: add further energy adapters (plus EV/battery)
   on the shared interface — page unchanged.
4. **P4 — Self-service + installer UI**: customer edit own details; installer
   create/rotate; retire the local proxies.

Nothing breaks while we work: `octopus-usage.html` and the local proxies keep
running until P2/P4 land.

## 10. Decisions locked (from Q&A)

- Token lives in `localStorage`.
- Customer **can** view/edit their own data (their data; provider may change).
- **No local proxy** long term — Worker calls provider APIs directly; multiple
  providers supported.
- Installer does the setup and save; the customer receives the key (or can update
  themselves). Installer auth = simple hardcoded password for now.

## 11. Open items

- Which **energy suppliers** to onboard after Octopus, and in what order? Each is
  a separate adapter. (Octopus is first — decided.)
- Should `/api/*` be rate-limited per token? (Octopus/Hanchu have their own limits.)
- Do we ever need the customer to *see* the installer, or is it one-way?
