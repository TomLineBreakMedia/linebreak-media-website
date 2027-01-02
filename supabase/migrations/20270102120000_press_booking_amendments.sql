-- BREAKMATCH DEVELOPMENT ONLY
-- Booking amendments: proposed terms are held separately until the contributor accepts.
-- Existing booking records and history are preserved.

ALTER TABLE public.booking_request_events
  DROP CONSTRAINT IF EXISTS booking_request_events_event_type_check;
ALTER TABLE public.booking_request_events
  ADD CONSTRAINT booking_request_events_event_type_check
  CHECK (event_type IN (
    'request_created','request_accepted','request_declined',
    'booking_cancelled','booking_completed','revision_requested','issue_raised',
    'amendment_requested','amendment_accepted','amendment_rejected'
  ));

CREATE TABLE public.booking_amendments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_request_id uuid NOT NULL REFERENCES public.booking_requests(id) ON DELETE RESTRICT,
  requested_by uuid NOT NULL REFERENCES auth.users(id),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','accepted','rejected','withdrawn')),
  assignment_title text NOT NULL CHECK (length(trim(assignment_title)) BETWEEN 3 AND 160),
  assignment_description text NOT NULL CHECK (length(trim(assignment_description)) BETWEEN 10 AND 8000),
  sport text,
  coverage_location text,
  start_date date NOT NULL,
  end_date date NOT NULL,
  proposed_fee_amount numeric(12,2) NOT NULL CHECK (proposed_fee_amount >= 0),
  currency char(3) NOT NULL CHECK (currency IN ('GBP','EUR','USD','ZAR','AUD','NZD','CAD')),
  travel_expenses text NOT NULL CHECK (travel_expenses IN ('not_offered','offered','to_be_agreed')),
  travel_expense_amount numeric(12,2) CHECK (travel_expense_amount IS NULL OR travel_expense_amount >= 0),
  travel_expense_notes text,
  organisation_notes text,
  contributor_response_notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  responded_at timestamptz,
  CONSTRAINT booking_amendments_valid_dates CHECK (end_date >= start_date)
);

CREATE INDEX booking_amendments_booking_created_idx
  ON public.booking_amendments (booking_request_id, created_at DESC);
CREATE UNIQUE INDEX booking_amendments_one_pending_per_booking
  ON public.booking_amendments (booking_request_id) WHERE status = 'pending';

ALTER TABLE public.booking_amendments ENABLE ROW LEVEL SECURITY;
REVOKE INSERT, UPDATE, DELETE ON public.booking_amendments FROM anon, authenticated;
GRANT SELECT ON public.booking_amendments TO authenticated;

CREATE POLICY "Booking parties can view amendment proposals"
ON public.booking_amendments FOR SELECT TO authenticated
USING (
  (SELECT public.is_linebreak_admin())
  OR EXISTS (
    SELECT 1 FROM public.booking_requests b
    JOIN public.contributors c ON c.id = b.contributor_id
    WHERE b.id = booking_amendments.booking_request_id
      AND c.user_id = (SELECT auth.uid())
  )
  OR EXISTS (
    SELECT 1 FROM public.booking_requests b
    WHERE b.id = booking_amendments.booking_request_id
      AND public.breakmatch_is_active_org_member(b.organisation_id)
  )
);

