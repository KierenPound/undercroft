// Scotland campsites — map, pins and the Add form.
//
// Two decisions worth knowing before you read:
//
//  * Pins are HTML markers rather than a MapLibre symbol layer. A symbol layer
//    would be faster with thousands of pins, but it cannot hold an <img>, and
//    the hover card wants a photo.
//  * The base map is OpenStreetMap data as vector tiles, with every label
//    removed so the names on the map are only ever ours. No key, no sign-up and
//    no billing, which is the whole point of not using Google here. See
//    README.md for why it is built that way, and how to host the tiles yourself.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { SUPABASE_URL, SUPABASE_ANON_KEY, SHORT_LINK_WORKER } from './config.js';

const BUCKET = 'campsite-photos';

// The browser compresses to these before anything leaves the machine. 600px is
// about the width of the hover card, so anything larger is wasted bytes.
const MAX_WIDTH = 600;
const WEBP_QUALITY = 0.75;
const MAX_SOURCE_BYTES = 25 * 1024 * 1024;

// Hosts whose short links need a round trip to the Worker to expand. Google
// Maps gives you one of these when you use Share, and a full URL when you copy
// the address bar — the latter needs no help at all.
const SHORT_LINK_HOSTS = new Set(['maps.app.goo.gl', 'goo.gl', 'g.co']);

// --------------------------------------------------------------------------
// Map furniture
// --------------------------------------------------------------------------

// A label-free basemap, so the only place names on the map are the ones this
// file puts there.
//
// The standard OpenStreetMap tiles draw their own labels, and being part of the
// picture they cannot be moved or hidden — they simply sat underneath ours and
// doubled every city up: "Glasgow" twice, a few pixels apart, at two different
// sizes.
//
// Two hosted label-free rasters have been tried here and both ended badly. The
// second, CARTO's, stopped serving maps without an API key and stopped in the
// worst way: every tile still answered 200, carrying an "API KEY REQUIRED"
// watermark instead of a map. A raster tile is a picture of a map, so neither
// that failure nor a fix for it is visible from this side.
//
// Vector tiles do not have that problem. A vector style's text is a layer, so a
// label-free map is that style with the symbol layers left out — a line of code
// rather than a favour from a vendor, and it renders sharper and costs less
// bandwidth into the bargain. These come from OpenFreeMap, who ask for no key
// and no sign-up, drawing data built by OpenMapTiles.
//
// If OpenFreeMap ever gates its tiles the same way, the style fails to load and
// the map falls back to PLAIN_STYLE: no base map, but pins, hover cards, the
// form and everything else still work. README.md covers hosting the tiles
// yourself on Cloudflare R2, which removes the third party entirely.
//
// Bright rather than the Positron style next to it, on colour alone: Positron's
// land is rgb(242,243,240) and its sea rgb(194,200,202), which is near enough
// the same tone that the whole west coast reads as one grey slab. Bright keeps
// the cream land but makes the sea blue and the woodland green, and is the
// closest of the three to the CARTO Voyager map this replaced. The two are
// otherwise interchangeable — swap the URL and nothing else changes.
const BASEMAP_STYLE_URL = 'https://tiles.openfreemap.org/styles/bright';

// What the map shows until that style arrives, and what it keeps if it never
// does. Bright's land colour, so the swap is not a flash of another colour.
const PLAIN_STYLE = {
  version: 8,
  sources: {},
  layers: [
    { id: 'background', type: 'background', paint: { 'background-color': '#f8f4f0' } },
  ],
};

