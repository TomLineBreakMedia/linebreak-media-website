-- BREAKMATCH DEVELOPMENT ONLY
-- Organisation application, verification and owner-linking workflow.
-- Existing organisations and memberships are preserved.

CREATE TABLE public.organisation_applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  applicant_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  organisation_name text NOT NULL CHECK (length(trim(organisation_name)) BETWEEN 2 AND 180),
  organisation_type text NOT NULL CHECK (organisation_type IN ('publication','sports_club','university','league','agency','sports_organisation','other')),
  website text,
  country text NOT NULL,
  contact_name text NOT NULL,
  contact_email text NOT NULL,
  contact_phone text,
  description text NOT NULL CHECK (length(trim(description)) BETWEEN 20 AND 5000),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','reviewing','info_requested','approved','rejected')),
  admin_notes text,
  reviewed_by uuid REFERENCES auth.users(id),
  reviewed_at timestamptz,
  approved_organisation_id uuid REFERENCES public.organisations(id) ON DELETE SET NULL,
  admin_notification_sent_at timestamptz,
  admin_notification_error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX organisation_applications_status_created_idx
  ON public.organisation_applications(status, created_at DESC);
CREATE INDEX organisation_applications_applicant_idx
  ON public.organisation_applications(applicant_user_id, created_at DESC);

CREATE UNIQUE INDEX organisation_applications_one_open_per_user_idx
  ON public.organisation_applications(applicant_user_id)
  WHERE status IN ('pending','reviewing','info_requested');

CREATE TABLE public.organisation_application_review_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid NOT NULL REFERENCES public.organisation_applications(id) ON DELETE CASCADE,
  admin_user_id uuid NOT NULL REFERENCES public.admin_users(user_id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  used_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX organisation_application_review_tokens_app_idx
  ON public.organisation_application_review_tokens(application_id);

ALTER TABLE public.organisation_applications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organisation_application_review_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.organisation_applications FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.organisation_application_review_tokens FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.organisation_applications TO service_role;
GRANT ALL ON public.organisation_application_review_tokens TO service_role;

CREATE OR REPLACE FUNCTION public.review_organisation_application(
  p_token_hash text,
  p_action text,
  p_admin_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_token public.organisation_application_review_tokens%ROWTYPE;
  v_app public.organisation_applications%ROWTYPE;
  v_org_id uuid;
BEGIN
  IF p_action NOT IN ('approve','reject','request_info') THEN
    RAISE EXCEPTION 'Invalid review action';
  END IF;

  SELECT * INTO v_token
  FROM public.organisation_application_review_tokens
  WHERE token_hash = p_token_hash
  FOR UPDATE;

  IF NOT FOUND OR v_token.used_at IS NOT NULL OR v_token.expires_at <= now() THEN
    RAISE EXCEPTION 'This review link is invalid, expired or already used';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.admin_users WHERE user_id = v_token.admin_user_id) THEN
    RAISE EXCEPTION 'The assigned administrator is no longer authorised';
  END IF;

  SELECT * INTO v_app
  FROM public.organisation_applications
  WHERE id = v_token.application_id
  FOR UPDATE;

  IF NOT FOUND OR v_app.status NOT IN ('pending','reviewing','info_requested') THEN
    RAISE EXCEPTION 'This application has already been reviewed';
  END IF;

  IF p_action = 'approve' THEN
    IF v_app.approved_organisation_id IS NOT NULL THEN
      v_org_id := v_app.approved_organisation_id;
    ELSE
      INSERT INTO public.organisations (
        name, organisation_type, website, country, contact_email,
        verification_status, created_by
      )
      VALUES (
        v_app.organisation_name, v_app.organisation_type,
        NULLIF(v_app.website,''), v_app.country, v_app.contact_email,
        'verified', v_app.applicant_user_id
      )
      RETURNING id INTO v_org_id;
    END IF;

    INSERT INTO public.organisation_members (
      organisation_id, user_id, role, membership_status
    )
    VALUES (v_org_id, v_app.applicant_user_id, 'owner', 'active')
    ON CONFLICT (organisation_id,user_id) DO UPDATE
      SET role = 'owner', membership_status = 'active', updated_at = now();

    UPDATE public.organisation_applications
    SET status = 'approved',
        approved_organisation_id = v_org_id,
        reviewed_by = v_token.admin_user_id,
        reviewed_at = now(),
        admin_notes = COALESCE(p_admin_notes,admin_notes),
        updated_at = now()
    WHERE id = v_app.id;

  ELSIF p_action = 'reject' THEN
    UPDATE public.organisation_applications
    SET status = 'rejected',
        reviewed_by = v_token.admin_user_id,
        reviewed_at = now(),
        admin_notes = COALESCE(p_admin_notes,admin_notes),
        updated_at = now()
    WHERE id = v_app.id;
  ELSE
    UPDATE public.organisation_applications
    SET status = 'info_requested',
        reviewed_by = v_token.admin_user_id,
        reviewed_at = now(),
        admin_notes = COALESCE(p_admin_notes,admin_notes),
        updated_at = now()
    WHERE id = v_app.id;
  END IF;

  UPDATE public.organisation_application_review_tokens
  SET used_at = now()
  WHERE id = v_token.id;

  RETURN jsonb_build_object(
    'success',true,'action',p_action,
    'application_id',v_app.id,'organisation_id',v_org_id,
    'applicant_user_id',v_app.applicant_user_id
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.review_organisation_application(text,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.review_organisation_application(text,text,text)
  TO service_role;

CREATE TRIGGER organisation_applications_updated_at
BEFORE UPDATE ON public.organisation_applications
FOR EACH ROW EXECUTE FUNCTION public.breakmatch_set_updated_at();

COMMENT ON TABLE public.organisation_applications IS
  'Private applications from organisations seeking BREAKMATCH verification.';
