-- AI retouch recipes. Apply after 001..030. Private data never joins the public catalog.
BEGIN;

CREATE TABLE IF NOT EXISTS public.nikon_ai_categories (
  id text PRIMARY KEY DEFAULT gen_random_uuid()::text,
  name text NOT NULL UNIQUE CHECK (length(name) BETWEEN 1 AND 24),
  sort_order integer NOT NULL DEFAULT 0, enabled boolean NOT NULL DEFAULT true,
  revision integer NOT NULL DEFAULT 1 CHECK (revision > 0)
);
INSERT INTO public.nikon_ai_categories(id, name, sort_order) VALUES
 ('portrait','人像',10), ('landscape','风景',20), ('night','夜景',30), ('film','胶片',40),
 ('daily','日常',50), ('street','街拍',60), ('creative','创意',70)
ON CONFLICT DO NOTHING;

-- A catalog entry has one immutable published snapshot and a separate working revision.
-- Community drafts are visible to the author and reviewers only. Rejection keeps the prior public snapshot.
CREATE TABLE IF NOT EXISTS public.nikon_ai_entries (
  id text PRIMARY KEY DEFAULT gen_random_uuid()::text CHECK (id ~ '^[A-Za-z0-9_-]{1,96}$'),
  owner_id uuid REFERENCES public.nikon_users(id), local_id text,
  revision integer NOT NULL DEFAULT 1 CHECK (revision > 0),
  status text NOT NULL CHECK (status IN ('draft','pending','published','withdrawn','rejected')),
  draft jsonb NOT NULL, published jsonb, published_revision integer,
  published_at timestamptz, published_mode text, updated_at timestamptz NOT NULL DEFAULT now(), reason text NOT NULL DEFAULT '',
  UNIQUE (owner_id, local_id),
  CHECK ((owner_id IS NULL) = (local_id IS NULL)),
  CHECK ((published IS NULL) = (published_revision IS NULL)),
  CHECK (published_revision IS NULL OR published_revision BETWEEN 1 AND revision),
  CHECK (owner_id IS NULL OR draft @> '{"consent":true}' AND draft ?& ARRAY['before','after'])
);
CREATE INDEX IF NOT EXISTS nikon_ai_feed ON public.nikon_ai_entries(published_at DESC) WHERE published IS NOT NULL;
CREATE INDEX IF NOT EXISTS nikon_ai_owner ON public.nikon_ai_entries(owner_id,updated_at DESC);
CREATE TABLE IF NOT EXISTS public.nikon_ai_versions (
  entry_id text NOT NULL REFERENCES public.nikon_ai_entries(id), revision integer NOT NULL,
  snapshot jsonb NOT NULL, actor text NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), released_at timestamptz,
  PRIMARY KEY(entry_id,revision)
);
CREATE TABLE IF NOT EXISTS public.nikon_ai_stars (
  user_id uuid NOT NULL REFERENCES public.nikon_users(id), entry_id text NOT NULL REFERENCES public.nikon_ai_entries(id),
  created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (user_id,entry_id)
);
CREATE INDEX IF NOT EXISTS nikon_ai_stars_entry ON public.nikon_ai_stars(entry_id,created_at DESC);
CREATE TABLE IF NOT EXISTS public.nikon_ai_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES public.nikon_users(id),
  entry_id text NOT NULL REFERENCES public.nikon_ai_entries(id), revision integer NOT NULL,
  reason text NOT NULL CHECK (length(reason) BETWEEN 1 AND 500), created_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz, resolved_by text, resolution text, UNIQUE (user_id,entry_id,revision)
);
-- Retain an empty row on deletion. Revision checks prevent stale devices silently restoring cleared data.
CREATE TABLE IF NOT EXISTS public.nikon_ai_sync (
  user_id uuid PRIMARY KEY REFERENCES public.nikon_users(id),
  revision integer NOT NULL DEFAULT 0 CHECK (revision >= 0),
  cleared boolean NOT NULL DEFAULT false,
  items jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_array_length(items) <= 512),
  favorites jsonb NOT NULL DEFAULT '{"color":[],"image":[]}', updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.nikon_ai_shares (
  code text PRIMARY KEY CHECK (code ~ '^HV-[A-F0-9]{4}-[A-F0-9]{4}-[A-F0-9]{4}$'),
  user_id uuid NOT NULL REFERENCES public.nikon_users(id), snapshot jsonb NOT NULL,
  expires_at timestamptz NOT NULL DEFAULT now()+interval '7 days'
);
CREATE INDEX IF NOT EXISTS nikon_ai_share_owner ON public.nikon_ai_shares(user_id,expires_at DESC);

