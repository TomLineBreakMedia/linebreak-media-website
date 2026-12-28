
-- BREAKMATCH
-- Migration 004: Public read access for the Global Map

GRANT SELECT ON
    public.contributors,
    public.locations,
    public.contributor_locations
TO anon;

CREATE POLICY "Public can view approved contributors"
ON public.contributors
FOR SELECT
TO anon, authenticated
USING (
    is_active = true
    AND is_publicly_approved = true
);

CREATE POLICY "Public can view approved contributor locations"
ON public.contributor_locations
FOR SELECT
TO anon, authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.contributors c
        WHERE c.id = contributor_id
        AND c.is_active = true
        AND c.is_publicly_approved = true
    )
);

CREATE POLICY "Public can view populated map locations"
ON public.locations
FOR SELECT
TO anon, authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.contributor_locations cl
        JOIN public.contributors c
            ON c.id = cl.contributor_id
        WHERE cl.location_id = locations.id
        AND c.is_active = true
        AND c.is_publicly_approved = true
    )
);
