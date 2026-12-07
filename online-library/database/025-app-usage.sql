BEGIN;
CREATE TABLE IF NOT EXISTS public.nikon_app_usage_settings (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 prompt_probability numeric NOT NULL DEFAULT 0.5 CHECK(prompt_probability BETWEEN 0 AND 1),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(), updated_by text
);
INSERT INTO public.nikon_app_usage_settings(singleton) VALUES(true) ON CONFLICT DO NOTHING;
CREATE TABLE IF NOT EXISTS public.nikon_app_usage_installations (
 installation_hash text PRIMARY KEY CHECK(installation_hash ~ '^[a-f0-9]{64}$'),
 platform text NOT NULL CHECK(platform IN('android','ios')), package_name text NOT NULL,
 version_code integer NOT NULL CHECK(version_code>0),version_name text NOT NULL,
 logged_in boolean NOT NULL,first_seen timestamptz NOT NULL,last_seen timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS nikon_app_usage_installation_version ON public.nikon_app_usage_installations(platform,package_name,version_code);
CREATE TABLE IF NOT EXISTS public.nikon_app_usage_launches (
 installation_hash text NOT NULL,launch_id uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(installation_hash,launch_id)
);
CREATE TABLE IF NOT EXISTS public.nikon_app_usage_daily (
 installation_hash text NOT NULL,platform text NOT NULL,package_name text NOT NULL,
 version_code integer NOT NULL,version_name text NOT NULL,day date NOT NULL,
 launches integer NOT NULL DEFAULT 0 CHECK(launches>=0),logged_in boolean NOT NULL,
 first_seen timestamptz NOT NULL,last_seen timestamptz NOT NULL,
 PRIMARY KEY(installation_hash,platform,package_name,version_code,day)
);
CREATE INDEX IF NOT EXISTS nikon_app_usage_daily_version ON public.nikon_app_usage_daily(platform,package_name,version_code,day);
CREATE TABLE IF NOT EXISTS public.nikon_app_usage_budgets (
 budget_key text PRIMARY KEY,requests integer NOT NULL,expires_at timestamptz NOT NULL
);
ALTER TABLE public.nikon_app_usage_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_app_usage_installations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_app_usage_launches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_app_usage_daily ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nikon_app_usage_budgets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.nikon_app_usage_settings,public.nikon_app_usage_installations,public.nikon_app_usage_launches,public.nikon_app_usage_daily,public.nikon_app_usage_budgets FROM PUBLIC,anon,authenticated;
GRANT ALL ON public.nikon_app_usage_settings,public.nikon_app_usage_installations,public.nikon_app_usage_launches,public.nikon_app_usage_daily,public.nikon_app_usage_budgets TO service_role;

CREATE OR REPLACE FUNCTION public.nikon_app_usage_record(p_installation text,p_launch uuid,p_platform text,p_package text,p_version_code integer,p_version_name text,p_logged_in boolean,p_event text,p_source text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $$
DECLARE v_now timestamptz:=clock_timestamp();v_day date:=(v_now AT TIME ZONE 'Asia/Shanghai')::date;
 v_key text;v_count integer;v_launch integer:=0;i integer;v_probability numeric;
BEGIN
 IF p_installation IS NULL OR p_installation !~ '^[a-f0-9]{64}$' OR p_launch IS NULL OR p_source IS NULL OR p_source !~ '^[a-f0-9]{64}$'
 OR p_platform IS NULL OR p_platform NOT IN('android','ios') OR p_package IS NULL OR length(p_package)>100
 OR p_version_code IS NULL OR p_version_code<1 OR p_version_name IS NULL OR p_version_name !~ '^[0-9A-Za-z][0-9A-Za-z._+\-]{0,99}$'
 OR p_logged_in IS NULL OR p_event IS NULL OR p_event NOT IN('launch','heartbeat','state') THEN RETURN jsonb_build_object('error','INVALID');END IF;
 FOR i IN 1..2 LOOP
  v_key:=CASE WHEN i=1 THEN 'ip:'||p_source ELSE 'install:'||p_installation END||':'||to_char(v_now AT TIME ZONE 'UTC','YYYYMMDDHH24');
  v_count:=NULL;
  INSERT INTO nikon_app_usage_budgets VALUES(v_key,1,v_now+interval '2 hours')
  ON CONFLICT(budget_key) DO UPDATE SET requests=nikon_app_usage_budgets.requests+1
   WHERE nikon_app_usage_budgets.requests<CASE WHEN i=1 THEN 2400 ELSE 120 END
  RETURNING requests INTO v_count;
  IF v_count IS NULL THEN RETURN jsonb_build_object('error','BUDGET');END IF;
 END LOOP;
 IF p_event='launch' THEN
  INSERT INTO nikon_app_usage_launches(installation_hash,launch_id) VALUES(p_installation,p_launch) ON CONFLICT DO NOTHING;
  IF FOUND THEN v_launch:=1;END IF;
 END IF;
 INSERT INTO nikon_app_usage_installations VALUES(p_installation,p_platform,p_package,p_version_code,p_version_name,p_logged_in,v_now,v_now)
 ON CONFLICT(installation_hash) DO UPDATE SET version_code=excluded.version_code,version_name=excluded.version_name,logged_in=excluded.logged_in,last_seen=v_now;
 INSERT INTO nikon_app_usage_daily VALUES(p_installation,p_platform,p_package,p_version_code,p_version_name,v_day,v_launch,p_logged_in,v_now,v_now)
 ON CONFLICT(installation_hash,platform,package_name,version_code,day) DO UPDATE SET
  launches=nikon_app_usage_daily.launches+v_launch,version_name=excluded.version_name,logged_in=excluded.logged_in,last_seen=v_now;
 DELETE FROM nikon_app_usage_budgets WHERE expires_at<v_now;
 SELECT prompt_probability INTO v_probability FROM nikon_app_usage_settings WHERE singleton;
 RETURN jsonb_build_object('recorded',true,'promptProbability',coalesce(v_probability,0.5));
END; $$;

CREATE OR REPLACE FUNCTION public.nikon_app_usage_summary(p_platform text,p_package text,p_days integer DEFAULT 30)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $$
DECLARE v_today date:=(clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date;v_versions jsonb;v_daily jsonb;v_settings jsonb;
BEGIN
 IF p_days NOT IN(7,30,90) THEN RETURN jsonb_build_object('error','INVALID');END IF;
 WITH history AS (
  SELECT version_code,(array_agg(version_name ORDER BY last_seen DESC))[1] AS version_name,
   count(DISTINCT installation_hash) AS total_devices,
   count(DISTINCT installation_hash) FILTER(WHERE day=v_today) AS today_devices,
   count(DISTINCT installation_hash) FILTER(WHERE day>=v_today-6) AS week_devices,
   sum(launches) AS launches,max(last_seen) AS last_seen
  FROM nikon_app_usage_daily WHERE platform=p_platform AND package_name=p_package GROUP BY version_code
 ), current_versions AS (
  SELECT version_code,count(*) AS current_devices,count(*) FILTER(WHERE logged_in) AS logged_in_devices,count(*) FILTER(WHERE NOT logged_in) AS guest_devices
  FROM nikon_app_usage_installations WHERE platform=p_platform AND package_name=p_package GROUP BY version_code
 ) SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.version_code DESC),'[]'::jsonb) INTO v_versions FROM (
  SELECT h.*,coalesce(c.current_devices,0) AS current_devices,coalesce(c.logged_in_devices,0) AS logged_in_devices,coalesce(c.guest_devices,0) AS guest_devices
  FROM history h LEFT JOIN current_versions c USING(version_code) ORDER BY h.version_code DESC LIMIT 200
 )t;
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.day DESC,t.version_code DESC),'[]'::jsonb) INTO v_daily FROM (
  SELECT day,version_code,(array_agg(version_name ORDER BY last_seen DESC))[1] AS version_name,count(DISTINCT installation_hash) AS devices,
   count(DISTINCT installation_hash) FILTER(WHERE logged_in) AS logged_in_devices,
   count(DISTINCT installation_hash) FILTER(WHERE NOT logged_in) AS guest_devices,sum(launches) AS launches
  FROM nikon_app_usage_daily WHERE platform=p_platform AND package_name=p_package AND day>=v_today-(p_days-1)
  GROUP BY day,version_code ORDER BY day DESC,version_code DESC LIMIT 1000
 )t;
 SELECT jsonb_build_object('promptProbability',prompt_probability,'updatedAt',updated_at) INTO v_settings FROM nikon_app_usage_settings WHERE singleton;
 RETURN jsonb_build_object('versions',v_versions,'daily',v_daily,'settings',v_settings,'timezone','Asia/Shanghai','days',p_days);
END; $$;

CREATE OR REPLACE FUNCTION public.nikon_app_usage_settings_update(p_probability numeric,p_actor text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $$
BEGIN
 IF p_probability IS NULL OR p_probability<0 OR p_probability>1 OR p_actor IS NULL OR length(p_actor)>64 THEN RETURN jsonb_build_object('error','INVALID');END IF;
 UPDATE nikon_app_usage_settings SET prompt_probability=p_probability,updated_at=clock_timestamp(),updated_by=p_actor WHERE singleton;
 RETURN jsonb_build_object('promptProbability',p_probability);
END; $$;
REVOKE ALL ON FUNCTION public.nikon_app_usage_record(text,uuid,text,text,integer,text,boolean,text,text),public.nikon_app_usage_summary(text,text,integer),public.nikon_app_usage_settings_update(numeric,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.nikon_app_usage_record(text,uuid,text,text,integer,text,boolean,text,text),public.nikon_app_usage_summary(text,text,integer),public.nikon_app_usage_settings_update(numeric,text) TO service_role;
COMMIT;
