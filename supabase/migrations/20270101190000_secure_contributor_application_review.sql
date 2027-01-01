-- BREAKMATCH DEVELOPMENT
-- Secure contributor application review workflow.
-- Adds single-use email review tokens and an atomic approval RPC.

ALTER TABLE public.contributor_applications
  ADD COLUMN IF NOT EXISTS approved_contributor_id uuid
    REFERENCES public.contributors(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS admin_notification_sent_at timestamptz,
  ADD COLUMN IF NOT EXISTS admin_notification_error text;

CREATE TABLE IF NOT EXISTS public.contributor_application_review_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid NOT NULL
    REFERENCES public.contributor_applications(id) ON DELETE CASCADE,
  admin_user_id uuid NOT NULL
    REFERENCES public.admin_users(user_id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  used_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS contributor_application_review_tokens_application_idx
  ON public.contributor_application_review_tokens(application_id);

CREATE INDEX IF NOT EXISTS contributor_application_review_tokens_expiry_idx
  ON public.contributor_application_review_tokens(expires_at);

ALTER TABLE public.contributor_application_review_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.contributor_application_review_tokens FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.contributor_application_review_tokens TO service_role;

CREATE OR REPLACE FUNCTION public.review_contributor_application(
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
  v_token public.contributor_application_review_tokens%ROWTYPE;
  v_application public.contributor_applications%ROWTYPE;
  v_location public.locations%ROWTYPE;
  v_contributor_id uuid;
BEGIN
  IF p_action NOT IN ('approve', 'reject', 'request_info') THEN
    RAISE EXCEPTION 'Invalid review action';
  END IF;

  SELECT *
    INTO v_token
    FROM public.contributor_application_review_tokens
   WHERE token_hash = p_token_hash
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'This review link is invalid or has expired';
  END IF;

  IF v_token.used_at IS NOT NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'This review link has already been used.'
    );
  END IF;

  IF v_token.expires_at <= now() THEN
    RAISE EXCEPTION 'This review link has expired';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.admin_users
     WHERE user_id = v_token.admin_user_id
  ) THEN
    RAISE EXCEPTION 'The assigned administrator is no longer authorised';
  END IF;

  SELECT *
    INTO v_application
    FROM public.contributor_applications
   WHERE id = v_token.application_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'The application could not be found';
  END IF;

  IF v_application.status NOT IN ('pending', 'reviewing', 'info_requested') THEN
    RAISE EXCEPTION 'This application has already been reviewed';
  END IF;

  IF p_action = 'approve' THEN
    IF v_application.location_resolution_status <> 'resolved'
       OR v_application.resolved_location_id IS NULL THEN
      RAISE EXCEPTION 'This application cannot be approved because its home location has not been resolved';
    END IF;

    IF v_application.approved_contributor_id IS NOT NULL THEN
      v_contributor_id := v_application.approved_contributor_id;
    ELSE
      SELECT *
        INTO v_location
        FROM public.locations
       WHERE id = v_application.resolved_location_id;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'The resolved map location no longer exists';
      END IF;

      INSERT INTO public.contributors (
        full_name,
        professional_role,
        sports,
        primary_city,
        primary_country,
        biography,
        additional_locations,
        is_active,
        is_publicly_approved
      )
      VALUES (
        v_application.full_name,
        v_application.role,
        COALESCE(v_application.sports, ARRAY[]::text[]),
        v_location.city,
        v_location.country,
        v_application.bio,
        COALESCE(v_application.additional_coverage_locations, '[]'::jsonb),
        true,
        true
      )
      RETURNING id INTO v_contributor_id;

      INSERT INTO public.contributor_locations (
        contributor_id,
        location_id,
        is_primary
      )
      VALUES (
        v_contributor_id,
        v_location.id,
        true
      )
      ON CONFLICT (contributor_id, location_id) DO UPDATE
        SET is_primary = EXCLUDED.is_primary;
    END IF;

    UPDATE public.contributor_applications
       SET status = 'approved',
           approved_contributor_id = v_contributor_id,
           reviewed_at = now(),
           reviewed_by = v_token.admin_user_id,
           admin_notes = COALESCE(p_admin_notes, admin_notes),
           updated_at = now()
     WHERE id = v_application.id;

  ELSIF p_action = 'reject' THEN
    UPDATE public.contributor_applications
       SET status = 'rejected',
           reviewed_at = now(),
           reviewed_by = v_token.admin_user_id,
           admin_notes = COALESCE(p_admin_notes, admin_notes),
           updated_at = now()
     WHERE id = v_application.id;

  ELSE
    UPDATE public.contributor_applications
       SET status = 'info_requested',
           reviewed_at = now(),
           reviewed_by = v_token.admin_user_id,
           admin_notes = COALESCE(p_admin_notes, admin_notes),
           updated_at = now()
     WHERE id = v_application.id;
  END IF;

  UPDATE public.contributor_application_review_tokens
     SET used_at = now()
   WHERE id = v_token.id;

  RETURN jsonb_build_object(
    'success', true,
    'action', p_action,
    'application_id', v_application.id,
    'contributor_id', v_contributor_id
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.review_contributor_application(text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.review_contributor_application(text, text, text)
  TO service_role;
