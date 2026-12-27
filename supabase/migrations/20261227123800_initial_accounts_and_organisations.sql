
-- BREAKMATCH
-- Migration 001: Individual accounts and organisations
-- DEVELOPMENT PROJECT ONLY

-- 1. Individual user profiles
CREATE TABLE IF NOT EXISTS public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    full_name text,
    avatar_url text,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- 2. Independent organisation records
CREATE TABLE IF NOT EXISTS public.organisations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    organisation_type text NOT NULL,
    website text,
    country text,
    contact_email text,
    logo_url text,
    verification_status text NOT NULL DEFAULT 'pending'
        CHECK (verification_status IN (
            'pending', 'verified', 'rejected', 'suspended'
        )),
    created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- 3. Organisation membership and individual permissions
CREATE TABLE IF NOT EXISTS public.organisation_members (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organisation_id uuid NOT NULL
        REFERENCES public.organisations(id) ON DELETE CASCADE,
    user_id uuid NOT NULL
        REFERENCES auth.users(id) ON DELETE CASCADE,
    role text NOT NULL DEFAULT 'booker'
        CHECK (role IN (
            'owner', 'admin', 'booker', 'finance', 'read_only'
        )),
    membership_status text NOT NULL DEFAULT 'invited'
        CHECK (membership_status IN (
            'invited', 'active', 'removed'
        )),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (organisation_id, user_id)
);

-- 4. Automatically update modification timestamps
CREATE OR REPLACE FUNCTION public.breakmatch_set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;

CREATE TRIGGER profiles_updated_at
BEFORE UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.breakmatch_set_updated_at();

CREATE TRIGGER organisations_updated_at
BEFORE UPDATE ON public.organisations
FOR EACH ROW EXECUTE FUNCTION public.breakmatch_set_updated_at();

CREATE TRIGGER organisation_members_updated_at
BEFORE UPDATE ON public.organisation_members
FOR EACH ROW EXECUTE FUNCTION public.breakmatch_set_updated_at();

-- 5. Automatically create an individual profile on registration
CREATE OR REPLACE FUNCTION public.breakmatch_handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    INSERT INTO public.profiles (id, full_name)
    VALUES (
        NEW.id,
        COALESCE(
            NULLIF(NEW.raw_user_meta_data ->> 'full_name', ''),
            NULLIF(NEW.raw_user_meta_data ->> 'name', '')
        )
    )
    ON CONFLICT (id) DO NOTHING;

    RETURN NEW;
END;
$$;

CREATE TRIGGER breakmatch_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW
EXECUTE FUNCTION public.breakmatch_handle_new_user();

-- 6. Helper function for checking organisation membership
CREATE OR REPLACE FUNCTION public.breakmatch_is_active_org_member(
    target_org_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.organisation_members AS m
        WHERE m.organisation_id = target_org_id
          AND m.user_id = (SELECT auth.uid())
          AND m.membership_status = 'active'
    );
$$;

REVOKE ALL ON FUNCTION
    public.breakmatch_is_active_org_member(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
    public.breakmatch_is_active_org_member(uuid) TO authenticated;

-- 7. Enable Row Level Security
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organisations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organisation_members ENABLE ROW LEVEL SECURITY;

-- 8. Individual profile access
CREATE POLICY "Users can view their own profile"
ON public.profiles
FOR SELECT TO authenticated
USING (id = (SELECT auth.uid()));

CREATE POLICY "Users can update their own profile"
ON public.profiles
FOR UPDATE TO authenticated
USING (id = (SELECT auth.uid()))
WITH CHECK (id = (SELECT auth.uid()));

-- 9. Organisation access
CREATE POLICY "Active members can view their organisation"
ON public.organisations
FOR SELECT TO authenticated
USING (
    public.breakmatch_is_active_org_member(id)
);

-- 10. Membership access
CREATE POLICY "Users can view relevant memberships"
ON public.organisation_members
FOR SELECT TO authenticated
USING (
    user_id = (SELECT auth.uid())
    OR public.breakmatch_is_active_org_member(organisation_id)
);

-- 11. Supporting indexes
CREATE INDEX IF NOT EXISTS idx_org_members_user
ON public.organisation_members(user_id);

CREATE INDEX IF NOT EXISTS idx_org_members_org
ON public.organisation_members(organisation_id);

CREATE INDEX IF NOT EXISTS idx_org_members_status
ON public.organisation_members(membership_status);

CREATE INDEX IF NOT EXISTS idx_organisations_verification
ON public.organisations(verification_status);

CREATE INDEX IF NOT EXISTS idx_organisations_country
ON public.organisations(country);

-- END MIGRATION 001
