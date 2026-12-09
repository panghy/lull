CREATE TABLE "planner_state" (
	"baby_id" uuid PRIMARY KEY NOT NULL,
	"last_call_at" timestamp with time zone,
	"lease_until" timestamp with time zone,
	"pending_since" timestamp with time zone,
	"pending_event_ids" jsonb DEFAULT '[]'::jsonb NOT NULL,
	"status_line" text,
	"decision" jsonb,
	"summary" text,
	"summary_through_seq" bigint DEFAULT 0 NOT NULL
);
--> statement-breakpoint
ALTER TABLE "chat_message" ADD COLUMN "seq" bigint NOT NULL GENERATED ALWAYS AS IDENTITY (sequence name "chat_message_seq_seq" INCREMENT BY 1 MINVALUE 1 MAXVALUE 9223372036854775807 START WITH 1 CACHE 1);--> statement-breakpoint
ALTER TABLE "llm_call" ADD COLUMN "tool_calls" jsonb DEFAULT '[]'::jsonb NOT NULL;--> statement-breakpoint
ALTER TABLE "llm_call" ADD COLUMN "validation" text;--> statement-breakpoint
ALTER TABLE "model_price" ADD COLUMN "supports_tools" boolean;--> statement-breakpoint
ALTER TABLE "model_price" ADD COLUMN "reasoning_mandatory" boolean;--> statement-breakpoint
ALTER TABLE "plan" ADD COLUMN "note" text;--> statement-breakpoint
ALTER TABLE "plan" ADD COLUMN "day_start" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "plan" ADD COLUMN "seq" bigint NOT NULL GENERATED ALWAYS AS IDENTITY (sequence name "plan_seq_seq" INCREMENT BY 1 MINVALUE 1 MAXVALUE 9223372036854775807 START WITH 1 CACHE 1);--> statement-breakpoint
ALTER TABLE "question" ADD COLUMN "purpose" text DEFAULT 'plan' NOT NULL;--> statement-breakpoint
ALTER TABLE "planner_state" ADD CONSTRAINT "planner_state_baby_id_baby_id_fk" FOREIGN KEY ("baby_id") REFERENCES "public"."baby"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "chat_message_baby_seq_idx" ON "chat_message" USING btree ("baby_id","seq");