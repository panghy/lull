ALTER TABLE "planner_state" ADD COLUMN "plan_retry_count" integer DEFAULT 0 NOT NULL;--> statement-breakpoint
ALTER TABLE "planner_state" ADD COLUMN "retry_after" timestamp with time zone;