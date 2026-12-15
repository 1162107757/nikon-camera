BEGIN;

CREATE TABLE IF NOT EXISTS public.nikon_activation_config (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  enabled boolean NOT NULL DEFAULT false,
  trial_enabled boolean NOT NULL DEFAULT true,
  trial_days integer NOT NULL DEFAULT 3 CHECK (trial_days BETWEEN 1 AND 30),
  offline_hours integer NOT NULL DEFAULT 24 CHECK (offline_hours BETWEEN 1 AND 24),
  revision integer NOT NULL DEFAULT 1 CHECK (revision > 0),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO public.nikon_activation_config DEFAULT VALUES ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS public.nikon_activation_codes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_id uuid NOT NULL,
  digest text NOT NULL UNIQUE CHECK (digest ~ '^[a-f0-9]{64}$'),
  hint text NOT NULL CHECK (hint ~ '^[2-9A-HJ-NP-Z]{5}$'),
  duration_days integer CHECK (duration_days BETWEEN 1 AND 3650),
  redeem_by timestamptz NOT NULL,
  note text NOT NULL CHECK (char_length(note) <= 160),
  issued_by text NOT NULL,
  issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  redeemed_by uuid REFERENCES public.nikon_users(id),
  redeemed_at timestamptz,
  voided_at timestamptz,
  CHECK ((redeemed_by IS NULL) = (redeemed_at IS NULL)),
  CHECK (voided_at IS NULL OR redeemed_at IS NULL)
);
CREATE INDEX IF NOT EXISTS nikon_activation_codes_recent ON public.nikon_activation_codes(issued_at DESC,id DESC);