-- Keep identifiers identical to the app's existing built-ins. Never re-publish a withdrawn seed on upgrade.
WITH seeds(id,name,prompt,style,mode,category_id) AS (VALUES
  ('rain','雨夜电影','压低灯牌高光，暗部带青蓝，保留街灯的暖色。',0,'color','night'),
  ('warm','暖调胶片','让肤色和灯光偏暖，抬一点暗部，减淡杂色。',1,'color','film'),
  ('portrait','清透人像','提亮面部阴影，压住额头高光，肤色自然，保留皮肤纹理。',2,'color','portrait'),
  ('gold','黑金夜色','保留金色灯光，压暗背景，让夜景更有层次。',3,'color','night'),
  ('street','冷调街拍','整体偏冷，抬起街道暗部，蓝色克制，灯光不过曝。',4,'color','street'),
  ('soft','日系柔光','柔化强光和深色阴影，降低饱和度，画面轻盈明亮。',5,'color','daily'),
  ('nature','浓郁风光','保留云层高光，压深树木与天空的颜色，增强自然层次。',6,'color','landscape'),
  ('muted','低饱和','降低整体饱和度，柔化亮部，留下淡淡的冷灰色调。',7,'color','daily'),
  ('snow','冬夜飘雪','让街道飘起细雪，近处雪花轻微虚化。保留行人、招牌文字与原始构图。',0,'image','creative'),
  ('neon','霓虹街头','为街道加入青紫色霓虹反光，保留人物轮廓和招牌文字。',1,'image','night'),
  ('mono','黑白电影','转成黑白电影剧照，突出路人的剪影和地面倒影，保持原构图。',2,'image','film'),
  ('sunset','日落暖光','从画面右上方引入金色落日光晕，保留街景和人物位置。',3,'image','landscape'),
  ('fog','薄雾清晨','为远处街道添加一层浅蓝晨雾，近景清楚，保留主体和透视。',4,'image','landscape'),
  ('blue','蓝调时刻','把环境改成日落后的蓝调时刻，压暗天光，保留店铺暖光。',5,'image','street'),
  ('leak','复古漏光','模拟胶片相机的橙红色边缘漏光，保留原片人物和背景细节。',6,'image','film'),
  ('bokeh','灯影散景','在背景加入细小的金色散景光斑，不遮挡主体，不改动人物五官。',7,'image','portrait')
), snapshots AS (
  SELECT s.id,jsonb_build_object('name',s.name,'prompt',s.prompt,'style',s.style,'mode',s.mode,
    'categoryId',c.id,'category',c.name,'tags','[]'::jsonb,'description','','sortOrder',s.style,
    'recommended',s.style<2,'author','Huevia 官方') AS value
  FROM seeds s JOIN public.nikon_ai_categories c ON c.id=s.category_id
), inserted AS (
  INSERT INTO public.nikon_ai_entries(id,draft,status,published,published_revision,published_at,published_mode)
    SELECT id,value,'published',value,1,now(),value->>'mode' FROM snapshots ON CONFLICT DO NOTHING RETURNING *
)
INSERT INTO public.nikon_ai_versions(entry_id,revision,snapshot,actor,released_at)
  SELECT id,revision,draft,'Huevia',published_at FROM inserted;

