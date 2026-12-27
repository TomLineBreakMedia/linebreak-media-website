
-- BREAKMATCH
-- Migration 002: Global Map foundation
-- Development database only.

-- 1. Administrator accounts
CREATE TABLE public.admin_users (
    user_id uuid PRIMARY KEY
        REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- 2. Contributor profiles
CREATE TABLE public.contributors (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid UNIQUE
        REFERENCES auth.users(id) ON DELETE SET NULL,
    full_name text NOT NULL,
    professional_role text,
    sports text[] DEFAULT '{}'::text[],
    primary_city text,
    primary_country text,
    biography text,
    profile_photo_url text,
    assigned_club text,
    additional_locations jsonb DEFAULT '[]'::jsonb,
    is_active boolean NOT NULL DEFAULT true,
    is_publicly_approved boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- 3. Locations
CREATE TABLE public.locations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    city text NOT NULL,
    country text NOT NULL,
    location_key text UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    latitude double precision,
    longitude double precision,

    CONSTRAINT locations_city_not_empty
        CHECK (TRIM(city) <> ''),
    CONSTRAINT locations_country_not_empty
        CHECK (TRIM(country) <> '')
);

-- 4. Contributor-to-location relationships
CREATE TABLE public.contributor_locations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    contributor_id uuid NOT NULL
        REFERENCES public.contributors(id) ON DELETE CASCADE,
    location_id uuid NOT NULL
        REFERENCES public.locations(id) ON DELETE CASCADE,
    is_primary boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),

    CONSTRAINT contributor_locations_unique
        UNIQUE (contributor_id, location_id)
);

-- 5. Indexes
CREATE INDEX contributors_user_id_idx
    ON public.contributors(user_id);

CREATE INDEX contributors_public_status_idx
    ON public.contributors(is_active, is_publicly_approved);

CREATE INDEX contributor_locations_contributor_idx
    ON public.contributor_locations(contributor_id);

CREATE INDEX contributor_locations_location_idx
    ON public.contributor_locations(location_id);

CREATE INDEX locations_city_country_idx
    ON public.locations(city, country);

-- 6. Administrator permission function
CREATE OR REPLACE FUNCTION public.is_linebreak_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.admin_users
        WHERE user_id = (SELECT auth.uid())
    );
$function$;

REVOKE ALL ON FUNCTION public.is_linebreak_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_linebreak_admin()
    TO authenticated;

-- 7. Enable Row Level Security
ALTER TABLE public.admin_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.contributors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.locations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.contributor_locations ENABLE ROW LEVEL SECURITY;

-- 8. Administrator policies
CREATE POLICY "Admins can view their own access"
ON public.admin_users
FOR SELECT
TO authenticated
USING (user_id = (SELECT auth.uid()));

CREATE POLICY "BREAKMATCH admins manage contributors"
ON public.contributors
FOR ALL
TO authenticated
USING ((SELECT public.is_linebreak_admin()))
WITH CHECK ((SELECT public.is_linebreak_admin()));

CREATE POLICY "BREAKMATCH admins manage locations"
ON public.locations
FOR ALL
TO authenticated
USING ((SELECT public.is_linebreak_admin()))
WITH CHECK ((SELECT public.is_linebreak_admin()));

CREATE POLICY "BREAKMATCH admins manage contributor locations"
ON public.contributor_locations
FOR ALL
TO authenticated
USING ((SELECT public.is_linebreak_admin()))
WITH CHECK ((SELECT public.is_linebreak_admin()));

-- 9. Table permissions
REVOKE ALL ON public.admin_users FROM anon, authenticated;
REVOKE ALL ON public.contributors FROM anon, authenticated;
REVOKE ALL ON public.locations FROM anon, authenticated;
REVOKE ALL ON public.contributor_locations FROM anon, authenticated;

GRANT SELECT ON public.admin_users TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE
ON public.contributors, public.locations, public.contributor_locations
TO authenticated;

-- End of migration 002