// Bright draws relief, water, woodland, buildings, roads and boundaries across
// ninety-odd layers, and puts every name it knows into one of its twenty-five
// symbol layers. Drop those and nothing is left that can write on the map.
//
// Sprites and glyphs go with them: both exist only to draw a symbol, and
// fetching fonts that nothing will use is just a slower page.
//
// Attribution is required, by OpenFreeMap, OpenMapTiles and OpenStreetMap
// alike. It is set here rather than in the map constructor because the sources
// arrive with the style.
function withoutLabels(style) {
  style.layers = style.layers.filter((layer) => layer.type !== 'symbol');
  delete style.sprite;
  delete style.glyphs;
  style.sources.openmaptiles.attribution =
    '&copy; <a href="https://openfreemap.org">OpenFreeMap</a>, ' +
    '&copy; <a href="https://www.openmaptiles.org">OpenMapTiles</a>, ' +
    '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>';
  return style;
}

// Every place name on the map comes from one of the two lists below. The
// basemap labels nothing, so a name appears only because there is a line here.
//
// The first six were the brief. The rest fill in what that left: the west coast,
// Royal Deeside, the Outer Hebrides, and the south-west, which is the part of
// the country most people skip because it is not on the way to anywhere.
//
// These are HTML markers, so nothing declutters them: two names close together
// simply overprint, at every zoom. At zoom 6 the closest pair is Perth/Dundee,
// at about twenty pixels; then Aberdeen/Ballater. Everything else has room.
const CITIES = [
  { name: 'Glasgow', lat: 55.8642, lng: -4.2518 },
  { name: 'Ayr', lat: 55.4586, lng: -4.6292 },
  { name: 'Perth', lat: 56.395, lng: -3.4308 },
  { name: 'Dundee', lat: 56.462, lng: -2.9707 },
  { name: 'Aberdeen', lat: 57.1497, lng: -2.0943 },
  { name: 'Inverness', lat: 57.4778, lng: -4.2247 },
  { name: 'Oban', lat: 56.4152, lng: -5.4714 },
  { name: 'Fort William', lat: 56.8198, lng: -5.1052 },
  { name: 'Peebles', lat: 55.6517, lng: -3.1894 },
  { name: 'Portpatrick', lat: 54.8416, lng: -5.1194 },
  { name: 'Stornoway', lat: 58.209, lng: -6.3867 },
  { name: "John o' Groats", lat: 58.6373, lng: -3.0689 },
  { name: 'Ballater', lat: 57.0487, lng: -3.0389 },
];

// Islands, named for themselves rather than for a town on them, so these sit at
// the middle of the island. Arran and Mull are both close to the mainland town
// opposite — Ayr and Oban — and at zoom 6 the whole of Arran is only about
// twenty pixels wide, so they crowd a little there and separate as you zoom in.
const ISLANDS = [
  { name: 'Skye', lat: 57.27, lng: -6.2 },
  { name: 'Mull', lat: 56.45, lng: -6.15 },
  { name: 'Arran', lat: 55.575, lng: -5.25 },
];

const CAMPERVAN_SVG = `
<svg viewBox="0 0 44 34" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
  <path d="M3 26V13a3.5 3.5 0 0 1 3.5-3.5H25V26Z" fill="#2f6f4f"/>
  <path d="M25 9.5h7.6L39 17.6V26H25Z" fill="#245c41"/>
  <rect x="7" y="13.5" width="7.5" height="6" rx="1.4" fill="#e4f0e8"/>
  <rect x="17.5" y="13.5" width="5.5" height="6" rx="1.4" fill="#e4f0e8"/>
  <rect x="28" y="14.5" width="6.5" height="5.5" rx="1.4" fill="#e4f0e8"/>
  <circle cx="11.5" cy="26.5" r="4" fill="#20211f"/>
  <circle cx="11.5" cy="26.5" r="1.5" fill="#9aa09b"/>
  <circle cx="31.5" cy="26.5" r="4" fill="#20211f"/>
  <circle cx="31.5" cy="26.5" r="1.5" fill="#9aa09b"/>
</svg>`;

// --------------------------------------------------------------------------
// Elements
// --------------------------------------------------------------------------