-- For public and friend snapshots derive attribution from the original reviewed revision.
-- Never let a caller attribute work to an arbitrary account or probe a pending author's name.
CREATE OR REPLACE FUNCTION public.nikon_ai_credit(value jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=public,pg_temp AS $$
DECLARE credit text;
BEGIN
  IF NOT (value ? 'originId') THEN RETURN value; END IF;
  IF value->>'originId' ~ '^friend-[a-f0-9]{64}$' THEN
    credit:='朋友分享';
  ELSE
    SELECT snapshot->>'author' INTO credit FROM nikon_ai_versions
      WHERE entry_id=value->>'originId' AND revision=(value->>'originVersion')::integer AND released_at IS NOT NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
  END IF;
  RETURN value||jsonb_build_object('originAuthor',credit);
END $$;

-- The Node gateway replaces the two validated sample hashes with version-scoped application URLs.
CREATE OR REPLACE FUNCTION public.nikon_ai_view(entry public.nikon_ai_entries, visible boolean)
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path=public,pg_temp AS $$
  SELECT item || jsonb_build_object('id',entry.id,'category',coalesce(c.name,item->>'category'),
    'source',CASE WHEN entry.owner_id IS NULL THEN 'official' ELSE 'community' END,
    'version',CASE WHEN visible THEN entry.published_revision ELSE entry.revision END,
    'updatedAt',CASE WHEN visible THEN entry.published_at ELSE entry.updated_at END)
  || CASE WHEN visible THEN jsonb_build_object(
      'favoriteCount',(SELECT count(*) FROM nikon_ai_stars s WHERE s.entry_id=entry.id),
      'weeklyFavorites',(SELECT count(*) FROM nikon_ai_stars s WHERE s.entry_id=entry.id AND s.created_at>now()-interval '7 days'))
    ELSE jsonb_build_object('revision',entry.revision,'publishedRevision',entry.published_revision,
      'reason',entry.reason,'status',entry.status) END
  FROM (SELECT CASE WHEN visible THEN entry.published ELSE entry.draft END AS item) payload
  LEFT JOIN nikon_ai_categories c ON c.id=item->>'categoryId'
$$;

CREATE OR REPLACE FUNCTION public.nikon_ai_recipes(
  p_action text, p_user_id uuid DEFAULT NULL, p_id text DEFAULT NULL, p_body jsonb DEFAULT '{}'
) RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=public,pg_temp AS $$
DECLARE
  account nikon_users%ROWTYPE;
  entry nikon_ai_entries%ROWTYPE;
  cat nikon_ai_categories%ROWTYPE;
  current_sync nikon_ai_sync%ROWTYPE;
  shared nikon_ai_shares%ROWTYPE;
  snapshot jsonb;
  settings_json jsonb;
  budget integer;
  result jsonb;
  expected integer := (p_body->>'expectedRevision')::integer;
  actor_name text := p_body->>'actor';
  is_admin boolean := p_action LIKE 'admin%';
  is_submission boolean := p_action='submit';
BEGIN
  IF p_action IS NULL OR p_body IS NULL OR jsonb_typeof(p_body)<>'object' THEN RAISE EXCEPTION 'INVALID_AI_RECIPE'; END IF;
  IF is_admin THEN
    IF p_user_id IS NOT NULL OR coalesce(actor_name,'')='' THEN RAISE EXCEPTION 'LOGIN_REQUIRED'; END IF;
    IF p_action IN ('adminApprove','adminPublish','adminCategory') THEN
      -- Serialize growth of the shared catalog, independently from the camera preset lock.
      PERFORM pg_advisory_xact_lock(1852403310,31);
    END IF;
  ELSIF p_action NOT IN ('catalog','sample','receive') THEN
    IF p_user_id IS NULL THEN RAISE EXCEPTION 'USER_LOGIN_REQUIRED'; END IF;
    -- Serialize the account's upload budget, sync revision and concurrent submissions with existing community writes.
    SELECT * INTO account FROM nikon_users WHERE id=p_user_id FOR NO KEY UPDATE;
    IF NOT FOUND OR account.status <> 'active' THEN RAISE EXCEPTION 'USER_DISABLED'; END IF;
    actor_name:=p_user_id::text;
  END IF;

  IF p_action='catalog' THEN
    RETURN jsonb_build_object(
      'categories',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name) ORDER BY sort_order,id)
        FROM nikon_ai_categories WHERE enabled),'[]'),
      'items',coalesce((SELECT jsonb_agg(nikon_ai_view(e,true) ORDER BY (e.published->>'sortOrder')::integer,
        e.published_at DESC,e.id) FROM nikon_ai_entries e
        JOIN nikon_ai_categories c ON c.id=e.published->>'categoryId' AND c.enabled
        WHERE e.published IS NOT NULL AND (e.owner_id IS NULL OR EXISTS (
          SELECT 1 FROM nikon_users u WHERE u.id=e.owner_id AND u.status='active'))),'[]'));
  ELSIF p_action IN ('sample','adminSample') THEN
    IF is_admin THEN
      SELECT snapshot_v.snapshot INTO snapshot FROM nikon_ai_versions snapshot_v
        WHERE entry_id=p_id AND revision=(p_body->>'version')::integer;
    ELSE
      SELECT e.published INTO snapshot FROM nikon_ai_entries e
        JOIN nikon_ai_categories c ON c.id=e.published->>'categoryId' AND c.enabled
        WHERE e.id=p_id AND e.published_revision=(p_body->>'version')::integer
          AND (e.owner_id IS NULL OR EXISTS (SELECT 1 FROM nikon_users u WHERE u.id=e.owner_id AND u.status='active'));
    END IF;
    IF p_body->>'side' NOT IN ('before','after') OR snapshot->>(p_body->>'side') IS NULL THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
    RETURN jsonb_build_object('digest',snapshot->>(p_body->>'side'));
  ELSIF p_action IN ('sync','saveSync','clearSync') THEN
    SELECT * INTO current_sync FROM nikon_ai_sync WHERE user_id=p_user_id FOR UPDATE;
    IF p_action<>'sync' THEN
      IF expected IS DISTINCT FROM coalesce(current_sync.revision,0) THEN RAISE EXCEPTION 'AI_SYNC_CONFLICT'; END IF;
      INSERT INTO nikon_ai_sync(user_id,revision,cleared,items,favorites)
        VALUES (p_user_id,1,p_action='clearSync',
          CASE WHEN p_action='clearSync' THEN '[]'::jsonb ELSE p_body->'items' END,
          CASE WHEN p_action='clearSync' THEN '{"color":[],"image":[]}'::jsonb ELSE p_body->'favorites' END)
        ON CONFLICT(user_id) DO UPDATE SET revision=nikon_ai_sync.revision+1,cleared=excluded.cleared,
          items=excluded.items,favorites=excluded.favorites,updated_at=now() RETURNING * INTO current_sync;
    END IF;
    RETURN jsonb_build_object('revision',coalesce(current_sync.revision,0),'cleared',coalesce(current_sync.cleared,false),
      'items',coalesce(current_sync.items,'[]'),'favorites',coalesce(current_sync.favorites,'{"color":[],"image":[]}'));
  ELSIF p_action='receive' THEN
    SELECT s.snapshot INTO snapshot FROM nikon_ai_shares s JOIN nikon_users u ON s.user_id=u.id AND u.status='active'
      WHERE code=p_id AND expires_at>now();
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_SHARE_EXPIRED'; END IF;
    RETURN jsonb_build_object('recipe',snapshot);
  ELSIF p_action='share' THEN
    DELETE FROM nikon_ai_shares WHERE user_id=p_user_id AND expires_at<=now();
    IF (SELECT count(*) FROM nikon_ai_shares WHERE user_id=p_user_id)>=100 THEN RAISE EXCEPTION 'AI_SHARE_LIMIT'; END IF;
    snapshot:=nikon_ai_credit(p_body->'recipe');
    -- A straight re-share of an online entry must refer to the still-public version and credit its author.
    SELECT * INTO entry FROM nikon_ai_entries WHERE id=snapshot->>'id';
    IF FOUND THEN
      IF entry.published IS NULL OR entry.published->>'prompt'<>snapshot->>'prompt'
        OR entry.published->>'name'<>snapshot->>'name' OR entry.published->>'mode'<>snapshot->>'mode'
        OR (entry.owner_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM nikon_users u WHERE u.id=entry.owner_id AND u.status='active'))
      THEN RAISE EXCEPTION 'AI_REVISION_CONFLICT'; END IF;
      snapshot:=snapshot||jsonb_build_object('originId',entry.id,'originVersion',entry.published_revision,
        'originAuthor',entry.published->>'author');
    END IF;
    INSERT INTO nikon_ai_shares(code,user_id,snapshot) VALUES (p_id,p_user_id,snapshot) RETURNING * INTO shared;
    RETURN jsonb_build_object('code',shared.code,'name',shared.snapshot->>'name','expiresAt',shared.expires_at);
  ELSIF p_action='shares' THEN
    RETURN jsonb_build_object('items',coalesce((SELECT jsonb_agg(jsonb_build_object('code',s.code,
      'name',s.snapshot->>'name','expiresAt',s.expires_at) ORDER BY expires_at DESC)
      FROM nikon_ai_shares s WHERE user_id=p_user_id AND expires_at>now()),'[]'));
  ELSIF p_action='revoke' THEN
    DELETE FROM nikon_ai_shares WHERE code=p_id AND user_id=p_user_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_SHARE_EXPIRED'; END IF;
    RETURN '{"ok":true}';
  ELSIF p_action='submissions' THEN
    RETURN jsonb_build_object('items',coalesce((SELECT jsonb_agg((nikon_ai_view(e,false)-'before'-'after')
      ||jsonb_build_object('recipeId',e.local_id) ORDER BY e.updated_at DESC) FROM nikon_ai_entries e WHERE e.owner_id=p_user_id),'[]'));
  ELSIF p_action IN ('favorite','report') THEN
    SELECT * INTO entry FROM nikon_ai_entries WHERE id=p_id AND published IS NOT NULL AND
      (owner_id IS NULL OR EXISTS (SELECT 1 FROM nikon_users u WHERE u.id=owner_id AND u.status='active')) FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
    IF p_action='favorite' THEN
      IF (p_body->>'favorite')::boolean THEN
        INSERT INTO nikon_ai_stars(user_id,entry_id) VALUES(p_user_id,p_id) ON CONFLICT DO NOTHING;
      ELSE
        DELETE FROM nikon_ai_stars WHERE user_id=p_user_id AND entry_id=p_id;
      END IF;
      RETURN jsonb_build_object('favoriteCount',(SELECT count(*) FROM nikon_ai_stars WHERE entry_id=p_id));
    END IF;
    IF (SELECT count(*) FROM nikon_community_activity WHERE user_id=p_user_id AND kind='report'
      AND created_at>now()-interval '1 day')>=10 THEN RAISE EXCEPTION 'REPORT_QUOTA'; END IF;
    INSERT INTO nikon_ai_reports(user_id,entry_id,revision,reason) VALUES(p_user_id,p_id,entry.published_revision,p_body->>'reason')
      ON CONFLICT DO NOTHING;
    IF FOUND THEN INSERT INTO nikon_community_activity(user_id,kind) VALUES(p_user_id,'report'); END IF;
    RETURN '{"ok":true}';
  END IF;

  IF p_action='adminList' THEN
    RETURN jsonb_build_object(
      'categories',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name,'sortOrder',sort_order,
        'enabled',enabled,'revision',revision) ORDER BY sort_order,id) FROM nikon_ai_categories),'[]'),
      'items',coalesce((SELECT jsonb_agg(nikon_ai_view(e,false) ORDER BY updated_at DESC,id)
        FROM nikon_ai_entries e WHERE owner_id IS NULL),'[]'),
      'submissions',coalesce((SELECT jsonb_agg(nikon_ai_view(e,false) ORDER BY (status='pending') DESC,updated_at DESC)
        FROM nikon_ai_entries e WHERE owner_id IS NOT NULL),'[]'),
      'reports',coalesce((SELECT jsonb_agg(jsonb_build_object('id',r.id,'submissionId',r.entry_id,
        'name',v.snapshot->>'name','revision',r.revision,'reason',r.reason,'createdAt',r.created_at,
        'source',CASE WHEN e.owner_id IS NULL THEN 'official' ELSE 'community' END) ORDER BY r.created_at)
        FROM nikon_ai_reports r JOIN nikon_ai_versions v ON r.entry_id=v.entry_id AND r.revision=v.revision
          JOIN nikon_ai_entries e ON e.id=r.entry_id WHERE r.resolved_at IS NULL),'[]'));
  ELSIF p_action='adminHistory' THEN
    SELECT * INTO entry FROM nikon_ai_entries WHERE id=p_id AND (owner_id IS NULL)=(p_body->>'source'='official');
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
    RETURN jsonb_build_object('items',coalesce((SELECT jsonb_agg(
      v.snapshot||jsonb_build_object('id',entry.id,'revision',v.revision,'version',v.revision,'actor',v.actor,
      'publishedRevision',entry.published_revision,'source',p_body->>'source','updatedAt',v.created_at) ORDER BY v.revision DESC)
      FROM nikon_ai_versions v WHERE v.entry_id=p_id),'[]'));
  ELSIF p_action='adminResolve' THEN
    UPDATE nikon_ai_reports SET resolved_at=now(),resolved_by=actor_name,resolution=p_body->>'reason'
      WHERE id=p_id::uuid AND resolved_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
    result:='{"ok":true}';
  ELSIF p_action='adminCategory' THEN
    IF p_id IS NULL THEN
      INSERT INTO nikon_ai_categories(name,sort_order,enabled)
        VALUES(p_body->>'name',(p_body->>'sortOrder')::integer,(p_body->>'enabled')::boolean)
        ON CONFLICT DO NOTHING RETURNING * INTO cat;
      IF NOT FOUND THEN RAISE EXCEPTION 'AI_CATEGORY_CONFLICT'; END IF;
    ELSE
      SELECT * INTO cat FROM nikon_ai_categories WHERE id=p_id FOR UPDATE;
      IF NOT FOUND OR expected IS DISTINCT FROM cat.revision THEN RAISE EXCEPTION 'AI_REVISION_CONFLICT'; END IF;
      IF NOT (p_body->>'enabled')::boolean AND EXISTS (
        SELECT 1 FROM nikon_ai_entries WHERE published->>'categoryId'=p_id OR
          (status='pending' AND draft->>'categoryId'=p_id))
      THEN RAISE EXCEPTION 'AI_CATEGORY_IN_USE'; END IF;
      BEGIN
        UPDATE nikon_ai_categories SET name=p_body->>'name',sort_order=(p_body->>'sortOrder')::integer,
          enabled=(p_body->>'enabled')::boolean, revision=revision+1 WHERE id=p_id RETURNING * INTO cat;
      EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'AI_CATEGORY_CONFLICT'; END;
    END IF;
    result:=jsonb_build_object('id',cat.id,'name',cat.name,'revision',cat.revision,'sortOrder',cat.sort_order,'enabled',cat.enabled);
  ELSIF p_action IN ('reserve','submit','adminSave','adminRollback') THEN
    IF p_action IN ('reserve','submit') THEN
      IF EXISTS (SELECT 1 FROM nikon_community_restrictions WHERE user_id=p_user_id AND submission_blocked_until>now())
        THEN RAISE EXCEPTION 'SUBMISSION_BLOCKED'; END IF;
      IF NOT p_body @> '{"consent":true}' THEN RAISE EXCEPTION 'INVALID_AI_RECIPE'; END IF;
      SELECT settings INTO settings_json FROM nikon_community_settings WHERE singleton;
      budget:=(settings_json->>CASE WHEN account.created_at>now()-interval '1 day' THEN 'newDaySubmissions' ELSE 'dailySubmissions' END)::integer;
      IF (SELECT count(*) FROM nikon_community_activity WHERE user_id=p_user_id AND kind='submit'
        AND created_at>=date_trunc('day',now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC')>=budget THEN RAISE EXCEPTION 'SUBMISSION_QUOTA'; END IF;
      IF (SELECT count(*) FROM nikon_ai_entries WHERE owner_id=p_user_id AND status='pending')
        +(SELECT count(*) FROM nikon_community_submissions WHERE user_id=p_user_id AND status='pending')
        >=(settings_json->>'pendingSubmissions')::integer THEN RAISE EXCEPTION 'PENDING_QUOTA'; END IF;
      IF p_id IS NULL THEN
        SELECT id INTO p_id FROM nikon_ai_entries WHERE owner_id=p_user_id AND local_id=p_body->'recipe'->>'id';
      END IF;
      IF p_id IS NOT NULL THEN
        SELECT * INTO entry FROM nikon_ai_entries WHERE id=p_id AND owner_id=p_user_id FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
        IF entry.local_id IS DISTINCT FROM p_body->'recipe'->>'id' THEN RAISE EXCEPTION 'AI_REVISION_CONFLICT'; END IF;
        IF entry.status='pending' THEN RAISE EXCEPTION 'ALREADY_PENDING'; END IF;
        IF expected IS NOT NULL AND expected<>entry.revision THEN RAISE EXCEPTION 'AI_REVISION_CONFLICT'; END IF;
      END IF;
    ELSIF p_id IS NOT NULL THEN
      SELECT * INTO entry FROM nikon_ai_entries WHERE id=p_id AND owner_id IS NULL FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
      IF expected IS DISTINCT FROM entry.revision THEN RAISE EXCEPTION 'AI_REVISION_CONFLICT'; END IF;
    END IF;
    IF p_action='adminRollback' THEN
      SELECT v.snapshot INTO snapshot FROM nikon_ai_versions v WHERE v.entry_id=p_id AND v.revision=(p_body->>'version')::integer;
      IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
      SELECT * INTO cat FROM nikon_ai_categories WHERE id=snapshot->>'categoryId' AND enabled FOR SHARE;
    ELSE
      snapshot:=(p_body->'recipe')-'id';
      SELECT * INTO cat FROM nikon_ai_categories WHERE name=snapshot->>'category' AND enabled FOR SHARE;
    END IF;
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_CATEGORY_MISSING'; END IF;
    IF p_action IN ('reserve','submit') THEN snapshot:=nikon_ai_credit(snapshot); END IF;
    IF p_action='reserve' THEN
      -- Charge upload quota before touching object storage, even when the following transfer fails.
      budget:=(settings_json->>CASE WHEN account.created_at>now()-interval '1 day' THEN 'newDayUploads' ELSE 'dailyUploads' END)::integer;
      IF (SELECT count(*) FROM nikon_community_activity WHERE user_id=p_user_id AND kind='upload'
        AND created_at>=date_trunc('day',now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC')+2>budget THEN RAISE EXCEPTION 'UPLOAD_QUOTA'; END IF;
      INSERT INTO nikon_community_activity(user_id,kind) VALUES (p_user_id,'upload'),(p_user_id,'upload');
      RETURN '{"ok":true}';
    END IF;
    IF entry.published_mode IS NOT NULL AND entry.published_mode<>snapshot->>'mode' THEN RAISE EXCEPTION 'AI_MODE_CHANGED'; END IF;
    snapshot:=snapshot||jsonb_build_object('categoryId',cat.id,'category',cat.name,
      'author',CASE WHEN is_submission THEN account.nickname ELSE 'Huevia 官方' END);
    IF is_submission THEN
      IF NOT (p_body ?& ARRAY['before','after']) THEN RAISE EXCEPTION 'INVALID_AI_RECIPE'; END IF;
      snapshot:=snapshot||jsonb_build_object('consent',true,'sortOrder',0,'recommended',false);
      INSERT INTO nikon_community_activity(user_id,kind) VALUES(p_user_id,'submit');
    END IF;
    IF p_action<>'adminRollback' THEN
      IF p_body->>'before' IS NOT NULL AND p_body->>'after' IS NOT NULL THEN
        snapshot:=snapshot||jsonb_build_object('before',p_body->>'before','after',p_body->>'after');
      ELSIF NOT (p_body ? 'before') AND entry.draft ? 'before' THEN
        snapshot:=snapshot||jsonb_build_object('before',entry.draft->>'before','after',entry.draft->>'after');
      END IF;
    END IF;
    IF p_id IS NULL THEN
      INSERT INTO nikon_ai_entries(owner_id,local_id,draft,status)
        VALUES(p_user_id,CASE WHEN is_submission THEN p_body->'recipe'->>'id' END,snapshot,
          CASE WHEN is_submission THEN 'pending' ELSE 'draft' END)
        RETURNING * INTO entry;
    ELSE
      UPDATE nikon_ai_entries SET draft=snapshot,revision=revision+1,reason='',updated_at=now(),
        status=CASE WHEN is_submission THEN 'pending' WHEN published IS NULL THEN 'draft' ELSE 'published' END
        WHERE id=p_id RETURNING * INTO entry;
    END IF;
    INSERT INTO nikon_ai_versions(entry_id,revision,snapshot,actor)
      VALUES(entry.id,entry.revision,entry.draft,CASE WHEN is_submission THEN account.nickname ELSE actor_name END);
    result:=nikon_ai_view(entry,false);
  ELSIF p_action IN ('withdraw','adminWithdraw','adminApprove','adminReject','adminPublish') THEN
    SELECT * INTO entry FROM nikon_ai_entries WHERE id=p_id AND
      (CASE WHEN is_admin THEN (owner_id IS NULL)=(p_body->>'source'='official') ELSE owner_id=p_user_id END) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'AI_NOT_FOUND'; END IF;
    IF (is_admin OR expected IS NOT NULL) AND expected IS DISTINCT FROM entry.revision THEN RAISE EXCEPTION 'AI_REVISION_CONFLICT'; END IF;
    IF p_action IN ('adminApprove','adminReject') AND entry.status<>'pending' THEN RAISE EXCEPTION 'NOT_PENDING'; END IF;
    IF p_action IN ('adminApprove','adminPublish') THEN
      PERFORM 1 FROM nikon_ai_categories WHERE id=entry.draft->>'categoryId' AND enabled FOR SHARE;
      IF NOT FOUND THEN RAISE EXCEPTION 'AI_CATEGORY_MISSING'; END IF;
      IF p_action='adminApprove' AND NOT EXISTS (SELECT 1 FROM nikon_users WHERE id=entry.owner_id AND status='active')
        THEN RAISE EXCEPTION 'USER_DISABLED'; END IF;
      UPDATE nikon_ai_entries SET published=draft,published_mode=draft->>'mode',status='published',reason='',published_revision=revision,
        published_at=now(),updated_at=now() WHERE id=p_id RETURNING * INTO entry;
      UPDATE nikon_ai_versions SET released_at=coalesce(released_at,now()) WHERE entry_id=p_id AND revision=entry.revision;
    ELSIF p_action='adminReject' THEN
      UPDATE nikon_ai_entries SET status='rejected',reason=p_body->>'reason',updated_at=now() WHERE id=p_id RETURNING * INTO entry;
    ELSE
      UPDATE nikon_ai_entries SET published=NULL,status='withdrawn',reason=coalesce(p_body->>'reason',''),
        published_revision=NULL,published_at=NULL,updated_at=now() WHERE id=p_id RETURNING * INTO entry;
    END IF;
    result:=nikon_ai_view(entry,false);
  ELSE
    RAISE EXCEPTION 'INVALID_AI_RECIPE';
  END IF;
  IF p_action IN ('adminApprove','adminPublish','adminCategory') THEN
    -- The shared Android/iOS transport rejects JSON over 2 MiB. Account for the two canonical
    -- URLs added by the gateway in place of sample hashes and future changes to counters.
    snapshot:=nikon_ai_recipes('catalog',NULL,NULL,'{}');
    IF jsonb_array_length(snapshot->'items') > 1024 OR
       octet_length(convert_to(snapshot::text,'UTF8')) + 384*jsonb_array_length(snapshot->'items') > 2097152
    THEN RAISE EXCEPTION 'AI_CATALOG_FULL'; END IF;
  END IF;
  INSERT INTO nikon_community_audit(actor,action,target,detail)
    VALUES(actor_name,'aiRecipe.'||p_action,coalesce(result->>'id',p_id),
      jsonb_strip_nulls(jsonb_build_object('revision',result->'revision','reason',p_body->'reason')));
  RETURN result;
END $$;

DO $$ DECLARE tbl text; fn record;
BEGIN
  FOREACH tbl IN ARRAY ARRAY['nikon_ai_categories','nikon_ai_entries','nikon_ai_versions','nikon_ai_stars',
    'nikon_ai_reports','nikon_ai_sync','nikon_ai_shares'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',tbl);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated',tbl);
    EXECUTE format('GRANT ALL ON public.%I TO service_role',tbl);
  END LOOP;
  FOR fn IN SELECT p.oid::regprocedure signature FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
    WHERE ns.nspname='public' AND p.proname IN ('nikon_ai_view','nikon_ai_recipes','nikon_ai_credit') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated',fn.signature);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role',fn.signature);
  END LOOP;
END $$;
NOTIFY pgrst,'reload schema';
COMMIT;
