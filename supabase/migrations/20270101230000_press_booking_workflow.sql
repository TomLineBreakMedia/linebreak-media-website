-- BREAKMATCH DEVELOPMENT ONLY
-- Press booking workflow foundation.
-- Creates private booking records, immutable status history, and guarded RPCs.
-- No existing tables or records are dropped or rewritten.

CREATE TABLE public.booking_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  contributor_id uuid NOT NULL REFERENCES public.contributors(id),
  requested_by uuid NOT NULL REFERENCES auth.users(id),
  assignment_title text NOT NULL CHECK (length(trim(assignment_title)) BETWEEN 3 AND 160),
  assignment_description text NOT NULL CHECK (length(trim(assignment_description)) BETWEEN 10 AND 8000),
  sport text,
  coverage_location text,
  start_date date NOT NULL,
  end_date date NOT NULL,
  proposed_fee_amount numeric(12,2) NOT NULL CHECK (proposed_fee_amount >= 0),
  currency char(3) NOT NULL DEFAULT 'GBP'
    CHECK (currency IN ('GBP','EUR','USD','ZAR','AUD','NZD','CAD')),
  breakmatch_service_fee_amount numeric(12,2) NOT NULL DEFAULT 5.00
    CHECK (breakmatch_service_fee_amount >= 0),
  breakmatch_service_fee_currency char(3) NOT NULL DEFAULT 'GBP'
    CHECK (breakmatch_service_fee_currency = 'GBP'),
  travel_expenses text NOT NULL DEFAULT 'not_offered'
    CHECK (travel_expenses IN ('not_offered','offered','to_be_agreed')),
  travel_expense_amount numeric(12,2)
    CHECK (travel_expense_amount IS NULL OR travel_expense_amount >= 0),
  travel_expense_notes text,
  organisation_notes text,
  contributor_notes text,
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending','accepted','declined','cancelled','completed','revision_requested','issue_raised')),
  responded_at timestamptz,
  cancelled_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT booking_requests_valid_dates CHECK (end_date >= start_date)
);

CREATE INDEX booking_requests_contributor_dates_idx
  ON public.booking_requests (contributor_id, start_date, end_date);
CREATE INDEX booking_requests_organisation_created_idx
  ON public.booking_requests (organisation_id, created_at DESC);
CREATE INDEX booking_requests_status_idx
  ON public.booking_requests (status, start_date);

CREATE TABLE public.booking_request_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_request_id uuid NOT NULL
    REFERENCES public.booking_requests(id) ON DELETE RESTRICT,
  actor_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  event_type text NOT NULL
    CHECK (event_type IN (
      'request_created','request_accepted','request_declined',
      'booking_cancelled','booking_completed','revision_requested','issue_raised'
    )),
  from_status text,
  to_status text NOT NULL,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX booking_request_events_booking_idx
  ON public.booking_request_events (booking_request_id, created_at);

ALTER TABLE public.booking_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.booking_request_events ENABLE ROW LEVEL SECURITY;

REVOKE INSERT, UPDATE, DELETE ON public.booking_requests, public.booking_request_events FROM anon, authenticated;\nGRANT SELECT ON public.booking_requests, public.booking_request_events TO authenticated;

CREATE POLICY "Booking parties and admins can view booking requests"
ON public.booking_requests
FOR SELECT TO authenticated
USING (
  (SELECT public.is_linebreak_admin())
  OR EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.id = booking_requests.contributor_id
      AND c.user_id = (SELECT auth.uid())
  )
  OR public.breakmatch_is_active_org_member(organisation_id)
);

CREATE POLICY "Booking parties and admins can view booking history"
ON public.booking_request_events
FOR SELECT TO authenticated
USING (
  (SELECT public.is_linebreak_admin())
  OR EXISTS (
    SELECT 1
    FROM public.booking_requests b
    JOIN public.contributors c ON c.id = b.contributor_id
    WHERE b.id = booking_request_events.booking_request_id
      AND c.user_id = (SELECT auth.uid())
  )
  OR EXISTS (
    SELECT 1
    FROM public.booking_requests b
    WHERE b.id = booking_request_events.booking_request_id
      AND public.breakmatch_is_active_org_member(b.organisation_id)
  )
);

CREATE TRIGGER booking_requests_updated_at
BEFORE UPDATE ON public.booking_requests
FOR EACH ROW EXECUTE FUNCTION public.breakmatch_set_updated_at();


