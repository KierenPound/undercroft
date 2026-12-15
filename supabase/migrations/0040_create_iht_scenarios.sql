-- 0040_create_iht_scenarios.sql
--
-- Storage for the Inheritance Tax & Income Tax planner: one plan per estate.
--
-- The document is held whole in `plan` as JSONB rather than being shredded into
-- columns, because it is a single form the owner fills in and the app only ever
-- reads or writes it as a whole. The shape of that JSON is the one the
-- standalone page (`site/iht-dashboard.html`, since retired) exported and
-- imported, kept as it was so a document from it still loads without
-- translation. Comment only — this migration has already been applied.
--
-- One row per estate: the UNIQUE constraint on `estate_id` is what lets the app
-- upsert on autosave instead of hunting for a row id.
--
-- Mirrors the about_you / ad_hoc_data pattern: any linked member may read,
-- only owners may write.

CREATE TABLE IF NOT EXISTS public.iht_scenarios (
    iht_scenario_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    estate_id       uuid NOT NULL UNIQUE REFERENCES public.estates(id) ON DELETE CASCADE,
    -- Kept beside the document so a future shape change can be found by query
    -- rather than by opening every plan.
    schema_version  integer NOT NULL DEFAULT 1,
    plan            jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at      timestamptz NOT NULL DEFAULT now(),
    updated_at      timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_iht_scenarios_estate_id
    ON public.iht_scenarios(estate_id);

GRANT ALL ON public.iht_scenarios TO authenticated;
GRANT SELECT ON public.iht_scenarios TO anon;
GRANT ALL ON public.iht_scenarios TO service_role;

ALTER TABLE public.iht_scenarios ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS iht_scenarios_select_any_linked ON public.iht_scenarios;
CREATE POLICY iht_scenarios_select_any_linked ON public.iht_scenarios
    FOR SELECT
    TO anon, authenticated
    USING ( estate_id IN (SELECT public.get_allowed_estate_ids()) );

DROP POLICY IF EXISTS iht_scenarios_owner_insert ON public.iht_scenarios;
CREATE POLICY iht_scenarios_owner_insert ON public.iht_scenarios
    FOR INSERT
    TO authenticated
    WITH CHECK ( estate_id IN (SELECT public.get_allowed_estate_ids('owner')) );

DROP POLICY IF EXISTS iht_scenarios_owner_update ON public.iht_scenarios;
CREATE POLICY iht_scenarios_owner_update ON public.iht_scenarios
    FOR UPDATE
    TO authenticated
    USING ( estate_id IN (SELECT public.get_allowed_estate_ids('owner')) )
    WITH CHECK ( estate_id IN (SELECT public.get_allowed_estate_ids('owner')) );

DROP POLICY IF EXISTS iht_scenarios_owner_delete ON public.iht_scenarios;
CREATE POLICY iht_scenarios_owner_delete ON public.iht_scenarios
    FOR DELETE
    TO authenticated
    USING ( estate_id IN (SELECT public.get_allowed_estate_ids('owner')) );