const panel = document.getElementById('panel');
const panelPhoto = document.getElementById('panel-photo');
const panelName = document.getElementById('panel-name');
const panelCoords = document.getElementById('panel-coords');
const panelNotes = document.getElementById('panel-notes');
const panelPlace = document.getElementById('panel-place');
const panelEdit = document.getElementById('panel-edit');
const panelDelete = document.getElementById('panel-delete');

const dialog = document.getElementById('form-dialog');
const form = document.getElementById('add-form');
const nameInput = document.getElementById('f-name');
const urlInput = document.getElementById('f-url');
const clearUrl = document.getElementById('clear-url');
const postcodeInput = document.getElementById('f-postcode');
const notesInput = document.getElementById('f-notes');
const photoInput = document.getElementById('f-photo');
const dropZone = document.getElementById('drop');
const preview = document.getElementById('preview');
const coordsHint = document.getElementById('coords');
const formStatus = document.getElementById('form-status');
const saveButton = document.getElementById('save');
const formTitle = document.getElementById('form-title');
const toastEl = document.getElementById('toast');

const supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY);

// --------------------------------------------------------------------------
// Small helpers
// --------------------------------------------------------------------------

// Everything a visitor types goes through here before it is put in an innerHTML
// string. There is no login, so anything stored is untrusted input.
function esc(value) {
  return String(value ?? '').replace(
    /[&<>"']/g,
    (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c],
  );
}

function truncate(text, max) {
  const s = String(text ?? '').trim();
  if (s.length <= max) return s;
  return `${s.slice(0, s.lastIndexOf(' ', max) || max).trimEnd()}…`;
}

let toastTimer;
function toast(message) {
  toastEl.textContent = message;
  toastEl.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    toastEl.hidden = true;
  }, 4000);
}

function formatCoords(lat, lng) {
  return `${lat.toFixed(4)}, ${lng.toFixed(4)}`;
}

function hostOf(raw) {
  try {
    return new URL(raw).hostname.toLowerCase();
  } catch {
    return null;
  }
}

function photoUrl(path) {
  if (!path) return null;
  return supabase.storage.from(BUCKET).getPublicUrl(path).data.publicUrl;
}

// Used when a photo is replaced or its pin is deleted. Failure is logged rather
// than raised: the row is already right by then, and a stranded object costs a
// few kilobytes, while a rollback would cost the edit.
async function removePhotoObject(path) {
  if (!path) return;
  const { error } = await supabase.storage.from(BUCKET).remove([path]);
  if (error) console.warn('Could not delete the old photo:', error.message);
}

// --------------------------------------------------------------------------
// Reading a Google Maps link
// --------------------------------------------------------------------------

// Google puts coordinates in a Maps URL in three or four different shapes
// depending on how the link was made. Order matters: !3d/!4d is the marker's
// own position, while /@lat,lng is only where the map happened to be centred.
function parseGoogleMapsUrl(raw) {
  if (!raw) return null;
  const s = String(raw).trim();

  const patterns = [
    /!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)/, // the place itself
    /@(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)/, // the viewport centre
    /[?&](?:q|query|center|ll|daddr|destination)=(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)/i,
    /^(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)$/, // typed by hand
  ];

  for (const re of patterns) {
    const m = s.match(re);
    if (!m) continue;
    const lat = Number(m[1]);
    const lng = Number(m[2]);
    if (Number.isFinite(lat) && Number.isFinite(lng) && Math.abs(lat) <= 90 && Math.abs(lng) <= 180) {
      return { lat, lng };
    }
  }
  return null;
}

// A maps.app.goo.gl link only reveals where it points by following a redirect,
// which the browser will not let us read across origins. The Worker does it.
async function expandShortLink(url) {
  if (!SHORT_LINK_WORKER) return null;
  try {
    const res = await fetch(`${SHORT_LINK_WORKER}?url=${encodeURIComponent(url)}`);
    if (!res.ok) return null;
    const body = await res.json();
    return typeof body?.url === 'string' ? body.url : null;
  } catch {
    return null;
  }
}