-- A contributor can see the organisation name and type on their own booking.
CREATE POLICY "Contributors can view organisations on their bookings"
ON public.organisations
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.booking_requests b
    JOIN public.contributors c ON c.id = b.contributor_id
    WHERE b.organisation_id = organisations.id
      AND c.user_id = (SELECT auth.uid())
  )
);

-- Organisations can submit requests only when verified and when the caller
-- is an active owner, admin, or booker in that organisation.
CREATE OR REPLACE FUNCTION public.create_press_booking_request(
  p_organisation_id uuid,
  p_contributor_id uuid,
  p_assignment_title text,
  p_assignment_description text,
  p_start_date date,
  p_end_date date,
  p_proposed_fee_amount numeric,
  p_currency text DEFAULT 'GBP',
  p_sport text DEFAULT NULL,
  p_coverage_location text DEFAULT NULL,
  p_travel_expenses text DEFAULT 'not_offered',
  p_travel_expense_amount numeric DEFAULT NULL,
  p_travel_expense_notes text DEFAULT NULL,
  p_organisation_notes text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := (SELECT auth.uid());
  v_booking_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'You must be signed in to submit a booking request';
  END IF;

  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date
     OR p_start_date < current_date THEN
    RAISE EXCEPTION 'Please provide valid future booking dates';
  END IF;

  IF p_proposed_fee_amount IS NULL OR p_proposed_fee_amount < 0 THEN
    RAISE EXCEPTION 'Please provide a valid proposed fee';
  END IF;

  IF p_currency NOT IN ('GBP','EUR','USD','ZAR','AUD','NZD','CAD') THEN
    RAISE EXCEPTION 'The selected currency is not supported';
  END IF;

  IF p_travel_expenses NOT IN ('not_offered','offered','to_be_agreed') THEN
    RAISE EXCEPTION 'Please choose a valid travel expense option';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.organisations o
    WHERE o.id = p_organisation_id
      AND o.verification_status = 'verified'
  ) THEN
    RAISE EXCEPTION 'Only verified organisations can submit booking requests';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.organisation_members m
    WHERE m.organisation_id = p_organisation_id
      AND m.user_id = v_user_id
      AND m.membership_status = 'active'
      AND m.role IN ('owner','admin','booker')
  ) THEN
    RAISE EXCEPTION 'You do not have permission to book for this organisation';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.id = p_contributor_id
      AND c.is_active = true
      AND c.is_publicly_approved = true
  ) THEN
    RAISE EXCEPTION 'This contributor is not currently available for booking';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.booking_requests b
    WHERE b.contributor_id = p_contributor_id
      AND b.status = 'accepted'
      AND daterange(b.start_date, b.end_date, '[]')
          && daterange(p_start_date, p_end_date, '[]')
  ) THEN
    RAISE EXCEPTION 'The contributor already has a confirmed booking on one or more of these dates';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM generate_series(p_start_date, p_end_date, interval '1 day') AS d(day)
    LEFT JOIN public.contributor_availability_dates ad
      ON ad.contributor_id = p_contributor_id
     AND ad.availability_date = d.day::date
    LEFT JOIN public.contributor_availability_rules ar
      ON ar.contributor_id = p_contributor_id
     AND ar.weekday = extract(dow FROM d.day)::smallint
    WHERE COALESCE(ad.status, ar.status) = 'unavailable'
  ) THEN
    RAISE EXCEPTION 'The contributor has marked one or more of these dates unavailable';
  END IF;

  INSERT INTO public.booking_requests (
    organisation_id, contributor_id, requested_by,
    assignment_title, assignment_description, sport, coverage_location,
    start_date, end_date, proposed_fee_amount, currency,
    travel_expenses, travel_expense_amount, travel_expense_notes,
    organisation_notes
  )
  VALUES (
    p_organisation_id, p_contributor_id, v_user_id,
    trim(p_assignment_title), trim(p_assignment_description),
    NULLIF(trim(COALESCE(p_sport,'')), ''),
    NULLIF(trim(COALESCE(p_coverage_location,'')), ''),
    p_start_date, p_end_date, p_proposed_fee_amount, p_currency,
    p_travel_expenses, p_travel_expense_amount,
    NULLIF(trim(COALESCE(p_travel_expense_notes,'')), ''),
    NULLIF(trim(COALESCE(p_organisation_notes,'')), '')
  )
  RETURNING id INTO v_booking_id;

  INSERT INTO public.booking_request_events (
    booking_request_id, actor_user_id, event_type, from_status, to_status, details
  )
  VALUES (
    v_booking_id, v_user_id, 'request_created', NULL, 'pending',
    jsonb_build_object('source','organisation_dashboard')
  );

  RETURN v_booking_id;
