# Scotland campsites

A shared map of Scottish campsites for two people. Pins are campervans; hover
one for a name, photo and note preview; click for the full note, a link out to
Google Maps for directions and reviews, and the buttons to edit or delete it.
Anyone who has the URL can add a campsite by pasting a Google Maps link, and can
change or remove anyone else's.

No build step, no framework, no bundler. Three static files and a database.

---

## What's here

| Path | What it is |
|---|---|
| `index.html` | The page. Map, pin card, Add form. |
| `app.js` | Map setup, the Google link parser, image compression, Supabase calls. |
| `styles.css` | All styling. |
| `config.js` | Your Supabase project and Worker URL. **Fill this in.** |
| `_headers` | `noindex` and a content-security policy for Cloudflare Pages. |
| `supabase/01_schema.sql` | Table, row-level security, photo bucket. |
| `supabase/02_seed.sql` | Four starter campsites, so the map isn't empty. |
| `worker/short-link.js` | Expands `maps.app.goo.gl` links. Optional. |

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
npx wrangler deploy
```

Put the resulting `https://campsite-shortlink.<you>.workers.dev` into
`SHORT_LINK_WORKER` in `config.js`. Then set `ALLOWED_ORIGIN` in
`worker/wrangler.toml` to your Pages address and deploy once more, so the
endpoint can't be called from anywhere else.

### 4. Cloudflare Pages

Either connect the repo, or upload the folder directly:

```
npx wrangler pages deploy . --project-name scotland-campsites
```

No build command, no output directory — it's all static.

### 5. Put Cloudflare Access in front (do this)

This is the step that actually makes the thing private. **Zero Trust →
Access → Applications → Add an application → Self-hosted**, point it at your
Pages domain, and add a policy allowing your two email addresses. Free for up
to 50 users.

Without it, the URL is the only thing between your campsite list and the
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

## Swapping the base map

The OpenStreetMap raster tiles in `OSM_STYLE` need no key, which is why they're
the default. They're also the plainest thing here. To get vector tiles:

1. Build a Protomaps extract for Scotland into a `.pmtiles` file, drop it in
   R2, and point `OSM_STYLE` at it. Self-hosted, no key, no rate limits.
2. Or point `style` at any hosted vector style, and remember to add its origin
   to `connect-src` in `_headers`.

Either way the pins, labels and popups are unaffected — they're HTML markers
drawn on top, not part of the map style.
