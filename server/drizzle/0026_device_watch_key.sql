ALTER TABLE "device" ADD COLUMN "watch_key" text;--> statement-breakpoint
CREATE UNIQUE INDEX "device_parent_watch_key_uidx" ON "device" USING btree ("parent_device_id","watch_key") WHERE "device"."platform" = 'watch' AND "device"."watch_key" IS NOT NULL;--> statement-breakpoint
DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (watch_key) ON public.device TO lull_ro; END IF; END $$;
