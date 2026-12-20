DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (turn_id, step, retry_reason) ON public.llm_call TO lull_ro; END IF; END $$;
