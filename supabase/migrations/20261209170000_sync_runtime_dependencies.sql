-- Restore the runtime database objects used by public browsing, wishlists,
-- listing calendars and local booking payments on the new Supabase project.
-- All table/column additions preserve existing rows; settings seeds never overwrite.

-- Public/admin feature and pricing settings.
CREATE TABLE IF NOT EXISTS public.app_settings (
  key text PRIMARY KEY,
  value jsonb,
  is_public boolean NOT NULL DEFAULT false,
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT ON public.app_settings TO anon;
GRANT SELECT, INSERT, UPDATE ON public.app_settings TO authenticated;
GRANT ALL ON public.app_settings TO service_role;
ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='app_settings' AND policyname='anon reads public settings') THEN
    CREATE POLICY "anon reads public settings" ON public.app_settings FOR SELECT TO anon USING (is_public);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='app_settings' AND policyname='users read public settings, admins all') THEN
    CREATE POLICY "users read public settings, admins all" ON public.app_settings FOR SELECT TO authenticated USING (is_public OR private.has_role(auth.uid(), 'admin'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='app_settings' AND policyname='admins insert settings') THEN
    CREATE POLICY "admins insert settings" ON public.app_settings FOR INSERT TO authenticated WITH CHECK (private.has_role(auth.uid(), 'admin'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='app_settings' AND policyname='admins update settings') THEN
    CREATE POLICY "admins update settings" ON public.app_settings FOR UPDATE TO authenticated USING (private.has_role(auth.uid(), 'admin')) WITH CHECK (private.has_role(auth.uid(), 'admin'));
  END IF;
END $$;
CREATE OR REPLACE FUNCTION public.setting_int(_key text, _default int)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path=public AS $$
  SELECT coalesce((SELECT CASE WHEN jsonb_typeof(value)='number' THEN (value #>> '{}')::numeric::int END FROM public.app_settings WHERE key=_key), _default)
$$;
GRANT EXECUTE ON FUNCTION public.setting_int(text,int) TO authenticated, service_role;
INSERT INTO public.app_settings(key,value,is_public) VALUES
 ('features','{"search_fields":true,"phone_signin":false,"whatsapp":false,"card_payments":true,"holds":true,"report_problem":true,"id_required":false,"map":true,"mapbox":false}',true),
 ('service_fee_bps','800',true),('hold_minutes','15',true),('payment_window_minutes','60',true),
 ('host_accept_hours','24',true),('payout_delay_days','1',false),('support_email','"support@stayglobal.app"',true),
 ('company','"StayGlobal"',true)
ON CONFLICT(key) DO NOTHING;

-- Rate plan columns requested by the details page and payment quote function.
ALTER TABLE public.listings
  ADD COLUMN IF NOT EXISTS weekend_price numeric,
  ADD COLUMN IF NOT EXISTS cleaning_fee numeric NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS weekly_discount_pct numeric NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS monthly_discount_pct numeric NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS min_nights integer NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS max_nights integer,
  ADD COLUMN IF NOT EXISTS booking_mode text NOT NULL DEFAULT 'instant';
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.listings'::regclass AND conname='listings_booking_mode_chk') THEN
    ALTER TABLE public.listings ADD CONSTRAINT listings_booking_mode_chk CHECK (booking_mode IN ('instant','request')) NOT VALID;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.listings'::regclass AND conname='listings_discounts_chk') THEN
    ALTER TABLE public.listings ADD CONSTRAINT listings_discounts_chk CHECK (weekly_discount_pct BETWEEN 0 AND 90 AND monthly_discount_pct BETWEEN 0 AND 90 AND cleaning_fee >= 0 AND min_nights >= 1 AND (max_nights IS NULL OR max_nights >= min_nights)) NOT VALID;
  END IF;
END $$;

ALTER TABLE public.bookings
  ADD COLUMN IF NOT EXISTS host_id uuid,
  ADD COLUMN IF NOT EXISTS guest_count integer NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS hold_expires_at timestamptz,
  ADD COLUMN IF NOT EXISTS payment_expires_at timestamptz,
  ADD COLUMN IF NOT EXISTS paid_at timestamptz,
  ADD COLUMN IF NOT EXISTS confirmed_at timestamptz,
  ADD COLUMN IF NOT EXISTS cancelled_at timestamptz,
  ADD COLUMN IF NOT EXISTS completed_at timestamptz,
  ADD COLUMN IF NOT EXISTS nightly_breakdown jsonb,
  ADD COLUMN IF NOT EXISTS subtotal_kobo bigint,
  ADD COLUMN IF NOT EXISTS fee_kobo bigint,
  ADD COLUMN IF NOT EXISTS host_payout_kobo bigint,
  ADD COLUMN IF NOT EXISTS cleaning_fee_kobo bigint,
  ADD COLUMN IF NOT EXISTS discount_kobo bigint,
  ADD COLUMN IF NOT EXISTS attention_reason text;
CREATE UNIQUE INDEX IF NOT EXISTS bookings_payment_reference_unique ON public.bookings(payment_reference) WHERE payment_reference IS NOT NULL;

-- Prevent concurrent holds or confirmed bookings for overlapping nights.
CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA extensions;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.bookings'::regclass AND conname='bookings_no_overlap') THEN
    SET LOCAL search_path=public,extensions;
    ALTER TABLE public.bookings ADD CONSTRAINT bookings_no_overlap EXCLUDE USING gist
      (listing_id WITH =, daterange(check_in_date,check_out_date) WITH &&)
      WHERE (listing_id IS NOT NULL AND status IN ('held','awaiting_host','confirmed','released','needs_attention'));
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.listing_date_prices (
  listing_id uuid NOT NULL REFERENCES public.listings(id) ON DELETE CASCADE,
  date date NOT NULL,
  price numeric NOT NULL CHECK (price > 0),
  PRIMARY KEY(listing_id,date)
);
GRANT SELECT ON public.listing_date_prices TO anon;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.listing_date_prices TO authenticated;
GRANT ALL ON public.listing_date_prices TO service_role;
ALTER TABLE public.listing_date_prices ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='listing_date_prices' AND policyname='Anyone reads date prices') THEN
    CREATE POLICY "Anyone reads date prices" ON public.listing_date_prices FOR SELECT USING (true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='listing_date_prices' AND policyname='Hosts manage own date prices') THEN
    CREATE POLICY "Hosts manage own date prices" ON public.listing_date_prices FOR ALL TO authenticated
      USING (EXISTS (SELECT 1 FROM public.listings l WHERE l.id=listing_id AND l.host_id=auth.uid()) OR private.has_role(auth.uid(),'admin'))
      WITH CHECK (EXISTS (SELECT 1 FROM public.listings l WHERE l.id=listing_id AND l.host_id=auth.uid()) OR private.has_role(auth.uid(),'admin'));
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.listing_blocks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  listing_id uuid NOT NULL REFERENCES public.listings(id) ON DELETE CASCADE,
  start_date date NOT NULL,
  end_date date NOT NULL,
  source text NOT NULL DEFAULT 'host' CHECK (source IN ('host','ical')),
  note text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (end_date > start_date)
);
CREATE INDEX IF NOT EXISTS listing_blocks_listing_idx ON public.listing_blocks(listing_id,end_date);
GRANT SELECT,INSERT,UPDATE,DELETE ON public.listing_blocks TO authenticated;
GRANT ALL ON public.listing_blocks TO service_role;
ALTER TABLE public.listing_blocks ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='listing_blocks' AND policyname='Hosts manage own blocks') THEN
    CREATE POLICY "Hosts manage own blocks" ON public.listing_blocks FOR ALL TO authenticated
      USING (EXISTS (SELECT 1 FROM public.listings l WHERE l.id=listing_id AND l.host_id=auth.uid()) OR private.has_role(auth.uid(),'admin'))
      WITH CHECK (source='host' AND (EXISTS (SELECT 1 FROM public.listings l WHERE l.id=listing_id AND l.host_id=auth.uid()) OR private.has_role(auth.uid(),'admin')));
  END IF;
END $$;

-- Logged-out buyers can see occupied dates only, never booking identities.
CREATE OR REPLACE FUNCTION public.listing_booked_ranges(_listing_id uuid)
RETURNS TABLE(check_in date,check_out date) LANGUAGE sql STABLE SECURITY DEFINER SET search_path=public AS $$
  SELECT b.check_in_date,b.check_out_date FROM public.bookings b
  WHERE b.listing_id=_listing_id
    AND (b.status IN ('awaiting_host','confirmed','released','needs_attention') OR (b.status='held' AND b.hold_expires_at>now()))
    AND b.check_out_date>=CURRENT_DATE
  UNION ALL
  SELECT lb.start_date,lb.end_date FROM public.listing_blocks lb WHERE lb.listing_id=_listing_id AND lb.end_date>=CURRENT_DATE
$$;
GRANT EXECUTE ON FUNCTION public.listing_booked_ranges(uuid) TO anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.expire_stale_holds(_listing_id uuid)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE n integer;
BEGIN
  WITH u AS (UPDATE public.bookings SET status='expired'
    WHERE listing_id=_listing_id AND status='held' AND hold_expires_at<now() RETURNING 1)
  SELECT count(*) INTO n FROM u;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.expire_stale_holds(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.expire_stale_holds(uuid) TO service_role;

-- Idempotent payment confirmation after Paystack verification.
CREATE OR REPLACE FUNCTION public.confirm_local_payment(_reference text,_amount_kobo bigint)
RETURNS public.bookings LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE b public.bookings;
BEGIN
  SELECT * INTO b FROM public.bookings WHERE payment_reference=_reference FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No booking for this payment'; END IF;
  IF b.status NOT IN ('held','expired','pending') THEN RETURN b; END IF;
  IF round(b.total_price*100)<>_amount_kobo THEN
    UPDATE public.bookings SET status='needs_attention',paid_at=now(),attention_reason='Verified payment amount does not match the booking total'
      WHERE id=b.id RETURNING * INTO b;
  ELSE
    UPDATE public.bookings SET status='confirmed',paid_at=now(),confirmed_at=now()
      WHERE id=b.id RETURNING * INTO b;
  END IF;
  RETURN b;
END $$;
REVOKE ALL ON FUNCTION public.confirm_local_payment(text,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_local_payment(text,bigint) TO service_role;

-- Search and popular-place RPCs used on the public buyer home/search pages.
CREATE OR REPLACE FUNCTION public.popular_locations(_limit integer DEFAULT 6)
RETURNS TABLE(id uuid,name text,slug text,type text,breadcrumb text,listing_count integer)
LANGUAGE sql STABLE SET search_path=public AS $$
  SELECT l.id,l.name,l.slug,l.type,concat_ws(', ',p.name,gp.name),l.listing_count
  FROM public.locations l LEFT JOIN public.locations p ON p.id=l.parent_id LEFT JOIN public.locations gp ON gp.id=p.parent_id
  WHERE l.is_active AND l.type<>'state' AND l.listing_count>0
  ORDER BY l.listing_count DESC,l.name LIMIT least(greatest(_limit,1),20)
$$;
GRANT EXECUTE ON FUNCTION public.popular_locations(integer) TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.search_locations(q text,_limit integer DEFAULT 8,_include_empty boolean DEFAULT false)
RETURNS TABLE(id uuid,name text,slug text,type text,breadcrumb text,listing_count integer,rank numeric)
LANGUAGE sql STABLE SET search_path=public,extensions AS $$
  WITH n AS (SELECT public.loc_norm(q) AS t), scored AS (
    SELECT l.*,CASE WHEN public.loc_norm(l.name)=n.t THEN 100 WHEN public.loc_norm(l.name) LIKE n.t||'%' THEN 80
      WHEN (' '||public.loc_norm(l.name)) LIKE '% '||n.t||'%' THEN 60
      WHEN EXISTS(SELECT 1 FROM unnest(l.aliases) a WHERE public.loc_norm(a)=n.t) THEN 55
      WHEN EXISTS(SELECT 1 FROM unnest(l.aliases) a WHERE public.loc_norm(a) LIKE n.t||'%') THEN 45
      WHEN length(n.t)>=4 AND similarity(public.loc_norm(l.name),n.t)>=0.3 THEN 20+similarity(public.loc_norm(l.name),n.t)*20 ELSE 0 END::numeric AS r
    FROM public.locations l,n WHERE l.is_active AND length(n.t)>=2
  )
  SELECT s.id,s.name,s.slug,s.type,concat_ws(', ',p.name,gp.name),s.listing_count,s.r
  FROM scored s LEFT JOIN public.locations p ON p.id=s.parent_id LEFT JOIN public.locations gp ON gp.id=p.parent_id
  WHERE s.r>0 AND (_include_empty OR s.listing_count>0)
  ORDER BY s.r DESC,s.listing_count DESC,CASE s.type WHEN 'state' THEN 1 ELSE 0 END,s.name
  LIMIT least(greatest(_limit,1),20)
$$;
GRANT EXECUTE ON FUNCTION public.search_locations(text,integer,boolean) TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.search_stays(q text,_limit integer DEFAULT 3)
RETURNS TABLE(kind text,id text,title text,subtitle text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=public AS $$
  WITH n AS (SELECT public.loc_norm(q) AS t)
  SELECT * FROM (
    SELECT 'local'::text,l.id::text,l.title,concat_ws(', ',l.neighborhood,l.city) FROM public.listings l,n
      WHERE l.verified AND l.is_available AND length(n.t)>=3 AND public.loc_norm(l.title) LIKE '%'||n.t||'%'
    UNION ALL
    SELECT 'partner','rp_'||m.rayprop_listing_id,m.title,
      concat_ws(', ',(SELECT name FROM public.locations WHERE id=coalesce(m.neighbourhood_id,m.city_id)),(SELECT name FROM public.locations WHERE id=m.state_id))
      FROM public.partner_location_map m,n WHERE length(n.t)>=3 AND m.title IS NOT NULL AND public.loc_norm(m.title) LIKE '%'||n.t||'%'
  ) x LIMIT least(greatest(_limit,1),10)
$$;
GRANT EXECUTE ON FUNCTION public.search_stays(text,integer) TO anon,authenticated;

-- Private per-user saved lists. No anonymous access to user-owned records.
CREATE TABLE IF NOT EXISTS public.wishlists (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid NOT NULL,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 60),
  is_default boolean NOT NULL DEFAULT false,share_token text UNIQUE,created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS wishlists_one_default ON public.wishlists(user_id) WHERE is_default;
CREATE TABLE IF NOT EXISTS public.wishlist_items (
  wishlist_id uuid NOT NULL REFERENCES public.wishlists(id) ON DELETE CASCADE,
  listing_ref text NOT NULL CHECK (char_length(listing_ref) BETWEEN 1 AND 80),
  added_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(wishlist_id,listing_ref)
);
GRANT SELECT,INSERT,UPDATE,DELETE ON public.wishlists TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.wishlist_items TO authenticated;
GRANT ALL ON public.wishlists TO service_role;
GRANT ALL ON public.wishlist_items TO service_role;
ALTER TABLE public.wishlists ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wishlist_items ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='wishlists' AND policyname='own wishlists') THEN
    CREATE POLICY "own wishlists" ON public.wishlists FOR ALL TO authenticated USING (user_id=auth.uid()) WITH CHECK (user_id=auth.uid());
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='wishlist_items' AND policyname='own wishlist items') THEN
    CREATE POLICY "own wishlist items" ON public.wishlist_items FOR ALL TO authenticated
      USING (EXISTS(SELECT 1 FROM public.wishlists w WHERE w.id=wishlist_id AND w.user_id=auth.uid()))
      WITH CHECK (EXISTS(SELECT 1 FROM public.wishlists w WHERE w.id=wishlist_id AND w.user_id=auth.uid()));
  END IF;
END $$;
CREATE OR REPLACE FUNCTION public.get_shared_wishlist(_token text)
RETURNS TABLE(name text,listing_refs text[]) LANGUAGE sql STABLE SECURITY DEFINER SET search_path=public AS $$
  SELECT w.name,coalesce(array_agg(i.listing_ref ORDER BY i.added_at DESC) FILTER(WHERE i.listing_ref IS NOT NULL),'{}')
  FROM public.wishlists w LEFT JOIN public.wishlist_items i ON i.wishlist_id=w.id
  WHERE _token IS NOT NULL AND char_length(_token)>=16 AND w.share_token=_token GROUP BY w.name
$$;
GRANT EXECUTE ON FUNCTION public.get_shared_wishlist(text) TO anon,authenticated;
