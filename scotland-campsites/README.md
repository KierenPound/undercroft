# Campsite planner

A shared map of UK campsites for two people, opening on Scotland and reaching
down over England and Wales. Pins are campervans; hover one for a name, photo and
note preview; click for the full note, a link out to the campsite's own Google
listing when one was saved, and the buttons to edit or delete it. Several cards
can be open at once, and each one can be dragged about the map — but they are not
remembered, so a reload starts with an empty screen. Anyone who has the URL can
add a campsite by pasting a Google Maps link, and can change or remove anyone
else's.

No build step, no framework, no bundler. Three static files and a database.

---

## What's here

| Path | What it is |
|---|---|
| `public/index.html` | The page. Map, pin card, Add form. |
| `public/app.js` | Map setup, the Google link parser, image compression, Supabase calls. |
| `public/styles.css` | All styling. |
| `public/config.js` | Your Supabase project and Worker URL. **Fill this in.** |
| `public/_headers` | `noindex` and a content-security policy for Cloudflare. |
| `wrangler.jsonc` | Names the deploy target and points it at `public/`. |
| `supabase/01_schema.sql` | Table, row-level security, photo bucket. |
| `supabase/02_seed.sql` | Four starter campsites, so the map isn't empty. |
| `worker/short-link.js` | Expands `maps.app.goo.gl` links. Optional. |

The site lives in `public/` because a deploy publishes a directory whole, and only
`public/` is published. That is what keeps this README, both SQL files and the
Worker's source off the web — verified, not assumed: `README.md` on the live site
returns a 404.

---

## Setup

### 1. A new Supabase project

**Not the UnderCroft project.** The anon key lives in the page source, so
anything behind it is effectively public. Keep it well away from real data.

Create a project, open the SQL editor, and run `supabase/01_schema.sql`, then
`supabase/02_seed.sql`. That gives you the `campsites` table, the policies, and
a public `campsite-photos` bucket.

### 2. Fill in `config.js`

Project Settings → API gives you the URL and the `anon` key. Paste both.

Leave `SHORT_LINK_WORKER` empty for now if you like — everything works except
`maps.app.goo.gl` links, which is the one link shape Google's Share button
gives you. Copying the address bar instead sidesteps it entirely.

### 3. The short-link Worker (optional but recommended)

```
cd worker
npx wrangler deploy --config wrangler.toml
```

`--config` is doing real work there, and it is the one trap in this folder.
Wrangler looks for a config file upward as well as in the working directory, so a
plain `npx wrangler deploy` from `worker/` finds the site's `wrangler.jsonc` one
level up and redeploys the **site** — reporting success, leaving the Worker
untouched.

Put the resulting `https://campsite-shortlink.<you>.workers.dev` into
`SHORT_LINK_WORKER` in `config.js`, and set `ALLOWED_ORIGIN` in
`worker/wrangler.toml` to the site's address so the endpoint can't be called from
anywhere else. Set the origin before the first deploy if you know it by then.

One caveat before you rely on it: Google rate-limits requests from datacentre IPs,
so the expansion can answer with a `google.com/sorry/` challenge instead of the
real link — observed while setting this up. The Add form then reports that it
can't read the link, and pasting the address bar out of Google Maps still works.

### 4. Cloudflare

Create the project once — from the dashboard, or from here, which also does the
first upload:

```
npx wrangler deploy
```

Run it from this folder, not from the repository root. It reads `wrangler.jsonc`,
which names the project and points at `./public`; there is no build command and
no output directory, because it is all static.

The project is a Worker rather than an older-style Pages project. Cloudflare's
CLI creates new projects through one path now, Pages having become part of
Workers, so what you get is a Worker with an assets directory and no script of
its own. Nothing here depends on that, beyond the name on the dashboard page and
the dashboard path below.

Then attach the hostname: **Workers & Pages → scotland-campsites → Settings →
Domains & Routes → Add → Custom domain**, and enter
`campsites.undercroftvault.com`. Cloudflare will write the DNS record itself —
the domain is already a zone in the same account — and issue the certificate.

After that, `.github/workflows/deploy-scotland-campsites.yml` redeploys on any
push that touches this folder, using the same two Cloudflare secrets the other
workflows use. It can also be run by hand from the Actions tab.

### 5. Put Cloudflare Access in front (do this)

This is the step that actually makes the thing private. **Zero Trust → Access
controls → Applications → Add public hostname**, and give it
`campsites.undercroftvault.com`. Then add a policy: **Allow**, **Include**,
**Emails**, and your two addresses. The login method is Cloudflare's own one-time
PIN, the default for a new Zero Trust organisation, so there is nothing to
configure — if the PIN email never arrives, look under **Zero Trust →
Integrations → Identity providers**.

The PIN is asked for once per *session*, and a session lasts as long as the
application's **Session duration** — 24 hours by default, up to a month. Left at
the default, the two of you are emailed a new code daily, which reads as the site
having forgotten you. Set it to **1 month** on the application itself —
**Access → Applications → campsites.undercroftvault.com → Session duration** —
and it is one code a month each. Do it per application rather than on the global
**Settings → Authentication** setting, which is "Same as application session
timeout" and so follows the application anyway; changing it globally would drag
every Access app (the Immich tunnel among them) to a month with it. The change
applies to the next login, so the current session keeps however long it already
had.

Two things that are easy to get wrong:

- The project also answers on
  `scotland-campsites.kieren-m-pound.workers.dev`. Access on the custom domain
  alone leaves that URL as an open door to the same files, so either turn the
  Worker URL off under **Domains → Worker URL**, or protect both hostnames.