CREATE OR REPLACE FUNCTION public.request_press_booking_amendment(
  p_booking_request_id uuid,
  p_assignment_title text,
  p_assignment_description text,
  p_start_date date,
  p_end_date date,
  p_proposed_fee_amount numeric,
  p_currency text,
  p_sport text DEFAULT NULL,
  p_coverage_location text DEFAULT NULL,
  p_travel_expenses text DEFAULT 'not_offered',
  p_travel_expense_amount numeric DEFAULT NULL,
  p_travel_expense_notes text DEFAULT NULL,
  p_organisation_notes text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := (SELECT auth.uid());
  v_booking public.booking_requests%ROWTYPE;
  v_amendment_id uuid;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'You must be signed in'; END IF;
  SELECT * INTO v_booking FROM public.booking_requests
    WHERE id = p_booking_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.organisation_members m
    WHERE m.organisation_id = v_booking.organisation_id
      AND m.user_id = v_user_id AND m.membership_status = 'active'
      AND m.role IN ('owner','admin','booker')
  ) AND NOT (SELECT public.is_linebreak_admin()) THEN
    RAISE EXCEPTION 'Only an authorised member of the booking organisation can request an amendment';
  END IF;
  IF v_booking.status <> 'accepted' THEN
    RAISE EXCEPTION 'Only accepted bookings can be amended';
  END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date
     OR p_start_date < current_date THEN
    RAISE EXCEPTION 'Please provide valid current or future booking dates';
  END IF;
  IF p_assignment_title IS NULL OR length(trim(p_assignment_title)) NOT BETWEEN 3 AND 160
     OR p_assignment_description IS NULL OR length(trim(p_assignment_description)) NOT BETWEEN 10 AND 8000 THEN
    RAISE EXCEPTION 'Please provide a valid assignment title and brief';
  END IF;
  IF p_proposed_fee_amount IS NULL OR p_proposed_fee_amount < 0
     OR p_currency NOT IN ('GBP','EUR','USD','ZAR','AUD','NZD','CAD')
     OR p_travel_expenses NOT IN ('not_offered','offered','to_be_agreed')
     OR (p_travel_expense_amount IS NOT NULL AND p_travel_expense_amount < 0) THEN
    RAISE EXCEPTION 'Please check the proposed fee, currency and travel details';
  END IF;
  INSERT INTO public.booking_amendments (
    booking_request_id, requested_by, assignment_title, assignment_description,
    sport, coverage_location, start_date, end_date, proposed_fee_amount, currency,
    travel_expenses, travel_expense_amount, travel_expense_notes, organisation_notes
  ) VALUES (
    v_booking.id, v_user_id, trim(p_assignment_title), trim(p_assignment_description),
    NULLIF(trim(COALESCE(p_sport,'')),''), NULLIF(trim(COALESCE(p_coverage_location,'')),''),
    p_start_date, p_end_date, p_proposed_fee_amount, p_currency,
    p_travel_expenses, p_travel_expense_amount,
    NULLIF(trim(COALESCE(p_travel_expense_notes,'')),''),
    NULLIF(trim(COALESCE(p_organisation_notes,'')),'')
  ) RETURNING id INTO v_amendment_id;

  INSERT INTO public.booking_request_events (
    booking_request_id, actor_user_id, event_type, from_status, to_status, details
  ) VALUES (
    v_booking.id, v_user_id, 'amendment_requested', 'accepted', 'amendment_pending',
    jsonb_build_object('amendment_id',v_amendment_id)
  );
  RETURN v_amendment_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.respond_to_press_booking_amendment(
  p_amendment_id uuid,
  p_decision text,
  p_contributor_response_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := (SELECT auth.uid());
  v_amendment public.booking_amendments%ROWTYPE;
  v_booking public.booking_requests%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'You must be signed in'; END IF;
  IF p_decision NOT IN ('accepted','rejected') THEN RAISE EXCEPTION 'Choose accept or reject'; END IF;

  SELECT * INTO v_amendment FROM public.booking_amendments
    WHERE id = p_amendment_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Amendment not found'; END IF;
  SELECT * INTO v_booking FROM public.booking_requests
    WHERE id = v_amendment.booking_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.id = v_booking.contributor_id AND c.user_id = v_user_id
  ) THEN RAISE EXCEPTION 'Only the assigned contributor can respond to this amendment'; END IF;
  IF v_amendment.status <> 'pending' OR v_booking.status <> 'accepted' THEN
    RAISE EXCEPTION 'This amendment is no longer awaiting a response';
  END IF;

  IF p_decision = 'accepted' THEN
    PERFORM 1 FROM public.contributors WHERE id = v_booking.contributor_id FOR UPDATE;
    IF EXISTS (
      SELECT 1 FROM public.booking_requests b
      WHERE b.contributor_id = v_booking.contributor_id AND b.id <> v_booking.id
        AND b.status = 'accepted'
        AND daterange(b.start_date,b.end_date,'[]')
          && daterange(v_amendment.start_date,v_amendment.end_date,'[]')
    ) THEN RAISE EXCEPTION 'The amended dates conflict with another confirmed booking'; END IF;
    IF EXISTS (
      SELECT 1
      FROM generate_series(v_amendment.start_date,v_amendment.end_date,interval '1 day') AS d(day)
      LEFT JOIN public.contributor_availability_dates ad
        ON ad.contributor_id = v_booking.contributor_id AND ad.availability_date = d.day::date
      LEFT JOIN public.contributor_availability_rules ar
        ON ar.contributor_id = v_booking.contributor_id
       AND ar.weekday = extract(dow FROM d.day)::smallint
      WHERE COALESCE(ad.status,ar.status) = 'unavailable'
    ) THEN RAISE EXCEPTION 'One or more amended dates are marked unavailable'; END IF;

    UPDATE public.booking_requests SET
      assignment_title=v_amendment.assignment_title,
      assignment_description=v_amendment.assignment_description,
      sport=v_amendment.sport, coverage_location=v_amendment.coverage_location,
      start_date=v_amendment.start_date, end_date=v_amendment.end_date,
      proposed_fee_amount=v_amendment.proposed_fee_amount, currency=v_amendment.currency,
      travel_expenses=v_amendment.travel_expenses,
      travel_expense_amount=v_amendment.travel_expense_amount,
      travel_expense_notes=v_amendment.travel_expense_notes,
      organisation_notes=v_amendment.organisation_notes
    WHERE id=v_booking.id;
  END IF;

  UPDATE public.booking_amendments SET status=p_decision,
    contributor_response_notes=NULLIF(trim(COALESCE(p_contributor_response_notes,'')),''),
    responded_at=now() WHERE id=v_amendment.id;

  INSERT INTO public.booking_request_events (
    booking_request_id, actor_user_id, event_type, from_status, to_status, details
  ) VALUES (
    v_booking.id, v_user_id,
    CASE WHEN p_decision='accepted' THEN 'amendment_accepted' ELSE 'amendment_rejected' END,
    'accepted', 'accepted',
    jsonb_build_object('amendment_id',v_amendment.id,
      'contributor_response_notes',NULLIF(trim(COALESCE(p_contributor_response_notes,'')),''))
  );
  RETURN jsonb_build_object('success',true,'booking_request_id',v_booking.id,
    'amendment_id',v_amendment.id,'decision',p_decision);
END;
$function$;

REVOKE ALL ON FUNCTION public.request_press_booking_amendment(uuid,text,text,date,date,numeric,text,text,text,text,numeric,text,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_press_booking_amendment(uuid,text,text,date,date,numeric,text,text,text,text,numeric,text,text)
  TO authenticated;
REVOKE ALL ON FUNCTION public.respond_to_press_booking_amendment(uuid,text,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.respond_to_press_booking_amendment(uuid,text,text)
  TO authenticated;

COMMENT ON TABLE public.booking_amendments IS
  'Proposed changes to accepted bookings. Original terms remain active until contributor acceptance.';
