
-- BREAKMATCH
-- Migration 005: Restrict Global Map column-level access

REVOKE SELECT ON TABLE
    public.contributors,
    public.locations,
    public.contributor_locations
FROM anon, authenticated;

-- Public contributor profile fields
GRANT SELECT (
    id,
    full_name,
    professional_role,
    sports,
    primary_city,
    primary_country,
    biography,
    profile_photo_url,
    additional_locations,
    is_active,
    is_publicly_approved
)
ON public.contributors
TO anon, authenticated;

-- Public map location fields
GRANT SELECT (
    id,
    city,
    country,
    latitude,
    longitude
)
ON public.locations
TO anon, authenticated;

-- Public contributor-location relationship fields
GRANT SELECT (
    contributor_id,
    location_id,
    is_primary
)
ON public.contributor_locations
TO anon, authenticated;
