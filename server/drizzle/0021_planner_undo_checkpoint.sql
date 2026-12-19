ALTER TABLE "planner_state" ADD COLUMN "turn_generation" bigint DEFAULT 0 NOT NULL;--> statement-breakpoint
ALTER TABLE "planner_state" ADD COLUMN "active_trigger_event_id" uuid;--> statement-breakpoint
ALTER TABLE "planner_state" ADD COLUMN "active_trigger_mode" text;--> statement-breakpoint
ALTER TABLE "planner_state" ADD COLUMN "active_pre_event_fingerprint" text;--> statement-breakpoint
ALTER TABLE "planner_state" ADD COLUMN "undo_checkpoint" jsonb;