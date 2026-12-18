// Expands a Google Maps short link (maps.app.goo.gl/…) into the full URL, so
// the page can read the coordinates out of it.
//
// Why this has to exist at all: the short link only reveals where it points by
// answering with a redirect, and reading the Location header of a cross-origin
// redirect is exactly the thing a browser will not let you do. Something
// server-side has to look, and this is the smallest thing that can.
//
// The catch with any "fetch this URL for me" endpoint is that it becomes a
// proxy for whatever is passed to it — a way to probe hosts the caller cannot
// reach. So the host is allowlisted twice over: the URL handed in must be
// Google, and so must every redirect it answers with. Anything else stops the
// walk and returns what it has.

const ALLOWED_HOSTS = new Set([
  'maps.app.goo.gl',
  'goo.gl',
  'g.co',
  'maps.google.com',
  'www.google.com',
  'google.com',
]);

// Short links usually resolve in one hop, but Google sometimes bounces through
// a consent or country domain first.
const MAX_HOPS = 5;

function isAllowed(hostname) {
  const host = hostname.toLowerCase();
  return (
    ALLOWED_HOSTS.has(host) ||
    host.endsWith('.google.com') ||
    host.endsWith('.google.co.uk')
  );
}

function corsHeaders(origin, env) {
  const configured = (env?.ALLOWED_ORIGIN ?? '*')
    .split(',')
    .map((value) => value.trim())
    .filter(Boolean);

  const allowAny = configured.includes('*');
  const matched = configured.includes(origin);

  return {
    // If an origin is configured and does not match, echo nothing: the browser
    // then blocks the response, which is the intended outcome.
    'Access-Control-Allow-Origin': allowAny ? '*' : matched ? origin : configured[0] ?? '',
    'Access-Control-Allow-Methods': 'GET, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type',
    Vary: 'Origin',
  };
}

function json(body, status, headers) {
  return new Response(JSON.stringify(body), { status, headers });
}

export default {
  async fetch(request, env) {
    const headers = {
      ...corsHeaders(request.headers.get('Origin') ?? '', env),
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
    };

    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers });
    }

    if (request.method !== 'GET') {
      return json({ error: 'Use GET.' }, 405, headers);
    }

    const target = new URL(request.url).searchParams.get('url');
    if (!target) {
      return json({ error: 'Pass the link as ?url=' }, 400, headers);
    }

    let current;
    try {
      current = new URL(target);
    } catch {
      return json({ error: 'That is not a URL.' }, 400, headers);
    }

    if (current.protocol !== 'https:' && current.protocol !== 'http:') {
      return json({ error: 'Only http and https links.' }, 400, headers);
    }

    if (!isAllowed(current.hostname)) {
      return json({ error: 'Only Google Maps links are expanded.' }, 403, headers);
    }

    for (let hop = 0; hop < MAX_HOPS; hop += 1) {
      let response;
      try {
        response = await fetch(current.toString(), {
          redirect: 'manual',
          headers: { 'User-Agent': 'campsites-shortlink/1.0' },
        });
      } catch {
        return json({ error: 'Could not reach that link.' }, 502, headers);
      }

      // Not a redirect: this is where the link actually points.
      if (response.status < 300 || response.status >= 400) break;

      const location = response.headers.get('Location');
      if (!location) break;

      const next = new URL(location, current);
      if (!isAllowed(next.hostname)) break;

      current = next;
    }

    return json({ url: current.toString() }, 200, headers);
  },
};