// postcodes.io is free, keyless and good enough to place a van in a village.
async function lookupPostcode(input) {
  const compact = String(input ?? '').replace(/\s+/g, '');
  if (!compact) return null;
  try {
    const res = await fetch(`https://api.postcodes.io/postcodes/${encodeURIComponent(compact)}`);
    if (!res.ok) return null;
    const body = await res.json();
    const result = body?.result;
    if (!result) return null;
    return { lat: result.latitude, lng: result.longitude };
  } catch {
    return null;
  }
}

// --------------------------------------------------------------------------
// Photo handling
// --------------------------------------------------------------------------

function toBlob(canvas, type, quality) {
  return new Promise((resolve) => canvas.toBlob(resolve, type, quality));
}

// Downscale and re-encode in the browser, so a 4 MB phone photo becomes a
// ~40 KB thumbnail before it touches the network.
//
// This decodes through an <img> rather than createImageBitmap on purpose:
// browsers apply EXIF orientation to an <img> by default, and without that
// every portrait photo of a campsite arrives on its side.
async function compressImage(file) {
  if (!file || !file.type.startsWith('image/')) {
    throw new Error('That file is not an image.');
  }
  if (file.size > MAX_SOURCE_BYTES) {
    throw new Error('That image is too big to process in the browser — try a smaller one.');
  }

  const objectUrl = URL.createObjectURL(file);
  try {
    const img = new Image();
    img.src = objectUrl;
    await img.decode();

    const scale = Math.min(1, MAX_WIDTH / img.naturalWidth);
    const width = Math.max(1, Math.round(img.naturalWidth * scale));
    const height = Math.max(1, Math.round(img.naturalHeight * scale));

    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    canvas.getContext('2d').drawImage(img, 0, 0, width, height);

    // WebP is the target. Browsers that cannot encode it quietly hand back a
    // PNG instead, and a PNG of a photo is enormous — so fall back to JPEG.
    let blob = await toBlob(canvas, 'image/webp', WEBP_QUALITY);
    if (!blob || blob.type !== 'image/webp') {
      blob = await toBlob(canvas, 'image/jpeg', WEBP_QUALITY);
    }
    if (!blob) throw new Error('Could not process that image.');

    return { blob, width, height };
  } finally {
    URL.revokeObjectURL(objectUrl);
  }
}

let stagedPhoto = null;

function clearStagedPhoto() {
  if (stagedPhoto) URL.revokeObjectURL(stagedPhoto.url);
  stagedPhoto = null;
  preview.hidden = true;
  preview.removeAttribute('src');
  photoInput.value = '';
}

async function stagePhoto(file) {
  try {
    const { blob, width, height } = await compressImage(file);
    clearStagedPhoto();
    stagedPhoto = { blob, url: URL.createObjectURL(blob) };
    preview.src = stagedPhoto.url;
    preview.hidden = false;
    setStatus(`Photo ready — ${width}×${height}, ${Math.round(blob.size / 1024)} KB.`);
  } catch (err) {
    clearStagedPhoto();
    setStatus(err.message, true);
  }
}

// --------------------------------------------------------------------------
// The map
// --------------------------------------------------------------------------

const map = new maplibregl.Map({
  container: 'map',
  style: PLAIN_STYLE,
  center: [-4.5, 56.9],
  zoom: 6,
  minZoom: 4,
  maxBounds: [
    [-14, 53],
    [3, 62],
  ],
  attributionControl: { compact: true },
});

// Swapped in the moment it arrives, which is usually before the pins are. The
// markers are HTML, so a style change does not disturb them or the place names
// drawn below.
fetch(BASEMAP_STYLE_URL)
  .then((response) => {
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    return response.json();
  })
  .then((style) => map.setStyle(withoutLabels(style)))
  .catch((err) => {
    // Left on the plain background. A line in the console rather than a
    // message on screen: the campsites are the point of the page and they all
    // still work.
    console.warn(`Base map unavailable (${err.message}); showing a plain background.`);
  });

