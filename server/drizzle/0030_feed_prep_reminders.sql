ALTER TABLE "member" ADD COLUMN "feed_prep_enabled" boolean;--> statement-breakpoint
ALTER TABLE "member" ADD COLUMN "feed_prep_lead_min" integer DEFAULT 15 NOT NULL;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "member_id" uuid;--> statement-breakpoint
ALTER TABLE "nudge" ADD CONSTRAINT "nudge_member_id_member_id_fk" FOREIGN KEY ("member_id") REFERENCES "public"."member"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "nudge_baby_member_status_idx" ON "nudge" USING btree ("baby_id","member_id","status");--> statement-breakpoint
ALTER TABLE "member" ADD CONSTRAINT "member_feed_prep_lead_min_check" CHECK ("member"."feed_prep_lead_min" IN (5, 10, 15, 20, 30, 45));--> statement-breakpoint
DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (feed_prep_enabled, feed_prep_lead_min) ON public.member TO lull_ro; END IF; END $$;--> statement-breakpoint
DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (member_id) ON public.nudge TO lull_ro; END IF; END $$;
