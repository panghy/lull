CREATE TABLE "live_activity_job" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"baby_id" uuid NOT NULL,
	"kind" text NOT NULL,
	"plan_row_id" text,
	"fire_at" timestamp with time zone NOT NULL,
	"qstash_id" text,
	"status" text NOT NULL,
	"claimed_at" timestamp with time zone,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "live_activity_token" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"device_id" uuid NOT NULL,
	"baby_id" uuid NOT NULL,
	"activity_id" text NOT NULL,
	"push_token" text NOT NULL,
	"apns_environment" text DEFAULT 'production' NOT NULL,
	"last_push_timestamp" bigint DEFAULT 0 NOT NULL,
	"suppress_updates_until" timestamp with time zone,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
ALTER TABLE "device" ADD COLUMN "last_live_activity_start_ts" bigint DEFAULT 0 NOT NULL;--> statement-breakpoint
ALTER TABLE "live_activity_job" ADD CONSTRAINT "live_activity_job_baby_id_baby_id_fk" FOREIGN KEY ("baby_id") REFERENCES "public"."baby"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "live_activity_token" ADD CONSTRAINT "live_activity_token_device_id_device_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."device"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "live_activity_token" ADD CONSTRAINT "live_activity_token_baby_id_baby_id_fk" FOREIGN KEY ("baby_id") REFERENCES "public"."baby"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "live_activity_job_baby_status_idx" ON "live_activity_job" USING btree ("baby_id","status");--> statement-breakpoint
CREATE UNIQUE INDEX "live_activity_token_device_activity_key" ON "live_activity_token" USING btree ("device_id","activity_id");--> statement-breakpoint
CREATE INDEX "live_activity_token_baby_idx" ON "live_activity_token" USING btree ("baby_id");--> statement-breakpoint
CREATE UNIQUE INDEX "device_live_activity_start_token_key" ON "device" USING btree ("live_activity_start_token");