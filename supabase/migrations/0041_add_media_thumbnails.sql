-- 0041: Add thumbnail object keys alongside every stored media original.
--
-- Each media row now carries a small JPEG preview under `thumbs/`. Lists and
-- cards load that preview first; the full-size original under `originals/` is
-- only fetched when the item is opened or played.
--
-- The columns are nullable: rows written before this migration leave them
-- NULL, and so does any upload whose preview could not be built, on web as
-- well as mobile. The app normalises NULL to the empty string, so the UI logic
-- stays uniform.

ALTER TABLE public.attachments
    ADD COLUMN IF NOT EXISTS thumbnail_path text;

ALTER TABLE public.utility_details
    ADD COLUMN IF NOT EXISTS thumbnail_path text;

ALTER TABLE public.sections
    ADD COLUMN IF NOT EXISTS video_thumbnail_path text;

ALTER TABLE public.about_you
    ADD COLUMN IF NOT EXISTS passport_thumbnail_path text;

ALTER TABLE public.about_you
    ADD COLUMN IF NOT EXISTS licence_thumbnail_path text;
