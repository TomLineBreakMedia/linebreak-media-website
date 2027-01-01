-- BREAKMATCH DEVELOPMENT ONLY
-- Contributor calendar availability: recurring weekly defaults and date overrides.
-- Private to the linked contributor account. No public availability exposure yet.

CREATE TABLE IF NOT EXISTS public.contributor_availability_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  contributor_id uuid NOT NULL REFERENCES public.contributors(id) ON DELETE CASCADE,
  weekday smallint NOT NULL CHECK (weekday BETWEEN 0 AND 6),
  status text NOT NULL CHECK (status IN ('available','unavailable','limited')),
  note text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT contributor_availability_rules_unique UNIQUE (contributor_id, weekday)
);

CREATE TABLE IF NOT EXISTS public.contributor_availability_dates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  contributor_id uuid NOT NULL REFERENCES public.contributors(id) ON DELETE CASCADE,
  availability_date date NOT NULL,
  status text NOT NULL CHECK (status IN ('available','unavailable','limited')),
  note text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT contributor_availability_dates_unique UNIQUE (contributor_id, availability_date)
);

CREATE INDEX IF NOT EXISTS contributor_availability_dates_lookup
  ON public.contributor_availability_dates (contributor_id, availability_date);
CREATE INDEX IF NOT EXISTS contributor_availability_rules_lookup
  ON public.contributor_availability_rules (contributor_id, weekday);

ALTER TABLE public.contributor_availability_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.contributor_availability_dates ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.contributor_availability_rules FROM anon, authenticated;
REVOKE ALL ON public.contributor_availability_dates FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.contributor_availability_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.contributor_availability_dates TO authenticated;

DROP POLICY IF EXISTS "Contributors manage own weekly availability" ON public.contributor_availability_rules;
CREATE POLICY "Contributors manage own weekly availability"
ON public.contributor_availability_rules
FOR ALL TO authenticated
USING (EXISTS (
  SELECT 1 FROM public.contributors c
  WHERE c.id = contributor_id AND c.user_id = (SELECT auth.uid())
))
WITH CHECK (EXISTS (
  SELECT 1 FROM public.contributors c
  WHERE c.id = contributor_id AND c.user_id = (SELECT auth.uid())
));

DROP POLICY IF EXISTS "Contributors manage own date availability" ON public.contributor_availability_dates;
CREATE POLICY "Contributors manage own date availability"
ON public.contributor_availability_dates
FOR ALL TO authenticated
USING (EXISTS (
  SELECT 1 FROM public.contributors c
  WHERE c.id = contributor_id AND c.user_id = (SELECT auth.uid())
))
WITH CHECK (EXISTS (
  SELECT 1 FROM public.contributors c
  WHERE c.id = contributor_id AND c.user_id = (SELECT auth.uid())
));

DROP TRIGGER IF EXISTS contributor_availability_rules_updated_at ON public.contributor_availability_rules;
CREATE TRIGGER contributor_availability_rules_updated_at
BEFORE UPDATE ON public.contributor_availability_rules
FOR EACH ROW EXECUTE FUNCTION public.breakmatch_set_updated_at();

DROP TRIGGER IF EXISTS contributor_availability_dates_updated_at ON public.contributor_availability_dates;
CREATE TRIGGER contributor_availability_dates_updated_at
BEFORE UPDATE ON public.contributor_availability_dates
FOR EACH ROW EXECUTE FUNCTION public.breakmatch_set_updated_at();