CREATE TABLE IF NOT EXISTS public.nikon_activation_grants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.nikon_users(id),
  code_id uuid UNIQUE REFERENCES public.nikon_activation_codes(id),
  kind text NOT NULL CHECK (kind IN ('trial','card')),
  trial_identity text UNIQUE CHECK (trial_identity ~ '^[a-f0-9]{64}$'),
  issued_at timestamptz NOT NULL,
  starts_at timestamptz NOT NULL,
  expires_at timestamptz,
  revoked_at timestamptz,
  reason text NOT NULL DEFAULT '' CHECK (char_length(reason) <= 160),
  CHECK (expires_at IS NULL OR expires_at > starts_at),
  CHECK ((kind='trial' AND code_id IS NULL AND trial_identity IS NOT NULL AND expires_at IS NOT NULL) OR
         (kind='card' AND code_id IS NOT NULL AND trial_identity IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS nikon_activation_trial_per_user ON public.nikon_activation_grants(user_id) WHERE kind='trial';
CREATE INDEX IF NOT EXISTS nikon_activation_grants_account ON public.nikon_activation_grants(user_id,issued_at,id);
CREATE INDEX IF NOT EXISTS nikon_activation_grants_recent ON public.nikon_activation_grants(issued_at DESC,id DESC);

CREATE TABLE IF NOT EXISTS public.nikon_activation_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  administrator text NOT NULL,
  operation text NOT NULL CHECK (operation IN ('configure','issue','void','revoke')),
  target_id uuid,
  detail jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE IF NOT EXISTS public.nikon_activation_attempts (
  attempt_key text PRIMARY KEY CHECK (attempt_key ~ '^[a-f0-9]{64}$'),
  reset_at timestamptz NOT NULL,
  used integer NOT NULL CHECK (used > 0)
);
CREATE INDEX IF NOT EXISTS nikon_activation_attempts_expiry ON public.nikon_activation_attempts(reset_at);

ALTER TABLE public.nikon_activation_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_activation_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_activation_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_activation_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_activation_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.nikon_activation_config, public.nikon_activation_codes, public.nikon_activation_grants,
  public.nikon_activation_audit, public.nikon_activation_attempts FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON public.nikon_activation_config TO service_role;
GRANT SELECT, INSERT, UPDATE ON public.nikon_activation_codes, public.nikon_activation_grants TO service_role;
GRANT SELECT, INSERT ON public.nikon_activation_audit TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.nikon_activation_attempts TO service_role;

CREATE OR REPLACE FUNCTION public.nikon_activation_get_config()
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
  SELECT jsonb_build_object('enabled', enabled, 'trialEnabled', trial_enabled, 'trialDays', trial_days,
    'offlineHours', offline_hours, 'revision', revision, 'updatedAt', updated_at,
    'serverTime', floor(extract(epoch FROM clock_timestamp()) * 1000)::bigint)
  FROM public.nikon_activation_config WHERE singleton;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_set_config(p_enabled boolean, p_trial_enabled boolean,
  p_trial_days integer, p_offline_hours integer, p_expected_revision integer, p_actor text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE previous jsonb; current_config jsonb;
BEGIN
  PERFORM 1 FROM public.nikon_activation_config WHERE singleton AND revision=p_expected_revision FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ACTIVATION_CONFIG_CONFLICT'; END IF;
  previous := public.nikon_activation_get_config() - 'serverTime';
  UPDATE public.nikon_activation_config SET enabled=p_enabled, trial_enabled=p_trial_enabled,
    trial_days=p_trial_days, offline_hours=p_offline_hours, revision=revision+1, updated_at=clock_timestamp()
    WHERE singleton;
  current_config := public.nikon_activation_get_config();
  INSERT INTO public.nikon_activation_audit(administrator,operation,detail) VALUES
    (p_actor,'configure',jsonb_build_object('before',previous,'after',current_config - 'serverTime'));
  RETURN current_config;
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_issue(p_batch uuid,p_codes jsonb,p_duration integer,
  p_redeem_by timestamptz,p_note text,p_actor text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
BEGIN
  IF jsonb_typeof(p_codes->'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p_codes->'items') NOT BETWEEN 1 AND 500
    OR p_redeem_by IS NULL OR p_redeem_by <= clock_timestamp() THEN
    RAISE EXCEPTION 'ACTIVATION_INVALID_ISSUE';
  END IF;
  INSERT INTO public.nikon_activation_codes(batch_id,digest,hint,duration_days,redeem_by,note,issued_by)
    SELECT p_batch,c.digest,c.hint,p_duration,p_redeem_by,p_note,p_actor
    FROM jsonb_to_recordset(p_codes->'items') AS c(digest text,hint text);
  INSERT INTO public.nikon_activation_audit(administrator,operation,target_id,detail) VALUES
    (p_actor,'issue',p_batch,jsonb_build_object('quantity',jsonb_array_length(p_codes->'items'),'durationDays',p_duration,
      'redeemBy',p_redeem_by,'note',p_note));
  RETURN jsonb_build_object('batchId',p_batch);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_qq_identity(p_user uuid)
RETURNS text LANGUAGE sql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
  SELECT encode(sha256(convert_to(provider || ':' || app_id || ':' || provider_subject,'UTF8')),'hex')
    FROM public.nikon_user_identities WHERE user_id=p_user AND provider='qq' ORDER BY created_at,app_id LIMIT 1;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_get_status(p_user uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE cfg jsonb; found_grant record; used boolean; identity_hash text; current_timepoint timestamptz; history jsonb;
BEGIN
  cfg := public.nikon_activation_get_config();
  current_timepoint := to_timestamp((cfg->>'serverTime')::double precision / 1000.0);
  identity_hash := public.nikon_activation_qq_identity(p_user);
  SELECT EXISTS(SELECT FROM public.nikon_activation_grants WHERE kind='trial'
    AND (user_id=p_user OR trial_identity=identity_hash)) INTO used;
  -- Subsequent card periods are contiguous, so the last card expiry is also the full entitlement expiry.
  SELECT kind,expires_at INTO found_grant FROM public.nikon_activation_grants
    WHERE user_id=p_user AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at>current_timepoint)
    ORDER BY expires_at DESC NULLS FIRST, kind ASC LIMIT 1;
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',id,'kind',kind,'codeHint',hint,
    'issuedAt',floor(extract(epoch FROM issued_at)*1000)::bigint,
    'startsAt',floor(extract(epoch FROM starts_at)*1000)::bigint,
    'expiresAt',floor(extract(epoch FROM expires_at)*1000)::bigint,
    'revokedAt',floor(extract(epoch FROM revoked_at)*1000)::bigint) ORDER BY issued_at DESC,id DESC),'[]'::jsonb)
    INTO history FROM (SELECT g.*,c.hint FROM public.nikon_activation_grants g
      LEFT JOIN public.nikon_activation_codes c ON c.id=g.code_id
      WHERE g.user_id=p_user ORDER BY g.issued_at DESC,g.id DESC LIMIT 20) AS recent;
  RETURN jsonb_build_object('config',cfg,'accountId',p_user,'trialUsed',used,'history',history,
    'trialAllowed', (cfg->>'enabled')::boolean AND (cfg->>'trialEnabled')::boolean
      AND identity_hash IS NOT NULL AND NOT used AND found_grant.kind IS NULL,
    'trialIdentityVerified',identity_hash IS NOT NULL,
    'entitlement',CASE WHEN found_grant.kind IS NULL THEN NULL ELSE jsonb_build_object('kind',found_grant.kind,
      'expiresAt',floor(extract(epoch FROM found_grant.expires_at)*1000)::bigint) END);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_trial(p_user uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE cfg public.nikon_activation_config%ROWTYPE; identity_hash text; started timestamptz; inserted uuid;
BEGIN
  SELECT * INTO cfg FROM public.nikon_activation_config WHERE singleton FOR SHARE;
  PERFORM 1 FROM public.nikon_users WHERE id=p_user AND status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'USER_LOGIN_REQUIRED'; END IF;
  IF EXISTS(SELECT FROM public.nikon_activation_grants WHERE user_id=p_user AND kind='trial') THEN
    RETURN public.nikon_activation_get_status(p_user) || jsonb_build_object('replayed',true);
  END IF;
  IF NOT cfg.enabled THEN RAISE EXCEPTION 'ACTIVATION_DISABLED'; END IF;
  IF NOT cfg.trial_enabled THEN RAISE EXCEPTION 'ACTIVATION_TRIAL_DISABLED'; END IF;
  identity_hash := public.nikon_activation_qq_identity(p_user);
  IF identity_hash IS NULL THEN RAISE EXCEPTION 'ACTIVATION_TRIAL_IDENTITY_REQUIRED'; END IF;
  started := clock_timestamp();
  IF EXISTS(SELECT FROM public.nikon_activation_grants WHERE user_id=p_user AND revoked_at IS NULL
      AND (expires_at IS NULL OR expires_at>started)) THEN
    RAISE EXCEPTION 'ACTIVATION_ALREADY_ACTIVE';
  END IF;
  INSERT INTO public.nikon_activation_grants(user_id,kind,trial_identity,issued_at,starts_at,expires_at)
    VALUES(p_user,'trial',identity_hash,started,started,started+make_interval(days=>cfg.trial_days))
    ON CONFLICT DO NOTHING RETURNING id INTO inserted;
  IF inserted IS NULL THEN RAISE EXCEPTION 'ACTIVATION_TRIAL_USED'; END IF;
  RETURN public.nikon_activation_get_status(p_user) || jsonb_build_object('replayed',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_preview(p_user uuid,p_digest text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE code public.nikon_activation_codes%ROWTYPE;
BEGIN
  SELECT * INTO code FROM public.nikon_activation_codes WHERE digest=p_digest;
  IF NOT FOUND OR code.voided_at IS NOT NULL THEN RAISE EXCEPTION 'ACTIVATION_CODE_INVALID'; END IF;
  IF code.redeemed_by IS NOT NULL AND code.redeemed_by<>p_user THEN RAISE EXCEPTION 'ACTIVATION_CODE_USED'; END IF;
  IF code.redeemed_by IS NULL AND code.redeem_by<=clock_timestamp() THEN RAISE EXCEPTION 'ACTIVATION_CODE_EXPIRED'; END IF;
  RETURN jsonb_build_object('accountId',p_user,'codeHint',code.hint,'durationDays',code.duration_days,
    'redeemBy',floor(extract(epoch FROM code.redeem_by)*1000)::bigint,'replayed',code.redeemed_by IS NOT NULL);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_redeem(p_user uuid,p_digest text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE cfg public.nikon_activation_config%ROWTYPE; code public.nikon_activation_codes%ROWTYPE;
  started timestamptz; redeemed timestamptz; replayed boolean; receipt jsonb;
BEGIN
  SELECT * INTO cfg FROM public.nikon_activation_config WHERE singleton FOR SHARE;
  PERFORM 1 FROM public.nikon_users WHERE id=p_user AND status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'USER_LOGIN_REQUIRED'; END IF;
  SELECT * INTO code FROM public.nikon_activation_codes WHERE digest=p_digest FOR UPDATE;
  IF NOT FOUND OR code.voided_at IS NOT NULL THEN RAISE EXCEPTION 'ACTIVATION_CODE_INVALID'; END IF;
  replayed := code.redeemed_by IS NOT NULL;
  IF replayed THEN
    IF code.redeemed_by<>p_user THEN RAISE EXCEPTION 'ACTIVATION_CODE_USED'; END IF;
  ELSE
    IF NOT cfg.enabled THEN RAISE EXCEPTION 'ACTIVATION_DISABLED'; END IF;
    redeemed := clock_timestamp();
    IF code.redeem_by<=redeemed THEN RAISE EXCEPTION 'ACTIVATION_CODE_EXPIRED'; END IF;
    IF EXISTS(SELECT FROM public.nikon_activation_grants WHERE user_id=p_user AND kind='card' AND revoked_at IS NULL
        AND expires_at IS NULL) THEN RAISE EXCEPTION 'ACTIVATION_ALREADY_PERMANENT'; END IF;
    SELECT greatest(redeemed,max(expires_at)) INTO started FROM public.nikon_activation_grants
      WHERE user_id=p_user AND kind='card' AND revoked_at IS NULL;
    IF code.duration_days IS NULL THEN started:=redeemed; END IF;
    UPDATE public.nikon_activation_codes SET redeemed_by=p_user,redeemed_at=redeemed WHERE id=code.id;
    INSERT INTO public.nikon_activation_grants(user_id,code_id,kind,issued_at,starts_at,expires_at)
      VALUES(p_user,code.id,'card',redeemed,started,started+make_interval(days=>code.duration_days));
  END IF;
  SELECT jsonb_build_object('id',g.id,'kind',g.kind,'codeHint',code.hint,
    'issuedAt',floor(extract(epoch FROM g.issued_at)*1000)::bigint,
    'startsAt',floor(extract(epoch FROM g.starts_at)*1000)::bigint,
    'expiresAt',floor(extract(epoch FROM g.expires_at)*1000)::bigint,
    'revokedAt',floor(extract(epoch FROM g.revoked_at)*1000)::bigint)
    INTO receipt FROM public.nikon_activation_grants g WHERE g.code_id=code.id AND g.user_id=p_user;
  RETURN public.nikon_activation_get_status(p_user) || jsonb_build_object('replayed',replayed,'redemption',receipt);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_void(p_id uuid,p_reason text,p_actor text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE code public.nikon_activation_codes%ROWTYPE;
BEGIN
  SELECT * INTO code FROM public.nikon_activation_codes WHERE id=p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ACTIVATION_RECORD_NOT_FOUND'; END IF;
  IF code.redeemed_by IS NOT NULL THEN RAISE EXCEPTION 'ACTIVATION_CODE_USED'; END IF;
  IF code.voided_at IS NULL THEN
    UPDATE public.nikon_activation_codes SET voided_at=clock_timestamp() WHERE id=p_id;
    INSERT INTO public.nikon_activation_audit(administrator,operation,target_id,detail) VALUES
      (p_actor,'void',p_id,jsonb_build_object('reason',p_reason));
  END IF;
  RETURN jsonb_build_object('ok',true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_revoke(p_id uuid,p_reason text,p_actor text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE target public.nikon_activation_grants%ROWTYPE; remaining record;
  previous_expiry timestamptz; next_start timestamptz;
BEGIN
  SELECT * INTO target FROM public.nikon_activation_grants WHERE id=p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'ACTIVATION_RECORD_NOT_FOUND'; END IF;
  PERFORM 1 FROM public.nikon_users WHERE id=target.user_id FOR UPDATE;
  UPDATE public.nikon_activation_grants SET revoked_at=clock_timestamp(),reason=p_reason
    WHERE id=p_id AND revoked_at IS NULL RETURNING * INTO target;
  IF FOUND THEN
    IF target.kind='card' THEN
      -- Recompute scheduled finite periods without counting the revoked card's duration.
      FOR remaining IN SELECT g.id,g.issued_at,c.duration_days FROM public.nikon_activation_grants g
        JOIN public.nikon_activation_codes c ON c.id=g.code_id
        WHERE g.user_id=target.user_id AND g.revoked_at IS NULL AND c.duration_days IS NOT NULL
        ORDER BY g.issued_at,g.id
      LOOP
        next_start := greatest(remaining.issued_at,previous_expiry);
        previous_expiry := next_start+make_interval(days=>remaining.duration_days);
        UPDATE public.nikon_activation_grants SET starts_at=next_start,expires_at=previous_expiry WHERE id=remaining.id;
      END LOOP;
    END IF;
    INSERT INTO public.nikon_activation_audit(administrator,operation,target_id,detail) VALUES
      (p_actor,'revoke',p_id,jsonb_build_object('accountId',target.user_id,'reason',p_reason));
  END IF;
  RETURN jsonb_build_object('ok',true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_codes_page(p_search text,p_page integer,p_size integer)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
  WITH matched AS (
    SELECT c.* FROM public.nikon_activation_codes c LEFT JOIN public.nikon_users u ON u.id=c.redeemed_by
    WHERE p_search='' OR position(lower(p_search) IN lower(c.hint))>0
      OR position(lower(p_search) IN lower(c.note))>0 OR position(lower(p_search) IN lower(u.nickname))>0
      OR p_search IN (c.batch_id::text,c.id::text,c.redeemed_by::text)
    ORDER BY c.issued_at DESC,c.id DESC OFFSET ((p_page::bigint-1)*p_size) LIMIT (p_size+1)
  ), labelled AS (
    SELECT issued_at,id,jsonb_build_object('id',id,'batchId',batch_id,'hint',hint,'durationDays',duration_days,
      'redeemBy',redeem_by,'note',note,'issuedBy',issued_by,'issuedAt',issued_at,'redeemedBy',redeemed_by,
      'redeemedAt',redeemed_at,'voidedAt',voided_at,'state',CASE WHEN redeemed_at IS NOT NULL THEN 'redeemed'
        WHEN voided_at IS NOT NULL THEN 'void' WHEN redeem_by<=clock_timestamp() THEN 'expired' ELSE 'unused' END) AS item
    FROM matched ORDER BY issued_at DESC,id DESC LIMIT p_size
  )
  SELECT jsonb_build_object('items',coalesce((SELECT jsonb_agg(item ORDER BY issued_at DESC,id DESC) FROM labelled),'[]'::jsonb),
    'page',p_page,'pageSize',p_size,'hasMore',(SELECT count(*) FROM matched)>p_size);
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_grants_page(p_search text,p_kind text,p_page integer,p_size integer)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
  WITH matched AS (
    SELECT g.*,u.nickname,c.hint FROM public.nikon_activation_grants g
    JOIN public.nikon_users u ON u.id=g.user_id LEFT JOIN public.nikon_activation_codes c ON c.id=g.code_id
    WHERE (p_kind='' OR g.kind=p_kind) AND (p_search='' OR position(lower(p_search) IN lower(u.nickname))>0
      OR position(lower(p_search) IN lower(c.hint))>0 OR p_search IN (g.user_id::text,g.id::text))
    ORDER BY g.issued_at DESC,g.id DESC OFFSET ((p_page::bigint-1)*p_size) LIMIT (p_size+1)
  ), visible AS (SELECT * FROM matched ORDER BY issued_at DESC,id DESC LIMIT p_size)
  SELECT jsonb_build_object('items',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'accountId',user_id,
    'nickname',nickname,'kind',kind,'hint',hint,'startsAt',starts_at,'expiresAt',expires_at,'revokedAt',revoked_at,
    'reason',reason) ORDER BY issued_at DESC,id DESC) FROM visible),'[]'::jsonb),
    'page',p_page,'pageSize',p_size,'hasMore',(SELECT count(*) FROM matched)>p_size);
$function$;

CREATE OR REPLACE FUNCTION public.nikon_activation_attempt(p_key text,p_limit integer,p_seconds integer)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE moment timestamptz := clock_timestamp(); accepted boolean;
BEGIN
  IF p_limit NOT BETWEEN 1 AND 1000 OR p_seconds NOT BETWEEN 1 AND 3600 THEN RETURN false; END IF;
  INSERT INTO public.nikon_activation_attempts(attempt_key,reset_at,used)
    VALUES(p_key,moment+make_interval(secs=>p_seconds),1)
    ON CONFLICT(attempt_key) DO UPDATE SET
      reset_at=CASE WHEN nikon_activation_attempts.reset_at<=moment THEN excluded.reset_at ELSE nikon_activation_attempts.reset_at END,
      used=CASE WHEN nikon_activation_attempts.reset_at<=moment THEN 1 ELSE nikon_activation_attempts.used+1 END
    WHERE nikon_activation_attempts.reset_at<=moment OR nikon_activation_attempts.used<p_limit RETURNING true INTO accepted;
  IF random()<0.01 THEN
    DELETE FROM public.nikon_activation_attempts WHERE attempt_key IN (SELECT attempt_key FROM public.nikon_activation_attempts
      WHERE reset_at<moment-interval '1 day' ORDER BY reset_at LIMIT 100 FOR UPDATE SKIP LOCKED);
  END IF;
  RETURN coalesce(accepted,false);
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.nikon_activation_get_config(),
  public.nikon_activation_set_config(boolean,boolean,integer,integer,integer,text),
  public.nikon_activation_issue(uuid,jsonb,integer,timestamptz,text,text),
  public.nikon_activation_qq_identity(uuid),public.nikon_activation_get_status(uuid),public.nikon_activation_trial(uuid),
  public.nikon_activation_preview(uuid,text),public.nikon_activation_redeem(uuid,text),public.nikon_activation_void(uuid,text,text),
  public.nikon_activation_revoke(uuid,text,text),public.nikon_activation_codes_page(text,integer,integer),
  public.nikon_activation_grants_page(text,text,integer,integer),public.nikon_activation_attempt(text,integer,integer)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.nikon_activation_get_config(),
  public.nikon_activation_set_config(boolean,boolean,integer,integer,integer,text),
  public.nikon_activation_issue(uuid,jsonb,integer,timestamptz,text,text),
  public.nikon_activation_qq_identity(uuid),public.nikon_activation_get_status(uuid),public.nikon_activation_trial(uuid),
  public.nikon_activation_preview(uuid,text),public.nikon_activation_redeem(uuid,text),public.nikon_activation_void(uuid,text,text),
  public.nikon_activation_revoke(uuid,text,text),public.nikon_activation_codes_page(text,integer,integer),
  public.nikon_activation_grants_page(text,text,integer,integer),public.nikon_activation_attempt(text,integer,integer)
  TO service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
