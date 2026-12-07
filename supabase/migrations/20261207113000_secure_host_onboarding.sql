-- Public registration always creates a guest. Host status is granted only by
-- the authenticated, server-verified host onboarding flow below.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (user_id, full_name, avatar_url, email, phone, is_host)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data->>'full_name', NEW.raw_user_meta_data->>'name', split_part(COALESCE(NEW.email, ''), '@', 1), ''),
    COALESCE(NEW.raw_user_meta_data->>'avatar_url', NEW.raw_user_meta_data->>'picture'),
    NEW.email,
    NEW.phone,
    false
  )
  ON CONFLICT (user_id) DO UPDATE SET
    full_name = COALESCE(NULLIF(EXCLUDED.full_name, ''), public.profiles.full_name),
    avatar_url = COALESCE(EXCLUDED.avatar_url, public.profiles.avatar_url),
    email = COALESCE(EXCLUDED.email, public.profiles.email),
    phone = COALESCE(EXCLUDED.phone, public.profiles.phone),
    updated_at = now();

  INSERT INTO public.user_roles (user_id, role)
  VALUES (NEW.id, 'client'::public.app_role)
  ON CONFLICT (user_id, role) DO NOTHING;
  RETURN NEW;
END;
$$;

-- Clients may edit their own profile, but cannot make themselves hosts.
CREATE OR REPLACE FUNCTION public.protect_profile_host_flag()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated') THEN
    IF TG_OP = 'INSERT' AND NEW.is_host THEN
      RAISE EXCEPTION 'Host status can only be changed by the host onboarding workflow';
    ELSIF TG_OP = 'UPDATE' AND NEW.is_host IS DISTINCT FROM OLD.is_host THEN
      RAISE EXCEPTION 'Host status can only be changed by the host onboarding workflow';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS protect_profile_host_flag ON public.profiles;
CREATE TRIGGER protect_profile_host_flag
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.protect_profile_host_flag();

-- Verification fields are set only by the server after Paystack confirms the
-- account number and bank code.
ALTER TABLE public.payment_methods
  ADD COLUMN IF NOT EXISTS account_name text,
  ADD COLUMN IF NOT EXISTS verified_at timestamptz,
  ADD COLUMN IF NOT EXISTS verified_by uuid;

CREATE OR REPLACE FUNCTION public.protect_payment_method_verification()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated') THEN
    IF TG_OP = 'INSERT' AND (NEW.verified_at IS NOT NULL OR NEW.verified_by IS NOT NULL) THEN
      RAISE EXCEPTION 'Payment method verification is server managed';
    ELSIF TG_OP = 'UPDATE' AND (
      NEW.verified_at IS DISTINCT FROM OLD.verified_at OR
      NEW.verified_by IS DISTINCT FROM OLD.verified_by
    ) THEN
      RAISE EXCEPTION 'Payment method verification is server managed';
    ELSIF TG_OP = 'UPDATE' AND OLD.verified_at IS NOT NULL AND (
      NEW.bank_code IS DISTINCT FROM OLD.bank_code OR
      NEW.account_number IS DISTINCT FROM OLD.account_number OR
      NEW.account_name IS DISTINCT FROM OLD.account_name OR
      NEW.brand IS DISTINCT FROM OLD.brand OR
      NEW.holder_name IS DISTINCT FROM OLD.holder_name
    ) THEN
      RAISE EXCEPTION 'Verified payout details are read only; verify the new account first';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS protect_payment_method_verification ON public.payment_methods;
CREATE TRIGGER protect_payment_method_verification
  BEFORE INSERT OR UPDATE ON public.payment_methods
  FOR EACH ROW EXECUTE FUNCTION public.protect_payment_method_verification();

