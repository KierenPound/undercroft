// Fill these in before deploying. Nothing here is a secret.
//
// The Supabase anon key is designed to be shipped in the browser — that is what
// "anon" means. What protects the data is row-level security in the database
// (supabase/01_schema.sql) plus Cloudflare Access in front of the whole site
// (see README.md). Never put a service_role key in this file.

export const SUPABASE_URL = 'https://mpsygpgaakdtlgjzmbtr.supabase.co';

export const SUPABASE_ANON_KEY =
  'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im1wc3lncGdhYWtkdGxnanptYnRyIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTEyOTY4NDIsImV4cCI6MjEwNjg3Mjg0Mn0.KUYfeNM_3tNW-H3ftSgdfHvJAtbPbI95-M077nNFq-U';

// The deployed short-link Worker, e.g.
//   https://campsite-shortlink.your-name.workers.dev
//
// Leave it empty and the Add form still works for full Google Maps URLs and
// postcodes; only maps.app.goo.gl links will be rejected. See worker/.
export const SHORT_LINK_WORKER = '';
