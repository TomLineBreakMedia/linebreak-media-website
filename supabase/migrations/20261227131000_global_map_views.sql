
-- BREAKMATCH
-- Migration 003: Public Global Map views

CREATE OR REPLACE VIEW public.public_contributors
WITH (security_invoker = true)
AS
SELECT
    id,
    full_name,
    professional_role,
    sports,
    primary_city,
    primary_country,
    biography,
    profile_photo_url,
    additional_locations
FROM public.contributors
WHERE is_active = true
AND is_publicly_approved = true;

CREATE OR REPLACE VIEW public.public_contributors_by_location
WITH (security_invoker = true)
AS
SELECT
    c.id,
    c.full_name,
    c.professional_role,
    c.sports,
    c.biography,
    c.profile_photo_url,
    l.id AS location_id,
    l.city,
    l.country,
    cl.is_primary
FROM public.contributor_locations cl
JOIN public.contributors c
    ON c.id = cl.contributor_id
JOIN public.locations l
    ON l.id = cl.location_id
WHERE c.is_active = true
AND c.is_publicly_approved = true;

CREATE OR REPLACE VIEW public.public_location_counts
WITH (security_invoker = true)
AS
SELECT
    l.id,
    l.city,
    l.country,
    COUNT(DISTINCT c.id)::integer AS contributor_count
FROM public.locations l
LEFT JOIN public.contributor_locations cl
    ON cl.location_id = l.id
LEFT JOIN public.contributors c
    ON c.id = cl.contributor_id
    AND c.is_active = true
    AND c.is_publicly_approved = true
GROUP BY l.id, l.city, l.country
HAVING COUNT(DISTINCT c.id) > 0;

CREATE OR REPLACE VIEW public.public_map_locations
WITH (security_invoker = true)
AS
SELECT
    l.id,
    l.city,
    l.country,
    l.latitude,
    l.longitude,
    plc.contributor_count
FROM public.locations l
JOIN public.public_location_counts plc
    ON plc.id = l.id
WHERE l.latitude IS NOT NULL
AND l.longitude IS NOT NULL;

GRANT SELECT ON
    public.public_contributors,
    public.public_contributors_by_location,
    public.public_location_counts,
    public.public_map_locations
TO anon, authenticated;
