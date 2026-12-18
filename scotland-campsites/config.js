// Fill these in before deploying. Nothing here is a secret.
//
// The Supabase anon key is designed to be shipped in the browser — that is what
// "anon" means. What protects the data is row-level security in the database
// (supabase/01_schema.sql) plus Cloudflare Access in front of the whole site
// (see README.md). Never put a service_role key in this file.

export const SUPABASE_URL = 'https://YOUR-PROJECT.supabase.co';

export const SUPABASE_ANON_KEY = 'YOUR-ANON-KEY';

// The deployed short-link Worker, e.g.
//   https://campsite-shortlink.your-name.workers.dev
//
// Leave it empty and the Add form still works for full Google Maps URLs and
// postcodes; only maps.app.goo.gl links will be rejected. See worker/.
export const SHORT_LINK_WORKER = '';