-- The edge function calls this with the service role only, after checking the
-- signed-in user's verification state and Paystack's bank-resolution response.
CREATE OR REPLACE FUNCTION public.complete_host_onboarding(
  _user_id uuid,
  _bank_name text,
  _bank_code text,
  _account_number text,
  _account_name text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  _confirmed boolean;
  _method_id uuid;
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'Host onboarding must be completed by the verified server flow' USING ERRCODE = '42501';
  END IF;
  IF _user_id IS NULL
    OR NULLIF(trim(_bank_name), '') IS NULL
    OR NULLIF(trim(_bank_code), '') IS NULL
    OR _account_number IS NULL
    OR _account_number !~ '^[0-9]{10}$'
    OR NULLIF(trim(_account_name), '') IS NULL THEN
    RAISE EXCEPTION 'Valid bank account details are required' USING ERRCODE = '22023';
  END IF;

  SELECT (email_confirmed_at IS NOT NULL OR phone_confirmed_at IS NOT NULL)
    INTO _confirmed FROM auth.users WHERE id = _user_id;
  IF COALESCE(_confirmed, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Confirm your email or phone before host registration' USING ERRCODE = '42501';
  END IF;

  UPDATE public.payment_methods
    SET is_default = false
    WHERE user_id = _user_id AND account_number IS NOT NULL AND is_default;

  SELECT id INTO _method_id
    FROM public.payment_methods
    WHERE user_id = _user_id AND bank_code = _bank_code AND account_number = _account_number
    ORDER BY created_at DESC LIMIT 1;

  IF _method_id IS NULL THEN
    INSERT INTO public.payment_methods (
      user_id, brand, bank_code, account_number, account_name, last4,
      holder_name, is_default, verified_at, verified_by
    ) VALUES (
      _user_id, trim(_bank_name), trim(_bank_code), _account_number, trim(_account_name),
      right(_account_number, 4), trim(_account_name), true, now(), _user_id
    );
  ELSE
    UPDATE public.payment_methods SET
      brand = trim(_bank_name), account_name = trim(_account_name),
      holder_name = trim(_account_name), last4 = right(_account_number, 4),
      is_default = true, verified_at = now(), verified_by = _user_id
    WHERE id = _method_id;
  END IF;

  INSERT INTO public.profiles (user_id, email, phone, is_host)
    SELECT id, email, phone, true FROM auth.users WHERE id = _user_id
    ON CONFLICT (user_id) DO UPDATE SET is_host = true, updated_at = now();

  INSERT INTO public.user_roles (user_id, role)
    VALUES (_user_id, 'agent'::public.app_role)
    ON CONFLICT (user_id, role) DO NOTHING;

  RETURN jsonb_build_object('ok', true);
END;
$$;

REVOKE ALL ON FUNCTION public.complete_host_onboarding(uuid, text, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_host_onboarding(uuid, text, text, text, text) TO service_role;

-- A valid host role is required for listing writes and uploads. A user id alone
-- is not sufficient to mint listings or listing media.
DROP POLICY IF EXISTS "Hosts insert own listings" ON public.listings;
CREATE POLICY "Hosts insert own listings"
  ON public.listings FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = host_id AND private.has_role(auth.uid(), 'agent'::public.app_role));

DROP POLICY IF EXISTS "Hosts update own listings" ON public.listings;
CREATE POLICY "Hosts update own listings"
  ON public.listings FOR UPDATE TO authenticated
  USING (auth.uid() = host_id AND private.has_role(auth.uid(), 'agent'::public.app_role))
  WITH CHECK (auth.uid() = host_id AND private.has_role(auth.uid(), 'agent'::public.app_role));

DROP POLICY IF EXISTS "Hosts delete own listings" ON public.listings;
CREATE POLICY "Hosts delete own listings"
  ON public.listings FOR DELETE TO authenticated
  USING (auth.uid() = host_id AND private.has_role(auth.uid(), 'agent'::public.app_role));

DROP POLICY IF EXISTS "Hosts upload listing images" ON storage.objects;
CREATE POLICY "Hosts upload listing images"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'listing-images'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  );

DROP POLICY IF EXISTS "Hosts update own listing images" ON storage.objects;
CREATE POLICY "Hosts update own listing images"
  ON storage.objects FOR UPDATE TO authenticated
  USING (
    bucket_id = 'listing-images'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  )
  WITH CHECK (
    bucket_id = 'listing-images'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  );

DROP POLICY IF EXISTS "Hosts delete own listing images" ON storage.objects;
CREATE POLICY "Hosts delete own listing images"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'listing-images'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  );

DROP POLICY IF EXISTS "Hosts upload own listing videos" ON storage.objects;
CREATE POLICY "Hosts upload own listing videos"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'listing-videos'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  );

DROP POLICY IF EXISTS "Hosts update own listing videos" ON storage.objects;
CREATE POLICY "Hosts update own listing videos"
  ON storage.objects FOR UPDATE TO authenticated
  USING (
    bucket_id = 'listing-videos'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  )
  WITH CHECK (
    bucket_id = 'listing-videos'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  );

DROP POLICY IF EXISTS "Hosts delete own listing videos" ON storage.objects;
CREATE POLICY "Hosts delete own listing videos"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'listing-videos'
    AND auth.uid()::text = (storage.foldername(name))[1]
    AND private.has_role(auth.uid(), 'agent'::public.app_role)
  );