END;
$function$;

-- Contributor accepts or declines a request. Acceptance re-checks availability
-- and confirmed booking overlaps while holding a lock on the contributor row.
CREATE OR REPLACE FUNCTION public.respond_to_press_booking_request(
  p_booking_request_id uuid,
  p_decision text,
  p_contributor_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_booking public.booking_requests%ROWTYPE;
  v_user_id uuid := (SELECT auth.uid());
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'You must be signed in';
  END IF;

  IF p_decision NOT IN ('accepted','declined') THEN
    RAISE EXCEPTION 'Choose accept or decline';
  END IF;

  SELECT * INTO v_booking
  FROM public.booking_requests
  WHERE id = p_booking_request_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Booking request not found';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.id = v_booking.contributor_id
      AND c.user_id = v_user_id
  ) THEN
    RAISE EXCEPTION 'Only the assigned contributor can respond to this request';
  END IF;

  IF v_booking.status <> 'pending' THEN
    RAISE EXCEPTION 'This request is no longer awaiting a response';
  END IF;

  IF p_decision = 'accepted' THEN
    PERFORM 1 FROM public.contributors
    WHERE id = v_booking.contributor_id
    FOR UPDATE;

    IF EXISTS (
      SELECT 1
      FROM public.booking_requests b
      WHERE b.contributor_id = v_booking.contributor_id
        AND b.id <> v_booking.id
        AND b.status = 'accepted'
        AND daterange(b.start_date, b.end_date, '[]')
            && daterange(v_booking.start_date, v_booking.end_date, '[]')
    ) THEN
      RAISE EXCEPTION 'These dates conflict with another confirmed booking';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM generate_series(v_booking.start_date, v_booking.end_date, interval '1 day') AS d(day)
      LEFT JOIN public.contributor_availability_dates ad
        ON ad.contributor_id = v_booking.contributor_id
       AND ad.availability_date = d.day::date
      LEFT JOIN public.contributor_availability_rules ar
        ON ar.contributor_id = v_booking.contributor_id
       AND ar.weekday = extract(dow FROM d.day)::smallint
      WHERE COALESCE(ad.status, ar.status) = 'unavailable'
    ) THEN
      RAISE EXCEPTION 'One or more dates have since been marked unavailable';
    END IF;
  END IF;

  UPDATE public.booking_requests
  SET status = p_decision,
      contributor_notes = COALESCE(NULLIF(trim(COALESCE(p_contributor_notes,'')), ''), contributor_notes),
      responded_at = now()
  WHERE id = v_booking.id;

  INSERT INTO public.booking_request_events (
    booking_request_id, actor_user_id, event_type, from_status, to_status, details
  )
  VALUES (
    v_booking.id, v_user_id,
    CASE WHEN p_decision = 'accepted' THEN 'request_accepted' ELSE 'request_declined' END,
    'pending', p_decision,
    jsonb_build_object('contributor_notes', NULLIF(trim(COALESCE(p_contributor_notes,'')), ''))
  );

  RETURN jsonb_build_object('success',true,'booking_request_id',v_booking.id,'status',p_decision);
END;
$function$;

-- Either booking party can cancel a pending request or accepted booking.
-- A cancellation is retained in history and does not erase the booking record.
CREATE OR REPLACE FUNCTION public.cancel_press_booking_request(
  p_booking_request_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_booking public.booking_requests%ROWTYPE;
  v_user_id uuid := (SELECT auth.uid());
  v_authorised boolean := false;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'You must be signed in';
  END IF;

  SELECT * INTO v_booking
  FROM public.booking_requests
  WHERE id = p_booking_request_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Booking request not found';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.id = v_booking.contributor_id AND c.user_id = v_user_id
  ) OR EXISTS (
    SELECT 1 FROM public.organisation_members m
    WHERE m.organisation_id = v_booking.organisation_id
      AND m.user_id = v_user_id
      AND m.membership_status = 'active'
      AND m.role IN ('owner','admin','booker')
  ) OR (SELECT public.is_linebreak_admin())
  INTO v_authorised;

  IF NOT v_authorised THEN
    RAISE EXCEPTION 'You are not a party to this booking';
  END IF;

  IF v_booking.status NOT IN ('pending','accepted') THEN
    RAISE EXCEPTION 'Only pending requests or confirmed bookings can be cancelled';
  END IF;

  UPDATE public.booking_requests
  SET status = 'cancelled', cancelled_at = now()
  WHERE id = v_booking.id;

  INSERT INTO public.booking_request_events (
    booking_request_id, actor_user_id, event_type, from_status, to_status, details
  )
  VALUES (
    v_booking.id, v_user_id, 'booking_cancelled', v_booking.status, 'cancelled',
    jsonb_build_object('reason', NULLIF(trim(COALESCE(p_reason,'')), ''))
  );

  RETURN jsonb_build_object('success',true,'booking_request_id',v_booking.id,'status','cancelled');
