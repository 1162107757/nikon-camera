BEGIN;

CREATE TABLE IF NOT EXISTS public.nikon_support_settings (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  revision integer NOT NULL DEFAULT 0 CHECK (revision >= 0),
  published_revision integer NOT NULL DEFAULT 0 CHECK (published_revision BETWEEN 0 AND revision),
  draft jsonb NOT NULL DEFAULT '{}'::jsonb,
  published jsonb NOT NULL DEFAULT '{}'::jsonb,
  public_config jsonb GENERATED ALWAYS AS (
    published #- '{channels,wechat,image,base64}' #- '{channels,alipay,image,base64}'
  ) STORED,
  updated_at timestamptz,
  updated_by text
);

INSERT INTO public.nikon_support_settings(singleton) VALUES (true) ON CONFLICT DO NOTHING;
ALTER TABLE public.nikon_support_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.nikon_support_settings FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON public.nikon_support_settings TO service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
