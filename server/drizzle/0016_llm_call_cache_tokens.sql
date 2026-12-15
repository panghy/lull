ALTER TABLE "llm_call" ADD COLUMN "cached_tokens" integer;--> statement-breakpoint
ALTER TABLE "llm_call" ADD COLUMN "cache_write_tokens" integer;