END;
$function$;

REVOKE ALL ON FUNCTION public.create_press_booking_request(uuid,uuid,text,text,date,date,numeric,text,text,text,text,numeric,text,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_press_booking_request(uuid,uuid,text,text,date,date,numeric,text,text,text,text,numeric,text,text)
  TO authenticated;

REVOKE ALL ON FUNCTION public.respond_to_press_booking_request(uuid,text,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.respond_to_press_booking_request(uuid,text,text)
  TO authenticated;

REVOKE ALL ON FUNCTION public.cancel_press_booking_request(uuid,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_press_booking_request(uuid,text)
  TO authenticated;

COMMENT ON TABLE public.booking_requests IS
  'Private BREAKMATCH Press booking requests and confirmed assignments.';
COMMENT ON TABLE public.booking_request_events IS
  'Append-only history of booking request and assignment status changes.';


-- Confirmed bookings are protected from subsequent availability edits.
-- The trigger runs with a fixed search path and checks the private booking table.
CREATE OR REPLACE FUNCTION public.prevent_confirmed_booking_availability_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_contributor_id uuid;
  v_date date;
  v_weekday smallint;
BEGIN
  IF TG_TABLE_NAME = 'contributor_availability_dates' THEN
    IF TG_OP IN ('DELETE','UPDATE') AND EXISTS (
      SELECT 1 FROM public.booking_requests b
      WHERE b.contributor_id = OLD.contributor_id
        AND b.status = 'accepted'
        AND OLD.availability_date BETWEEN b.start_date AND b.end_date
    ) THEN
      RAISE EXCEPTION 'This date is protected by a confirmed BREAKMATCH booking';
    END IF;

    IF TG_OP IN ('INSERT','UPDATE') AND EXISTS (
      SELECT 1 FROM public.booking_requests b
      WHERE b.contributor_id = NEW.contributor_id
        AND b.status = 'accepted'
        AND NEW.availability_date BETWEEN b.start_date AND b.end_date
    ) THEN
      RAISE EXCEPTION 'This date is protected by a confirmed BREAKMATCH booking';
    END IF;

    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
  END IF;

  -- Weekly rules are protected if an accepted booking falls on that weekday.
  IF TG_OP IN ('DELETE','UPDATE') AND EXISTS (
    SELECT 1
    FROM public.booking_requests b
    CROSS JOIN LATERAL generate_series(b.start_date, b.end_date, interval '1 day') AS d(day)
    WHERE b.contributor_id = OLD.contributor_id
      AND b.status = 'accepted'
      AND extract(dow FROM d.day)::smallint = OLD.weekday
  ) THEN
    RAISE EXCEPTION 'This weekly setting affects a confirmed BREAKMATCH booking and cannot be changed yet';
  END IF;

  IF TG_OP IN ('INSERT','UPDATE') AND EXISTS (
    SELECT 1
    FROM public.booking_requests b
    CROSS JOIN LATERAL generate_series(b.start_date, b.end_date, interval '1 day') AS d(day)
    WHERE b.contributor_id = NEW.contributor_id
      AND b.status = 'accepted'
      AND extract(dow FROM d.day)::smallint = NEW.weekday
  ) THEN
    RAISE EXCEPTION 'This weekly setting affects a confirmed BREAKMATCH booking and cannot be changed yet';
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.prevent_confirmed_booking_availability_change()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER protect_booked_availability_dates
BEFORE INSERT OR UPDATE OR DELETE ON public.contributor_availability_dates
FOR EACH ROW EXECUTE FUNCTION public.prevent_confirmed_booking_availability_change();

CREATE TRIGGER protect_booked_availability_rules
BEFORE INSERT OR UPDATE OR DELETE ON public.contributor_availability_rules
FOR EACH ROW EXECUTE FUNCTION public.prevent_confirmed_booking_availability_change();
