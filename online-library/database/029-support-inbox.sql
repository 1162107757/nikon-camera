BEGIN;

CREATE TABLE IF NOT EXISTS public.nikon_support_notes (
  note text PRIMARY KEY CHECK (note ~ '^HV-[2-9A-HJ-NP-Z]{12}$'),
  request_key text NOT NULL UNIQUE CHECK (request_key ~ '^[a-f0-9]{64}$'),
  channel text NOT NULL CHECK (channel IN ('wechat','alipay')),
  user_id uuid REFERENCES public.nikon_users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS nikon_support_notes_recent ON public.nikon_support_notes(created_at DESC, note DESC);

CREATE TABLE IF NOT EXISTS public.nikon_app_feedback (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES public.nikon_users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  message text NOT NULL CHECK (char_length(btrim(message)) BETWEEN 1 AND 2000),
  contact text NOT NULL DEFAULT '' CHECK (char_length(contact) <= 120),
  diagnostics jsonb CHECK (diagnostics IS NULL OR (jsonb_typeof(diagnostics) = 'object' AND octet_length(diagnostics::text) <= 262144)),
  has_diagnostics boolean GENERATED ALWAYS AS (diagnostics IS NOT NULL) STORED
);
CREATE INDEX IF NOT EXISTS nikon_app_feedback_recent ON public.nikon_app_feedback(created_at DESC, id DESC);
ALTER TABLE public.nikon_app_feedback ADD COLUMN IF NOT EXISTS request_key text CHECK (request_key ~ '^[a-f0-9]{64}$');
CREATE UNIQUE INDEX IF NOT EXISTS nikon_app_feedback_request ON public.nikon_app_feedback(request_key);

ALTER TABLE public.nikon_support_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_app_feedback ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.nikon_support_notes, public.nikon_app_feedback FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON public.nikon_support_notes, public.nikon_app_feedback TO service_role;

CREATE OR REPLACE FUNCTION public.nikon_support_issue_note(p_request_key text, p_channel text, p_user_id uuid, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE
  settings jsonb;
  entry jsonb;
  saved public.nikon_support_notes%ROWTYPE;
BEGIN
  SELECT public_config INTO settings FROM public.nikon_support_settings WHERE singleton;
  entry := settings->'channels'->p_channel;
  IF p_channel NOT IN ('wechat','alipay') OR (settings->'enabled') IS DISTINCT FROM 'true'::jsonb
     OR (entry->'enabled') IS DISTINCT FROM 'true'::jsonb OR coalesce(entry->>'payee','') = ''
     OR coalesce(entry->'image'->>'sha256','') = '' THEN
    RAISE EXCEPTION 'SUPPORT_CHANNEL_UNAVAILABLE';
  END IF;

  -- Ignore both types of unique collision. A concurrent retry returns the existing
  -- receipt; only an unrelated note-code collision asks the API to generate another.
  INSERT INTO public.nikon_support_notes(note, request_key, channel, user_id)
    VALUES(p_note, p_request_key, p_channel, p_user_id) ON CONFLICT DO NOTHING RETURNING * INTO saved;
  IF NOT FOUND THEN
    SELECT * INTO saved FROM public.nikon_support_notes WHERE request_key=p_request_key;
    IF NOT FOUND THEN RETURN NULL; END IF;
  END IF;
  RETURN jsonb_build_object('note',saved.note,'channel',saved.channel,'createdAt',saved.created_at);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_submit_app_feedback(p_request_key text, p_user_id uuid, p_message text, p_contact text, p_diagnostics jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE
  saved_id uuid;
  saved_at timestamptz;
BEGIN
  INSERT INTO public.nikon_app_feedback(request_key,user_id,message,contact,diagnostics)
    VALUES(p_request_key,p_user_id,p_message,p_contact,p_diagnostics)
    ON CONFLICT (request_key) DO NOTHING RETURNING id,created_at INTO saved_id,saved_at;
  IF NOT FOUND THEN
    -- Refreshing the diagnostic before a retry may change timestamps or trace data.
    -- Keep the originally submitted attachment while validating the user's choices.
    SELECT id,created_at INTO saved_id,saved_at FROM public.nikon_app_feedback
      WHERE request_key=p_request_key AND user_id IS NOT DISTINCT FROM p_user_id AND message=p_message
        AND contact=p_contact AND has_diagnostics=(p_diagnostics IS NOT NULL);
    IF NOT FOUND THEN RAISE EXCEPTION 'FEEDBACK_REQUEST_CONFLICT'; END IF;
  END IF;
  RETURN jsonb_build_object('id',saved_id,'createdAt',saved_at);
END;
$function$;

CREATE OR REPLACE FUNCTION public.nikon_support_write_allowed(p_scope text, p_source_hash text)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $function$
DECLARE
  global_ok boolean;
  source_ok boolean;
BEGIN
  IF p_scope IS NULL OR p_scope NOT IN ('note','feedback') OR p_source_hash IS NULL
     OR p_source_hash !~ '^[a-f0-9]{64}$' THEN RAISE EXCEPTION 'INVALID_SUPPORT_WRITE'; END IF;
  global_ok := public.nikon_abuse_tick('support:' || p_scope || ':global', CASE WHEN p_scope='note' THEN 1200 ELSE 300 END,900);
  IF NOT global_ok THEN RETURN false; END IF;
  source_ok := public.nikon_abuse_tick('support:' || p_scope || ':source:' || p_source_hash, CASE WHEN p_scope='note' THEN 60 ELSE 15 END,900);
  PERFORM public.nikon_community_cleanup();
  RETURN source_ok;
END;
$function$;
REVOKE ALL ON FUNCTION public.nikon_support_issue_note(text,text,uuid,text),public.nikon_support_write_allowed(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.nikon_support_issue_note(text,text,uuid,text),public.nikon_support_write_allowed(text,text) TO service_role;
REVOKE ALL ON FUNCTION public.nikon_submit_app_feedback(text,uuid,text,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.nikon_submit_app_feedback(text,uuid,text,text,jsonb) TO service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
