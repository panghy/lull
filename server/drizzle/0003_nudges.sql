ALTER TABLE "nudge" DROP CONSTRAINT "nudge_plan_id_plan_id_fk";
--> statement-breakpoint
ALTER TABLE "nudge" ALTER COLUMN "plan_id" DROP NOT NULL;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "baby_id" uuid NOT NULL;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "row_id" text;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "origin" text DEFAULT 'plan' NOT NULL;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "title" text DEFAULT '' NOT NULL;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "replanned" boolean DEFAULT false NOT NULL;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "collapse_id" text;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "sleep_id" uuid;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "claimed_at" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "sent_at" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "detail" text;--> statement-breakpoint
ALTER TABLE "nudge" ADD COLUMN "created_at" timestamp with time zone DEFAULT now() NOT NULL;--> statement-breakpoint
ALTER TABLE "nudge" ADD CONSTRAINT "nudge_baby_id_baby_id_fk" FOREIGN KEY ("baby_id") REFERENCES "public"."baby"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "nudge" ADD CONSTRAINT "nudge_plan_id_plan_id_fk" FOREIGN KEY ("plan_id") REFERENCES "public"."plan"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "nudge_baby_status_idx" ON "nudge" USING btree ("baby_id","status");--> statement-breakpoint
CREATE INDEX "nudge_baby_collapse_idx" ON "nudge" USING btree ("baby_id","collapse_id");