map.addControl(new maplibregl.NavigationControl({ showCompass: false }), 'top-left');
map.addControl(new maplibregl.ScaleControl({ unit: 'metric' }), 'bottom-left');

const hoverPopup = new maplibregl.Popup({
  closeButton: false,
  closeOnClick: false,
  offset: 22,
  maxWidth: '240px',
  className: 'hover-popup',
});

let markers = [];

function drawPlaces() {
  const add = (place, kind) => {
    const el = document.createElement('div');
    el.className = `place-label place-label--${kind}`;
    el.textContent = place.name;
    new maplibregl.Marker({ element: el, anchor: 'center' })
      .setLngLat([place.lng, place.lat])
      .addTo(map);
  };

  CITIES.forEach((city) => add(city, 'city'));
  ISLANDS.forEach((island) => add(island, 'island'));
}

function showHover(site) {
  const photo = photoUrl(site.photo_path);
  const note = truncate(site.notes, 80);

  hoverPopup
    .setLngLat([site.lng, site.lat])
    .setHTML(
      `<div class="hover-card">
         ${photo ? `<img src="${esc(photo)}" alt="">` : ''}
         <div class="hover-name">${esc(site.name)}</div>
         ${note ? `<div class="hover-note">${esc(note)}</div>` : ''}
       </div>`,
    )
    .addTo(map);
}

function hideHover() {
  hoverPopup.remove();
}

// The pin the panel is showing. Edit and Delete act on this, and it is cleared
// with the panel so neither can fire against a pin that is no longer on screen.
let panelSite = null;

function openPanel(site) {
  panelSite = site;
  const photo = photoUrl(site.photo_path);

  if (photo) {
    panelPhoto.src = photo;
    panelPhoto.hidden = false;
  } else {
    panelPhoto.removeAttribute('src');
    panelPhoto.hidden = true;
  }

  panelName.textContent = site.name;
  panelCoords.textContent = formatCoords(site.lat, site.lng);
  panelNotes.textContent = site.notes?.trim() || 'No notes yet.';

  if (site.google_url) {
    panelPlace.href = site.google_url;
    panelPlace.hidden = false;
  } else {
    panelPlace.hidden = true;
  }

  panel.hidden = false;
}

function closePanel() {
  panel.hidden = true;
  panelSite = null;
}

function drawSites(sites) {
  markers.forEach((marker) => marker.remove());
  markers = [];

  sites.forEach((site) => {
    const el = document.createElement('button');
    el.type = 'button';
    el.className = 'van-marker';
    el.setAttribute('aria-label', site.name);
    el.innerHTML = CAMPERVAN_SVG;

    el.addEventListener('mouseenter', () => showHover(site));
    el.addEventListener('mouseleave', hideHover);
    el.addEventListener('focus', () => showHover(site));
    el.addEventListener('blur', hideHover);
    el.addEventListener('click', (event) => {
      event.stopPropagation();
      hideHover();
      openPanel(site);
    });

    markers.push(
      new maplibregl.Marker({ element: el, anchor: 'bottom' })
        .setLngLat([site.lng, site.lat])
        .addTo(map),
    );
  });
}

async function loadSites() {
  const { data, error } = await supabase
    .from('campsites')
    .select('*')
    .order('created_at', { ascending: true });

  if (error) throw new Error(error.message);
  return data ?? [];
}

async function refresh() {
  try {
    drawSites(await loadSites());
  } catch (err) {
    toast(`Could not load campsites: ${err.message}`);
  }
}

// --------------------------------------------------------------------------
// Add or edit a campsite
// --------------------------------------------------------------------------

// The row the form is changing, or null when it is adding a new one.
let editingSite = null;
let pickedCoords = null;
let pickedMarker = null;
let picking = false;