- Without Access, the URL is the only thing between your campsite list and the
  internet, and the `noindex` tag only asks crawlers politely.

---

## Photos: Supabase Storage or R2?

**Use Supabase Storage.** That's what the code does, and for this it's the
right call.

| | Supabase Storage (used) | Cloudflare R2 |
|---|---|---|
| Extra services | None — same project as the data | A Worker to sign or accept uploads, plus CORS |
| Permissions | Same RLS model as the table | Separate credentials and rules |
| Upload from the browser | One call, `supabase.storage.upload()` | Needs a presigned URL from somewhere, so a Worker |
| Egress cost | Free tier: ~5 GB/month | Free, unlimited |
| Best when | Volume is small | Egress or volume is large |

R2's zero egress fees are its whole selling point, and they matter when you're
serving terabytes. A few dozen 40 KB thumbnails to two people is not that.
Choosing R2 here would add a Worker and a credential pair to save nothing.

The 5 GB Supabase free tier holds roughly 100,000 of these thumbnails. If you
ever approach that, the client-side compression is the thing to retune long
before the storage backend is.

---

## How photos stay small

Everything is compressed in the browser before it is uploaded — canvas resize
to 600px on the long edge, WebP at 0.75 quality. A 4 MB phone photo lands
around 40-60 KB. The Add form tells you the final size once it has processed.

Two details in `compressImage()` that are easy to get wrong:

- It decodes through an `<img>` rather than `createImageBitmap`, because
  browsers apply EXIF orientation to an `<img>` by default. Without that,
  every portrait photo of a campsite arrives sideways.
- If `canvas.toBlob('image/webp')` hands back something that isn't WebP —
  older Safari — it re-encodes as JPEG. A PNG fallback would be several times
  the size.

---

## What the app does and doesn't trust

- Nothing is authenticated, by design. Row-level security allows `select`,
  `insert`, `update` and `delete` to `anon`, and nothing else. This is a shared
  scratchpad rather than a curated list: one of you puts in the first set, the
  other rearranges it, and either can delete what the other added. That is the
  intended behaviour, not an oversight.
- Nothing is attributed, for the same reason. With no sign-in there is no honest
  "who", so the app does not pretend to know.
- All display text is escaped before it goes near an `innerHTML`. The one place
  that isn't is the click panel, which uses `textContent` and is safe by
  construction.
- The short-link Worker allowlists Google hosts at every redirect hop, so it
  can't be turned into a proxy for reaching hosts you didn't intend.

---

## Not built (deliberate, for now)

- **Collections.** Grouping pins into sets — "NC500 sites", "To Skye and Back" —
  is the obvious next step if the map proves useful. It costs a second table, a
  nullable `collection_id` on `campsites`, and a filter in the top bar, and it
  only makes sense once you know whether you'll actually plan by route.
- **Offline use.** Every tile comes off the network.
- **Your own photos on a pin** are supported, but Google's aren't: Google's
  terms require Places content to be shown on a Google map. That's the one
  part of the original brief this design can't do.

## The base map

Tiles come from OpenFreeMap, drawing OpenStreetMap data, and every label is
removed before the map is given a style. That is deliberate rather than a
preference: OpenStreetMap's standard tiles draw their own place names into the
image, and being part of the picture there is no way to move or hide them. Under
our own labels they doubled every city — "Glasgow" twice, a few pixels apart, at
two different sizes.

Which leaves the awkward part: finding someone who renders OpenStreetMap without
text and does not want paying for it. The first fix here was CARTO's
`voyager_nolabels`, and it worked for a while. When the map was next looked at,
it was returning an "API KEY REQUIRED" watermark in a 200 response — no error,
no failed request, just a picture where the map should be. A raster basemap *is*
a picture, so there is nothing in the browser to inspect and nothing to fix from
this side.

Vector tiles are the way out. Their text is a *layer*, so a label-free map is a
normal style with the `symbol` layers dropped — see `withoutLabels()` in
`app.js`. The style is fetched, filtered and handed to `setStyle()`, which also
means attribution is set in code rather than in a vendor's style. `sprite` and
`glyphs` are dropped with the labels, since both exist only to draw a symbol.

So the map's only place names are the one list in `app.js`, `PLACES`. Each entry
carries a `minZoom` — the zoom at which it starts being drawn — and a `kind`
that picks between the town and island styles, with the islands set at the middle
of the island rather than at a town on it. Names come in tiers, so the map fills
in as you zoom rather than arriving as one crowded sheet, and an entry can add a
`labelOffset` to nudge its label clear of a neighbour — Glasgow and Edinburgh
both need one at the opening zoom. To name another place, add a line with the
zoom it should appear at; there is nothing to switch on. They are HTML markers,
so nothing declutters them, which is why the tiers are picked by hand: two names
close together overprint rather than one giving way.

Two things to know if you change the host:

- It must go in **both** `img-src` and `connect-src` in `_headers`. MapLibre
  may load a tile as an image or fetch it, and the wrong one is blocked.
- If the style cannot be fetched, the map falls back to a plain grey background
  and says so in the console. Pins, hover cards and the form all still work, so
  a third party breaking again is an inconvenience rather than an outage.

To remove the third party altogether, host the tiles yourself on Cloudflare R2:
build a [Protomaps](https://protomaps.com) extract for the UK into a
`.pmtiles` file, drop it in R2, and load it through the `pmtiles` protocol.
Self-hosted, no key, no rate limits, and nobody else's policy to keep up with.
`openfreemap.org` also publishes its own tiles if you would rather run them than
borrow them.

Either way the pins, labels and popups are unaffected — they're HTML markers
drawn on top, not part of the map style.
