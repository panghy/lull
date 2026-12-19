ALTER TABLE "family" ADD COLUMN "volume_unit" text DEFAULT 'ml' NOT NULL;--> statement-breakpoint
ALTER TABLE "family" ADD CONSTRAINT "family_volume_unit_check" CHECK ("family"."volume_unit" IN ('ml', 'oz'));--> statement-breakpoint
DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (volume_unit) ON public.family TO lull_ro; END IF; END $$;