function setStatus(message, isError = false) {
  formStatus.textContent = message ?? '';
  formStatus.classList.toggle('is-error', Boolean(isError));
}

function setCoordsHint(coords, source) {
  if (!coords) {
    coordsHint.hidden = true;
    coordsHint.textContent = '';
    return;
  }
  coordsHint.hidden = false;
  coordsHint.textContent = `Location: ${formatCoords(coords.lat, coords.lng)} — from the ${source}.`;
}

urlInput.addEventListener('input', () => {
  const coords = parseGoogleMapsUrl(urlInput.value);
  if (coords) {
    setCoordsHint(coords, 'link');
  } else if (coordsHint.textContent.includes('link')) {
    setCoordsHint(null);
  }
});

// The bin beside it. ⌘A / Ctrl+A does not reliably select the whole of that
// field, so this empties it outright — and drops the hint with it when the hint
// came from the link, which is what emptying the field by hand would do.
clearUrl.addEventListener('click', () => {
  urlInput.value = '';
  if (coordsHint.textContent.includes('link')) setCoordsHint(null);
  urlInput.focus();
});

document.getElementById('add').addEventListener('click', () => openForm());

document.getElementById('cancel').addEventListener('click', closeForm);
document.getElementById('panel-close').addEventListener('click', closePanel);

// Escape closes a <dialog> on its own, which would leave the picking state and
// the row being edited behind. `cancel` fires only for that, never for an
// explicit .close() from closeForm, so there is no loop.
dialog.addEventListener('cancel', closeForm);

// Edit and Delete act on whichever pin the panel is showing. The site is read
// into a local first, because closePanel() clears panelSite.
panelEdit.addEventListener('click', () => {
  const site = panelSite;
  if (!site) return;
  closePanel();
  openForm(site);
});

panelDelete.addEventListener('click', async () => {
  const site = panelSite;
  if (!site) return;
  if (!confirm(`Delete "${site.name}"? This cannot be undone.`)) return;

  panelDelete.disabled = true;
  try {
    const { error } = await supabase.from('campsites').delete().eq('id', site.id);
    if (error) throw new Error(error.message);
    await removePhotoObject(site.photo_path);
    closePanel();
    await refresh();
    toast(`Deleted ${site.name}.`);
  } catch (err) {
    toast(`Could not delete ${site.name}: ${err.message}`);
  } finally {
    panelDelete.disabled = false;
  }
});

// The panel opens over the map and can cover the pin you just clicked, so its
// heading doubles as a grip: drag it out of the way. The heading only, so the
// notes still scroll, the text still selects and the buttons still press — and
// not in the compact layout, where the panel is pinned to the screen's edge as
// a sheet and moving it would only fight the stylesheet.
//
// The drag writes --panel-x / --panel-y rather than left and top, which leaves
// the stylesheet in charge of the default corner and lets the sheet override
// win on a narrow screen even after the panel has been moved.
let panelGrab = null;

panelName.addEventListener('pointerdown', (event) => {
  if (event.button !== 0 || !window.matchMedia('(min-width: 621px)').matches) return;
  const rect = panel.getBoundingClientRect();
  panelGrab = { x: event.clientX - rect.left, y: event.clientY - rect.top };
  panel.style.setProperty('--panel-x', `${rect.left}px`);
  panel.style.setProperty('--panel-y', `${rect.top}px`);
  panelName.setPointerCapture(event.pointerId);
  panelName.classList.add('is-dragging');
  event.preventDefault();
});

panelName.addEventListener('pointermove', (event) => {
  if (!panelGrab) return;
  const rect = panel.getBoundingClientRect();
  const maxX = Math.max(8, window.innerWidth - rect.width - 8);
  const maxY = Math.max(8, window.innerHeight - rect.height - 8);
  const x = Math.min(Math.max(8, event.clientX - panelGrab.x), maxX);
  const y = Math.min(Math.max(8, event.clientY - panelGrab.y), maxY);
  panel.style.setProperty('--panel-x', `${x}px`);
  panel.style.setProperty('--panel-y', `${y}px`);
});

