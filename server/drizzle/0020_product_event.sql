CREATE TABLE "product_event" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"anon_id" uuid NOT NULL,
	"event_name" text NOT NULL,
	"properties" jsonb DEFAULT '{}'::jsonb NOT NULL,
	"app_version" text,
	"os_version" text,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE INDEX "product_event_created_at_idx" ON "product_event" USING btree ("created_at");--> statement-breakpoint
CREATE INDEX "product_event_event_name_created_at_idx" ON "product_event" USING btree ("event_name","created_at");--> statement-breakpoint
CREATE INDEX "product_event_anon_id_created_at_idx" ON "product_event" USING btree ("anon_id","created_at");