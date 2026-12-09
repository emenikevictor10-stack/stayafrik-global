-- Public browsing needs an explicit anonymous SELECT grant and RLS policy.
-- Keep unapproved or unavailable listings private from logged-out visitors.
GRANT SELECT ON public.listings TO anon;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'listings'
      AND policyname = 'Public can view approved listings'
  ) THEN
    CREATE POLICY "Public can view approved listings"
      ON public.listings
      FOR SELECT TO anon
      USING (verified = true AND is_available = true);
  END IF;
END
$$;