function endPanelGrab(event) {
  if (!panelGrab) return;
  panelGrab = null;
  panelName.classList.remove('is-dragging');
  if (panelName.hasPointerCapture(event.pointerId)) panelName.releasePointerCapture(event.pointerId);
}

panelName.addEventListener('pointerup', endPanelGrab);
panelName.addEventListener('pointercancel', endPanelGrab);

document.getElementById('choose').addEventListener('click', () => photoInput.click());
photoInput.addEventListener('change', () => {
  const file = photoInput.files?.[0];
  if (file) stagePhoto(file);
});

dropZone.addEventListener('dragover', (event) => {
  event.preventDefault();
  dropZone.classList.add('is-over');
});
dropZone.addEventListener('dragleave', () => dropZone.classList.remove('is-over'));
dropZone.addEventListener('drop', (event) => {
  event.preventDefault();
  dropZone.classList.remove('is-over');
  const file = event.dataTransfer?.files?.[0];
  if (file) stagePhoto(file);
});

// Screenshots are the obvious way to add a photo here, so paste has to work.
document.addEventListener('paste', (event) => {
  if (!dialog.open) return;
  const item = [...(event.clipboardData?.items ?? [])].find((i) => i.type.startsWith('image/'));
  if (!item) return;
  event.preventDefault();
  stagePhoto(item.getAsFile());
});

document.getElementById('pick').addEventListener('click', () => {
  picking = true;
  dialog.close();
  map.getCanvas().style.cursor = 'crosshair';
  toast('Click the map to drop the pin, then save.');
});

map.on('click', (event) => {
  // Markers live inside the map container, so a click on one reaches this
  // handler too. Without this the panel would open and immediately close.
  if (event.originalEvent?.target?.closest?.('.van-marker')) return;

  if (picking) {
    picking = false;
    map.getCanvas().style.cursor = '';

    pickedCoords = { lat: event.lngLat.lat, lng: event.lngLat.lng };
    pickedMarker?.remove();
    const el = document.createElement('div');
    el.className = 'pending-marker';
    pickedMarker = new maplibregl.Marker({ element: el }).setLngLat(event.lngLat).addTo(map);

    setCoordsHint(pickedCoords, 'map');
    dialog.showModal();
    return;
  }
  closePanel();
});

// The form is cleared when it is *opened*, not when it is closed. "Pick on the
// map" closes the dialog to get it out of the way, and clearing on close would
// throw away the name and notes the moment you reached for the map.

function resetForm() {
  form.reset();
  clearStagedPhoto();
  setStatus('');
  setCoordsHint(null);
  pickedCoords = null;
  pickedMarker?.remove();
  pickedMarker = null;
}

// One entry point for both jobs: with a site it edits that pin, without one it
// adds a new pin.
function openForm(site = null) {
  editingSite = site;
  resetForm();

  if (site) {
    formTitle.textContent = 'Edit campsite';
    saveButton.textContent = 'Save changes';
    nameInput.value = site.name ?? '';
    urlInput.value = site.google_url ?? '';
    notesInput.value = site.notes ?? '';
    setCoordsHint({ lat: site.lat, lng: site.lng }, 'saved pin');

    // The existing photo is shown but deliberately not staged. Nothing is
    // uploaded, so the stored path survives an edit that only changes notes.
    const photo = photoUrl(site.photo_path);
    if (photo) {
      preview.src = photo;
      preview.hidden = false;
    }
  } else {
    formTitle.textContent = 'Add a campsite';
    saveButton.textContent = 'Save campsite';
  }

  dialog.showModal();
  nameInput.focus();
}

