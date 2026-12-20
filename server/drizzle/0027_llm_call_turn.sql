ALTER TABLE "llm_call" ADD COLUMN "turn_id" uuid;--> statement-breakpoint
ALTER TABLE "llm_call" ADD COLUMN "step" integer;--> statement-breakpoint
ALTER TABLE "llm_call" ADD COLUMN "retry_reason" text;