function closeForm() {
  dialog.close();
  // Not resetForm(): "Pick on the map" closes the dialog mid-edit, and the
  // typed name and notes have to survive that. Only the picking state is torn
  // down, so an abandoned pin is not left sitting on the map.
  editingSite = null;
  pickedCoords = null;
  pickedMarker?.remove();
  pickedMarker = null;
}

// Coordinates, in descending order of trustworthiness. A pin dropped by hand
// wins outright: it only exists because "Pick on the map" was pressed, so it is
// the most recent and most deliberate answer there is — and without that, an
// edit that re-picks a spot would silently keep the old coordinates from the
// prefilled link. After it: what the link says, then what the short link
// resolves to, then the postcode.
async function resolveLocation() {
  if (pickedCoords) return { ...pickedCoords, source: 'map' };

  const rawUrl = urlInput.value.trim();

  const fromLink = parseGoogleMapsUrl(rawUrl);
  if (fromLink) return { ...fromLink, source: 'link' };

  const host = hostOf(rawUrl);
  if (host && SHORT_LINK_HOSTS.has(host)) {
    if (!SHORT_LINK_WORKER) {
      throw new Error(
        'Short Google links need the Cloudflare Worker. Paste the full address-bar URL instead.',
      );
    }
    const expanded = await expandShortLink(rawUrl);
    const fromShort = parseGoogleMapsUrl(expanded);
    if (fromShort) return { ...fromShort, source: 'short link' };
  }

  const fromPostcode = await lookupPostcode(postcodeInput.value);
  if (fromPostcode) return { ...fromPostcode, source: 'postcode' };

  throw new Error('No location found. Paste a fuller Google Maps link, add a postcode, or pick on the map.');
}

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  setStatus('');

  const name = nameInput.value.trim();
  if (!name) {
    setStatus('Give it a name first.', true);
    nameInput.focus();
    return;
  }

  const site = editingSite;
  saveButton.disabled = true;
  try {
    setStatus('Working out where that is…');
    let coords;
    try {
      coords = await resolveLocation();
    } catch (err) {
      // Changing a name or a note must not require re-stating where the pin is,
      // so an edit with nothing new to geolocate keeps the position it has.
      if (!site) throw err;
      coords = { lat: site.lat, lng: site.lng };
    }

    // Kept unless a new photo is staged, so an edit cannot blank a photo by
    // accident.
    let photoPath = site?.photo_path ?? null;
    let replacedPath = null;
    if (stagedPhoto) {
      setStatus('Uploading the photo…');
      const extension = stagedPhoto.blob.type === 'image/webp' ? 'webp' : 'jpg';
      const path = `${crypto.randomUUID()}.${extension}`;
      const { error } = await supabase.storage.from(BUCKET).upload(path, stagedPhoto.blob, {
        contentType: stagedPhoto.blob.type,
        cacheControl: '31536000',
      });
      if (error) throw new Error(`Photo upload failed: ${error.message}`);
      replacedPath = photoPath;
      photoPath = path;
    }

    setStatus('Saving…');
    const row = {
      name,
      lat: coords.lat,
      lng: coords.lng,
      google_url: urlInput.value.trim() || null,
      notes: notesInput.value.trim() || null,
      photo_path: photoPath,
    };

    const { error } = site
      ? await supabase.from('campsites').update(row).eq('id', site.id)
      : await supabase.from('campsites').insert(row);
    if (error) throw new Error(error.message);

    // Only once the row is safely changed. The other person may be looking at
    // the old photo right now, and a row pointing at a missing object is worse
    // than a few orphaned kilobytes.
    if (replacedPath) await removePhotoObject(replacedPath);

    closeForm();
    closePanel();
    await refresh();
    toast(site ? `Updated ${name}.` : `Added ${name}.`);
  } catch (err) {
    setStatus(err.message, true);
  } finally {
    saveButton.disabled = false;
  }
});

// --------------------------------------------------------------------------

drawPlaces();
refresh();
